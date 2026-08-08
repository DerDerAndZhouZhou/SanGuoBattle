"""Regenerate Product/Game/manifest.json without opening Unity."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import sys
import tempfile
from datetime import datetime
from pathlib import Path


SCAN_SUBDIRS = ("scripts", "modules", "settings", "resources", "ui")


def is_excluded(name: str) -> bool:
    lower = name.lower()
    return (
        name.startswith(".")
        or lower.endswith(".meta")
        or lower.endswith(".md")
        or lower.endswith(".desc")
    )


def md5_hex(path: Path) -> str:
    digest = hashlib.md5()
    with path.open("rb") as source:
        for chunk in iter(lambda: source.read(65536), b""):
            digest.update(chunk)
    return digest.hexdigest()


def build_json(
    version: str,
    generated_at: str,
    entries: list[tuple[str, str, int]],
) -> str:
    output = "{\n"
    output += '  "version": "' + version + '",\n'
    output += '  "generated_at": "' + generated_at + '",\n'
    output += '  "files": ['
    if entries:
        rows = [
            '    {"path": "'
            + relative
            + '", "hash": "'
            + digest
            + '", "size": '
            + str(size)
            + "}"
            for relative, digest, size in entries
        ]
        output += "\n" + ",\n".join(rows) + "\n  "
    output += "]\n}\n"
    return output


def collect_entries(game_root: Path) -> list[tuple[str, str, int]]:
    root = game_root.expanduser().resolve()
    if not root.is_dir():
        raise ValueError(f"game root not found: {root}")

    entries: list[tuple[str, str, int]] = []
    for subdirectory in SCAN_SUBDIRS:
        scan_root = root / subdirectory
        if not scan_root.is_dir():
            continue
        for current_root, directories, files in os.walk(scan_root):
            directories.sort()
            for name in sorted(files):
                if is_excluded(name):
                    continue
                full_path = Path(current_root, name)
                relative = full_path.relative_to(root).as_posix()
                entries.append((relative, md5_hex(full_path), full_path.stat().st_size))

    entries.sort(key=lambda entry: entry[0])
    return entries


def atomic_write_manifest(
    output_path: Path,
    version: str,
    entries: list[tuple[str, str, int]],
) -> None:
    target = output_path.expanduser().resolve()
    generated_at = datetime.now().strftime("%Y-%m-%dT%H:%M:%S")
    payload = build_json(version, generated_at, entries)
    target.parent.mkdir(parents=True, exist_ok=True)

    descriptor, temporary_name = tempfile.mkstemp(
        prefix=".manifest.",
        suffix=".tmp",
        dir=target.parent,
    )
    try:
        with os.fdopen(descriptor, "w", encoding="utf-8", newline="\n") as handle:
            handle.write(payload)
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(temporary_name, target)
    except Exception:
        try:
            os.unlink(temporary_name)
        except FileNotFoundError:
            pass
        raise


def regenerate(
    game_root: Path,
    output_path: Path | None = None,
) -> dict[str, object]:
    root = game_root.expanduser().resolve()
    entries = collect_entries(root)
    version = datetime.now().strftime("%Y%m%d-%H%M%S")
    target = (
        output_path.expanduser().resolve()
        if output_path is not None
        else root / "manifest.json"
    )
    atomic_write_manifest(target, version, entries)
    return {
        "path": str(target),
        "files": len(entries),
        "version": version,
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Regenerate Product/Game/manifest.json",
    )
    parser.add_argument("--game-root", required=True)
    args = parser.parse_args(argv)
    report = regenerate(Path(args.game_root))
    print(json.dumps(report, ensure_ascii=False, separators=(",", ":")))
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
