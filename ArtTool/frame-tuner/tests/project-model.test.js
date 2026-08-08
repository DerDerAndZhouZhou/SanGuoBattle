"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");
const Ajv2020 = require("ajv/dist/2020");
const Model = require("../src/shared/project-model");
const ProjectSchema = JSON.parse(fs.readFileSync(
  path.join(__dirname, "..", "src", "shared", "project-schema.json"),
  "utf8",
));

function createAttackProject() {
  const project = Model.createProject({
    baseKey: "hero/cao_cao",
    canvas: [64, 64],
    projectId: "11111111-1111-4111-8111-111111111111",
  });
  project.states.attack = {
    loop: false,
    hide_hp: false,
    canvas_ext: [0, 0, 0],
    vfx_overlay_order: "above",
    columns: [
      {
        id: "column-a",
        asset_id: "asset-a",
        duration: 0.1,
        transform: {x: 2, y: -3, scale_x: 1.25, scale_y: 0.75, opacity: 0.8},
      },
    ],
    events: [{id: "event-a", column_id: "column-a", name: "hit"}],
    effect_rows: [
      {
        id: "row-a",
        name: "前景刀光",
        output: "vfx",
        embedded_order: "above",
        vfx_id: "slash",
        stamps: [{
          id: "stamp-a",
          column_id: "column-a",
          asset_id: "asset-b",
          transform: {x: 0, y: 0, scale_x: 1, scale_y: 1, opacity: 1},
        }],
      },
      {
        id: "row-b",
        name: "同包火花",
        output: "vfx",
        embedded_order: "above",
        vfx_id: "slash",
        stamps: [],
      },
    ],
  };
  project.assets["asset-a"] = {
    entry: "assets/a.png", sha256: "a".repeat(64), width: 64, height: 64,
    kind: "body", source_state: "attack", source_index: 0,
  };
  project.assets["asset-b"] = {
    entry: "assets/b.png", sha256: "b".repeat(64), width: 64, height: 64,
    kind: "effect", source_state: "fx", source_index: 0,
  };
  return project;
}

test("project keeps stable ids, mixed row routes, and optional self transforms", () => {
  const emptyProject = Model.createProject({
    baseKey: "hero/cao_cao",
    canvas: [64, 64],
    projectId: "11111111-1111-4111-8111-111111111111",
  });
  assert.equal(Model.validateProject(emptyProject).ok, true);
  const project = createAttackProject();
  assert.equal(Model.validateProject(project).ok, true);
  assert.deepEqual(Model.collectVfxIds(project, "attack", ["row-a", "row-b"]), ["slash"]);
  assert.deepEqual(Model.buildSelfKeys(project.states.attack), [
    {at: 0, dx: 2, dy: -3, sx: 1.25, sy: 0.75, alpha: 0.8},
  ]);
});

test("project v2 defaults to 32 and validates canvas-aware extension tiers", () => {
  const fresh = Model.createProject({baseKey: "hero/cao_cao"});
  assert.equal(fresh.project_version, 2);
  assert.deepEqual(fresh.canvas, [32, 32]);
  assert.deepEqual(Model.extensionStepsForCanvas([32, 32]), [0, 8, 16, 32, 64]);
  assert.deepEqual(Model.extensionStepsForCanvas([64, 64]), [0, 16, 32, 64, 128]);
  assert.deepEqual(Model.extensionStepsForCanvas([48, 48]), [0]);
  assert.deepEqual(Model.physicalCanvas([32, 32], [8, 16, 32]), [56, 64]);

  const extended = createAttackProject();
  extended.canvas = [32, 32];
  extended.states.attack.canvas_ext = [8, 16, 32];
  extended.states.attack.hide_hp = true;
  extended.assets["asset-a"].width = 56;
  extended.assets["asset-a"].height = 64;
  assert.equal(Model.validateProject(extended).ok, true);

  extended.states.attack.canvas_ext = [8, 16, 128];
  assert.equal(Model.validateProject(extended).ok, false);
  extended.states.attack.canvas_ext = [8, 16, 32];
  extended.assets["asset-a"].width = 55;
  assert.equal(Model.validateProject(extended).ok, false);
});

