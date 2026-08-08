"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const root = path.resolve(__dirname, "..");
const expectedChannels = {
  bootstrap: "app:bootstrap",
  chooseProductRoot: "app:choose-product-root",
  chooseSheet: "dialog:choose-sheet",
  chooseVideo: "dialog:choose-video",
  openProject: "project:open",
  saveProject: "project:save",
  saveProjectAs: "project:save-as",
  replaceProject: "project:replace",
  readAsset: "project:read-asset",
  setDirty: "project:set-dirty",
  writeRecovery: "project:write-recovery",
  discardRecovery: "project:discard-recovery",
  importSheet: "import:sheet",
  listHeroes: "import:list-heroes",
  importHero: "import:hero",
  importVideo: "import:video",
  resizeFrames: "edit:resize-frames",
  flattenFrames: "edit:flatten-frames",
  exportMain: "export:main",
  exportVfx: "export:vfx",
  getJob: "job:get",
  jobCancel: "job:cancel",
  jobProgress: "job:progress",
  requestClose: "app:request-close",
};

function readSources(relativeRoots) {
  const files = [];
  function visit(target) {
    for (const entry of fs.readdirSync(target, {withFileTypes: true})) {
      const file = path.join(target, entry.name);
      if (entry.isDirectory()) visit(file);
      else if (entry.name.endsWith(".js")) files.push(fs.readFileSync(file, "utf8"));
    }
  }
  relativeRoots.forEach((relative) => visit(path.join(root, relative)));
  return files.join("\n");
}

