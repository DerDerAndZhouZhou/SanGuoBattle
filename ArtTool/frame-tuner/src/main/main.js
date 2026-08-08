"use strict";

const path = require("node:path");
const {
  app,
  BrowserWindow,
  dialog,
  ipcMain,
  session: electronSession,
} = require("electron");
const CHANNELS = require("../shared/channels");
const {ProjectSession} = require("./project-session");
const {WorkerClient} = require("./worker-client");
const {ImportService} = require("./import-service");
const {EditService} = require("./edit-service");
const {ExportService} = require("./export-service");
const {createApplicationServices, registerIpcHandlers} = require("./ipc-handlers");

function parseSmokeTestPath(argv = []) {
  if (!Array.isArray(argv)) throw new TypeError("argv must be an array");
  const indexes = [];
  for (let index = 0; index < argv.length; index += 1) {
    if (argv[index] === "--smoke-test") indexes.push(index);
  }
  if (indexes.length === 0) return null;
  if (indexes.length !== 1) throw new Error("--smoke-test may only be supplied once");
  const value = argv[indexes[0] + 1];
  if (typeof value !== "string" || value.length === 0 || !path.isAbsolute(value)) {
    throw new Error("--smoke-test requires an absolute JSON result path");
  }
  return path.resolve(value);
}

function parseSmokeProductRoot(argv = []) {
  if (!Array.isArray(argv)) throw new TypeError("argv must be an array");
  const indexes = [];
  for (let index = 0; index < argv.length; index += 1) {
    if (argv[index] === "--smoke-product-root") indexes.push(index);
  }
  if (indexes.length === 0) return null;
  if (indexes.length !== 1) {
    throw new Error("--smoke-product-root may only be supplied once");
  }
  if (!argv.includes("--smoke-test")) {
    throw new Error("--smoke-product-root requires --smoke-test");
  }
  const value = argv[indexes[0] + 1];
  if (typeof value !== "string" || value.length === 0 || !path.isAbsolute(value)) {
    throw new Error("--smoke-product-root requires an absolute Product path");
  }
  return path.resolve(value);
}

function workerLocatorExecPath(appImpl, executablePath = process.execPath) {
  if (!appImpl || appImpl.isPackaged !== true) return executablePath;
  return path.join(path.dirname(executablePath), "worker", "__worker_locator__");
}

function createWorkerClient({
  appImpl = app,
  executablePath = process.execPath,
  onProgress = () => {},
  WorkerClientImpl = WorkerClient,
} = {}) {
  return new WorkerClientImpl({
    app: appImpl,
    execPath: workerLocatorExecPath(appImpl, executablePath),
    onProgress,
  });
}

function assertWorkerPing(response) {
  const result = response && response.result;
  if (!result || result.worker !== "FrameTunerWorker"
    || result.protocol_version !== 1
    || !Array.isArray(result.commands)
    || !result.commands.includes("ping")) {
    throw new Error("portable worker ping validation failed");
  }
  return true;
}

async function resolveSmokeProductRoot(
  appImpl,
  executablePath = process.execPath,
  explicitProductRoot = null,
) {
  const {resolveProductRoot, searchUp} = require("./product-locator");
  if (explicitProductRoot !== null) {
    const resolved = await resolveProductRoot(explicitProductRoot);
    if (resolved) return resolved.productRoot;
    throw new Error("portable smoke Product root is invalid");
  }
  for (const start of [executablePath, appImpl.getAppPath()]) {
    const productRoot = await searchUp(start);
    if (productRoot) return productRoot;
  }
  throw new Error("portable smoke could not locate Product root");
}

async function projectRoundTrip(appImpl) {
  const fs = require("node:fs");
  const ProjectModel = require("../shared/project-model");
  const ProjectArchive = require("./project-archive");
  const temporaryRoot = await fs.promises.mkdtemp(
    path.join(appImpl.getPath("temp"), "FrameTunerSmoke-"),
  );
  const projectPath = path.join(temporaryRoot, "portable-smoke.hdanimproj");
  try {
    const document = ProjectModel.createProject({
      baseKey: "hero/portable_smoke",
      canvas: [64, 64],
    });
    await ProjectArchive.saveProject(projectPath, document, new Map());
    const reopened = await ProjectArchive.openProject(projectPath);
    if (!reopened || !reopened.document
      || reopened.document.project_id !== document.project_id
      || reopened.document.base_key !== document.base_key
      || !Array.isArray(reopened.document.canvas)
      || reopened.document.canvas.length !== 2
      || reopened.document.canvas[0] !== document.canvas[0]
      || reopened.document.canvas[1] !== document.canvas[1]) {
      throw new Error("portable project round-trip validation failed");
    }
    return true;
  } finally {
    await fs.promises.rm(temporaryRoot, {recursive: true, force: true});
  }
}

