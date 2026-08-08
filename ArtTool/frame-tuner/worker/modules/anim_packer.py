#!/usr/bin/env python3
"""把散帧、anim.json 和 fxmix 侧车编译成 HeroDefense 动画包。"""

from __future__ import annotations

import argparse
import hashlib
import io
import json
import math
import os
import re
import stat
import struct
import sys
import tempfile
from dataclasses import dataclass
from pathlib import Path, PurePosixPath
from typing import Any, Iterable

from PIL import Image

try:
    from . import frame_compositor
except ImportError:
    import frame_compositor


MAGIC = b"HDAN"
CONTAINER_VERSION = 1
DATA_VERSION = 2
MAX_ATLASES = 4
MAX_ATLAS_SIZE = 2048
ATLAS_SIZES = (256, 512, 1024, 2048)
FRAME_GAP = 2
LEGACY_LOGICAL_CANVAS = (64, 64)
EXT_STEPS_BY_CANVAS = {
    (32, 32): {0, 8, 16, 32, 64},
    (64, 64): {0, 16, 32, 64, 128},
}
STATE_RE = re.compile(r"^[A-Za-z0-9_]+$")
RESERVED_STATES = {"__proto__", "constructor", "prototype", "toString"}


class BundleError(ValueError):
    pass


@dataclass
class LoadedFrame:
    path: Path
    image: Image.Image
    pixels: bytes


@dataclass
class PoolFrame:
    cropped: Image.Image
    offset: tuple[int, int]
    pixels: bytes
    source: Path | str


@dataclass(frozen=True)
class CanvasSpec:
    logical_canvas: tuple[int, int]
    ext: tuple[int, int, int]
    hide_hp: bool

    @property
    def source_size(self) -> tuple[int, int]:
        left, right, top = self.ext
        return (
            self.logical_canvas[0] + left + right,
            self.logical_canvas[1] + top,
        )


@dataclass
class AtlasLayout:
    width: int
    height: int
    placements: dict[int, tuple[int, int]]


@dataclass
class AtlasOutput:
    width: int
    height: int
    png: bytes
    used_area: int


def _is_int(value: Any) -> bool:
    return isinstance(value, int) and not isinstance(value, bool)


def _is_number(value: Any) -> bool:
    return (
        isinstance(value, (int, float))
        and not isinstance(value, bool)
        and math.isfinite(float(value))
    )


def _is_safe_base_key(value: Any) -> bool:
    if not isinstance(value, str) or not value:
        return False
    if "\0" in value or "\\" in value or ":" in value:
        return False
    if value.startswith("/") or value.endswith("/") or "//" in value:
        return False
    if value.lower().endswith((".png", ".json")):
        return False
    for part in value.split("/"):
        if not part or part in {".", ".."}:
            return False
        if any(ord(char) < 32 for char in part):
            return False
    return True


def _is_safe_state(value: Any) -> bool:
    return (
        isinstance(value, str)
        and STATE_RE.fullmatch(value) is not None
        and value not in RESERVED_STATES
    )


def _expect_keys(value: dict[str, Any], allowed: set[str], label: str) -> None:
    extra = sorted(set(value) - allowed)
    if extra:
        raise BundleError(f"{label} 含不支持字段：{', '.join(extra)}")


