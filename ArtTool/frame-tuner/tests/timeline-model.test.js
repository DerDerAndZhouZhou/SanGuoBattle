"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");
const ProjectModel = require("../src/shared/project-model");
const Timeline = require("../src/shared/timeline-model");
const EditorStore = require("../src/renderer/editor-store");

const TRANSFORM_FIELDS = ["x", "y", "scale_x", "scale_y", "opacity"];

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

function asset(kind, name, sourceState, sourceIndex) {
  return {
    entry: `assets/${name}.png`,
    sha256: name[0].repeat(64),
    width: 64,
    height: 64,
    kind,
    source_state: sourceState,
    source_index: sourceIndex,
  };
}

function createTimelineProject() {
  const project = ProjectModel.createProject({
    baseKey: "hero/cao_cao",
    canvas: [64, 64],
    projectId: "77777777-7777-4777-8777-777777777777",
  });
  project.assets = {
    "asset-body-a": asset("body", "apple", "attack", 0),
    "asset-body-b": asset("body", "banana", "attack", 1),
    "asset-body-c": asset("body", "cactus", "attack", 2),
    "asset-body-idle": asset("body", "dragon", "idle", 0),
    "asset-effect-a": asset("effect", "ember", "attack_fx", 0),
    "asset-effect-b": asset("effect", "flame", "attack_fx", 1),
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
        transform: transform({x: 1, y: 2, scaleX: 1.25, scaleY: 0.75, opacity: 0.8}),
      },
      {
        id: "column-b",
        asset_id: "asset-body-b",
        duration: 0.2,
        transform: transform({x: 3, y: 4}),
      },
      {
        id: "column-c",
        asset_id: "asset-body-c",
        duration: 0.1,
        transform: transform({x: 5, y: 6}),
      },
    ],
    events: [{id: "event-a", column_id: "column-a", name: "hit"}],
    effect_rows: [
      {
        id: "row-vfx",
        name: "独立刀光",
        output: "vfx",
        embedded_order: "above",
        vfx_id: "slash",
        stamps: [
          {
            id: "stamp-vfx-a",
            column_id: "column-a",
            asset_id: "asset-effect-a",
            transform: transform(),
          },
          {
            id: "stamp-vfx-c",
            column_id: "column-c",
            asset_id: "asset-effect-b",
            transform: transform({x: 7}),
          },
        ],
      },
      {
        id: "row-embedded",
        name: "包内火花",
        output: "embedded",
        embedded_order: "below",
        vfx_id: "",
        stamps: [{
          id: "stamp-embedded-b",
          column_id: "column-b",
          asset_id: "asset-effect-a",
          transform: transform({
            x: 9,
            y: 2,
            scaleX: 2,
            scaleY: 0.75,
            opacity: 0.4,
          }),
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
      id: "idle-column-a",
      asset_id: "asset-body-idle",
      duration: 0.4,
      transform: transform(),
    }],
    events: [],
    effect_rows: [{
      id: "idle-row-vfx",
      name: "待机烟尘",
      output: "vfx",
      embedded_order: "above",
      vfx_id: "idle_dust",
      stamps: [],
    }],
  };
  assert.equal(ProjectModel.validateProject(project).ok, true);
  return project;
}

function body(columnId) {
  return {kind: "body", columnId};
}

function stamp(rowId, columnId) {
  return {kind: "stamp", rowId, columnId};
}

function expectRejectedWithoutMutation(document, operation) {
  const before = clone(document);
  assert.throws(operation);
  assert.deepEqual(document, before);
}

test("timeline width is strictly proportional with no minimum distortion", () => {
  const columns = [
    {id: "a", duration: 0.05},
    {id: "b", duration: 0.2},
  ];
  const before = clone(columns);
  const result = Timeline.computeTimeline(columns, 100);

  assert.deepEqual(result.items.map((item) => item.width), [5, 20]);
  assert.deepEqual(result.items.map((item) => item.start), [0, 0.05]);
  assert.deepEqual(result.items.map((item) => item.end), [0.05, 0.25]);
  assert.deepEqual(result.items.map((item) => item.duration), [0.05, 0.2]);
  assert.deepEqual(result.items.map((item) => item.id), ["a", "b"]);
  assert.equal(result.totalDuration, 0.25);
  assert.equal(result.totalWidth, 25);
  assert.deepEqual(columns, before);
});

