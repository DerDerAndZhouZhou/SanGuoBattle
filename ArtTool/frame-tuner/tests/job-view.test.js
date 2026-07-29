"use strict";

const assert = require("node:assert/strict");
const test = require("node:test");

const {
  createJobView,
  monotonicPercent,
  phaseLabel,
  progressPercent,
} = require("../src/renderer/job-view");

test("progressPercent maps hero and video phases to their weighted ranges", () => {
  assert.equal(progressPercent("hero", {
    phase: "starting",
    current: 0,
    total: 1,
  }), 0);
  assert.equal(progressPercent("hero", {
    phase: "measuring",
    current: 5,
    total: 13,
  }), 27);
  assert.equal(progressPercent("hero", {
    phase: "importing",
    current: 5,
    total: 13,
  }), 82);
  assert.equal(progressPercent("video", {
    phase: "extracting",
    current: 1,
    total: 2,
  }), 25);
  assert.equal(progressPercent("video", {
    phase: "normalizing",
    current: 1,
    total: 2,
  }), 75);
});

test("progressPercent clamps generic progress and monotonicPercent never regresses", () => {
  assert.equal(progressPercent("sheet", {
    phase: "slicing",
    current: 3,
    total: 4,
  }), 75);
  assert.equal(progressPercent("sheet", {
    phase: "slicing",
    current: -10,
    total: 4,
  }), 0);
  assert.equal(progressPercent("sheet", {
    phase: "slicing",
    current: 10,
    total: 4,
  }), 100);
  assert.equal(progressPercent("sheet", {
    phase: "slicing",
    current: 1,
    total: 0,
  }), 0);
  assert.equal(monotonicPercent(60, 20), 60);
  assert.equal(monotonicPercent(20, 60), 60);
});

test("phaseLabel exposes every SSOT phase in Chinese and falls back safely", () => {
  assert.deepEqual([
    ["starting", "准备任务"],
    ["measuring", "预处理动作图"],
    ["importing", "生成标准帧"],
    ["extracting", "视频抽帧"],
    ["normalizing", "标准化视频帧"],
    ["slicing", "切分图集"],
    ["resizing", "调整帧尺寸"],
    ["flattening", "烘焙派生帧"],
    ["packing", "打包动画"],
    ["verifying", "校验动画包"],
    ["manifest", "重生资源清单"],
  ].map(([phase, expected]) => [phase, phaseLabel(phase)]), [
    ["starting", "准备任务"],
    ["measuring", "预处理动作图"],
    ["importing", "生成标准帧"],
    ["extracting", "视频抽帧"],
    ["normalizing", "标准化视频帧"],
    ["slicing", "切分图集"],
    ["resizing", "调整帧尺寸"],
    ["flattening", "烘焙派生帧"],
    ["packing", "打包动画"],
    ["verifying", "校验动画包"],
    ["manifest", "重生资源清单"],
  ]);
  assert.equal(phaseLabel("unknown"), "处理中");
  assert.equal(phaseLabel(null), "处理中");
});

test("markApplying closes the cancel window before a commit IPC", () => {
  const importSurface = surface();
  const headerSurface = surface();
  const {cancelButton, detail} = importSurface;
  let cancelCalls = 0;
  const view = createJobView({
    surfaces: {import: importSurface, header: headerSurface},
    onCancel: () => {
      cancelCalls += 1;
    },
  });
  view.begin({kind: "hero", label: "一键导入整角色"});
  view.update({
    jobId: "job-hero-commit",
    phase: "importing",
    current: 13,
    total: 13,
    message: "walk_down",
  });
  assert.equal(cancelButton.disabled, false);

  view.markApplying();
  assert.equal(cancelButton.hidden, false);
  assert.equal(cancelButton.disabled, true);
  assert.equal(cancelButton.textContent, "正在应用结果…");
  assert.equal(detail.textContent, "正在应用结果…");
  cancelButton.dispatchEvent(new Event("click"));
  assert.equal(cancelCalls, 0);
  view.destroy();
});

test("job view renders to exactly one named surface", () => {
  const importSurface = surface();
  const headerSurface = surface();
  const view = createJobView({
    surfaces: {import: importSurface, header: headerSurface},
    onCancel() {},
  });

  view.begin({kind: "hero", label: "import hero", surface: "import"});
  assert.equal(importSurface.panel.hidden, false);
  assert.equal(headerSurface.panel.hidden, true);

  view.finish();
  view.begin({kind: "export-main", label: "export animation", surface: "header"});
  assert.equal(importSurface.panel.hidden, true);
  assert.equal(headerSurface.panel.hidden, false);
  view.destroy();
});

test("destroy clears both surfaces and removes both cancel listeners", () => {
  const importSurface = surface();
  const headerSurface = surface();
  let cancelCalls = 0;
  const view = createJobView({
    surfaces: {import: importSurface, header: headerSurface},
    onCancel() { cancelCalls += 1; },
  });
  view.begin({kind: "flatten", label: "bake", surface: "header"});
  view.update({jobId: "job-flatten", phase: "flattening", current: 1, total: 2});
  view.destroy();
  importSurface.cancelButton.dispatchEvent(new Event("click"));
  headerSurface.cancelButton.dispatchEvent(new Event("click"));
  assert.equal(cancelCalls, 0);
  assert.equal(importSurface.panel.hidden, true);
  assert.equal(headerSurface.panel.hidden, true);
});

test("cancel stays hidden until a safe job id and is disabled while applying", () => {
  const importSurface = surface();
  const headerSurface = surface();
  const view = createJobView({
    surfaces: {import: importSurface, header: headerSurface},
    onCancel() {},
  });
  view.begin({kind: "save", label: "save animation", surface: "header"});
  assert.equal(headerSurface.cancelButton.hidden, true);
  view.update({
    jobId: "job-safe-1",
    phase: "packing",
    current: 1,
    total: 2,
    message: "",
  });
  assert.equal(headerSurface.cancelButton.hidden, false);
  assert.equal(headerSurface.cancelButton.disabled, false);
  view.markApplying();
  assert.equal(headerSurface.cancelButton.hidden, false);
  assert.equal(headerSurface.cancelButton.disabled, true);
  view.finish();
  assert.equal(headerSurface.cancelButton.hidden, true);
  view.destroy();
});

function surface() {
  return {
    panel: element({hidden: true}),
    label: element(),
    bar: element({value: 0}),
    percent: element(),
    detail: element(),
    cancelButton: element({disabled: true}),
  };
}

function element(initial = {}) {
  return Object.assign(new EventTarget(), {textContent: "", ...initial});
}
