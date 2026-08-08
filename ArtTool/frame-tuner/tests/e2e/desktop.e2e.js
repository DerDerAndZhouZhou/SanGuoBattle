"use strict";

const assert = require("node:assert/strict");
const crypto = require("node:crypto");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const {pathToFileURL} = require("node:url");
const { _electron: electron } = require("playwright-core");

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
  return {
    format: "HeroDefenseAnimationProject",
    project_version: 2,
    project_id: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
    base_key: "hero/cao_cao",
    canvas: [64, 64],
    assets: {
      "asset-body-a": asset("body", "a", "attack", 0),
      "asset-body-b": asset("body", "b", "attack", 1),
      "asset-body-idle": asset("body", "c", "idle", 0),
      "asset-effect-a": asset("effect", "d", "attack_fx", 0),
      "asset-effect-b": asset("effect", "e", "attack_fx", 1),
    },
    states: {
      attack: {
        loop: false,
        hide_hp: false,
        canvas_ext: [0, 0, 0],
        vfx_overlay_order: "above",
        columns: [
          {
            id: "column-a",
            asset_id: "asset-body-a",
            duration: 0.05,
            transform: transform({x: 1, opacity: 0.8}),
          },
          {
            id: "column-b",
            asset_id: "asset-body-b",
            duration: 0.2,
            transform: transform({x: 9, opacity: 0.4}),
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
              transform: transform({x: 9, opacity: 0.4}),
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
              transform: transform({x: 5, opacity: 0.5}),
            }],
          },
        ],
      },
      idle: {
        loop: true,
        hide_hp: false,
        canvas_ext: [0, 0, 0],
        vfx_overlay_order: "below",
        columns: [{
          id: "column-idle",
          asset_id: "asset-body-idle",
          duration: 0.1,
          transform: transform(),
        }],
        events: [],
        effect_rows: [{
          id: "row-idle-vfx",
          name: "待机烟尘",
          output: "vfx",
          embedded_order: "above",
          vfx_id: "idle_dust",
          stamps: [],
        }],
      },
    },
  };
}

async function expandImportCard(page, action) {
  const panel = page.locator(`#import-panel-${action}`);
  const toggle = page.locator(`#import-toggle-${action}`);
  if (await panel.isHidden()) await toggle.click();
  assert.equal(await toggle.getAttribute("aria-expanded"), "true");
  assert.equal(await panel.isVisible(), true);
}