test("timeline rejects invalid scale and duration values without mutating input", () => {
  for (const pixelsPerSecond of [0, -1, Number.POSITIVE_INFINITY, Number.NaN, true, "100", null]) {
    const columns = [{id: "a", duration: 0.05}];
    assert.throws(() => Timeline.computeTimeline(columns, pixelsPerSecond));
    assert.deepEqual(columns, [{id: "a", duration: 0.05}]);
  }
  assert.throws(() => Timeline.computeTimeline({}, 100));

  for (const duration of [0, -0.1, Number.POSITIVE_INFINITY, Number.NaN, true, "0.1"]) {
    const columns = [{id: "a", duration}];
    assert.throws(() => Timeline.computeTimeline(columns, 100));
    assert.equal(Object.is(columns[0].duration, duration), true);
  }
});

test("selection keys are stable, kind-aware, and collision free", () => {
  const bodyToken = body("row|column");
  const stampToken = stamp("row", "column|tail");
  const collisionProbe = stamp("row|column", "tail");

  assert.equal(Timeline.selectionKey(bodyToken), Timeline.selectionKey(clone(bodyToken)));
  assert.notEqual(Timeline.selectionKey(bodyToken), Timeline.selectionKey(stampToken));
  assert.notEqual(Timeline.selectionKey(stampToken), Timeline.selectionKey(collisionProbe));
  assert.throws(() => Timeline.selectionKey({kind: "body", rowId: "extra", columnId: "a"}));
  assert.throws(() => Timeline.selectionKey({kind: "stamp", rowId: "", columnId: "a"}));
  assert.throws(() => Timeline.selectionKey({kind: "unknown", columnId: "a"}));
});

test("mixed transforms span body and stamp rows and changed-only patch is immutable", () => {
  const project = createTimelineProject();
  const before = clone(project);
  const selections = [body("column-a"), stamp("row-embedded", "column-b")];
  const selectionBefore = clone(selections);
  const patch = {x: 4, opacity: 0.5};
  const patchBefore = clone(patch);

  assert.deepEqual(Timeline.readMixedTransform(project, selections), {
    x: "mixed",
    y: 2,
    scale_x: "mixed",
    scale_y: 0.75,
    opacity: "mixed",
  });
  const edited = Timeline.applySelectionTransform(project, selections, patch);

  assert.deepEqual(project, before);
  assert.deepEqual(selections, selectionBefore);
  assert.deepEqual(patch, patchBefore);
  assert.notStrictEqual(edited, project);
  assert.equal(edited.states.attack.columns[0].transform.x, 4);
  assert.equal(edited.states.attack.columns[0].transform.opacity, 0.5);
  assert.equal(edited.states.attack.columns[0].transform.scale_x, 1.25);
  assert.equal(edited.states.attack.effect_rows[1].stamps[0].transform.x, 4);
  assert.equal(edited.states.attack.effect_rows[1].stamps[0].transform.opacity, 0.5);
  assert.equal(edited.states.attack.effect_rows[1].stamps[0].transform.scale_x, 2);
  assert.equal(ProjectModel.validateProject(edited).ok, true);

  assert.deepEqual(Timeline.readMixedTransform(project, []), Object.fromEntries(
    TRANSFORM_FIELDS.map((field) => [field, null]),
  ));
});

test("transform resolution rejects extra fields, invalid values, missing tokens, and ambiguity", () => {
  const project = createTimelineProject();
  const cases = [
    () => Timeline.applySelectionTransform(project, [body("column-a")], {asset_id: "asset-body-b"}),
    () => Timeline.applySelectionTransform(project, [body("column-a")], {x: 8192.01}),
    () => Timeline.applySelectionTransform(project, [body("column-a")], {scale_x: 0.049}),
    () => Timeline.applySelectionTransform(project, [body("column-a")], {opacity: true}),
    () => Timeline.applySelectionTransform(project, [body("missing")], {x: 0}),
    () => Timeline.applySelectionTransform(project, [stamp("missing", "column-b")], {x: 0}),
    () => Timeline.applySelectionTransform(project, [stamp("row-embedded", "column-c")], {x: 0}),
    () => Timeline.readMixedTransform(project, [body("missing")]),
  ];
  for (const operation of cases) expectRejectedWithoutMutation(project, operation);

  const ambiguous = createTimelineProject();
  ambiguous.states.attack.effect_rows[1].stamps.push({
    id: "stamp-embedded-b-duplicate",
    column_id: "column-b",
    asset_id: "asset-effect-b",
    transform: transform(),
  });
  assert.equal(ProjectModel.validateProject(ambiguous).ok, true);
  expectRejectedWithoutMutation(
    ambiguous,
    () => Timeline.applySelectionTransform(
      ambiguous,
      [stamp("row-embedded", "column-b")],
      {x: 1},
    ),
  );
  expectRejectedWithoutMutation(
    ambiguous,
    () => Timeline.readMixedTransform(ambiguous, [stamp("row-embedded", "column-b")]),
  );
});

