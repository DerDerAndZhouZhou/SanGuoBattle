"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");
const ProjectModel = require("../src/shared/project-model");
const Commands = require("../src/renderer/project-commands");
const EditorStore = require("../src/renderer/editor-store");

function clone(value) {
  return JSON.parse(JSON.stringify(value));
}

function transform({
  x = 0,
  y = 0,
  scaleX = 1,
  scaleY = 1,
  opacity = 1,
} = {}) {
  return {x, y, scale_x: scaleX, scale_y: scaleY, opacity};
}

function asset(kind, digest, sourceState, sourceIndex) {
  return {
    entry: `assets/${digest.repeat(64)}.png`,
    sha256: digest.repeat(64),
    width: 64,
    height: 64,
    kind,
    source_state: sourceState,
    source_index: sourceIndex,
  };
}

function fixtureProject() {
  const project = ProjectModel.createProject({
    baseKey: "hero/cao_cao",
    canvas: [64, 64],
    projectId: "88888888-8888-4888-8888-888888888888",
  });
  project.assets = {
    "asset-body-a": asset("body", "a", "attack", 0),
    "asset-body-b": asset("body", "b", "attack", 1),
    "asset-body-c": asset("body", "c", "idle", 0),
    "asset-effect-a": asset("effect", "d", "attack_fx", 0),
    "asset-effect-b": asset("effect", "e", "attack_fx", 1),
  };
  project.states.attack = {
    loop: false,
    hide_hp: false,
    canvas_ext: [0, 0, 0],
    vfx_overlay_order: "above",
    columns: [
      {
        id: "column-a",
        asset_id: "asset-body-a",
        duration: 0.05,
        transform: transform({x: 1}),
      },
      {
        id: "column-b",
        asset_id: "asset-body-b",
        duration: 0.2,
        transform: transform({y: 2}),
      },
    ],
    events: [{id: "event-a", column_id: "column-a", name: "hit"}],
    effect_rows: [
      {
        id: "row-vfx",
        name: "刀光",
        output: "vfx",
        embedded_order: "above",
        vfx_id: "slash",
        stamps: [{
          id: "stamp-vfx-b",
          column_id: "column-b",
          asset_id: "asset-effect-a",
          transform: transform({x: 8}),
        }],
      },
      {
        id: "row-embedded",
        name: "火花",
        output: "embedded",
        embedded_order: "below",
        vfx_id: "",
        stamps: [{
          id: "stamp-embedded-a",
          column_id: "column-a",
          asset_id: "asset-effect-b",
          transform: transform({opacity: 0.5}),
        }],
      },
    ],
  };
  project.states.idle = {
    loop: true,
    hide_hp: false,
    canvas_ext: [0, 0, 0],
    vfx_overlay_order: "below",
    columns: [{
      id: "column-idle",
      asset_id: "asset-body-c",
      duration: 0.1,
      transform: transform(),
    }],
    events: [],
    effect_rows: [],
  };
  assert.equal(ProjectModel.validateProject(project).ok, true);
  return project;
}

function ids(...values) {
  let index = 0;
  return (prefix) => `${prefix}-${values[index++] || `generated-${index}`}`;
}

function body(columnId) {
  return {kind: "body", columnId};
}

function stamp(rowId, columnId) {
  return {kind: "stamp", rowId, columnId};
}

function rejectWithoutMutation(document, operation) {
  const before = clone(document);
  assert.throws(operation);
  assert.deepEqual(document, before);
}