async function writeSmokeResult(resultPath, payload) {
  const fs = require("node:fs");
  const directory = path.dirname(resultPath);
  const temporary = path.join(
    directory,
    `.${path.basename(resultPath)}.${process.pid}.${Date.now()}.tmp`,
  );
  try {
    const existing = await fs.promises.stat(resultPath).catch(() => null);
    if (existing) throw new Error("portable smoke result path already exists");
    const handle = await fs.promises.open(temporary, "wx", 0o600);
    try {
      await handle.writeFile(JSON.stringify(payload), {encoding: "utf8"});
      await handle.sync();
    } finally {
      await handle.close();
    }
    await fs.promises.rename(temporary, resultPath);
  } finally {
    await fs.promises.rm(temporary, {force: true}).catch(() => {});
  }
}

async function removeEmptyWorkerTempRoot(appImpl) {
  const fs = require("node:fs");
  const workerTempRoot = path.join(appImpl.getPath("temp"), "HeroDefenseFrameTuner");
  try {
    await fs.promises.rmdir(workerTempRoot);
  } catch (error) {
    if (error && ["ENOENT", "ENOTEMPTY", "EEXIST"].includes(error.code)) return;
    throw error;
  }
}

function browserWindowOptions({show} = {}) {
  const options = {
    width: 1600,
    height: 960,
    minWidth: 1180,
    minHeight: 720,
    webPreferences: {
      preload: path.join(__dirname, "..", "preload", "index.js"),
      nodeIntegration: false,
      contextIsolation: true,
      sandbox: true,
      webSecurity: true,
    },
  };
  if (show === false) options.show = false;
  return options;
}

function secureWindow(win) {
  win.webContents.setWindowOpenHandler(() => ({action: "deny"}));
  win.webContents.on("will-navigate", (event) => event.preventDefault());
  return win;
}

async function waitForSmokeCondition(check, label, timeoutMs = 10000) {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    if (await check()) return;
    await new Promise((resolve) => setTimeout(resolve, 20));
  }
  throw new Error(`portable renderer smoke timed out waiting for ${label}`);
}

async function rendererValue(win, source) {
  if (!win || win.isDestroyed()) throw new Error("portable renderer smoke window was destroyed");
  return win.webContents.executeJavaScript(source, true);
}

async function expandImportAndClick(win, action) {
  const toggleSelector = `#import-toggle-${action}`;
  const buttonSelector = {
    sheet: "#import-sheet",
    video: "#import-video",
    open: "#open-project",
    hero: "#import-hero",
  }[action];
  if (!buttonSelector) throw new Error(`unknown smoke import action ${action}`);

  const expanded = await rendererValue(win, `(() => {
    const toggle = document.querySelector(${JSON.stringify(toggleSelector)});
    if (!toggle || toggle.disabled) return false;
    toggle.click();
    return toggle.getAttribute("aria-expanded") === "true";
  })()`);
  if (!expanded) throw new Error(`${action} smoke accordion did not expand`);
  await waitForSmokeCondition(async () => rendererValue(win, `(() => {
    const button = document.querySelector(${JSON.stringify(buttonSelector)});
    if (!button || button.disabled || button.hidden) return false;
    const rect = button.getBoundingClientRect();
    const style = getComputedStyle(button);
    return rect.width > 0 && rect.height > 0
      && style.display !== "none" && style.visibility !== "hidden";
  })()`), `${action} visible import action`);
  await rendererValue(win, `document.querySelector(
    ${JSON.stringify(buttonSelector)}
  ).click(); true;`);
}

