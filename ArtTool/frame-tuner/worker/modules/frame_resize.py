from __future__ import annotations

import argparse
import json
import math
import os
import re
from pathlib import Path

from PIL import Image


CANVAS_RE = re.compile(r"^(\d+)x(\d+)$")


def parse_canvas(value: str) -> tuple[int, int]:
    match = CANVAS_RE.fullmatch(value.strip().lower())
    if not match:
        raise argparse.ArgumentTypeError("canvas must use WxH, for example 64x64")
    width, height = int(match.group(1)), int(match.group(2))
    if width <= 0 or height <= 0:
        raise argparse.ArgumentTypeError("canvas width and height must be positive")
    return width, height


def default_min_margin(canvas: tuple[int, int]) -> int:
    return max(1, round(canvas[1] * 0.03))


def alpha_bbox(image: Image.Image) -> tuple[int, int, int, int] | None:
    return image.getchannel("A").getbbox()


def read_frame_list(args: argparse.Namespace) -> list[Path]:
    values = list(args.frames or [])
    if args.list:
        values.extend(
            line.strip()
            for line in Path(args.list).read_text(encoding="utf-8").splitlines()
            if line.strip()
        )
    if not values:
        raise ValueError("at least one frame is required")

    frames: list[Path] = []
    seen: set[Path] = set()
    for value in values:
        path = Path(value)
        if not path.is_absolute() or path.suffix.lower() != ".png" or not path.is_file():
            raise ValueError(f"frame must be an existing absolute PNG path: {value}")
        resolved = path.resolve()
        if resolved not in seen:
            seen.add(resolved)
            frames.append(resolved)
    return frames


def load_frames(paths: list[Path]) -> list[tuple[Path, Image.Image, tuple[int, int, int, int]]]:
    loaded: list[tuple[Path, Image.Image, tuple[int, int, int, int]]] = []
    for path in paths:
        with Image.open(path) as opened:
            image = opened.convert("RGBA")
        bbox = alpha_bbox(image)
        if bbox is None:
            raise ValueError(f"frame has no visible pixels: {path}")
        loaded.append((path, image, bbox))
    return loaded


def choose_scale(
    loaded: list[tuple[Path, Image.Image, tuple[int, int, int, int]]],
    content_scale: float | None,
    content_height: int | None,
) -> float:
    if content_scale is not None:
        if not math.isfinite(content_scale) or content_scale <= 0:
            raise ValueError("content scale must be greater than zero")
        return content_scale
    if content_height is None or content_height <= 0:
        raise ValueError("content height must be greater than zero")
    tallest = max(bbox[3] - bbox[1] for _path, _image, bbox in loaded)
    return content_height / max(1, tallest)


def transformed_bbox(
    image: Image.Image,
    bbox: tuple[int, int, int, int],
    scale: float,
    canvas: tuple[int, int],
    min_margin: int,
) -> tuple[int, int, int, int]:
    scaled_size = (
        max(1, round(image.width * scale)),
        max(1, round(image.height * scale)),
    )
    scaled_bbox = tuple(round(value * scale) for value in bbox)
    x = round(canvas[0] / 2 - scaled_size[0] / 2)
    y = round(canvas[1] - min_margin - scaled_size[1])
    return (
        scaled_bbox[0] + x,
        scaled_bbox[1] + y,
        scaled_bbox[2] + x,
        scaled_bbox[3] + y,
    )


def required_canvas(
    loaded: list[tuple[Path, Image.Image, tuple[int, int, int, int]]],
    scale: float,
    min_margin: int,
) -> tuple[int, int]:
    half_width = 0.0
    height_above_anchor = 0.0
    for _path, image, bbox in loaded:
        scaled_w = max(1, round(image.width * scale))
        scaled_h = max(1, round(image.height * scale))
        scaled_bbox = tuple(round(value * scale) for value in bbox)
        left = scaled_bbox[0] - scaled_w / 2
        right = scaled_bbox[2] - scaled_w / 2
        top = scaled_bbox[1] - scaled_h
        half_width = max(half_width, -left, right)
        height_above_anchor = max(height_above_anchor, -top)
    width = math.ceil((half_width + min_margin) * 2)
    height = math.ceil(height_above_anchor + min_margin * 2)
    return width, height