test("duration mutations deduplicate selected columns and scope apply-all to one state", () => {
  const project = createTimelineProject();
  const before = clone(project);
  const selections = [
    body("column-a"),
    stamp("row-vfx", "column-a"),
    body("column-c"),
    body("column-a"),
  ];
  const selectionBefore = clone(selections);

  const selected = Timeline.applySelectedDuration(project, "attack", selections, 0.3);
  assert.deepEqual(
    selected.states.attack.columns.map((column) => column.duration),
    [0.3, 0.2, 0.3],
  );
  assert.equal(selected.states.idle.columns[0].duration, 0.4);
  assert.equal(Timeline.computeTimeline(selected.states.attack.columns, 100).totalDuration, 0.8);

  const all = Timeline.applyAllDuration(selected, "attack", 0.12);
  assert.deepEqual(all.states.attack.columns.map((column) => column.duration), [0.12, 0.12, 0.12]);
  assert.equal(all.states.idle.columns[0].duration, 0.4);
  assert.equal(Timeline.computeTimeline(all.states.attack.columns, 100).totalDuration, 0.36);
  assert.deepEqual(project, before);
  assert.deepEqual(selections, selectionBefore);

  for (const duration of [0, 0.0009, 60.001, Number.NaN, true]) {
    expectRejectedWithoutMutation(
      project,
      () => Timeline.applyAllDuration(project, "attack", duration),
    );
  }
  expectRejectedWithoutMutation(
    project,
    () => Timeline.applySelectedDuration(project, "missing", [body("column-a")], 0.1),
  );
  expectRejectedWithoutMutation(
    project,
    () => Timeline.applySelectedDuration(project, "attack", [body("idle-column-a")], 0.1),
  );
});

test("event mutations preserve stable ids and allow duplicate names in one column", () => {
  const project = createTimelineProject();
  const before = clone(project);

  const added = Timeline.addEvent(project, "attack", "column-a", "hit", "event-b");
  assert.deepEqual(added.states.attack.events, [
    {id: "event-a", column_id: "column-a", name: "hit"},
    {id: "event-b", column_id: "column-a", name: "hit"},
  ]);
  const renamed = Timeline.renameEvent(added, "attack", "event-b", "impact");
  assert.deepEqual(renamed.states.attack.events[1], {
    id: "event-b",
    column_id: "column-a",
    name: "impact",
  });
  const moved = Timeline.moveEvent(renamed, "attack", "event-b", "column-c");
  assert.deepEqual(moved.states.attack.events[1], {
    id: "event-b",
    column_id: "column-c",
    name: "impact",
  });
  const removed = Timeline.removeEvent(moved, "attack", "event-b");
  assert.deepEqual(removed.states.attack.events, [
    {id: "event-a", column_id: "column-a", name: "hit"},
  ]);
  assert.deepEqual(project, before);
  assert.equal(ProjectModel.validateProject(removed).ok, true);
});

test("event mutations reject invalid names, dangling targets, duplicates, and missing events", () => {
  const project = createTimelineProject();
  const cases = [
    () => Timeline.addEvent(project, "attack", "missing", "hit", "event-b"),
    () => Timeline.addEvent(project, "attack", "idle-column-a", "hit", "event-b"),
    () => Timeline.addEvent(project, "attack", "column-a", " hit", "event-b"),
    () => Timeline.addEvent(project, "attack", "column-a", "", "event-b"),
    () => Timeline.addEvent(project, "attack", "column-a", "x".repeat(81), "event-b"),
    () => Timeline.addEvent(project, "attack", "column-a", "hit", "column-a"),
    () => Timeline.renameEvent(project, "attack", "missing", "hit"),
    () => Timeline.renameEvent(project, "attack", "event-a", "hit "),
    () => Timeline.moveEvent(project, "attack", "missing", "column-a"),
    () => Timeline.moveEvent(project, "attack", "event-a", "idle-column-a"),
    () => Timeline.removeEvent(project, "attack", "missing"),
  ];
  for (const operation of cases) expectRejectedWithoutMutation(project, operation);
});

