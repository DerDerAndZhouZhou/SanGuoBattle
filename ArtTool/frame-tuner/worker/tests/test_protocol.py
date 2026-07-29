import contextlib
import io
import json
import os
import tempfile
import unittest
from pathlib import Path

from PIL import Image

from worker import main as worker_main
from worker.protocol import (
    COMMAND_NAMES,
    HANDLERS,
    ProtocolError,
    dispatch,
    read_strict_json,
)


class ProtocolTests(unittest.TestCase):
    def test_ping_round_trip(self):
        request = {
            "protocol_version": 1,
            "job_id": "job-1",
            "command": "ping",
            "payload": {},
        }

        response = dispatch(request, emit=lambda _: None)

        self.assertIs(response["ok"], True)
        self.assertEqual(response["protocol_version"], 1)
        self.assertEqual(response["job_id"], "job-1")
        self.assertEqual(response["result"]["worker"], "FrameTunerWorker")

    def test_unknown_command_fails_closed(self):
        with self.assertRaisesRegex(ProtocolError, "unsupported command"):
            dispatch(
                {
                    "protocol_version": 1,
                    "job_id": "job-2",
                    "command": "shell",
                    "payload": {"command": "cmd.exe"},
                },
                emit=lambda _: None,
            )

    def test_protocol_version_rejects_bool_float_and_string(self):
        for value in (True, 1.0, "1"):
            with self.subTest(value=value):
                with self.assertRaisesRegex(ProtocolError, "unsupported protocol_version"):
                    dispatch(
                        {
                            "protocol_version": value,
                            "job_id": "job-version",
                            "command": "ping",
                            "payload": {},
                        },
                        emit=lambda _: None,
                    )

    def test_extra_request_fields_fail_closed(self):
        with self.assertRaisesRegex(ProtocolError, "unexpected request fields"):
            dispatch(
                {
                    "protocol_version": 1,
                    "job_id": "job-3",
                    "command": "ping",
                    "payload": {},
                    "shell": "cmd.exe",
                },
                emit=lambda _: None,
            )

    def test_command_registry_is_exact_and_ping_reports_it(self):
        expected = {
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
        }

        self.assertEqual(set(COMMAND_NAMES), expected)
        self.assertEqual(set(HANDLERS), expected)
        response = dispatch(
            {
                "protocol_version": 1,
                "job_id": "job-commands",
                "command": "ping",
                "payload": {},
            },
            emit=lambda _: None,
        )
        self.assertEqual(set(response["result"]["commands"]), expected)

    def test_duplicate_json_fields_are_rejected(self):
        with tempfile.TemporaryDirectory() as temporary:
            request_path = Path(temporary, "request.json")
            request_path.write_text(
                '{"protocol_version":1,"job_id":"one","job_id":"two",'
                '"command":"ping","payload":{}}',
                encoding="utf-8",
            )

            with self.assertRaisesRegex(ProtocolError, "duplicate JSON field"):
                read_strict_json(request_path)

    def test_project_export_rejects_old_fields_and_paths_outside_job(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            job = root / "job"
            job.mkdir()
            with self.assertRaisesRegex(ProtocolError, "unexpected payload fields"):
                dispatch(
                    {
                        "protocol_version": 1,
                        "job_id": "old-export",
                        "command": "export_main_bundle",
                        "payload": {
                            "temp_dir": str(job),
                            "src_dir": str(job),
                            "base_key": "hero/test",
                            "anim_json": str(job / "anim.json"),
                            "out": str(job / "output" / "hero" / "test.hdanim"),
                        },
                    },
                    emit=lambda _: None,
                )
            outside = root / "outside.json"
            outside.write_text("{}", encoding="utf-8")
            with self.assertRaisesRegex(ProtocolError, "inside temp_dir"):
                dispatch(
                    {
                        "protocol_version": 1,
                        "job_id": "outside-export",
                        "command": "export_main_bundle",
                        "payload": {
                            "temp_dir": str(job),
                            "project_path": str(outside),
                            "assets_root": str(job / "project"),
                            "output_path": str(job / "output" / "hero" / "test.hdanim"),
                        },
                    },
                    emit=lambda _: None,
                )
            project_root = job / "project"
            project_root.mkdir()
            project_path = project_root / "project.json"
            project_path.write_text("{}", encoding="utf-8")
            outside_assets = root / "outside-assets"
            outside_assets.mkdir()
            with self.assertRaisesRegex(ProtocolError, "inside temp_dir"):
                dispatch(
                    {
                        "protocol_version": 1,
                        "job_id": "outside-assets",
                        "command": "export_main_bundle",
                        "payload": {
                            "temp_dir": str(job),
                            "project_path": str(project_path),
                            "assets_root": str(outside_assets),
                            "output_path": str(job / "output" / "hero" / "test.hdanim"),
                        },
                    },
                    emit=lambda _: None,
                )
            with self.assertRaisesRegex(ProtocolError, "temp_dir/output"):
                dispatch(
                    {
                        "protocol_version": 1,
                        "job_id": "outside-output",
                        "command": "export_main_bundle",
                        "payload": {
                            "temp_dir": str(job),
                            "project_path": str(project_path),
                            "assets_root": str(project_root),
                            "output_path": str(job / "not-output" / "test.hdanim"),
                        },
                    },
                    emit=lambda _: None,
                )

    def test_project_json_rejects_duplicate_nonfinite_oversize_and_reparse_input(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            job = root / "job"
            project_root = job / "project"
            output = job / "output" / "hero" / "test.hdanim"
            project_root.mkdir(parents=True)
            payload = {
                "temp_dir": str(job),
                "project_path": str(project_root / "project.json"),
                "assets_root": str(project_root),
                "output_path": str(output),
            }
            for text, message in (
                ('{"format":"x","format":"y"}', "duplicate JSON field"),
                ('{"value":NaN}', "non-finite"),
                ('{"value":Infinity}', "non-finite"),
                ('{"value":1e999}', "non-finite"),
            ):
                (project_root / "project.json").write_text(text, encoding="utf-8")
                with self.subTest(text=text):
                    with self.assertRaisesRegex(ProtocolError, message):
                        dispatch(
                            {
                                "protocol_version": 1,
                                "job_id": "strict-project",
                                "command": "export_main_bundle",
                                "payload": payload,
                            },
                            emit=lambda _: None,
                        )
            (project_root / "project.json").write_bytes(b" " * (8 * 1024 * 1024 + 1))
            with self.assertRaisesRegex(ProtocolError, "8 MiB"):
                dispatch(
                    {
                        "protocol_version": 1,
                        "job_id": "large-project",
                        "command": "export_main_bundle",
                        "payload": payload,
                    },
                    emit=lambda _: None,
                )

            if hasattr(os, "symlink"):
                actual = job / "actual-project"
                actual.mkdir()
                (actual / "project.json").write_text("{}", encoding="utf-8")
                link = job / "linked-project"
                try:
                    os.symlink(actual, link, target_is_directory=True)
                except OSError:
                    return
                payload["project_path"] = str(link / "project.json")
                payload["assets_root"] = str(link)
                with self.assertRaisesRegex(ProtocolError, "reparse|symlink"):
                    dispatch(
                        {
                            "protocol_version": 1,
                            "job_id": "linked-project",
                            "command": "export_main_bundle",
                            "payload": payload,
                        },
                        emit=lambda _: None,
                    )

    def test_main_writes_aligned_failure_response_without_stdout_noise(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            request_path = root / "request.json"
            response_path = root / "response.json"
            request_path.write_text(
                json.dumps(
                    {
                        "protocol_version": 1,
                        "job_id": "job-failure",
                        "command": "shell",
                        "payload": {"command": "cmd.exe"},
                    }
                ),
                encoding="utf-8",
            )
            output = io.StringIO()

            with contextlib.redirect_stdout(output):
                exit_code = worker_main.main(
                    ["--request", str(request_path), "--response", str(response_path)]
                )

            self.assertEqual(exit_code, 1)
            self.assertEqual(output.getvalue(), "")
            response = json.loads(response_path.read_text(encoding="utf-8"))
            self.assertEqual(response["protocol_version"], 1)
            self.assertEqual(response["job_id"], "job-failure")
            self.assertIs(response["ok"], False)
            self.assertEqual(response["error"]["code"], "BAD_REQUEST")
            self.assertEqual(list(root.glob(".response.json.*.tmp")), [])

    def test_main_stdout_contains_only_progress_jsonl(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            source = root / "source.png"
            destination = root / "out"
            Image.new("RGBA", (16, 16), (255, 0, 0, 255)).save(source)
            request_path = root / "request.json"
            response_path = root / "response.json"
            request_path.write_text(
                json.dumps(
                    {
                        "protocol_version": 1,
                        "job_id": "job-progress",
                        "command": "resize_frames",
                        "payload": {
                            "temp_dir": str(root / "tmp"),
                            "frames": [str(source)],
                            "out_dir": str(destination),
                            "canvas": "64x64",
                            "content_scale": 1,
                        },
                    }
                ),
                encoding="utf-8",
            )
            output = io.StringIO()

            with contextlib.redirect_stdout(output):
                exit_code = worker_main.main(
                    ["--request", str(request_path), "--response", str(response_path)]
                )

            self.assertEqual(exit_code, 0)
            progress = [
                json.loads(line) for line in output.getvalue().splitlines() if line
            ]
            self.assertEqual(len(progress), 2)
            self.assertTrue(all(item["type"] == "progress" for item in progress))
            self.assertTrue(all(item["job_id"] == "job-progress" for item in progress))
            response = json.loads(response_path.read_text(encoding="utf-8"))
            self.assertEqual(response["job_id"], "job-progress")
            self.assertIs(response["ok"], True)


if __name__ == "__main__":
    unittest.main()
