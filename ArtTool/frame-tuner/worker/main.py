"""Command-line entry point for one Frame Tuner JSON worker job."""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path


FRAME_TUNER_ROOT = Path(__file__).resolve().parents[1]
ART_TOOL_ROOT = Path(__file__).resolve().parents[2]
for root in (FRAME_TUNER_ROOT, ART_TOOL_ROOT):
    if str(root) not in sys.path:
        sys.path.insert(0, str(root))

from worker.protocol import (
    atomic_write_json,
    dispatch,
    failure_response,
    read_strict_json,
)


def emit_progress(value: dict[str, object]) -> None:
    print(
        json.dumps(
            value,
            ensure_ascii=False,
            separators=(",", ":"),
            allow_nan=False,
        ),
        flush=True,
    )


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--request", required=True)
    parser.add_argument("--response", required=True)
    args = parser.parse_args(argv)
    request_path = Path(args.request).resolve()
    response_path = Path(args.response).resolve()
    try:
        request = read_strict_json(request_path)
        response = dispatch(request, emit=emit_progress)
    except Exception as exc:
        response = failure_response(request_path, exc)
    atomic_write_json(response_path, response)
    return 0 if response.get("ok") is True else 1


if __name__ == "__main__":
    raise SystemExit(main())