async function runRendererSmoke({
  BrowserWindowImpl = BrowserWindow,
  ipcMainImpl = ipcMain,
} = {}) {
  const ProjectModel = require("../shared/project-model");
  const jobId = "portable-smoke-job";
  const calls = {
    sheet: 0,
    video: 0,
    open: 0,
    hero: 0,
    cancel: 0,
    save: 0,
  };
  const installedChannels = [];
  let win = null;
  let pendingHero = null;
  let pendingSave = null;

  function installHandler(channel, handler) {
    ipcMainImpl.handle(channel, handler);
    installedChannels.push(channel);
  }

  try {
    const document = ProjectModel.createProject({
      baseKey: "hero/cao_cao",
      canvas: [64, 64],
    });
    installHandler(CHANNELS.bootstrap, async () => ({
      productConfigured: true,
      heroNames: ["cao_cao"],
      recovery: {found: false},
      document,
    }));
    installHandler(CHANNELS.chooseSheet, async () => {
      calls.sheet += 1;
      return {canceled: true};
    });
    installHandler(CHANNELS.chooseVideo, async () => {
      calls.video += 1;
      return {canceled: true};
    });
    installHandler(CHANNELS.openProject, async () => {
      calls.open += 1;
      return {canceled: true};
    });
    installHandler(CHANNELS.saveProject, async (event) => {
      calls.save += 1;
      if (!win || event.sender !== win.webContents || pendingSave) {
        throw new Error("portable renderer save routing failed");
      }
      return new Promise((resolve) => {
        pendingSave = {resolve};
      });
    });
    installHandler(CHANNELS.importHero, async (event) => {
      calls.hero += 1;
      if (!win || event.sender !== win.webContents || pendingHero) {
        throw new Error("portable renderer hero import routing failed");
      }
      return new Promise((resolve, reject) => {
        pendingHero = {resolve, reject};
      });
    });
    installHandler(CHANNELS.jobCancel, async (event, requestedJobId) => {
      calls.cancel += 1;
      if (!win || event.sender !== win.webContents || requestedJobId !== jobId) {
        throw new Error("portable renderer cancel routing failed");
      }
      const pending = pendingHero;
      pendingHero = null;
      if (!pending) return {accepted: false, status: "finished"};
      queueMicrotask(() => pending.reject(new Error("portable renderer smoke canceled")));
      return {accepted: true, status: "canceling"};
    });

    win = secureWindow(new BrowserWindowImpl(browserWindowOptions({show: false})));
    win.webContents.setBackgroundThrottling(false);
    await win.loadFile(path.join(__dirname, "..", "renderer", "index.html"));
    await waitForSmokeCondition(
      async () => rendererValue(
        win,
        `Boolean(globalThis.FrameTunerApp
          && globalThis.FrameTunerApp.instance()
          && !globalThis.document.querySelector("#import-hero").disabled
          && !globalThis.document.querySelector("#refresh-heroes").disabled)`,
      ),
      "renderer initialization",
    );

    await expandImportAndClick(win, "sheet");
    await waitForSmokeCondition(() => calls.sheet === 1, "single-sheet IPC");
    await waitForSmokeCondition(
      async () => rendererValue(
        win,
        `globalThis.document.querySelector("#job-progress").hidden
          && !globalThis.document.querySelector("#import-sheet").disabled`,
      ),
      "single-sheet UI recovery",
    );

    await expandImportAndClick(win, "video");
    await waitForSmokeCondition(() => calls.video === 1, "video IPC");
    await waitForSmokeCondition(
      async () => rendererValue(
        win,
        `globalThis.document.querySelector("#job-progress").hidden
          && !globalThis.document.querySelector("#import-video").disabled`,
      ),
      "video UI recovery",
    );

    await expandImportAndClick(win, "open");
    await waitForSmokeCondition(() => calls.open === 1, "open-project IPC");
    await waitForSmokeCondition(
      async () => rendererValue(
        win,
        `globalThis.document.querySelector("#job-progress").hidden
          && !globalThis.document.querySelector("#open-project").disabled`,
      ),
      "open-project UI recovery",
    );

    await expandImportAndClick(win, "hero");
    await waitForSmokeCondition(() => calls.hero === 1 && pendingHero, "hero import IPC");
    win.webContents.send(CHANNELS.jobProgress, {
      jobId,
      phase: "measuring",
      current: 7,
      total: 13,
      message: "idle_down",
    });
    await waitForSmokeCondition(
      async () => rendererValue(
        win,
        `(() => {
          const ids = [
            "#import-sheet", "#import-hero", "#import-video", "#open-project",
            "#refresh-heroes", "#save-animation", "#export-animation", "#export-vfx",
          ];
          return !globalThis.document.querySelector("#import-panel-hero #job-progress").hidden
            && globalThis.document.querySelector("#import-panel-hero [data-import-form=hero]").hidden
            && globalThis.document.querySelector("#header-job-progress").hidden
            && ids.every((id) => globalThis.document.querySelector(id).disabled)
            && !globalThis.document.querySelector("#cancel-job").disabled
            && globalThis.document.querySelector("#job-progress-percent").textContent === "38%"
            && globalThis.document.querySelector("#job-progress-label").textContent
              .includes("预处理动作图")
            && globalThis.document.querySelector("#job-progress-detail").textContent
              .includes("7/13")
            && globalThis.document.querySelector("#job-progress-detail").textContent
              .includes("idle_down");
        })()`,
      ),
      "hero progress UI",
    );

    await rendererValue(
      win,
      `globalThis.document.querySelector("#cancel-job").click(); true;`,
    );
    await waitForSmokeCondition(() => calls.cancel === 1, "cancel IPC");
    await waitForSmokeCondition(
      async () => rendererValue(
        win,
        `document.querySelector("#job-progress").hidden
          && !document.querySelector("#import-panel-hero [data-import-form=hero]").hidden`,
      ),
      "canceled hero form recovery",
    );
    await waitForSmokeCondition(
      async () => rendererValue(
        win,
        `document.querySelector('[data-import-result="hero"]').dataset.tone === "canceled"`,
      ),
      "canceled hero local result",
    );
    await waitForSmokeCondition(
      async () => rendererValue(
        win,
        `["sheet", "hero", "video", "open"].every(
          (action) => !document.querySelector("#import-toggle-" + action).disabled,
        )`,
      ),
      "canceled hero toggle recovery",
    );
    await waitForSmokeCondition(
      async () => rendererValue(
        win,
        `(() => {
          const document = globalThis.document;
          return document.querySelector("#job-progress").hidden
            && !document.querySelector("#import-sheet").disabled
            && !document.querySelector("#import-hero").disabled
            && !document.querySelector("#import-video").disabled
            && !document.querySelector("#open-project").disabled
            && !document.querySelector("#refresh-heroes").disabled
            && !document.querySelector("#save-animation").disabled
            && !document.querySelector("#export-animation").disabled
            && !document.querySelector("#export-vfx").disabled
            && document.querySelector("#error-message").textContent === "";
        })()`,
      ),
      "canceled hero action recovery",
    );

    await rendererValue(win, `document.querySelector("#save-animation").click(); true;`);
    await waitForSmokeCondition(() => calls.save === 1 && pendingSave, "save IPC");
    await waitForSmokeCondition(
      async () => rendererValue(
        win,
        `(() => {
          const header = document.querySelector("#header-job-progress");
          const importPanel = document.querySelector("#job-progress");
          const cancel = document.querySelector("#header-cancel-job");
          return !header.hidden && importPanel.hidden && cancel.hidden;
        })()`,
      ),
      "header save UI",
    );
    const pending = pendingSave;
    pendingSave = null;
    pending.resolve({
      document,
      canceled: false,
      fileName: "portable-smoke.hdanimproj",
      bytes: 1,
      overCommitGate: false,
    });
    await waitForSmokeCondition(
      async () => rendererValue(
        win,
        `document.querySelector("#header-job-progress").hidden
          && !document.querySelector(".message-stack").hidden
          && document.querySelector("#status-message").textContent.includes("已保存")`,
      ),
      "save UI recovery",
    );

    if (calls.sheet !== 1 || calls.video !== 1 || calls.open !== 1 || calls.hero !== 1) {
      throw new Error("portable renderer import buttons did not invoke exactly once");
    }
    if (calls.cancel !== 1 || pendingHero) {
      throw new Error("portable renderer cancel did not settle exactly once");
    }
    if (calls.save !== 1 || pendingSave) {
      throw new Error("portable renderer save did not settle exactly once");
    }

    const playbackOk = await rendererValue(win, `(async () => {
      const clone = (value) => JSON.parse(JSON.stringify(value));
      const transform = {
        x: 0,
        y: 0,
        scale_x: 1,
        scale_y: 1,
        opacity: 1,
      };
      const project = {
        format: "HeroDefenseAnimationProject",
        project_version: 2,
        project_id: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
        base_key: "hero/cao_cao",
        canvas: [32, 32],
        assets: {
          "asset-body-a": {
            entry: "assets/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.png",
            sha256: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
            width: 32,
            height: 32,
            kind: "body",
            source_state: "attack",
            source_index: 0,
          },
          "asset-body-b": {
            entry: "assets/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb.png",
            sha256: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
            width: 32,
            height: 32,
            kind: "body",
            source_state: "attack",
            source_index: 1,
          },
        },
        states: {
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
                transform,
              },
              {
                id: "column-b",
                asset_id: "asset-body-b",
                duration: 0.1,
                transform,
              },
            ],
            events: [],
            effect_rows: [],
          },
        },
      };
      const makePreview = (color) => {
        const canvas = document.createElement("canvas");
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
      };
      globalThis.portableFrameHarness = {
        dirtyCalls: 0,
        accepted: clone(project),
      };
      const api = {
        bootstrap: async () => ({
          productConfigured: true,
          recovery: {found: false},
          document: clone(project),
        }),
        readAsset: async (assetId) => ({
          assetId,
          width: 32,
          height: 32,
          preview: previews[assetId] || "",
        }),
        setDirty: async (candidate) => {
          globalThis.portableFrameHarness.dirtyCalls += 1;
          globalThis.portableFrameHarness.accepted = clone(candidate);
          return {document: clone(candidate)};
        },
        saveProject: async () => ({canceled: true}),
        openProject: async () => ({canceled: true}),
        exportMain: async () => ({}),
        exportVfx: async () => ({}),
        flattenFrames: async () => ({items: [], assetPatch: {}}),
        onProgress: () => () => {},
      };
      if (globalThis.FrameTunerApp.instance()) globalThis.FrameTunerApp.destroy();
      await globalThis.FrameTunerApp.start({api});

      const canvas = document.querySelector("#preview-canvas");
      const visible = await new Promise((resolve) => {
        const deadline = performance.now() + 3000;
        const inspect = () => {
          const pixel = canvas.getContext("2d").getImageData(16, 16, 1, 1).data;
          if (pixel[3] > 0) {
            resolve(true);
            return;
          }
          if (performance.now() >= deadline) {
            resolve(false);
            return;
          }
          requestAnimationFrame(inspect);
        };
        requestAnimationFrame(inspect);
      });
      if (!visible) return false;

      document.querySelector("#play-toggle").click();
      const samples = await new Promise((resolve) => {
        const values = [];
        const capture = () => {
          values.push([
            ...canvas.getContext("2d").getImageData(16, 16, 1, 1).data,
          ]);
          if (values.length >= 36) {
            resolve(values);
            return;
          }
          requestAnimationFrame(capture);
        };
        requestAnimationFrame(capture);
      });
      document.querySelector("#play-toggle").click();
      return samples.every((sample) => sample[3] > 0)
        && samples.some((sample) => sample[0] > sample[1])
        && samples.some((sample) => sample[1] > sample[0]);
    })()`);
    if (!playbackOk) {
      throw new Error("portable renderer playback did not display both visible body frames");
    }

    const frameClickOk = await rendererValue(win, `(async () => {
      document.querySelector("#play-toggle").click();
      document.querySelector(
        '[data-row="body"] [data-column-id="column-b"]'
      ).click();
      const deadline = performance.now() + 3000;
      while (performance.now() < deadline) {
        const canvas = document.querySelector("#preview-canvas");
        const pixel = canvas.getContext("2d").getImageData(16, 16, 1, 1).data;
        if (pixel[1] > pixel[0] && pixel[3] > 0) break;
        await new Promise((resolve) => requestAnimationFrame(resolve));
      }
      const canvas = document.querySelector("#preview-canvas");
      const pixel = canvas.getContext("2d").getImageData(16, 16, 1, 1).data;
      const selected = globalThis.FrameTunerApp.getSnapshot().selection;
      const playhead = Number.parseFloat(
        document.querySelector(".playhead").style.getPropertyValue("--playhead-x")
      );
      const pixelsPerSecond = Number(document.querySelector("#pixels-per-second").value);
      return document.querySelector("#play-toggle").textContent === "播放"
        && selected.length === 1
        && selected[0].kind === "body"
        && selected[0].columnId === "column-b"
        && pixel[1] > pixel[0]
        && pixel[3] > 0
        && playhead === pixelsPerSecond * 0.1;
    })()`);
    if (!frameClickOk) {
      throw new Error("portable renderer frame click did not focus the selected frame");
    }

    const dragGeometry = await rendererValue(win, `(() => {
      document.querySelector(
        '[data-row="body"] [data-column-id="column-a"]'
      ).click();
      const canvas = document.querySelector("#preview-canvas");
      const bounds = canvas.getBoundingClientRect();
      return {
        centerX: bounds.left + bounds.width / 2,
        centerY: bounds.top + bounds.height / 2,
        clientWidth: canvas.clientWidth,
        clientHeight: canvas.clientHeight,
      };
    })()`);
    const startX = Math.round(dragGeometry.centerX);
    const startY = Math.round(dragGeometry.centerY);
    const endX = Math.round(startX + dragGeometry.clientWidth * 2 / 32);
    const endY = Math.round(startY - dragGeometry.clientHeight * 3 / 32);
    win.webContents.sendInputEvent({type: "mouseMove", x: startX, y: startY});
    win.webContents.sendInputEvent({
      type: "mouseDown",
      x: startX,
      y: startY,
      button: "left",
      clickCount: 1,
    });
    win.webContents.sendInputEvent({type: "mouseMove", x: endX, y: endY});
    win.webContents.sendInputEvent({
      type: "mouseUp",
      x: endX,
      y: endY,
      button: "left",
      clickCount: 1,
    });
    await waitForSmokeCondition(
      async () => rendererValue(
        win,
        `globalThis.portableFrameHarness.dirtyCalls === 1`,
      ),
      "frame drag commit",
    );
    const frameDragOk = await rendererValue(win, `(() => {
      const snapshot = globalThis.FrameTunerApp.getSnapshot();
      const columns = snapshot.document.states.attack.columns;
      return globalThis.portableFrameHarness.dirtyCalls === 1
        && columns[0].transform.x === 2
        && columns[0].transform.y === 3
        && columns[1].transform.x === 0
        && columns[1].transform.y === 0
        && document.querySelector("#prop-x").value === "2"
        && document.querySelector("#prop-y").value === "3"
        && document.querySelector("#preview-offset").hidden;
    })()`);
    if (!frameDragOk) {
      throw new Error("portable renderer frame drag did not commit one integer offset");
    }

    return {
      renderer_import_clicks: true,
      renderer_cancel: true,
      renderer_playback: true,
      renderer_frame_click: true,
      renderer_frame_drag: true,
    };
  } finally {
    try {
      if (pendingHero) {
        const pending = pendingHero;
        pendingHero = null;
        pending.reject(new Error("portable renderer smoke stopped"));
      }
      if (pendingSave) {
        const pending = pendingSave;
        pendingSave = null;
        pending.resolve({canceled: true});
      }
      if (win && !win.isDestroyed()) win.destroy();
    } finally {
      installedChannels.reverse().forEach((channel) => {
        ipcMainImpl.removeHandler(channel);
      });
    }
  }
}