test("editor store clones input and exposes a stable minimal snapshot", () => {
  const project = createTimelineProject();
  const store = EditorStore.createEditorStore(project, {currentState: "idle"});
  project.states.idle.columns[0].duration = 2;

  const state = store.getState();
  assert.deepEqual(Object.keys(state), [
    "document",
    "currentState",
    "selection",
    "selectionKeys",
    "anchor",
    "checkedVfxRowIds",
    "dirty",
  ]);
  assert.equal(state.document.states.idle.columns[0].duration, 0.4);
  assert.equal(state.currentState, "idle");
  assert.deepEqual(state.selection, []);
  assert.deepEqual(state.selectionKeys, []);
  assert.equal(state.anchor, null);
  assert.deepEqual(state.checkedVfxRowIds, []);
  assert.equal(state.dirty, false);

  state.document.states.idle.columns[0].duration = 3;
  assert.equal(store.getState().document.states.idle.columns[0].duration, 0.4);
  assert.equal(
    EditorStore.createEditorStore(createTimelineProject(), {currentState: "missing"})
      .getState().currentState,
    "attack",
  );
  const empty = ProjectModel.createProject({
    baseKey: "hero/empty",
    projectId: "88888888-8888-4888-8888-888888888888",
  });
  assert.equal(EditorStore.createEditorStore(empty).getState().currentState, null);
});

test("editor store supports click, toggle, same-row shift, fallback, and cross-row box select", () => {
  const project = createTimelineProject();

  const clickStore = EditorStore.createEditorStore(project);
  clickStore.select(body("column-a"));
  clickStore.select(body("column-b"));
  assert.deepEqual(clickStore.getState().selection, [body("column-b")]);

  const toggleStore = EditorStore.createEditorStore(project);
  toggleStore.select(body("column-a"));
  toggleStore.select(body("column-c"), {ctrlKey: true});
  assert.deepEqual(toggleStore.getState().selection, [body("column-a"), body("column-c")]);
  toggleStore.select(body("column-a"), {metaKey: true});
  assert.deepEqual(toggleStore.getState().selection, [body("column-c")]);

  const bodyShiftStore = EditorStore.createEditorStore(project);
  bodyShiftStore.select(body("column-a"));
  bodyShiftStore.select(body("column-c"), {shiftKey: true});
  assert.deepEqual(bodyShiftStore.getState().selection, [
    body("column-a"),
    body("column-b"),
    body("column-c"),
  ]);
  assert.deepEqual(bodyShiftStore.getState().anchor, body("column-a"));

  const sparseStampStore = EditorStore.createEditorStore(project);
  sparseStampStore.select(stamp("row-vfx", "column-a"));
  sparseStampStore.select(stamp("row-vfx", "column-c"), {shiftKey: true});
  assert.deepEqual(sparseStampStore.getState().selection, [
    stamp("row-vfx", "column-a"),
    stamp("row-vfx", "column-c"),
  ]);

  const fallbackStore = EditorStore.createEditorStore(project);
  fallbackStore.select(body("column-a"));
  fallbackStore.select(stamp("row-embedded", "column-b"), {shiftKey: true});
  assert.deepEqual(fallbackStore.getState().selection, [
    stamp("row-embedded", "column-b"),
  ]);
  assert.deepEqual(fallbackStore.getState().anchor, stamp("row-embedded", "column-b"));

  const boxStore = EditorStore.createEditorStore(project);
  boxStore.boxSelect([
    body("column-a"),
    stamp("row-embedded", "column-b"),
    body("column-a"),
  ]);
  boxStore.boxSelect([
    stamp("row-vfx", "column-c"),
    stamp("row-embedded", "column-b"),
  ], {additive: true});
  const boxState = boxStore.getState();
  assert.deepEqual(boxState.selection, [
    body("column-a"),
    stamp("row-embedded", "column-b"),
    stamp("row-vfx", "column-c"),
  ]);
  assert.equal(boxState.selectionKeys.length, 3);
  assert.equal(new Set(boxState.selectionKeys).size, 3);
});

test("state changes clear transient fields and only current-state vfx rows are checkable", () => {
  const project = createTimelineProject();
  const original = clone(project);
  const store = EditorStore.createEditorStore(project);
  store.select(body("column-a"));
  store.setCheckedVfxRow("row-vfx", true);

  let state = store.getState();
  assert.deepEqual(state.checkedVfxRowIds, ["row-vfx"]);
  assert.equal(state.dirty, false);
  assert.deepEqual(state.document, original);
  assert.throws(() => store.setCheckedVfxRow("row-embedded", true));
  assert.throws(() => store.setCheckedVfxRow("idle-row-vfx", true));

  store.changeState("idle");
  state = store.getState();
  assert.equal(state.currentState, "idle");
  assert.deepEqual(state.selection, []);
  assert.deepEqual(state.selectionKeys, []);
  assert.equal(state.anchor, null);
  assert.deepEqual(state.checkedVfxRowIds, []);
  assert.equal(state.dirty, false);
  store.setCheckedVfxRow("idle-row-vfx", true);
  assert.deepEqual(store.getState().checkedVfxRowIds, ["idle-row-vfx"]);

  const beforeMissing = store.getState();
  assert.throws(() => store.changeState("missing"));
  assert.deepEqual(store.getState(), beforeMissing);
});