def resize_group(
    loaded: list[tuple[Path, Image.Image, tuple[int, int, int, int]]],
    canvas: tuple[int, int],
    scale: float,
    min_margin: int,
    resample_name: str | None,
    out_dir: Path | None,
) -> dict[str, object]:
    if min_margin < 0 or canvas[0] <= min_margin * 2 or canvas[1] <= min_margin * 2:
        raise ValueError("min margin leaves no usable canvas area")

    required = required_canvas(loaded, scale, min_margin)
    placements = [
        transformed_bbox(image, bbox, scale, canvas, min_margin)
        for _path, image, bbox in loaded
    ]
    bad = [
        index
        for index, bbox in enumerate(placements)
        if bbox[0] < min_margin
        or bbox[1] < min_margin
        or canvas[0] - bbox[2] < min_margin
        or canvas[1] - bbox[3] < min_margin
    ]
    if bad:
        raise ValueError(
            "content does not fit the requested canvas; "
            f"required_canvas={required[0]}x{required[1]} failed_frames={','.join(map(str, bad))}"
        )

    if resample_name:
        resample = (
            Image.Resampling.NEAREST
            if resample_name == "nearest"
            else Image.Resampling.LANCZOS
        )
    else:
        resample = Image.Resampling.NEAREST if scale >= 1 else Image.Resampling.LANCZOS

    rendered: list[tuple[Path, Image.Image]] = []
    for path, image, _bbox in loaded:
        scaled_size = (
            max(1, round(image.width * scale)),
            max(1, round(image.height * scale)),
        )
        scaled = image.resize(scaled_size, resample)
        x = round(canvas[0] / 2 - scaled.width / 2)
        y = round(canvas[1] - min_margin - scaled.height)
        output = Image.new("RGBA", canvas, (0, 0, 0, 0))
        output.alpha_composite(scaled, (x, y))
        destination = (out_dir / path.name) if out_dir else path
        rendered.append((destination, output))

    if out_dir:
        out_dir.mkdir(parents=True, exist_ok=True)
    temp_paths: list[Path] = []
    try:
        for destination, image in rendered:
            temp_path = destination.with_name(f".{destination.name}.{os.getpid()}.tmp")
            image.save(temp_path, format="PNG")
            temp_paths.append(temp_path)
        for (destination, _image), temp_path in zip(rendered, temp_paths):
            temp_path.replace(destination)
        temp_paths.clear()
    finally:
        for temp_path in temp_paths:
            temp_path.unlink(missing_ok=True)

    return {
        "ok": True,
        "canvas_w": canvas[0],
        "canvas_h": canvas[1],
        "min_margin": min_margin,
        "content_scale": round(scale, 8),
        "frames": [destination.name for destination, _image in rendered],
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--frames", nargs="+")
    parser.add_argument("--list", default=None)
    parser.add_argument("--canvas", required=True, type=parse_canvas)
    size_group = parser.add_mutually_exclusive_group(required=True)
    size_group.add_argument("--content-scale", type=float)
    size_group.add_argument("--content-height", type=int)
    parser.add_argument("--min-margin", type=int, default=None)
    parser.add_argument("--resample", choices=("nearest", "lanczos"), default=None)
    parser.add_argument("--out-dir", default=None)
    args = parser.parse_args(argv)

    frames = read_frame_list(args)
    loaded = load_frames(frames)
    scale = choose_scale(loaded, args.content_scale, args.content_height)
    min_margin = (
        default_min_margin(args.canvas)
        if args.min_margin is None
        else args.min_margin
    )
    result = resize_group(
        loaded,
        args.canvas,
        scale,
        min_margin,
        args.resample,
        Path(args.out_dir) if args.out_dir else None,
    )
    print(json.dumps(result, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