async function withWindowlessAppAlive(appImpl, operation) {
  if (!appImpl || typeof appImpl.on !== "function"
      || typeof appImpl.removeListener !== "function") {
    throw new TypeError("Electron app event services are required");
  }
  if (typeof operation !== "function") throw new TypeError("smoke operation is required");
  const keepAlive = () => {};
  appImpl.on("window-all-closed", keepAlive);
  try {
    return await operation();
  } finally {
    appImpl.removeListener("window-all-closed", keepAlive);
  }
}

async function runPortableSmoke(resultPath, {
  appImpl = app,
  executablePath = process.execPath,
  productRoot = null,
} = {}) {
  await appImpl.whenReady();
  await resolveSmokeProductRoot(appImpl, executablePath, productRoot);
  const workerClient = createWorkerClient({appImpl, executablePath});
  let roundTripOk;
  try {
    assertWorkerPing(await workerClient.run("ping", {}));
    roundTripOk = await projectRoundTrip(appImpl);
  } finally {
    await removeEmptyWorkerTempRoot(appImpl);
  }
  return withWindowlessAppAlive(appImpl, async () => {
    lockDownSession(electronSession.defaultSession);
    const renderer = await runRendererSmoke();
    const payload = {
      ok: true,
      worker: true,
      project_roundtrip: roundTripOk,
      renderer_import_clicks: renderer.renderer_import_clicks,
      renderer_cancel: renderer.renderer_cancel,
      renderer_playback: renderer.renderer_playback,
      renderer_frame_click: renderer.renderer_frame_click,
      renderer_frame_drag: renderer.renderer_frame_drag,
    };
    await writeSmokeResult(resultPath, payload);
    return payload;
  });
}

