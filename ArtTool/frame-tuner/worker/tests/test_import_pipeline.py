import hashlib
import json
import os
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from PIL import Image, ImageDraw

from worker.modules import anim_packer, sheet_slicer
from worker.protocol import (
    DEFAULT_STATES,
    ProtocolError,
    _publish_files,
    discover_hero_sheets,
    dispatch,
    parse_import_sheet,
)


def save_frame(path: Path, size: tuple[int, int] = (32, 32)) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    image = Image.new("RGBA", size, (0, 0, 0, 0))
    draw = ImageDraw.Draw(image)
    draw.rectangle((10, 8, 21, 29), fill=(30, 140, 220, 255))
    image.save(path)


def save_component_sheet(path: Path, count: int = 16) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    image = Image.new("RGBA", (count * 32, 48), (255, 0, 255, 255))
    draw = ImageDraw.Draw(image)
    for index in range(count):
        left = index * 32 + 9
        draw.rectangle((left, 10, left + 13, 39), fill=(20, 110, 230, 255))
    image.save(path)


def request(command: str, payload: dict[str, object], job_id: str = "job-test"):
    progress = []
    response = dispatch(
        {
            "protocol_version": 1,
            "job_id": job_id,
            "command": command,
            "payload": payload,
        },
        emit=progress.append,
    )
    return response["result"], progress


