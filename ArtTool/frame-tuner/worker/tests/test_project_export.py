from __future__ import annotations

import argparse
import hashlib
import io
import json
import struct
import sys
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path

from PIL import Image, ImageDraw

from worker.modules import anim_packer
from worker.modules.anim_packer import (
    BundleError,
    compile_main_project,
    compile_vfx_projects,
    verify_bundle,
)
from worker.protocol import dispatch

ART_TOOL_ROOT = Path(__file__).resolve().parents[3]
if str(ART_TOOL_ROOT) not in sys.path:
    sys.path.insert(0, str(ART_TOOL_ROOT))
from shared import manifest


class ProjectExportTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory()
        self.root = Path(self.temporary.name)
        self.assets_root = self.root / "project"
        (self.assets_root / "assets").mkdir(parents=True)
        self.output_root = self.root / "Game" / "resources" / "art"
        self.project = self._project_fixture()

    def tearDown(self) -> None:
        self.temporary.cleanup()

    def _add_asset(
        self,
        asset_id: str,
        color: tuple[int, int, int, int],
        kind: str,
        source_state: str,
        source_index: int,
    ) -> None:
        image = Image.new("RGBA", (64, 64), (0, 0, 0, 0))
        draw = ImageDraw.Draw(image)
        if kind == "body":
            draw.rectangle((18, 8, 45, 59), fill=color)
        else:
            draw.polygon(((4, 32), (32, 12), (59, 32), (32, 51)), fill=color)
        stream = io.BytesIO()
        image.save(stream, format="PNG")
        payload = stream.getvalue()
        digest = hashlib.sha256(payload).hexdigest()
        entry = f"assets/{digest}.png"
        (self.assets_root / entry).write_bytes(payload)
        self.project["assets"][asset_id] = {
            "entry": entry,
            "sha256": digest,
            "width": 64,
            "height": 64,
            "kind": kind,
            "source_state": source_state,
            "source_index": source_index,
        }

    @staticmethod
    def _transform(
        x: float = 0,
        y: float = 0,
        scale_x: float = 1,
        scale_y: float = 1,
        opacity: float = 1,
    ) -> dict[str, float]:
        return {
            "x": x,
            "y": y,
            "scale_x": scale_x,
            "scale_y": scale_y,
            "opacity": opacity,
        }

    def _project_fixture(self) -> dict[str, object]:
        project: dict[str, object] = {
            "format": "HeroDefenseAnimationProject",
            "project_version": 1,
            "project_id": "11111111-1111-4111-8111-111111111111",
            "base_key": "hero/cao_cao",
            "canvas": [64, 64],
            "assets": {},
            "states": {},
        }
        self.project = project
        self._add_asset("body-attack-0", (110, 40, 30, 255), "body", "attack", 0)
        self._add_asset("body-attack-1", (130, 50, 35, 255), "body", "attack", 1)
        self._add_asset("body-idle-0", (90, 35, 25, 255), "body", "idle", 0)
        self._add_asset("embedded-above", (255, 220, 80, 210), "effect", "fx", 0)
        self._add_asset("embedded-below", (70, 120, 255, 180), "effect", "fx", 1)
        self._add_asset("slash-a", (255, 255, 255, 220), "effect", "fx", 2)
        self._add_asset("slash-b", (255, 80, 40, 180), "effect", "fx", 3)
        self._add_asset("slash-idle", (80, 255, 180, 200), "effect", "fx", 4)

        project["states"] = {
            "attack": {
                "loop": False,
                "hide_hp": True,
                "vfx_overlay_order": "above",
                "columns": [
                    {
                        "id": "attack-a",
                        "asset_id": "body-attack-0",
                        "duration": 0.1,
                        "transform": self._transform(2, -3, 1.25, 0.75, 0.8),
                    },
                    {
                        "id": "attack-b",
                        "asset_id": "body-attack-1",
                        "duration": 0.2,
                        "transform": self._transform(),
                    },
                ],
                "events": [
                    {"id": "event-hit", "column_id": "attack-b", "name": "hit"},
                ],
                "effect_rows": [
                    {
                        "id": "embedded-row-above",
                        "name": "前景火花",
                        "output": "embedded",
                        "embedded_order": "above",
                        "vfx_id": "",
                        "stamps": [
                            {
                                "id": "embedded-stamp-a",
                                "column_id": "attack-a",
                                "asset_id": "embedded-above",
                                "transform": self._transform(),
                            },
                            {
                                "id": "embedded-stamp-b",
                                "column_id": "attack-b",
                                "asset_id": "embedded-above",
                                "transform": self._transform(x=1),
                            },
                        ],
                    },
                    {
                        "id": "embedded-row-below",
                        "name": "后景烟尘",
                        "output": "embedded",
                        "embedded_order": "below",
                        "vfx_id": "",
                        "stamps": [
                            {
                                "id": "embedded-stamp-c",
                                "column_id": "attack-b",
                                "asset_id": "embedded-below",
                                "transform": self._transform(y=1),
                            },
                        ],
                    },
                    {
                        "id": "slash-row-a",
                        "name": "刀光白",
                        "output": "vfx",
                        "embedded_order": "above",
                        "vfx_id": "slash",
                        "stamps": [
                            {
                                "id": "slash-stamp-a",
                                "column_id": "attack-b",
                                "asset_id": "slash-a",
                                "transform": self._transform(x=2, scale_x=0.75),
                            },
                        ],
                    },
                    {
                        "id": "slash-row-b",
                        "name": "刀光红",
                        "output": "vfx",
                        "embedded_order": "below",
                        "vfx_id": "slash",
                        "stamps": [
                            {
                                "id": "slash-stamp-b",
                                "column_id": "attack-b",
                                "asset_id": "slash-b",
                                "transform": self._transform(y=2, opacity=0.5),
                            },
                        ],
                    },
                ],
            },
            "idle": {
                "loop": True,
                "hide_hp": False,
                "vfx_overlay_order": "below",
                "columns": [
                    {
                        "id": "idle-a",
                        "asset_id": "body-idle-0",
                        "duration": 0.3,
                        "transform": self._transform(),
                    },
                    {
                        "id": "idle-b",
                        "asset_id": "body-idle-0",
                        "duration": 0.4,
                        "transform": self._transform(),
                    },
                    {
                        "id": "idle-c",
                        "asset_id": "body-idle-0",
                        "duration": 0.5,
                        "transform": self._transform(),
                    },
                ],
                "events": [],
                "effect_rows": [
                    {
                        "id": "embedded-row-idle-gap",
                        "name": "待机断轨",
                        "output": "embedded",
                        "embedded_order": "above",
                        "vfx_id": "",
                        "stamps": [
                            {
                                "id": "embedded-idle-a",
                                "column_id": "idle-a",
                                "asset_id": "embedded-above",
                                "transform": self._transform(),
                            },
                            {
                                "id": "embedded-idle-c",
                                "column_id": "idle-c",
                                "asset_id": "embedded-above",
                                "transform": self._transform(),
                            },
                        ],
                    },
                    {
                        "id": "slash-row-idle",
                        "name": "待机刀光",
                        "output": "vfx",
                        "embedded_order": "above",
                        "vfx_id": "slash",
                        "stamps": [
                            {
                                "id": "slash-stamp-idle",
                                "column_id": "idle-a",
                                "asset_id": "slash-idle",
                                "transform": self._transform(),
                            },
                        ],
                    },
                ],
            },
        }
        return project

    def _body_hashes(self) -> dict[str, str]:
        hashes = {}
        for asset_id, asset in self.project["assets"].items():
            if asset["kind"] == "body":
                path = self.assets_root / asset["entry"]
                hashes[asset_id] = hashlib.sha256(path.read_bytes()).hexdigest()
        return hashes

    @staticmethod
    def _rewrite_definition(
        source: Path,
        target: Path,
        mutate,
    ) -> None:
        payload = source.read_bytes()
        magic, version, reserved, json_length = struct.unpack_from("<4sHHI", payload, 0)
        definition = json.loads(payload[12:12 + json_length].decode("utf-8"))
        mutate(definition)
        json_bytes = json.dumps(
            definition,
            ensure_ascii=False,
            separators=(",", ":"),
        ).encode("utf-8")
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(
            struct.pack("<4sHHI", magic, version, reserved, len(json_bytes))
            + json_bytes
            + payload[12 + json_length:]
        )

    def test_compiles_main_and_shared_multistate_vfx_without_mutating_body_assets(self):
        main_path = self.output_root / "hero" / "cao_cao.hdanim"
        before = self._body_hashes()
        main_report = compile_main_project(
            self.project,
            self.assets_root,
            main_path,
        )
        reports = compile_vfx_projects(
            self.project,
            self.assets_root,
            ["slash", "slash"],
            self.output_root / "vfx",
        )
        after = self._body_hashes()

        self.assertTrue(main_report["all_ok"])
        self.assertEqual(main_report["container_version"], 1)
        self.assertEqual(main_report["data_version"], 2)
        self.assertEqual(len(reports), 1)
        self.assertTrue(reports[0]["all_ok"])
        self.assertEqual(before, after)

        definition, main_atlases, _ = anim_packer._read_bundle(main_path)
        self.assertEqual(definition["data_version"], 2)
        self.assertEqual(definition["base_key"], "hero/cao_cao")
        self.assertEqual(definition["canvas"], [64, 64])
        attack = definition["states"]["attack"]
        self.assertEqual([frame["dur"] for frame in attack["frames"]], [0.1, 0.2])
        self.assertEqual(attack["events"], [{"frame": 1, "name": "hit"}])
        self.assertIs(attack["hide_hp"], True)
        self.assertIs(attack["loop"], False)
        self.assertEqual(
            attack["self_keys"],
            [
                {
                    "at": 0,
                    "dx": 2,
                    "dy": -3,
                    "sx": 1.25,
                    "sy": 0.75,
                    "alpha": 0.8,
                },
                {
                    "at": 1,
                    "dx": 0,
                    "dy": 0,
                    "sx": 1,
                    "sy": 1,
                    "alpha": 1,
                },
            ],
        )
        self.assertEqual(
            [track["order"] for track in attack["tracks"]],
            ["above", "below"],
        )
        self.assertEqual(
            [[cell["at"] for cell in track["cells"]] for track in attack["tracks"]],
            [[0, 1], [1]],
        )
        self.assertTrue(all(track["src"] == "" for track in attack["tracks"]))
        self.assertTrue(all(track["src_state"] == "" for track in attack["tracks"]))
        idle = definition["states"]["idle"]
        self.assertNotIn("self_keys", idle)
        self.assertEqual(
            [[cell["at"] for cell in track["cells"]] for track in idle["tracks"]],
            [[0], [2]],
        )
        self.assertEqual(
            [track["order"] for track in idle["tracks"]],
            ["above", "above"],
        )

        expected_above = Image.open(
            self.assets_root / self.project["assets"]["embedded-above"]["entry"],
        ).convert("RGBA")
        expected_below = Image.open(
            self.assets_root / self.project["assets"]["embedded-below"]["entry"],
        ).convert("RGBA")
        for cell in attack["tracks"][0]["cells"]:
            restored = anim_packer._restore_frame(
                definition,
                main_atlases,
                cell["f"],
            )
            self.assertEqual(restored.tobytes(), expected_above.tobytes())
        restored_below = anim_packer._restore_frame(
            definition,
            main_atlases,
            attack["tracks"][1]["cells"][0]["f"],
        )
        self.assertEqual(restored_below.tobytes(), expected_below.tobytes())

        vfx_path = self.output_root / "vfx" / "slash.hdanim"
        vfx_definition, vfx_atlases, _ = anim_packer._read_bundle(vfx_path)
        self.assertEqual(vfx_definition["base_key"], "vfx/slash")
        self.assertIn("attack", vfx_definition["states"])
        self.assertIn("idle", vfx_definition["states"])
        self.assertEqual(vfx_definition["states"]["attack"]["order"], "above")
        self.assertEqual(vfx_definition["states"]["idle"]["order"], "below")
        self.assertNotIn("tracks", vfx_definition["states"]["attack"])
        self.assertNotIn("self_keys", vfx_definition["states"]["attack"])
        self.assertEqual(
            [frame["dur"] for frame in vfx_definition["states"]["attack"]["frames"]],
            [0.1, 0.2],
        )
        first = vfx_definition["states"]["attack"]["frames"][0]["f"]
        second = vfx_definition["states"]["attack"]["frames"][1]["f"]
        self.assertIsNone(
            anim_packer._restore_frame(vfx_definition, vfx_atlases, first)
            .getchannel("A")
            .getbbox()
        )
        self.assertIsNotNone(
            anim_packer._restore_frame(vfx_definition, vfx_atlases, second)
            .getchannel("A")
            .getbbox()
        )
        composed = anim_packer._restore_frame(
            vfx_definition,
            vfx_atlases,
            second,
        )
        red, green, blue, alpha = composed.getpixel((32, 32))
        self.assertEqual((red, green, blue, alpha), (255, 187, 172, 232))

        idle_vfx_frames = vfx_definition["states"]["idle"]["frames"]
        self.assertEqual(
            [frame["dur"] for frame in idle_vfx_frames],
            [0.3, 0.4, 0.5],
        )
        for timeline_index in (1, 2):
            frame_index = idle_vfx_frames[timeline_index]["f"]
            self.assertIsNone(
                anim_packer._restore_frame(
                    vfx_definition,
                    vfx_atlases,
                    frame_index,
                )
                .getchannel("A")
                .getbbox()
            )
        verify_bundle(main_path, expected_base_key="hero/cao_cao")
        verify_bundle(vfx_path, expected_base_key="vfx/slash")

    def test_project_export_normalizes_extended_32_frames_to_logical_offsets(self):
        image = Image.new("RGBA", (56, 64), (40, 120, 220, 255))
        stream = io.BytesIO()
        image.save(stream, format="PNG")
        payload = stream.getvalue()
        digest = hashlib.sha256(payload).hexdigest()
        entry = f"assets/{digest}.png"
        (self.assets_root / entry).write_bytes(payload)
        project = {
            "format": "HeroDefenseAnimationProject",
            "project_version": 2,
            "project_id": "22222222-2222-4222-8222-222222222222",
            "base_key": "hero/extended",
            "canvas": [32, 32],
            "assets": {
                "body": {
                    "entry": entry,
                    "sha256": digest,
                    "width": 56,
                    "height": 64,
                    "kind": "body",
                    "source_state": "attack",
                    "source_index": 0,
                },
            },
            "states": {
                "attack": {
                    "loop": False,
                    "hide_hp": True,
                    "canvas_ext": [8, 16, 32],
                    "vfx_overlay_order": "above",
                    "columns": [{
                        "id": "attack-column",
                        "asset_id": "body",
                        "duration": 0.04,
                        "transform": self._transform(),
                    }],
                    "events": [],
                    "effect_rows": [],
                },
            },
        }
        output = self.output_root / "hero" / "extended.hdanim"

        compile_main_project(project, self.assets_root, output)
        definition, _atlases, _bytes = anim_packer._read_bundle(output)

        self.assertEqual(definition["canvas"], [32, 32])
        frame_index = definition["states"]["attack"]["frames"][0]["f"]
        self.assertEqual(definition["frames"][frame_index]["off"], [-8, -32])
        self.assertIs(definition["states"]["attack"]["hide_hp"], True)

    def test_raw_packer_accepts_v2_32_sidecar_and_legacy_v1_64_sidecar(self):
        cases = [
            ("raw32", (32, 32), (8, 16, 32), 2),
            ("raw64", (64, 64), (16, 32, 64), 1),
        ]
        for leaf, logical, ext, version in cases:
            with self.subTest(version=version):
                base_key = f"hero/{leaf}"
                src_dir = self.root / leaf / "art" / "hero"
                src_dir.mkdir(parents=True)
                source_size = (
                    logical[0] + ext[0] + ext[1],
                    logical[1] + ext[2],
                )
                Image.new("RGBA", source_size, (255, 255, 255, 255)).save(
                    src_dir / f"{leaf}_attack_0.png"
                )
                anim_path = src_dir / f"{leaf}.anim.json"
                anim_path.write_text(
                    json.dumps(
                        {
                            "version": 1,
                            "base_key": base_key,
                            "states": {
                                "attack": {
                                    "loop": False,
                                    "frames": [{"img": 0, "dur": 0.04}],
                                }
                            },
                        }
                    ),
                    encoding="utf-8",
                )
                sidecar = {
                    "version": version,
                    "base_key": base_key,
                    "state": "attack",
                    "ext": list(ext),
                }
                if version == 2:
                    sidecar["canvas"] = list(logical)
                (src_dir / f"{leaf}.attack.canvas.json").write_text(
                    json.dumps(sidecar),
                    encoding="utf-8",
                )
                output = self.root / leaf / "out" / "hero" / f"{leaf}.hdanim"

                anim_packer.pack_bundle(
                    argparse.Namespace(
                        base_key=base_key,
                        src_dir=str(src_dir),
                        anim_json=str(anim_path),
                        out=str(output),
                        fxmix=[],
                        json_out=None,
                    )
                )
                definition, _atlases, _bytes = anim_packer._read_bundle(output)
                self.assertEqual(definition["canvas"], list(logical))
                frame = definition["frames"][0]
                self.assertEqual(frame["off"], [-ext[0], -ext[2]])

    def test_verifier_allows_tmp_path_only_with_explicit_expected_base_key(self):
        main_path = self.output_root / "hero" / "cao_cao.hdanim"
        compile_main_project(self.project, self.assets_root, main_path)
        formal_temp = self.output_root / "hero" / ".cao_cao.hdanim.install.tmp"
        formal_temp.write_bytes(main_path.read_bytes())

        report = verify_bundle(
            formal_temp,
            expected_base_key="hero/cao_cao",
        )
        self.assertEqual(report["base_key"], "hero/cao_cao")

        with self.assertRaisesRegex(BundleError, "bundle base_key"):
            verify_bundle(
                formal_temp,
                expected_base_key="hero/wrong",
            )
        with self.assertRaisesRegex(BundleError, "扩展名必须为 .hdanim"):
            verify_bundle(formal_temp)

    def test_protocol_dispatches_real_project_compilers_inside_job(self):
        job = self.root / "job"
        project_root = job / "project"
        assets_root = project_root
        output_root = job / "output"
        project_root.mkdir(parents=True)
        for entry in (self.assets_root / "assets").iterdir():
            target = project_root / "assets" / entry.name
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(entry.read_bytes())
        project_path = project_root / "project.json"
        project_path.write_text(
            json.dumps(self.project, ensure_ascii=False, allow_nan=False),
            encoding="utf-8",
        )
        main_output = output_root / "hero" / "cao_cao.hdanim"
        main = dispatch(
            {
                "protocol_version": 1,
                "job_id": "project-main",
                "command": "export_main_bundle",
                "payload": {
                    "temp_dir": str(job),
                    "project_path": str(project_path),
                    "assets_root": str(assets_root),
                    "output_path": str(main_output),
                },
            },
            emit=lambda _: None,
        )
        self.assertTrue(main["result"]["all_ok"])
        verify_bundle(main_output, expected_base_key="hero/cao_cao")

        vfx = dispatch(
            {
                "protocol_version": 1,
                "job_id": "project-vfx",
                "command": "export_vfx_bundles",
                "payload": {
                    "temp_dir": str(job),
                    "project_path": str(project_path),
                    "assets_root": str(assets_root),
                    "selected_vfx_ids": ["slash", "slash", "INVALID"],
                    "output_root": str(output_root / "vfx"),
                },
            },
            emit=lambda _: None,
        )
        reports = vfx["result"]["bundles"]
        by_id = {item["vfx_id"]: item for item in reports}
        self.assertEqual(set(by_id), {"slash", "INVALID"})
        self.assertTrue(by_id["slash"]["all_ok"])
        self.assertFalse(by_id["INVALID"]["all_ok"])
        verify_bundle(output_root / "vfx" / "slash.hdanim", expected_base_key="vfx/slash")

    def test_invalid_vfx_id_reports_failure_without_touching_path_or_blocking_valid_id(self):
        vfx_root = self.output_root / "vfx"
        vfx_root.mkdir(parents=True)
        invalid_target = vfx_root / "INVALID.hdanim"
        invalid_target.write_bytes(b"old-invalid")

        reports = compile_vfx_projects(
            self.project,
            self.assets_root,
            ["INVALID", "slash"],
            vfx_root,
        )

        self.assertEqual(len(reports), 2)
        self.assertEqual(reports[0]["vfx_id"], "INVALID")
        self.assertFalse(reports[0]["all_ok"])
        self.assertNotIn("path", reports[0])
        self.assertTrue(reports[1]["all_ok"])
        self.assertEqual(invalid_target.read_bytes(), b"old-invalid")
        verify_bundle(vfx_root / "slash.hdanim", expected_base_key="vfx/slash")

    def test_vfx_failure_keeps_old_bundle_and_does_not_block_other_ids(self):
        missing = self.project["assets"]["slash-a"].copy()
        missing["entry"] = "assets/" + "f" * 64 + ".png"
        missing["sha256"] = "f" * 64
        self.project["assets"]["missing-vfx"] = missing
        self.project["states"]["attack"]["effect_rows"].append(
            {
                "id": "bad-row",
                "name": "损坏特效",
                "output": "vfx",
                "embedded_order": "above",
                "vfx_id": "bad",
                "stamps": [
                    {
                        "id": "bad-stamp",
                        "column_id": "attack-a",
                        "asset_id": "missing-vfx",
                        "transform": self._transform(),
                    },
                ],
            },
        )
        vfx_root = self.output_root / "vfx"
        vfx_root.mkdir(parents=True)
        old_path = vfx_root / "bad.hdanim"
        old_path.write_bytes(b"old-bundle")

        reports = compile_vfx_projects(
            self.project,
            self.assets_root,
            ["bad", "slash"],
            vfx_root,
        )

        self.assertFalse(reports[0]["all_ok"])
        self.assertTrue(reports[1]["all_ok"])
        self.assertEqual(old_path.read_bytes(), b"old-bundle")
        verify_bundle(vfx_root / "slash.hdanim", expected_base_key="vfx/slash")

    def test_verifier_accepts_legacy_self_keys_without_scale_and_rejects_bad_scale(self):
        main_path = self.output_root / "hero" / "cao_cao.hdanim"
        compile_main_project(self.project, self.assets_root, main_path)
        legacy = self.root / "legacy" / "hero" / "cao_cao.hdanim"
        invalid = self.root / "invalid" / "hero" / "cao_cao.hdanim"

        def remove_scale(definition):
            for key in definition["states"]["attack"]["self_keys"]:
                key.pop("sx")
                key.pop("sy")

        self._rewrite_definition(main_path, legacy, remove_scale)
        verify_bundle(legacy, expected_base_key="hero/cao_cao")

        def invalidate_scale(definition):
            definition["states"]["attack"]["self_keys"][0]["sx"] = 0.01

        self._rewrite_definition(main_path, invalid, invalidate_scale)
        with self.assertRaisesRegex(BundleError, r"self_keys\.sx.*0\.05\.\.8"):
            verify_bundle(invalid, expected_base_key="hero/cao_cao")

        invalid_values = [
            ("sx", True),
            ("sy", False),
            ("sx", float("nan")),
            ("sy", float("inf")),
        ]
        for index, (field, value) in enumerate(invalid_values):
            target = (
                self.root
                / f"invalid-{index}"
                / "hero"
                / "cao_cao.hdanim"
            )

            def set_invalid(definition, field=field, value=value):
                definition["states"]["attack"]["self_keys"][0][field] = value

            self._rewrite_definition(main_path, target, set_invalid)
            with self.subTest(field=field, value=value):
                with self.assertRaises(BundleError):
                    verify_bundle(target, expected_base_key="hero/cao_cao")

    def test_manifest_has_one_callable_implementation_and_default_cli_target(self):
        game_root = self.root / "GameManifest"
        (game_root / "resources" / ".kept").mkdir(parents=True)
        (game_root / "resources" / ".kept" / "asset.bin").write_bytes(b"asset")
        (game_root / "settings").mkdir()
        (game_root / "settings" / "ignored.desc").write_text(
            "ignored",
            encoding="utf-8",
        )

        entries = manifest.collect_entries(game_root)
        self.assertEqual(
            [entry[0] for entry in entries],
            ["resources/.kept/asset.bin"],
        )
        report = manifest.regenerate(game_root)
        self.assertEqual(report["path"], str(game_root / "manifest.json"))
        self.assertEqual(report["files"], 1)
        payload = json.loads((game_root / "manifest.json").read_text(encoding="utf-8"))
        self.assertEqual(payload["version"], report["version"])

        stdout = io.StringIO()
        with redirect_stdout(stdout):
            self.assertEqual(
                manifest.main(["--game-root", str(game_root)]),
                0,
            )
        self.assertEqual(json.loads(stdout.getvalue())["files"], 1)


if __name__ == "__main__":
    unittest.main()
