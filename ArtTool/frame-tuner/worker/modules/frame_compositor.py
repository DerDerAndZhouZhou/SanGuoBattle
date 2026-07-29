from __future__ import annotations

import argparse
import json
import math
import os
import re
from pathlib import Path

from PIL import Image


SAFE_NAME = re.compile(r"^[A-Za-z0-9_]+$")


def read_plan(plan_path: Path) -> list[dict[str, object]]:
    payload = json.loads(plan_path.read_text(encoding="utf-8"))
    frames = payload.get("frames") if isinstance(payload, dict) else None
    if not isinstance(frames, list) or not frames:
        raise ValueError("plan.frames must be a non-empty array")

    checked: list[dict[str, object]] = []
    for index, frame in enumerate(frames):
        if not isinstance(frame, dict):
            raise ValueError(f"plan frame {index} must be an object")
        old_img = frame.get("img")
        base = frame.get("base")
        effects = frame.get("effects", [])
        if not isinstance(old_img, int) or old_img < 0:
            raise ValueError(f"plan frame {index}.img must be a non-negative integer")
        base_path = checked_png(base, f"plan frame {index}.base")
        if not isinstance(effects, list):
            raise ValueError(f"plan frame {index}.effects must be an array")

        checked_effects: list[dict[str, object]] = []
        for effect_index, effect in enumerate(effects):
            if not isinstance(effect, dict):
                raise ValueError(f"plan frame {index} effect {effect_index} must be an object")
            file_path = checked_png(
                effect.get("file"),
                f"plan frame {index} effect {effect_index}.file",
            )
            legacy_scale = effect.get("scale")
            sx = finite_number(
                effect.get("sx", legacy_scale),
                "sx",
            )
            sy = finite_number(
                effect.get("sy", legacy_scale),
                "sy",
            )
            dx = finite_number(effect.get("dx"), "dx")
            dy = finite_number(effect.get("dy"), "dy")
            alpha = finite_number(effect.get("alpha"), "alpha")
            order = effect.get("order")
            if not 0.05 <= sx <= 8 or not 0.05 <= sy <= 8:
                raise ValueError("effect sx/sy must be in 0.05..8")
            if not 0 <= alpha <= 1:
                raise ValueError("effect alpha must be in 0..1")
            if order not in ("above", "below"):
                raise ValueError("effect order must be above or below")
            checked_effects.append(
                {
                    "file": file_path,
                    "sx": sx,
                    "sy": sy,
                    "dx": dx,
                    "dy": dy,
                    "order": order,
                    "alpha": alpha,
                    "y_up": payload.get("version") == 2,
                }
            )
        checked.append({"img": old_img, "base": base_path, "effects": checked_effects})
    return checked


def checked_png(value: object, label: str) -> Path:
    if not isinstance(value, str):
        raise ValueError(f"{label} must be a path")
    path = Path(value)
    if not path.is_absolute() or path.suffix.lower() != ".png" or not path.is_file():
        raise ValueError(f"{label} must be an existing absolute PNG path")
    return path


def finite_number(value: object, label: str) -> float:
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        raise ValueError(f"{label} must be a number")
    number = float(value)
    if not math.isfinite(number):
        raise ValueError(f"{label} must be finite")
    return number


def nontransparent_pixels(image: Image.Image) -> int:
    histogram = image.getchannel("A").histogram()
    return image.width * image.height - histogram[0]


def prepare_effect(effect: dict[str, object]) -> Image.Image:
    with Image.open(effect["file"]) as opened:
        image = opened.convert("RGBA")
    sx = float(effect["sx"])
    sy = float(effect["sy"])
    size = (
        max(1, round(image.width * sx)),
        max(1, round(image.height * sy)),
    )
    if size != image.size:
        resample = (
            Image.Resampling.NEAREST
            if sx >= 1 and sy >= 1
            else Image.Resampling.LANCZOS
        )
        image = image.resize(size, resample)
    alpha = float(effect["alpha"])
    if alpha < 1:
        channel = image.getchannel("A").point(lambda value: round(value * alpha))
        image.putalpha(channel)
    return image


