"use strict";

const assert = require("node:assert/strict");
const test = require("node:test");

const {
  inlineActionForKind,
  nextActiveAction,
  normalizeInlineResult,
  resetSessionSettings,
  samplingVisibility,
  settingsForAction,
} = require("../src/renderer/import-view");

test("inlineActionForKind maps only import-side foreground kinds", () => {
  assert.equal(inlineActionForKind("sheet"), "sheet");
  assert.equal(inlineActionForKind("hero"), "hero");
  assert.equal(inlineActionForKind("video"), "video");
  assert.equal(inlineActionForKind("open"), "open");
  assert.equal(inlineActionForKind("refresh"), "hero");
  assert.equal(inlineActionForKind("save"), "");
  assert.equal(inlineActionForKind("export-main"), "");
  assert.equal(inlineActionForKind("export-vfx"), "");
  assert.equal(inlineActionForKind("flatten"), "");
});

test("normalizeInlineResult accepts only success canceled and failed", () => {
  assert.deepEqual(normalizeInlineResult("success", "completed"), {
    tone: "success",
    text: "completed",
  });
  assert.deepEqual(normalizeInlineResult("canceled", "canceled"), {
    tone: "canceled",
    text: "canceled",
  });
  assert.deepEqual(normalizeInlineResult("failed", "failed"), {
    tone: "failed",
    text: "failed",
  });
  assert.deepEqual(normalizeInlineResult("other", ""), {
    tone: "failed",
    text: "操作失败",
  });
});

test("settingsForAction reads only single-sheet controls", () => {
  const root = fakeRoot({
    "#sheet-state": {value: "attack"},
    "#sheet-kind": {value: "effect"},
    "#sheet-cols": {value: "4"},
    "#sheet-rows": {value: "3"},
    "#sheet-count": {value: "12"},
    "#video-state": {value: "walk"},
    "#video-kind": {value: "body"},
  });
  assert.deepEqual(settingsForAction(root, "sheet"), {
    state: "attack",
    kind: "effect",
    cols: 4,
    rows: 3,
    count: 12,
  });
});

test("settingsForAction keeps video controls independent and emits only active sampling", () => {
  const root = fakeRoot({
    "#video-state": {value: "walk"},
    "#video-kind": {value: "body"},
    "#video-sampling": {value: "fps"},
    "#video-fps": {value: "12"},
    "#video-step": {value: "7"},
  });
  assert.deepEqual(settingsForAction(root, "video"), {
    state: "walk",
    kind: "body",
    videoSampling: "fps",
    fps: 12,
  });
  root.querySelector("#video-sampling").value = "step";
  assert.deepEqual(settingsForAction(root, "video"), {
    state: "walk",
    kind: "body",
    videoSampling: "step",
    step: 7,
  });
});

test("settingsForAction reads only the selected hero name for whole-hero import", () => {
  const root = fakeRoot({
    "#hero-name": {value: "zhao_yun"},
  });
  assert.deepEqual(settingsForAction(root, "hero"), {
    heroName: "zhao_yun",
  });
});

test("settingsForAction reads no unrelated field for opening an edit package", () => {
  const root = fakeRoot({});
  assert.deepEqual(settingsForAction(root, "open"), {});
});

test("nextActiveAction is mutually exclusive and honors an import lock", () => {
  assert.equal(nextActiveAction("", "sheet"), "sheet");
  assert.equal(nextActiveAction("sheet", "sheet"), "");
  assert.equal(nextActiveAction("sheet", "video"), "video");
  assert.equal(nextActiveAction("hero", "video", "hero"), "hero");
});

test("samplingVisibility exposes exactly one video sampling field", () => {
  assert.deepEqual(samplingVisibility("fps"), {fps: true, step: false});
  assert.deepEqual(samplingVisibility("step"), {fps: false, step: true});
});

test("resetSessionSettings restores defaults for a new renderer view", () => {
  const root = fakeRoot({
    "#sheet-state": {value: "changed_sheet"},
    "#sheet-kind": {value: "effect"},
    "#sheet-cols": {value: "9"},
    "#sheet-rows": {value: "7"},
    "#sheet-count": {value: "63"},
    "#video-state": {value: "changed_video"},
    "#video-kind": {value: "effect"},
    "#video-sampling": {value: "step"},
    "#video-fps": {value: "30"},
    "#video-step": {value: "6"},
  });
  resetSessionSettings(root);
  assert.deepEqual(settingsForAction(root, "sheet"), {
    state: "attack", kind: "body", cols: 1, rows: 1, count: 1,
  });
  assert.deepEqual(settingsForAction(root, "video"), {
    state: "attack", kind: "body", videoSampling: "fps", fps: 12,
  });
  assert.equal(root.querySelector("#video-step").value, "1");
});

function fakeRoot(values) {
  return {
    querySelector(selector) {
      if (!Object.hasOwn(values, selector)) {
        throw new Error(`unexpected selector ${selector}`);
      }
      return values[selector];
    },
  };
}