test("main/preload contain no server and expose only named methods", () => {
  const sources = readSources(["src/main", "src/preload"]);
  assert.doesNotMatch(sources, /node:http|createServer\(|server\.listen|WebSocket/);
  assert.doesNotMatch(sources, /ipcRenderer\.invoke\s*\(\s*channel/);
  assert.match(sources, /contextIsolation:\s*true/);
  assert.match(sources, /nodeIntegration:\s*false/);
  assert.match(sources, /sandbox:\s*true/);
  assert.match(sources, /webSecurity:\s*true/);
});

test("entrypoint policy and windowless smoke hold preserve exact launch ownership", async () => {
  const source = fs.readFileSync(path.join(root, "src/main/main.js"), "utf8");
  const moduleValue = {exports: {}};
  const electron = {
    app: {isPackaged: false},
    BrowserWindow: function BrowserWindow() {},
    dialog: {},
    ipcMain: {},
    session: {defaultSession: {}},
  };
  const sandbox = {
    URL,
    module: moduleValue,
    exports: moduleValue.exports,
    __dirname: path.join(root, "src/main"),
    process: {argv: []},
    require: (name) => {
      if (name === "electron") return electron;
      if (name === "node:path") return path;
      if (name === "../shared/channels") return expectedChannels;
      if (name === "./project-session") return {ProjectSession: class {}};
      if (name === "./worker-client") return {WorkerClient: class {}};
      if (name === "./import-service") return {ImportService: class {}};
      if (name === "./edit-service") return {EditService: class {}};
      if (name === "./export-service") return {ExportService: class {}};
      if (name === "./ipc-handlers") {
        return {createApplicationServices: () => ({}), registerIpcHandlers: () => {}};
      }
      throw new Error(`unexpected require ${name}`);
    },
  };
  sandbox.require.main = {};
  vm.runInNewContext(source, sandbox, {filename: "main.js"});
  const {
    parseSmokeProductRoot,
    shouldRunEntrypoint,
    withWindowlessAppAlive,
  } = moduleValue.exports;
  assert.equal(typeof shouldRunEntrypoint, "function");
  const directModule = {};
  assert.equal(shouldRunEntrypoint({
    requireMain: directModule,
    currentModule: directModule,
    appImpl: {isPackaged: false},
  }), true);
  assert.equal(
    parseSmokeProductRoot([
      "FrameTuner.exe",
      "--smoke-test",
      "C:\\temp\\result.json",
      "--smoke-product-root",
      "H:\\HeroDefense\\Product",
    ]),
    path.resolve("H:\\HeroDefense\\Product"),
  );
  assert.throws(
    () => parseSmokeProductRoot([
      "FrameTuner.exe",
      "--smoke-product-root",
      "H:\\HeroDefense\\Product",
    ]),
    /requires --smoke-test/,
  );
  assert.throws(
    () => parseSmokeProductRoot([
      "FrameTuner.exe",
      "--smoke-test",
      "C:\\temp\\result.json",
      "--smoke-product-root",
      ".\\Product",
    ]),
    /absolute Product path/,
  );
  assert.equal(shouldRunEntrypoint({
    requireMain: {},
    currentModule: {},
    appImpl: {isPackaged: true},
  }), true);
  assert.equal(shouldRunEntrypoint({
    requireMain: {},
    currentModule: {},
    appImpl: {isPackaged: false},
  }), false);
  assert.equal(shouldRunEntrypoint({
    requireMain: {},
    currentModule: {},
    appImpl: {isPackaged: false},
    argv: ["electron", ".", "--smoke-test", "C:\\temp\\result.json"],
  }), true);
  assert.match(
    source,
    /if \(shouldRunEntrypoint\(\{\s*requireMain:\s*require\.main,\s*currentModule:\s*module,\s*appImpl:\s*app,\s*argv:\s*process\.argv,\s*\}\)\)/,
  );
  assert.doesNotMatch(source, /if \(require\.main === module\)/);
  assert.equal(typeof withWindowlessAppAlive, "function");
  const listeners = new Set();
  const appImpl = {
    on: (event, listener) => {
      assert.equal(event, "window-all-closed");
      listeners.add(listener);
    },
    removeListener: (event, listener) => {
      assert.equal(event, "window-all-closed");
      listeners.delete(listener);
    },
  };
  assert.equal(await withWindowlessAppAlive(appImpl, async () => {
    assert.equal(listeners.size, 1);
    return "written";
  }), "written");
  assert.equal(listeners.size, 0);
  await assert.rejects(
    withWindowlessAppAlive(appImpl, async () => {
      assert.equal(listeners.size, 1);
      throw new Error("smoke failed");
    }),
    /smoke failed/,
  );
  assert.equal(listeners.size, 0);
  assert.match(source, /withWindowlessAppAlive\(appImpl,\s*async \(\) =>/);
});

test("portable smoke exports real renderer interaction and playback checks without weakening security", () => {
  const source = fs.readFileSync(path.join(root, "src/main/main.js"), "utf8");
  const verifier = fs.readFileSync(path.join(root, "scripts/verify-portable.ps1"), "utf8");
  const startAppSource = source.slice(
    source.indexOf("async function startApp()"),
    source.indexOf("async function runEntrypoint("),
  );
  assert.match(source, /async function runRendererSmoke\(/);
  assert.match(source, /runRendererSmoke,/);
  assert.match(source, /async function expandImportAndClick\(/);
  assert.match(source, /const toggleSelector = `#import-toggle-\$\{action\}`/);
  assert.match(source, /getBoundingClientRect\(\)/);
  assert.match(source, /aria-expanded/);
  for (const action of ["sheet", "video", "open", "hero"]) {
    assert.match(source, new RegExp(`await expandImportAndClick\\(win, "${action}"\\)`));
  }
  assert.match(source, /querySelector\("#import-sheet"\)/);
  assert.match(source, /querySelector\("#import-video"\)/);
  assert.match(source, /querySelector\("#open-project"\)/);
  assert.match(source, /querySelector\("#import-hero"\)/);
  assert.match(source, /querySelector\("#cancel-job"\)/);
  assert.match(source, /querySelector\("#save-animation"\)/);
  assert.match(source, /querySelector\("#header-job-progress"\)/);
  assert.match(source, /querySelector\("#preview-canvas"\)/);
  assert.match(source, /querySelector\("#play-toggle"\)/);
  assert.match(source, /getImageData\(16, 16, 1, 1\)/);
  assert.match(source, /portable renderer playback did not display both visible body frames/);
  assert.match(source, /portable renderer frame click did not focus the selected frame/);
  assert.match(source, /portable renderer frame drag did not commit one integer offset/);
  assert.match(source, /renderer_frame_click:\s*true/);
  assert.match(source, /renderer_frame_drag:\s*true/);
  assert.match(source, /sendInputEvent\(\{type:\s*"mouseMove"/);
  assert.match(source, /\.click\(\)/);
  assert.doesNotMatch(
    source,
    /remote-debugging-port|openDevTools|nodeIntegration\s*:\s*true|contextIsolation\s*:\s*false/,
  );
  assert.doesNotMatch(
    startAppSource,
    /runRendererSmoke|renderer_import_clicks|renderer_cancel|renderer_playback/,
  );
  assert.match(
    verifier,
    /\$expectedResult = '\{"ok":true,"worker":true,"project_roundtrip":true,"renderer_import_clicks":true,"renderer_cancel":true,"renderer_playback":true,"renderer_frame_click":true,"renderer_frame_drag":true\}'/,
  );
  assert.match(verifier, /\$payload\.renderer_import_clicks -ne \$true/);
  assert.match(verifier, /\$payload\.renderer_cancel -ne \$true/);
  assert.match(verifier, /\$payload\.renderer_playback -ne \$true/);
  assert.match(verifier, /\$payload\.renderer_frame_click -ne \$true/);
  assert.match(verifier, /\$payload\.renderer_frame_drag -ne \$true/);
  assert.match(verifier, /function Get-FrameTunerTempArtifactPaths/);
  assert.match(
    verifier,
    /Get-ChildItem -LiteralPath \$candidatePath -Recurse -Force/,
  );
  assert.match(verifier, /\[StringComparer\]::OrdinalIgnoreCase/);
  assert.match(
    verifier,
    /\$baselineTempArtifactPaths = @\(\s*Get-FrameTunerTempArtifactPaths/,
  );
  assert.match(
    verifier,
    /\$newTempArtifacts = @\([\s\S]*-not \$baselineTempArtifactSet\.Contains\(\$_\)/,
  );
  assert.doesNotMatch(verifier, /\$tempArtifacts\.Count -ne 0/);
});

test("normal startup is fail-closed and portable publishing is staged and rollback-safe", () => {
  const source = fs.readFileSync(path.join(root, "src/main/main.js"), "utf8");
  const layout = fs.readFileSync(
    path.join(root, "scripts/release-layout.ps1"),
    "utf8",
  );
  const buildWorker = fs.readFileSync(
    path.join(root, "scripts/build-worker.ps1"),
    "utf8",
  );
  const build = fs.readFileSync(path.join(root, "scripts/build-portable.ps1"), "utf8");
  const verifier = fs.readFileSync(path.join(root, "scripts/verify-portable.ps1"), "utf8");
  const probe = fs.readFileSync(path.join(root, "scripts/verify-normal-start.mjs"), "utf8");
  const publisher = fs.readFileSync(path.join(root, "scripts/publish-portable.ps1"), "utf8");
  const startAppSource = source.slice(
    source.indexOf("async function startApp()"),
    source.indexOf("async function runEntrypoint("),
  );

  assert.match(source, /async function createWindow\(/);
  assert.match(source, /browserWindowOptions\(\{show:\s*false\}\)/);
  assert.match(source, /await win\.loadFile\(/);
  assert.match(source, /await waitForRendererReady\(/);
  assert.match(source, /win\.show\(\)/);
  for (const eventName of [
    "did-fail-load",
    "render-process-gone",
    "preload-error",
    "unresponsive",
  ]) {
    assert.match(source, new RegExp(`"${eventName}"`));
  }
  assert.match(source, /const contents = win\.webContents/);
  assert.match(source, /if \(!contents\.isDestroyed\(\)\)/);
  assert.doesNotMatch(source, /win\.once\("closed", failures\.dispose\)/);
  assert.match(startAppSource, /win = await createWindow\(/);

  assert.match(layout, /HeroDefense-FrameTuner/);
  assert.match(layout, /Join-Path \$script:FrameTunerArtToolRoot 'FrameTuner'/);
  assert.match(layout, /Remove-FrameTunerOwnedTempRoot/);
  assert.match(layout, /Assert-FrameTunerSwapPath/);

  assert.doesNotMatch(build, /Remove-ExactOutputDirectory\s+'dist'/);
  assert.match(build, /release-layout\.ps1/);
  assert.match(build, /New-FrameTunerTempRoot -Purpose 'stage'/);
  assert.match(build, /--out=\$stageRoot/);
  assert.match(build, /-BuildRoot/);
  assert.match(build, /\$workerBuildRoot/);
  assert.match(build, /\$buildSucceeded = \$true/);
  assert.match(build, /Remove-FrameTunerOwnedTempRoot/);
  assert.match(buildWorker, /\[string\]\$BuildRoot/);
  assert.match(buildWorker, /Assert-FrameTunerPathWithin/);
  assert.doesNotMatch(build, /Resolve-ExactOutputPath/);
  assert.doesNotMatch(build, /dist-staged-/);
  assert.match(build, /--ignore=\^\/dist\[\^\/\]\*\(\$\|\/\)/);
  assert.match(build, /verify-portable\.ps1/);
  assert.match(build, /-PackageRoot/);
  assert.match(build, /-StagedCandidate/);
  assert.match(build, /Get-FileHash/);

  assert.match(verifier, /verify-normal-start\.mjs/);
  assert.match(verifier, /normal-start\.png/);
  assert.match(verifier, /--remote-debugging-port=/);
  assert.match(verifier, /--user-data-dir=/);
  assert.match(verifier, /\^\(worker\|build\|dist\[\^\/\]\*\|\\\.git\)\(\/\|\$\)/);
  assert.match(verifier, /Get-FrameTunerReleaseLayout/);
  assert.match(verifier, /\$layout\.CanonicalRoot/);
  assert.match(verifier, /New-FrameTunerTempRoot -Purpose 'verify'/);
  assert.match(verifier, /Remove-FrameTunerOwnedTempRoot/);
  assert.match(verifier, /RedirectStandardOutput \$smokeStdout/);
  assert.match(verifier, /RedirectStandardError \$smokeStderr/);
  assert.match(verifier, /\[void\]\$smokeProcess\.Handle/);
  assert.match(verifier, /<no smoke output>/);
  assert.match(verifier, /--smoke-product-root/);
  assert.match(verifier, /\$probeExitCode = \$LASTEXITCODE/);
  assert.match(verifier, /\[switch\]\$StagedCandidate/);
  assert.match(verifier, /FRAME_TUNER_TEST_MODE/);
  assert.match(verifier, /staged candidate package leaf is invalid/);
  assert.match(source, /resolveProductRoot\(explicitProductRoot\)/);
  assert.match(source, /portable smoke Product root is invalid/);

  assert.match(probe, /Frame Tuner —/);
  assert.match(probe, /\.app-shell/);
  assert.match(probe, /FrameTunerApp/);
  assert.match(probe, /document\.title\.startsWith\("Frame Tuner —"/);
  assert.match(probe, /page\.screenshot/);

  assert.match(publisher, /Assert-DirectoryUnlocked/);
  assert.match(publisher, /incoming/);
  assert.match(publisher, /backup/);
  assert.match(publisher, /rollback/i);
  assert.match(
    publisher,
    /if \(\$destinationMoved\)[\s\S]*\$recoveryProven = \$true[\s\S]*if \(-not \$incomingMoved/,
  );
  assert.match(publisher, /verify-portable\.ps1/);
  assert.match(publisher, /\$layout\.CanonicalRoot/);
  assert.match(publisher, /Assert-FrameTunerSwapPath/);
  assert.match(publisher, /candidate manifest/i);
  assert.match(publisher, /existing canonical package/i);
  assert.match(publisher, /Remove-FrameTunerOwnedTempRoot/);
  assert.match(
    publisher,
    /-RootPath \$packageRoot `\s*-EvidencePath[\s\S]*-StagedCandidate/,
  );
  assert.match(publisher, /Remove-Item[\s\S]*\$backupRoot/);
  assert.doesNotMatch(publisher, /PUBLISHED_BACKUP_ROOT=\$backupRoot/);
  assert.doesNotMatch(publisher, /\[string\]\$DestinationRoot/);
});

test("window failure cleanup never touches destroyed Electron wrappers", () => {
  const source = fs.readFileSync(path.join(root, "src/main/main.js"), "utf8");
  const moduleValue = {exports: {}};
  const sandbox = {
    URL,
    module: moduleValue,
    exports: moduleValue.exports,
    __dirname: path.join(root, "src/main"),
    process: {argv: []},
    require: (name) => {
      if (name === "electron") {
        return {
          app: {}, BrowserWindow: function BrowserWindow() {}, dialog: {}, ipcMain: {},
          session: {defaultSession: {}},
        };
      }
      if (name === "node:path") return path;
      if (name === "../shared/channels") return expectedChannels;
      if (name === "./project-session") return {ProjectSession: class {}};
      if (name === "./worker-client") return {WorkerClient: class {}};
      if (name === "./import-service") return {ImportService: class {}};
      if (name === "./edit-service") return {EditService: class {}};
      if (name === "./export-service") return {ExportService: class {}};
      if (name === "./ipc-handlers") {
        return {createApplicationServices: () => ({}), registerIpcHandlers: () => {}};
      }
      throw new Error(`unexpected require ${name}`);
    },
  };
  sandbox.require.main = {};
  vm.runInNewContext(source, sandbox, {filename: "main.js"});

  const listeners = new Map();
  const contents = {
    on: (name, listener) => listeners.set(`contents:${name}`, listener),
    isDestroyed: () => true,
    removeListener: () => {
      throw new Error("destroyed webContents was accessed");
    },
  };
  const win = {
    webContents: contents,
    on: (name, listener) => listeners.set(`window:${name}`, listener),
    isDestroyed: () => true,
    removeListener: () => {
      throw new Error("destroyed BrowserWindow was accessed");
    },
  };
  const handlers = moduleValue.exports.installWindowFailureHandlers(win, () => {});
  assert.doesNotThrow(() => handlers.dispose());
});

test("renderer smoke removes every installed IPC handler on a window failure", async () => {
  const source = fs.readFileSync(path.join(root, "src/main/main.js"), "utf8");
  const moduleValue = {exports: {}};
  const sandbox = {
    URL,
    module: moduleValue,
    exports: moduleValue.exports,
    __dirname: path.join(root, "src/main"),
    process: {argv: []},
    require: (name) => {
      if (name === "electron") {
        return {
          app: {}, BrowserWindow: function BrowserWindow() {}, dialog: {}, ipcMain: {},
          session: {defaultSession: {}},
        };
      }
      if (name === "node:path") return path;
      if (name === "../shared/channels") return expectedChannels;
      if (name === "../shared/project-model") {
        return {createProject: () => ({base_key: "hero/cao_cao", canvas: [64, 64]})};
      }
      if (name === "./project-session") return {ProjectSession: class {}};
      if (name === "./worker-client") return {WorkerClient: class {}};
      if (name === "./import-service") return {ImportService: class {}};
      if (name === "./edit-service") return {EditService: class {}};
      if (name === "./export-service") return {ExportService: class {}};
      if (name === "./ipc-handlers") {
        return {createApplicationServices: () => ({}), registerIpcHandlers: () => {}};
      }
      throw new Error(`unexpected require ${name}`);
    },
    setTimeout,
  };
  sandbox.require.main = {};
  vm.runInNewContext(source, sandbox, {filename: "main.js"});
  const installed = [];
  const removed = [];
  const ipcMainImpl = {
    handle: (channel) => installed.push(channel),
    removeHandler: (channel) => removed.push(channel),
  };
  class FailingWindow {
    constructor() {
      throw new Error("window construction failed");
    }
  }
  await assert.rejects(
    moduleValue.exports.runRendererSmoke({
      BrowserWindowImpl: FailingWindow,
      ipcMainImpl,
    }),
    /window construction failed/,
  );
  assert.deepEqual(installed, [
    expectedChannels.bootstrap,
    expectedChannels.chooseSheet,
    expectedChannels.chooseVideo,
    expectedChannels.openProject,
    expectedChannels.saveProject,
    expectedChannels.importHero,
    expectedChannels.jobCancel,
  ]);
  assert.deepEqual(removed, [...installed].reverse());
});

test("shared and sandbox-local channel constants are identical and frozen", () => {
  const shared = require("../src/shared/channels");
  assert.deepEqual(shared, expectedChannels);
  assert.equal(Object.isFrozen(shared), true);

  const source = fs.readFileSync(path.join(root, "src/preload/index.js"), "utf8");
  const exposed = {};
  const electron = {
    contextBridge: {exposeInMainWorld: (name, value) => { exposed[name] = value; }},
    ipcRenderer: {
      invoke: async () => null,
      send: () => {},
      on: () => {},
      removeListener: () => {},
    },
  };
  const sandbox = {
    Object,
    require: (name) => {
      assert.equal(name, "electron");
      return electron;
    },
  };
  vm.runInNewContext(`${source}\nglobalThis.__testedChannels = CHANNELS;`, sandbox, {
    filename: "preload/index.js",
  });
  assert.deepEqual(JSON.parse(JSON.stringify(sandbox.__testedChannels)), expectedChannels);
  assert.equal(Object.isFrozen(sandbox.__testedChannels), true);
  assert.equal(Object.isFrozen(exposed.frameTuner), true);
  assert.deepEqual(
    Object.keys(exposed.frameTuner).sort(),
    [
      "bootstrap", "chooseProductRoot", "chooseSheet", "chooseVideo",
      "cancelJob", "discardRecovery", "exportMain", "exportVfx", "flattenFrames", "getJob",
      "importHero", "importSheet", "importVideo", "listHeroes", "onProgress", "openProject",
      "readAsset", "requestClose", "resizeFrames", "saveProject",
      "saveProjectAs", "setDirty", "replaceProject", "writeRecovery",
    ].sort(),
  );
});

test("preload setDirty, replaceProject, listHeroes, and cancelJob invoke exact contracts", async () => {
  const source = fs.readFileSync(path.join(root, "src/preload/index.js"), "utf8");
  const calls = [];
  let api;
  const sandbox = {
    Object,
    require: () => ({
      contextBridge: {exposeInMainWorld: (_name, value) => { api = value; }},
      ipcRenderer: {
        invoke: async (...args) => { calls.push(args); return {ok: true}; },
        on: () => {},
        removeListener: () => {},
      },
    }),
  };
  vm.runInNewContext(source, sandbox, {filename: "preload/index.js"});
  const document = {project_id: "p"};
  await api.setDirty(document);
  const replacement = {document, importToken: "a".repeat(64)};
  await api.replaceProject(replacement);
  await api.listHeroes();
  await api.cancelJob("job-safe");
  assert.deepEqual(calls, [
    [expectedChannels.setDirty, document],
    [expectedChannels.replaceProject, replacement],
    [expectedChannels.listHeroes],
    [expectedChannels.jobCancel, "job-safe"],
  ]);
});

test("main registers only the fixed channel set", () => {
  const {registerIpcHandlers} = require("../src/main/ipc-handlers");
  const handled = [];
  const listened = [];
  const ipcMain = {
    handle: (channel) => handled.push(channel),
    on: (channel) => listened.push(channel),
  };
  registerIpcHandlers(ipcMain, {
    invoke: async () => null,
  });
  assert.deepEqual(
    new Set([...handled, ...listened]),
    new Set(Object.values(expectedChannels).filter((value) => value !== "job:progress")),
  );
  assert.deepEqual(listened, []);
  assert.equal(handled.includes(expectedChannels.setDirty), true);
});

test("IPC validation is exact on arity, fields, paths, and ranges", () => {
  const {validateIpcInput} = require("../src/main/ipc-handlers");
  assert.throws(() => validateIpcInput(expectedChannels.bootstrap, [1]), /arguments/);
  assert.doesNotThrow(() => validateIpcInput(expectedChannels.listHeroes, []));
  assert.throws(() => validateIpcInput(expectedChannels.listHeroes, [{}]), /arguments/);
  assert.doesNotThrow(() => validateIpcInput(expectedChannels.jobCancel, ["job-safe"]));
  assert.throws(() => validateIpcInput(expectedChannels.jobCancel, ["../bad"]), /identifier/);
  assert.throws(() => validateIpcInput(expectedChannels.jobCancel, [123]), /identifier/);
  assert.throws(
    () => validateIpcInput(expectedChannels.jobCancel, ["job-safe", 1]),
    /arguments/,
  );
  assert.throws(
    () => validateIpcInput(expectedChannels.resizeFrames, [{
      assetIds: ["a"], kind: "body", state: "idle", contentScale: 1, surprise: true,
    }]),
    /unexpected field/,
  );
  assert.throws(
    () => validateIpcInput(expectedChannels.resizeFrames, [{
      assetIds: ["a"], kind: "body", state: "idle", contentScale: 1,
      canvas: [64, 64],
    }]),
    /unexpected field canvas/,
  );
  assert.throws(
    () => validateIpcInput(expectedChannels.resizeFrames, [{
      assetIds: ["C:\\secret.png"], kind: "body", state: "idle",
      contentScale: 1,
    }]),
    /paths|assetIds/,
  );
  assert.throws(
    () => validateIpcInput(expectedChannels.resizeFrames, [{
      assetIds: ["a"], kind: "body", state: "idle", contentHeight: 0,
    }]),
    /range/,
  );
  const sheet = {
    selectionId: "selection", state: "attack", kind: "body", name_prefix: "hero",
    count: 12, cols: 12, rows: 1, split_mode: "overlap-clean",
    mode: "attack-overflow", canvas: [64, 64], fixed_canvas: true,
    scale: 1, ext: [0, 16, 32],
  };
  assert.doesNotThrow(() => validateIpcInput(expectedChannels.importSheet, [sheet]));
  const sheet32 = {...sheet, canvas: [32, 32], ext: [8, 16, 32]};
  assert.doesNotThrow(() => validateIpcInput(expectedChannels.importSheet, [sheet32]));
  assert.throws(
    () => validateIpcInput(expectedChannels.importSheet, [{...sheet, ext: [8, 0, 0]}]),
    /ext/,
  );
  assert.throws(
    () => validateIpcInput(expectedChannels.importSheet, [{...sheet32, ext: [0, 0, 128]}]),
    /ext/,
  );
  for (const patch of [
    {count: 65}, {cols: 65}, {rows: 9}, {split_mode: "grid"}, {mode: "effect"},
    {fixed_canvas: false}, {ext: [0, 16]}, {canvas: [128, 64]},
  ]) {
    assert.throws(
      () => validateIpcInput(expectedChannels.importSheet, [{...sheet, ...patch}]),
    );
  }
  const video = {
    selectionId: "selection", name_prefix: "hero", state: "idle", kind: "body",
  };
  assert.throws(() => validateIpcInput(expectedChannels.importVideo, [video]), /exactly one/);
  assert.throws(
    () => validateIpcInput(expectedChannels.importVideo, [{...video, fps: 12, step: 1}]),
    /exactly one/,
  );
  assert.doesNotThrow(
    () => validateIpcInput(expectedChannels.importVideo, [{...video, fps: 12, canvas: [64, 64]}]),
  );
  assert.doesNotThrow(() => validateIpcInput(expectedChannels.importHero, [{
    name: "cao_cao",
    kind: "body",
    base_key: "hero/cao_cao",
    canvas: [64, 64],
  }]));
  assert.throws(
    () => validateIpcInput(expectedChannels.importHero, [{
      selectionId: "legacy",
      name: "cao_cao",
      kind: "body",
    }]),
    /fields/,
  );
  const replacementDocument = {
    format: "HeroDefenseAnimationProject",
    project_version: 2,
    project_id: "replacement-project",
    base_key: "hero/replacement",
    canvas: [64, 64],
    assets: {},
    states: {},
  };
  assert.doesNotThrow(() => validateIpcInput(expectedChannels.replaceProject, [{
    document: replacementDocument,
    importToken: "a".repeat(64),
  }]));
  assert.throws(
    () => validateIpcInput(expectedChannels.replaceProject, [{
      document: replacementDocument,
      importToken: "a".repeat(64),
      forceSaveAs: true,
    }]),
    /unexpected field/,
  );
  assert.throws(
    () => validateIpcInput(expectedChannels.replaceProject, [{
      document: replacementDocument,
      importToken: "../token",
    }]),
    /token/,
  );
});

test("actual session lockdown blocks network protocols and permits file", () => {
  const source = fs.readFileSync(path.join(root, "src/main/main.js"), "utf8");
  const moduleValue = {exports: {}};
  const electron = {
    app: {}, BrowserWindow: function BrowserWindow() {}, dialog: {}, ipcMain: {},
    session: {defaultSession: {}},
  };
  const sandbox = {
    URL,
    module: moduleValue,
    exports: moduleValue.exports,
    __dirname: path.join(root, "src/main"),
    process: {argv: []},
    require: (name) => {
      if (name === "electron") return electron;
      if (name === "node:path") return path;
      if (name === "../shared/channels") return expectedChannels;
      if (name === "./project-session") return {ProjectSession: class {}};
      if (name === "./worker-client") return {WorkerClient: class {}};
      if (name === "./import-service") return {ImportService: class {}};
      if (name === "./edit-service") return {EditService: class {}};
      if (name === "./export-service") return {ExportService: class {}};
      if (name === "./ipc-handlers") {
        return {createApplicationServices: () => ({}), registerIpcHandlers: () => {}};
      }
      throw new Error(`unexpected require ${name}`);
    },
  };
  sandbox.require.main = {};
  vm.runInNewContext(source, sandbox, {filename: "main.js"});
  const {lockDownSession, runRendererSmoke} = moduleValue.exports;
  assert.equal(typeof runRendererSmoke, "function");
  let listener;
  const targetSession = {
    setPermissionRequestHandler: (handler) => {
      handler(null, "camera", (allowed) => assert.equal(allowed, false));
    },
    setPermissionCheckHandler: (handler) => assert.equal(handler(), false),
    webRequest: {
      onBeforeRequest: (...args) => {
        assert.equal(args.length, 1);
        [listener] = args;
      },
    },
  };
  lockDownSession(targetSession);
  for (const protocol of ["http", "https", "ws", "wss"]) {
    listener({url: `${protocol}://example.invalid/x`}, (result) => assert.equal(result.cancel, true));
  }
  listener({url: "file:///safe/index.html"}, (result) => assert.equal(result.cancel, false));
});