async function waitForRendererReady(win, timeoutMs = 15000) {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    if (!win || win.isDestroyed()) {
      throw new Error("Frame Tuner window was destroyed during startup");
    }
    const ready = await win.webContents.executeJavaScript(
      `Boolean(
        document.readyState === "complete"
        && document.querySelector(".app-shell")
        && globalThis.FrameTunerApp
        && globalThis.FrameTunerApp.instance()
      )`,
      true,
    ).catch(() => false);
    if (ready) return;
    await new Promise((resolve) => setTimeout(resolve, 20));
  }
  throw new Error("Frame Tuner renderer timed out during startup");
}

function installWindowFailureHandlers(win, onFatal) {
  const contents = win.webContents;
  let rejectStartup;
  let startupFinished = false;
  let fatalReported = false;
  const startupFailure = new Promise((_resolve, reject) => {
    rejectStartup = reject;
  });
  const report = (error) => {
    const failure = error instanceof Error ? error : new Error(String(error));
    if (!startupFinished) {
      if (rejectStartup) {
        const reject = rejectStartup;
        rejectStartup = null;
        reject(failure);
      }
      return;
    }
    if (fatalReported) return;
    fatalReported = true;
    onFatal(failure);
  };
  const onDidFailLoad = (
    _event,
    errorCode,
    errorDescription,
    validatedUrl,
    isMainFrame,
  ) => {
    if (isMainFrame === false) return;
    report(new Error(
      `Frame Tuner page failed to load (${errorCode}): ${errorDescription}; ${validatedUrl}`,
    ));
  };
  const onRenderProcessGone = (_event, details = {}) => {
    report(new Error(
      `Frame Tuner renderer exited: ${details.reason || "unknown"}`
      + ` (exit ${details.exitCode ?? "unknown"})`,
    ));
  };
  const onPreloadError = (_event, preloadPath, error) => {
    report(new Error(
      `Frame Tuner preload failed (${preloadPath}): ${error && error.message || error}`,
    ));
  };
  const onUnresponsive = () => {
    report(new Error("Frame Tuner renderer became unresponsive"));
  };

  contents.on("did-fail-load", onDidFailLoad);
  contents.on("render-process-gone", onRenderProcessGone);
  contents.on("preload-error", onPreloadError);
  win.on("unresponsive", onUnresponsive);

  const dispose = () => {
    if (!contents.isDestroyed()) {
      contents.removeListener("did-fail-load", onDidFailLoad);
      contents.removeListener("render-process-gone", onRenderProcessGone);
      contents.removeListener("preload-error", onPreloadError);
    }
    if (!win.isDestroyed()) {
      win.removeListener("unresponsive", onUnresponsive);
    }
  };
  return {
    startupFailure,
    markReady() {
      startupFinished = true;
      rejectStartup = null;
    },
    dispose,
  };
}

