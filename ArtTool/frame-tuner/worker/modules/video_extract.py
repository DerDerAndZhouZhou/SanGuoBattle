from __future__ import annotations

import argparse
import json
import math
import sys
from pathlib import Path

from PIL import Image


def positive_float(value: str) -> float:
    number = float(value)
    if not math.isfinite(number) or number <= 0:
        raise argparse.ArgumentTypeError("value must be greater than zero")
    return number


def positive_int(value: str) -> int:
    number = int(value)
    if number <= 0:
        raise argparse.ArgumentTypeError("value must be a positive integer")
    return number


def write_result(json_path: Path, payload: dict[str, object]) -> None:
    json_path.parent.mkdir(parents=True, exist_ok=True)
    json_path.write_text(
        json.dumps(payload, ensure_ascii=False, indent=2) + "\n",
        encoding="utf-8",
    )


def extract_frames(args: argparse.Namespace) -> dict[str, object]:
    try:
        import imageio_ffmpeg
    except ImportError as error:
        raise RuntimeError(
            "缺少 imageio-ffmpeg，视频导入不可用；请在当前 Python 环境安装 imageio-ffmpeg"
        ) from error

    video = Path(args.video)
    if not video.is_file():
        raise ValueError(f"视频文件不存在或不是普通文件: {video}")
    if not math.isfinite(args.start) or args.start < 0:
        raise ValueError("--start 必须是大于等于 0 的有限数值")
    if args.end is not None and (
        not math.isfinite(args.end) or args.end <= args.start
    ):
        raise ValueError("--end 必须是大于 --start 的有限数值")

    out_dir = Path(args.out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    generator = imageio_ffmpeg.read_frames(str(video), pix_fmt="rgb24")
    try:
        metadata = next(generator)
        size = metadata.get("size")
        if not isinstance(size, (tuple, list)) or len(size) != 2:
            raise RuntimeError("imageio-ffmpeg 未返回有效的视频尺寸")
        width, height = int(size[0]), int(size[1])
        if width <= 0 or height <= 0:
            raise RuntimeError("imageio-ffmpeg 返回了无效的视频尺寸")
        source_fps = float(metadata.get("fps") or 0)
        needs_clock = args.fps is not None or args.start > 0 or args.end is not None
        if needs_clock and (not math.isfinite(source_fps) or source_fps <= 0):
            raise RuntimeError("视频没有可用的 fps，无法按帧率或时间范围抽帧")

        files: list[str] = []
        truncated = False
        decoded_index = 0
        range_index = 0
        target_time = args.start
        for frame_bytes in generator:
            frame_time = decoded_index / source_fps if source_fps > 0 else 0.0
            decoded_index += 1
            if frame_time + 1e-9 < args.start:
                continue
            if args.end is not None and frame_time >= args.end - 1e-9:
                break

            if args.fps is not None:
                selected = frame_time + 1e-9 >= target_time
                if selected:
                    interval = 1.0 / args.fps
                    while target_time <= frame_time + 1e-9:
                        target_time += interval
            else:
                step = args.step or 1
                selected = range_index % step == 0
            range_index += 1
            if not selected:
                continue
            if len(files) >= args.max_frames:
                truncated = True
                break

            file_name = f"frame_{len(files) + 1:04d}.png"
            image = Image.frombytes("RGB", (width, height), frame_bytes)
            image.save(out_dir / file_name)
            files.append(file_name)
    finally:
        generator.close()

    return {
        "ok": True,
        "video": str(video.resolve()),
        "out_dir": str(out_dir.resolve()),
        "width": width,
        "height": height,
        "source_fps": source_fps,
        "sampling": (
            {"fps": args.fps}
            if args.fps is not None
            else {"step": args.step or 1}
        ),
        "start": args.start,
        "end": args.end,
        "frames": len(files),
        "files": files,
        "max_frames": args.max_frames,
        "truncated": truncated,
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="用 imageio-ffmpeg 把视频抽成顺序 PNG")
    parser.add_argument("--video", required=True)
    parser.add_argument("--out-dir", required=True)
    sampling = parser.add_mutually_exclusive_group()
    sampling.add_argument("--fps", type=positive_float)
    sampling.add_argument("--step", type=positive_int)
    parser.add_argument("--start", type=float, default=0.0)
    parser.add_argument("--end", type=float)
    parser.add_argument("--max-frames", type=positive_int, default=500)
    parser.add_argument("--json-out", required=True)
    args = parser.parse_args(argv)

    json_path = Path(args.json_out)
    try:
        payload = extract_frames(args)
    except Exception as error:
        message = str(error) or error.__class__.__name__
        try:
            write_result(json_path, {"ok": False, "error": message})
        except OSError:
            pass
        print(f"视频抽帧失败: {message}", file=sys.stderr)
        return 2

    write_result(json_path, payload)
    print(
        f"frames={payload['frames']} truncated={str(payload['truncated']).lower()} "
        f"out={payload['out_dir']}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