def _object_without_duplicates(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
    result: dict[str, Any] = {}
    for key, value in pairs:
        if key in result:
            raise BundleError(f"JSON 含重复字段：{key}")
        result[key] = value
    return result


def _reject_nonfinite_json(value: str) -> None:
    raise BundleError(f"JSON 不允许 {value}")


def _read_json(path: Path, label: str) -> Any:
    try:
        raw = path.read_bytes()
    except OSError as error:
        raise BundleError(f"无法读取{label}：{path}（{error}）") from error
    if raw.startswith(b"\xef\xbb\xbf"):
        raise BundleError(f"{label}必须为无 BOM UTF-8：{path}")
    try:
        text = raw.decode("utf-8", errors="strict")
        return json.loads(
            text,
            object_pairs_hook=_object_without_duplicates,
            parse_constant=_reject_nonfinite_json,
        )
    except BundleError:
        raise
    except (UnicodeDecodeError, json.JSONDecodeError) as error:
        raise BundleError(f"{label}不是合法 UTF-8 JSON：{path}（{error}）") from error


def _validate_animation(value: Any, expected_base_key: str) -> dict[str, Any]:
    if not isinstance(value, dict):
        raise BundleError("anim.json 根节点必须是对象")
    _expect_keys(value, {"version", "base_key", "states"}, "anim.json")
    if value.get("version") != 1:
        raise BundleError("anim.json version 必须为 1")
    base_key = value.get("base_key")
    if not _is_safe_base_key(base_key):
        raise BundleError("anim.json base_key 非法")
    if base_key != expected_base_key:
        raise BundleError(
            f"anim.json base_key 与 --base-key 不一致：{base_key!r} != {expected_base_key!r}"
        )
    states = value.get("states")
    if not isinstance(states, dict) or not states:
        raise BundleError("anim.json states 必须是非空对象")

    for state, state_value in states.items():
        if not _is_safe_state(state):
            raise BundleError(f"state 名非法：{state!r}")
        if not isinstance(state_value, dict):
            raise BundleError(f"state {state!r} 必须是对象")
        _expect_keys(state_value, {"loop", "frames", "events"}, f"state {state!r}")
        if not isinstance(state_value.get("loop"), bool):
            raise BundleError(f"state {state!r}.loop 必须是 bool")
        frames = state_value.get("frames")
        if not isinstance(frames, list) or not frames:
            raise BundleError(f"state {state!r}.frames 必须是非空数组")
        for index, frame in enumerate(frames):
            if not isinstance(frame, dict):
                raise BundleError(f"state {state!r} frame[{index}] 必须是对象")
            _expect_keys(frame, {"img", "dur"}, f"state {state!r} frame[{index}]")
            if not _is_int(frame.get("img")) or frame["img"] < 0:
                raise BundleError(f"state {state!r} frame[{index}].img 非法")
            if not _is_number(frame.get("dur")) or float(frame["dur"]) <= 0:
                raise BundleError(f"state {state!r} frame[{index}].dur 必须为有限正数")

        events = state_value.get("events", [])
        if not isinstance(events, list):
            raise BundleError(f"state {state!r}.events 必须是数组")
        for index, event in enumerate(events):
            if not isinstance(event, dict):
                raise BundleError(f"state {state!r} event[{index}] 必须是对象")
            _expect_keys(event, {"frame", "name"}, f"state {state!r} event[{index}]")
            timeline_index = event.get("frame")
            if (
                not _is_int(timeline_index)
                or timeline_index < 0
                or timeline_index >= len(frames)
            ):
                raise BundleError(f"state {state!r} event[{index}].frame 越界")
            name = event.get("name")
            if not isinstance(name, str) or not name.strip():
                raise BundleError(f"state {state!r} event[{index}].name 不能为空")
            if name != name.strip():
                raise BundleError(
                    f"state {state!r} event[{index}].name 不得含首尾空白"
                )
    return value


def _validate_fxm_value(
    value: Any,
    expected_base_key: str,
    expected_state: str,
) -> dict[str, Any]:
    if not isinstance(value, dict):
        raise BundleError("fxmix 根节点必须是对象")
    version = value.get("version")
    if version == 1:
        _expect_keys(value, {"version", "base_key", "state", "tracks"}, "fxmix")
    elif version == 2:
        _expect_keys(value, {"version", "base_key", "state", "rows"}, "fxmix")
    else:
        raise BundleError("fxmix version 必须为 1 或 2")
    if value.get("base_key") != expected_base_key:
        raise BundleError("fxmix base_key 与当前动画不一致")
    if value.get("state") != expected_state:
        raise BundleError("fxmix state 与文件名不一致")

    if version == 2:
        rows = value.get("rows")
        if not isinstance(rows, list):
            raise BundleError("fxmix rows 必须是数组")
        for row_index, row in enumerate(rows):
            label = f"fxmix row[{row_index}]"
            if not isinstance(row, dict):
                raise BundleError(f"{label} 必须是对象")
            _expect_keys(
                row,
                {"label", "route", "tag", "order", "stamps"},
                label,
            )
            if not isinstance(row.get("label"), str) or not row["label"].strip():
                raise BundleError(f"{label}.label 不能为空")
            if row["label"] != row["label"].strip():
                raise BundleError(f"{label}.label 不得含首尾空白")
            if row.get("route") not in {"bake", "vfx"}:
                raise BundleError(f"{label}.route 必须为 bake/vfx")
            tag = row.get("tag")
            if not isinstance(tag, str):
                raise BundleError(f"{label}.tag 必须是字符串")
            if row["route"] == "vfx" and not _is_safe_state(tag):
                raise BundleError(f"{label}.tag 必须是安全的非空标签")
            if row["route"] == "bake" and tag and not _is_safe_state(tag):
                raise BundleError(f"{label}.tag 非法")
            if row.get("order") not in {"above", "below"}:
                raise BundleError(f"{label}.order 必须为 above/below")
            stamps = row.get("stamps")
            if not isinstance(stamps, list):
                raise BundleError(f"{label}.stamps 必须是数组")
            previous_at = -1
            for stamp_index, stamp in enumerate(stamps):
                stamp_label = f"{label}.stamps[{stamp_index}]"
                if not isinstance(stamp, dict):
                    raise BundleError(f"{stamp_label} 必须是对象")
                _expect_keys(
                    stamp,
                    {
                        "at", "src", "src_state", "f",
                        "dx", "dy", "sx", "sy", "alpha",
                    },
                    stamp_label,
                )
                at = stamp.get("at")
                if not _is_int(at) or at < 0:
                    raise BundleError(f"{stamp_label}.at 必须是非负整数")
                if at <= previous_at:
                    raise BundleError(f"{label}.stamps.at 必须严格递增且不重复")
                previous_at = at
                source = stamp.get("src")
                source_state = stamp.get("src_state")
                if not isinstance(source, str) or (source and not _is_safe_base_key(source)):
                    raise BundleError(f"{stamp_label}.src 非法")
                if not isinstance(source_state, str):
                    raise BundleError(f"{stamp_label}.src_state 必须是字符串")
                if source and not _is_safe_state(source_state):
                    raise BundleError(f"{stamp_label}.src_state 非法")
                if not _is_int(stamp.get("f")) or stamp["f"] < 0:
                    raise BundleError(f"{stamp_label}.f 必须是非负整数")
                for field in ("dx", "dy", "sx", "sy"):
                    if not _is_number(stamp.get(field)):
                        raise BundleError(f"{stamp_label}.{field} 必须是有限数")
                if not 0.05 <= float(stamp["sx"]) <= 8:
                    raise BundleError(f"{stamp_label}.sx 必须在 0.05..8")
                if not 0.05 <= float(stamp["sy"]) <= 8:
                    raise BundleError(f"{stamp_label}.sy 必须在 0.05..8")
                alpha = stamp.get("alpha")
                if not _is_number(alpha) or not 0 <= float(alpha) <= 1:
                    raise BundleError(f"{stamp_label}.alpha 必须在 0..1")
        return value

    tracks = value.get("tracks")
    if not isinstance(tracks, list):
        raise BundleError("fxmix tracks 必须是数组")
    allowed = {
        "src_base_key",
        "src_state",
        "src_from",
        "start",
        "scale",
        "dx",
        "dy",
        "order",
        "alpha",
    }
    for index, track in enumerate(tracks):
        label = f"fxmix track[{index}]"
        if not isinstance(track, dict):
            raise BundleError(f"{label} 必须是对象")
        _expect_keys(track, allowed, label)
        if not _is_safe_base_key(track.get("src_base_key")):
            raise BundleError(f"{label}.src_base_key 非法")
        if not _is_safe_state(track.get("src_state")):
            raise BundleError(f"{label}.src_state 非法")
        if not _is_int(track.get("src_from")) or track["src_from"] < 0:
            raise BundleError(f"{label}.src_from 必须是非负整数")
        if not _is_int(track.get("start")) or track["start"] < 0:
            raise BundleError(f"{label}.start 必须是非负整数")
        if (
            not _is_number(track.get("scale"))
            or float(track["scale"]) < 0.05
            or float(track["scale"]) > 8
        ):
            raise BundleError(f"{label}.scale 必须在 0.05..8")
        if not _is_number(track.get("dx")) or not _is_number(track.get("dy")):
            raise BundleError(f"{label}.dx/dy 必须是有限数")
        if track.get("order") not in {"above", "below"}:
            raise BundleError(f"{label}.order 必须为 above/below")
        if (
            not _is_number(track.get("alpha"))
            or float(track["alpha"]) < 0
            or float(track["alpha"]) > 1
        ):
            raise BundleError(f"{label}.alpha 必须在 0..1")
    return value


def _require_regular_file(path: Path, label: str) -> Path:
    try:
        file_stat = path.lstat()
    except FileNotFoundError as error:
        raise BundleError(f"{label}不存在：{path}") from error
    except OSError as error:
        raise BundleError(f"无法检查{label}：{path}（{error}）") from error
    if path.is_symlink() or not stat.S_ISREG(file_stat.st_mode):
        raise BundleError(f"{label}必须是普通文件：{path}")
    return path.resolve(strict=True)


def _require_directory(path: Path, label: str) -> Path:
    try:
        file_stat = path.lstat()
    except FileNotFoundError as error:
        raise BundleError(f"{label}不存在：{path}") from error
    except OSError as error:
        raise BundleError(f"无法检查{label}：{path}（{error}）") from error
    if path.is_symlink() or not stat.S_ISDIR(file_stat.st_mode):
        raise BundleError(f"{label}必须是普通目录：{path}")
    return path.resolve(strict=True)


def _is_inside(path: Path, root: Path) -> bool:
    try:
        path.relative_to(root)
        return True
    except ValueError:
        return False


def _derive_art_root(src_dir: Path, base_key: str) -> Path:
    parent_parts = PurePosixPath(base_key).parts[:-1]
    art_root = src_dir
    for _ in parent_parts:
        art_root = art_root.parent
    expected = art_root.joinpath(*parent_parts).resolve(strict=True)
    if expected != src_dir:
        raise BundleError(
            "--src-dir 必须是 base_key 散帧所在目录，"
            f"当前 key={base_key!r}、目录={src_dir}"
        )
    return art_root.resolve(strict=True)


def _source_dir(art_root: Path, base_key: str) -> tuple[Path, str]:
    parts = PurePosixPath(base_key).parts
    directory = art_root.joinpath(*parts[:-1])
    resolved = _require_directory(directory, f"{base_key} 帧目录")
    if not _is_inside(resolved, art_root):
        raise BundleError(f"帧目录越出 art 根：{base_key}")
    return resolved, parts[-1]


def _scan_state_frames(
    directory: Path,
    leaf: str,
    state: str,
) -> list[tuple[int, Path]]:
    pattern = re.compile(
        r"^" + re.escape(leaf) + r"_" + re.escape(state) + r"_([0-9]+)\.png$"
    )
    found: dict[int, Path] = {}
    for entry in sorted(directory.iterdir(), key=lambda item: item.name):
        match = pattern.fullmatch(entry.name)
        if not match:
            continue
        resolved = _require_regular_file(entry, "源帧")
        img = int(match.group(1))
        if img in found:
            raise BundleError(
                f"同一 img 有多个文件：{found[img].name} / {entry.name}"
            )
        found[img] = resolved
    return sorted(found.items())


def _load_rgba(path: Path) -> LoadedFrame:
    source_path = _require_regular_file(path, "PNG 帧")
    try:
        with Image.open(source_path) as source:
            if source.format != "PNG":
                raise BundleError(f"帧文件不是 PNG：{source_path}")
            source.load()
            rgba = source.convert("RGBA")
    except BundleError:
        raise
    except Exception as error:
        raise BundleError(f"PNG 解码失败：{source_path}（{error}）") from error
    return LoadedFrame(source_path, rgba, rgba.tobytes())


class FramePool:
    def __init__(self, logical_canvas: tuple[int, int] | None = None) -> None:
        self.canvas: tuple[int, int] | None = logical_canvas
        self.frames: list[PoolFrame] = []
        self._loaded: dict[Path, LoadedFrame] = {}
        self._hashes: dict[bytes, list[int]] = {}

    def load(self, path: Path) -> LoadedFrame:
        resolved = path.resolve(strict=True)
        cached = self._loaded.get(resolved)
        if cached is None:
            cached = _load_rgba(resolved)
            self._loaded[resolved] = cached
        return cached

    def check_external(self, path: Path) -> None:
        self.load(path)

    def add(
        self,
        path: Path,
        canvas_spec: CanvasSpec | None = None,
    ) -> int:
        loaded = self.load(path)
        if canvas_spec is None and self.canvas is None:
            self.canvas = loaded.image.size
        expected_size = canvas_spec.source_size if canvas_spec else self.canvas
        if loaded.image.size != expected_size:
            raise BundleError(
                "bundle 内帧画布不一致："
                f"{loaded.path.name}={loaded.image.width}x{loaded.image.height}，"
                f"期望 {expected_size[0]}x{expected_size[1]}；"
                "请先用 帧重设.py 统一画布"
            )

        shift = (0, 0)
        canonical = loaded.pixels
        digest_input = struct.pack("<II", loaded.image.width, loaded.image.height)
        if canvas_spec is not None:
            left, _right, top = canvas_spec.ext
            shift = (-left, -top)
            digest_input += struct.pack("<ii", shift[0], shift[1])
            canonical = struct.pack("<ii", shift[0], shift[1]) + canonical
        digest = hashlib.sha256(digest_input + loaded.pixels).digest()
        for existing_index in self._hashes.get(digest, []):
            if self.frames[existing_index].pixels == canonical:
                return existing_index

        alpha_bbox = loaded.image.getchannel("A").getbbox()
        if alpha_bbox is None:
            cropped = Image.new("RGBA", (1, 1), (0, 0, 0, 0))
            offset = shift
        else:
            cropped = loaded.image.crop(alpha_bbox)
            offset = (alpha_bbox[0] + shift[0], alpha_bbox[1] + shift[1])
        frame = PoolFrame(cropped, offset, canonical, loaded.path)
        index = len(self.frames)
        self.frames.append(frame)
        self._hashes.setdefault(digest, []).append(index)
        return index

    def add_rendered(
        self,
        image: Image.Image,
        logical_offset: tuple[int, int],
        source: str,
    ) -> int:
        rgba = image.convert("RGBA")
        alpha_bbox = rgba.getchannel("A").getbbox()
        if alpha_bbox is None:
            cropped = Image.new("RGBA", (1, 1), (0, 0, 0, 0))
            offset = (0, 0)
        else:
            cropped = rgba.crop(alpha_bbox)
            offset = (
                logical_offset[0] + alpha_bbox[0],
                logical_offset[1] + alpha_bbox[1],
            )
        canonical = (
            struct.pack("<iiII", offset[0], offset[1], cropped.width, cropped.height)
            + cropped.tobytes()
        )
        digest = hashlib.sha256(canonical).digest()
        for existing_index in self._hashes.get(digest, []):
            if self.frames[existing_index].pixels == canonical:
                return existing_index
        index = len(self.frames)
        self.frames.append(PoolFrame(cropped, offset, canonical, source))
        self._hashes.setdefault(digest, []).append(index)
        return index


def _frame_sort_key(pool: FramePool, index: int) -> tuple[int, int, int]:
    if pool.frames[index].source == "transparent":
        return (-MAX_ATLAS_SIZE - 1, -MAX_ATLAS_SIZE - 1, index)
    width, height = pool.frames[index].cropped.size
    return (-height, -width, index)


def _layout_shelves(
    pool: FramePool,
    indices: Iterable[int],
    width: int,
    height: int,
) -> dict[int, tuple[int, int]] | None:
    x = 0
    y = 0
    row_height = 0
    placements: dict[int, tuple[int, int]] = {}
    for index in sorted(indices, key=lambda item: _frame_sort_key(pool, item)):
        frame_width, frame_height = pool.frames[index].cropped.size
        if frame_width > width or frame_height > height:
            return None
        if x > 0 and x + frame_width > width:
            x = 0
            y += row_height + FRAME_GAP
            row_height = 0
        if y + frame_height > height:
            return None
        placements[index] = (x, y)
        x += frame_width + FRAME_GAP
        row_height = max(row_height, frame_height)
    return placements


def _choose_layout(pool: FramePool, indices: list[int]) -> AtlasLayout | None:
    candidates = sorted(
        ((width, height) for width in ATLAS_SIZES for height in ATLAS_SIZES),
        key=lambda size: (size[0] * size[1], max(size), size[1], size[0]),
    )
    for width, height in candidates:
        placements = _layout_shelves(pool, indices, width, height)
        if placements is not None:
            return AtlasLayout(width, height, placements)
    return None


def _build_atlases(
    pool: FramePool,
) -> tuple[list[AtlasOutput], dict[int, tuple[int, int, int]]]:
    if not pool.frames:
        raise BundleError("没有可打包帧")
    ordered = sorted(range(len(pool.frames)), key=lambda item: _frame_sort_key(pool, item))
    groups: list[tuple[list[int], AtlasLayout]] = []
    current: list[int] = []
    current_layout: AtlasLayout | None = None

    for index in ordered:
        trial = current + [index]
        layout = _choose_layout(pool, trial)
        if layout is not None:
            current = trial
            current_layout = layout
            continue
        if not current or current_layout is None:
            width, height = pool.frames[index].cropped.size
            raise BundleError(
                f"裁剪帧超过 {MAX_ATLAS_SIZE}x{MAX_ATLAS_SIZE}："
                f"{pool.frames[index].source.name}={width}x{height}"
            )
        groups.append((current, current_layout))
        if len(groups) >= MAX_ATLASES:
            raise BundleError(f"图集超过上限 {MAX_ATLASES} 张")
        current = [index]
        current_layout = _choose_layout(pool, current)
        if current_layout is None:
            width, height = pool.frames[index].cropped.size
            raise BundleError(
                f"裁剪帧超过 {MAX_ATLAS_SIZE}x{MAX_ATLAS_SIZE}："
                f"{pool.frames[index].source.name}={width}x{height}"
            )

    if current and current_layout is not None:
        groups.append((current, current_layout))
    if len(groups) > MAX_ATLASES:
        raise BundleError(f"图集超过上限 {MAX_ATLASES} 张")

    outputs: list[AtlasOutput] = []
    frame_locations: dict[int, tuple[int, int, int]] = {}
    for atlas_index, (indices, layout) in enumerate(groups):
        atlas = Image.new("RGBA", (layout.width, layout.height), (0, 0, 0, 0))
        used_area = 0
        for frame_index in indices:
            x, y = layout.placements[frame_index]
            cropped = pool.frames[frame_index].cropped
            atlas.alpha_composite(cropped, (x, y))
            frame_locations[frame_index] = (atlas_index, x, y)
            used_area += cropped.width * cropped.height
        stream = io.BytesIO()
        atlas.save(stream, format="PNG", optimize=False, compress_level=9)
        outputs.append(
            AtlasOutput(layout.width, layout.height, stream.getvalue(), used_area)
        )
    return outputs, frame_locations


def _bundle_path_matches(path: Path, base_key: str) -> None:
    if path.suffix != ".hdanim":
        raise BundleError("动画包扩展名必须为 .hdanim")
    expected = PurePosixPath(base_key).parts
    actual = path.with_suffix("").parts
    if len(actual) < len(expected) or tuple(actual[-len(expected):]) != expected:
        raise BundleError(
            "动画包路径与 base_key 不一致："
            f"路径需以 {'/'.join(expected)}.hdanim 结尾"
        )


def _atomic_write(path: Path, payload: bytes) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    descriptor, temp_name = tempfile.mkstemp(
        prefix="." + path.name + ".",
        suffix=".tmp",
        dir=path.parent,
    )
    try:
        with os.fdopen(descriptor, "wb") as handle:
            handle.write(payload)
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(temp_name, path)
    except Exception:
        try:
            os.unlink(temp_name)
        except OSError:
            pass
        raise


def _write_json(path: Path, value: Any) -> None:
    payload = (
        json.dumps(value, ensure_ascii=False, indent=2, allow_nan=False) + "\n"
    ).encode("utf-8")
    _atomic_write(path, payload)


def _load_fxm_sidecars(
    paths: Iterable[Path],
    base_key: str,
    leaf: str,
    states: dict[str, Any],
) -> dict[str, dict[str, Any]]:
    result: dict[str, dict[str, Any]] = {}
    for raw_path in sorted(paths, key=lambda item: str(item)):
        path = _require_regular_file(raw_path, "fxmix 侧车")
        prefix = leaf + "."
        suffix = ".fxmix.json"
        if not path.name.startswith(prefix) or not path.name.endswith(suffix):
            raise BundleError(f"fxmix 文件名不属于当前 base_key：{path.name}")
        state = path.name[len(prefix):-len(suffix)]
        if not _is_safe_state(state):
            raise BundleError(f"fxmix 文件名中的 state 非法：{path.name}")
        if state not in states:
            raise BundleError(f"fxmix 对应 state 不在 anim.json：{state}")
        if state in result:
            raise BundleError(f"同一 state 重复传入 fxmix：{state}")
        value = _read_json(path, "fxmix")
        result[state] = _validate_fxm_value(value, base_key, state)
    return result


def _canvas_sidecar_path(src_dir: Path, leaf: str, state: str) -> Path:
    return src_dir / f"{leaf}.{state}.canvas.json"


def _validate_canvas_value(
    value: Any,
    expected_base_key: str,
    expected_state: str,
) -> CanvasSpec:
    if not isinstance(value, dict):
        raise BundleError("canvas 侧车根节点必须是对象")
    version = value.get("version")
    if version == 1:
        _expect_keys(
            value,
            {"version", "base_key", "state", "ext", "hide_hp"},
            "canvas 侧车",
        )
        logical_canvas = LEGACY_LOGICAL_CANVAS
    elif version == 2:
        _expect_keys(
            value,
            {"version", "base_key", "state", "canvas", "ext", "hide_hp"},
            "canvas 侧车",
        )
        canvas = value.get("canvas")
        if (
            not isinstance(canvas, list)
            or len(canvas) != 2
            or any(not _is_int(axis) or not 1 <= axis <= 2048 for axis in canvas)
        ):
            raise BundleError("canvas 侧车 canvas 必须是两个 1..2048 整数")
        logical_canvas = (canvas[0], canvas[1])
    else:
        raise BundleError("canvas 侧车 version 必须为 1 或 2")
    if value.get("base_key") != expected_base_key:
        raise BundleError("canvas 侧车 base_key 与当前动画不一致")
    if value.get("state") != expected_state:
        raise BundleError("canvas 侧车 state 与文件名不一致")
    ext = value.get("ext")
    allowed_steps = EXT_STEPS_BY_CANVAS.get(logical_canvas, {0})
    if (
        not isinstance(ext, list)
        or len(ext) != 3
        or any(not _is_int(item) or item not in allowed_steps for item in ext)
    ):
        steps = "/".join(str(item) for item in sorted(allowed_steps))
        raise BundleError(f"canvas 侧车 ext 必须是三个 {steps} 挡位")
    hide_hp = value.get("hide_hp")
    if hide_hp is not None and not isinstance(hide_hp, bool):
        raise BundleError("canvas 侧车 hide_hp 必须是 bool")
    resolved_hide_hp = any(item > 0 for item in ext) if hide_hp is None else hide_hp
    return CanvasSpec(logical_canvas, tuple(ext), resolved_hide_hp)


def _load_canvas_sidecars(
    src_dir: Path,
    base_key: str,
    leaf: str,
    states: dict[str, Any],
) -> dict[str, CanvasSpec]:
    result: dict[str, CanvasSpec] = {}
    for state in states:
        path = _canvas_sidecar_path(src_dir, leaf, state)
        if not path.exists():
            continue
        checked = _require_regular_file(path, "canvas 侧车")
        raw_value = _read_json(checked, "canvas 侧车")
        canvas_spec = _validate_canvas_value(
            raw_value,
            base_key,
            state,
        )
        if not any(canvas_spec.ext) and raw_value.get("hide_hp") is not True:
            continue
        result[state] = canvas_spec
    return result


def _raw_logical_canvas(
    src_dir: Path,
    leaf: str,
    states: dict[str, Any],
    canvas_specs: dict[str, CanvasSpec],
) -> tuple[int, int]:
    declared = {spec.logical_canvas for spec in canvas_specs.values()}
    if len(declared) > 1:
        raise BundleError("canvas 侧车声明了不一致的逻辑画布")
    if declared:
        return next(iter(declared))
    for state, state_value in states.items():
        frames = state_value.get("frames") if isinstance(state_value, dict) else None
        if not frames:
            continue
        source = src_dir / f"{leaf}_{state}_{frames[0]['img']}.png"
        return _load_rgba(source).image.size
    raise BundleError("anim.json 没有可推断逻辑画布的帧")


def _split_stamp_segments(stamps: list[dict[str, Any]]) -> list[list[dict[str, Any]]]:
    segments: list[list[dict[str, Any]]] = []
    for stamp in stamps:
        source_identity = (stamp["src"], stamp["src_state"])
        if (
            not segments
            or stamp["at"] != segments[-1][-1]["at"] + 1
            or source_identity
            != (segments[-1][-1]["src"], segments[-1][-1]["src_state"])
        ):
            segments.append([stamp])
        else:
            segments[-1].append(stamp)
    return segments


def _compile_tracks(
    pool: FramePool,
    art_root: Path,
    src_dir: Path,
    base_key: str,
    leaf: str,
    state: str,
    animation_frames: list[dict[str, Any]],
    mix: dict[str, Any],
    canvas_specs: dict[str, CanvasSpec],
) -> list[dict[str, Any]]:
    if mix["version"] == 2:
        tracks: list[dict[str, Any]] = []
        for row_index, row in enumerate(mix["rows"]):
            if row["route"] != "bake":
                continue
            for segment_index, segment in enumerate(_split_stamp_segments(row["stamps"])):
                source_base_key = segment[0]["src"] or base_key
                source_state = segment[0]["src_state"] or state
                source_directory, source_leaf = _source_dir(art_root, source_base_key)
                source_by_img = dict(
                    _scan_state_frames(source_directory, source_leaf, source_state)
                )
                cells: list[dict[str, Any]] = []
                for stamp_index, stamp in enumerate(segment):
                    if stamp["at"] >= len(animation_frames):
                        raise BundleError(
                            f"fxmix row[{row_index}] segment[{segment_index}] "
                            f"stamp[{stamp_index}].at 越出 {state} 时间线"
                        )
                    source_path = source_by_img.get(stamp["f"])
                    if source_path is None:
                        raise BundleError(
                            f"fxmix row[{row_index}] 引用缺帧："
                            f"{source_base_key}_{source_state}_{stamp['f']}.png"
                        )
                    if stamp["src"] == "":
                        frame_index = pool.add(
                            source_path,
                            canvas_specs.get(source_state),
                        )
                    else:
                        pool.check_external(source_path)
                        frame_index = stamp["f"]
                    cells.append({
                        "at": stamp["at"],
                        "f": frame_index,
                        "dx": stamp["dx"],
                        "dy": stamp["dy"],
                        "sx": stamp["sx"],
                        "sy": stamp["sy"],
                        "alpha": stamp["alpha"],
                    })
                if cells:
                    tracks.append({
                        "src": "" if segment[0]["src"] == "" else source_base_key,
                        "src_state": "" if segment[0]["src"] == "" else source_state,
                        "order": row["order"],
                        "cells": cells,
                    })
        return tracks

    base_catalog = _scan_state_frames(src_dir, leaf, state)
    if not base_catalog:
        raise BundleError(f"fxmix 基轨没有源帧：{base_key} / {state}")
    base_positions = {img: index for index, (img, _) in enumerate(base_catalog)}
    tracks: list[dict[str, Any]] = []

    for track_index, track in enumerate(mix["tracks"]):
        source_base_key = track["src_base_key"]
        source_state = track["src_state"]
        source_directory, source_leaf = _source_dir(art_root, source_base_key)
        source_catalog = _scan_state_frames(
            source_directory,
            source_leaf,
            source_state,
        )
        source_by_img = dict(source_catalog)
        if track["src_from"] not in source_by_img:
            raise BundleError(
                f"fxmix track[{track_index}] 起始帧不存在："
                f"{source_base_key}_{source_state}_{track['src_from']}.png"
            )
        max_source_img = source_catalog[-1][0]
        cells: list[dict[str, Any]] = []
        for timeline_index, timeline_frame in enumerate(animation_frames):
            base_position = base_positions.get(timeline_frame["img"])
            if base_position is None:
                raise BundleError(
                    f"fxmix 基轨找不到 anim 引用 img：{state}/{timeline_frame['img']}"
                )
            offset = base_position - track["start"]
            if offset < 0:
                continue
            source_img = track["src_from"] + offset
            source_path = source_by_img.get(source_img)
            if source_path is None:
                if source_img <= max_source_img:
                    raise BundleError(
                        f"fxmix track[{track_index}] 引用缺帧："
                        f"{source_base_key}_{source_state}_{source_img}.png"
                    )
                continue
            if source_base_key == base_key:
                frame_index = pool.add(source_path, canvas_specs.get(source_state))
            else:
                pool.check_external(source_path)
                frame_index = source_img
            cells.append({
                "at": timeline_index,
                "f": frame_index,
                "dx": track["dx"],
                "dy": track["dy"],
                "sx": track["scale"],
                "sy": track["scale"],
                "alpha": track["alpha"],
            })

        if not cells:
            raise BundleError(
                f"fxmix track[{track_index}] 没有落入 {state} 时间线，"
                "请检查 start/src_from"
            )
        is_local = source_base_key == base_key
        tracks.append({
            "src": "" if is_local else source_base_key,
            "src_state": "" if is_local else source_state,
            "order": track["order"],
            "cells": cells,
        })
    return tracks


def _load_source_canvas_spec(
    art_root: Path,
    base_key: str,
    state: str,
) -> CanvasSpec | None:
    source_dir, leaf = _source_dir(art_root, base_key)
    path = _canvas_sidecar_path(source_dir, leaf, state)
    if not path.exists():
        return None
    return _validate_canvas_value(
        _read_json(_require_regular_file(path, "canvas 侧车"), "canvas 侧车"),
        base_key,
        state,
    )


def _render_fx_stamp(
    pool: FramePool,
    art_root: Path,
    source_base_key: str,
    source_state: str,
    stamp: dict[str, Any],
) -> int:
    source_dir, source_leaf = _source_dir(art_root, source_base_key)
    source_frames = dict(_scan_state_frames(source_dir, source_leaf, source_state))
    source_path = source_frames.get(stamp["f"])
    if source_path is None:
        raise BundleError(
            f"独立特效包引用缺帧："
            f"{source_base_key}_{source_state}_{stamp['f']}.png"
        )
    loaded = pool.load(source_path)
    canvas_spec = _load_source_canvas_spec(art_root, source_base_key, source_state)
    if pool.canvas is None:
        raise BundleError("独立特效包缺少逻辑画布")
    source_logical_canvas = (
        canvas_spec.logical_canvas if canvas_spec else pool.canvas
    )
    expected_size = canvas_spec.source_size if canvas_spec else source_logical_canvas
    if loaded.image.size != expected_size:
        raise BundleError(
            f"独立特效源帧尺寸错误：{source_path.name}="
            f"{loaded.image.width}x{loaded.image.height}，"
            f"期望 {expected_size[0]}x{expected_size[1]}"
        )

    sx = float(stamp["sx"])
    sy = float(stamp["sy"])
    width = max(1, round(loaded.image.width * sx))
    height = max(1, round(loaded.image.height * sy))
    image = loaded.image.copy()
    if image.size != (width, height):
        resample = (
            Image.Resampling.NEAREST
            if sx >= 1 and sy >= 1
            else Image.Resampling.LANCZOS
        )
        image = image.resize((width, height), resample)
    alpha = float(stamp["alpha"])
    if alpha < 1:
        channel = image.getchannel("A").point(lambda value: round(value * alpha))
        image.putalpha(channel)

    left_ext = canvas_spec.ext[0] if canvas_spec else 0
    anchor_x = (left_ext + source_logical_canvas[0] / 2) * sx
    logical_left = round(pool.canvas[0] / 2 + float(stamp["dx"]) - anchor_x)
    logical_top = round(pool.canvas[1] - float(stamp["dy"]) - height)
    return pool.add_rendered(
        image,
        (logical_left, logical_top),
        f"{source_base_key}/{source_state}/{stamp['f']}",
    )


def _bundle_payload(
    definition: dict[str, Any],
    atlases: list[AtlasOutput],
) -> bytes:
    json_bytes = json.dumps(
        definition,
        ensure_ascii=False,
        separators=(",", ":"),
        allow_nan=False,
    ).encode("utf-8")
    pieces = [
        struct.pack(
            "<4sHHI",
            MAGIC,
            CONTAINER_VERSION,
            0,
            len(json_bytes),
        ),
        json_bytes,
    ]
    for atlas in atlases:
        pieces.append(struct.pack("<I", len(atlas.png)))
        pieces.append(atlas.png)
    return b"".join(pieces)


def export_fx_bundle(args: argparse.Namespace) -> dict[str, Any]:
    source_base_key = args.base_key
    output_base_key = args.out_base_key
    tag = args.tag
    if not _is_safe_base_key(source_base_key):
        raise BundleError("--base-key 必须是 staging art 根下的安全相对 key")
    if not _is_safe_base_key(output_base_key):
        raise BundleError("--out-base-key 必须是安全相对 key")
    if not _is_safe_state(tag):
        raise BundleError("--tag 必须是安全的非空标签")
    src_dir = _require_directory(Path(args.src_dir), "--src-dir")
    anim_path = _require_regular_file(Path(args.anim_json), "--anim-json")
    output = Path(args.out).resolve(strict=False)
    _bundle_path_matches(output, output_base_key)
    art_root = _derive_art_root(src_dir, source_base_key)
    expected_anim = src_dir / (PurePosixPath(source_base_key).name + ".anim.json")
    if anim_path != expected_anim.resolve(strict=True):
        raise BundleError(
            "--anim-json 必须是 source base_key 同目录同名文件："
            f"{expected_anim}"
        )
    animation = _validate_animation(
        _read_json(anim_path, "anim.json"),
        source_base_key,
    )
    source_leaf = PurePosixPath(source_base_key).name
    canvas_specs = _load_canvas_sidecars(
        src_dir,
        source_base_key,
        source_leaf,
        animation["states"],
    )
    logical_canvas = _raw_logical_canvas(
        src_dir,
        source_leaf,
        animation["states"],
        canvas_specs,
    )
    sidecars = _load_fxm_sidecars(
        [Path(path) for path in args.fxmix],
        source_base_key,
        source_leaf,
        animation["states"],
    )

    selected: dict[str, dict[str, Any]] = {}
    for state, mix in sidecars.items():
        if mix["version"] != 2:
            continue
        matches = [
            row
            for row in mix["rows"]
            if row["route"] == "vfx" and row["tag"] == tag
        ]
        if len(matches) > 1:
            raise BundleError(f"tag {tag!r} 在 state {state!r} 中出现多行")
        if matches and matches[0]["stamps"]:
            selected[state] = matches[0]
    if not selected:
        raise BundleError(f"未找到含印记的 vfx tag：{tag}")

    pool = FramePool(logical_canvas)
    transparent_index = pool.add_rendered(
        Image.new("RGBA", (1, 1), (0, 0, 0, 0)),
        (0, 0),
        "transparent",
    )
    states: dict[str, dict[str, Any]] = {}
    for state, state_value in animation["states"].items():
        row = selected.get(state)
        if row is None:
            continue
        stamps_by_at = {stamp["at"]: stamp for stamp in row["stamps"]}
        last_at = row["stamps"][-1]["at"]
        if last_at >= len(state_value["frames"]):
            raise BundleError(
                f"vfx tag {tag!r} 的 state {state!r} 印记 at={last_at} 越出时间线"
            )
        timeline: list[dict[str, Any]] = []
        for at, base_entry in enumerate(state_value["frames"][:last_at + 1]):
            stamp = stamps_by_at.get(at)
            frame_index = transparent_index
            if stamp is not None:
                source_key = stamp["src"] or source_base_key
                source_state = stamp["src_state"] or state
                frame_index = _render_fx_stamp(
                    pool,
                    art_root,
                    source_key,
                    source_state,
                    stamp,
                )
            timeline.append({"f": frame_index, "dur": base_entry["dur"]})
        states[state] = {
            "loop": state_value["loop"],
            "frames": timeline,
            "order": row["order"],
        }

    atlases, locations = _build_atlases(pool)
    frame_definitions = []
    for index, frame in enumerate(pool.frames):
        atlas_index, x, y = locations[index]
        frame_definitions.append({
            "a": atlas_index,
            "rect": [x, y, frame.cropped.width, frame.cropped.height],
            "off": [frame.offset[0], frame.offset[1]],
        })
    definition = {
        "data_version": DATA_VERSION,
        "base_key": output_base_key,
        "canvas": [logical_canvas[0], logical_canvas[1]],
        "atlases": [{"w": atlas.width, "h": atlas.height} for atlas in atlases],
        "frames": frame_definitions,
        "states": states,
    }
    payload = _bundle_payload(definition, atlases)
    _atomic_write(output, payload)
    report = _definition_report(definition, len(payload))
    if args.json_out:
        _write_json(Path(args.json_out), report)
    return report


def _definition_report(
    definition: dict[str, Any],
    bundle_size: int,
) -> dict[str, Any]:
    local_references = 0
    timeline_references = 0
    for state in definition["states"].values():
        timeline_references += len(state["frames"])
        for track in state.get("tracks", []):
            if track["src"] == "":
                local_references += len(track["cells"])

    atlas_areas = [0] * len(definition["atlases"])
    for frame in definition["frames"]:
        atlas_areas[frame["a"]] += frame["rect"][2] * frame["rect"][3]
    atlases = []
    for index, atlas in enumerate(definition["atlases"]):
        fill = atlas_areas[index] / (atlas["w"] * atlas["h"])
        atlases.append({
            "w": atlas["w"],
            "h": atlas["h"],
            "fill_rate": round(fill, 6),
        })
    return {
        "frames_total": timeline_references + local_references,
        "frames_unique": len(definition["frames"]),
        "atlases": atlases,
        "bytes": bundle_size,
        "states": list(definition["states"]),
        "all_ok": True,
    }


def _project_canvas(project: dict[str, Any]) -> tuple[int, int]:
    canvas = project.get("canvas") if isinstance(project, dict) else None
    if (
        not isinstance(canvas, list)
        or len(canvas) != 2
        or any(not _is_int(axis) or not 1 <= axis <= 2048 for axis in canvas)
    ):
        raise BundleError("project.canvas 必须是两个 1..2048 整数")
    return canvas[0], canvas[1]


def _project_state_canvas_spec(
    project: dict[str, Any],
    state_name: str,
    state: dict[str, Any],
    logical_canvas: tuple[int, int],
) -> CanvasSpec:
    ext = state.get("canvas_ext")
    if ext is None and project.get("project_version") == 1:
        ext = [0, 0, 0]
    allowed_steps = EXT_STEPS_BY_CANVAS.get(logical_canvas, {0})
    if (
        not isinstance(ext, list)
        or len(ext) != 3
        or any(not _is_int(item) or item not in allowed_steps for item in ext)
    ):
        steps = "/".join(str(item) for item in sorted(allowed_steps))
        raise BundleError(
            f"state {state_name!r}.canvas_ext 必须是三个 {steps} 挡位"
        )
    hide_hp = state.get("hide_hp")
    if not isinstance(hide_hp, bool):
        raise BundleError(f"state {state_name!r}.hide_hp 必须是 bool")
    return CanvasSpec(logical_canvas, tuple(ext), hide_hp)


def _project_states(project: dict[str, Any]) -> dict[str, dict[str, Any]]:
    states = project.get("states") if isinstance(project, dict) else None
    if not isinstance(states, dict) or not states:
        raise BundleError("project.states 必须是非空对象")
    for state_name, state in states.items():
        if not _is_safe_state(state_name) or not isinstance(state, dict):
            raise BundleError(f"project state 非法：{state_name!r}")
    return states


def _project_transform(value: Any, label: str) -> dict[str, Any]:
    if not isinstance(value, dict):
        raise BundleError(f"{label} 必须是对象")
    required = {"x", "y", "scale_x", "scale_y", "opacity"}
    if set(value) != required:
        raise BundleError(f"{label} 字段必须完整")
    for field in ("x", "y", "scale_x", "scale_y", "opacity"):
        if not _is_number(value[field]):
            raise BundleError(f"{label}.{field} 必须是有限数")
    if not -8192 <= float(value["x"]) <= 8192:
        raise BundleError(f"{label}.x 必须在 -8192..8192")
    if not -8192 <= float(value["y"]) <= 8192:
        raise BundleError(f"{label}.y 必须在 -8192..8192")
    if not 0.05 <= float(value["scale_x"]) <= 8:
        raise BundleError(f"{label}.scale_x 必须在 0.05..8")
    if not 0.05 <= float(value["scale_y"]) <= 8:
        raise BundleError(f"{label}.scale_y 必须在 0.05..8")
    if not 0 <= float(value["opacity"]) <= 1:
        raise BundleError(f"{label}.opacity 必须在 0..1")
    return value


def _project_columns(
    state_name: str,
    state: dict[str, Any],
) -> tuple[list[dict[str, Any]], dict[str, int]]:
    columns = state.get("columns")
    if not isinstance(columns, list) or not columns:
        raise BundleError(f"state {state_name!r}.columns 必须是非空数组")
    positions: dict[str, int] = {}
    for index, column in enumerate(columns):
        label = f"state {state_name!r} column[{index}]"
        if not isinstance(column, dict):
            raise BundleError(f"{label} 必须是对象")
        column_id = column.get("id")
        if not isinstance(column_id, str) or not column_id:
            raise BundleError(f"{label}.id 不能为空")
        if column_id in positions:
            raise BundleError(f"state {state_name!r} column id 重复：{column_id}")
        positions[column_id] = index
        asset_id = column.get("asset_id")
        if not isinstance(asset_id, str) or not asset_id:
            raise BundleError(f"{label}.asset_id 不能为空")
        duration = column.get("duration")
        if (
            not _is_number(duration)
            or not 0.001 <= float(duration) <= 60
        ):
            raise BundleError(f"{label}.duration 必须在 0.001..60")
        _project_transform(column.get("transform"), f"{label}.transform")
    return columns, positions


def _project_asset_path(
    project: dict[str, Any],
    assets_root: Path,
    asset_id: str,
    cache: dict[str, Path],
) -> Path:
    if asset_id in cache:
        return cache[asset_id]
    assets = project.get("assets")
    if not isinstance(assets, dict):
        raise BundleError("project.assets 必须是对象")
    metadata = assets.get(asset_id)
    if not isinstance(metadata, dict):
        raise BundleError(f"project 缺少素材：{asset_id}")
    entry = metadata.get("entry")
    if not isinstance(entry, str) or "\\" in entry or "\0" in entry:
        raise BundleError(f"素材 {asset_id} entry 非法")
    parts = PurePosixPath(entry).parts
    if (
        len(parts) != 2
        or parts[0] != "assets"
        or parts[1] in {"", ".", ".."}
        or not parts[1].lower().endswith(".png")
    ):
        raise BundleError(f"素材 {asset_id} entry 必须是 assets/<file>.png")
    candidate = (
        assets_root / parts[1]
        if assets_root.name == "assets"
        else assets_root.joinpath(*parts)
    )
    resolved = _require_regular_file(candidate, f"素材 {asset_id}")
    if not _is_inside(resolved, assets_root):
        raise BundleError(f"素材 {asset_id} 越出 assets_root")
    expected_digest = metadata.get("sha256")
    if (
        not isinstance(expected_digest, str)
        or re.fullmatch(r"[a-f0-9]{64}", expected_digest) is None
    ):
        raise BundleError(f"素材 {asset_id} sha256 非法")
    try:
        payload = resolved.read_bytes()
    except OSError as error:
        raise BundleError(f"素材 {asset_id} 读取失败：{error}") from error
    if hashlib.sha256(payload).hexdigest() != expected_digest:
        raise BundleError(f"素材 {asset_id} SHA-256 不一致")
    loaded = _load_rgba(resolved)
    width = metadata.get("width")
    height = metadata.get("height")
    if (
        not _is_int(width)
        or not _is_int(height)
        or loaded.image.size != (width, height)
    ):
        raise BundleError(f"素材 {asset_id} PNG 尺寸与元数据不一致")
    cache[asset_id] = resolved
    return resolved


def _project_asset_kind(project: dict[str, Any], asset_id: str) -> str:
    assets = project.get("assets")
    metadata = assets.get(asset_id) if isinstance(assets, dict) else None
    kind = metadata.get("kind") if isinstance(metadata, dict) else None
    if kind not in {"body", "effect"}:
        raise BundleError(f"素材 {asset_id} kind 必须为 body/effect")
    return kind


def _project_stamp_cells(
    project: dict[str, Any],
    assets_root: Path,
    pool: FramePool,
    state_name: str,
    row_index: int,
    row: dict[str, Any],
    column_positions: dict[str, int],
    asset_cache: dict[str, Path],
    canvas_spec: CanvasSpec,
) -> list[dict[str, Any]]:
    stamps = row.get("stamps")
    if not isinstance(stamps, list):
        raise BundleError(
            f"state {state_name!r} effect row[{row_index}].stamps 必须是数组"
        )
    ordered: list[tuple[int, dict[str, Any]]] = []
    seen_columns: set[str] = set()
    for stamp_index, stamp in enumerate(stamps):
        label = (
            f"state {state_name!r} effect row[{row_index}] stamp[{stamp_index}]"
        )
        if not isinstance(stamp, dict):
            raise BundleError(f"{label} 必须是对象")
        column_id = stamp.get("column_id")
        if column_id not in column_positions:
            raise BundleError(f"{label}.column_id 不属于当前 state")
        if column_id in seen_columns:
            raise BundleError(f"{label}.column_id 在同一行重复")
        seen_columns.add(column_id)
        transform = _project_transform(stamp.get("transform"), f"{label}.transform")
        asset_id = stamp.get("asset_id")
        if not isinstance(asset_id, str) or not asset_id:
            raise BundleError(f"{label}.asset_id 不能为空")
        source_path = _project_asset_path(
            project,
            assets_root,
            asset_id,
            asset_cache,
        )
        metadata = project["assets"][asset_id]
        asset_canvas_spec = None
        if any(canvas_spec.ext) and (
            metadata.get("width"), metadata.get("height")
        ) == canvas_spec.source_size:
            asset_canvas_spec = canvas_spec
        frame_index = pool.add(source_path, asset_canvas_spec)
        ordered.append(
            (
                column_positions[column_id],
                {
                    "at": column_positions[column_id],
                    "f": frame_index,
                    "dx": transform["x"],
                    "dy": transform["y"],
                    "sx": transform["scale_x"],
                    "sy": transform["scale_y"],
                    "alpha": transform["opacity"],
                },
            )
        )
    ordered.sort(key=lambda item: item[0])
    return [cell for _, cell in ordered]


def _split_project_cells(cells: list[dict[str, Any]]) -> list[list[dict[str, Any]]]:
    segments: list[list[dict[str, Any]]] = []
    for cell in cells:
        if not segments or cell["at"] != segments[-1][-1]["at"] + 1:
            segments.append([cell])
        else:
            segments[-1].append(cell)
    return segments


def _write_project_bundle(
    pool: FramePool,
    base_key: str,
    canvas: tuple[int, int],
    states: dict[str, dict[str, Any]],
    output_path: Path,
) -> dict[str, Any]:
    if not states:
        raise BundleError("工程没有可导出的 state")
    atlases, locations = _build_atlases(pool)
    frames = []
    for index, frame in enumerate(pool.frames):
        atlas_index, x, y = locations[index]
        frames.append(
            {
                "a": atlas_index,
                "rect": [x, y, frame.cropped.width, frame.cropped.height],
                "off": [frame.offset[0], frame.offset[1]],
            }
        )
    definition = {
        "data_version": DATA_VERSION,
        "base_key": base_key,
        "canvas": [canvas[0], canvas[1]],
        "atlases": [
            {"w": atlas.width, "h": atlas.height}
            for atlas in atlases
        ],
        "frames": frames,
        "states": states,
    }
    payload = _bundle_payload(definition, atlases)
    _atomic_write(output_path, payload)
    report = _definition_report(definition, len(payload))
    report.update(
        {
            "base_key": base_key,
            "path": str(output_path),
            "container_version": CONTAINER_VERSION,
            "data_version": DATA_VERSION,
        }
    )
    return report


def compile_main_project(
    project: dict[str, Any],
    assets_root: Path | str,
    output_path: Path | str,
) -> dict[str, Any]:
    base_key = project.get("base_key") if isinstance(project, dict) else None
    if not _is_safe_base_key(base_key) or not base_key.startswith("hero/"):
        raise BundleError("project.base_key 必须是安全的 hero key")
    canvas = _project_canvas(project)
    states_source = _project_states(project)
    root = _require_directory(Path(assets_root), "assets_root")
    output = Path(output_path).resolve(strict=False)
    _bundle_path_matches(output, base_key)

    pool = FramePool(canvas)
    asset_cache: dict[str, Path] = {}
    states: dict[str, dict[str, Any]] = {}
    for state_name, state in states_source.items():
        canvas_spec = _project_state_canvas_spec(
            project,
            state_name,
            state,
            canvas,
        )
        columns, column_positions = _project_columns(state_name, state)
        timeline: list[dict[str, Any]] = []
        for column_index, column in enumerate(columns):
            asset_id = column["asset_id"]
            if _project_asset_kind(project, asset_id) != "body":
                raise BundleError(
                    f"state {state_name!r} column[{column_index}] 必须引用 body 素材"
                )
            source_path = _project_asset_path(
                project,
                root,
                asset_id,
                asset_cache,
            )
            timeline.append(
                {
                    "f": pool.add(
                        source_path,
                        canvas_spec if any(canvas_spec.ext) else None,
                    ),
                    "dur": column["duration"],
                }
            )
        if not isinstance(state.get("loop"), bool):
            raise BundleError(f"state {state_name!r}.loop 必须是 bool")
        if not isinstance(state.get("hide_hp"), bool):
            raise BundleError(f"state {state_name!r}.hide_hp 必须是 bool")
        compiled: dict[str, Any] = {
            "loop": state["loop"],
            "hide_hp": state["hide_hp"],
            "frames": timeline,
        }

        events = state.get("events")
        if not isinstance(events, list):
            raise BundleError(f"state {state_name!r}.events 必须是数组")
        if events:
            compiled_events = []
            for event_index, event in enumerate(events):
                label = f"state {state_name!r} event[{event_index}]"
                if not isinstance(event, dict):
                    raise BundleError(f"{label} 必须是对象")
                column_id = event.get("column_id")
                if column_id not in column_positions:
                    raise BundleError(f"{label}.column_id 不属于当前 state")
                name = event.get("name")
                if (
                    not isinstance(name, str)
                    or not name
                    or name != name.strip()
                ):
                    raise BundleError(f"{label}.name 不能为空或含首尾空白")
                compiled_events.append(
                    {"frame": column_positions[column_id], "name": name}
                )
            compiled["events"] = compiled_events

        if any(
            column["transform"]
            != {
                "x": 0,
                "y": 0,
                "scale_x": 1,
                "scale_y": 1,
                "opacity": 1,
            }
            for column in columns
        ):
            compiled["self_keys"] = [
                {
                    "at": index,
                    "dx": column["transform"]["x"],
                    "dy": column["transform"]["y"],
                    "sx": column["transform"]["scale_x"],
                    "sy": column["transform"]["scale_y"],
                    "alpha": column["transform"]["opacity"],
                }
                for index, column in enumerate(columns)
            ]

        effect_rows = state.get("effect_rows")
        if not isinstance(effect_rows, list):
            raise BundleError(f"state {state_name!r}.effect_rows 必须是数组")
        tracks: list[dict[str, Any]] = []
        for row_index, row in enumerate(effect_rows):
            if not isinstance(row, dict):
                raise BundleError(
                    f"state {state_name!r} effect row[{row_index}] 必须是对象"
                )
            output_kind = row.get("output")
            if output_kind == "vfx":
                continue
            if output_kind != "embedded":
                raise BundleError(
                    f"state {state_name!r} effect row[{row_index}].output 非法"
                )
            order = row.get("embedded_order")
            if order not in {"above", "below"}:
                raise BundleError(
                    f"state {state_name!r} effect row[{row_index}].order 非法"
                )
            cells = _project_stamp_cells(
                project,
                root,
                pool,
                state_name,
                row_index,
                row,
                column_positions,
                asset_cache,
                canvas_spec,
            )
            for segment in _split_project_cells(cells):
                tracks.append(
                    {
                        "src": "",
                        "src_state": "",
                        "order": order,
                        "cells": segment,
                    }
                )
        if tracks:
            compiled["tracks"] = tracks
        states[state_name] = compiled

    return _write_project_bundle(pool, base_key, canvas, states, output)


def _compile_one_vfx_project(
    project: dict[str, Any],
    assets_root: Path,
    vfx_id: str,
    output_path: Path,
) -> dict[str, Any]:
    canvas = _project_canvas(project)
    states_source = _project_states(project)
    base_key = f"vfx/{vfx_id}"
    _bundle_path_matches(output_path, base_key)
    pool = FramePool(canvas)
    asset_cache: dict[str, Path] = {}
    states: dict[str, dict[str, Any]] = {}

    for state_name, state in states_source.items():
        canvas_spec = _project_state_canvas_spec(
            project,
            state_name,
            state,
            canvas,
        )
        columns, column_positions = _project_columns(state_name, state)
        effect_rows = state.get("effect_rows")
        if not isinstance(effect_rows, list):
            raise BundleError(f"state {state_name!r}.effect_rows 必须是数组")
        matching_rows = [
            (row_index, row)
            for row_index, row in enumerate(effect_rows)
            if (
                isinstance(row, dict)
                and row.get("output") == "vfx"
                and row.get("vfx_id") == vfx_id
            )
        ]
        if not matching_rows:
            continue
        order = state.get("vfx_overlay_order")
        if order not in {"above", "below"}:
            raise BundleError(f"state {state_name!r}.vfx_overlay_order 非法")
        if not isinstance(state.get("loop"), bool):
            raise BundleError(f"state {state_name!r}.loop 必须是 bool")

        row_stamps: list[dict[int, list[dict[str, object]]]] = []
        for row_index, row in matching_rows:
            stamps = row.get("stamps")
            if not isinstance(stamps, list):
                raise BundleError(
                    f"state {state_name!r} effect row[{row_index}].stamps 必须是数组"
                )
            by_column: dict[int, list[dict[str, object]]] = {}
            for stamp_index, stamp in enumerate(stamps):
                label = (
                    f"state {state_name!r} effect row[{row_index}] "
                    f"stamp[{stamp_index}]"
                )
                if not isinstance(stamp, dict):
                    raise BundleError(f"{label} 必须是对象")
                column_id = stamp.get("column_id")
                if column_id not in column_positions:
                    raise BundleError(f"{label}.column_id 不属于当前 state")
                asset_id = stamp.get("asset_id")
                if not isinstance(asset_id, str) or not asset_id:
                    raise BundleError(f"{label}.asset_id 不能为空")
                transform = _project_transform(
                    stamp.get("transform"),
                    f"{label}.transform",
                )
                source_path = _project_asset_path(
                    project,
                    assets_root,
                    asset_id,
                    asset_cache,
                )
                metadata = project["assets"][asset_id]
                source_is_state_canvas = (
                    metadata.get("width"), metadata.get("height")
                ) == canvas_spec.source_size
                anchor_shift_x = 0.0
                if any(canvas_spec.ext) and not source_is_state_canvas:
                    left, right, _top = canvas_spec.ext
                    anchor_shift_x = (left - right) / 2
                by_column.setdefault(column_positions[column_id], []).append(
                    {
                        "file": source_path,
                        "sx": transform["scale_x"],
                        "sy": transform["scale_y"],
                        "dx": transform["x"] + anchor_shift_x,
                        "dy": transform["y"],
                        "alpha": transform["opacity"],
                        "y_up": True,
                    }
                )
            row_stamps.append(by_column)

        timeline: list[dict[str, Any]] = []
        for column_index, column in enumerate(columns):
            effects = []
            for by_column in row_stamps:
                effects.extend(by_column.get(column_index, []))
            image, _clipped = frame_compositor.compose_effect_frame(
                canvas_spec.source_size,
                effects,
            )
            frame_index = pool.add_rendered(
                image,
                (-canvas_spec.ext[0], -canvas_spec.ext[2]),
                f"{base_key}/{state_name}/{column_index}",
            )
            timeline.append(
                {"f": frame_index, "dur": column["duration"]}
            )
        states[state_name] = {
            "loop": state["loop"],
            "frames": timeline,
            "order": order,
        }

    if not states:
        raise BundleError(f"工程未出现 vfx_id：{vfx_id}")
    return _write_project_bundle(
        pool,
        base_key,
        canvas,
        states,
        output_path,
    )


def compile_vfx_projects(
    project: dict[str, Any],
    assets_root: Path | str,
    selected_vfx_ids: Iterable[str],
    output_root: Path | str,
) -> list[dict[str, Any]]:
    root = _require_directory(Path(assets_root), "assets_root")
    destination = Path(output_root).resolve(strict=False)
    selected: list[str] = []
    seen: set[str] = set()
    reports: list[dict[str, Any]] = []
    for value in selected_vfx_ids:
        if (
            not isinstance(value, str)
            or re.fullmatch(r"[a-z0-9_]+", value) is None
        ):
            reports.append(
                {
                    "vfx_id": value if isinstance(value, str) else repr(value),
                    "all_ok": False,
                    "error": f"vfx_id 非法：{value!r}",
                }
            )
            continue
        if value not in seen:
            seen.add(value)
            selected.append(value)

    for vfx_id in selected:
        output = destination / f"{vfx_id}.hdanim"
        try:
            report = _compile_one_vfx_project(
                project,
                root,
                vfx_id,
                output,
            )
            report["vfx_id"] = vfx_id
            reports.append(report)
        except Exception as error:
            reports.append(
                {
                    "vfx_id": vfx_id,
                    "base_key": f"vfx/{vfx_id}",
                    "path": str(output),
                    "all_ok": False,
                    "error": str(error),
                }
            )
    return reports


def pack_bundle(args: argparse.Namespace) -> dict[str, Any]:
    base_key = args.base_key
    if not _is_safe_base_key(base_key):
        raise BundleError("--base-key 必须是 art 根下的安全相对 key")
    src_dir = _require_directory(Path(args.src_dir), "--src-dir")
    anim_path = _require_regular_file(Path(args.anim_json), "--anim-json")
    output = Path(args.out).resolve(strict=False)
    _bundle_path_matches(output, base_key)
    art_root = _derive_art_root(src_dir, base_key)
    expected_anim = src_dir / (PurePosixPath(base_key).name + ".anim.json")
    if anim_path != expected_anim.resolve(strict=True):
        raise BundleError(
            "--anim-json 必须是 base_key 同目录同名文件："
            f"{expected_anim}"
        )

    animation = _validate_animation(_read_json(anim_path, "anim.json"), base_key)
    leaf = PurePosixPath(base_key).name
    canvas_specs = _load_canvas_sidecars(
        src_dir,
        base_key,
        leaf,
        animation["states"],
    )
    logical_canvas = _raw_logical_canvas(
        src_dir,
        leaf,
        animation["states"],
        canvas_specs,
    )
    pool = FramePool(logical_canvas)
    states: dict[str, dict[str, Any]] = {}
    for state, state_value in animation["states"].items():
        timeline = []
        for frame in state_value["frames"]:
            source = src_dir / f"{leaf}_{state}_{frame['img']}.png"
            frame_index = pool.add(source, canvas_specs.get(state))
            timeline.append({"f": frame_index, "dur": frame["dur"]})
        compiled: dict[str, Any] = {
            "loop": state_value["loop"],
            "frames": timeline,
        }
        if state_value.get("events"):
            compiled["events"] = [
                {"frame": event["frame"], "name": event["name"]}
                for event in state_value["events"]
            ]
        if state in canvas_specs:
            compiled["hide_hp"] = canvas_specs[state].hide_hp
        states[state] = compiled

    sidecars = _load_fxm_sidecars(
        [Path(path) for path in args.fxmix],
        base_key,
        leaf,
        animation["states"],
    )
    for state, mix in sidecars.items():
        tracks = _compile_tracks(
            pool,
            art_root,
            src_dir,
            base_key,
            leaf,
            state,
            animation["states"][state]["frames"],
            mix,
            canvas_specs,
        )
        if tracks:
            states[state]["tracks"] = tracks

    if pool.canvas is None:
        raise BundleError("anim.json 没有可打包帧")
    atlases, locations = _build_atlases(pool)
    frame_definitions = []
    for index, frame in enumerate(pool.frames):
        atlas_index, x, y = locations[index]
        frame_definitions.append({
            "a": atlas_index,
            "rect": [x, y, frame.cropped.width, frame.cropped.height],
            "off": [frame.offset[0], frame.offset[1]],
        })

    definition = {
        "data_version": DATA_VERSION,
        "base_key": base_key,
        "canvas": [pool.canvas[0], pool.canvas[1]],
        "atlases": [
            {"w": atlas.width, "h": atlas.height}
            for atlas in atlases
        ],
        "frames": frame_definitions,
        "states": states,
    }
    json_bytes = json.dumps(
        definition,
        ensure_ascii=False,
        separators=(",", ":"),
        allow_nan=False,
    ).encode("utf-8")
    pieces = [
        struct.pack(
            "<4sHHI",
            MAGIC,
            CONTAINER_VERSION,
            0,
            len(json_bytes),
        ),
        json_bytes,
    ]
    for atlas in atlases:
        pieces.append(struct.pack("<I", len(atlas.png)))
        pieces.append(atlas.png)
    payload = b"".join(pieces)
    _atomic_write(output, payload)
    report = _definition_report(definition, len(payload))
    if args.json_out:
        _write_json(Path(args.json_out), report)
    return report


def _validate_bundle_definition(
    value: Any,
    bundle_path: Path,
    *,
    bind_path: bool = True,
) -> dict[str, Any]:
    if not isinstance(value, dict):
        raise BundleError("bundle JSON 根节点必须是对象")
    required = {"data_version", "base_key", "canvas", "atlases", "frames", "states"}
    missing = sorted(required - set(value))
    if missing:
        raise BundleError(f"bundle JSON 缺字段：{', '.join(missing)}")
    if value["data_version"] != DATA_VERSION:
        raise BundleError(f"data_version 必须为 {DATA_VERSION}")
    if not _is_safe_base_key(value["base_key"]):
        raise BundleError("bundle base_key 非法")
    if bind_path:
        _bundle_path_matches(bundle_path, value["base_key"])

    canvas = value["canvas"]
    if (
        not isinstance(canvas, list)
        or len(canvas) != 2
        or any(not _is_int(item) or item <= 0 for item in canvas)
    ):
        raise BundleError("canvas 必须是两个正整数")
    atlases = value["atlases"]
    if not isinstance(atlases, list) or not 1 <= len(atlases) <= MAX_ATLASES:
        raise BundleError(f"atlases 张数必须为 1..{MAX_ATLASES}")
    for index, atlas in enumerate(atlases):
        if not isinstance(atlas, dict):
            raise BundleError(f"atlas[{index}] 必须是对象")
        width = atlas.get("w")
        height = atlas.get("h")
        if (
            not _is_int(width)
            or not _is_int(height)
            or width not in ATLAS_SIZES
            or height not in ATLAS_SIZES
        ):
            raise BundleError(
                f"atlas[{index}] 尺寸必须为 256/512/1024/2048"
            )

    frames = value["frames"]
    if not isinstance(frames, list) or not frames:
        raise BundleError("frames 必须是非空数组")
    for index, frame in enumerate(frames):
        if not isinstance(frame, dict):
            raise BundleError(f"frame[{index}] 必须是对象")
        atlas_index = frame.get("a")
        rect = frame.get("rect")
        offset = frame.get("off")
        if (
            not _is_int(atlas_index)
            or atlas_index < 0
            or atlas_index >= len(atlases)
        ):
            raise BundleError(f"frame[{index}].a 越界")
        if (
            not isinstance(rect, list)
            or len(rect) != 4
            or any(not _is_int(item) for item in rect)
        ):
            raise BundleError(f"frame[{index}].rect 必须是四个整数")
        if (
            not isinstance(offset, list)
            or len(offset) != 2
            or any(not _is_int(item) for item in offset)
        ):
            raise BundleError(f"frame[{index}].off 必须是两个整数")
        x, y, width, height = rect
        atlas = atlases[atlas_index]
        if (
            x < 0
            or y < 0
            or width <= 0
            or height <= 0
            or x + width > atlas["w"]
            or y + height > atlas["h"]
        ):
            raise BundleError(f"frame[{index}].rect 越出 atlas[{atlas_index}]")

    states = value["states"]
    if not isinstance(states, dict) or not states:
        raise BundleError("states 必须是非空对象")
    for state_name, state in states.items():
        if not _is_safe_state(state_name) or not isinstance(state, dict):
            raise BundleError(f"state 非法：{state_name!r}")
        if not isinstance(state.get("loop"), bool):
            raise BundleError(f"state {state_name!r}.loop 必须是 bool")
        if "hide_hp" in state and not isinstance(state["hide_hp"], bool):
            raise BundleError(f"state {state_name!r}.hide_hp 必须是 bool")
        if "order" in state and state["order"] not in {"above", "below"}:
            raise BundleError(f"state {state_name!r}.order 必须为 above/below")
        timeline = state.get("frames")
        if not isinstance(timeline, list) or not timeline:
            raise BundleError(f"state {state_name!r}.frames 必须是非空数组")
        for index, entry in enumerate(timeline):
            if not isinstance(entry, dict):
                raise BundleError(f"state {state_name!r} frame[{index}] 必须是对象")
            frame_index = entry.get("f")
            duration = entry.get("dur")
            if (
                not _is_int(frame_index)
                or frame_index < 0
                or frame_index >= len(frames)
            ):
                raise BundleError(f"state {state_name!r} frame[{index}].f 越界")
            if not _is_number(duration) or float(duration) <= 0:
                raise BundleError(
                    f"state {state_name!r} frame[{index}].dur 必须为有限正数"
                )

        events = state.get("events", [])
        if not isinstance(events, list):
            raise BundleError(f"state {state_name!r}.events 必须是数组")
        for index, event in enumerate(events):
            if not isinstance(event, dict):
                raise BundleError(f"state {state_name!r} event[{index}] 必须是对象")
            at = event.get("frame")
            if not _is_int(at) or at < 0 or at >= len(timeline):
                raise BundleError(f"state {state_name!r} event[{index}].frame 越界")
            if not isinstance(event.get("name"), str) or not event["name"].strip():
                raise BundleError(f"state {state_name!r} event[{index}].name 为空")

        self_keys = state.get("self_keys", [])
        if not isinstance(self_keys, list):
            raise BundleError(f"state {state_name!r}.self_keys 必须是数组")
        for index, key in enumerate(self_keys):
            if not isinstance(key, dict):
                raise BundleError(f"state {state_name!r} self_keys[{index}] 必须是对象")
            at = key.get("at")
            if not _is_int(at) or at < 0 or at >= len(timeline):
                raise BundleError(
                    f"state {state_name!r} self_keys[{index}].at 越界"
                )
            if not _is_number(key.get("dx")) or not _is_number(key.get("dy")):
                raise BundleError(
                    f"state {state_name!r} self_keys[{index}] dx/dy 非法"
                )
            sx = key.get("sx", 1.0)
            sy = key.get("sy", 1.0)
            if not _is_number(sx) or not 0.05 <= float(sx) <= 8:
                raise BundleError("self_keys.sx 必须在 0.05..8")
            if not _is_number(sy) or not 0.05 <= float(sy) <= 8:
                raise BundleError("self_keys.sy 必须在 0.05..8")
            alpha = key.get("alpha")
            if not _is_number(alpha) or not 0 <= float(alpha) <= 1:
                raise BundleError(
                    f"state {state_name!r} self_keys[{index}].alpha 非法"
                )

        tracks = state.get("tracks", [])
        if not isinstance(tracks, list):
            raise BundleError(f"state {state_name!r}.tracks 必须是数组")
        for track_index, track in enumerate(tracks):
            label = f"state {state_name!r} track[{track_index}]"
            if not isinstance(track, dict):
                raise BundleError(f"{label} 必须是对象")
            source = track.get("src")
            source_state = track.get("src_state")
            if not isinstance(source, str):
                raise BundleError(f"{label}.src 必须是字符串")
            if source and not _is_safe_base_key(source):
                raise BundleError(f"{label}.src 非法")
            if not isinstance(source_state, str):
                raise BundleError(f"{label}.src_state 必须是字符串")
            if source and not _is_safe_state(source_state):
                raise BundleError(f"{label}.src_state 非法")
            if track.get("order") not in {"above", "below"}:
                raise BundleError(f"{label}.order 必须为 above/below")
            cells = track.get("cells")
            if not isinstance(cells, list) or not cells:
                raise BundleError(f"{label}.cells 必须是非空数组")
            previous_at = -1
            for cell_index, cell in enumerate(cells):
                cell_label = f"{label}.cells[{cell_index}]"
                if not isinstance(cell, dict):
                    raise BundleError(f"{cell_label} 必须是对象")
                at = cell.get("at")
                frame_index = cell.get("f")
                if not _is_int(at) or at < 0 or at >= len(timeline):
                    raise BundleError(f"{cell_label}.at 越界")
                if at <= previous_at:
                    raise BundleError(f"{label}.cells.at 必须严格递增")
                previous_at = at
                if not _is_int(frame_index) or frame_index < 0:
                    raise BundleError(f"{cell_label}.f 非法")
                if not source and frame_index >= len(frames):
                    raise BundleError(f"{cell_label}.f 越出本地帧池")
                for field in ("dx", "dy", "sx", "sy"):
                    if not _is_number(cell.get(field)):
                        raise BundleError(f"{cell_label}.{field} 非法")
                alpha = cell.get("alpha")
                if not _is_number(alpha) or not 0 <= float(alpha) <= 1:
                    raise BundleError(f"{cell_label}.alpha 非法")
    return value


def _read_bundle(
    path: Path,
    *,
    bind_path: bool = True,
) -> tuple[dict[str, Any], list[Image.Image], int]:
    bundle_path = _require_regular_file(path, "动画包")
    try:
        payload = bundle_path.read_bytes()
    except OSError as error:
        raise BundleError(f"动画包读取失败：{error}") from error
    if len(payload) < 12:
        raise BundleError("动画包短于固定头")
    magic, version, reserved, json_length = struct.unpack_from("<4sHHI", payload, 0)
    if magic != MAGIC:
        raise BundleError("magic 必须为 HDAN")
    if version != CONTAINER_VERSION:
        raise BundleError(f"容器 version 必须为 {CONTAINER_VERSION}")
    if reserved != 0:
        raise BundleError("reserved 必须为 0")
    if json_length <= 0 or 12 + json_length > len(payload):
        raise BundleError("json_len 越界")
    json_bytes = payload[12:12 + json_length]
    if json_bytes.startswith(b"\xef\xbb\xbf"):
        raise BundleError("bundle JSON 必须为无 BOM UTF-8")
    try:
        definition = json.loads(
            json_bytes.decode("utf-8", errors="strict"),
            object_pairs_hook=_object_without_duplicates,
            parse_constant=_reject_nonfinite_json,
        )
    except BundleError:
        raise
    except (UnicodeDecodeError, json.JSONDecodeError) as error:
        raise BundleError(f"bundle JSON 无效：{error}") from error
    definition = _validate_bundle_definition(
        definition,
        bundle_path,
        bind_path=bind_path,
    )

    cursor = 12 + json_length
    atlas_images: list[Image.Image] = []
    for index, atlas in enumerate(definition["atlases"]):
        if cursor + 4 > len(payload):
            raise BundleError(f"atlas[{index}] 缺 png_len")
        png_length = struct.unpack_from("<I", payload, cursor)[0]
        cursor += 4
        if png_length <= 0 or cursor + png_length > len(payload):
            raise BundleError(f"atlas[{index}] png_len 越界")
        png = payload[cursor:cursor + png_length]
        cursor += png_length
        try:
            with Image.open(io.BytesIO(png)) as source:
                if source.format != "PNG":
                    raise BundleError(f"atlas[{index}] 不是 PNG")
                source.load()
                image = source.convert("RGBA")
        except BundleError:
            raise
        except Exception as error:
            raise BundleError(f"atlas[{index}] PNG 解码失败：{error}") from error
        if image.size != (atlas["w"], atlas["h"]):
            raise BundleError(
                f"atlas[{index}] 尺寸不符："
                f"json={atlas['w']}x{atlas['h']}，png={image.width}x{image.height}"
            )
        atlas_images.append(image)
    if cursor != len(payload):
        raise BundleError("最后一张图集后存在未定义尾部数据")
    return definition, atlas_images, len(payload)


def verify_bundle(
    path: Path | str | argparse.Namespace,
    expected_base_key: str | None = None,
) -> dict[str, Any]:
    if isinstance(path, argparse.Namespace):
        bundle_path = Path(path.bundle)
        json_out = path.json_out
    else:
        bundle_path = Path(path)
        json_out = None
    definition, _, bundle_size = _read_bundle(
        bundle_path,
        bind_path=expected_base_key is None,
    )
    if (
        expected_base_key is not None
        and definition["base_key"] != expected_base_key
    ):
        raise BundleError(
            "bundle base_key 与预期不一致："
            f"{definition['base_key']!r} != {expected_base_key!r}"
        )
    report = _definition_report(definition, bundle_size)
    report["base_key"] = definition["base_key"]
    if json_out:
        _write_json(Path(json_out), report)
    return report


def _restore_frame(
    definition: dict[str, Any],
    atlases: list[Image.Image],
    frame_index: int,
) -> Image.Image:
    frame = definition["frames"][frame_index]
    x, y, width, height = frame["rect"]
    offset_x, offset_y = frame["off"]
    cropped = atlases[frame["a"]].crop((x, y, x + width, y + height))
    canvas = Image.new(
        "RGBA",
        (definition["canvas"][0], definition["canvas"][1]),
        (0, 0, 0, 0),
    )
    canvas.alpha_composite(cropped, (offset_x, offset_y))
    return canvas


def _save_png(path: Path, image: Image.Image) -> None:
    stream = io.BytesIO()
    image.save(stream, format="PNG", optimize=False, compress_level=9)
    _atomic_write(path, stream.getvalue())


def unpack_bundle(args: argparse.Namespace) -> dict[str, Any]:
    definition, atlases, bundle_size = _read_bundle(Path(args.bundle))
    out_dir = Path(args.out_dir).resolve(strict=False)
    out_dir.mkdir(parents=True, exist_ok=True)
    if out_dir.is_symlink() or not out_dir.is_dir():
        raise BundleError("--out-dir 必须是普通目录")
    leaf = PurePosixPath(definition["base_key"]).name
    animation_states: dict[str, Any] = {}
    written = 0

    for state_name, state in definition["states"].items():
        pool_to_img: dict[int, int] = {}
        frames = []
        for timeline_entry in state["frames"]:
            pool_index = timeline_entry["f"]
            if pool_index not in pool_to_img:
                img = len(pool_to_img)
                pool_to_img[pool_index] = img
                output = out_dir / f"{leaf}_{state_name}_{img}.png"
                _save_png(
                    output,
                    _restore_frame(definition, atlases, pool_index),
                )
                written += 1
            frames.append({
                "img": pool_to_img[pool_index],
                "dur": timeline_entry["dur"],
            })
        animation_states[state_name] = {
            "loop": state["loop"],
            "frames": frames,
            "events": [
                {"frame": event["frame"], "name": event["name"]}
                for event in state.get("events", [])
            ],
        }

    animation = {
        "version": 1,
        "base_key": definition["base_key"],
        "states": animation_states,
    }
    _write_json(out_dir / f"{leaf}.anim.json", animation)
    return {
        "base_key": definition["base_key"],
        "frames_written": written,
        "states": list(animation_states),
        "bytes": bundle_size,
        "all_ok": True,
    }


def _write_failure_report(path_value: str | None, error: Exception) -> None:
    if not path_value:
        return
    try:
        _write_json(Path(path_value), {"all_ok": False, "error": str(error)})
    except Exception:
        pass


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="HeroDefense .hdanim 动画包打包、解包与校验工具"
    )
    subparsers = parser.add_subparsers(dest="command", required=True)

    pack = subparsers.add_parser("pack", help="散帧 + anim.json + fxmix → .hdanim")
    pack.add_argument("--src-dir", required=True)
    pack.add_argument("--base-key", required=True)
    pack.add_argument("--anim-json", required=True)
    pack.add_argument("--fxmix", action="append", default=[])
    pack.add_argument("--out", required=True)
    pack.add_argument("--json-out")
    pack.set_defaults(handler=pack_bundle)

    export_fx = subparsers.add_parser(
        "export-fx",
        help="按 tag 聚合 fxmix v2 行并导出独立 vfx .hdanim",
    )
    export_fx.add_argument("--src-dir", required=True)
    export_fx.add_argument("--base-key", required=True, help="源武将 base_key")
    export_fx.add_argument("--anim-json", required=True)
    export_fx.add_argument("--fxmix", action="append", default=[])
    export_fx.add_argument("--tag", required=True)
    export_fx.add_argument("--out-base-key", required=True)
    export_fx.add_argument("--out", required=True)
    export_fx.add_argument("--json-out")
    export_fx.set_defaults(handler=export_fx_bundle)

    unpack = subparsers.add_parser("unpack", help=".hdanim → 调试散帧 + anim.json")
    unpack.add_argument("--bundle", required=True)
    unpack.add_argument("--out-dir", required=True)
    unpack.set_defaults(handler=unpack_bundle)

    verify = subparsers.add_parser("verify", help="校验容器、schema、图集和引用")
    verify.add_argument("--bundle", required=True)
    verify.add_argument("--json-out")
    verify.set_defaults(handler=verify_bundle)
    return parser


def main(argv: list[str] | None = None) -> int:
    actual_argv = list(sys.argv[1:] if argv is None else argv)
    if actual_argv and actual_argv[0] == "--export-fx":
        actual_argv[0] = "export-fx"
    parser = build_parser()
    args = parser.parse_args(actual_argv)
    try:
        report = args.handler(args)
    except Exception as error:
        _write_failure_report(getattr(args, "json_out", None), error)
        print(f"FAIL: {error}", file=sys.stderr)
        return 1
    print(json.dumps(report, ensure_ascii=False, separators=(",", ":")))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