async function createWindow({
  BrowserWindowImpl = BrowserWindow,
  onFatal = () => {},
} = {}) {
  const win = secureWindow(new BrowserWindowImpl(browserWindowOptions({show: false})));
  const failures = installWindowFailureHandlers(win, onFatal);
  try {
    await Promise.race([
      (async () => {
        await win.loadFile(path.join(__dirname, "..", "renderer", "index.html"));
        await waitForRendererReady(win);
      })(),
      failures.startupFailure,
    ]);
    failures.markReady();
    win.show();
    return win;
  } catch (error) {
    failures.dispose();
    if (!win.isDestroyed()) win.destroy();
    throw error;
  }
}

function lockDownSession(targetSession) {
  targetSession.setPermissionRequestHandler((_contents, _permission, callback) => callback(false));
  if (typeof targetSession.setPermissionCheckHandler === "function") {
    targetSession.setPermissionCheckHandler(() => false);
  }
  const blocked = new Set(["http:", "https:", "ws:", "wss:"]);
  targetSession.webRequest.onBeforeRequest((details, callback) => {
    let cancel = true;
    try {
      cancel = blocked.has(new URL(details.url).protocol);
    } catch {
      cancel = true;
    }
    callback({cancel});
  });
}

async function startApp() {
  await app.whenReady();
  lockDownSession(electronSession.defaultSession);
  const projectSession = new ProjectSession();
  let win;
  const workerClient = createWorkerClient({
    onProgress: (value) => {
      if (win && !win.isDestroyed()) win.webContents.send(CHANNELS.jobProgress, value);
    },
  });
  const importService = new ImportService({
    session: projectSession,
    workerClient,
    tempRoot: app.getPath("temp"),
  });
  const exportService = new ExportService({
    session: projectSession,
    workerClient,
  });
  const editService = new EditService({
    session: projectSession,
    workerClient,
    importService,
  });
  const services = createApplicationServices({
    app,
    dialog,
    session: projectSession,
    importService,
    editService,
    exportService,
    workerClient,
  });
  registerIpcHandlers(ipcMain, services);
  let fatalWindowError = false;
  win = await createWindow({
    onFatal: (error) => {
      if (fatalWindowError) return;
      fatalWindowError = true;
      dialog.showErrorBox("Frame Tuner", String(error && error.message || error));
      app.quit();
    },
  });
  const recoveryTimer = setInterval(() => {
    if (!projectSession.dirty || !projectSession.document) return;
    services.invoke(CHANNELS.writeRecovery, [projectSession.document]).catch(() => {});
  }, 30000);
  if (typeof recoveryTimer.unref === "function") recoveryTimer.unref();
  let approvedClose = false;
  win.on("close", (event) => {
    if (approvedClose) return;
    event.preventDefault();
    services.confirmDirty().then((decision) => {
      if (decision === "cancel") return;
      approvedClose = true;
      win.close();
    }).catch(() => {});
  });
  app.on("window-all-closed", () => app.quit());
  win.on("closed", () => clearInterval(recoveryTimer));
  return win;
}