test("upgradeProject migrates v1 states to zero extension without mutating input", () => {
  const legacy = createAttackProject();
  legacy.project_version = 1;
  delete legacy.states.attack.canvas_ext;
  const before = structuredClone(legacy);
  const upgraded = Model.upgradeProject(legacy);

  assert.deepEqual(legacy, before);
  assert.equal(upgraded.project_version, 2);
  assert.deepEqual(upgraded.states.attack.canvas_ext, [0, 0, 0]);
  assert.equal(Model.validateProject(upgraded).ok, true);
});

test("project model rejects every required negative case", () => {
  const cases = [
    ["duplicate ids", (project) => { project.states.attack.events[0].id = "column-a"; }],
    ["missing asset", (project) => { project.states.attack.columns[0].asset_id = "missing"; }],
    ["illegal scale", (project) => { project.states.attack.columns[0].transform.scale_x = 0.01; }],
    ["embedded row with vfx id", (project) => {
      project.states.attack.effect_rows[0].output = "embedded";
    }],
    ["vfx row without id", (project) => { project.states.attack.effect_rows[0].vfx_id = ""; }],
    ["dangling event", (project) => { project.states.attack.events[0].column_id = "missing"; }],
    ["state without columns", (project) => { project.states.attack.columns = []; }],
    ["32 project using legacy-only extension tier", (project) => {
      project.canvas = [32, 32];
      project.states.attack.canvas_ext = [0, 0, 128];
    }],
    ["Windows absolute asset path", (project) => { project.assets["asset-a"].entry = "C:\\Product\\a.png"; }],
    ["Unix absolute asset path", (project) => { project.assets["asset-a"].entry = "/Product/a.png"; }],
    ["asset traversal path", (project) => { project.assets["asset-a"].entry = "assets/../a.png"; }],
    ["asset backslash path", (project) => { project.assets["asset-a"].entry = "assets\\a.png"; }],
    ["asset video path", (project) => { project.assets["asset-a"].entry = "assets/source.mp4"; }],
  ];

  for (const [label, mutate] of cases) {
    const project = createAttackProject();
    mutate(project);
    assert.equal(Model.validateProject(project).ok, false, label);
  }
});

test("vfx rows may share a vfx id in the same state", () => {
  const project = createAttackProject();
  assert.equal(Model.validateProject(project).ok, true);
});

test("schema and browser model reject non-package asset entries", () => {
  const archiveValidate = new Ajv2020({strict: false}).compile(ProjectSchema);
  const invalidEntries = [
    "C:\\Product\\a.png",
    "/Product/a.png",
    "assets/../a.png",
    "assets\\a.png",
    "assets/source.mp4",
  ];

  for (const entry of invalidEntries) {
    const project = createAttackProject();
    project.assets["asset-a"].entry = entry;
    assert.equal(Model.validateProject(project).ok, false, entry);
    assert.equal(archiveValidate(project), false, entry);
  }

  const project = createAttackProject();
  assert.equal(Model.validateProject(project).ok, true);
  assert.equal(archiveValidate(project), true);
});

test("model exposes a browser UMD entry without Node dependencies", () => {
  const renderer = {};
  renderer.globalThis = renderer;
  const context = vm.createContext(renderer);
  const shared = path.join(__dirname, "..", "src", "shared");
  vm.runInContext(fs.readFileSync(path.join(shared, "constants.js"), "utf8"), context);
  vm.runInContext(fs.readFileSync(path.join(shared, "project-model.js"), "utf8"), context);

  assert.equal(renderer.FrameTunerConstants.PROJECT_VERSION, 2);
  assert.equal(typeof renderer.FrameTunerProjectModel.validateProject, "function");
  assert.equal(renderer.FrameTunerProjectModel.validateProject(
    renderer.FrameTunerProjectModel.createProject({
      baseKey: "hero/cao_cao",
      canvas: [64, 64],
      projectId: "11111111-1111-4111-8111-111111111111",
    }),
  ).ok, true);
});