class ImportPipelineTests(unittest.TestCase):
    def test_default_hero_state_vocabulary_matches_current_contract(self):
        self.assertEqual(
            DEFAULT_STATES,
            (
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
            ),
        )

    def test_prepare_component_frames_keeps_existing_target_unchanged(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            frames_dir = root / "prepared"
            frames_dir.mkdir()
            sentinel = frames_dir / "sentinel.bin"
            sentinel.write_bytes(b"preserve-existing-target")

            with self.assertRaises(FileExistsError):
                sheet_slicer.prepare_component_frames(
                    root / "sheet.png",
                    frames_dir,
                    count=12,
                )

            self.assertTrue(frames_dir.is_dir())
            self.assertEqual(sentinel.read_bytes(), b"preserve-existing-target")

    def test_components_cells_and_bodyaware_split_modes(self):
        image = Image.new("RGBA", (96, 48), (0, 0, 0, 0))
        draw = ImageDraw.Draw(image)
        for index in range(3):
            left = index * 32 + 8
            draw.rectangle((left, 10, left + 15, 39), fill=(255, 200, 0, 255))

        components = sheet_slicer.split_components(image, 3)
        cells = sheet_slicer.split_cells(image, 3, 3, 1)
        bodyaware = sheet_slicer.split_cells_bodyaware(image, 3, 3, 1)

        self.assertEqual(len(components), 3)
        self.assertEqual(len(cells), 3)
        self.assertEqual(len(bodyaware), 3)
        self.assertTrue(all(sheet_slicer.alpha_bbox(frame) for frame in components))
        self.assertTrue(all(sheet_slicer.alpha_bbox(frame) for frame in cells))
        self.assertTrue(all(sheet_slicer.alpha_bbox(frame) for frame in bodyaware))

    def test_fixed_64_canvas_and_three_way_extension_canvas(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            frames = root / "frames"
            save_frame(frames / "frame_0001.png")
            fixed_out = root / "fixed"
            extended_out = root / "extended"
            temp_root = root / "tmp"

            fixed, _ = request(
                "slice_sheet",
                {
                    "temp_dir": str(temp_root),
                    "frames_dir": str(frames),
                    "out_dir": str(fixed_out),
                    "name_prefix": "hero",
                    "state": "idle",
                    "count": 1,
                    "canvas": "64x64",
                    "fixed_canvas": True,
                },
            )
            extended, _ = request(
                "slice_sheet",
                {
                    "temp_dir": str(temp_root),
                    "frames_dir": str(frames),
                    "out_dir": str(extended_out),
                    "name_prefix": "hero",
                    "state": "attack",
                    "count": 1,
                    "canvas": "64x64",
                    "fixed_canvas": True,
                    "ext": [16, 32, 64],
                },
            )

            with Image.open(fixed_out / "hero_idle_0.png") as fixed_png:
                self.assertEqual(fixed_png.size, (64, 64))
            with Image.open(extended_out / "hero_attack_0.png") as extended_png:
                self.assertEqual(extended_png.size, (112, 128))
            self.assertEqual((fixed["canvas_w"], fixed["canvas_h"]), (64, 64))
            self.assertEqual((extended["canvas_w"], extended["canvas_h"]), (112, 128))
            self.assertEqual(list(temp_root.iterdir()), [])

            for canvas, ext in (("32x32", [0, 0, 128]), ("64x64", [8, 0, 0])):
                with self.assertRaisesRegex(ProtocolError, "ext"):
                    request(
                        "slice_sheet",
                        {
                            "temp_dir": str(temp_root),
                            "frames_dir": str(frames),
                            "out_dir": str(root / "rejected"),
                            "name_prefix": "hero",
                            "state": "attack",
                            "count": 1,
                            "canvas": canvas,
                            "fixed_canvas": True,
                            "ext": ext,
                        },
                    )

    def test_raw_sheet_names_keep_full_state_and_ignore_legacy_versions(self):
        states = ["attack", "walk_left", "idle_up", "die"]
        self.assertEqual(
            parse_import_sheet(
                "Raw_Sheet/cao_cao/cao_cao_attack.png",
                states,
            ),
            {
                "name": "cao_cao",
                "base_key": "hero/cao_cao",
                "state": "attack",
                "rel": "Raw_Sheet/cao_cao/cao_cao_attack.png",
            },
        )
        self.assertEqual(
            parse_import_sheet(
                "Raw_Sheet/cao_cao/cao_cao_walk_left.png",
                states,
            )["state"],
            "walk_left",
        )
        self.assertIsNone(
            parse_import_sheet(
                "Raw_Sheet/cao_cao/cao_cao_attack_sheet_v2.png",
                states,
            )
        )
        for legacy_state in ("attack_sheet_v2", "attack_v2", "walk_left_v12"):
            with self.subTest(legacy_state=legacy_state):
                self.assertIsNone(
                    parse_import_sheet(
                        f"Raw_Sheet/cao_cao/cao_cao_{legacy_state}.png",
                        [legacy_state],
                    )
                )
        self.assertIsNone(
            parse_import_sheet(
                "Raw_Sheet/cao_cao/nested/cao_cao_attack.png",
                states,
            )
        )

        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            hero = root / "Raw_Sheet" / "cao_cao"
            save_frame(hero / "cao_cao_attack.png")
            save_frame(hero / "cao_cao_walk_left.png")
            save_frame(hero / "cao_cao_attack_sheet_v9.png")
            save_frame(hero / "nested" / "cao_cao_idle_up.png")

            discovered = discover_hero_sheets(root, "cao_cao", states)

            self.assertEqual(
                [(item["state"], item["rel"]) for item in discovered],
                [
                    ("attack", "Raw_Sheet/cao_cao/cao_cao_attack.png"),
                    ("walk_left", "Raw_Sheet/cao_cao/cao_cao_walk_left.png"),
                ],
            )

    def test_nonfixed_validation_failure_publishes_no_png_and_cleans_temp(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            frames = root / "frames"
            save_frame(frames / "frame_0001.png")
            frames.mkdir(parents=True, exist_ok=True)
            Image.new("RGBA", (32, 32), (0, 0, 0, 0)).save(
                frames / "frame_0002.png"
            )
            out_dir = root / "out"
            out_dir.mkdir()
            temp_root = root / "tmp"

            with self.assertRaises(ProtocolError):
                request(
                    "slice_sheet",
                    {
                        "temp_dir": str(temp_root),
                        "frames_dir": str(frames),
                        "out_dir": str(out_dir),
                        "name_prefix": "hero",
                        "state": "idle",
                        "count": 2,
                        "canvas": "64x64",
                    },
                )

            self.assertEqual(list(out_dir.glob("*.png")), [])
            self.assertEqual(list(temp_root.iterdir()), [])

    def test_publication_failure_restores_existing_and_removes_new_files(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            staged = root / "staged"
            staged.mkdir()
            staged_a = staged / "a.png"
            staged_b = staged / "b.png"
            staged_a.write_bytes(b"new-a")
            staged_b.write_bytes(b"new-b")
            destination = root / "destination"
            destination.mkdir()
            final_a = destination / "a.png"
            final_b = destination / "b.png"
            final_a.write_bytes(b"old-a")
            real_replace = os.replace
            failed = False

            def fail_second_install(source, target):
                nonlocal failed
                if (
                    not failed
                    and Path(target) == final_b
                    and str(source).endswith(".publish.tmp")
                ):
                    failed = True
                    raise OSError("simulated second publication failure")
                return real_replace(source, target)

            with mock.patch("worker.protocol.os.replace", side_effect=fail_second_install):
                with self.assertRaisesRegex(ProtocolError, "rolled back"):
                    _publish_files(
                        [(staged_a, final_a), (staged_b, final_b)],
                        root / "transaction",
                    )

            self.assertEqual(final_a.read_bytes(), b"old-a")
            self.assertFalse(final_b.exists())
            self.assertEqual(
                [path.name for path in destination.iterdir()],
                ["a.png"],
            )

    def test_partial_hero_import_does_not_publish_successful_states(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            import_root = root / "imports"
            raw_hero = import_root / "Raw_Sheet" / "cao_cao"
            save_component_sheet(raw_hero / "cao_cao_idle.png")
            invalid = Image.new("RGBA", (12 * 32, 48), (255, 0, 255, 255))
            invalid.save(raw_hero / "cao_cao_attack.png")
            output_root = root / "staging"
            temp_root = root / "tmp"

            result, _progress = request(
                "import_hero",
                {
                    "temp_dir": str(temp_root),
                    "import_root": str(import_root),
                    "output_root": str(output_root),
                    "name": "cao_cao",
                    "states": ["attack", "idle"],
                    "canvas": "64x64",
                },
            )

            self.assertIs(result["ok"], False)
            self.assertEqual(result["base_key"], "hero/cao_cao")
            self.assertEqual(result["imported"], 1)
            self.assertEqual(list(output_root.rglob("*.png")), [])
            self.assertEqual(list(temp_root.iterdir()), [])

    def test_legacy_only_import_is_not_enabled_by_custom_states(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            import_root = root / "imports"
            raw_hero = import_root / "Raw_Sheet" / "cao_cao"
            save_component_sheet(raw_hero / "cao_cao_attack_sheet_v2.png")

            with self.assertRaisesRegex(ProtocolError, "no discovered"):
                request(
                    "import_hero",
                    {
                        "temp_dir": str(root / "tmp"),
                        "import_root": str(import_root),
                        "output_root": str(root / "staging"),
                        "name": "cao_cao",
                        "states": ["attack_sheet_v2"],
                    },
                )

    def test_default_hero_import_requires_all_contract_states(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            import_root = root / "imports"
            raw_hero = import_root / "Raw_Sheet" / "cao_cao"
            save_component_sheet(raw_hero / "cao_cao_idle_down.png")

            with self.assertRaisesRegex(
                ProtocolError,
                "missing required Raw_Sheet states: combat_idle",
            ):
                request(
                    "import_hero",
                    {
                        "temp_dir": str(root / "tmp"),
                        "import_root": str(import_root),
                        "output_root": str(root / "staging"),
                        "name": "cao_cao",
                    },
                )

    def test_video_sampling_and_time_parameters_are_mutually_validated(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            video = root / "clip.mp4"
            video.write_bytes(b"not-a-real-video")
            common = {
                "temp_dir": str(root / "tmp"),
                "video": str(video),
                "out_dir": str(root / "out"),
                "name_prefix": "hero",
                "state": "attack",
            }

            with self.assertRaisesRegex(ProtocolError, "exactly one"):
                request("import_video", {**common, "fps": 12, "step": 2})
            with self.assertRaisesRegex(ProtocolError, "exactly one"):
                request("import_video", common)
            with self.assertRaisesRegex(ProtocolError, "end must be greater"):
                request(
                    "import_video",
                    {**common, "step": 2, "start": 2.0, "end": 1.0},
                )

    def test_failed_job_cleans_all_children_from_temp_dir(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            frames = root / "empty-frames"
            frames.mkdir()
            temp_root = root / "tmp"

            with self.assertRaisesRegex(ProtocolError, "contains no PNG"):
                request(
                    "slice_sheet",
                    {
                        "temp_dir": str(temp_root),
                        "frames_dir": str(frames),
                        "out_dir": str(root / "out"),
                        "name_prefix": "hero",
                        "state": "idle",
                        "canvas": "64x64",
                        "fixed_canvas": True,
                    },
                )

            self.assertTrue(temp_root.is_dir())
            self.assertEqual(list(temp_root.iterdir()), [])

    def test_png_bounds_hash_and_json_result_are_deterministic(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            frames = root / "frames"
            save_frame(frames / "frame_0001.png")
            hashes = []
            results = []
            for suffix in ("one", "two"):
                out_dir = root / suffix
                result, _ = request(
                    "slice_sheet",
                    {
                        "temp_dir": str(root / "tmp"),
                        "frames_dir": str(frames),
                        "out_dir": str(out_dir),
                        "name_prefix": "hero",
                        "state": "idle",
                        "count": 1,
                        "canvas": "64x64",
                        "fixed_canvas": True,
                    },
                    job_id=f"job-{suffix}",
                )
                output = out_dir / "hero_idle_0.png"
                with Image.open(output) as image:
                    alpha_bbox = image.getchannel("A").getbbox()
                    self.assertIsNotNone(alpha_bbox)
                    self.assertGreaterEqual(alpha_bbox[0], result["min_margin"])
                    self.assertGreaterEqual(alpha_bbox[1], result["min_margin"])
                    self.assertLessEqual(
                        alpha_bbox[2],
                        image.width - result["min_margin"],
                    )
                    self.assertLessEqual(
                        alpha_bbox[3],
                        image.height - result["min_margin"],
                    )
                hashes.append(hashlib.sha256(output.read_bytes()).hexdigest())
                results.append(result)

            self.assertEqual(hashes[0], hashes[1])
            self.assertRegex(hashes[0], r"^[0-9a-f]{64}$")
            self.assertTrue(all(item["all_passed"] is True for item in results))
            self.assertTrue(all(len(item["frames"]) == 1 for item in results))

    def test_flatten_frames_stages_before_publishing(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            base = root / "base.png"
            save_frame(base, (64, 64))
            plan = root / "plan.json"
            plan.write_text(
                json.dumps(
                    {
                        "version": 2,
                        "frames": [
                            {
                                "img": 0,
                                "base": str(base),
                                "effects": [],
                            }
                        ],
                    }
                ),
                encoding="utf-8",
            )
            out_dir = root / "out"

            result, _progress = request(
                "flatten_frames",
                {
                    "temp_dir": str(root / "tmp"),
                    "plan": str(plan),
                    "out_dir": str(out_dir),
                    "name_prefix": "hero",
                    "state": "idle",
                },
            )

            self.assertIs(result["all_ok"], True)
            self.assertTrue((out_dir / "hero_idle_0.png").is_file())
            self.assertEqual(list((root / "tmp").iterdir()), [])

    def test_full_hero_import_uses_global_scale_and_extended_sidecar(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            import_root = root / "imports"
            output_root = root / "staging"
            raw_hero = import_root / "Raw_Sheet" / "cao_cao"
            save_component_sheet(raw_hero / "cao_cao_idle.png")
            (raw_hero / "_ext.json").write_text(
                json.dumps({"idle": [8, 0, 16]}),
                encoding="utf-8",
            )

            result, progress = request(
                "import_hero",
                {
                    "temp_dir": str(root / "tmp"),
                    "import_root": str(import_root),
                    "output_root": str(output_root),
                    "name": "cao_cao",
                    "base_key": "hero/cao_cao",
                    "states": ["idle"],
                },
            )

            self.assertIs(result["ok"], True)
            self.assertEqual(result["imported"], 1)
            self.assertEqual(result["canvas"], [32, 32])
            self.assertEqual(result["results"][0]["ext"], [8, 0, 16])
            self.assertEqual(result["results"][0]["frames"], 16)
            output = output_root / "hero" / "cao_cao_idle_0.png"
            with Image.open(output) as image:
                self.assertEqual(image.size, (40, 48))
            expected_digest = hashlib.sha256(output.read_bytes()).hexdigest()
            for index in range(16):
                frame = output_root / "hero" / f"cao_cao_idle_{index}.png"
                self.assertEqual(
                    hashlib.sha256(frame.read_bytes()).hexdigest(), expected_digest
                )
            sidecar = json.loads(
                (output_root / "hero" / "cao_cao.idle.canvas.json").read_text(
                    encoding="utf-8"
                )
            )
            self.assertEqual(sidecar["version"], 2)
            self.assertEqual(sidecar["canvas"], [32, 32])
            self.assertEqual(sidecar["ext"], [8, 0, 16])
            self.assertEqual(
                [(item["phase"], item["current"]) for item in progress],
                [
                    ("measuring", 0),
                    ("measuring", 1),
                    ("importing", 0),
                    ("importing", 1),
                ],
            )
            self.assertEqual(list((root / "tmp").iterdir()), [])

    def test_full_hero_import_prepares_each_state_once(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            import_root = root / "imports"
            output_root = root / "staging"
            raw_hero = import_root / "Raw_Sheet" / "cao_cao"
            save_component_sheet(raw_hero / "cao_cao_idle.png")
            save_component_sheet(raw_hero / "cao_cao_walk.png")

            with mock.patch.object(
                sheet_slicer,
                "prepare_component_frames",
                wraps=sheet_slicer.prepare_component_frames,
            ) as prepared:
                result, _progress = request(
                    "import_hero",
                    {
                        "temp_dir": str(root / "tmp"),
                        "import_root": str(import_root),
                        "output_root": str(output_root),
                        "name": "cao_cao",
                        "states": ["idle", "walk"],
                        "canvas": "64x64",
                    },
                )

            self.assertEqual(prepared.call_count, 2)
            self.assertEqual(
                [call.args[0].name for call in prepared.call_args_list],
                ["cao_cao_idle.png", "cao_cao_walk.png"],
            )
            self.assertEqual(result["imported"], 2)
            self.assertEqual(sum(item["frames"] for item in result["results"]), 32)

    def test_full_hero_import_preparation_failure_never_publishes_partial_output(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            import_root = root / "imports"
            output_root = root / "staging"
            raw_hero = import_root / "Raw_Sheet" / "cao_cao"
            save_component_sheet(raw_hero / "cao_cao_idle.png")
            save_component_sheet(raw_hero / "cao_cao_walk.png", count=11)

            result, _progress = request(
                "import_hero",
                {
                    "temp_dir": str(root / "tmp"),
                    "import_root": str(import_root),
                    "output_root": str(output_root),
                    "name": "cao_cao",
                    "states": ["idle", "walk"],
                    "canvas": "64x64",
                },
            )

            self.assertIs(result["ok"], False)
            final_hero = output_root / "hero"
            self.assertFalse(final_hero.exists() and any(final_hero.iterdir()))
            self.assertEqual(list((root / "tmp").iterdir()), [])

    def test_bundle_export_verify_vfx_and_manifest_commands(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            job = root / "tmp"
            project_root = job / "project"
            assets_dir = project_root / "assets"
            assets_dir.mkdir(parents=True)
            source = assets_dir / "source.png"
            save_frame(source, (64, 64))
            digest = hashlib.sha256(source.read_bytes()).hexdigest()
            content_asset = assets_dir / f"{digest}.png"
            source.replace(content_asset)
            transform = {
                "x": 0,
                "y": 0,
                "scale_x": 1,
                "scale_y": 1,
                "opacity": 1,
            }
            project = {
                "format": "HeroDefenseAnimationProject",
                "project_version": 1,
                "project_id": "11111111-1111-4111-8111-111111111111",
                "base_key": "hero/base",
                "canvas": [64, 64],
                "assets": {
                    "body": {
                        "entry": f"assets/{digest}.png",
                        "sha256": digest,
                        "width": 64,
                        "height": 64,
                        "kind": "body",
                        "source_state": "idle",
                        "source_index": 0,
                    },
                    "spark": {
                        "entry": f"assets/{digest}.png",
                        "sha256": digest,
                        "width": 64,
                        "height": 64,
                        "kind": "effect",
                        "source_state": "fx",
                        "source_index": 0,
                    },
                },
                "states": {
                    "idle": {
                        "loop": True,
                        "hide_hp": False,
                        "vfx_overlay_order": "above",
                        "columns": [
                            {
                                "id": "idle-column",
                                "asset_id": "body",
                                "duration": 0.1,
                                "transform": transform,
                            }
                        ],
                        "events": [],
                        "effect_rows": [
                            {
                                "id": "spark-row",
                                "name": "Spark",
                                "output": "vfx",
                                "embedded_order": "above",
                                "vfx_id": "spark",
                                "stamps": [
                                    {
                                        "id": "spark-stamp",
                                        "column_id": "idle-column",
                                        "asset_id": "spark",
                                        "transform": transform,
                                    }
                                ],
                            }
                        ],
                    }
                },
            }
            project_path = project_root / "project.json"
            project_path.write_text(json.dumps(project), encoding="utf-8")
            bundle = job / "output" / "hero" / "base.hdanim"

            packed, _ = request(
                "export_main_bundle",
                {
                    "temp_dir": str(job),
                    "project_path": str(project_path),
                    "assets_root": str(project_root),
                    "output_path": str(bundle),
                },
            )
            verified, _ = request(
                "verify_bundle",
                {"bundle": str(bundle), "expected_base_key": "hero/base"},
            )
            with self.assertRaisesRegex(Exception, "base_key"):
                request(
                    "verify_bundle",
                    {"bundle": str(bundle), "expected_base_key": "hero/wrong"},
                )
            vfx_bundle = job / "output" / "vfx" / "spark.hdanim"
            vfx, _ = request(
                "export_vfx_bundles",
                {
                    "temp_dir": str(job),
                    "project_path": str(project_path),
                    "assets_root": str(project_root),
                    "selected_vfx_ids": ["spark"],
                    "output_root": str(job / "output" / "vfx"),
                },
            )
            verified_vfx, _ = request(
                "verify_bundle",
                {"bundle": str(vfx_bundle), "expected_base_key": "vfx/spark"},
            )
            game_root = root / "Game"
            resource = game_root / "resources" / "sample.txt"
            resource.parent.mkdir(parents=True)
            resource.write_text("sample", encoding="utf-8")
            hidden_resource = game_root / "resources" / ".hidden" / "kept.bin"
            hidden_resource.parent.mkdir()
            hidden_resource.write_bytes(b"kept")
            (game_root / "resources" / "ignored.desc").write_text(
                "ignore",
                encoding="utf-8",
            )
            manifest, _ = request(
                "regenerate_manifest",
                {
                    "temp_dir": str(root / "tmp"),
                    "game_root": str(game_root),
                },
            )

            self.assertIs(packed["all_ok"], True)
            self.assertIs(verified["all_ok"], True)
            self.assertIs(vfx["bundles"][0]["all_ok"], True)
            self.assertIs(verified_vfx["all_ok"], True)
            definition, _atlases, _bytes = anim_packer._read_bundle(vfx_bundle)
            self.assertEqual(definition["base_key"], "vfx/spark")
            self.assertTrue(vfx_bundle.is_file())
            manifest_json = json.loads(
                (game_root / "manifest.json").read_text(encoding="utf-8")
            )
            self.assertEqual(manifest["files"], 2)
            self.assertEqual(
                manifest_json["files"],
                [
                    {
                        "path": "resources/.hidden/kept.bin",
                        "hash": hashlib.md5(b"kept").hexdigest(),
                        "size": 4,
                    },
                    {
                        "path": "resources/sample.txt",
                        "hash": hashlib.md5(b"sample").hexdigest(),
                        "size": 6,
                    }
                ],
            )