async function runEntrypoint(argv = process.argv) {
  const smokeResultPath = parseSmokeTestPath(argv);
  if (smokeResultPath) {
    const smokeProductRoot = parseSmokeProductRoot(argv);
    await runPortableSmoke(smokeResultPath, {productRoot: smokeProductRoot});
    app.exit(0);
    return null;
  }
  return startApp();
}

function shouldRunEntrypoint({
  requireMain,
  currentModule,
  appImpl,
  argv,
} = {}) {
  return Boolean(Array.isArray(argv) && argv.includes("--smoke-test"))
    || Boolean(currentModule && requireMain === currentModule)
    || Boolean(appImpl && appImpl.isPackaged === true);
}

if (shouldRunEntrypoint({
  requireMain: require.main,
  currentModule: module,
  appImpl: app,
  argv: process.argv,
})) {
  runEntrypoint().catch((error) => {
    if (Array.isArray(process.argv) && process.argv.includes("--smoke-test")) {
      console.error(String(error && error.message || error));
      app.exit(1);
      return;
    }
    dialog.showErrorBox("Frame Tuner", String(error && error.message || error));
    app.quit();
  });
}

module.exports = {
  assertWorkerPing,
  createWindow,
  createWorkerClient,
  installWindowFailureHandlers,
  lockDownSession,
  parseSmokeProductRoot,
  parseSmokeTestPath,
  projectRoundTrip,
  removeEmptyWorkerTempRoot,
  resolveSmokeProductRoot,
  runEntrypoint,
  runPortableSmoke,
  runRendererSmoke,
  shouldRunEntrypoint,
  startApp,
  withWindowlessAppAlive,
  waitForRendererReady,
  workerLocatorExecPath,
  writeSmokeResult,
};