test("store delegates mutations, updates duration immediately, and manages dirty round trips", () => {
  const store = EditorStore.createEditorStore(createTimelineProject());
  store.boxSelect([body("column-a"), stamp("row-embedded", "column-b")]);
  store.applySelectionTransform({x: 4, opacity: 0.5});

  let state = store.getState();
  assert.equal(state.dirty, true);
  assert.equal(state.document.states.attack.columns[0].transform.scale_x, 1.25);
  assert.equal(state.document.states.attack.effect_rows[1].stamps[0].transform.scale_x, 2);
  assert.deepEqual(store.getMixedTransform(), {
    x: 4,
    y: 2,
    scale_x: "mixed",
    scale_y: 0.75,
    opacity: 0.5,
  });

  store.markSaved();
  assert.equal(store.getState().dirty, false);
  store.applySelectedDuration(0.3);
  assert.equal(store.getState().dirty, true);
  assert.equal(store.getTimeline(100).totalDuration, 0.7);
  store.applyAllDuration(0.1);
  assert.equal(Math.abs(store.getTimeline(100).totalDuration - 0.3) < 1e-12, true);

  store.addEvent("column-b", "hit", "event-b");
  store.renameEvent("event-b", "impact");
  store.moveEvent("event-b", "column-c");
  state = store.getState();
  assert.deepEqual(state.document.states.attack.events[1], {
    id: "event-b",
    column_id: "column-c",
    name: "impact",
  });
  store.removeEvent("event-b");
  assert.equal(store.getState().document.states.attack.events.length, 1);
  assert.equal(store.getState().dirty, true);

  const canonical = store.getState().document;
  canonical.assets["asset-body-a"].entry = "assets/canonical-apple.png";
  store.markSaved(canonical);
  state = store.getState();
  assert.equal(state.document.assets["asset-body-a"].entry, "assets/canonical-apple.png");
  assert.equal(state.currentState, "attack");
  assert.deepEqual(state.selection, []);
  assert.deepEqual(state.checkedVfxRowIds, []);
  assert.equal(state.dirty, false);

  const replacement = createTimelineProject();
  replacement.states.idle.columns[0].duration = 0.6;
  store.replaceDocument(replacement, {currentState: "idle"});
  state = store.getState();
  assert.equal(state.currentState, "idle");
  assert.equal(state.document.states.idle.columns[0].duration, 0.6);
  assert.equal(state.dirty, false);
});

test("shared and store modules expose CommonJS and dependency-only browser UMD entries", () => {
  assert.equal(typeof Timeline.computeTimeline, "function");
  assert.equal(typeof EditorStore.createEditorStore, "function");

  const root = path.join(__dirname, "..", "src");
  const timelineSource = fs.readFileSync(path.join(root, "shared", "timeline-model.js"), "utf8");
  const storeSource = fs.readFileSync(path.join(root, "renderer", "editor-store.js"), "utf8");
  assert.doesNotMatch(timelineSource, /require\(["']node:/);
  assert.doesNotMatch(storeSource, /require\(["']node:/);

  const renderer = {};
  renderer.globalThis = renderer;
  const context = vm.createContext(renderer);
  for (const sourcePath of [
    path.join(root, "shared", "constants.js"),
    path.join(root, "shared", "project-model.js"),
    path.join(root, "shared", "timeline-model.js"),
    path.join(root, "renderer", "editor-store.js"),
  ]) {
    vm.runInContext(fs.readFileSync(sourcePath, "utf8"), context);
  }

  assert.equal(typeof renderer.FrameTunerTimelineModel.computeTimeline, "function");
  assert.equal(typeof renderer.FrameTunerEditorStore.createEditorStore, "function");
  const browserStore = renderer.FrameTunerEditorStore.createEditorStore(
    createTimelineProject(),
    {currentState: "attack"},
  );
  assert.equal(browserStore.getState().currentState, "attack");
  assert.equal(browserStore.getTimeline(100).totalDuration, 0.35);
});