def place_effect(
    canvas: Image.Image,
    effect_image: Image.Image,
    dx: float,
    dy: float,
    y_up: bool,
) -> int:
    x = round(canvas.width / 2 + dx - effect_image.width / 2)
    y = round(canvas.height + (-dy if y_up else dy) - effect_image.height)
    left = max(0, x)
    top = max(0, y)
    right = min(canvas.width, x + effect_image.width)
    bottom = min(canvas.height, y + effect_image.height)

    total = nontransparent_pixels(effect_image)
    if left >= right or top >= bottom:
        return total
    source_box = (left - x, top - y, right - x, bottom - y)
    visible = effect_image.crop(source_box)
    clipped = total - nontransparent_pixels(visible)
    canvas.alpha_composite(visible, (left, top))
    return clipped


def compose_frame(frame: dict[str, object]) -> tuple[Image.Image, int]:
    with Image.open(frame["base"]) as opened:
        base = opened.convert("RGBA")
    canvas = Image.new("RGBA", base.size, (0, 0, 0, 0))
    effects = frame["effects"]
    clipped = 0

    for order in ("below", "above"):
        if order == "above":
            canvas.alpha_composite(base)
        for effect in effects:
            if effect["order"] != order:
                continue
            prepared = prepare_effect(effect)
            clipped += place_effect(
                canvas,
                prepared,
                float(effect["dx"]),
                float(effect["dy"]),
                bool(effect["y_up"]),
            )
    return canvas, clipped


def compose_effect_frame(
    canvas_size: tuple[int, int],
    effects: list[dict[str, object]],
) -> tuple[Image.Image, int]:
    """Bake only effect pixels onto a transparent project canvas."""
    canvas = Image.new("RGBA", canvas_size, (0, 0, 0, 0))
    clipped = 0
    for effect in effects:
        prepared = prepare_effect(effect)
        clipped += place_effect(
            canvas,
            prepared,
            float(effect["dx"]),
            float(effect["dy"]),
            bool(effect.get("y_up", True)),
        )
    return canvas, clipped


def write_outputs(
    frames: list[dict[str, object]],
    out_dir: Path,
    name_prefix: str,
    state: str,
) -> dict[str, object]:
    out_dir.mkdir(parents=True, exist_ok=True)
    rendered: list[tuple[Path, Image.Image, int, int]] = []
    for new_img, frame in enumerate(frames):
        image, clipped = compose_frame(frame)
        out_path = out_dir / f"{name_prefix}_{state}_{new_img}.png"
        rendered.append((out_path, image, int(frame["img"]), clipped))

    temp_paths: list[Path] = []
    results: list[dict[str, object]] = []
    try:
        for out_path, image, old_img, clipped in rendered:
            temp_path = out_path.with_name(f".{out_path.name}.{os.getpid()}.tmp")
            image.save(temp_path, format="PNG")
            temp_paths.append(temp_path)
            results.append(
                {
                    "i": len(results),
                    "file": out_path.name,
                    "clipped_px": clipped,
                }
            )
        for (out_path, _image, _old_img, _clipped), temp_path in zip(rendered, temp_paths):
            temp_path.replace(out_path)
        temp_paths.clear()
    finally:
        for temp_path in temp_paths:
            temp_path.unlink(missing_ok=True)

    return {
        "frames": results,
        "img_map": [
            {"from": old_img, "to": new_img}
            for new_img, (_path, _image, old_img, _clipped) in enumerate(rendered)
        ],
        "all_ok": len(results) == len(frames),
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--plan", required=True)
    parser.add_argument("--out-dir", required=True)
    parser.add_argument("--name-prefix", required=True)
    parser.add_argument("--state", required=True)
    parser.add_argument("--json-out", required=True)
    args = parser.parse_args(argv)

    if not SAFE_NAME.fullmatch(args.name_prefix):
        parser.error("--name-prefix must contain only letters, digits, or underscores")
    if not SAFE_NAME.fullmatch(args.state):
        parser.error("--state must contain only letters, digits, or underscores")

    frames = read_plan(Path(args.plan))
    result = write_outputs(frames, Path(args.out_dir), args.name_prefix, args.state)
    json_out = Path(args.json_out)
    json_out.parent.mkdir(parents=True, exist_ok=True)
    json_out.write_text(
        json.dumps(result, ensure_ascii=False, indent=2) + "\n",
        encoding="utf-8",
    )
    print(json.dumps(result, ensure_ascii=False))
    return 0 if result["all_ok"] else 2


if __name__ == "__main__":
    raise SystemExit(main())
