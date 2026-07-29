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

async function resolveSmokeProductRoot(appImpl, executablePath = process.execPath) {
  const {searchUp} = require("./product-locator");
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
    return {
      renderer_import_clicks: true,
      renderer_cancel: true,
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
} = {}) {
  await appImpl.whenReady();
  await resolveSmokeProductRoot(appImpl, executablePath);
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
    };
    await writeSmokeResult(resultPath, payload);
    return payload;
  });
}

function createWindow({BrowserWindowImpl = BrowserWindow} = {}) {
  const win = secureWindow(new BrowserWindowImpl(browserWindowOptions()));
  win.loadFile(path.join(__dirname, "..", "renderer", "index.html"));
  return win;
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
  win = createWindow();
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
    await runPortableSmoke(smokeResultPath);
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
  lockDownSession,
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
  workerLocatorExecPath,
  writeSmokeResult,
};