async function main() {
  const appRoot = path.resolve(__dirname, "..", "..");
  const workspaceRoot = path.resolve(appRoot, "..", "..", "..");
  const userData = await fs.promises.mkdtemp(path.join(os.tmpdir(), "frame-tuner-e2e-"));
  const rendererErrors = [];
  const attachedPages = new WeakSet();
  const attachRendererErrors = (page) => {
    if (attachedPages.has(page)) return;
    attachedPages.add(page);
    page.on("console", (message) => {
      if (message.type() === "error") rendererErrors.push(`console: ${message.text()}`);
    });
    page.on("pageerror", (error) => rendererErrors.push(`pageerror: ${error.message}`));
  };
  let electronApp;
  try {
    electronApp = await electron.launch({
      args: [
        ".",
        "--product-root",
        path.resolve(appRoot, "..", ".."),
        `--user-data-dir=${userData}`,
      ],
      cwd: appRoot,
      env: {...process.env, FRAME_TUNER_TEST_MODE: "1"},
    });
    electronApp.on("window", attachRendererErrors);
    const windowCount = await electronApp.evaluate(
      ({BrowserWindow}) => BrowserWindow.getAllWindows().length,
    );
    if (windowCount === 0) {
      await electronApp.evaluate(async (_electron, mainPath) => {
        const createRequire = process.getBuiltinModule("node:module").createRequire;
        const load = createRequire(mainPath);
        await load(mainPath).startApp();
      }, path.join(appRoot, "src", "main", "main.js"));
    }
    const page = await electronApp.firstWindow();
    attachRendererErrors(page);
    assert.equal(new URL(page.url()).protocol, "file:");
    assert.match(new URL(page.url()).pathname, /\/src\/renderer\/index\.html$/);
    await page.waitForFunction(() => Boolean(globalThis.FrameTunerApp));

    const fixture = fixtureProject();
    await page.evaluate(async (document) => {
      if (globalThis.FrameTunerApp.instance()) globalThis.FrameTunerApp.destroy();
      const clone = (value) => JSON.parse(JSON.stringify(value));
      const pixel = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADElEQVR42mNk+M/wHwAF/gL+XknkWQAAAABJRU5ErkJggg==";
      globalThis.e2eLog = {
        dirty: [], saves: 0, mainExports: 0, vfxExports: 0, importEntryCalls: 0,
      };
      const opened = clone(document);
      opened.base_key = "hero/opened";
      const api = {
        bootstrap: async () => ({
          productConfigured: true,
          recovery: {found: false},
          document: clone(document),
        }),
        chooseProductRoot: async () => ({productConfigured: true}),
        chooseSheet: async () => {
          globalThis.e2eLog.importEntryCalls += 1;
          return null;
        },
        chooseVideo: async () => {
          globalThis.e2eLog.importEntryCalls += 1;
          return null;
        },
        importSheet: async () => ({items: [], assetPatch: {}}),
        importHero: async () => {
          globalThis.e2eLog.importEntryCalls += 1;
          return {items: [], assetPatch: {}, importToken: "a".repeat(64)};
        },
        importVideo: async () => ({items: [], assetPatch: {}}),
        readAsset: async (assetId) => ({assetId, width: 1, height: 1, preview: pixel}),
        setDirty: async (candidate) => {
          globalThis.e2eLog.dirty.push(clone(candidate));
          return {document: clone(candidate)};
        },
        replaceProject: async ({document: candidate}) => ({document: clone(candidate)}),
        saveProject: async (candidate) => {
          globalThis.e2eLog.saves += 1;
          return {
            canceled: false,
            document: clone(candidate),
            fileName: "cao_cao.hdanimproj",
            bytes: 1234,
            overCommitGate: false,
          };
        },
        saveProjectAs: async (candidate) => ({
          canceled: false,
          document: clone(candidate),
          fileName: "cao_cao-copy.hdanimproj",
          bytes: 1234,
          overCommitGate: false,
        }),
        openProject: async () => {
          globalThis.e2eLog.importEntryCalls += 1;
          return {
            canceled: false,
            document: clone(opened),
            fileName: "opened.hdanimproj",
            bytes: 456,
          };
        },
        exportMain: async () => {
          globalThis.e2eLog.mainExports += 1;
          return {packages: []};
        },
        exportVfx: async () => {
          globalThis.e2eLog.vfxExports += 1;
          return {packages: []};
        },
        flattenFrames: async () => ({items: [], assetPatch: {}}),
        discardRecovery: async () => ({discarded: true}),
        writeRecovery: async () => ({written: true}),
        onProgress: () => () => {},
      };
      globalThis.accordionFixtureApi = api;
      await globalThis.FrameTunerApp.start({api});
    }, fixture);

    assert.equal(await page.locator("#timeline-title").textContent(), "动画帧");
    assert.equal(await page.locator("#canvas-mode-badge").textContent(), "旧 64×64 画布项目");
    assert.equal(await page.locator("#import-sidebar").count(), 1);
    assert.equal(await page.locator(".workbench").count(), 1);
    const callsBeforeToggle = await page.evaluate(() => globalThis.e2eLog.importEntryCalls);
    assert.equal(await page.locator("#import-actions, .import-settings").count(), 0);
    assert.equal(await page.locator("#import-accordion").count(), 1);
    assert.equal(await page.locator("[data-import-card] [aria-expanded=true]").count(), 0);
    await page.click("#import-toggle-sheet");
    assert.equal(
      await page.evaluate(() => globalThis.e2eLog.importEntryCalls),
      callsBeforeToggle,
    );
    assert.equal(await page.locator("#import-panel-sheet").isVisible(), true);
    await page.fill("#sheet-state", "sheet_attack");
    await page.selectOption("#sheet-kind", "effect");
    await page.fill("#sheet-cols", "4");
    await page.fill("#sheet-rows", "3");
    await page.fill("#sheet-count", "12");
    await page.click("#import-toggle-video");
    assert.equal(await page.locator("#import-panel-sheet").isHidden(), true);
    assert.equal(await page.locator("#import-panel-video").isVisible(), true);
    await page.fill("#video-state", "video_attack");
    await page.selectOption("#video-kind", "body");
    await page.fill("#video-fps", "24");
    await page.selectOption("#video-sampling", "step");
    await page.fill("#video-step", "5");
    assert.equal(await page.locator("[data-video-field=fps]").isHidden(), true);
    assert.equal(await page.locator("[data-video-field=step]").isVisible(), true);
    await page.click("#import-toggle-sheet");
    assert.equal(await page.locator("#sheet-state").inputValue(), "sheet_attack");
    assert.equal(await page.locator("#sheet-kind").inputValue(), "effect");
    await page.click("#import-toggle-sheet");
    assert.equal(await page.locator("[data-import-card] [aria-expanded=true]").count(), 0);

    await page.evaluate(async () => {
      globalThis.FrameTunerApp.destroy();
      await globalThis.FrameTunerApp.start({api: globalThis.accordionFixtureApi});
    });
    assert.equal(await page.locator("#sheet-state").inputValue(), "attack");
    assert.equal(await page.locator("#sheet-kind").inputValue(), "body");
    assert.equal(await page.locator("#sheet-cols").inputValue(), "1");
    assert.equal(await page.locator("#sheet-rows").inputValue(), "1");
    assert.equal(await page.locator("#sheet-count").inputValue(), "1");
    assert.equal(await page.locator("#video-state").inputValue(), "attack");
    assert.equal(await page.locator("#video-kind").inputValue(), "body");
    assert.equal(await page.locator("#video-sampling").inputValue(), "fps");
    assert.equal(await page.locator("#video-fps").inputValue(), "12");
    assert.equal(await page.locator("#video-step").inputValue(), "1");
    assert.equal(await page.locator('#properties-panel[aria-label="调整选中帧属性"]').count(), 1);
    const csp = await page.locator('meta[http-equiv="Content-Security-Policy"]').getAttribute("content");
    assert.equal(
      csp.replace(/\s+/g, " ").trim(),
      "default-src 'self'; img-src 'self' data: blob:; style-src 'self'; "
        + "script-src 'self'; connect-src 'none'; object-src 'none'; base-uri 'none'; "
        + "form-action 'none'",
    );
    assert.deepEqual(await page.locator("#import-accordion .import-card-toggle > span:nth-child(2)").allTextContents(), [
      "单图导入",
      "一键导入整角色",
      "视频导入",
      "打开动画包",
    ]);
    assert.deepEqual(await page.locator("#toolbar > button").allTextContents(), [
      "应用到选中",
      "应用到全部",
      "添加特效行",
      "保存动画",
      "导出特效包",
      "导出动画包",
    ]);
    assert.deepEqual(await page.locator("#properties-panel .property-field > label").allTextContents(), [
      "使用素材",
      "水平位置（像素）",
      "垂直位置（像素）",
      "水平缩放（百分比）",
      "垂直缩放（百分比）",
      "不透明度（百分比）",
    ]);

    let widths = await page.locator('[data-row="body"] .timeline-cell')
      .evaluateAll((nodes) => nodes.map((node) => node.getBoundingClientRect().width));
    assert.ok(Math.abs(widths[1] / widths[0] - 4) < 0.05, JSON.stringify(widths));
    assert.equal(await page.locator("#frame-duration").inputValue(), "0.04");
    await page.check('[data-export-row="row-vfx"]');
    await page.selectOption("#state-select", "idle");
    assert.equal(await page.locator("#frame-duration").inputValue(), "0.0625");
    assert.equal(await page.locator("[data-export-row]:checked").count(), 0);
    await page.selectOption("#state-select", "attack");
    assert.equal(await page.locator("#frame-duration").inputValue(), "0.04");

    await page.click('[data-row="body"] [data-column-id="column-a"]');
    await page.fill("#frame-duration", "0.1");
    await page.click("#duration-selected");
    await page.waitForFunction(() => document.querySelector("#total-duration").textContent.includes("0.300"));
    widths = await page.locator('[data-row="body"] .timeline-cell')
      .evaluateAll((nodes) => nodes.map((node) => node.getBoundingClientRect().width));
    assert.ok(Math.abs(widths[1] / widths[0] - 2) < 0.05, JSON.stringify(widths));

    await page.click('[data-row="body"] [data-column-id="column-a"]');
    await page.click(
      '[data-row-id="row-vfx"] [data-column-id="column-b"]',
      {modifiers: ["Control"]},
    );
    assert.equal(await page.locator("#prop-x").getAttribute("placeholder"), "多值");
    await page.fill("#prop-opacity", "75");
    await page.locator("#prop-opacity").press("Enter");
    await page.waitForFunction(() => globalThis.FrameTunerApp.getSnapshot()
      .document.states.attack.columns[0].transform.opacity === 0.75);
    const mixed = await page.evaluate(() => {
      const state = globalThis.FrameTunerApp.getSnapshot();
      return {
        bodyX: state.document.states.attack.columns[0].transform.x,
        stampX: state.document.states.attack.effect_rows[0].stamps[0].transform.x,
        bodyOpacity: state.document.states.attack.columns[0].transform.opacity,
        stampOpacity: state.document.states.attack.effect_rows[0].stamps[0].transform.opacity,
      };
    });
    assert.deepEqual(mixed, {bodyX: 1, stampX: 9, bodyOpacity: 0.75, stampOpacity: 0.75});

    await page.locator('[data-add-event="column-b"]').click();
    await page.waitForFunction(() => globalThis.FrameTunerApp.getSnapshot()
      .document.states.attack.events.length === 2);
    const eventId = await page.evaluate(() => globalThis.FrameTunerApp.getSnapshot()
      .document.states.attack.events.at(-1).id);
    await page.locator(`[data-event-id="${eventId}"] .event-name`).fill("impact-renamed");
    await page.locator(`[data-event-id="${eventId}"] .event-name`).press("Enter");
    await page.waitForFunction((id) => globalThis.FrameTunerApp.getSnapshot()
      .document.states.attack.events.find((item) => item.id === id).name === "impact-renamed", eventId);
    await page.locator(`[data-event-id="${eventId}"]`).dragTo(
      page.locator('[data-row="events"] [data-column-id="column-a"]'),
    );
    await page.waitForFunction((id) => globalThis.FrameTunerApp.getSnapshot()
      .document.states.attack.events.find((item) => item.id === id).column_id === "column-a", eventId);
    let event = await page.evaluate((id) => globalThis.FrameTunerApp.getSnapshot()
      .document.states.attack.events.find((item) => item.id === id), eventId);
    assert.deepEqual(event, {id: eventId, column_id: "column-a", name: "impact-renamed"});
    await page.locator(`[data-event-id="${eventId}"] .delete-event`).click();
    assert.equal(await page.locator(`[data-event-id="${eventId}"]`).count(), 0);

    await page.click("#add-effect-row");
    const newRowId = await page.evaluate(() => globalThis.FrameTunerApp.getSnapshot()
      .document.states.attack.effect_rows.at(-1).id);
    await page.selectOption(`[data-row-id="${newRowId}"] .row-output`, "vfx");
    await page.fill(`[data-row-id="${newRowId}"] .row-vfx-id`, "new_fx");
    await page.locator(`[data-row-id="${newRowId}"] .row-vfx-id`).press("Enter");
    await page.selectOption("#vfx-overlay-order", "below");
    assert.equal(
      await page.locator('[data-row-id="row-embedded"] .row-embedded-order').inputValue(),
      "below",
    );
    assert.equal(
      await page.evaluate(() => globalThis.FrameTunerApp.getSnapshot()
        .document.states.attack.vfx_overlay_order),
      "below",
    );
    await page.locator(`[data-row-id="${newRowId}"] .delete-effect-row`).click();
    assert.equal(await page.locator(`[data-row-id="${newRowId}"]`).count(), 0);

    await page.locator("#duplicate-columns").click();
    await page.waitForFunction(() => globalThis.FrameTunerApp.getSnapshot()
      .document.states.attack.columns.length === 3);
    let snapshot = await page.evaluate(() => globalThis.FrameTunerApp.getSnapshot());
    const copiedColumn = snapshot.document.states.attack.columns
      .find((column) => !["column-a", "column-b"].includes(column.id)).id;
    assert.notEqual(copiedColumn, "column-a");
    await page.locator(`[data-row="body"] [data-column-id="${copiedColumn}"]`).dragTo(
      page.locator('[data-row="body"] [data-column-id="column-a"]'),
    );
    await page.waitForFunction((columnId) => globalThis.FrameTunerApp.getSnapshot()
      .document.states.attack.columns[0].id === columnId, copiedColumn);
    snapshot = await page.evaluate(() => globalThis.FrameTunerApp.getSnapshot());
    const copiedEvent = snapshot.document.states.attack.events.find(
      (item) => item.id !== "event-a",
    );
    assert.equal(copiedEvent.column_id, copiedColumn);
    await page.locator(`[data-row="body"] [data-column-id="${copiedColumn}"]`).click();
    await page.locator("#delete-selections").click();
    await page.waitForFunction((columnId) => !globalThis.FrameTunerApp.getSnapshot()
      .document.states.attack.columns.some((column) => column.id === columnId), copiedColumn);
    snapshot = await page.evaluate(() => globalThis.FrameTunerApp.getSnapshot());
    assert.equal(snapshot.document.states.attack.events.some(
      (item) => item.column_id === copiedColumn,
    ), false);

    assert.equal((await page.title()).endsWith("*"), true);
    await page.click("#save-animation");
    await page.waitForFunction(() => !document.title.endsWith("*"));
    await page.click('[data-row="body"] [data-column-id="column-a"]');
    await page.fill("#prop-x", "12");
    await page.locator("#prop-x").press("Enter");
    assert.equal((await page.title()).endsWith("*"), true);
    await page.click("#export-animation");
    await page.waitForFunction(() => globalThis.e2eLog.mainExports === 1);
    assert.equal((await page.title()).endsWith("*"), true);
    await page.check('[data-export-row="row-vfx"]');
    await page.click("#export-vfx");
    await page.waitForFunction(() => globalThis.e2eLog.vfxExports === 1);

    await expandImportCard(page, "sheet");
    await page.fill("#sheet-state", "open_sheet_state");
    await page.selectOption("#sheet-kind", "effect");
    await expandImportCard(page, "video");
    await page.fill("#video-state", "open_video_state");
    await page.selectOption("#video-kind", "effect");
    await expandImportCard(page, "open");
    await page.click("#open-project");
    await page.waitForFunction(() => globalThis.FrameTunerApp.getSnapshot()
      .document.base_key === "hero/opened");
    assert.equal((await page.title()).endsWith("*"), false);
    assert.equal(await page.locator("#sheet-state").inputValue(), "open_sheet_state");
    assert.equal(await page.locator("#sheet-kind").inputValue(), "effect");
    assert.equal(await page.locator("#video-state").inputValue(), "open_video_state");
    assert.equal(await page.locator("#video-kind").inputValue(), "effect");
    assert.equal(await page.locator('[data-import-result="open"]').isVisible(), true);
    assert.equal(
      await page.locator('[data-import-result="open"]').textContent(),
      "已打开 opened.hdanimproj",
    );
    assert.equal(
      await page.locator('[data-import-result="open"]').getAttribute("data-tone"),
      "success",
    );
    assert.equal(await page.locator('[data-import-result="open"]').getAttribute("role"), null);
    for (const action of ["sheet", "hero", "video"]) {
      assert.equal(await page.locator(`[data-import-result="${action}"]`).isHidden(), true);
    }

    const evidenceRoot = path.join(workspaceRoot, ".Codex", "evidence", "frame-tuner-v2");
    await fs.promises.mkdir(evidenceRoot, {recursive: true});
    const desktopShot = await page.screenshot({
      path: path.join(evidenceRoot, "desktop-main.png"),
      fullPage: true,
    });
    await page.selectOption("#state-select", "attack");
    await page.locator("#pixels-per-second").fill("900");
    await page.waitForFunction(() => (
      document.querySelector("#pixels-per-second-value").textContent === "900 px/s"
    ));
    const durationShot = await page.screenshot({
      path: path.join(evidenceRoot, "timeline-duration.png"),
      fullPage: true,
    });
    assert.notEqual(
      crypto.createHash("sha256").update(desktopShot).digest("hex"),
      crypto.createHash("sha256").update(durationShot).digest("hex"),
    );
    await page.click('[data-row="body"] [data-column-id="column-a"]');
    await page.click(
      '[data-row-id="row-vfx"] [data-column-id="column-b"]',
      {modifiers: ["Control"]},
    );
    await page.screenshot({path: path.join(evidenceRoot, "properties-mixed.png"), fullPage: true});

    await page.evaluate(async (document) => {
      globalThis.FrameTunerApp.destroy();
      const clone = (value) => JSON.parse(JSON.stringify(value));
      const pixel = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADElEQVR42mNk+M/wHwAF/gL+XknkWQAAAABJRU5ErkJggg==";
      const harness = {
        setDirtyCalls: [],
        setDirtyResolvers: [],
        saveCalls: [],
        saveResolvers: [],
        pending: [],
      };
      globalThis.queueHarness = harness;
      const api = {
        bootstrap: async () => ({
          productConfigured: true,
          recovery: {found: false},
          document: clone(document),
        }),
        readAsset: async (assetId) => ({assetId, width: 1, height: 1, preview: pixel}),
        setDirty: (candidate) => {
          const accepted = clone(candidate);
          harness.setDirtyCalls.push(accepted);
          return new Promise((resolve) => {
            harness.setDirtyResolvers.push(() => resolve({document: clone(accepted)}));
          });
        },
        saveProject: (candidate) => {
          const accepted = clone(candidate);
          harness.saveCalls.push(accepted);
          return new Promise((resolve) => {
            harness.saveResolvers.push(() => resolve({
              canceled: false,
              document: clone(accepted),
              fileName: "queued.hdanimproj",
              bytes: 10,
              overCommitGate: false,
            }));
          });
        },
        saveProjectAs: async (candidate) => ({
          canceled: false,
          document: clone(candidate),
          fileName: "queued-copy.hdanimproj",
          bytes: 10,
          overCommitGate: false,
        }),
        replaceProject: async ({document: candidate}) => ({document: clone(candidate)}),
        openProject: async () => ({canceled: true}),
        chooseSheet: async () => null,
        chooseVideo: async () => null,
        importSheet: async () => ({items: [], assetPatch: {}}),
        importHero: async () => ({items: [], assetPatch: {}, importToken: "a".repeat(64)}),
        importVideo: async () => ({items: [], assetPatch: {}}),
        exportMain: async () => ({}),
        exportVfx: async () => ({}),
        flattenFrames: async () => ({items: [], assetPatch: {}}),
        discardRecovery: async () => ({discarded: true}),
        writeRecovery: async () => ({written: true}),
        onProgress: () => () => {},
      };
      await globalThis.FrameTunerApp.start({api});
    }, fixture);

    await page.evaluate(() => {
      const actions = globalThis.FrameTunerApp.actions();
      globalThis.queueHarness.pending.push(
        actions.updateRow("row-vfx", {name: "queued-name"}),
        actions.updateRow("row-vfx", {vfx_id: "queued_fx"}),
      );
    });
    await page.waitForTimeout(30);
    assert.equal(await page.evaluate(() => globalThis.queueHarness.setDirtyCalls.length), 1);
    await page.evaluate(() => globalThis.queueHarness.setDirtyResolvers.shift()());
    await page.waitForFunction(() => globalThis.queueHarness.setDirtyCalls.length === 2);
    const secondQueuedCandidate = await page.evaluate(
      () => globalThis.queueHarness.setDirtyCalls[1].states.attack.effect_rows[0],
    );
    assert.equal(secondQueuedCandidate.name, "queued-name");
    assert.equal(secondQueuedCandidate.vfx_id, "queued_fx");
    await page.evaluate(() => globalThis.queueHarness.setDirtyResolvers.shift()());
    await page.evaluate(() => Promise.all(globalThis.queueHarness.pending.splice(0)));

    const callsBeforeStateOrder = await page.evaluate(
      () => globalThis.queueHarness.setDirtyCalls.length,
    );
    await page.evaluate(() => {
      globalThis.queueHarness.pending.push(
        globalThis.FrameTunerApp.actions()
          .updateRow("row-vfx", {name: "attack-before-state-change"}),
      );
    });
    await page.waitForFunction(
      (count) => globalThis.queueHarness.setDirtyCalls.length === count + 1,
      callsBeforeStateOrder,
    );
    await page.selectOption("#state-select", "idle");
    await page.evaluate(() => {
      globalThis.queueHarness.pending.push(
        globalThis.FrameTunerApp.actions()
          .updateRow("row-idle-vfx", {name: "idle-after-state-change"}),
      );
    });
    await page.waitForTimeout(30);
    assert.equal(
      await page.evaluate(() => globalThis.queueHarness.setDirtyCalls.length),
      callsBeforeStateOrder + 1,
    );
    await page.evaluate(() => globalThis.queueHarness.setDirtyResolvers.shift()());
    await page.waitForFunction((count) => (
      globalThis.FrameTunerApp.getSnapshot().currentState === "idle"
      && globalThis.queueHarness.setDirtyCalls.length === count + 2
    ), callsBeforeStateOrder);
    const orderedStateCandidate = await page.evaluate(
      () => globalThis.queueHarness.setDirtyCalls.at(-1),
    );
    assert.equal(
      orderedStateCandidate.states.attack.effect_rows[0].name,
      "attack-before-state-change",
    );
    assert.equal(
      orderedStateCandidate.states.idle.effect_rows[0].name,
      "idle-after-state-change",
    );
    await page.evaluate(() => globalThis.queueHarness.setDirtyResolvers.shift()());
    await page.evaluate(() => Promise.all(globalThis.queueHarness.pending.splice(0)));
    await page.selectOption("#state-select", "attack");
    await page.waitForFunction(() => (
      globalThis.FrameTunerApp.getSnapshot().currentState === "attack"
    ));

    const dirtyCallsBeforeSave = await page.evaluate(
      () => globalThis.queueHarness.setDirtyCalls.length,
    );
    await page.click("#save-animation");
    await page.waitForFunction(() => globalThis.queueHarness.saveCalls.length === 1);
    await page.evaluate(() => {
      globalThis.queueHarness.pending.push(
        globalThis.FrameTunerApp.actions().updateRow("row-vfx", {name: "edited-during-save"}),
      );
    });
    await page.waitForTimeout(30);
    assert.equal(
      await page.evaluate(() => globalThis.queueHarness.setDirtyCalls.length),
      dirtyCallsBeforeSave,
    );
    await page.evaluate(() => globalThis.queueHarness.saveResolvers.shift()());
    await page.waitForFunction(
      (count) => globalThis.queueHarness.setDirtyCalls.length === count + 1,
      dirtyCallsBeforeSave,
    );
    await page.evaluate(() => globalThis.queueHarness.setDirtyResolvers.shift()());
    await page.evaluate(() => Promise.all(globalThis.queueHarness.pending.splice(0)));
    const savedRace = await page.evaluate(() => {
      const snapshot = globalThis.FrameTunerApp.getSnapshot();
      return {
        dirty: snapshot.dirty,
        name: snapshot.document.states.attack.effect_rows[0].name,
      };
    });
    assert.deepEqual(savedRace, {dirty: true, name: "edited-during-save"});

    await page.evaluate(async (document) => {
      globalThis.FrameTunerApp.destroy();
      const clone = (value) => JSON.parse(JSON.stringify(value));
      const pixel = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADElEQVR42mNk+M/wHwAF/gL+XknkWQAAAABJRU5ErkJggg==";
      const harness = {
        setDirtyCalls: [],
        setDirtyResolvers: [],
        pending: [],
        vfxExports: [],
      };
      globalThis.freezeHarness = harness;
      const api = {
        bootstrap: async () => ({
          productConfigured: true,
          recovery: {found: false},
          document: clone(document),
        }),
        readAsset: async (assetId) => ({assetId, width: 1, height: 1, preview: pixel}),
        setDirty: (candidate) => {
          const accepted = clone(candidate);
          harness.setDirtyCalls.push(accepted);
          return new Promise((resolve) => {
            harness.setDirtyResolvers.push(() => resolve({document: clone(accepted)}));
          });
        },
        replaceProject: async ({document: candidate}) => ({document: clone(candidate)}),
        saveProject: async () => ({canceled: true}),
        saveProjectAs: async () => ({canceled: true}),
        openProject: async () => ({canceled: true}),
        chooseSheet: async () => null,
        chooseVideo: async () => null,
        importSheet: async () => ({items: [], assetPatch: {}}),
        importHero: async () => ({items: [], assetPatch: {}, importToken: "a".repeat(64)}),
        importVideo: async () => ({items: [], assetPatch: {}}),
        exportMain: async () => ({}),
        exportVfx: async (candidate, state, rowIds) => {
          harness.vfxExports.push({document: clone(candidate), state, rowIds: [...rowIds]});
          return {};
        },
        flattenFrames: async () => ({items: [], assetPatch: {}}),
        discardRecovery: async () => ({discarded: true}),
        writeRecovery: async () => ({written: true}),
        onProgress: () => () => {},
      };
      await globalThis.FrameTunerApp.start({api});
    }, fixture);

    const beginFreezeBlocker = async (label) => {
      const before = await page.evaluate(() => globalThis.freezeHarness.setDirtyCalls.length);
      await page.evaluate((name) => {
        globalThis.freezeHarness.pending.push(
          globalThis.FrameTunerApp.actions().updateRow("row-vfx", {name}),
        );
      }, `freeze-${label}`);
      await page.waitForFunction(
        (count) => globalThis.freezeHarness.setDirtyCalls.length === count + 1,
        before,
      );
      return before;
    };
    const releaseFreezeBlocker = async (before) => {
      await page.evaluate(() => globalThis.freezeHarness.setDirtyResolvers.shift()());
      await page.waitForFunction(
        (count) => globalThis.freezeHarness.setDirtyCalls.length === count + 2,
        before,
      );
    };
    const acceptFreezeMutation = async () => {
      await page.evaluate(() => globalThis.freezeHarness.setDirtyResolvers.shift()());
      await page.waitForTimeout(20);
      await page.evaluate(() => Promise.all(globalThis.freezeHarness.pending.splice(0)));
    };

    await page.click('[data-row="body"] [data-column-id="column-a"]');
    let freezeBefore = await beginFreezeBlocker("property");
    await page.fill("#prop-x", "33");
    await page.click('[data-row="body"] [data-column-id="column-b"]');
    await releaseFreezeBlocker(freezeBefore);
    let freezeCandidate = await page.evaluate(
      () => globalThis.freezeHarness.setDirtyCalls.at(-1),
    );
    assert.equal(freezeCandidate.states.attack.columns[0].transform.x, 33);
    assert.equal(freezeCandidate.states.attack.columns[1].transform.x, 9);
    await acceptFreezeMutation();

    await page.click('[data-row="body"] [data-column-id="column-a"]');
    freezeBefore = await beginFreezeBlocker("duration");
    await page.fill("#frame-duration", "0.333");
    await page.click("#duration-selected");
    await page.click('[data-row="body"] [data-column-id="column-b"]');
    await releaseFreezeBlocker(freezeBefore);
    freezeCandidate = await page.evaluate(
      () => globalThis.freezeHarness.setDirtyCalls.at(-1),
    );
    assert.equal(freezeCandidate.states.attack.columns[0].duration, 0.333);
    assert.equal(freezeCandidate.states.attack.columns[1].duration, 0.2);
    await acceptFreezeMutation();

    await page.click('[data-row="body"] [data-column-id="column-a"]');
    freezeBefore = await beginFreezeBlocker("asset");
    await page.selectOption("#prop-asset", "asset-body-idle");
    await page.click('[data-row="body"] [data-column-id="column-b"]');
    await releaseFreezeBlocker(freezeBefore);
    freezeCandidate = await page.evaluate(
      () => globalThis.freezeHarness.setDirtyCalls.at(-1),
    );
    assert.equal(freezeCandidate.states.attack.columns[0].asset_id, "asset-body-idle");
    assert.equal(freezeCandidate.states.attack.columns[1].asset_id, "asset-body-b");
    await acceptFreezeMutation();

    await page.click('[data-row-id="row-vfx"] [data-column-id="column-b"]');
    freezeBefore = await beginFreezeBlocker("stamp-asset");
    await page.locator('[data-asset-id="asset-effect-b"] button').click();
    await page.click('[data-row-id="row-embedded"] [data-column-id="column-a"]');
    await releaseFreezeBlocker(freezeBefore);
    freezeCandidate = await page.evaluate(
      () => globalThis.freezeHarness.setDirtyCalls.at(-1),
    );
    assert.equal(
      freezeCandidate.states.attack.effect_rows[0].stamps[0].asset_id,
      "asset-effect-b",
    );
    await acceptFreezeMutation();

    await page.click('[data-row="body"] [data-column-id="column-a"]');
    freezeBefore = await beginFreezeBlocker("duplicate");
    await page.click("#duplicate-columns");
    await page.click('[data-row="body"] [data-column-id="column-b"]');
    await releaseFreezeBlocker(freezeBefore);
    freezeCandidate = await page.evaluate(
      () => globalThis.freezeHarness.setDirtyCalls.at(-1),
    );
    const frozenCopy = freezeCandidate.states.attack.columns.find(
      (column) => !["column-a", "column-b"].includes(column.id),
    );
    assert.equal(frozenCopy.asset_id, "asset-body-idle");
    await acceptFreezeMutation();

    await page.click(
      '[data-row-id="row-vfx"] [data-column-id="column-a"] .empty-stamp',
    );
    freezeBefore = await beginFreezeBlocker("placement");
    await page.locator('[data-asset-id="asset-effect-a"] button').click();
    await page.click(
      '[data-row-id="row-embedded"] [data-column-id="column-b"] .empty-stamp',
    );
    await releaseFreezeBlocker(freezeBefore);
    freezeCandidate = await page.evaluate(
      () => globalThis.freezeHarness.setDirtyCalls.at(-1),
    );
    assert.equal(
      freezeCandidate.states.attack.effect_rows[0].stamps.some(
        (stamp) => stamp.column_id === "column-a",
      ),
      true,
    );
    assert.equal(
      freezeCandidate.states.attack.effect_rows[1].stamps.some(
        (stamp) => stamp.column_id === "column-b",
      ),
      false,
    );
    await acceptFreezeMutation();
    assert.deepEqual(await page.evaluate(() => globalThis.FrameTunerApp.getPlacementTarget()), {
      rowId: "row-embedded",
      columnId: "column-b",
    });

    await page.click('[data-row="body"] [data-column-id="column-a"]');
    freezeBefore = await beginFreezeBlocker("delete");
    await page.click("#delete-selections");
    await page.click('[data-row="body"] [data-column-id="column-b"]');
    await releaseFreezeBlocker(freezeBefore);
    freezeCandidate = await page.evaluate(
      () => globalThis.freezeHarness.setDirtyCalls.at(-1),
    );
    assert.equal(
      freezeCandidate.states.attack.columns.some((column) => column.id === "column-a"),
      false,
    );
    assert.equal(
      freezeCandidate.states.attack.columns.some((column) => column.id === "column-b"),
      true,
    );
    await acceptFreezeMutation();

    await page.check('[data-export-row="row-vfx"]');
    freezeBefore = await beginFreezeBlocker("vfx");
    await page.click("#export-vfx");
    await page.uncheck('[data-export-row="row-vfx"]');
    await page.evaluate(() => globalThis.freezeHarness.setDirtyResolvers.shift()());
    await page.waitForFunction(() => globalThis.freezeHarness.vfxExports.length === 1);
    assert.deepEqual(
      await page.evaluate(() => {
        const value = globalThis.freezeHarness.vfxExports[0];
        return {state: value.state, rowIds: value.rowIds};
      }),
      {state: "attack", rowIds: ["row-vfx"]},
    );
    await page.evaluate(() => Promise.all(globalThis.freezeHarness.pending.splice(0)));
    void freezeBefore;

    const noStateProject = {
      format: "HeroDefenseAnimationProject",
      project_version: 2,
      project_id: "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb",
      base_key: "hero/effect_first",
      canvas: [64, 64],
      assets: {},
      states: {},
    };
    await page.evaluate(async (document) => {
      globalThis.FrameTunerApp.destroy();
      const clone = (value) => JSON.parse(JSON.stringify(value));
      const digest = "f".repeat(64);
      const metadata = {
        entry: `assets/${digest}.png`,
        sha256: digest,
        width: 32,
        height: 32,
        kind: "effect",
        source_state: "spark",
        source_index: 0,
      };
      globalThis.effectFirstHarness = {importCalls: 0};
      const api = {
        bootstrap: async () => ({
          productConfigured: true,
          recovery: {found: false},
          document: clone(document),
        }),
        chooseSheet: async () => ({selectionId: "effect-selection"}),
        chooseVideo: async () => null,
        importSheet: async () => {
          globalThis.effectFirstHarness.importCalls += 1;
          return {
            items: [{
              assetId: "effect-first-asset",
              width: 64,
              height: 64,
              source_state: "spark",
              source_index: 0,
              preview: "",
            }],
            assetPatch: {"effect-first-asset": metadata},
          };
        },
        importHero: async () => ({items: [], assetPatch: {}, importToken: "a".repeat(64)}),
        importVideo: async () => ({items: [], assetPatch: {}}),
        readAsset: async () => ({preview: ""}),
        setDirty: async (candidate) => ({document: clone(candidate)}),
        replaceProject: async ({document: candidate}) => ({document: clone(candidate)}),
        saveProject: async () => ({canceled: true}),
        saveProjectAs: async () => ({canceled: true}),
        openProject: async () => ({canceled: true}),
        exportMain: async () => ({}),
        exportVfx: async () => ({}),
        flattenFrames: async () => ({items: [], assetPatch: {}}),
        discardRecovery: async () => ({discarded: true}),
        writeRecovery: async () => ({written: true}),
        onProgress: () => () => {},
      };
      await globalThis.FrameTunerApp.start({api});
    }, noStateProject);
    await expandImportCard(page, "sheet");
    await page.selectOption("#sheet-kind", "effect");
    await page.fill("#sheet-state", "spark");
    await page.click("#import-sheet");
    await page.waitForFunction(() => globalThis.effectFirstHarness.importCalls === 1);
    await page.waitForTimeout(30);
    const effectFirstSnapshot = await page.evaluate(() => globalThis.FrameTunerApp.getSnapshot());
    assert.equal(Object.hasOwn(effectFirstSnapshot.document.assets, "effect-first-asset"), true);
    assert.equal(effectFirstSnapshot.currentState, null);
    assert.equal(effectFirstSnapshot.dirty, true);
    assert.equal(await page.locator("#error-message").textContent(), "");

    await page.evaluate(async (document) => {
      globalThis.FrameTunerApp.destroy();
      const clone = (value) => JSON.parse(JSON.stringify(value));
      const pixel = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADElEQVR42mNk+M/wHwAF/gL+XknkWQAAAABJRU5ErkJggg==";
      const api = {
        bootstrap: async () => ({
          productConfigured: true,
          recovery: {found: false},
          document: clone(document),
        }),
        readAsset: async (assetId) => ({assetId, width: 1, height: 1, preview: pixel}),
        setDirty: async (candidate) => ({document: clone(candidate)}),
        replaceProject: async ({document: candidate}) => ({document: clone(candidate)}),
        saveProject: async () => ({canceled: true}),
        saveProjectAs: async () => ({canceled: true}),
        openProject: async () => ({canceled: true}),
        chooseSheet: async () => null,
        chooseVideo: async () => null,
        importSheet: async () => ({items: [], assetPatch: {}}),
        importHero: async () => ({items: [], assetPatch: {}, importToken: "a".repeat(64)}),
        importVideo: async () => ({items: [], assetPatch: {}}),
        exportMain: async () => ({}),
        exportVfx: async () => ({}),
        flattenFrames: async () => ({items: [], assetPatch: {}}),
        discardRecovery: async () => ({discarded: true}),
        writeRecovery: async () => ({written: true}),
        onProgress: () => () => {},
      };
      await globalThis.FrameTunerApp.start({api});
    }, fixture);

    await page.waitForTimeout(100);
    const columnB = page.locator('[data-row="body"] [data-column-id="column-b"]');
    await columnB.scrollIntoViewIfNeeded();
    const columnBBox = await columnB.boundingBox();
    assert.ok(columnBBox);
    await page.locator('[data-row="body"] [data-column-id="column-a"]').dragTo(columnB, {
      targetPosition: {x: columnBBox.width - 2, y: columnBBox.height / 2},
    });
    await page.waitForFunction(() => (
      globalThis.FrameTunerApp.getSnapshot().document.states.attack.columns[0].id === "column-b"
    ));
    await page.click('[data-row="body"] [data-column-id="column-b"]');
    await page.click("#duplicate-columns");
    await page.waitForFunction(() => (
      globalThis.FrameTunerApp.getSnapshot().document.states.attack.columns.length === 3
    ));
    const endCopyId = await page.evaluate(() => globalThis.FrameTunerApp.getSnapshot()
      .document.states.attack.columns.find(
        (column) => !["column-a", "column-b"].includes(column.id),
      ).id);
    await page.click('[data-row="body"] [data-column-id="column-b"]');
    await page.click(
      `[data-row="body"] [data-column-id="${endCopyId}"]`,
      {modifiers: ["Control"]},
    );
    await page.locator('[data-row="body"] [data-column-id="column-b"]').dragTo(
      page.locator('[data-row="body"] .timeline-end-drop-zone'),
    );
    await page.waitForFunction((copyId) => {
      const ids = globalThis.FrameTunerApp.getSnapshot()
        .document.states.attack.columns.map((column) => column.id);
      return ids.join(",") === `column-a,column-b,${copyId}`;
    }, endCopyId);

    await page.locator(
      '[data-row-id="row-vfx"] [data-column-id="column-a"] .empty-stamp',
    ).click();
    assert.deepEqual(await page.evaluate(() => globalThis.FrameTunerApp.getPlacementTarget()), {
      rowId: "row-vfx",
      columnId: "column-a",
    });
    await page.locator('[data-asset-id="asset-effect-a"] button').click();
    await page.waitForFunction(() => (
      globalThis.FrameTunerApp.getPlacementTarget() === null
      && globalThis.FrameTunerApp.getSnapshot().document.states.attack.effect_rows[0]
        .stamps.some((stamp) => stamp.column_id === "column-a")
    ));
    await page.locator(
      '[data-row-id="row-embedded"] [data-column-id="column-b"] .empty-stamp',
    ).click();
    await page.locator('[data-row-id="row-embedded"] .delete-effect-row').click();
    await page.waitForFunction(() => globalThis.FrameTunerApp.getPlacementTarget() === null);

    await page.evaluate((document) => {
      globalThis.FrameTunerApp.destroy();
      const clone = (value) => JSON.parse(JSON.stringify(value));
      let resolveBootstrap;
      globalThis.bootstrapGateHarness = {
        listCalls: 0,
        started: false,
        resolve: () => resolveBootstrap({
          productConfigured: false,
          heroNames: [],
          recovery: {found: false},
          document: clone(document),
        }),
      };
      const bootstrap = new Promise((resolve) => {
        resolveBootstrap = resolve;
      });
      const api = {
        bootstrap: async () => bootstrap,
        listHeroes: async () => {
          globalThis.bootstrapGateHarness.listCalls += 1;
          return {canceled: false, names: []};
        },
        onProgress: () => () => {},
      };
      globalThis.FrameTunerApp.start({api}).then(() => {
        globalThis.bootstrapGateHarness.started = true;
      });
    }, fixture);
    const preBootstrapStatus = await page.locator("#status-message").textContent();
    const preBootstrapError = await page.locator("#error-message").textContent();
    assert.equal(await page.locator("#refresh-heroes").isDisabled(), true);
    await page.locator("#refresh-heroes").evaluate((button) => button.click());
    await page.waitForTimeout(30);
    assert.equal(await page.evaluate(() => globalThis.bootstrapGateHarness.listCalls), 0);
    assert.equal(await page.locator("#status-message").textContent(), preBootstrapStatus);
    assert.equal(await page.locator("#error-message").textContent(), preBootstrapError);
    await page.evaluate(() => globalThis.bootstrapGateHarness.resolve());
    await page.waitForFunction(() => globalThis.bootstrapGateHarness.started);
    assert.equal(await page.locator("#refresh-heroes").isDisabled(), false);
    await expandImportCard(page, "hero");
    await page.click("#refresh-heroes");
    await page.waitForFunction(() => globalThis.bootstrapGateHarness.listCalls === 1);

    await page.evaluate(async (document) => {
      globalThis.FrameTunerApp.destroy();
      const clone = (value) => JSON.parse(JSON.stringify(value));
      const bootstrapDocument = clone(document);
      bootstrapDocument.base_key = "hero/zhao_yun";
      const digest = "f".repeat(64);
      const metadata = {
        entry: `assets/${digest}.png`,
        sha256: digest,
        width: 32,
        height: 32,
        kind: "body",
        source_state: "idle",
        source_index: 0,
      };
      globalThis.heroHarness = {
        invalidResult: true,
        failReplace: true,
        importCalls: 0,
        replaceCalls: 0,
        setDirtyCalls: 0,
        chooseSheetCalls: 0,
        listCalls: 0,
        cancelList: false,
        requests: [],
      };
      globalThis.confirm = () => true;
      const api = {
        bootstrap: async () => ({
          productConfigured: true,
          heroNames: ["zhao_yun", "unsafe/name", "guan_yu", "zhao_yun", "Bad_Name"],
          recovery: {found: false},
          document: bootstrapDocument,
        }),
        listHeroes: async () => {
          globalThis.heroHarness.listCalls += 1;
          return globalThis.heroHarness.cancelList
            ? {canceled: true, names: []}
            : {canceled: false, names: ["zhao_yun", "unsafe/name", "liu_bei", "zhao_yun"]};
        },
        chooseSheet: async () => {
          globalThis.heroHarness.chooseSheetCalls += 1;
          return {selectionId: "must-not-be-used"};
        },
        chooseVideo: async () => null,
        importHero: async (request) => {
          globalThis.heroHarness.importCalls += 1;
          globalThis.heroHarness.requests.push(clone(request));
          if (globalThis.heroHarness.invalidResult) {
            return {items: [], assetPatch: {}};
          }
          return {
            importToken: "c".repeat(64),
            canvas: [32, 32],
            stateCanvasExt: {idle: [0, 0, 0]},
            items: [
              {
                assetId: "duplicate-body",
                width: 32,
                height: 32,
                source_state: "idle",
                source_index: 0,
                preview: "",
              },
              {
                assetId: "duplicate-body",
                width: 32,
                height: 32,
                source_state: "idle",
                source_index: 1,
                preview: "",
              },
            ],
            assetPatch: {"duplicate-body": metadata},
          };
        },
        replaceProject: async ({document: candidate}) => {
          globalThis.heroHarness.replaceCalls += 1;
          if (globalThis.heroHarness.failReplace) throw new Error("replace rejected");
          return {document: clone(candidate)};
        },
        importSheet: async () => ({items: [], assetPatch: {}}),
        importVideo: async () => ({items: [], assetPatch: {}}),
        readAsset: async () => ({preview: ""}),
        setDirty: async (candidate) => {
          globalThis.heroHarness.setDirtyCalls += 1;
          return {document: clone(candidate)};
        },
        saveProject: async () => ({canceled: true}),
        saveProjectAs: async () => ({canceled: true}),
        openProject: async () => ({
          canceled: false,
          document: clone(document),
          fileName: "kept.hdanimproj",
          bytes: 10,
        }),
        exportMain: async () => ({}),
        exportVfx: async () => ({}),
        flattenFrames: async () => ({items: [], assetPatch: {}}),
        discardRecovery: async () => ({discarded: true}),
        writeRecovery: async () => ({written: true}),
        onProgress: () => () => {},
      };
      await globalThis.FrameTunerApp.start({api});
    }, fixture);
    await expandImportCard(page, "open");
    await page.click("#open-project");
    await page.waitForFunction(() => document.title.includes("kept.hdanimproj"));
    await page.evaluate(() => globalThis.FrameTunerApp.actions()
      .updateRow("row-vfx", {name: "dirty-before-hero"}));
    await page.waitForFunction(() => document.title.endsWith("*"));
    const oldHeroSnapshot = await page.evaluate(() => globalThis.FrameTunerApp.getSnapshot());
    const oldHeroTitle = await page.title();
    const dirtyCallsBeforeHero = await page.evaluate(
      () => globalThis.heroHarness.setDirtyCalls,
    );
    assert.deepEqual(
      await page.locator("#hero-name option").allTextContents(),
      ["guan_yu", "zhao_yun"],
    );
    assert.equal(await page.locator("#hero-name").inputValue(), "zhao_yun");
    await expandImportCard(page, "hero");
    await page.selectOption("#hero-name", "zhao_yun");
    const beforeHeroRefresh = await page.evaluate(() => globalThis.FrameTunerApp.getSnapshot());
    const titleBeforeHeroRefresh = await page.title();
    await expandImportCard(page, "hero");
    await page.click("#refresh-heroes");
    await page.waitForFunction(() => globalThis.heroHarness.listCalls === 1);
    assert.deepEqual(
      await page.locator("#hero-name option").allTextContents(),
      ["liu_bei", "zhao_yun"],
    );
    assert.equal(await page.locator("#hero-name").inputValue(), "zhao_yun");
    assert.deepEqual(
      await page.evaluate(() => globalThis.FrameTunerApp.getSnapshot()),
      beforeHeroRefresh,
    );
    assert.equal(await page.title(), titleBeforeHeroRefresh);
    await expandImportCard(page, "hero");
    await page.click("#import-hero");
    await page.waitForFunction(() => globalThis.heroHarness.importCalls === 1);
    assert.equal(await page.evaluate(() => globalThis.heroHarness.chooseSheetCalls), 0);
    const expectedHeroRequest = {
      name: "zhao_yun",
      kind: "body",
      base_key: "hero/zhao_yun",
      canvas: [32, 32],
      states: [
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
      ],
    };
    assert.deepEqual(
      await page.evaluate(() => globalThis.heroHarness.requests),
      [expectedHeroRequest],
    );
    await page.waitForTimeout(30);
    assert.deepEqual(
      await page.evaluate(() => globalThis.FrameTunerApp.getSnapshot()),
      oldHeroSnapshot,
    );
    assert.equal(await page.title(), oldHeroTitle);
    assert.equal(
      await page.evaluate(() => globalThis.heroHarness.setDirtyCalls),
      dirtyCallsBeforeHero,
    );
    assert.equal(await page.evaluate(() => globalThis.heroHarness.replaceCalls), 0);
    assert.equal(
      await page.locator('[data-import-result="hero"]').textContent(),
      "一键导入整角色失败；当前工程未改变：整角色导入结果不完整",
    );
    assert.equal(
      await page.locator('[data-import-result="hero"]').getAttribute("data-tone"),
      "failed",
    );
    assert.equal(
      await page.locator('[data-import-result="hero"]').getAttribute("role"),
      "alert",
    );
    await page.evaluate(() => { globalThis.heroHarness.invalidResult = false; });
    assert.equal(await page.locator("#import-hero").evaluate((button) => {
      button.click();
      return document.querySelector('[data-import-result="hero"]').hidden;
    }), true);
    await page.waitForFunction(() => globalThis.heroHarness.replaceCalls === 1);
    await page.waitForTimeout(30);
    assert.deepEqual(
      await page.evaluate(() => globalThis.FrameTunerApp.getSnapshot()),
      oldHeroSnapshot,
    );
    assert.equal(await page.title(), oldHeroTitle);
    assert.equal(
      await page.evaluate(() => globalThis.heroHarness.setDirtyCalls),
      dirtyCallsBeforeHero,
    );
    assert.equal(
      await page.locator('[data-import-result="hero"]').textContent(),
      "一键导入整角色失败；当前工程未改变：replace rejected",
    );
    await page.evaluate(() => { globalThis.heroHarness.failReplace = false; });
    await page.click("#import-hero");
    await page.waitForFunction(() => globalThis.heroHarness.replaceCalls === 2);
    assert.deepEqual(
      await page.evaluate(() => globalThis.heroHarness.requests),
      [expectedHeroRequest, expectedHeroRequest, expectedHeroRequest],
    );
    const heroImported = await page.evaluate(() => globalThis.FrameTunerApp.getSnapshot());
    assert.equal(heroImported.document.base_key, "hero/zhao_yun");
    assert.deepEqual(
      heroImported.document.states.idle.columns.map((column) => column.asset_id),
      ["duplicate-body", "duplicate-body"],
    );
    assert.equal(heroImported.dirty, true);
    assert.match(await page.title(), /zhao_yun\*$/);
    assert.equal(
      await page.evaluate(() => globalThis.heroHarness.setDirtyCalls),
      dirtyCallsBeforeHero,
    );
    assert.equal(
      await page.locator('[data-import-result="hero"]').getAttribute("data-tone"),
      "success",
    );
    assert.equal(await page.locator('[data-import-result="hero"]').getAttribute("role"), null);

    await page.evaluate(async (document) => {
      globalThis.FrameTunerApp.destroy();
      const clone = (value) => JSON.parse(JSON.stringify(value));
      const api = {
        bootstrap: async () => ({
          productConfigured: true,
          heroNames: [],
          recovery: {found: false},
          document: clone(document),
        }),
        onProgress: () => () => {},
      };
      await globalThis.FrameTunerApp.start({api});
    }, fixture);
    assert.deepEqual(
      await page.locator("#hero-name option").allTextContents(),
      ["未发现角色目录"],
    );
    assert.equal(await page.locator("#hero-name").isDisabled(), true);
    assert.equal(await page.locator("#import-hero").isDisabled(), true);
    assert.equal(await page.locator("#refresh-heroes").isDisabled(), false);

    await page.evaluate(async (document) => {
      globalThis.FrameTunerApp.destroy();
      const clone = (value) => JSON.parse(JSON.stringify(value));
      globalThis.cancelRefreshHarness = {listCalls: 0};
      const api = {
        bootstrap: async () => ({
          productConfigured: true,
          heroNames: ["cao_cao"],
          recovery: {found: false},
          document: clone(document),
        }),
        listHeroes: async () => {
          globalThis.cancelRefreshHarness.listCalls += 1;
          return {canceled: true, names: []};
        },
        onProgress: () => () => {},
      };
      await globalThis.FrameTunerApp.start({api});
    }, fixture);
    const beforeCanceledHeroRefresh = await page.evaluate(() => globalThis.FrameTunerApp.getSnapshot());
    const titleBeforeCanceledHeroRefresh = await page.title();
    await expandImportCard(page, "hero");
    await page.click("#refresh-heroes");
    await page.waitForFunction(() => globalThis.cancelRefreshHarness.listCalls === 1);
    assert.deepEqual(
      await page.locator("#hero-name option").allTextContents(),
      ["未发现角色目录"],
    );
    assert.equal(await page.locator("#import-hero").isDisabled(), true);
    assert.equal(await page.locator("#refresh-heroes").isDisabled(), false);
    assert.equal(await page.locator("#status-message").textContent(), "");
    assert.equal(
      await page.locator('[data-import-result="hero"]').textContent(),
      "未选择 Product 目录",
    );
    assert.equal(
      await page.locator('[data-import-result="hero"]').getAttribute("data-tone"),
      "canceled",
    );
    assert.equal(await page.locator('[data-import-result="hero"]').getAttribute("role"), null);
    assert.deepEqual(
      await page.evaluate(() => globalThis.FrameTunerApp.getSnapshot()),
      beforeCanceledHeroRefresh,
    );
    assert.equal(await page.title(), titleBeforeCanceledHeroRefresh);

    await page.evaluate(async (document) => {
      globalThis.FrameTunerApp.destroy();
      const clone = (value) => JSON.parse(JSON.stringify(value));
      const bootstrapDocument = clone(document);
      bootstrapDocument.states.attack.loop = true;
      let rejectImport;
      const pendingImport = new Promise((resolve, reject) => {
        void resolve;
        rejectImport = reject;
      });
      globalThis.busyImportHarness = {
        cancelCalls: [],
        chooseSheetCalls: 0,
        chooseVideoCalls: 0,
        openProjectCalls: 0,
        replaceProjectCalls: 0,
        saveCalls: 0,
        progressListener: null,
        emitProgress(value) {
          this.progressListener(value);
        },
        settleCanceledImport() {
          rejectImport(new Error(
            "Error invoking remote method 'import:hero': JOB_CANCELED",
          ));
        },
      };
      const api = {
        bootstrap: async () => ({
          productConfigured: true,
          heroNames: ["cao_cao"],
          recovery: {found: false},
          document: bootstrapDocument,
        }),
        chooseSheet: async () => {
          globalThis.busyImportHarness.chooseSheetCalls += 1;
          return {canceled: true};
        },
        chooseVideo: async () => {
          globalThis.busyImportHarness.chooseVideoCalls += 1;
          return {canceled: true};
        },
        importHero: async () => pendingImport,
        openProject: async () => {
          globalThis.busyImportHarness.openProjectCalls += 1;
          return {canceled: true};
        },
        cancelJob: async (jobId) => {
          globalThis.busyImportHarness.cancelCalls.push(jobId);
          return {accepted: true, status: "canceling"};
        },
        readAsset: async () => ({preview: ""}),
        setDirty: async (candidate) => ({document: clone(candidate)}),
        replaceProject: async ({document: candidate}) => {
          globalThis.busyImportHarness.replaceProjectCalls += 1;
          return {document: clone(candidate)};
        },
        saveProject: async () => {
          globalThis.busyImportHarness.saveCalls += 1;
          return {canceled: true};
        },
        exportMain: async () => ({}),
        exportVfx: async () => ({}),
        onProgress: (listener) => {
          globalThis.busyImportHarness.progressListener = listener;
          return () => {
            globalThis.busyImportHarness.progressListener = null;
          };
        },
      };
      await globalThis.FrameTunerApp.start({api});
    }, fixture);
    await page.locator('[data-row="body"] [data-column-id="column-a"]').click();
    await page.waitForFunction(() => (
      globalThis.FrameTunerApp.getSnapshot().selection[0]?.columnId === "column-a"
    ));
    const beforeBusyImport = await page.evaluate(() => globalThis.FrameTunerApp.getSnapshot());
    const titleBeforeBusyImport = await page.title();

    await expandImportCard(page, "hero");
    await page.click("#import-hero");
    await page.evaluate(() => new Promise((resolve) => {
      requestAnimationFrame(() => resolve());
    }));
    assert.equal(
      await page.locator('#import-panel-hero [data-import-form="hero"]').isHidden(),
      true,
    );
    assert.equal(await page.locator("#job-progress").isVisible(), true);
    assert.equal(await page.locator("#header-job-progress").isVisible(), false);
    for (const selector of [
      "#import-toggle-sheet",
      "#import-toggle-hero",
      "#import-toggle-video",
      "#import-toggle-open",
    ]) {
      assert.equal(await page.locator(selector).isDisabled(), true, selector);
    }
    for (const selector of [
      "#import-sheet",
      "#import-hero",
      "#import-video",
      "#open-project",
      "#refresh-heroes",
      "#save-animation",
      "#export-animation",
      "#export-vfx",
    ]) {
      assert.equal(await page.locator(selector).isDisabled(), true, selector);
    }
    await page.keyboard.press("Control+s");
    assert.equal(await page.evaluate(() => globalThis.busyImportHarness.saveCalls), 0);
    assert.equal(await page.locator("#job-progress").isVisible(), true);
    assert.equal(await page.locator("#header-job-progress").isVisible(), false);
    assert.equal(await page.locator('[data-import-result="hero"]').isHidden(), true);
    assert.equal(await page.locator("#error-message").textContent(), "");

    await page.click("#play-toggle");
    assert.equal(await page.locator("#play-toggle").textContent(), "暂停");
    await page.click("#play-toggle");
    await page.locator("#pixels-per-second").evaluate((input) => {
      input.value = "1600";
      input.dispatchEvent(new Event("input", {bubbles: true}));
    });
    assert.equal(await page.locator("#pixels-per-second-value").textContent(), "1600 px/s");
    const busyScrollLeft = await page.locator("#timeline-scroll").evaluate((scroll) => {
      scroll.scrollLeft = 80;
      return scroll.scrollLeft;
    });
    assert.ok(busyScrollLeft > 0);
    await page.locator('[data-row="body"] [data-column-id="column-b"]').click();
    assert.deepEqual(
      await page.evaluate(() => globalThis.FrameTunerApp.getSnapshot().selection),
      [{kind: "body", columnId: "column-b"}],
    );
    await page.locator('[data-row="body"] [data-column-id="column-a"]').click();
    assert.deepEqual(
      await page.evaluate(() => globalThis.FrameTunerApp.getSnapshot().selection),
      [{kind: "body", columnId: "column-a"}],
    );

    const percentages = [];
    for (const progress of [
      {jobId: "job-hero-1", phase: "starting", current: 0, total: 1, message: ""},
      {jobId: "job-hero-1", phase: "measuring", current: 1, total: 13, message: "idle"},
      {
        jobId: "job-hero-1",
        phase: "measuring",
        current: 5,
        total: 13,
        message: "idle_down",
      },
    ]) {
      await page.evaluate((value) => {
        globalThis.busyImportHarness.emitProgress(value);
      }, progress);
      percentages.push(Number.parseInt(
        await page.locator("#job-progress-percent").textContent(),
        10,
      ));
    }
    assert.deepEqual(percentages, [0, 5, 27]);
    assert.deepEqual(percentages, [...percentages].sort((left, right) => left - right));
    assert.equal(await page.locator("#cancel-job").isDisabled(), false);
    assert.match(
      await page.locator("#job-progress-label").textContent(),
      /一键导入整角色 · 预处理动作图/,
    );
    assert.match(
      await page.locator("#job-progress-detail").textContent(),
      /5\/13 · idle_down/,
    );

    await page.click("#cancel-job");
    await page.waitForFunction(() => globalThis.busyImportHarness.cancelCalls.length === 1);
    assert.deepEqual(
      await page.evaluate(() => globalThis.busyImportHarness.cancelCalls),
      ["job-hero-1"],
    );
    assert.match(await page.locator("#cancel-job").textContent(), /正在取消/);
    await page.evaluate(() => {
      globalThis.busyImportHarness.emitProgress({
        jobId: "job-hero-1",
        phase: "measuring",
        current: 6,
        total: 13,
        message: "walk",
      });
    });
    assert.equal(await page.locator("#cancel-job").isDisabled(), true);
    assert.match(await page.locator("#cancel-job").textContent(), /正在取消/);
    assert.equal(await page.locator("#import-sheet").isDisabled(), true);
    assert.equal(await page.locator("#save-animation").isDisabled(), true);
    await page.waitForTimeout(30);
    assert.equal(await page.locator("#job-progress").isVisible(), true);

    await page.evaluate(() => globalThis.busyImportHarness.settleCanceledImport());
    await page.waitForFunction(() => document.querySelector("#job-progress").hidden);
    assert.equal(
      await page.locator('#import-panel-hero [data-import-form="hero"]').isVisible(),
      true,
    );
    assert.equal(await page.locator("#import-panel-hero").isVisible(), true);
    assert.equal(
      await page.locator('[data-import-result="hero"]').getAttribute("data-tone"),
      "canceled",
    );
    assert.equal(await page.locator("#hero-name").inputValue(), "cao_cao");
    assert.equal(await page.locator("#status-message").textContent(), "");
    assert.deepEqual(
      await page.evaluate(() => globalThis.FrameTunerApp.getSnapshot()),
      beforeBusyImport,
    );
    assert.equal(await page.title(), titleBeforeBusyImport);
    assert.equal(await page.evaluate(
      () => globalThis.busyImportHarness.replaceProjectCalls,
    ), 0);
    for (const selector of [
      "#import-sheet",
      "#import-hero",
      "#import-video",
      "#open-project",
      "#refresh-heroes",
      "#save-animation",
      "#export-animation",
      "#export-vfx",
    ]) {
      assert.equal(await page.locator(selector).isDisabled(), false, selector);
    }

    await expandImportCard(page, "sheet");
    await page.click("#import-sheet");
    await page.waitForFunction(() => globalThis.busyImportHarness.chooseSheetCalls === 1);
    await page.waitForFunction(() => !document.querySelector("#import-video").disabled);
    await expandImportCard(page, "video");
    await page.click("#import-video");
    await page.waitForFunction(() => globalThis.busyImportHarness.chooseVideoCalls === 1);
    await page.waitForFunction(() => !document.querySelector("#open-project").disabled);
    await expandImportCard(page, "open");
    await page.click("#open-project");
    await page.waitForFunction(() => globalThis.busyImportHarness.openProjectCalls === 1);
    await page.waitForFunction(() => (
      document.querySelector("#job-progress").hidden
      && !document.querySelector("#open-project").disabled
    ));

    await page.evaluate(async (document) => {
      globalThis.FrameTunerApp.destroy();
      const clone = (value) => JSON.parse(JSON.stringify(value));
      const states = [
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
      ];
      const items = [];
      const assetPatch = {};
      let ordinal = 1;
      states.forEach((stateName) => {
        for (let frameIndex = 0; frameIndex < 16; frameIndex += 1) {
          const digest = ordinal.toString(16).padStart(64, "0");
          const assetId = `hero-${stateName}-${frameIndex}`;
          const metadata = {
            entry: `assets/${digest}.png`,
            sha256: digest,
            width: 32,
            height: 32,
            kind: "body",
            source_state: stateName,
            source_index: frameIndex,
          };
          assetPatch[assetId] = metadata;
          items.push({
            assetId,
            width: 32,
            height: 32,
            source_state: stateName,
            source_index: frameIndex,
            preview: "",
          });
          ordinal += 1;
        }
      });
      let resolveWorker;
      let resolveReplace;
      let replaceCandidate = null;
      const workerResult = new Promise((resolve) => {
        resolveWorker = resolve;
      });
      const replaceResult = new Promise((resolve) => {
        resolveReplace = resolve;
      });
      globalThis.heroCommitHarness = {
        cancelCalls: [],
        importCalls: 0,
        progressListener: null,
        replaceCalls: 0,
        emitProgress(value) {
          this.progressListener(value);
        },
        finishWorker() {
          resolveWorker({
            items,
            assetPatch,
            importToken: "d".repeat(64),
            canvas: [32, 32],
            stateCanvasExt: Object.fromEntries(
              states.map((stateName) => [stateName, [0, 0, 0]]),
            ),
          });
        },
        finishReplace() {
          resolveReplace({document: clone(replaceCandidate)});
        },
      };
      const api = {
        bootstrap: async () => ({
          productConfigured: true,
          heroNames: ["cao_cao"],
          recovery: {found: false},
          document: clone(document),
        }),
        importHero: async () => {
          globalThis.heroCommitHarness.importCalls += 1;
          return workerResult;
        },
        replaceProject: async ({document: candidate}) => {
          globalThis.heroCommitHarness.replaceCalls += 1;
          replaceCandidate = clone(candidate);
          return replaceResult;
        },
        cancelJob: async (jobId) => {
          globalThis.heroCommitHarness.cancelCalls.push(jobId);
          return {accepted: true, status: "canceling"};
        },
        readAsset: async () => ({preview: ""}),
        onProgress: (listener) => {
          globalThis.heroCommitHarness.progressListener = listener;
          return () => {
            globalThis.heroCommitHarness.progressListener = null;
          };
        },
      };
      await globalThis.FrameTunerApp.start({api});
    }, fixture);
    await expandImportCard(page, "hero");
    await page.click("#import-hero");
    await page.waitForFunction(() => globalThis.heroCommitHarness.importCalls === 1);
    await page.evaluate(() => {
      globalThis.heroCommitHarness.emitProgress({
        jobId: "job-hero-commit",
        phase: "importing",
        current: 11,
        total: 11,
        message: "die_left",
      });
    });
    assert.equal(await page.locator("#cancel-job").isDisabled(), false);
    await page.evaluate(() => globalThis.heroCommitHarness.finishWorker());
    await page.waitForFunction(() => globalThis.heroCommitHarness.replaceCalls === 1);
    assert.equal(await page.locator("#cancel-job").isDisabled(), true);
    assert.match(await page.locator("#cancel-job").textContent(), /正在应用结果/);
    assert.match(await page.locator("#job-progress-detail").textContent(), /正在应用结果/);
    await page.locator("#cancel-job").evaluate((button) => {
      button.dispatchEvent(new MouseEvent("click", {bubbles: true}));
    });
    assert.deepEqual(
      await page.evaluate(() => globalThis.heroCommitHarness.cancelCalls),
      [],
    );
    await page.evaluate(() => globalThis.heroCommitHarness.finishReplace());
    await page.waitForFunction(() => document.querySelector("#job-progress").hidden);
    assert.equal(
      await page.locator('[data-import-result="hero"]').textContent(),
      "整角色导入完成：cao_cao · 11 状态 / 176 帧",
    );
    const committedHero = await page.evaluate(() => globalThis.FrameTunerApp.getSnapshot());
    assert.equal(await page.locator("#canvas-mode-badge").textContent(), "32×32 逻辑画布");
    assert.equal(Object.keys(committedHero.document.states).length, 11);
    assert.equal(
      Object.values(committedHero.document.states)
        .reduce((sum, state) => sum + state.columns.length, 0),
      176,
    );
    const stateDefaults = {
      idle_down: [true, 0.08],
      combat_idle: [true, 0.08],
      combat_idle_left: [true, 0.08],
      walk: [true, 0.05],
      walk_left: [true, 0.05],
      walk_up: [true, 0.05],
      walk_down: [true, 0.05],
      attack: [false, 0.04],
      attack_left: [false, 0.04],
      die: [false, 0.06],
      die_left: [false, 0.06],
    };
    Object.entries(stateDefaults).forEach(([stateName, [loop, duration]]) => {
      assert.equal(committedHero.document.states[stateName].loop, loop, stateName);
      assert.deepEqual(
        committedHero.document.states[stateName].columns.map((column) => column.duration),
        Array(16).fill(duration),
        stateName,
      );
    });
    assert.equal(committedHero.dirty, true);

    await page.evaluate(async (document) => {
      globalThis.FrameTunerApp.destroy();
      const clone = (value) => JSON.parse(JSON.stringify(value));
      const digest = "f".repeat(64);
      const item = {
        assetId: "sheet-commit-asset",
        width: 64,
        height: 64,
        source_state: "attack",
        source_index: 2,
        preview: "",
      };
      const assetPatch = {
        "sheet-commit-asset": {
          entry: `assets/${digest}.png`,
          sha256: digest,
          width: 64,
          height: 64,
          kind: "body",
          source_state: "attack",
          source_index: 2,
        },
      };
      let resolveWorker;
      let resolveSetDirty;
      let dirtyCandidate = null;
      const workerResult = new Promise((resolve) => {
        resolveWorker = resolve;
      });
      const setDirtyResult = new Promise((resolve) => {
        resolveSetDirty = resolve;
      });
      globalThis.sheetCommitHarness = {
        cancelCalls: [],
        importCalls: 0,
        progressListener: null,
        setDirtyCalls: 0,
        emitProgress(value) {
          this.progressListener(value);
        },
        finishWorker() {
          resolveWorker({items: [item], assetPatch});
        },
        finishSetDirty() {
          resolveSetDirty({document: clone(dirtyCandidate)});
        },
      };
      const api = {
        bootstrap: async () => ({
          productConfigured: true,
          heroNames: ["cao_cao"],
          recovery: {found: false},
          document: clone(document),
        }),
        chooseSheet: async () => ({selectionId: "sheet-commit-choice"}),
        importSheet: async () => {
          globalThis.sheetCommitHarness.importCalls += 1;
          return workerResult;
        },
        setDirty: async (candidate) => {
          globalThis.sheetCommitHarness.setDirtyCalls += 1;
          dirtyCandidate = clone(candidate);
          return setDirtyResult;
        },
        cancelJob: async (jobId) => {
          globalThis.sheetCommitHarness.cancelCalls.push(jobId);
          return {accepted: true, status: "canceling"};
        },
        readAsset: async () => ({preview: ""}),
        onProgress: (listener) => {
          globalThis.sheetCommitHarness.progressListener = listener;
          return () => {
            globalThis.sheetCommitHarness.progressListener = null;
          };
        },
      };
      await globalThis.FrameTunerApp.start({api});
    }, fixture);
    await expandImportCard(page, "sheet");
    await page.click("#import-sheet");
    await page.waitForFunction(() => globalThis.sheetCommitHarness.importCalls === 1);
    await page.evaluate(() => {
      globalThis.sheetCommitHarness.emitProgress({
        jobId: "job-sheet-commit",
        phase: "slicing",
        current: 1,
        total: 2,
        message: "attack",
      });
    });
    assert.equal(await page.locator("#cancel-job").isDisabled(), false);
    await page.evaluate(() => globalThis.sheetCommitHarness.finishWorker());
    await page.waitForFunction(() => globalThis.sheetCommitHarness.setDirtyCalls === 1);
    assert.equal(await page.locator("#cancel-job").isDisabled(), true);
    assert.match(await page.locator("#cancel-job").textContent(), /正在应用结果/);
    await page.locator("#cancel-job").evaluate((button) => {
      button.dispatchEvent(new MouseEvent("click", {bubbles: true}));
    });
    assert.deepEqual(
      await page.evaluate(() => globalThis.sheetCommitHarness.cancelCalls),
      [],
    );
    await page.evaluate(() => globalThis.sheetCommitHarness.finishSetDirty());
    await page.waitForFunction(() => document.querySelector("#job-progress").hidden);
    const committedSheet = await page.evaluate(() => globalThis.FrameTunerApp.getSnapshot());
    assert.equal(Object.hasOwn(committedSheet.document.assets, "sheet-commit-asset"), true);
    assert.equal(committedSheet.dirty, true);
    assert.equal(
      await page.locator('[data-import-result="sheet"]').textContent(),
      "单图导入完成",
    );

    await page.evaluate(async (document) => {
      globalThis.FrameTunerApp.destroy();
      const clone = (value) => JSON.parse(JSON.stringify(value));
      let rejectWorker;
      const workerResult = new Promise((resolve, reject) => {
        void resolve;
        rejectWorker = reject;
      });
      globalThis.sheetCancelHarness = {
        cancelCalls: [],
        importCalls: 0,
        progressListener: null,
        setDirtyCalls: 0,
        emitProgress(value) {
          this.progressListener(value);
        },
        settleCanceledWorker() {
          rejectWorker(new Error(
            "Error invoking remote method 'import:sheet': JOB_CANCELED",
          ));
        },
      };
      const api = {
        bootstrap: async () => ({
          productConfigured: true,
          heroNames: ["cao_cao"],
          recovery: {found: false},
          document: clone(document),
        }),
        chooseSheet: async () => ({selectionId: "sheet-cancel-choice"}),
        importSheet: async () => {
          globalThis.sheetCancelHarness.importCalls += 1;
          return workerResult;
        },
        setDirty: async (candidate) => {
          globalThis.sheetCancelHarness.setDirtyCalls += 1;
          return {document: clone(candidate)};
        },
        cancelJob: async (jobId) => {
          globalThis.sheetCancelHarness.cancelCalls.push(jobId);
          return {accepted: true, status: "canceling"};
        },
        readAsset: async () => ({preview: ""}),
        onProgress: (listener) => {
          globalThis.sheetCancelHarness.progressListener = listener;
          return () => {
            globalThis.sheetCancelHarness.progressListener = null;
          };
        },
      };
      await globalThis.FrameTunerApp.start({api});
    }, fixture);
    const beforeCanceledSheet = await page.evaluate(
      () => globalThis.FrameTunerApp.getSnapshot(),
    );
    const titleBeforeCanceledSheet = await page.title();
    await expandImportCard(page, "sheet");
    await page.click("#import-sheet");
    await page.waitForFunction(() => globalThis.sheetCancelHarness.importCalls === 1);
    await page.evaluate(() => {
      globalThis.sheetCancelHarness.emitProgress({
        jobId: "job-sheet-cancel",
        phase: "slicing",
        current: 1,
        total: 2,
        message: "attack",
      });
    });
    await page.click("#cancel-job");
    await page.waitForFunction(() => globalThis.sheetCancelHarness.cancelCalls.length === 1);
    await page.evaluate(() => globalThis.sheetCancelHarness.settleCanceledWorker());
    await page.waitForFunction(() => document.querySelector("#job-progress").hidden);
    assert.equal(
      await page.evaluate(() => globalThis.sheetCancelHarness.setDirtyCalls),
      0,
    );
    assert.deepEqual(
      await page.evaluate(() => globalThis.FrameTunerApp.getSnapshot()),
      beforeCanceledSheet,
    );
    assert.equal(await page.title(), titleBeforeCanceledSheet);
    assert.equal(
      await page.locator('[data-import-result="sheet"]').textContent(),
      "已取消单图导入；当前工程未改变。",
    );

    await page.evaluate(async (document) => {
      globalThis.FrameTunerApp.destroy();
      const clone = (value) => JSON.parse(JSON.stringify(value));
      const digest = "e".repeat(64);
      const item = {
        assetId: "cancel-reject-asset",
        width: 64,
        height: 64,
        source_state: "attack",
        source_index: 1,
        preview: "",
      };
      const assetPatch = {
        "cancel-reject-asset": {
          entry: `assets/${digest}.png`,
          sha256: digest,
          width: 64,
          height: 64,
          kind: "body",
          source_state: "attack",
          source_index: 1,
        },
      };
      const workers = [];
      globalThis.cancelRejectHarness = {
        cancelCalls: [],
        importCalls: 0,
        progressListener: null,
        emitProgress(value) {
          this.progressListener(value);
        },
        completeWorker() {
          workers.shift().resolve({items: [item], assetPatch});
        },
        failWorker() {
          workers.shift().reject(new Error("worker continued failure"));
        },
      };
      const api = {
        bootstrap: async () => ({
          productConfigured: true,
          heroNames: ["cao_cao"],
          recovery: {found: false},
          document: clone(document),
        }),
        chooseSheet: async () => ({selectionId: "cancel-reject-choice"}),
        importSheet: async () => {
          globalThis.cancelRejectHarness.importCalls += 1;
          return new Promise((resolve, reject) => workers.push({resolve, reject}));
        },
        setDirty: async (candidate) => ({document: clone(candidate)}),
        cancelJob: async (jobId) => {
          globalThis.cancelRejectHarness.cancelCalls.push(jobId);
          throw new Error("cancel transport rejected");
        },
        readAsset: async () => ({preview: ""}),
        onProgress: (listener) => {
          globalThis.cancelRejectHarness.progressListener = listener;
          return () => {
            globalThis.cancelRejectHarness.progressListener = null;
          };
        },
      };
      await globalThis.FrameTunerApp.start({api});
    }, fixture);
    await expandImportCard(page, "sheet");
    await page.click("#import-sheet");
    await page.waitForFunction(() => globalThis.cancelRejectHarness.importCalls === 1);
    await page.evaluate(() => globalThis.cancelRejectHarness.emitProgress({
      jobId: "job-cancel-reject-success",
      phase: "slicing",
      current: 1,
      total: 2,
      message: "first",
    }));
    await page.click("#cancel-job");
    await page.waitForFunction(() => globalThis.cancelRejectHarness.cancelCalls.length === 1);
    await page.waitForFunction(() => (
      document.querySelector('[data-import-result="sheet"]').dataset.tone === "failed"
      && !document.querySelector("#cancel-job").disabled
    ));
    assert.equal(await page.locator("#error-message").textContent(), "");
    assert.match(
      await page.locator('[data-import-result="sheet"]').textContent(),
      /cancel transport rejected/,
    );
    assert.match(await page.locator("#job-progress-detail").textContent(), /1\/2 · first/);
    await page.evaluate(() => globalThis.cancelRejectHarness.emitProgress({
      jobId: "job-cancel-reject-success",
      phase: "slicing",
      current: 2,
      total: 2,
      message: "continued",
    }));
    assert.match(await page.locator("#job-progress-detail").textContent(), /2\/2 · continued/);
    await page.evaluate(() => globalThis.cancelRejectHarness.completeWorker());
    await page.waitForFunction(() => document.querySelector("#job-progress").hidden);
    assert.equal(
      await page.locator('[data-import-result="sheet"]').getAttribute("data-tone"),
      "success",
    );
    assert.equal(await page.locator('[data-import-result="sheet"]').getAttribute("role"), null);

    await page.click("#import-sheet");
    await page.waitForFunction(() => globalThis.cancelRejectHarness.importCalls === 2);
    await page.evaluate(() => globalThis.cancelRejectHarness.emitProgress({
      jobId: "job-cancel-reject-failure",
      phase: "slicing",
      current: 1,
      total: 2,
      message: "retry",
    }));
    await page.click("#cancel-job");
    await page.waitForFunction(() => globalThis.cancelRejectHarness.cancelCalls.length === 2);
    await page.waitForFunction(() => !document.querySelector("#cancel-job").disabled);
    await page.evaluate(() => globalThis.cancelRejectHarness.failWorker());
    await page.waitForFunction(() => document.querySelector("#job-progress").hidden);
    assert.equal(
      await page.locator('[data-import-result="sheet"]').getAttribute("data-tone"),
      "failed",
    );
    assert.equal(await page.locator('[data-import-result="sheet"]').getAttribute("role"), "alert");
    assert.match(
      await page.locator('[data-import-result="sheet"]').textContent(),
      /worker continued failure/,
    );
    assert.equal(await page.locator("#error-message").textContent(), "");

    await page.evaluate(async (document) => {
      globalThis.FrameTunerApp.destroy();
      const clone = (value) => JSON.parse(JSON.stringify(value));
      const digest = "d".repeat(64);
      const item = {
        assetId: "cancel-race-asset",
        width: 64,
        height: 64,
        source_state: "attack",
        source_index: 3,
        preview: "",
      };
      const assetPatch = {
        "cancel-race-asset": {
          entry: `assets/${digest}.png`,
          sha256: digest,
          width: 64,
          height: 64,
          kind: "body",
          source_state: "attack",
          source_index: 3,
        },
      };
      const workers = [];
      const cancellations = [];
      globalThis.cancelRaceHarness = {
        cancelCalls: [],
        importCalls: 0,
        replaceProjectCalls: 0,
        setDirtyCalls: 0,
        progressListener: null,
        emitProgress(value) {
          this.progressListener(value);
        },
        completeWorker() {
          workers.shift().resolve({items: [item], assetPatch});
        },
        failWorker() {
          workers.shift().reject(new Error("worker failed before cancel settled"));
        },
        acceptCancel() {
          cancellations.shift().resolve({accepted: true, status: "canceling"});
        },
        rejectCancel() {
          cancellations.shift().reject(new Error("cancel race rejected"));
        },
      };
      const api = {
        bootstrap: async () => ({
          productConfigured: true,
          heroNames: ["cao_cao"],
          recovery: {found: false},
          document: clone(document),
        }),
        chooseSheet: async () => ({selectionId: "cancel-race-choice"}),
        importSheet: async () => {
          globalThis.cancelRaceHarness.importCalls += 1;
          return new Promise((resolve, reject) => workers.push({resolve, reject}));
        },
        setDirty: async (candidate) => {
          globalThis.cancelRaceHarness.setDirtyCalls += 1;
          return {document: clone(candidate)};
        },
        replaceProject: async ({document: candidate}) => {
          globalThis.cancelRaceHarness.replaceProjectCalls += 1;
          return {document: clone(candidate)};
        },
        cancelJob: async (jobId) => {
          globalThis.cancelRaceHarness.cancelCalls.push(jobId);
          return new Promise((resolve, reject) => cancellations.push({resolve, reject}));
        },
        readAsset: async () => ({preview: ""}),
        onProgress: (listener) => {
          globalThis.cancelRaceHarness.progressListener = listener;
          return () => {
            globalThis.cancelRaceHarness.progressListener = null;
          };
        },
      };
      await globalThis.FrameTunerApp.start({api});
    }, fixture);
    const beforeAcceptedCancelRace = await page.evaluate(
      () => globalThis.FrameTunerApp.getSnapshot(),
    );
    const titleBeforeAcceptedCancelRace = await page.title();
    await expandImportCard(page, "sheet");
    await page.click("#import-sheet");
    await page.waitForFunction(() => globalThis.cancelRaceHarness.importCalls === 1);
    await page.evaluate(() => globalThis.cancelRaceHarness.emitProgress({
      jobId: "job-cancel-race-accepted",
      phase: "slicing",
      current: 1,
      total: 2,
      message: "candidate pending",
    }));
    await page.click("#cancel-job");
    await page.waitForFunction(() => globalThis.cancelRaceHarness.cancelCalls.length === 1);
    await page.evaluate(() => globalThis.cancelRaceHarness.completeWorker());
    assert.equal(await page.evaluate(() => globalThis.cancelRaceHarness.setDirtyCalls), 0);
    assert.equal(await page.evaluate(() => globalThis.cancelRaceHarness.replaceProjectCalls), 0);
    assert.equal(await page.locator("#job-progress").isVisible(), true);
    assert.match(await page.locator("#cancel-job").textContent(), /正在取消/);
    await page.evaluate(() => globalThis.cancelRaceHarness.acceptCancel());
    await page.waitForFunction(() => document.querySelector("#job-progress").hidden);
    assert.equal(await page.evaluate(() => globalThis.cancelRaceHarness.setDirtyCalls), 0);
    assert.equal(await page.evaluate(() => globalThis.cancelRaceHarness.replaceProjectCalls), 0);
    assert.deepEqual(
      await page.evaluate(() => globalThis.FrameTunerApp.getSnapshot()),
      beforeAcceptedCancelRace,
    );
    assert.equal(await page.title(), titleBeforeAcceptedCancelRace);
    assert.equal(
      await page.locator('[data-import-result="sheet"]').textContent(),
      "已取消单图导入；当前工程未改变。",
    );
    assert.equal(
      await page.locator('[data-import-result="sheet"]').getAttribute("data-tone"),
      "canceled",
    );
    assert.equal(await page.locator("#status-message").textContent(), "");
    assert.equal(await page.locator("#error-message").textContent(), "");

    await page.click("#import-sheet");
    await page.waitForFunction(() => globalThis.cancelRaceHarness.importCalls === 2);
    await page.evaluate(() => globalThis.cancelRaceHarness.emitProgress({
      jobId: "job-cancel-race-rejected",
      phase: "slicing",
      current: 1,
      total: 2,
      message: "candidate pending",
    }));
    await page.click("#cancel-job");
    await page.waitForFunction(() => globalThis.cancelRaceHarness.cancelCalls.length === 2);
    await page.evaluate(() => globalThis.cancelRaceHarness.completeWorker());
    assert.equal(await page.evaluate(() => globalThis.cancelRaceHarness.setDirtyCalls), 0);
    await page.evaluate(() => globalThis.cancelRaceHarness.rejectCancel());
    await page.waitForFunction(() => document.querySelector("#job-progress").hidden);
    assert.equal(await page.evaluate(() => globalThis.cancelRaceHarness.setDirtyCalls), 1);
    assert.equal(await page.evaluate(() => globalThis.cancelRaceHarness.replaceProjectCalls), 0);
    const afterRejectedCancelRace = await page.evaluate(
      () => globalThis.FrameTunerApp.getSnapshot(),
    );
    assert.equal(Object.hasOwn(afterRejectedCancelRace.document.assets, "cancel-race-asset"), true);
    assert.equal(afterRejectedCancelRace.dirty, true);
    assert.equal(
      await page.locator('[data-import-result="sheet"]').getAttribute("data-tone"),
      "success",
    );
    assert.equal(
      await page.locator('[data-import-result="sheet"]').textContent(),
      "单图导入完成",
    );
    assert.equal(await page.locator('[data-import-result="sheet"]').getAttribute("role"), null);
    assert.equal(await page.locator("#status-message").textContent(), "");
    assert.equal(await page.locator("#error-message").textContent(), "");

    const beforeAcceptedFailureRace = await page.evaluate(
      () => globalThis.FrameTunerApp.getSnapshot(),
    );
    const titleBeforeAcceptedFailureRace = await page.title();
    await page.click("#import-sheet");
    await page.waitForFunction(() => globalThis.cancelRaceHarness.importCalls === 3);
    await page.evaluate(() => globalThis.cancelRaceHarness.emitProgress({
      jobId: "job-cancel-race-worker-failure",
      phase: "slicing",
      current: 1,
      total: 2,
      message: "failure pending",
    }));
    await page.click("#cancel-job");
    await page.waitForFunction(() => globalThis.cancelRaceHarness.cancelCalls.length === 3);
    await page.evaluate(() => globalThis.cancelRaceHarness.failWorker());
    assert.equal(await page.locator("#job-progress").isVisible(), true);
    await page.evaluate(() => globalThis.cancelRaceHarness.acceptCancel());
    await page.waitForFunction(() => document.querySelector("#job-progress").hidden);
    assert.equal(await page.evaluate(() => globalThis.cancelRaceHarness.setDirtyCalls), 1);
    assert.deepEqual(
      await page.evaluate(() => globalThis.FrameTunerApp.getSnapshot()),
      beforeAcceptedFailureRace,
    );
    assert.equal(await page.title(), titleBeforeAcceptedFailureRace);
    assert.equal(
      await page.locator('[data-import-result="sheet"]').getAttribute("data-tone"),
      "canceled",
    );

    await page.evaluate(async (document) => {
      globalThis.FrameTunerApp.destroy();
      const clone = (value) => JSON.parse(JSON.stringify(value));
      let rejectFlatten;
      let resolveSave;
      let rejectExportMain;
      let resolveExportVfx;
      const flattenResult = new Promise((resolve, reject) => {
        void resolve;
        rejectFlatten = reject;
      });
      const saveResult = new Promise((resolve) => {
        resolveSave = resolve;
      });
      const exportMainResult = new Promise((resolve, reject) => {
        void resolve;
        rejectExportMain = reject;
      });
      const exportVfxResult = new Promise((resolve) => {
        resolveExportVfx = resolve;
      });
      globalThis.flattenForegroundHarness = {
        cancelCalls: [],
        exportMainCalls: 0,
        exportVfxCalls: 0,
        flattenCalls: 0,
        importHeroCalls: 0,
        saveCalls: 0,
        progressListener: null,
        emitProgress(value) {
          this.progressListener(value);
        },
        settleCanceledFlatten() {
          rejectFlatten(new Error(
            "Error invoking remote method 'frames:flatten': JOB_CANCELED",
          ));
        },
        settleSave() {
          resolveSave({
            canceled: false,
            document: clone(document),
            fileName: "header-save.hdanimproj",
            bytes: 1,
            overCommitGate: false,
          });
        },
        rejectMainExport() {
          rejectExportMain(new Error("header export failed"));
        },
        settleVfxExport() {
          resolveExportVfx({});
        },
      };
      const api = {
        bootstrap: async () => ({
          productConfigured: true,
          heroNames: ["cao_cao"],
          recovery: {found: false},
          document: clone(document),
        }),
        flattenFrames: async () => {
          globalThis.flattenForegroundHarness.flattenCalls += 1;
          return flattenResult;
        },
        saveProject: async () => {
          globalThis.flattenForegroundHarness.saveCalls += 1;
          return saveResult;
        },
        exportMain: async () => {
          globalThis.flattenForegroundHarness.exportMainCalls += 1;
          return exportMainResult;
        },
        exportVfx: async () => {
          globalThis.flattenForegroundHarness.exportVfxCalls += 1;
          return exportVfxResult;
        },
        importHero: async () => {
          globalThis.flattenForegroundHarness.importHeroCalls += 1;
          return new Promise(() => {});
        },
        cancelJob: async (jobId) => {
          globalThis.flattenForegroundHarness.cancelCalls.push(jobId);
          return {accepted: true, status: "canceling"};
        },
        readAsset: async () => ({preview: ""}),
        onProgress: (listener) => {
          globalThis.flattenForegroundHarness.progressListener = listener;
          return () => {
            globalThis.flattenForegroundHarness.progressListener = null;
          };
        },
      };
      await globalThis.FrameTunerApp.start({api});
    }, fixture);
    const beforeFlattenForeground = await page.evaluate(
      () => globalThis.FrameTunerApp.getSnapshot(),
    );
    const titleBeforeFlattenForeground = await page.title();
    await page.locator("#advanced-actions").evaluate((details) => {
      details.open = true;
    });
    await page.click("#flatten-frames");
    await page.waitForFunction(() => globalThis.flattenForegroundHarness.flattenCalls === 1);
    assert.equal(await page.locator("#header-job-progress").isVisible(), true);
    assert.equal(await page.locator("#job-progress").isVisible(), false);
    assert.equal(await page.locator(".message-stack").isVisible(), false);
    assert.equal(await page.locator("#import-hero").isDisabled(), true);
    await page.locator("#import-hero").evaluate((button) => button.click());
    assert.equal(
      await page.evaluate(() => globalThis.flattenForegroundHarness.importHeroCalls),
      0,
    );
    await page.evaluate(() => {
      globalThis.flattenForegroundHarness.emitProgress({
        jobId: "job-flatten-current",
        phase: "flattening",
        current: 1,
        total: 2,
        message: "attack_baked",
      });
    });
    assert.match(
      await page.locator("#header-job-label").textContent(),
      /烘焙派生帧/,
    );
    assert.doesNotMatch(
      await page.locator("#header-job-label").textContent(),
      /一键导入整角色/,
    );
    assert.equal(await page.locator("#header-job-percent").textContent(), "50%");
    assert.equal(await page.locator("#header-cancel-job").isVisible(), true);
    assert.equal(await page.locator("#header-cancel-job").isDisabled(), false);
    await page.keyboard.press("Control+s");
    assert.equal(await page.evaluate(() => globalThis.flattenForegroundHarness.saveCalls), 0);
    assert.equal(await page.locator("#header-job-progress").isVisible(), true);
    assert.match(await page.locator("#header-job-label").textContent(), /烘焙派生帧/);
    assert.equal(await page.locator("#job-progress").isVisible(), false);
    assert.equal(await page.locator("[data-import-result]:visible").count(), 0);
    assert.equal(await page.locator("#error-message").textContent(), "");
    await page.click("#header-cancel-job");
    await page.waitForFunction(
      () => globalThis.flattenForegroundHarness.cancelCalls.length === 1,
    );
    assert.deepEqual(
      await page.evaluate(() => globalThis.flattenForegroundHarness.cancelCalls),
      ["job-flatten-current"],
    );
    await page.evaluate(() => globalThis.flattenForegroundHarness.settleCanceledFlatten());
    await page.waitForFunction(() => document.querySelector("#header-job-progress").hidden);
    assert.equal(await page.locator(".message-stack").isVisible(), true);
    assert.equal(
      await page.locator("#status-message").textContent(),
      "已取消烘焙派生帧；当前工程未改变。",
    );
    assert.deepEqual(
      await page.evaluate(() => globalThis.FrameTunerApp.getSnapshot()),
      beforeFlattenForeground,
    );
    assert.equal(await page.title(), titleBeforeFlattenForeground);
    assert.equal(await page.locator("[data-import-result]:visible").count(), 0);

    const importResultsBeforeSave = await page.evaluate(() => (
      [...document.querySelectorAll("[data-import-result]")].map((result) => ({
        hidden: result.hidden,
        tone: result.dataset.tone || "",
        text: result.textContent,
      }))
    ));
    await page.click("#save-animation");
    await page.waitForFunction(() => globalThis.flattenForegroundHarness.saveCalls === 1);
    assert.equal(await page.locator("#header-job-progress").isVisible(), true);
    assert.equal(await page.locator("#header-cancel-job").isVisible(), false);
    await expandImportCard(page, "sheet");
    await page.fill("#sheet-state", "idle");
    await expandImportCard(page, "video");
    await page.fill("#video-state", "walk");
    for (const selector of [
      "#import-sheet",
      "#import-hero",
      "#import-video",
      "#open-project",
      "#refresh-heroes",
    ]) {
      assert.equal(await page.locator(selector).isDisabled(), true, selector);
    }
    assert.deepEqual(
      await page.evaluate(() => (
        [...document.querySelectorAll("[data-import-result]")].map((result) => ({
          hidden: result.hidden,
          tone: result.dataset.tone || "",
          text: result.textContent,
        }))
      )),
      importResultsBeforeSave,
    );
    await page.evaluate(() => globalThis.flattenForegroundHarness.settleSave());
    await page.waitForFunction(() => document.querySelector("#header-job-progress").hidden);
    assert.match(await page.locator("#status-message").textContent(), /已保存/);
    await page.keyboard.press("Control+s");
    await page.waitForFunction(() => globalThis.flattenForegroundHarness.saveCalls === 2);
    await page.waitForFunction(() => document.querySelector("#header-job-progress").hidden);
    assert.match(await page.locator("#status-message").textContent(), /已保存/);

    await page.click("#export-animation");
    await page.waitForFunction(() => globalThis.flattenForegroundHarness.exportMainCalls === 1);
    assert.equal(await page.locator("#header-job-progress").isVisible(), true);
    await page.evaluate(() => globalThis.flattenForegroundHarness.rejectMainExport());
    await page.waitForFunction(() => document.querySelector("#header-job-progress").hidden);
    assert.match(await page.locator("#error-message").textContent(), /header export failed/);

    await page.check('[data-export-row="row-vfx"]');
    await page.click("#export-vfx");
    await page.waitForFunction(() => globalThis.flattenForegroundHarness.exportVfxCalls === 1);
    assert.equal(await page.locator("#header-job-progress").isVisible(), true);
    assert.equal(await page.locator("#job-progress").isVisible(), false);
    await page.evaluate(() => globalThis.flattenForegroundHarness.settleVfxExport());
    await page.waitForFunction(() => document.querySelector("#header-job-progress").hidden);
    assert.match(await page.locator("#status-message").textContent(), /特效包导出完成/);

    await page.evaluate(async (document) => {
      globalThis.FrameTunerApp.destroy();
      const clone = (value) => JSON.parse(JSON.stringify(value));
      const playback = clone(document);
      playback.canvas = [32, 32];
      Object.values(playback.assets).forEach((metadata) => {
        metadata.width = 32;
        metadata.height = 32;
      });
      playback.states = {
        attack: {
          loop: true,
          hide_hp: false,
          canvas_ext: [0, 0, 0],
          vfx_overlay_order: "above",
          columns: [
            {
              id: "column-a",
              asset_id: "asset-body-a",
              duration: 0.1,
              transform: {
                x: 0,
                y: 0,
                scale_x: 1,
                scale_y: 1,
                opacity: 1,
              },
            },
            {
              id: "column-b",
              asset_id: "asset-body-b",
              duration: 0.1,
              transform: {
                x: 0,
                y: 0,
                scale_x: 1,
                scale_y: 1,
                opacity: 1,
              },
            },
          ],
          events: [],
          effect_rows: [{
            id: "row-embedded",
            name: "地面刀光",
            output: "embedded",
            embedded_order: "below",
            vfx_id: "",
            stamps: [{
              id: "stamp-b",
              column_id: "column-b",
              asset_id: "asset-effect-a",
              transform: {
                x: 0,
                y: 0,
                scale_x: 1,
                scale_y: 1,
                opacity: 1,
              },
            }],
          }],
        },
      };
      const makePreview = (color) => {
        const canvas = globalThis.document.createElement("canvas");
        canvas.width = 32;
        canvas.height = 32;
        const context = canvas.getContext("2d");
        context.fillStyle = color;
        context.fillRect(0, 0, canvas.width, canvas.height);
        return canvas.toDataURL("image/png");
      };
      const previews = {
        "asset-body-a": makePreview("#ff0000"),
        "asset-body-b": makePreview("#00ff00"),
        "asset-effect-a": makePreview("#0000ff"),
      };
      globalThis.previewInteractionHarness = {
        dirtyCalls: 0,
        accepted: clone(playback),
      };
      const api = {
        bootstrap: async () => ({
          productConfigured: true,
          recovery: {found: false},
          document: clone(playback),
        }),
        readAsset: async (assetId) => ({
          assetId,
          width: 32,
          height: 32,
          preview: previews[assetId] || "",
        }),
        setDirty: async (candidate) => {
          globalThis.previewInteractionHarness.dirtyCalls += 1;
          globalThis.previewInteractionHarness.accepted = clone(candidate);
          return {document: clone(candidate)};
        },
        saveProject: async () => ({canceled: true}),
        openProject: async () => ({canceled: true}),
        exportMain: async () => ({}),
        exportVfx: async () => ({}),
        flattenFrames: async () => ({items: [], assetPatch: {}}),
        onProgress: () => () => {},
      };
      await globalThis.FrameTunerApp.start({api});
    }, fixture);
    await page.waitForFunction(() => {
      const canvas = document.querySelector("#preview-canvas");
      return canvas.getContext("2d").getImageData(16, 16, 1, 1).data[3] > 0;
    });
    await page.click("#play-toggle");
    const playbackSamples = await page.evaluate(() => new Promise((resolve) => {
      const samples = [];
      const capture = () => {
        const canvas = document.querySelector("#preview-canvas");
        samples.push([
          ...canvas.getContext("2d").getImageData(16, 16, 1, 1).data,
        ]);
        if (samples.length >= 36) {
          resolve(samples);
          return;
        }
        requestAnimationFrame(capture);
      };
      requestAnimationFrame(capture);
    }));
    assert.equal(
      playbackSamples.every((sample) => sample[3] > 0),
      true,
      `playback cleared visible frames: ${JSON.stringify(playbackSamples)}`,
    );
    assert.equal(
      playbackSamples.some((sample) => sample[0] > sample[1])
        && playbackSamples.some((sample) => sample[1] > sample[0]),
      true,
      `playback did not display both body frames: ${JSON.stringify(playbackSamples)}`,
    );
    await page.click("#play-toggle");

    await page.click("#play-toggle");
    await page.locator('[data-row="body"] [data-column-id="column-b"]').click();
    assert.equal(await page.locator("#play-toggle").textContent(), "播放");
    await page.waitForFunction(() => {
      const canvas = document.querySelector("#preview-canvas");
      const pixel = canvas.getContext("2d").getImageData(16, 16, 1, 1).data;
      return pixel[1] > pixel[0] && pixel[3] > 0;
    });
    const focusedPlayhead = await page.locator(".playhead").evaluate(
      (node) => Number.parseFloat(node.style.getPropertyValue("--playhead-x")),
    );
    const focusedPixelsPerSecond = Number(await page.locator("#pixels-per-second").inputValue());
    assert.equal(focusedPlayhead, focusedPixelsPerSecond * 0.1);
    await page.locator('[data-row-id="row-embedded"] [data-column-id="column-b"]').click();
    await page.waitForFunction(() => {
      const canvas = document.querySelector("#preview-canvas");
      const pixel = canvas.getContext("2d").getImageData(16, 16, 1, 1).data;
      return pixel[1] > pixel[0] && pixel[3] > 0;
    });

    await page.locator('[data-row="body"] [data-column-id="column-a"]').click();
    const previewBox = await page.locator("#preview-canvas").boundingBox();
    const previewClientSize = await page.locator("#preview-canvas").evaluate((canvas) => ({
      width: canvas.clientWidth,
      height: canvas.clientHeight,
    }));
    const previewCenter = {
      x: previewBox.x + previewBox.width / 2,
      y: previewBox.y + previewBox.height / 2,
    };
    assert.equal(previewClientSize.width, previewClientSize.height);
    assert.equal(previewClientSize.width >= 300, true);
    const dragTwoPixels = previewClientSize.width * 2 / 32;
    const dragThreePixels = previewClientSize.height * 3 / 32;
    await page.mouse.move(previewCenter.x, previewCenter.y);
    await page.mouse.down();
    await page.mouse.move(
      previewCenter.x + dragTwoPixels,
      previewCenter.y - dragThreePixels,
    );
    assert.equal(await page.locator("#preview-offset").textContent(), "水平位置 2 · 垂直位置 3");
    assert.equal(await page.locator("#preview-offset").isVisible(), true);
    await page.mouse.up();
    await page.waitForFunction(
      () => globalThis.previewInteractionHarness.dirtyCalls === 1,
    );
    let previewSnapshot = await page.evaluate(
      () => globalThis.FrameTunerApp.getSnapshot(),
    );
    assert.deepEqual(
      previewSnapshot.document.states.attack.columns[0].transform,
      {x: 2, y: 3, scale_x: 1, scale_y: 1, opacity: 1},
    );
    assert.deepEqual(
      previewSnapshot.document.states.attack.columns[1].transform,
      {x: 0, y: 0, scale_x: 1, scale_y: 1, opacity: 1},
    );
    assert.equal(await page.locator("#prop-x").inputValue(), "2");
    assert.equal(await page.locator("#prop-y").inputValue(), "3");
    assert.equal(await page.locator("#preview-offset").isHidden(), true);
    assert.equal((await page.title()).endsWith("*"), true);

    await page.mouse.move(previewCenter.x, previewCenter.y);
    await page.mouse.down();
    await page.mouse.move(
      previewCenter.x + dragTwoPixels,
      previewCenter.y - previewClientSize.height / 32,
    );
    await page.keyboard.press("Escape");
    await page.mouse.up();
    previewSnapshot = await page.evaluate(() => globalThis.FrameTunerApp.getSnapshot());
    assert.equal(
      await page.evaluate(() => globalThis.previewInteractionHarness.dirtyCalls),
      1,
    );
    assert.equal(previewSnapshot.document.states.attack.columns[0].transform.x, 2);
    assert.equal(previewSnapshot.document.states.attack.columns[0].transform.y, 3);

    await page.locator('[data-row="body"] [data-column-id="column-b"]').click({
      modifiers: ["Control"],
    });
    assert.equal(
      (await page.evaluate(() => globalThis.FrameTunerApp.getSnapshot().selection)).length,
      2,
    );
    await page.mouse.move(previewCenter.x, previewCenter.y);
    await page.mouse.down();
    await page.mouse.move(previewCenter.x + 40, previewCenter.y);
    await page.mouse.up();
    assert.equal(
      await page.evaluate(() => globalThis.previewInteractionHarness.dirtyCalls),
      1,
    );

    await page.locator('[data-row-id="row-embedded"] [data-column-id="column-b"]').click();
    await page.mouse.move(previewCenter.x, previewCenter.y);
    await page.mouse.down();
    await page.mouse.move(previewCenter.x + 40, previewCenter.y);
    await page.mouse.up();
    assert.equal(
      await page.evaluate(() => globalThis.previewInteractionHarness.dirtyCalls),
      1,
    );

    await page.evaluate(async (document) => {
      globalThis.FrameTunerApp.destroy();
      const clone = (value) => JSON.parse(JSON.stringify(value));
      const api = {
        bootstrap: async () => ({
          productConfigured: true,
          recovery: {found: true, restored: true, document: clone(document)},
          document: clone(document),
        }),
        readAsset: async (assetId) => ({assetId, width: 1, height: 1, preview: ""}),
        setDirty: async (candidate) => ({document: clone(candidate)}),
        saveProject: async (candidate) => ({
          canceled: false,
          document: clone(candidate),
          fileName: "recovered.hdanimproj",
          bytes: 1,
          overCommitGate: false,
        }),
        openProject: async () => ({canceled: true}),
        exportMain: async () => ({}),
        exportVfx: async () => ({}),
        flattenFrames: async () => ({items: [], assetPatch: {}}),
        onProgress: () => () => {},
      };
      await globalThis.FrameTunerApp.start({api});
    }, fixture);
    assert.equal((await page.title()).endsWith("*"), true);
    assert.match(await page.locator("#status-message").textContent(), /恢复/);

    assert.deepEqual(rendererErrors, []);
    assert.match(pathToFileURL(path.join(appRoot, "src", "renderer", "index.html")).protocol, /file:/);
  } finally {
    if (electronApp) await electronApp.close();
    await fs.promises.rm(userData, {recursive: true, force: true});
  }
}

main().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});
