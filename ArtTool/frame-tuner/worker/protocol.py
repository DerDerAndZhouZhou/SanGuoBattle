"""Strict request/response protocol for the serverless Frame Tuner worker."""

from __future__ import annotations

import argparse
import contextlib
import io
import json
import math
import os
import re
import shutil
import stat
import sys
import tempfile
from pathlib import Path, PurePosixPath
from typing import Any, Callable


ART_TOOL_ROOT = Path(__file__).resolve().parents[2]
if str(ART_TOOL_ROOT) not in sys.path:
    sys.path.insert(0, str(ART_TOOL_ROOT))

from shared.manifest import regenerate
from worker.modules import (
    anim_packer,
    frame_compositor,
    frame_resize,
    sheet_slicer,
    video_extract,
)


PROTOCOL_VERSION = 1
MAX_PROJECT_JSON_BYTES = 8 * 1024 * 1024
WORKER_NAME = "FrameTunerWorker"
SAFE_JOB_ID = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]{0,127}")
SAFE_TOKEN = re.compile(r"[A-Za-z0-9_]+")
SAFE_HERO_NAME = re.compile(r"[a-z0-9]+(?:_[a-z0-9]+)*")
SAFE_BASE_KEY = re.compile(r"[A-Za-z0-9_-]+(?:/[A-Za-z0-9_-]+)*")
CANVAS = re.compile(r"([0-9]{2,4})x([0-9]{2,4})")
EXT_STEPS_BY_CANVAS = {
    (32, 32): {0, 8, 16, 32, 64},
    (64, 64): {0, 16, 32, 64, 128},
}
DEFAULT_STATES = (
    "idle_down",
    "combat_idle",
    "combat_idle_left",
    "walk",
    "walk_left",
    "walk_up",
    "walk_down",
    "attack",
    "attack_left",
    "die",
    "die_left",
)
HERO_STATE_FRAME_COUNT = 16
COMMAND_NAMES = (
    "ping",
    "slice_sheet",
    "import_hero",
    "import_video",
    "resize_frames",
    "flatten_frames",
    "export_main_bundle",
    "export_vfx_bundles",
    "verify_bundle",
    "regenerate_manifest",
)

Emit = Callable[[dict[str, object]], None]
Handler = Callable[[dict[str, Any], Emit], dict[str, Any]]


class ProtocolError(ValueError):
    def __init__(self, message: str, code: str = "BAD_REQUEST") -> None:
        super().__init__(message)
        self.code = code


def _reject_constant(value: str) -> None:
    raise ProtocolError(f"non-finite JSON value is not allowed: {value}", "BAD_JSON")