test("project commands expose CommonJS and dependency-only browser UMD entries", () => {
  assert.equal(typeof Commands.appendBodyAssets, "function");
  const root = path.join(__dirname, "..", "src");
  const sourcePath = path.join(root, "renderer", "project-commands.js");
  const source = fs.readFileSync(sourcePath, "utf8");
  assert.doesNotMatch(source, /require\(["']node:/);

  const renderer = {};
  renderer.globalThis = renderer;
  const context = vm.createContext(renderer);
  for (const target of [
    path.join(root, "shared", "constants.js"),
    path.join(root, "shared", "project-model.js"),
    sourcePath,
  ]) {
    vm.runInContext(fs.readFileSync(target, "utf8"), context);
  }
  assert.equal(typeof renderer.FrameTunerProjectCommands.addEffectRow, "function");
});

test("asset patch merge is immutable, strict, and rejects metadata conflicts", () => {
  const project = fixtureProject();
  const before = clone(project);
  const patch = {"asset-effect-new": asset("effect", "f", "spark", 0)};
  const patchBefore = clone(patch);
  const merged = Commands.mergeImportedAssets(project, patch);

  assert.deepEqual(project, before);
  assert.deepEqual(patch, patchBefore);
  assert.deepEqual(merged.assets["asset-effect-new"], patch["asset-effect-new"]);
  assert.equal(ProjectModel.validateProject(merged).ok, true);

  assert.deepEqual(
    Commands.mergeImportedAssets(project, {"asset-body-a": clone(project.assets["asset-body-a"])}),
    project,
  );
  rejectWithoutMutation(project, () => Commands.mergeImportedAssets(project, {
    "asset-body-a": {...project.assets["asset-body-a"], width: 128},
  }));
  rejectWithoutMutation(project, () => Commands.mergeImportedAssets(project, {
    "asset-bad": {...asset("body", "f", "attack", 3), source_path: "C:/secret.png"},
  }));
});

test("append body assets creates defaults, supports loop/duration, and appends in order", () => {
  const empty = ProjectModel.createProject({
    baseKey: "hero/new_hero",
    canvas: [64, 64],
    projectId: "99999999-9999-4999-8999-999999999999",
  });
  empty.assets = {
    a: asset("body", "a", "walk", 0),
    b: asset("body", "b", "walk", 1),
    fx: asset("effect", "c", "walk", 2),
  };
  const before = clone(empty);
  const created = Commands.appendBodyAssets(empty, "walk", ["b", "a"], {
    duration: 0.125,
    loop: true,
    idFactory: ids("one", "two"),
  });
  assert.deepEqual(empty, before);
  assert.deepEqual(created.states.walk, {
    loop: true,
    hide_hp: false,
    canvas_ext: [0, 0, 0],
    vfx_overlay_order: "above",
    columns: [
      {id: "column-one", asset_id: "b", duration: 0.125, transform: transform()},
      {id: "column-two", asset_id: "a", duration: 0.125, transform: transform()},
    ],
    events: [],
    effect_rows: [],
  });

  const appended = Commands.appendBodyAssets(
    created,
    "walk",
    ["a"],
    {idFactory: ids("three")},
  );
  assert.deepEqual(appended.states.walk.columns.map((column) => column.asset_id), ["b", "a", "a"]);
  assert.equal(appended.states.walk.columns[2].duration, 0.05);
  rejectWithoutMutation(empty, () => Commands.appendBodyAssets(
    empty,
    "walk",
    ["fx"],
    {idFactory: ids("bad")},
  ));
  rejectWithoutMutation(empty, () => Commands.appendBodyAssets(
    empty,
    "bad-name",
    ["a"],
    {idFactory: ids("bad")},
  ));
  rejectWithoutMutation(empty, () => Commands.appendBodyAssets(
    empty,
    "walk",
    ["a"],
    {duration: 0.0009, idFactory: ids("bad")},
  ));
});

test("append body assets stores canvas extension and enables hide_hp", () => {
  const project = ProjectModel.createProject({
    baseKey: "hero/extended_hero",
    canvas: [32, 32],
    projectId: "77777777-7777-4777-8777-777777777777",
  });
  project.assets.frame = {
    ...asset("body", "f", "attack", 0),
    width: 56,
    height: 64,
  };

  const result = Commands.appendBodyAssets(project, "attack", ["frame"], {
    canvasExt: [8, 16, 32],
    idFactory: ids("extended"),
  });
  assert.deepEqual(result.states.attack.canvas_ext, [8, 16, 32]);
  assert.equal(result.states.attack.hide_hp, true);
  assert.equal(ProjectModel.validateProject(result).ok, true);
});

test("HeroDefense action states expose exact loop and per-frame duration defaults", () => {
  const expected = [
    ["idle_down", true, 0.08],
    ["combat_idle", true, 0.08],
    ["combat_idle_left", true, 0.08],
    ["walk", true, 0.05],
    ["walk_left", true, 0.05],
    ["walk_up", true, 0.05],
    ["walk_down", true, 0.05],
    ["attack", false, 0.04],
    ["attack_left", false, 0.04],
    ["die", false, 0.06],
    ["die_left", false, 0.06],
  ];
  assert.deepEqual(Commands.HERO_ACTION_STATES, expected.map(([name]) => name));
  expected.forEach(([stateName, loop, duration]) => {
    assert.equal(Commands.defaultLoopForState(stateName), loop, stateName);
    assert.equal(Commands.defaultDurationForState(stateName), duration, stateName);
  });
  assert.equal(Commands.defaultLoopForState("custom_skill"), false);
  assert.equal(Commands.defaultDurationForState("custom_skill"), 0.0625);

  let project = ProjectModel.createProject({
    baseKey: "hero/new_contract",
    canvas: [64, 64],
    projectId: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
  });
  project.assets.frame = asset("body", "a", "idle_down", 0);
  expected.forEach(([stateName, loop, duration]) => {
    project = Commands.appendBodyAssets(project, stateName, ["frame"], {
      idFactory: () => `column-${stateName}`,
    });
    assert.equal(project.states[stateName].loop, loop, stateName);
    assert.equal(project.states[stateName].columns[0].duration, duration, stateName);
  });
});

test("effect row lifecycle normalizes routing and remains atomic", () => {
  const project = fixtureProject();
  const added = Commands.addEffectRow(project, "attack", {
    name: "烟尘",
    output: "embedded",
    embedded_order: "above",
    vfx_id: "",
  }, {idFactory: ids("dust")});
  const row = added.states.attack.effect_rows.at(-1);
  assert.deepEqual(row, {
    id: "row-dust",
    name: "烟尘",
    output: "embedded",
    embedded_order: "above",
    vfx_id: "",
    stamps: [],
  });

  const vfx = Commands.updateEffectRow(added, "attack", "row-dust", {
    output: "vfx",
    vfx_id: "dust",
  });
  assert.equal(vfx.states.attack.effect_rows.at(-1).output, "vfx");
  assert.equal(vfx.states.attack.effect_rows.at(-1).vfx_id, "dust");
  const embedded = Commands.updateEffectRow(vfx, "attack", "row-dust", {
    output: "embedded",
  });
  assert.equal(embedded.states.attack.effect_rows.at(-1).vfx_id, "");
  const removed = Commands.removeEffectRow(embedded, "attack", "row-dust");
  assert.equal(removed.states.attack.effect_rows.some((item) => item.id === "row-dust"), false);

  rejectWithoutMutation(project, () => Commands.addEffectRow(project, "attack", {
    name: "坏行",
    output: "vfx",
    embedded_order: "above",
    vfx_id: "Bad-ID",
  }, {idFactory: ids("bad")}));
  rejectWithoutMutation(project, () => Commands.updateEffectRow(
    project,
    "attack",
    "row-embedded",
    {vfx_id: "not_allowed"},
  ));
  rejectWithoutMutation(project, () => Commands.updateEffectRow(
    project,
    "attack",
    "row-embedded",
    {unexpected: true},
  ));
});

test("stamp placement accepts body/effect assets and rejects duplicate cells", () => {
  const project = fixtureProject();
  const placed = Commands.placeStamp(
    project,
    "attack",
    "row-vfx",
    "column-a",
    "asset-body-a",
    {idFactory: ids("new"), transform: transform({x: 3, opacity: 0.25})},
  );
  assert.deepEqual(placed.states.attack.effect_rows[0].stamps.at(-1), {
    id: "stamp-new",
    column_id: "column-a",
    asset_id: "asset-body-a",
    transform: transform({x: 3, opacity: 0.25}),
  });
  rejectWithoutMutation(project, () => Commands.placeStamp(
    project,
    "attack",
    "row-vfx",
    "column-b",
    "asset-effect-b",
    {idFactory: ids("duplicate")},
  ));
  rejectWithoutMutation(project, () => Commands.placeStamp(
    project,
    "attack",
    "row-vfx",
    "missing",
    "asset-effect-b",
    {idFactory: ids("missing")},
  ));
});

test("mixed deletion deduplicates selections and cascades body references", () => {
  const project = fixtureProject();
  const selection = [
    body("column-a"),
    body("column-a"),
    stamp("row-embedded", "column-a"),
    stamp("row-vfx", "column-b"),
  ];
  const selectionBefore = clone(selection);
  const result = Commands.removeSelections(project, "attack", selection);
  assert.deepEqual(selection, selectionBefore);
  assert.deepEqual(result.states.attack.columns.map((column) => column.id), ["column-b"]);
  assert.deepEqual(result.states.attack.events, []);
  assert.deepEqual(result.states.attack.effect_rows[0].stamps, []);
  assert.deepEqual(result.states.attack.effect_rows[1].stamps, []);
  assert.equal(ProjectModel.validateProject(result).ok, true);

  rejectWithoutMutation(project, () => Commands.removeSelections(
    project,
    "idle",
    [body("column-idle")],
  ));
  const ambiguous = fixtureProject();
  ambiguous.states.attack.effect_rows[0].stamps.push({
    id: "stamp-vfx-b-copy",
    column_id: "column-b",
    asset_id: "asset-effect-b",
    transform: transform(),
  });
  assert.equal(ProjectModel.validateProject(ambiguous).ok, true);
  rejectWithoutMutation(ambiguous, () => Commands.removeSelections(
    ambiguous,
    "attack",
    [stamp("row-vfx", "column-b")],
  ));
});

test("duplicate columns generates new stable ids and copies bound stamps/events", () => {
  const project = fixtureProject();
  const before = clone(project);
  const result = Commands.duplicateColumns(
    project,
    "attack",
    ["column-b", "column-a", "column-a"],
    {idFactory: ids("copy-a", "copy-event", "copy-stamp", "copy-b", "copy-stamp-b")},
  );
  assert.deepEqual(project, before);
  assert.deepEqual(
    result.states.attack.columns.map((column) => column.id),
    ["column-a", "column-b", "column-copy-a", "column-copy-b"],
  );
  assert.equal(result.states.attack.columns[2].asset_id, "asset-body-a");
  assert.equal(result.states.attack.columns[3].asset_id, "asset-body-b");
  assert.deepEqual(result.states.attack.events.at(-1), {
    id: "event-copy-event",
    column_id: "column-copy-a",
    name: "hit",
  });
  assert.deepEqual(result.states.attack.effect_rows[1].stamps.at(-1), {
    id: "stamp-copy-stamp",
    column_id: "column-copy-a",
    asset_id: "asset-effect-b",
    transform: transform({opacity: 0.5}),
  });
  assert.deepEqual(result.states.attack.effect_rows[0].stamps.at(-1), {
    id: "stamp-copy-stamp-b",
    column_id: "column-copy-b",
    asset_id: "asset-effect-a",
    transform: transform({x: 8}),
  });
});

test("column movement only reorders columns and keeps stable references", () => {
  let project = fixtureProject();
  project = Commands.duplicateColumns(
    project,
    "attack",
    ["column-a"],
    {idFactory: ids("copy", "event-copy", "stamp-copy")},
  );
  const beforeEvents = clone(project.states.attack.events);
  const beforeStamps = clone(project.states.attack.effect_rows.map((row) => row.stamps));
  const result = Commands.moveColumns(project, "attack", ["column-copy"], 0);
  assert.deepEqual(
    result.states.attack.columns.map((column) => column.id),
    ["column-copy", "column-a", "column-b"],
  );
  assert.deepEqual(result.states.attack.events, beforeEvents);
  assert.deepEqual(result.states.attack.effect_rows.map((row) => row.stamps), beforeStamps);
  rejectWithoutMutation(project, () => Commands.moveColumns(
    project,
    "attack",
    ["missing"],
    0,
  ));
});

test("explicit asset replacement enforces selection kind and state settings are changed-only", () => {
  const project = fixtureProject();
  const bodyChanged = Commands.replaceSelectionAsset(
    project,
    body("column-a"),
    "asset-body-b",
  );
  assert.equal(bodyChanged.states.attack.columns[0].asset_id, "asset-body-b");
  const stampChanged = Commands.replaceSelectionAsset(
    project,
    stamp("row-vfx", "column-b"),
    "asset-body-a",
  );
  assert.equal(stampChanged.states.attack.effect_rows[0].stamps[0].asset_id, "asset-body-a");
  rejectWithoutMutation(project, () => Commands.replaceSelectionAsset(
    project,
    body("column-a"),
    "asset-effect-a",
  ));

  const settings = Commands.setStateSettings(project, "attack", {
    loop: true,
    hide_hp: true,
    vfx_overlay_order: "below",
  });
  assert.equal(settings.states.attack.loop, true);
  assert.equal(settings.states.attack.hide_hp, true);
  assert.equal(settings.states.attack.vfx_overlay_order, "below");
  assert.deepEqual(project.states.attack, fixtureProject().states.attack);
  rejectWithoutMutation(project, () => Commands.setStateSettings(
    project,
    "attack",
    {embedded_order: "below"},
  ));
});

test("store supports recovered dirty initialization and atomic validated structural commits", () => {
  const project = fixtureProject();
  const store = EditorStore.createEditorStore(project, {currentState: "attack", dirty: true});
  assert.equal(store.getState().dirty, true);
  store.select(body("column-a"));
  store.setCheckedVfxRow("row-vfx", true);

  const edited = Commands.addEffectRow(project, "attack", {
    name: "新行",
    output: "embedded",
    embedded_order: "above",
    vfx_id: "",
  }, {idFactory: ids("new")});
  store.commitDocument(edited, {preserveTransient: true});
  let state = store.getState();
  assert.equal(state.dirty, true);
  assert.deepEqual(state.selection, [body("column-a")]);
  assert.deepEqual(state.checkedVfxRowIds, ["row-vfx"]);

  const filtered = clone(edited);
  filtered.states.attack.columns = [filtered.states.attack.columns[1]];
  filtered.states.attack.events = [];
  filtered.states.attack.effect_rows.forEach((row) => {
    row.stamps = row.stamps.filter((item) => item.column_id !== "column-a");
  });
  store.commitDocument(filtered, {currentState: "attack", preserveTransient: true});
  state = store.getState();
  assert.deepEqual(state.selection, []);
  assert.equal(state.anchor, null);
  assert.deepEqual(state.checkedVfxRowIds, ["row-vfx"]);

  const beforeFailure = store.getState();
  const invalid = clone(filtered);
  invalid.states.attack.columns = [];
  assert.throws(() => store.commitDocument(invalid, {preserveTransient: true}));
  assert.deepEqual(store.getState(), beforeFailure);
  assert.throws(() => store.commitDocument(filtered, {currentState: "missing"}));
  assert.deepEqual(store.getState(), beforeFailure);

  store.commitDocument(filtered);
  state = store.getState();
  assert.deepEqual(state.selection, []);
  assert.deepEqual(state.checkedVfxRowIds, []);
  assert.equal(state.dirty, true);
});