def _object_without_duplicates(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
    result: dict[str, Any] = {}
    for key, value in pairs:
        if key in result:
            raise ProtocolError(f"duplicate JSON field: {key}", "BAD_JSON")
        result[key] = value
    return result


def read_strict_json(path: Path) -> dict[str, Any]:
    if path.is_symlink() or not path.is_file():
        raise ProtocolError("request must be a regular JSON file", "BAD_JSON")
    raw = path.read_bytes()
    if len(raw) > 4 * 1024 * 1024:
        raise ProtocolError("request JSON exceeds 4 MiB", "BAD_JSON")
    try:
        text = raw.decode("utf-8")
    except UnicodeDecodeError as exc:
        raise ProtocolError("request is not valid UTF-8", "BAD_JSON") from exc
    try:
        value = json.loads(
            text,
            object_pairs_hook=_object_without_duplicates,
            parse_constant=_reject_constant,
        )
    except json.JSONDecodeError as exc:
        raise ProtocolError(f"request is not valid JSON: {exc.msg}", "BAD_JSON") from exc
    if not isinstance(value, dict):
        raise ProtocolError("request root must be an object")
    return value


def atomic_write_json(path: Path, value: dict[str, Any]) -> None:
    parent = path.parent
    parent.mkdir(parents=True, exist_ok=True)
    if path.exists() and (path.is_symlink() or not path.is_file()):
        raise ProtocolError("response target must be a regular file", "BAD_RESPONSE_PATH")
    encoded = (
        json.dumps(
            value,
            ensure_ascii=False,
            separators=(",", ":"),
            allow_nan=False,
        )
        + "\n"
    ).encode("utf-8")
    descriptor, temporary_name = tempfile.mkstemp(
        prefix=f".{path.name}.",
        suffix=".tmp",
        dir=parent,
    )
    try:
        with os.fdopen(descriptor, "wb") as target:
            target.write(encoded)
            target.flush()
            os.fsync(target.fileno())
        os.replace(temporary_name, path)
    except Exception:
        try:
            os.unlink(temporary_name)
        except FileNotFoundError:
            pass
        raise


def _expect_fields(
    value: dict[str, Any],
    required: set[str],
    optional: set[str] | None = None,
    *,
    label: str = "payload",
) -> None:
    allowed = required | (optional or set())
    extra = sorted(set(value) - allowed)
    missing = sorted(required - set(value))
    if extra:
        raise ProtocolError(f"unexpected {label} fields: {', '.join(extra)}")
    if missing:
        raise ProtocolError(f"missing {label} fields: {', '.join(missing)}")


def _absolute_path(
    value: Any,
    label: str,
    *,
    kind: str | None = None,
) -> Path:
    if not isinstance(value, str) or not value:
        raise ProtocolError(f"{label} must be a non-empty absolute path")
    path = Path(value)
    if not path.is_absolute():
        raise ProtocolError(f"{label} must be an absolute path")
    path = path.resolve(strict=False)
    if kind == "file" and (path.is_symlink() or not path.is_file()):
        raise ProtocolError(f"{label} must be a regular file")
    if kind == "directory" and (path.is_symlink() or not path.is_dir()):
        raise ProtocolError(f"{label} must be a normal directory")
    return path


def _temporary_root(payload: dict[str, Any]) -> Path:
    root = _absolute_path(payload.get("temp_dir"), "temp_dir")
    root.mkdir(parents=True, exist_ok=True)
    if root.is_symlink() or not root.is_dir():
        raise ProtocolError("temp_dir must be a normal directory")
    return root


def _is_reparse_point(path: Path) -> bool:
    try:
        metadata = os.lstat(path)
    except FileNotFoundError:
        return False
    attributes = getattr(metadata, "st_file_attributes", 0)
    reparse_flag = getattr(stat, "FILE_ATTRIBUTE_REPARSE_POINT", 0x400)
    return path.is_symlink() or bool(attributes & reparse_flag)


def _assert_no_reparse_components(root: Path, candidate: Path, label: str) -> None:
    try:
        relative = candidate.relative_to(root)
    except ValueError as exc:
        raise ProtocolError(f"{label} must be inside temp_dir") from exc
    current = root
    if _is_reparse_point(current):
        raise ProtocolError(f"{label} temp_dir must not be a symlink or reparse point")
    for part in relative.parts:
        current = current / part
        if current.exists() and _is_reparse_point(current):
            raise ProtocolError(f"{label} must not traverse a symlink or reparse point")


def _job_path(
    payload: dict[str, Any],
    label: str,
    *,
    kind: str | None = None,
    output: bool = False,
) -> Path:
    root = _temporary_root(payload).resolve(strict=True)
    value = payload.get(label)
    if not isinstance(value, str) or not value:
        raise ProtocolError(f"{label} must be a non-empty absolute path")
    raw = Path(value)
    if not raw.is_absolute():
        raise ProtocolError(f"{label} must be an absolute path")
    lexical = Path(os.path.abspath(raw))
    try:
        lexical.relative_to(root)
    except ValueError as exc:
        raise ProtocolError(f"{label} must be inside temp_dir") from exc
    _assert_no_reparse_components(root, lexical, label)
    resolved = lexical.resolve(strict=False)
    try:
        resolved.relative_to(root)
    except ValueError as exc:
        raise ProtocolError(f"{label} must be inside temp_dir") from exc
    if output:
        output_root = root / "output"
        try:
            resolved.relative_to(output_root)
        except ValueError as exc:
            raise ProtocolError(f"{label} must be inside temp_dir/output") from exc
    if kind == "file" and not resolved.is_file():
        raise ProtocolError(f"{label} must be a regular file")
    if kind == "directory" and not resolved.is_dir():
        raise ProtocolError(f"{label} must be a normal directory")
    return resolved


def _read_project_json(path: Path) -> dict[str, Any]:
    if _is_reparse_point(path) or not path.is_file():
        raise ProtocolError("project_path must be a regular file", "BAD_JSON")
    raw = path.read_bytes()
    if len(raw) > MAX_PROJECT_JSON_BYTES:
        raise ProtocolError("project JSON exceeds 8 MiB", "BAD_JSON")
    try:
        text = raw.decode("utf-8")
    except UnicodeDecodeError as exc:
        raise ProtocolError("project JSON is not valid UTF-8", "BAD_JSON") from exc
    try:
        value = json.loads(
            text,
            object_pairs_hook=_object_without_duplicates,
            parse_constant=_reject_constant,
        )
    except json.JSONDecodeError as exc:
        raise ProtocolError(
            f"project JSON is not valid JSON: {exc.msg}",
            "BAD_JSON",
        ) from exc
    if not isinstance(value, dict):
        raise ProtocolError("project JSON root must be an object", "BAD_JSON")
    _assert_finite_json(value)
    return value


def _assert_finite_json(value: Any) -> None:
    if isinstance(value, float) and not math.isfinite(value):
        raise ProtocolError("project JSON contains a non-finite number", "BAD_JSON")
    if isinstance(value, list):
        for item in value:
            _assert_finite_json(item)
    elif isinstance(value, dict):
        for item in value.values():
            _assert_finite_json(item)


def _safe_token(value: Any, label: str) -> str:
    if not isinstance(value, str) or not SAFE_TOKEN.fullmatch(value):
        raise ProtocolError(f"{label} must contain only letters, digits, or underscores")
    return value


def _safe_base_key(value: Any) -> str:
    if not isinstance(value, str) or not SAFE_BASE_KEY.fullmatch(value):
        raise ProtocolError("base_key is invalid")
    return value


def _finite_number(value: Any, label: str, *, minimum: float | None = None) -> float:
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        raise ProtocolError(f"{label} must be a finite number")
    number = float(value)
    if not math.isfinite(number) or (minimum is not None and number < minimum):
        raise ProtocolError(f"{label} must be a finite number >= {minimum}")
    return number


def _positive_integer(value: Any, label: str, maximum: int | None = None) -> int:
    if isinstance(value, bool) or not isinstance(value, int) or value <= 0:
        raise ProtocolError(f"{label} must be a positive integer")
    if maximum is not None and value > maximum:
        raise ProtocolError(f"{label} must be at most {maximum}")
    return value


def _parse_canvas(value: Any) -> str:
    if not isinstance(value, str):
        raise ProtocolError("canvas must use WxH")
    match = CANVAS.fullmatch(value)
    if not match:
        raise ProtocolError("canvas must use WxH")
    width, height = int(match.group(1)), int(match.group(2))
    if not (16 <= width <= 2048 and 16 <= height <= 2048):
        raise ProtocolError("canvas dimensions must be in 16..2048")
    return f"{width}x{height}"


def _canvas_axes(canvas: str) -> tuple[int, int]:
    match = CANVAS.fullmatch(canvas)
    if not match:
        raise ProtocolError("canvas must use WxH")
    return int(match.group(1)), int(match.group(2))


def _extension_steps(canvas: str) -> set[int]:
    return EXT_STEPS_BY_CANVAS.get(_canvas_axes(canvas), {0})


def _parse_ext(value: Any, canvas: str) -> list[int]:
    allowed = _extension_steps(canvas)
    if (
        not isinstance(value, list)
        or len(value) != 3
        or any(
            isinstance(item, bool) or not isinstance(item, int) or item not in allowed
            for item in value
        )
    ):
        steps = "/".join(str(item) for item in sorted(allowed))
        raise ProtocolError(f"ext must be [L,R,T] using {steps}")
    return value


def _canvas_arguments(payload: dict[str, Any]) -> list[str]:
    canvas = _parse_canvas(payload.get("canvas", "32x32"))
    fixed_canvas = payload.get("fixed_canvas", False)
    if not isinstance(fixed_canvas, bool):
        raise ProtocolError("fixed_canvas must be boolean")
    ext = _parse_ext(payload["ext"], canvas) if "ext" in payload else None
    if ext is not None:
        if payload.get("fixed_canvas") is False and "fixed_canvas" in payload:
            raise ProtocolError("extended canvas requires fixed_canvas")
        width, height = _canvas_axes(canvas)
        canvas = f"{width + ext[0] + ext[1]}x{height + ext[2]}"
        fixed_canvas = True
    arguments = ["--canvas", canvas]
    if fixed_canvas:
        arguments.append("--fixed-canvas")
    if "scale" in payload:
        scale = _finite_number(payload["scale"], "scale", minimum=0.0)
        if scale <= 0:
            raise ProtocolError("scale must be greater than zero")
        if not fixed_canvas:
            raise ProtocolError("scale requires fixed_canvas")
        arguments.extend(["--scale", str(scale)])
    return arguments


def _run_cli(action: Callable[[list[str] | None], Any], arguments: list[str]) -> tuple[int, str]:
    standard_output = io.StringIO()
    standard_error = io.StringIO()
    try:
        with contextlib.redirect_stdout(standard_output), contextlib.redirect_stderr(
            standard_error
        ):
            result = action(arguments)
    except SystemExit as exc:
        code = exc.code if isinstance(exc.code, int) else 1
        raise ProtocolError(
            standard_error.getvalue().strip() or f"module exited with code {code}",
            "MODULE_FAILED",
        ) from exc
    except ProtocolError:
        raise
    except Exception as exc:
        raise ProtocolError(
            str(exc) or exc.__class__.__name__,
            "MODULE_FAILED",
        ) from exc
    code = 0 if result is None else int(result)
    if code != 0:
        detail = standard_error.getvalue().strip() or standard_output.getvalue().strip()
        raise ProtocolError(detail or f"module exited with code {code}", "MODULE_FAILED")
    return code, standard_output.getvalue()


def _read_result(path: Path) -> dict[str, Any]:
    try:
        value = json.loads(
            path.read_text(encoding="utf-8"),
            object_pairs_hook=_object_without_duplicates,
            parse_constant=_reject_constant,
        )
    except (OSError, json.JSONDecodeError) as exc:
        raise ProtocolError("module did not write a valid JSON result", "MODULE_FAILED") from exc
    if not isinstance(value, dict):
        raise ProtocolError("module JSON result must be an object", "MODULE_FAILED")
    return value


def _copy_to_descriptor(source: Path, descriptor: int) -> None:
    with source.open("rb") as source_file, os.fdopen(descriptor, "wb") as target:
        shutil.copyfileobj(source_file, target)
        target.flush()
        os.fsync(target.fileno())


def _sibling_copy(source: Path, destination: Path, suffix: str) -> Path:
    destination.parent.mkdir(parents=True, exist_ok=True)
    descriptor, temporary_name = tempfile.mkstemp(
        prefix=f".{destination.name}.",
        suffix=suffix,
        dir=destination.parent,
    )
    temporary = Path(temporary_name)
    try:
        _copy_to_descriptor(source, descriptor)
    except Exception:
        temporary.unlink(missing_ok=True)
        raise
    return temporary


def _publish_files(
    publications: list[tuple[Path, Path]],
    transaction_root: Path,
) -> None:
    if not publications:
        raise ProtocolError("validated command produced no files", "MODULE_FAILED")
    destinations = [destination for _source, destination in publications]
    if len({str(path).casefold() for path in destinations}) != len(destinations):
        raise ProtocolError("publication contains duplicate destinations", "INTERNAL_ERROR")

    for source, destination in publications:
        if source.is_symlink() or not source.is_file():
            raise ProtocolError("staged publication source must be a regular file")
        if destination.exists() and (destination.is_symlink() or not destination.is_file()):
            raise ProtocolError("publication destination must be a regular file")

    transaction_root.mkdir(parents=True, exist_ok=True)
    backups = transaction_root / "backups"
    backups.mkdir()
    records: list[dict[str, Any]] = []
    created_directories: set[Path] = set()
    install_temporaries: set[Path] = set()

    try:
        for index, (source, destination) in enumerate(publications):
            backup = None
            if destination.exists():
                backup = backups / f"{index:04d}.bak"
                descriptor = os.open(
                    backup,
                    os.O_WRONLY | os.O_CREAT | os.O_EXCL,
                    0o600,
                )
                _copy_to_descriptor(destination, descriptor)
            missing: list[Path] = []
            cursor = destination.parent
            while not cursor.exists():
                missing.append(cursor)
                cursor = cursor.parent
            for directory in reversed(missing):
                directory.mkdir()
                created_directories.add(directory)
            records.append(
                {
                    "source": source,
                    "destination": destination,
                    "backup": backup,
                    "published": False,
                }
            )

        for record in records:
            temporary = _sibling_copy(
                record["source"],
                record["destination"],
                ".publish.tmp",
            )
            install_temporaries.add(temporary)
            os.replace(temporary, record["destination"])
            install_temporaries.discard(temporary)
            record["published"] = True
    except Exception as publish_error:
        rollback_errors: list[str] = []
        for record in reversed(records):
            if not record["published"]:
                continue
            destination = record["destination"]
            backup = record["backup"]
            try:
                if backup is None:
                    if destination.exists():
                        if destination.is_symlink() or not destination.is_file():
                            raise OSError("new destination changed type during rollback")
                        destination.unlink()
                else:
                    restore = _sibling_copy(backup, destination, ".rollback.tmp")
                    install_temporaries.add(restore)
                    os.replace(restore, destination)
                    install_temporaries.discard(restore)
            except Exception as rollback_error:
                rollback_errors.append(f"{destination}: {rollback_error}")
        for directory in sorted(
            created_directories,
            key=lambda item: len(item.parts),
            reverse=True,
        ):
            try:
                directory.rmdir()
            except OSError:
                pass
        detail = str(publish_error) or publish_error.__class__.__name__
        if rollback_errors:
            detail += "; rollback failed: " + "; ".join(rollback_errors)
        raise ProtocolError(
            f"publication failed and was rolled back: {detail}",
            "PUBLISH_FAILED",
        ) from publish_error
    finally:
        for temporary in install_temporaries:
            temporary.unlink(missing_ok=True)


def _tree_publications(staged_root: Path, destination_root: Path) -> list[tuple[Path, Path]]:
    if staged_root.is_symlink() or not staged_root.is_dir():
        raise ProtocolError("staged output directory is missing", "MODULE_FAILED")
    publications: list[tuple[Path, Path]] = []
    for source in sorted(staged_root.rglob("*"), key=lambda item: item.as_posix()):
        if source.is_symlink():
            raise ProtocolError("staged output must not contain symlinks", "MODULE_FAILED")
        if source.is_file():
            publications.append(
                (source, destination_root / source.relative_to(staged_root))
            )
    return publications


def _slice_sheet(payload: dict[str, Any], emit: Emit) -> dict[str, Any]:
    required = {"temp_dir", "out_dir", "name_prefix", "state"}
    optional = {
        "sheet",
        "frames_dir",
        "count",
        "cols",
        "rows",
        "split_mode",
        "overlap_x",
        "overlap_y",
        "neighbor_pad",
        "attack_min_width",
        "canvas",
        "min_margin",
        "fixed_canvas",
        "scale",
        "mode",
        "boundary_alpha_limit",
        "source",
        "ext",
    }
    _expect_fields(payload, required, optional)
    has_sheet = "sheet" in payload
    has_frames = "frames_dir" in payload
    if has_sheet == has_frames:
        raise ProtocolError("set exactly one of sheet or frames_dir")
    temp_root = _temporary_root(payload)
    out_dir = _absolute_path(payload["out_dir"], "out_dir")
    name_prefix = _safe_token(payload["name_prefix"], "name_prefix")
    state = _safe_token(payload["state"], "state")
    arguments: list[str] = []
    if has_sheet:
        sheet = _absolute_path(payload["sheet"], "sheet", kind="file")
        count = _positive_integer(payload.get("count"), "count", 64)
        arguments.extend(["--sheet", str(sheet), "--count", str(count)])
    else:
        frames_dir = _absolute_path(payload["frames_dir"], "frames_dir", kind="directory")
        arguments.extend(["--frames-dir", str(frames_dir)])
        if "count" in payload:
            arguments.extend(
                ["--count", str(_positive_integer(payload["count"], "count", 500))]
            )
    arguments.extend(
        [
            "--out-dir",
            str(out_dir),
            "--name-prefix",
            name_prefix,
            "--state",
            state,
        ]
    )
    rows = payload.get("rows", 1)
    cols = payload.get("cols")
    if isinstance(rows, bool) or not isinstance(rows, int) or not 1 <= rows <= 8:
        raise ProtocolError("rows must be an integer in 1..8")
    arguments.extend(["--rows", str(rows)])
    if cols is not None:
        arguments.extend(["--cols", str(_positive_integer(cols, "cols", 64))])
    split_mode = payload.get("split_mode", "cells")
    if split_mode not in {"cells", "components", "overlap", "overlap-clean", "bodyaware"}:
        raise ProtocolError("split_mode is unsupported")
    mode = payload.get("mode", "standard")
    if mode not in {"standard", "attack-overflow", "fixed-scale-overflow"}:
        raise ProtocolError("mode is unsupported")
    arguments.extend(["--split-mode", split_mode, "--mode", mode])
    for field, flag in (
        ("overlap_x", "--overlap-x"),
        ("overlap_y", "--overlap-y"),
        ("neighbor_pad", "--neighbor-pad"),
        ("attack_min_width", "--attack-min-width"),
        ("min_margin", "--min-margin"),
        ("boundary_alpha_limit", "--boundary-alpha-limit"),
    ):
        if field in payload:
            value = payload[field]
            if isinstance(value, bool) or not isinstance(value, int) or value < 0:
                raise ProtocolError(f"{field} must be a non-negative integer")
            arguments.extend([flag, str(value)])
    if "source" in payload:
        source = _absolute_path(payload["source"], "source", kind="file")
        arguments.extend(["--source", str(source)])
    arguments.extend(_canvas_arguments(payload))

    with tempfile.TemporaryDirectory(prefix="slice-", dir=temp_root) as temporary:
        work = Path(temporary)
        staged_out = work / "output"
        result_path = work / "result.json"
        out_index = arguments.index("--out-dir") + 1
        arguments[out_index] = str(staged_out)
        arguments.extend(
            [
                "--preview",
                str(work / "preview.png"),
                "--validation",
                str(work / "validation.tsv"),
                "--json",
                str(result_path),
            ]
        )
        if has_sheet:
            arguments.extend(["--alpha-sheet", str(work / "alpha.png")])
        emit(
            {
                "phase": "slicing",
                "current": 0,
                "total": 1,
                "message": state,
            }
        )
        _run_cli(sheet_slicer.main, arguments)
        result = _read_result(result_path)
        _publish_files(
            _tree_publications(staged_out, out_dir),
            work / "publication",
        )
        result["base_dir"] = out_dir.name
        emit(
            {
                "phase": "slicing",
                "current": 1,
                "total": 1,
                "message": state,
            }
        )
        return result


def parse_import_sheet(
    relative_path: str,
    state_words: tuple[str, ...] | list[str] = DEFAULT_STATES,
) -> dict[str, str] | None:
    if not isinstance(relative_path, str) or "\\" in relative_path:
        return None
    parts = PurePosixPath(relative_path).parts
    if len(parts) != 3 or parts[0] != "Raw_Sheet":
        return None
    name, leaf = parts[1], parts[2]
    if not SAFE_HERO_NAME.fullmatch(name):
        return None
    prefix = f"{name}_"
    if not leaf.startswith(prefix) or not leaf.endswith(".png"):
        return None
    state = leaf[len(prefix) : -4]
    if re.search(r"(?:_sheet)?_v[0-9]+$", state, flags=re.IGNORECASE):
        return None
    allowed = {item for item in state_words if SAFE_TOKEN.fullmatch(item)}
    if state not in allowed:
        return None
    return {
        "name": name,
        "base_key": f"hero/{name}",
        "state": state,
        "rel": relative_path,
    }


def discover_hero_sheets(
    import_root: Path,
    name: str,
    state_words: tuple[str, ...] | list[str] = DEFAULT_STATES,
) -> list[dict[str, str]]:
    if not SAFE_HERO_NAME.fullmatch(name):
        raise ProtocolError("name must be lowercase pinyin tokens")
    raw_root = import_root / "Raw_Sheet"
    hero_root = raw_root / name
    if hero_root.is_symlink() or not hero_root.is_dir():
        return []
    discovered: list[dict[str, str]] = []
    for child in sorted(hero_root.iterdir(), key=lambda item: item.name):
        if child.name.startswith(".") or child.is_symlink() or not child.is_file():
            continue
        relative = PurePosixPath("Raw_Sheet", name, child.name).as_posix()
        parsed = parse_import_sheet(relative, state_words)
        if parsed is not None:
            discovered.append(parsed)
    return sorted(discovered, key=lambda item: item["state"])


def _load_ext_map(
    import_root: Path,
    name: str,
    states: set[str],
    canvas: str,
) -> dict[str, list[int]]:
    path = import_root / "Raw_Sheet" / name / "_ext.json"
    if not path.exists():
        return {}
    if path.is_symlink() or not path.is_file():
        raise ProtocolError("_ext.json must be a regular file")
    value = _read_result(path)
    result: dict[str, list[int]] = {}
    for state, ext in value.items():
        if state not in states:
            raise ProtocolError(f"_ext.json contains unknown state {state}")
        result[state] = _parse_ext(ext, canvas)
    return result


def _output_dir(
    output_root: Path,
    base_key: str,
    *,
    create: bool = True,
) -> tuple[Path, str]:
    relative = PurePosixPath(base_key)
    output = output_root.joinpath(*relative.parent.parts)
    if create:
        output.mkdir(parents=True, exist_ok=True)
    if output.exists() and (output.is_symlink() or not output.is_dir()):
        raise ProtocolError("output directory must be a normal directory")
    return output, relative.name


def _write_canvas_sidecar(
    out_dir: Path,
    leaf: str,
    base_key: str,
    state: str,
    canvas: tuple[int, int],
    ext: list[int],
) -> None:
    path = out_dir / f"{leaf}.{state}.canvas.json"
    atomic_write_json(
        path,
        {
            "version": 2,
            "base_key": base_key,
            "state": state,
            "canvas": list(canvas),
            "ext": ext,
        },
    )


def _import_hero(payload: dict[str, Any], emit: Emit) -> dict[str, Any]:
    _expect_fields(
        payload,
        {"temp_dir", "import_root", "output_root", "name"},
        {"base_key", "canvas", "states"},
    )
    temp_root = _temporary_root(payload)
    import_root = _absolute_path(payload["import_root"], "import_root", kind="directory")
    output_root = _absolute_path(payload["output_root"], "output_root")
    name = payload["name"]
    if not isinstance(name, str) or not SAFE_HERO_NAME.fullmatch(name):
        raise ProtocolError("name must be lowercase pinyin tokens")
    base_key = _safe_base_key(payload.get("base_key", f"hero/{name}"))
    canvas = _parse_canvas(payload.get("canvas", "32x32"))
    logical_canvas = _canvas_axes(canvas)
    state_words: tuple[str, ...] | list[str] = DEFAULT_STATES
    if "states" in payload:
        states = payload["states"]
        if (
            not isinstance(states, list)
            or not states
            or any(not isinstance(item, str) or not SAFE_TOKEN.fullmatch(item) for item in states)
            or len(set(states)) != len(states)
        ):
            raise ProtocolError("states must be a unique non-empty list of safe state names")
        state_words = states
    sheets = discover_hero_sheets(import_root, name, state_words)
    if not sheets:
        raise ProtocolError("hero has no discovered Raw_Sheet files", "NOT_FOUND")
    discovered_states = {sheet["state"] for sheet in sheets}
    missing_states = [state for state in state_words if state not in discovered_states]
    if missing_states:
        raise ProtocolError(
            "hero is missing required Raw_Sheet states: " + ", ".join(missing_states),
            "NOT_FOUND",
        )
    ext_map = _load_ext_map(
        import_root,
        name,
        {sheet["state"] for sheet in sheets},
        canvas,
    )
    final_out_dir, leaf = _output_dir(output_root, base_key, create=False)
    probed: dict[str, float] = {}
    results: dict[str, dict[str, Any]] = {}

    with tempfile.TemporaryDirectory(prefix="hero-import-", dir=temp_root) as temporary:
        work = Path(temporary)
        prepared_root = work / "prepared"
        prepared_root.mkdir()
        staged_root = work / "staged"
        out_dir, _leaf = _output_dir(staged_root, base_key)
        total = len(sheets)
        emit({"phase": "measuring", "current": 0, "total": total, "message": ""})
        for index, sheet in enumerate(sheets):
            state = sheet["state"]
            try:
                state_dir = prepared_root / state
                paths = sheet_slicer.prepare_component_frames(
                    import_root / PurePosixPath(sheet["rel"]),
                    state_dir,
                    count=HERO_STATE_FRAME_COUNT,
                )
                cells = sheet_slicer.load_frame_directory(state_dir, HERO_STATE_FRAME_COUNT)
                physical_canvas = logical_canvas
                if state in ext_map:
                    left, right, top = ext_map[state]
                    physical_canvas = (
                        logical_canvas[0] + left + right,
                        logical_canvas[1] + top,
                    )
                min_margin = sheet_slicer.default_min_margin(physical_canvas)
                probed[state] = sheet_slicer.measure_fixed_canvas_scale(
                    cells,
                    physical_canvas,
                    min_margin,
                )
            except Exception as exc:
                results[state] = {
                    "state": state,
                    "rel": sheet["rel"],
                    "ext": ext_map.get(state, [0, 0, 0]),
                    "ok": False,
                    "frames": 0,
                    "error": str(exc),
                }
            emit(
                {
                    "phase": "measuring",
                    "current": index + 1,
                    "total": total,
                    "message": state,
                }
            )

        global_scale = min(probed.values()) if probed else None
        emit({"phase": "importing", "current": 0, "total": total, "message": ""})
        for index, sheet in enumerate(sheets):
            state = sheet["state"]
            if state in probed and global_scale is not None:
                request = {
                    "temp_dir": str(temp_root),
                    "frames_dir": str(prepared_root / state),
                    "out_dir": str(out_dir),
                    "name_prefix": leaf,
                    "state": state,
                    "count": HERO_STATE_FRAME_COUNT,
                    "mode": "standard",
                    "canvas": canvas,
                    "fixed_canvas": True,
                    "scale": global_scale,
                }
                if state in ext_map:
                    request["ext"] = ext_map[state]
                try:
                    result = _slice_sheet(request, lambda _update: None)
                    ok = result.get("all_passed") is True
                    results[state] = {
                        "state": state,
                        "rel": sheet["rel"],
                        "ext": ext_map.get(state, [0, 0, 0]),
                        "ok": ok,
                        "frames": len(result.get("frames", [])),
                        "error": None if ok else "frame validation did not pass",
                    }
                    if ok and state in ext_map:
                        _write_canvas_sidecar(
                            out_dir,
                            leaf,
                            base_key,
                            state,
                            logical_canvas,
                            ext_map[state],
                        )
                except Exception as exc:
                    results[state] = {
                        "state": state,
                        "rel": sheet["rel"],
                        "ext": ext_map.get(state, [0, 0, 0]),
                        "ok": False,
                        "frames": 0,
                        "error": str(exc),
                    }
            emit(
                {
                    "phase": "importing",
                    "current": index + 1,
                    "total": total,
                    "message": state,
                }
            )

        ordered = [results[sheet["state"]] for sheet in sheets]
        imported = sum(1 for item in ordered if item["ok"] is True)
        if imported == len(ordered):
            _publish_files(
                _tree_publications(out_dir, final_out_dir),
                work / "publication",
            )
    return {
        "ok": imported == len(ordered),
        "name": name,
        "base_key": base_key,
        "canvas": list(logical_canvas),
        "imported": imported,
        "scale": global_scale,
        "results": ordered,
    }


def _import_video(payload: dict[str, Any], emit: Emit) -> dict[str, Any]:
    _expect_fields(
        payload,
        {
            "temp_dir",
            "video",
            "out_dir",
            "name_prefix",
            "state",
        },
        {"fps", "step", "start", "end", "max_frames", "canvas"},
    )
    temp_root = _temporary_root(payload)
    video = _absolute_path(payload["video"], "video", kind="file")
    if video.suffix.lower() not in {".mp4", ".mov", ".webm", ".gif"}:
        raise ProtocolError("video must be .mp4, .mov, .webm, or .gif")
    out_dir = _absolute_path(payload["out_dir"], "out_dir")
    name_prefix = _safe_token(payload["name_prefix"], "name_prefix")
    state = _safe_token(payload["state"], "state")
    has_fps = "fps" in payload
    has_step = "step" in payload
    if has_fps == has_step:
        raise ProtocolError("set exactly one of fps or step")
    fps = None
    step = None
    if has_fps:
        fps = _finite_number(payload["fps"], "fps", minimum=0.0)
        if not 0 < fps <= 240:
            raise ProtocolError("fps must be greater than zero and at most 240")
    else:
        step = _positive_integer(payload["step"], "step", 1_000_000)
    start = _finite_number(payload.get("start", 0.0), "start", minimum=0.0)
    end = None
    if "end" in payload:
        end = _finite_number(payload["end"], "end", minimum=0.0)
        if end <= start:
            raise ProtocolError("end must be greater than start")
    max_frames = _positive_integer(payload.get("max_frames", 500), "max_frames", 500)
    canvas = _parse_canvas(payload.get("canvas", "64x64"))

    with tempfile.TemporaryDirectory(prefix="video-", dir=temp_root) as temporary:
        work = Path(temporary)
        frames_dir = work / "frames"
        staged_out = work / "normalized"
        emit(
            {
                "phase": "extracting",
                "current": 0,
                "total": 2,
                "message": video.name,
            }
        )
        extracted = video_extract.extract_frames(
            argparse.Namespace(
                video=str(video),
                out_dir=str(frames_dir),
                fps=fps,
                step=step,
                start=start,
                end=end,
                max_frames=max_frames,
            )
        )
        emit(
            {
                "phase": "extracting",
                "current": 1,
                "total": 2,
                "message": f"{extracted['frames']} frames",
            }
        )
        if (
            type(extracted.get("frames")) is not int
            or extracted["frames"] <= 0
        ):
            raise ProtocolError("video extraction produced no frames", "IMPORT_FAILED")
        emit(
            {
                "phase": "normalizing",
                "current": 1,
                "total": 2,
                "message": state,
            }
        )
        result = _slice_sheet(
            {
                "temp_dir": str(work),
                "frames_dir": str(frames_dir),
                "out_dir": str(staged_out),
                "name_prefix": name_prefix,
                "state": state,
                "count": extracted["frames"],
                "canvas": canvas,
                "fixed_canvas": True,
            },
            lambda _update: None,
        )
        _publish_files(
            _tree_publications(staged_out, out_dir),
            work / "publication",
        )
        emit(
            {
                "phase": "normalizing",
                "current": 2,
                "total": 2,
                "message": state,
            }
        )
        return {
            "ok": result.get("all_passed") is True,
            "state": state,
            "extracted": extracted,
            "result": result,
        }


def _resize_frames(payload: dict[str, Any], emit: Emit) -> dict[str, Any]:
    _expect_fields(
        payload,
        {"temp_dir", "frames", "out_dir", "canvas"},
        {"content_scale", "content_height", "min_margin", "resample"},
    )
    temp_root = _temporary_root(payload)
    frames = payload["frames"]
    if not isinstance(frames, list) or not frames:
        raise ProtocolError("frames must be a non-empty list")
    paths = [_absolute_path(item, "frame", kind="file") for item in frames]
    has_scale = "content_scale" in payload
    has_height = "content_height" in payload
    if has_scale == has_height:
        raise ProtocolError("set exactly one of content_scale or content_height")
    content_scale = (
        _finite_number(payload["content_scale"], "content_scale", minimum=0.0)
        if has_scale
        else None
    )
    if content_scale is not None and content_scale <= 0:
        raise ProtocolError("content_scale must be greater than zero")
    content_height = (
        _positive_integer(payload["content_height"], "content_height")
        if has_height
        else None
    )
    canvas_text = _parse_canvas(payload["canvas"])
    canvas = frame_resize.parse_canvas(canvas_text)
    min_margin = payload.get("min_margin", frame_resize.default_min_margin(canvas))
    if isinstance(min_margin, bool) or not isinstance(min_margin, int):
        raise ProtocolError("min_margin must be an integer")
    resample = payload.get("resample")
    if resample not in {None, "nearest", "lanczos"}:
        raise ProtocolError("resample is unsupported")
    out_dir = _absolute_path(payload["out_dir"], "out_dir")
    emit({"phase": "resizing", "current": 0, "total": 1, "message": ""})
    loaded = frame_resize.load_frames(paths)
    scale = frame_resize.choose_scale(loaded, content_scale, content_height)
    with tempfile.TemporaryDirectory(prefix="resize-", dir=temp_root) as temporary:
        work = Path(temporary)
        staged_out = work / "output"
        result = frame_resize.resize_group(
            loaded,
            canvas,
            scale,
            min_margin,
            resample,
            staged_out,
        )
        _publish_files(
            _tree_publications(staged_out, out_dir),
            work / "publication",
        )
    emit({"phase": "resizing", "current": 1, "total": 1, "message": ""})
    return result


def _flatten_frames(payload: dict[str, Any], emit: Emit) -> dict[str, Any]:
    _expect_fields(
        payload,
        {"temp_dir", "plan", "out_dir", "name_prefix", "state"},
    )
    temp_root = _temporary_root(payload)
    plan = _absolute_path(payload["plan"], "plan", kind="file")
    out_dir = _absolute_path(payload["out_dir"], "out_dir")
    name_prefix = _safe_token(payload["name_prefix"], "name_prefix")
    state = _safe_token(payload["state"], "state")
    frames = frame_compositor.read_plan(plan)
    emit({"phase": "flattening", "current": 0, "total": 1, "message": state})
    with tempfile.TemporaryDirectory(prefix="flatten-", dir=temp_root) as temporary:
        work = Path(temporary)
        staged_out = work / "output"
        result = frame_compositor.write_outputs(
            frames,
            staged_out,
            name_prefix,
            state,
        )
        _publish_files(
            _tree_publications(staged_out, out_dir),
            work / "publication",
        )
    emit({"phase": "flattening", "current": 1, "total": 1, "message": state})
    return result


def _string_list(value: Any, label: str) -> list[str]:
    if not isinstance(value, list) or any(not isinstance(item, str) for item in value):
        raise ProtocolError(f"{label} must be a list of strings")
    return value


def _export_main_bundle(payload: dict[str, Any], emit: Emit) -> dict[str, Any]:
    _expect_fields(
        payload,
        {
            "temp_dir",
            "project_path",
            "assets_root",
            "output_path",
        },
    )
    project_path = _job_path(payload, "project_path", kind="file")
    assets_root = _job_path(payload, "assets_root", kind="directory")
    output_path = _job_path(payload, "output_path", output=True)
    project = _read_project_json(project_path)
    base_key = project.get("base_key", "")
    emit({"phase": "packing", "current": 0, "total": 1, "message": str(base_key)})
    report = anim_packer.compile_main_project(
        project,
        assets_root,
        output_path,
    )
    emit({"phase": "packing", "current": 1, "total": 1, "message": str(base_key)})
    return report


def _export_vfx_bundles(payload: dict[str, Any], emit: Emit) -> dict[str, Any]:
    _expect_fields(
        payload,
        {
            "temp_dir",
            "project_path",
            "assets_root",
            "selected_vfx_ids",
            "output_root",
        },
    )
    project_path = _job_path(payload, "project_path", kind="file")
    assets_root = _job_path(payload, "assets_root", kind="directory")
    output_root = _job_path(payload, "output_root", output=True)
    selected = payload["selected_vfx_ids"]
    if not isinstance(selected, list) or not selected:
        raise ProtocolError("selected_vfx_ids must be a non-empty list")
    project = _read_project_json(project_path)
    emit(
        {
            "phase": "packing_vfx",
            "current": 0,
            "total": len(selected),
            "message": "",
        }
    )
    reports = anim_packer.compile_vfx_projects(
        project,
        assets_root,
        selected,
        output_root,
    )
    emit(
        {
            "phase": "packing_vfx",
            "current": len(selected),
            "total": len(selected),
            "message": "",
        }
    )
    return {
        "bundles": reports,
        "all_ok": all(item.get("all_ok") is True for item in reports),
    }


def _verify_bundle(payload: dict[str, Any], emit: Emit) -> dict[str, Any]:
    _expect_fields(payload, {"bundle"}, {"expected_base_key"})
    bundle = _absolute_path(payload["bundle"], "bundle", kind="file")
    expected_base_key = payload.get("expected_base_key")
    if expected_base_key is not None:
        if not isinstance(expected_base_key, str):
            raise ProtocolError("expected_base_key must be a string")
        if expected_base_key.startswith("hero/"):
            expected_base_key = _safe_base_key(expected_base_key)
        elif not re.fullmatch(r"vfx/[a-z0-9_]+", expected_base_key):
            raise ProtocolError("expected_base_key must be hero/<id> or vfx/<id>")
    emit({"phase": "verifying", "current": 0, "total": 1, "message": bundle.name})
    report = anim_packer.verify_bundle(bundle, expected_base_key=expected_base_key)
    emit({"phase": "verifying", "current": 1, "total": 1, "message": bundle.name})
    return report


def _regenerate_manifest(payload: dict[str, Any], emit: Emit) -> dict[str, Any]:
    _expect_fields(payload, {"temp_dir", "game_root"})
    temp_root = _temporary_root(payload)
    game_root = _absolute_path(payload["game_root"], "game_root", kind="directory")
    emit({"phase": "manifest", "current": 0, "total": 1, "message": ""})
    with tempfile.TemporaryDirectory(prefix="manifest-", dir=temp_root) as temporary:
        work = Path(temporary)
        staged_manifest = work / "manifest.json"
        report = regenerate(game_root, staged_manifest)
        final_manifest = game_root / "manifest.json"
        _publish_files(
            [(staged_manifest, final_manifest)],
            work / "publication",
        )
        report["path"] = str(final_manifest)
    emit({"phase": "manifest", "current": 1, "total": 1, "message": ""})
    return report


def _ping(payload: dict[str, Any], emit: Emit) -> dict[str, Any]:
    _expect_fields(payload, set())
    return {
        "worker": WORKER_NAME,
        "protocol_version": PROTOCOL_VERSION,
        "commands": list(COMMAND_NAMES),
    }


HANDLERS: dict[str, Handler] = {
    "ping": _ping,
    "slice_sheet": _slice_sheet,
    "import_hero": _import_hero,
    "import_video": _import_video,
    "resize_frames": _resize_frames,
    "flatten_frames": _flatten_frames,
    "export_main_bundle": _export_main_bundle,
    "export_vfx_bundles": _export_vfx_bundles,
    "verify_bundle": _verify_bundle,
    "regenerate_manifest": _regenerate_manifest,
}


def dispatch(request: dict[str, Any], emit: Emit) -> dict[str, Any]:
    if not isinstance(request, dict):
        raise ProtocolError("request root must be an object")
    _expect_fields(
        request,
        {"protocol_version", "job_id", "command", "payload"},
        label="request",
    )
    if (
        type(request["protocol_version"]) is not int
        or request["protocol_version"] != PROTOCOL_VERSION
    ):
        raise ProtocolError("unsupported protocol_version", "BAD_VERSION")
    job_id = request["job_id"]
    if not isinstance(job_id, str) or not SAFE_JOB_ID.fullmatch(job_id):
        raise ProtocolError("job_id is invalid")
    command = request["command"]
    if not isinstance(command, str) or command not in HANDLERS:
        raise ProtocolError(f"unsupported command: {command}")
    payload = request["payload"]
    if not isinstance(payload, dict):
        raise ProtocolError("payload must be an object")

    def emit_progress(update: dict[str, object]) -> None:
        if not isinstance(update, dict):
            raise ProtocolError("progress update must be an object", "INTERNAL_ERROR")
        _expect_fields(
            update,
            {"phase", "current", "total", "message"},
            label="progress",
        )
        phase = update["phase"]
        current = update["current"]
        total = update["total"]
        message = update["message"]
        if not isinstance(phase, str) or not phase:
            raise ProtocolError("progress phase must be a non-empty string", "INTERNAL_ERROR")
        if (
            isinstance(current, bool)
            or not isinstance(current, int)
            or isinstance(total, bool)
            or not isinstance(total, int)
            or current < 0
            or total < 0
            or current > total
        ):
            raise ProtocolError("progress current/total are invalid", "INTERNAL_ERROR")
        if not isinstance(message, str):
            raise ProtocolError("progress message must be a string", "INTERNAL_ERROR")
        emit(
            {
                "type": "progress",
                "job_id": job_id,
                "phase": phase,
                "current": current,
                "total": total,
                "message": message,
            }
        )

    result = HANDLERS[command](payload, emit_progress)
    if not isinstance(result, dict):
        raise ProtocolError("command result must be an object", "INTERNAL_ERROR")
    return {
        "protocol_version": PROTOCOL_VERSION,
        "job_id": job_id,
        "ok": True,
        "result": result,
    }


def failure_response(request_path: Path, error: Exception) -> dict[str, Any]:
    protocol_version: Any = PROTOCOL_VERSION
    job_id: Any = "unknown"
    try:
        request = read_strict_json(request_path)
        if type(request.get("protocol_version")) is int:
            protocol_version = request["protocol_version"]
        if isinstance(request.get("job_id"), str) and request["job_id"]:
            job_id = request["job_id"]
    except Exception:
        pass
    code = error.code if isinstance(error, ProtocolError) else "INTERNAL_ERROR"
    message = str(error) or error.__class__.__name__
    return {
        "protocol_version": protocol_version,
        "job_id": job_id,
        "ok": False,
        "error": {
            "code": code,
            "message": message,
        },
    }
