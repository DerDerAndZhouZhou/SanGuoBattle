"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const {EventEmitter} = require("node:events");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const zlib = require("node:zlib");
const {crc32} = require("./helpers/zip");

const Locator = require("../src/main/product-locator");
const {
  WorkerClient,
  sanitizeText,
  terminateProcessTree,
  waitForExit,
} = require("../src/main/worker-client");
const {ImportService} = require("../src/main/import-service");
const {EditService} = require("../src/main/edit-service");
const {
  ExportService,
  validateVfxReports,
} = require("../src/main/export-service");
const {ProjectSession} = require("../src/main/project-session");
const Archive = require("../src/main/project-archive");
const {
  createApplicationServices,
  toPublicError,
} = require("../src/main/ipc-handlers");
const CHANNELS = require("../src/shared/channels");
const ProjectModel = require("../src/shared/project-model");

let temp;
test.beforeEach(async () => {
  temp = await fs.promises.mkdtemp(path.join(os.tmpdir(), "frame-tuner-services-"));
});
test.afterEach(async () => {
  await fs.promises.rm(temp, {recursive: true, force: true});
});

async function makeProduct(parent = temp) {
  const product = path.join(parent, "Product");
  await fs.promises.mkdir(path.join(product, "Game"), {recursive: true});
  await fs.promises.mkdir(path.join(product, "ArtResource"), {recursive: true});
  return product;
}

async function linkDirectory(target, link) {
  await fs.promises.symlink(
    target,
    link,
    process.platform === "win32" ? "junction" : "dir",
  );
}

function sameTestPath(left, right) {
  return path.relative(path.resolve(left), path.resolve(right)) === "";
}

async function makeLinkedChildProduct(parent, childName) {
  const product = await makeProduct(parent);
  const outside = path.join(parent, `outside-${childName.toLowerCase()}`);
  await fs.promises.mkdir(outside, {recursive: true});
  await fs.promises.rm(path.join(product, childName), {recursive: true, force: true});
  await linkDirectory(outside, path.join(product, childName));
  return {outside, product};
}

function makeArtSwapFs(productRoot, outsideArt) {
  const artResource = path.join(productRoot, "ArtResource");
  let swapped = false;
  async function swapAfterValidation(target, value) {
    if (!swapped && sameTestPath(target, artResource)) {
      swapped = true;
      await fs.promises.rm(artResource, {recursive: true, force: true});
      await linkDirectory(outsideArt, artResource);
    }
    return value;
  }
  return {
    ...fs,
    promises: {
      ...fs.promises,
      stat: async (target, ...args) => (
        swapAfterValidation(target, await fs.promises.stat(target, ...args))
      ),
      realpath: async (target, ...args) => (
        swapAfterValidation(target, await fs.promises.realpath(target, ...args))
      ),
    },
  };
}

function blankDocument(projectId, baseKey = "hero/untitled") {
  return {
    format: "HeroDefenseAnimationProject",
    project_version: 2,
    project_id: projectId,
    base_key: baseKey,
    canvas: [64, 64],
    assets: {},
    states: {},
  };
}

test("Product root discovers upward, ignores production override, and reselects stale setting", async () => {
  const product = await makeProduct(path.join(temp, "repo"));
  const nestedExe = path.join(product, "tools", "app.exe");
  await fs.promises.mkdir(path.dirname(nestedExe), {recursive: true});
  const app = {
    getAppPath: () => path.join(temp, "missing", "app.asar"),
    getPath: () => path.join(temp, "user"),
  };
  assert.equal(await Locator.findProductRoot({
    app,
    argv: ["app", "--product-root", path.join(temp, "evil")],
    env: {},
    execPath: nestedExe,
  }), product);

  const settings = path.join(temp, "user", "settings.json");
  await fs.promises.mkdir(path.dirname(settings), {recursive: true});
  await fs.promises.writeFile(settings, JSON.stringify({productRoot: path.join(temp, "stale")}));
  const chosen = await makeProduct(path.join(temp, "chosen"));
  const selected = await Locator.findProductRoot({
    app,
    argv: [],
    env: {},
    execPath: path.join(temp, "no", "app.exe"),
    dialog: {showOpenDialog: async () => ({canceled: false, filePaths: [chosen]})},
  });
  assert.equal(selected, chosen);
  assert.equal(JSON.parse(await fs.promises.readFile(settings, "utf8")).productRoot, chosen);
});

test("Product root requires Game and ArtResource directories and forced choice opens dialog", async () => {
  const invalid = path.join(temp, "invalid");
  await fs.promises.mkdir(invalid);
  await fs.promises.writeFile(path.join(invalid, "Game"), "not a directory");
  await fs.promises.mkdir(path.join(invalid, "ArtResource"));
  assert.equal(await Locator.isProductRoot(invalid), false);

  const auto = await makeProduct(path.join(temp, "auto"));
  const chosen = await makeProduct(path.join(temp, "forced"));
  let dialogCalls = 0;
  const app = {
    getAppPath: () => path.join(auto, "tool", "app.asar"),
    getPath: () => path.join(temp, "user"),
  };
  const selected = await Locator.findProductRoot({
    app,
    execPath: path.join(auto, "tool", "app.exe"),
    forceDialog: true,
    dialog: {
      showOpenDialog: async () => {
        dialogCalls += 1;
        return {canceled: false, filePaths: [chosen]};
      },
    },
  });
  assert.equal(selected, chosen);
  assert.equal(dialogCalls, 1);
});

test("Product root validation rejects linked roots and linked direct children", async () => {
  const realProduct = await makeProduct(path.join(temp, "real"));
  assert.equal(await Locator.isProductRoot(realProduct), true);

  const linkedRoot = path.join(temp, "linked-product");
  await linkDirectory(realProduct, linkedRoot);
  assert.equal(await Locator.isProductRoot(linkedRoot), false);

  const linkedGame = await makeLinkedChildProduct(path.join(temp, "linked-game"), "Game");
  assert.equal(await Locator.isProductRoot(linkedGame.product), false);

  const linkedArt = await makeLinkedChildProduct(
    path.join(temp, "linked-art"),
    "ArtResource",
  );
  assert.equal(await Locator.isProductRoot(linkedArt.product), false);
});

test("remembered and selected Product roots reject linked direct children", async () => {
  const remembered = await makeLinkedChildProduct(
    path.join(temp, "remembered"),
    "Game",
  );
  const selected = await makeLinkedChildProduct(
    path.join(temp, "selected"),
    "ArtResource",
  );
  const userData = path.join(temp, "user");
  const settingsPath = path.join(userData, "settings.json");
  await fs.promises.mkdir(userData, {recursive: true});
  await fs.promises.writeFile(
    settingsPath,
    JSON.stringify({productRoot: remembered.product}),
  );
  const app = {
    getAppPath: () => path.join(temp, "missing", "app.asar"),
    getPath: () => userData,
  };
  let dialogCalls = 0;
  const rememberedResult = await Locator.findProductRoot({
    app,
    argv: [],
    env: {},
    execPath: path.join(temp, "missing", "app.exe"),
    dialog: {
      showOpenDialog: async () => {
        dialogCalls += 1;
        return {canceled: true, filePaths: []};
      },
    },
  });
  assert.equal(rememberedResult, null);
  assert.equal(dialogCalls, 1);

  await assert.rejects(
    () => Locator.findProductRoot({
      app,
      forceDialog: true,
      dialog: {
        showOpenDialog: async () => ({
          canceled: false,
          filePaths: [selected.product],
        }),
      },
    }),
    /有效 Product/,
  );
  assert.equal(JSON.parse(await fs.promises.readFile(settingsPath, "utf8")).productRoot,
    remembered.product);
});

test("Product validation preserves non-ENOENT diagnostics and public errors hide paths", async () => {
  const productRoot = await makeProduct();
  const outside = path.join(temp, "outside-art", "Raw_Sheet");
  const denied = new Error(`EACCES denied ${outside}`);
  denied.code = "EACCES";
  const artResource = path.join(productRoot, "ArtResource");
  const fsImpl = {
    ...fs,
    promises: {
      ...fs.promises,
      stat: async (target, ...args) => {
        if (sameTestPath(target, artResource)) throw denied;
        return fs.promises.stat(target, ...args);
      },
      lstat: async (target, ...args) => {
        if (sameTestPath(target, artResource)) throw denied;
        return fs.promises.lstat(target, ...args);
      },
    },
  };
  await assert.rejects(
    () => Locator.isProductRoot(productRoot, fsImpl),
    (error) => error === denied,
  );
  const publicError = toPublicError(denied);
  assert.equal(publicError.code, "EACCES");
  assert.doesNotMatch(publicError.message, /Raw_Sheet/);
  assert.equal(publicError.message.includes(outside), false);
});

test("canceling forced Product selection preserves the current valid root", async () => {
  const productRoot = await makeProduct();
  const app = {getPath: () => path.join(temp, "user"), getAppPath: () => temp};
  const session = new ProjectSession();
  const services = createApplicationServices({
    app,
    dialog: {showOpenDialog: async () => ({canceled: true, filePaths: []})},
    session,
    productRoot,
    importService: {},
    exportService: {productRoot},
    workerClient: {getJob: () => null},
  });
  const result = await services.invoke(CHANNELS.chooseProductRoot, []);
  assert.equal(result.productConfigured, true);
  assert.equal(await services.ensureProductRoot(), productRoot);
});

test("application services routes safe job cancellation to WorkerClient by jobId only", async () => {
  const calls = [];
  const workerClient = {
    getJob: () => null,
    cancel: async (...args) => {
      calls.push(args);
      return {accepted: true, status: "canceling"};
    },
  };
  const services = createApplicationServices({
    app: {getPath: () => path.join(temp, "user"), getAppPath: () => temp},
    dialog: {showOpenDialog: async () => ({canceled: true, filePaths: []})},
    session: new ProjectSession(),
    importService: {},
    exportService: {},
    workerClient,
  });
  assert.deepEqual(
    await services.invoke(CHANNELS.jobCancel, ["job-safe"]),
    {accepted: true, status: "canceling"},
  );
  assert.deepEqual(calls, [["job-safe"]]);
});

test("import dispatch normalizes renderer canvas arrays before worker service", async () => {
  const productRoot = await makeProduct();
  const selectedSheet = path.join(temp, "sheet.png");
  await fs.promises.writeFile(selectedSheet, png1x1());
  let captured;
  const session = new ProjectSession();
  const services = createApplicationServices({
    app: {getPath: () => path.join(temp, "user"), getAppPath: () => temp},
    dialog: {
      showOpenDialog: async () => ({canceled: false, filePaths: [selectedSheet]}),
    },
    session,
    productRoot,
    importService: {
      run: async (command, request, options) => {
        captured = {command, request, options};
        return {items: [], assetPatch: {}};
      },
    },
    exportService: {productRoot},
    workerClient: {getJob: () => null},
  });
  const selection = await services.invoke(CHANNELS.chooseSheet, []);
  await services.invoke(CHANNELS.importSheet, [{
    selectionId: selection.selectionId,
    state: "idle",
    kind: "body",
    name_prefix: "hero",
    count: 1,
    canvas: [64, 64],
  }]);
  assert.equal(captured.command, "slice_sheet");
  assert.equal(captured.request.canvas, "64x64");
  assert.equal(captured.options.sourcePath.sheet, selectedSheet);
});

test("hero discovery lists only safe top-level directories and imports by name", async () => {
  const productRoot = await makeProduct();
  const rawSheet = path.join(productRoot, "ArtResource", "Raw_Sheet");
  await fs.promises.mkdir(path.join(rawSheet, "cao_cao", "nested"), {recursive: true});
  await fs.promises.mkdir(path.join(rawSheet, "guan_yu"), {recursive: true});
  await fs.promises.mkdir(path.join(rawSheet, "Bad Name"), {recursive: true});
  await fs.promises.writeFile(path.join(rawSheet, "not_a_directory"), "not a directory");
  const outside = path.join(temp, "outside-hero");
  await fs.promises.mkdir(outside, {recursive: true});
  await fs.promises.symlink(
    outside,
    path.join(rawSheet, "escaped_link"),
    process.platform === "win32" ? "junction" : "dir",
  );

  let importCalls = 0;
  let capturedOptions;
  let openFileDialogCalls = 0;
  const session = new ProjectSession();
  const services = createApplicationServices({
    app: {getPath: () => path.join(temp, "user"), getAppPath: () => temp},
    dialog: {
      showOpenDialog: async (options) => {
        if (options.properties.includes("openFile")) openFileDialogCalls += 1;
        return {canceled: true, filePaths: []};
      },
    },
    session,
    productRoot,
    importService: {
      run: async (_command, _request, options) => {
        importCalls += 1;
        capturedOptions = options;
        return {items: [], assetPatch: {}, importToken: "a".repeat(64)};
      },
    },
    exportService: {productRoot},
    workerClient: {getJob: () => null},
  });

  const bootstrap = await services.invoke(CHANNELS.bootstrap, []);
  assert.deepEqual(bootstrap.heroNames, ["cao_cao", "guan_yu"]);
  const listed = await services.invoke(CHANNELS.listHeroes, []);
  assert.deepEqual(listed, {canceled: false, names: ["cao_cao", "guan_yu"]});

  await services.invoke(CHANNELS.importHero, [{
    name: "cao_cao",
    kind: "body",
    base_key: "hero/cao_cao",
    canvas: [64, 64],
  }]);
  assert.equal(importCalls, 1);
  assert.equal(capturedOptions.sourcePath.import_root, path.join(productRoot, "ArtResource"));
  assert.equal(openFileDialogCalls, 0);

  for (const name of ["../outside-hero", "cao_cao/nested"]) {
    await assert.rejects(
      () => services.invoke(CHANNELS.importHero, [{name, kind: "body"}]),
      /invalid hero name/,
    );
  }
  for (const name of ["not_a_directory", "escaped_link"]) {
    await assert.rejects(
      () => services.invoke(CHANNELS.importHero, [{name, kind: "body"}]),
      /角色素材目录不存在，请刷新角色列表/,
    );
  }
  assert.equal(importCalls, 1);

  await fs.promises.rm(path.join(rawSheet, "cao_cao"), {recursive: true, force: true});
  await assert.rejects(
    () => services.invoke(CHANNELS.importHero, [{
      name: "cao_cao", kind: "body", base_key: "hero/cao_cao", canvas: [64, 64],
    }]),
    /角色素材目录不存在，请刷新角色列表/,
  );
  assert.equal(importCalls, 1);

  await fs.promises.rm(rawSheet, {recursive: true, force: true});
  await assert.rejects(
    () => services.invoke(CHANNELS.importHero, [{
      name: "guan_yu", kind: "body", base_key: "hero/guan_yu", canvas: [64, 64],
    }]),
    /角色素材目录不存在，请刷新角色列表/,
  );
  assert.equal(importCalls, 1);

  await fs.promises.rm(path.join(productRoot, "Game"), {recursive: true, force: true});
  assert.deepEqual(
    await services.invoke(CHANNELS.listHeroes, []),
    {canceled: true, names: []},
  );
  await assert.rejects(
    () => services.invoke(CHANNELS.importHero, [{
      name: "guan_yu", kind: "body", base_key: "hero/guan_yu", canvas: [64, 64],
    }]),
    /Product root is required/,
  );
  await assert.rejects(() => fs.promises.stat(path.join(productRoot, "Game")), /ENOENT/);
});

test("list and import revalidate ArtResource after Product validation races", async () => {
  async function makeRaceServices(label) {
    const productRoot = await makeProduct(path.join(temp, label));
    await fs.promises.mkdir(
      path.join(productRoot, "ArtResource", "Raw_Sheet", "inside_hero"),
      {recursive: true},
    );
    const outsideArt = path.join(temp, `${label}-outside-art`);
    await fs.promises.mkdir(
      path.join(outsideArt, "Raw_Sheet", "outside_hero"),
      {recursive: true},
    );
    let importCalls = 0;
    let capturedImportRoot = null;
    const services = createApplicationServices({
      app: {
        getPath: () => path.join(temp, `${label}-user`),
        getAppPath: () => path.join(temp, `${label}-missing`, "app.asar"),
      },
      dialog: {
        showOpenDialog: async () => ({canceled: true, filePaths: []}),
      },
      session: new ProjectSession(),
      productRoot,
      importService: {
        run: async (_command, _request, options) => {
          importCalls += 1;
          capturedImportRoot = options.sourcePath.import_root;
          return {items: [], assetPatch: {}, importToken: "a".repeat(64)};
        },
      },
      exportService: {productRoot},
      workerClient: {getJob: () => null},
      fsImpl: makeArtSwapFs(productRoot, outsideArt),
    });
    return {
      getCapturedImportRoot: () => capturedImportRoot,
      getImportCalls: () => importCalls,
      outsideArt,
      services,
    };
  }

  const listRace = await makeRaceServices("list-race");
  await assert.rejects(
    () => listRace.services.invoke(CHANNELS.listHeroes, []),
    /Product/,
  );
  assert.equal(listRace.getImportCalls(), 0);

  const importRace = await makeRaceServices("import-race");
  await assert.rejects(
    () => importRace.services.invoke(CHANNELS.importHero, [{
      name: "outside_hero",
      kind: "body",
      base_key: "hero/outside_hero",
      canvas: [64, 64],
    }]),
    /Product/,
  );
  assert.equal(importRace.getImportCalls(), 0);
  assert.equal(importRace.getCapturedImportRoot(), null);
});

function fakeChild({responsePath, response, hang = false}) {
  const child = new EventEmitter();
  child.stdout = new EventEmitter();
  child.stderr = new EventEmitter();
  child.killCalled = false;
  child.kill = () => {
    child.killCalled = true;
    queueMicrotask(() => child.emit("close", null, "SIGKILL"));
  };
  if (!hang) {
    queueMicrotask(async () => {
      await fs.promises.writeFile(responsePath, JSON.stringify(response));
      child.emit("close", response.ok ? 0 : 1, null);
    });
  }
  return child;
}

test("worker selects dev/package command, aligns jobs, scopes prepareJob, and always cleans", async () => {
  const calls = [];
  let prepared;
  const app = {isPackaged: false, getPath: () => temp};
  const client = new WorkerClient({
    app,
    execPath: path.join(temp, "Frame Tuner.exe"),
    workerScript: path.join(temp, "worker", "main.py"),
    spawn: (command, args) => {
      calls.push({command, args});
      const responsePath = args[args.indexOf("--response") + 1];
      const requestPath = args[args.indexOf("--request") + 1];
      const request = JSON.parse(fs.readFileSync(requestPath, "utf8"));
      return fakeChild({
        responsePath,
        response: {protocol_version: 1, job_id: request.job_id, ok: true, result: {done: true}},
      });
    },
  });
  const value = await client.run("ping", {}, {
    prepareJob: async (jobDir) => {
      prepared = jobDir;
      await fs.promises.writeFile(path.join(jobDir, "prepared.txt"), "ok");
      await assert.rejects(
        () => client.writePreparedFile(jobDir, path.join("..", "escape.txt"), Buffer.from("x")),
        /job directory/,
      );
    },
  });
  assert.equal(value.result.done, true);
  assert.equal(calls[0].command, "python");
  assert.equal(await fs.promises.stat(prepared).catch(() => null), null);
  await assert.rejects(
    () => client.writePreparedFile(prepared, "late.txt", Buffer.from("x")),
    /prepareJob/,
  );

  const packaged = new WorkerClient({
    app: {...app, isPackaged: true},
    execPath: path.join(temp, "portable", "Frame Tuner.exe"),
    spawn: (command, args) => {
      assert.equal(command, path.join(temp, "portable", "FrameTunerWorker.exe"));
      const responsePath = args[args.indexOf("--response") + 1];
      const request = JSON.parse(fs.readFileSync(args[args.indexOf("--request") + 1], "utf8"));
      return fakeChild({
        responsePath,
        response: {protocol_version: 1, job_id: request.job_id, ok: true, result: {}},
      });
    },
  });
  await packaged.run("ping", {});

  await assert.rejects(
    () => client.run("ping", {}, {
      prepareJob: async () => {
        throw new Error("prepare failed");
      },
    }),
    /prepare failed/,
  );
  assert.deepEqual(
    await fs.promises.readdir(path.join(temp, "HeroDefenseFrameTuner")),
    [],
  );
});

test("worker publishes empty starting progress before prepare and spawn", async () => {
  const progress = [];
  let prepared = false;
  let spawned = false;
  const client = new WorkerClient({
    app: {isPackaged: false, getPath: () => temp},
    onProgress: (value) => progress.push(value),
    spawn: (_command, args) => {
      spawned = true;
      assert.equal(prepared, true);
      assert.equal(progress.length, 1);
      assert.equal(progress[0].phase, "starting");
      assert.equal(progress[0].message, "");
      const requestPath = args[args.indexOf("--request") + 1];
      const responsePath = args[args.indexOf("--response") + 1];
      const request = JSON.parse(fs.readFileSync(requestPath, "utf8"));
      return fakeChild({
        responsePath,
        response: {protocol_version: 1, job_id: request.job_id, ok: true, result: {}},
      });
    },
  });
  const result = await client.run("ping", {}, {
    prepareJob: async () => {
      assert.equal(spawned, false);
      assert.equal(progress.length, 1);
      assert.equal(progress[0].phase, "starting");
      prepared = true;
    },
  });
  assert.deepEqual(progress[0], {
    jobId: result.jobId,
    phase: "starting",
    current: 0,
    total: 1,
    message: "",
  });
});

test("worker text sanitizer preserves an intentional empty progress message", () => {
  assert.equal(sanitizeText("", "", ""), "");
  assert.equal(sanitizeText("", "", undefined), "worker failed");
});

test("worker cancel covers preparing, running, finished, and missing jobs", async () => {
  let releasePrepare;
  let prepareStarted;
  const prepareGate = new Promise((resolve) => { releasePrepare = resolve; });
  const started = new Promise((resolve) => { prepareStarted = resolve; });
  let preparingJobId;
  let prepareSpawnCalls = 0;
  const preparingClient = new WorkerClient({
    app: {isPackaged: false, getPath: () => temp},
    onProgress: (value) => {
      if (value.phase === "starting") preparingJobId = value.jobId;
    },
    spawn: () => {
      prepareSpawnCalls += 1;
      throw new Error("canceled prepare must not spawn");
    },
  });
  const preparingRun = preparingClient.run("ping", {}, {
    prepareJob: async () => {
      prepareStarted();
      await prepareGate;
    },
  });
  await started;
  assert.deepEqual(
    await preparingClient.cancel(preparingJobId),
    {accepted: true, status: "canceling"},
  );
  assert.deepEqual(
    await preparingClient.cancel(preparingJobId),
    {accepted: true, status: "canceling"},
  );
  releasePrepare();
  await assert.rejects(
    () => preparingRun,
    (error) => error.code === "JOB_CANCELED" && error.message === "job canceled",
  );
  assert.equal(prepareSpawnCalls, 0);
  assert.equal(preparingClient.getJob(preparingJobId).status, "canceled");

  let runningChild;
  let runningSpawned;
  const runningStarted = new Promise((resolve) => { runningSpawned = resolve; });
  let releaseTerminate;
  const terminateGate = new Promise((resolve) => { releaseTerminate = resolve; });
  const terminated = [];
  let runningJobId;
  const runningClient = new WorkerClient({
    app: {isPackaged: false, getPath: () => temp},
    onProgress: (value) => {
      if (value.phase === "starting") runningJobId = value.jobId;
    },
    spawn: () => {
      runningChild = fakeChild({hang: true});
      runningChild.pid = 4321;
      runningSpawned();
      return runningChild;
    },
    terminate: async (child) => {
      terminated.push(child);
      await terminateGate;
    },
  });
  const runningRun = runningClient.run("ping", {});
  await runningStarted;
  const firstCancel = runningClient.cancel(runningJobId);
  const secondCancel = runningClient.cancel(runningJobId);
  await new Promise((resolve) => setImmediate(resolve));
  assert.deepEqual(terminated, [runningChild]);
  assert.equal(terminated[0].pid, 4321);
  releaseTerminate();
  assert.deepEqual(await firstCancel, {accepted: true, status: "canceling"});
  assert.deepEqual(await secondCancel, {accepted: true, status: "canceling"});
  runningChild.emit("close", null, "SIGKILL");
  await assert.rejects(
    () => runningRun,
    (error) => error.code === "JOB_CANCELED" && error.message === "job canceled",
  );
  assert.equal(runningClient.getJob(runningJobId).status, "canceled");

  let finishedJobId;
  const finishedClient = new WorkerClient({
    app: {isPackaged: false, getPath: () => temp},
    spawn: (_command, args) => {
      const requestPath = args[args.indexOf("--request") + 1];
      const responsePath = args[args.indexOf("--response") + 1];
      const request = JSON.parse(fs.readFileSync(requestPath, "utf8"));
      return fakeChild({
        responsePath,
        response: {protocol_version: 1, job_id: request.job_id, ok: true, result: {}},
      });
    },
  });
  ({jobId: finishedJobId} = await finishedClient.run("ping", {}));
  assert.deepEqual(
    await finishedClient.cancel(finishedJobId),
    {accepted: false, status: "finished"},
  );
  assert.deepEqual(
    await finishedClient.cancel("missing-job"),
    {accepted: false, status: "missing"},
  );
  assert.deepEqual(
    await finishedClient.cancel("../bad"),
    {accepted: false, status: "missing"},
  );
});

test("process-tree termination failure wins over a later natural root close", async () => {
  let child;
  let spawned;
  const running = new Promise((resolve) => { spawned = resolve; });
  let jobId;
  const client = new WorkerClient({
    app: {isPackaged: false, getPath: () => temp},
    terminationGraceMs: 5,
    onProgress: (value) => {
      if (value.phase === "starting") jobId = value.jobId;
    },
    spawn: () => {
      child = fakeChild({hang: true});
      child.pid = 9753;
      spawned();
      return child;
    },
    terminate: async () => {
      const error = new Error("taskkill refused");
      error.code = "PROCESS_TERMINATION_FAILED";
      throw error;
    },
  });
  const run = client.run("ping", {});
  await running;
  await assert.rejects(
    () => client.cancel(jobId),
    (error) => error.code === "PROCESS_TERMINATION_FAILED",
  );
  child.emit("close", 0, null);
  await assert.rejects(
    () => run,
    (error) => error.code === "PROCESS_TERMINATION_FAILED",
  );
  assert.equal(client.getJob(jobId).status, "failed");
});

test("never-settling cancel termination fails boundedly and cannot become canceled", async () => {
  let child;
  let spawned;
  const running = new Promise((resolve) => { spawned = resolve; });
  let jobId;
  const client = new WorkerClient({
    app: {isPackaged: false, getPath: () => temp},
    terminationGraceMs: 5,
    onProgress: (value) => {
      if (value.phase === "starting") jobId = value.jobId;
    },
    spawn: () => {
      child = fakeChild({hang: true});
      child.pid = 8642;
      spawned();
      return child;
    },
    terminate: () => new Promise(() => {}),
  });
  const run = client.run("ping", {});
  await running;
  const cancelOutcome = await Promise.race([
    client.cancel(jobId).then(
      () => ({kind: "resolved"}),
      (error) => ({kind: "rejected", error}),
    ),
    new Promise((resolve) => setTimeout(() => resolve({kind: "hung"}), 100)),
  ]);
  child.emit("close", 0, null);
  const runOutcome = await run.then(
    () => ({kind: "resolved"}),
    (error) => ({kind: "rejected", error}),
  );
  assert.equal(cancelOutcome.kind, "rejected");
  assert.equal(cancelOutcome.error.code, "PROCESS_TERMINATION_FAILED");
  assert.equal(runOutcome.kind, "rejected");
  assert.equal(runOutcome.error.code, "PROCESS_TERMINATION_FAILED");
  assert.equal(client.getJob(jobId).status, "failed");
});

test("Windows process-tree termination uses only child PID and exact taskkill contract", async () => {
  const root = new EventEmitter();
  root.pid = 2468;
  root.exitCode = null;
  root.signalCode = null;
  const calls = [];
  await terminateProcessTree(root, {
    platform: "win32",
    env: {SystemRoot: "C:\\Windows"},
    spawn: (executable, args, options) => {
      calls.push({executable, args, options});
      const taskkill = new EventEmitter();
      queueMicrotask(() => taskkill.emit("close", 0, null));
      return taskkill;
    },
  });
  assert.deepEqual(calls, [{
    executable: "C:\\Windows\\System32\\taskkill.exe",
    args: ["/PID", "2468", "/T", "/F"],
    options: {windowsHide: true, shell: false, stdio: "ignore"},
  }]);

  const alreadyClosed = new EventEmitter();
  alreadyClosed.pid = 2469;
  alreadyClosed.exitCode = 0;
  alreadyClosed.signalCode = null;
  await terminateProcessTree(alreadyClosed, {
    platform: "win32",
    env: {SystemRoot: "C:\\Windows"},
    spawn: () => { throw new Error("closed root must not start taskkill"); },
  });

  const disappeared = new EventEmitter();
  disappeared.pid = 2470;
  disappeared.exitCode = null;
  disappeared.signalCode = null;
  await terminateProcessTree(disappeared, {
    platform: "win32",
    env: {SystemRoot: "C:\\Windows"},
    spawn: () => {
      const taskkill = new EventEmitter();
      queueMicrotask(() => {
        disappeared.emit("close", 0, null);
        taskkill.emit("close", 128, null);
      });
      return taskkill;
    },
  });

  const failed = new EventEmitter();
  failed.pid = 2471;
  failed.exitCode = null;
  failed.signalCode = null;
  await assert.rejects(
    () => terminateProcessTree(failed, {
      platform: "win32",
      env: {SystemRoot: "C:\\Windows"},
      spawn: () => {
        const taskkill = new EventEmitter();
        queueMicrotask(() => {
          failed.emit("close", 1, null);
          taskkill.emit("close", 1, null);
        });
        return taskkill;
      },
    }),
    (error) => error.code === "PROCESS_TERMINATION_FAILED" && /exit code 1/.test(error.message),
  );

  let invalidSpawned = false;
  const invalidRoot = new EventEmitter();
  invalidRoot.pid = "../renderer-value";
  invalidRoot.exitCode = null;
  invalidRoot.signalCode = null;
  await assert.rejects(
    () => terminateProcessTree(invalidRoot, {
      platform: "win32",
      env: {SystemRoot: "C:\\Windows"},
      spawn: () => { invalidSpawned = true; },
    }),
    /PID/,
  );
  assert.equal(invalidSpawned, false);
});

test("worker timeout reuses the injected process-tree terminator", async () => {
  let child;
  const terminated = [];
  const client = new WorkerClient({
    app: {isPackaged: false, getPath: () => temp},
    timeoutMs: 5,
    spawn: () => {
      child = fakeChild({hang: true});
      child.pid = 1357;
      return child;
    },
    terminate: async (target) => {
      terminated.push(target);
      queueMicrotask(() => target.emit("close", null, "SIGKILL"));
    },
  });
  await assert.rejects(() => client.run("ping", {}), /timed out/);
  assert.deepEqual(terminated, [child]);
  assert.equal(child.killCalled, false);
});

test("waitForExit exposes a stubborn close promise after termination grace", async () => {
  const child = fakeChild({hang: true});
  let error;
  try {
    await waitForExit(child, 5, {
      terminate: async () => {},
      terminationGraceMs: 5,
    });
  } catch (caught) {
    error = caught;
  }
  assert.match(error.message, /timed out/);
  assert.equal(error.childClosed, false);
  let closed = false;
  error.closePromise.then(() => { closed = true; });
  await new Promise((resolve) => setImmediate(resolve));
  assert.equal(closed, false);
  child.emit("close", null, "SIGKILL");
  await error.closePromise;
  assert.equal(closed, true);
});

test("waitForExit rejects boundedly when its terminator never settles", async () => {
  const child = fakeChild({hang: true});
  const startedAt = Date.now();
  const outcome = await Promise.race([
    waitForExit(child, 5, {
      terminate: () => new Promise(() => {}),
      terminationGraceMs: 5,
    }).then(
      () => ({kind: "resolved"}),
      (error) => ({kind: "rejected", error}),
    ),
    new Promise((resolve) => setTimeout(() => resolve({kind: "hung"}), 100)),
  ]);
  assert.equal(outcome.kind, "rejected");
  assert.match(outcome.error.message, /timed out/);
  assert.equal(outcome.error.childClosed, false);
  assert.ok(Date.now() - startedAt < 100);
  let closed = false;
  outcome.error.closePromise.then(() => { closed = true; });
  await new Promise((resolve) => setImmediate(resolve));
  assert.equal(closed, false);
  child.emit("close", null, "SIGKILL");
  await outcome.error.closePromise;
  assert.equal(closed, true);
});

test("worker timeout terminates process and removes temp job", async () => {
  let child;
  const client = new WorkerClient({
    app: {isPackaged: false, getPath: () => temp},
    timeoutMs: 10,
    terminate: async (target) => target.kill(),
    spawn: () => {
      child = fakeChild({hang: true});
      return child;
    },
  });
  await assert.rejects(() => client.run("ping", {}), /timed out/);
  assert.equal(child.killCalled, true);
  const jobs = path.join(temp, "HeroDefenseFrameTuner");
  assert.deepEqual(await fs.promises.readdir(jobs), []);
});

test("prepared files reject an existing hardlink without deleting its source", async () => {
  const original = path.join(temp, "original.png");
  await fs.promises.writeFile(original, "original");
  const client = new WorkerClient({
    app: {isPackaged: false, getPath: () => temp},
    spawn: () => { throw new Error("must not spawn"); },
  });
  await assert.rejects(
    () => client.run("ping", {}, {
      prepareJob: async (jobDir) => {
        const target = path.join(jobDir, "linked.png");
        await fs.promises.link(original, target);
        await client.writePreparedFile(jobDir, "linked.png", Buffer.from("replacement"));
      },
    }),
    /already exists/,
  );
  assert.equal(await fs.promises.readFile(original, "utf8"), "original");
});

test("stubborn timed-out worker remains isolated until close, then cleans", async () => {
  let child;
  const client = new WorkerClient({
    app: {isPackaged: false, getPath: () => temp},
    timeoutMs: 5,
    terminationGraceMs: 5,
    terminate: async (target) => target.kill(),
    spawn: () => {
      child = fakeChild({hang: true});
      child.kill = () => { child.killCalled = true; };
      return child;
    },
  });
  await assert.rejects(() => client.run("ping", {}), /timed out/);
  const jobsRoot = path.join(temp, "HeroDefenseFrameTuner");
  assert.equal((await fs.promises.readdir(jobsRoot)).length, 1);
  child.emit("close", null, "SIGKILL");
  await new Promise((resolve) => setTimeout(resolve, 30));
  assert.deepEqual(await fs.promises.readdir(jobsRoot), []);
});

function png1x1() {
  function chunk(type, data) {
    const name = Buffer.from(type, "ascii");
    const payload = Buffer.concat([name, data]);
    const header = Buffer.alloc(4);
    header.writeUInt32BE(data.length);
    const checksum = Buffer.alloc(4);
    checksum.writeUInt32BE(crc32(payload));
    return Buffer.concat([header, payload, checksum]);
  }
  const ihdr = Buffer.alloc(13);
  ihdr.writeUInt32BE(64, 0);
  ihdr.writeUInt32BE(64, 4);
  ihdr[8] = 8;
  ihdr[9] = 6;
  const scanlines = Buffer.alloc(64 * (1 + 64 * 4));
  for (let y = 0; y < 64; y += 1) {
    for (let x = 0; x < 64; x += 1) {
      const offset = y * 257 + 1 + x * 4;
      scanlines[offset] = 255;
      scanlines[offset + 3] = 255;
    }
  }
  return Buffer.concat([
    Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]),
    chunk("IHDR", ihdr),
    chunk("IDAT", zlib.deflateSync(scanlines)),
    chunk("IEND", Buffer.alloc(0)),
  ]);
}

function pngWithTransparentMargin() {
  function chunk(type, data) {
    const name = Buffer.from(type, "ascii");
    const payload = Buffer.concat([name, data]);
    const header = Buffer.alloc(4);
    header.writeUInt32BE(data.length);
    const checksum = Buffer.alloc(4);
    checksum.writeUInt32BE(crc32(payload));
    return Buffer.concat([header, payload, checksum]);
  }
  const ihdr = Buffer.alloc(13);
  ihdr.writeUInt32BE(64, 0);
  ihdr.writeUInt32BE(64, 4);
  ihdr[8] = 8;
  ihdr[9] = 6;
  const scanlines = Buffer.alloc(64 * (1 + 64 * 4));
  for (let y = 20; y < 44; y += 1) {
    for (let x = 20; x < 44; x += 1) {
      const offset = y * 257 + 1 + x * 4;
      scanlines[offset] = 40;
      scanlines[offset + 1] = 120;
      scanlines[offset + 2] = 220;
      scanlines[offset + 3] = 255;
    }
  }
  return Buffer.concat([
    Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]),
    chunk("IHDR", ihdr),
    chunk("IDAT", zlib.deflateSync(scanlines)),
    chunk("IEND", Buffer.alloc(0)),
  ]);
}

test("import service registers every normalized frame, deduplicates SHA, and returns no paths", async () => {
  const output = path.join(temp, "normalized");
  await fs.promises.mkdir(output);
  await fs.promises.writeFile(path.join(output, "hero_idle_0.png"), png1x1());
  await fs.promises.writeFile(path.join(output, "hero_idle_1.png"), png1x1());
  const session = new ProjectSession().replace({
    document: {
      format: "HeroDefenseAnimationProject", project_version: 2, project_id: "p",
      base_key: "hero/hero", canvas: [64, 64], assets: {}, states: {},
    },
  });
  const service = new ImportService({session});
  const imported = await service.registerNormalizedFrames(output, {kind: "body", state: "idle"});
  assert.equal(imported.items.length, 2);
  assert.equal(Object.keys(imported.assetPatch).length, 1);
  assert.equal(Object.keys(session.document.assets).length, 0);
  assert.equal(session.assets.size, 1);
  assert.deepEqual(Object.keys(imported.items[0]).sort(), ["assetId", "height", "preview", "width"]);
  assert.match(imported.items[0].preview, /^data:image\/png;base64,/);
  assert.doesNotMatch(JSON.stringify(imported), /normalized|hero_idle/);
});

test("same PNG imported effect-first and body-second keeps distinct logical assets", async () => {
  const output = path.join(temp, "logical");
  await fs.promises.mkdir(output);
  await fs.promises.writeFile(path.join(output, "same_0.png"), png1x1());
  const session = new ProjectSession().replace({
    document: {
      format: "HeroDefenseAnimationProject", project_version: 2, project_id: "p",
      base_key: "hero/hero", canvas: [64, 64], assets: {}, states: {},
    },
  });
  const service = new ImportService({session});
  const effect = await service.registerNormalizedFrames(output, {kind: "effect", state: "fx"});
  const body = await service.registerNormalizedFrames(output, {kind: "body", state: "idle"});
  assert.notEqual(effect.items[0].assetId, body.items[0].assetId);
  assert.equal(session.assets.size, 2);
  assert.equal(
    effect.assetPatch[effect.items[0].assetId].sha256,
    body.assetPatch[body.items[0].assetId].sha256,
  );
});

test("whole-hero staging binds logical canvas and directional extensions to replacement", async () => {
  const source = new ProjectSession().replace({
    document: blankDocument("canvas-contract-source", "hero/source"),
    assets: new Map(),
  });
  const service = new ImportService({
    session: source,
    tempRoot: temp,
    workerClient: {
      run: async (_command, payloadFactory) => {
        const jobRoot = path.join(temp, `canvas-contract-job-${Date.now()}-${Math.random()}`);
        await fs.promises.mkdir(jobRoot, {recursive: true});
        const payload = payloadFactory(jobRoot);
        const output = path.join(payload.output_root, "hero");
        await fs.promises.mkdir(output, {recursive: true});
        await fs.promises.writeFile(path.join(output, "cao_cao_idle_0.png"), png1x1());
        return {
          result: {
            ok: true,
            canvas: [32, 32],
            results: [{state: "idle", ext: [16, 16, 32], ok: true, frames: 1}],
          },
        };
      },
    },
  });

  async function stage() {
    return service.run("import_hero", {base_key: "hero/cao_cao"}, {
      sourcePath: {import_root: temp},
      kind: "body",
      state: "imported",
    });
  }

  function candidateFor(staged, canvas = [32, 32], ext = [16, 16, 32]) {
    const document = ProjectModel.createProject({
      baseKey: "hero/cao_cao",
      canvas,
      projectId: `canvas-contract-${Math.random()}`,
    });
    document.assets = structuredClone(staged.assetPatch);
    document.states.idle = {
      loop: true,
      hide_hp: true,
      canvas_ext: ext,
      vfx_overlay_order: "above",
      columns: [{
        id: "canvas-contract-column",
        asset_id: staged.items[0].assetId,
        duration: 0.1,
        transform: {x: 0, y: 0, scale_x: 1, scale_y: 1, opacity: 1},
      }],
      events: [],
      effect_rows: [],
    };
    assert.equal(ProjectModel.validateProject(document).ok, true);
    return document;
  }

  const directionStage = await stage();
  assert.deepEqual(directionStage.canvas, [32, 32]);
  assert.deepEqual(directionStage.stateCanvasExt, {idle: [16, 16, 32]});
  await assert.rejects(
    () => service.commitStagedHeroImport(
      directionStage.importToken,
      candidateFor(directionStage, [32, 32], [32, 0, 32]),
      () => { throw new Error("must not replace"); },
    ),
    /canvas extension/,
  );

  const canvasStage = await stage();
  await assert.rejects(
    () => service.commitStagedHeroImport(
      canvasStage.importToken,
      candidateFor(canvasStage, [64, 64], [0, 0, 0]),
      () => { throw new Error("must not replace"); },
    ),
    /project canvas/,
  );
});

test("hero import stages occurrence order and replaceProject swaps one complete session atomically", async () => {
  const output = path.join(temp, "hero-stage");
  await fs.promises.mkdir(output);
  const bytes = png1x1();
  await fs.promises.writeFile(path.join(output, "cao_cao_idle_0.png"), bytes);
  await fs.promises.writeFile(path.join(output, "cao_cao_idle_1.png"), bytes);

  const oldDigest = require("node:crypto").createHash("sha256").update(bytes).digest("hex");
  const oldMetadata = {
    entry: `assets/${oldDigest}.png`,
    sha256: oldDigest,
    width: 64,
    height: 64,
    kind: "body",
    source_state: "old",
    source_index: 0,
  };
  const oldDocument = blankDocument("old-project", "hero/old");
  oldDocument.assets.old_asset = oldMetadata;
  oldDocument.states.old = {
    loop: true,
    hide_hp: false,
    canvas_ext: [0, 0, 0],
    vfx_overlay_order: "above",
    columns: [{
      id: "old-column",
      asset_id: "old_asset",
      duration: 0.1,
      transform: {x: 0, y: 0, scale_x: 1, scale_y: 1, opacity: 1},
    }],
    events: [],
    effect_rows: [],
  };
  const oldRecoveryTime = new Date("2026-07-28T00:00:00.000Z");
  const oldFilePath = path.join(temp, "old.hdanimproj");
  const session = new ProjectSession().replace({
    filePath: oldFilePath,
    document: oldDocument,
    assets: new Map([["old_asset", {...oldMetadata, buffer: bytes}]]),
    dirty: true,
    recoveryTime: oldRecoveryTime,
  });
  const importService = new ImportService({session});
  const before = {
    filePath: session.filePath,
    document: structuredClone(session.document),
    assetIds: [...session.assets.keys()],
    dirty: session.dirty,
    recoveryTime: session.recoveryTime,
  };

  const staged = await importService.stageNormalizedFrames(output, {
    kind: "body",
    state: "imported",
    states: ["idle"],
  });
  assert.match(staged.importToken, /^[a-f0-9]{64}$/);
  assert.equal(staged.items.length, 2);
  assert.equal(staged.items[0].assetId, staged.items[1].assetId);
  assert.deepEqual(
    staged.items.map(({source_state, source_index}) => ({source_state, source_index})),
    [
      {source_state: "idle", source_index: 0},
      {source_state: "idle", source_index: 1},
    ],
  );
  assert.deepEqual({
    filePath: session.filePath,
    document: session.document,
    assetIds: [...session.assets.keys()],
    dirty: session.dirty,
    recoveryTime: session.recoveryTime,
  }, before);

  const assetId = staged.items[0].assetId;
  const replacement = blankDocument("new-project", "hero/cao_cao");
  replacement.assets = structuredClone(staged.assetPatch);
  replacement.states.idle = {
    loop: true,
    hide_hp: false,
    canvas_ext: [0, 0, 0],
    vfx_overlay_order: "above",
    columns: staged.items.map((item, index) => ({
      id: `new-column-${index}`,
      asset_id: item.assetId,
      duration: 0.0625,
      transform: {x: 0, y: 0, scale_x: 1, scale_y: 1, opacity: 1},
    })),
    events: [],
    effect_rows: [],
  };
  let savePrompts = 0;
  const firstSavePath = path.join(temp, "new-project.hdanimproj");
  let blockedRecoveryDelete = null;
  let blockRecoveryBackupDelete = false;
  const fsImpl = {
    ...fs,
    promises: {
      ...fs.promises,
      rm: async (target, options) => {
        if (blockedRecoveryDelete
            && path.resolve(target) === path.resolve(blockedRecoveryDelete)) {
          throw new Error("recovery cleanup failed");
        }
        if (blockRecoveryBackupDelete
            && path.basename(target).endsWith(".replace-recovery")) {
          throw new Error("recovery backup cleanup failed");
        }
        return fs.promises.rm(target, options);
      },
    },
  };
  const services = createApplicationServices({
    app: {getPath: () => path.join(temp, "user"), getAppPath: () => temp},
    dialog: {
      showSaveDialog: async () => {
        savePrompts += 1;
        return {canceled: false, filePath: firstSavePath};
      },
    },
    session,
    importService,
    exportService: {},
    workerClient: {getJob: () => null},
    fsImpl,
  });

  await assert.rejects(
    () => services.invoke(CHANNELS.setDirty, [replacement]),
    /project_id/,
  );
  assert.deepEqual({
    filePath: session.filePath,
    document: session.document,
    assetIds: [...session.assets.keys()],
    dirty: session.dirty,
    recoveryTime: session.recoveryTime,
  }, before);

  const incomplete = blankDocument("new-project", "hero/cao_cao");
  await assert.rejects(
    () => services.invoke(CHANNELS.replaceProject, [{
      document: incomplete,
      importToken: staged.importToken,
    }]),
    /asset closure/,
  );
  assert.equal(importService.pendingHeroImports.size, 0);
  let replacementStage = await importService.stageNormalizedFrames(output, {
    kind: "body",
    state: "imported",
    states: ["idle"],
  });
  await assert.rejects(
    () => services.invoke(CHANNELS.replaceProject, [{
      document: replacement,
      importToken: "b".repeat(64),
    }]),
    /token/,
  );
  assert.deepEqual({
    filePath: session.filePath,
    document: session.document,
    assetIds: [...session.assets.keys()],
    dirty: session.dirty,
    recoveryTime: session.recoveryTime,
  }, before);

  const recoveryPath = await Archive.writeRecovery(
    path.join(temp, "user", "recovery"),
    oldDocument,
    session.assets,
  );
  blockedRecoveryDelete = recoveryPath;
  try {
    await assert.rejects(
      () => services.invoke(CHANNELS.replaceProject, [{
        document: replacement,
        importToken: replacementStage.importToken,
      }]),
      /recovery cleanup failed/,
    );
  } finally {
    blockedRecoveryDelete = null;
  }
  assert.deepEqual({
    filePath: session.filePath,
    document: session.document,
    assetIds: [...session.assets.keys()],
    dirty: session.dirty,
    recoveryTime: session.recoveryTime,
  }, before);
  assert.equal((await fs.promises.stat(recoveryPath)).isFile(), true);
  assert.equal(importService.pendingHeroImports.size, 0);

  replacementStage = await importService.stageNormalizedFrames(output, {
    kind: "body",
    state: "imported",
    states: ["idle"],
  });
  blockRecoveryBackupDelete = true;
  try {
    await assert.rejects(
      () => services.invoke(CHANNELS.replaceProject, [{
        document: replacement,
        importToken: replacementStage.importToken,
      }]),
      /recovery backup cleanup failed/,
    );
  } finally {
    blockRecoveryBackupDelete = false;
  }
  assert.deepEqual({
    filePath: session.filePath,
    document: session.document,
    assetIds: [...session.assets.keys()],
    dirty: session.dirty,
    recoveryTime: session.recoveryTime,
  }, before);
  assert.equal((await fs.promises.stat(recoveryPath)).isFile(), true);
  assert.equal(importService.pendingHeroImports.size, 0);

  replacementStage = await importService.stageNormalizedFrames(output, {
    kind: "body",
    state: "imported",
    states: ["idle"],
  });
  const originalSessionReplace = session.replace;
  session.replace = function failAfterPartialReplace(args) {
    this.filePath = null;
    this.document = args.document;
    this.assets = args.assets;
    this.dirty = true;
    this.recoveryTime = null;
    throw new Error("session replace failed");
  };
  try {
    await assert.rejects(
      () => services.invoke(CHANNELS.replaceProject, [{
        document: replacement,
        importToken: replacementStage.importToken,
      }]),
      /session replace failed/,
    );
  } finally {
    session.replace = originalSessionReplace;
  }
  assert.deepEqual({
    filePath: session.filePath,
    document: session.document,
    assetIds: [...session.assets.keys()],
    dirty: session.dirty,
    recoveryTime: session.recoveryTime,
  }, before);
  const restoredRecovery = await Archive.openProject(recoveryPath);
  assert.deepEqual(restoredRecovery.document, oldDocument);
  assert.equal(restoredRecovery.assets.has("old_asset"), true);
  assert.equal(importService.pendingHeroImports.size, 0);

  replacementStage = await importService.stageNormalizedFrames(output, {
    kind: "body",
    state: "imported",
    states: ["idle"],
  });
  session.replace = function failWithBlockedRecoveryRollback(args) {
    this.filePath = null;
    this.document = args.document;
    this.assets = args.assets;
    this.dirty = true;
    this.recoveryTime = null;
    throw new Error("session replace failed during rollback boundary");
  };
  blockRecoveryBackupDelete = true;
  try {
    await assert.rejects(
      () => services.invoke(CHANNELS.replaceProject, [{
        document: replacement,
        importToken: replacementStage.importToken,
      }]),
      /session replace failed during rollback boundary; recovery rollback failed: recovery backup cleanup failed/,
    );
  } finally {
    blockRecoveryBackupDelete = false;
    session.replace = originalSessionReplace;
  }
  assert.deepEqual({
    filePath: session.filePath,
    document: session.document,
    assetIds: [...session.assets.keys()],
    dirty: session.dirty,
    recoveryTime: session.recoveryTime,
  }, before);
  assert.deepEqual((await Archive.openProject(recoveryPath)).document, oldDocument);
  assert.equal(importService.pendingHeroImports.size, 0);
  const recoveryNames = await fs.promises.readdir(path.dirname(recoveryPath));
  await Promise.all(recoveryNames
    .filter((name) => name.endsWith(".replace-recovery"))
    .map((name) => fs.promises.rm(path.join(path.dirname(recoveryPath), name), {force: true})));

  replacementStage = await importService.stageNormalizedFrames(output, {
    kind: "body",
    state: "imported",
    states: ["idle"],
  });
  const accepted = await services.invoke(CHANNELS.replaceProject, [{
    document: replacement,
    importToken: replacementStage.importToken,
  }]);
  assert.deepEqual(accepted.document, replacement);
  assert.equal(session.filePath, null);
  assert.equal(session.document.project_id, "new-project");
  assert.deepEqual(session.document.states.idle.columns.map((column) => column.asset_id), [
    assetId,
    assetId,
  ]);
  assert.deepEqual([...session.assets.keys()], [assetId]);
  assert.equal(session.dirty, true);
  assert.equal(session.recoveryTime, null);
  assert.equal(await fs.promises.stat(recoveryPath).catch(() => null), null);

  const acceptedSnapshot = structuredClone(session.document);
  await assert.rejects(
    () => services.invoke(CHANNELS.replaceProject, [{
      document: {...replacement, project_id: "third-project"},
      importToken: replacementStage.importToken,
    }]),
    /token/,
  );
  assert.deepEqual(session.document, acceptedSnapshot);
  const firstSave = await services.invoke(CHANNELS.saveProject, [session.document]);
  assert.equal(firstSave.canceled, false);
  assert.equal(savePrompts, 1);
  assert.equal(session.filePath, firstSavePath);
  assert.equal(session.dirty, false);
});

test("failed hero worker never mutates the current session", async () => {
  const bytes = png1x1();
  const session = new ProjectSession().replace({
    filePath: path.join(temp, "kept.hdanimproj"),
    document: blankDocument("kept-project", "hero/kept"),
    assets: new Map(),
    dirty: false,
  });
  const service = new ImportService({
    session,
    tempRoot: temp,
    workerClient: {
      run: async () => {
        throw new Error("hero worker failed");
      },
    },
  });
  const before = {
    filePath: session.filePath,
    document: structuredClone(session.document),
    assets: [...session.assets.entries()],
    dirty: session.dirty,
  };
  await assert.rejects(
    () => service.run("import_hero", {}, {
      sourcePath: {import_root: temp},
      kind: "body",
      state: "imported",
    }),
    /worker failed/,
  );
  assert.deepEqual({
    filePath: session.filePath,
    document: session.document,
    assets: [...session.assets.entries()],
    dirty: session.dirty,
  }, before);
  assert.equal(service.pendingHeroImports.size, 0);
  void bytes;
});

test("import service gives only whole-hero imports a 600-second worker timeout", async () => {
  const session = new ProjectSession().replace({
    document: blankDocument("timeout-source", "hero/timeout_source"),
    assets: new Map(),
  });
  const calls = [];
  const service = new ImportService({
    session,
    tempRoot: temp,
    workerClient: {
      run: async (command, _payloadFactory, options) => {
        calls.push({command, options});
        throw new Error("stop after options");
      },
    },
  });
  for (const command of ["import_hero", "slice_sheet", "import_video"]) {
    await assert.rejects(
      () => service.run(command, {base_key: "hero/timeout_source"}, {
        sourcePath: {import_root: temp},
        kind: "body",
        state: "idle",
      }),
      /stop after options/,
    );
  }
  assert.deepEqual(calls, [
    {command: "import_hero", options: {timeoutMs: 600000}},
    {command: "slice_sheet", options: {}},
    {command: "import_video", options: {}},
  ]);
});

test("canceled hero import leaves no reservation or staging and preserves its source session", async () => {
  const session = new ProjectSession().replace({
    filePath: path.join(temp, "cancel-source.hdanimproj"),
    document: blankDocument("cancel-source", "hero/cancel_source"),
    assets: new Map(),
    dirty: true,
    recoveryTime: new Date("2026-07-28T08:00:00.000Z"),
  });
  const before = {
    filePath: session.filePath,
    document: structuredClone(session.document),
    assets: [...session.assets.entries()],
    dirty: session.dirty,
    recoveryTime: session.recoveryTime,
  };
  let staging;
  const service = new ImportService({
    session,
    tempRoot: temp,
    workerClient: {
      run: async (_command, payloadFactory) => {
        const payload = await payloadFactory(path.join(temp, "cancel-job"));
        staging = payload.output_root;
        await fs.promises.writeFile(path.join(staging, "partial.tmp"), "partial");
        const error = new Error("job canceled");
        error.code = "JOB_CANCELED";
        throw error;
      },
    },
  });
  await assert.rejects(
    () => service.run("import_hero", {base_key: "hero/cancel_source"}, {
      sourcePath: {import_root: temp},
      kind: "body",
      state: "idle",
    }),
    (error) => error.code === "JOB_CANCELED",
  );
  assert.equal(service.pendingHeroImports.size, 0);
  assert.equal(await fs.promises.stat(staging).catch(() => null), null);
  assert.deepEqual({
    filePath: session.filePath,
    document: session.document,
    assets: [...session.assets.entries()],
    dirty: session.dirty,
    recoveryTime: session.recoveryTime,
  }, before);
});

test("hero staging releases its reserved slot after read and PNG validation failures", async () => {
  const output = path.join(temp, "staging-failures");
  await fs.promises.mkdir(output);
  const framePath = path.join(output, "failure_idle_0.png");
  await fs.promises.writeFile(framePath, Buffer.from("not-a-png"));
  const session = new ProjectSession().replace({
    document: blankDocument("staging-failure-source", "hero/staging_failure"),
    assets: new Map(),
  });
  let failRead = true;
  const fsImpl = {
    ...fs,
    promises: {
      ...fs.promises,
      readFile: async (...args) => {
        if (failRead) throw new Error("staged frame read failed");
        return fs.promises.readFile(...args);
      },
    },
  };
  const service = new ImportService({
    session,
    fsImpl,
    maxPendingTransactions: 1,
  });
  const options = {kind: "body", state: "idle", states: ["idle"]};
  await assert.rejects(
    () => service.stageNormalizedFrames(output, options),
    /staged frame read failed/,
  );
  assert.equal(service.pendingHeroImports.size, 0);
  failRead = false;
  await assert.rejects(
    () => service.stageNormalizedFrames(output, options),
    /not PNG/,
  );
  assert.equal(service.pendingHeroImports.size, 0);
  await fs.promises.writeFile(framePath, png1x1());
  const staged = await service.stageNormalizedFrames(output, options);
  assert.match(staged.importToken, /^[a-f0-9]{64}$/);
  assert.equal(service.pendingHeroImports.size, 1);
});

test("hero import reserves capacity before worker start under concurrent requests", async () => {
  const session = new ProjectSession().replace({
    document: blankDocument("capacity-source", "hero/capacity_source"),
    assets: new Map(),
  });
  let releaseWorker;
  const workerGate = new Promise((resolve) => {
    releaseWorker = resolve;
  });
  let workerCalls = 0;
  const service = new ImportService({
    session,
    tempRoot: temp,
    maxPendingTransactions: 1,
    workerClient: {
      run: async (_command, payloadFactory) => {
        workerCalls += 1;
        const payload = await payloadFactory(path.join(temp, `job-${workerCalls}`));
        await fs.promises.writeFile(
          path.join(payload.output_root, "capacity_idle_0.png"),
          png1x1(),
        );
        await workerGate;
        return {
          result: {
            ok: true,
            canvas: [64, 64],
            results: [{state: "idle", ext: [0, 0, 0]}],
          },
        };
      },
    },
  });
  const request = {
    sourcePath: {import_root: temp},
    kind: "body",
    state: "idle",
  };
  const imports = [
    service.run("import_hero", {base_key: "hero/capacity_source"}, request),
    service.run("import_hero", {base_key: "hero/capacity_source"}, request),
    service.run("import_hero", {base_key: "hero/capacity_source"}, request),
  ];
  const outcomesPromise = Promise.allSettled(imports);
  await new Promise((resolve) => setTimeout(resolve, 30));
  assert.equal(workerCalls, 1);
  assert.equal(service.pendingHeroImports.size, 1);
  releaseWorker();
  const outcomes = await outcomesPromise;
  assert.equal(outcomes.filter(({status}) => status === "fulfilled").length, 1);
  assert.equal(outcomes.filter(({status}) => status === "rejected").length, 2);
  assert.equal(service.pendingHeroImports.size, 1);
});

test("hero import rejects same-project document identity drift while worker is pending", async () => {
  const original = blankDocument("identity-source", "hero/identity_source");
  const session = new ProjectSession().replace({
    filePath: path.join(temp, "identity-source.hdanimproj"),
    document: original,
    assets: new Map(),
    dirty: false,
  });
  let releaseWorker;
  let workerStarted;
  const started = new Promise((resolve) => {
    workerStarted = resolve;
  });
  const workerGate = new Promise((resolve) => {
    releaseWorker = resolve;
  });
  const service = new ImportService({
    session,
    tempRoot: temp,
    workerClient: {
      run: async (_command, payloadFactory) => {
        const payload = await payloadFactory(path.join(temp, "identity-job"));
        await fs.promises.writeFile(
          path.join(payload.output_root, "identity_idle_0.png"),
          png1x1(),
        );
        workerStarted();
        await workerGate;
        return {result: {ok: true, results: [{state: "idle"}]}};
      },
    },
  });
  const pending = service.run("import_hero", {
    base_key: "hero/identity_source",
  }, {
    sourcePath: {import_root: temp},
    kind: "body",
    state: "idle",
  });
  await started;
  const replacementDocument = structuredClone(original);
  replacementDocument.canvas = [128, 128];
  session.replace({
    filePath: path.join(temp, "same-id-other-document.hdanimproj"),
    document: replacementDocument,
    assets: new Map(),
    dirty: true,
  });
  const expected = {
    filePath: session.filePath,
    document: structuredClone(session.document),
    assets: [...session.assets.entries()],
    dirty: session.dirty,
  };
  releaseWorker();
  await assert.rejects(() => pending, /project session|project changed|identity/i);
  assert.deepEqual({
    filePath: session.filePath,
    document: session.document,
    assets: [...session.assets.entries()],
    dirty: session.dirty,
  }, expected);
  assert.equal(service.pendingHeroImports.size, 0);
});

test("staged hero tokens are bounded and cannot cross project sessions", async () => {
  const output = path.join(temp, "bounded-stage");
  await fs.promises.mkdir(output);
  await fs.promises.writeFile(path.join(output, "hero_idle_0.png"), png1x1());
  const session = new ProjectSession().replace({
    document: blankDocument("source-project", "hero/source"),
    assets: new Map(),
  });
  const service = new ImportService({
    session,
    maxPendingTransactions: 1,
  });
  const staged = await service.stageNormalizedFrames(output, {
    kind: "body",
    state: "idle",
    states: ["idle"],
  });
  await assert.rejects(
    () => service.stageNormalizedFrames(output, {
      kind: "body",
      state: "idle",
      states: ["idle"],
    }),
    /too many pending/,
  );

  const assetId = staged.items[0].assetId;
  const candidate = blankDocument("target-project", "hero/target");
  candidate.assets = structuredClone(staged.assetPatch);
  candidate.states.idle = {
    loop: true,
    hide_hp: false,
    canvas_ext: [0, 0, 0],
    vfx_overlay_order: "above",
    columns: [{
      id: "target-column",
      asset_id: assetId,
      duration: 0.1,
      transform: {x: 0, y: 0, scale_x: 1, scale_y: 1, opacity: 1},
    }],
    events: [],
    effect_rows: [],
  };
  session.replace({
    filePath: path.join(temp, "other.hdanimproj"),
    document: blankDocument("other-project", "hero/other"),
    assets: new Map(),
    dirty: false,
  });
  const before = {
    filePath: session.filePath,
    document: structuredClone(session.document),
    assets: [...session.assets.entries()],
    dirty: session.dirty,
  };
  await assert.rejects(
    () => service.commitStagedHeroImport(staged.importToken, candidate, () => {
      throw new Error("must not reach replace");
    }),
    /another project session/,
  );
  assert.deepEqual({
    filePath: session.filePath,
    document: session.document,
    assets: [...session.assets.entries()],
    dirty: session.dirty,
  }, before);
});

test("replaceProject rechecks exact source identity after recovery preparation awaits", async () => {
  const output = path.join(temp, "commit-identity");
  await fs.promises.mkdir(output);
  await fs.promises.writeFile(path.join(output, "commit_idle_0.png"), png1x1());
  const original = blankDocument("commit-source", "hero/commit_source");
  const session = new ProjectSession().replace({
    filePath: path.join(temp, "commit-source.hdanimproj"),
    document: original,
    assets: new Map(),
    dirty: true,
    recoveryTime: new Date("2026-07-28T01:00:00.000Z"),
  });
  const importService = new ImportService({session});
  const staged = await importService.stageNormalizedFrames(output, {
    kind: "body",
    state: "idle",
    states: ["idle"],
    targetBaseKey: "hero/commit_target",
  });
  const candidate = blankDocument("commit-target", "hero/commit_target");
  candidate.assets = structuredClone(staged.assetPatch);
  candidate.states.idle = {
    loop: true,
    hide_hp: false,
    canvas_ext: [0, 0, 0],
    vfx_overlay_order: "above",
    columns: [{
      id: "commit-column",
      asset_id: staged.items[0].assetId,
      duration: 0.1,
      transform: {x: 0, y: 0, scale_x: 1, scale_y: 1, opacity: 1},
    }],
    events: [],
    effect_rows: [],
  };
  const recoveryRoot = path.join(temp, "commit-user", "recovery");
  const recoveryPath = await Archive.writeRecovery(recoveryRoot, original, session.assets);
  let releaseCopy;
  let copyStarted;
  const copyGate = new Promise((resolve) => {
    releaseCopy = resolve;
  });
  const started = new Promise((resolve) => {
    copyStarted = resolve;
  });
  const fsImpl = {
    ...fs,
    promises: {
      ...fs.promises,
      copyFile: async (...args) => {
        const result = await fs.promises.copyFile(...args);
        copyStarted();
        await copyGate;
        return result;
      },
    },
  };
  const services = createApplicationServices({
    app: {getPath: () => path.join(temp, "commit-user"), getAppPath: () => temp},
    dialog: {},
    session,
    importService,
    exportService: {},
    workerClient: {getJob: () => null},
    fsImpl,
  });
  const replacing = services.invoke(CHANNELS.replaceProject, [{
    document: candidate,
    importToken: staged.importToken,
  }]);
  await started;
  const otherDocument = structuredClone(original);
  otherDocument.canvas = [128, 128];
  session.replace({
    filePath: path.join(temp, "same-id-other-session.hdanimproj"),
    document: otherDocument,
    assets: new Map(),
    dirty: false,
    recoveryTime: new Date("2026-07-28T02:00:00.000Z"),
  });
  const expected = {
    filePath: session.filePath,
    document: structuredClone(session.document),
    assets: [...session.assets.entries()],
    dirty: session.dirty,
    recoveryTime: session.recoveryTime,
  };
  releaseCopy();
  await assert.rejects(() => replacing, /project session identity/);
  assert.deepEqual({
    filePath: session.filePath,
    document: session.document,
    assets: [...session.assets.entries()],
    dirty: session.dirty,
    recoveryTime: session.recoveryTime,
  }, expected);
  assert.equal(importService.pendingHeroImports.size, 0);
  const recovered = await Archive.openProject(recoveryPath);
  assert.deepEqual(recovered.document, original);
});

test("resize and flatten dispatch the real worker from asset IDs only", async () => {
  const buffer = png1x1();
  const digest = require("node:crypto").createHash("sha256").update(buffer).digest("hex");
  const metadata = (kind, state) => ({
    entry: `assets/${digest}.png`, sha256: digest, width: 64, height: 64,
    kind, source_state: state, source_index: 0,
  });
  const session = new ProjectSession().replace({
    document: {
      format: "HeroDefenseAnimationProject", project_version: 2, project_id: "edit",
      base_key: "hero/edit", canvas: [64, 64],
      assets: {body: metadata("body", "idle"), effect: metadata("effect", "fx")},
      states: {},
    },
    assets: new Map([
      ["body", {...metadata("body", "idle"), buffer}],
      ["effect", {...metadata("effect", "fx"), buffer}],
    ]),
  });
  const workerClient = new WorkerClient({app: {isPackaged: false, getPath: () => temp}});
  const importService = new ImportService({session, workerClient, tempRoot: temp});
  const edit = new EditService({session, workerClient, importService});
  const resized = await edit.resizeFrames({
    assetIds: ["body"], kind: "body", state: "idle",
    contentScale: 0.5,
  });
  assert.equal(resized.items.length, 1);
  const flattened = await edit.flattenFrames({
    kind: "body",
    state: "idle",
    frames: [{
      baseAssetId: "body",
      effects: [{
        assetId: "effect",
        order: "above",
        transform: {x: 0, y: 0, scale_x: 1, scale_y: 1, opacity: 0.5},
      }],
    }],
  });
  assert.equal(flattened.items.length, 1);
  assert.equal([...workerClient.jobs.values()].every((job) => job.status === "completed"), true);
});

test("hostile VFX ids and wrong verified base_key fail closed", async () => {
  for (const reports of [
    [{vfx_id: "slash"}, {vfx_id: "extra"}],
    [],
    [{vfx_id: "slash"}, {vfx_id: "slash"}],
    [{vfx_id: "../slash"}],
  ]) {
    assert.throws(() => validateVfxReports(reports, ["slash"]), /exactly match/);
  }
  const productRoot = await makeProduct();
  const document = {
    format: "HeroDefenseAnimationProject", project_version: 2, project_id: "hostile",
    base_key: "hero/hostile", canvas: [64, 64], assets: {}, states: {
      idle: {
        loop: true, hide_hp: false, canvas_ext: [0, 0, 0], vfx_overlay_order: "above", columns: [],
        events: [], effect_rows: [{
          id: "row", name: "Row", output: "vfx", embedded_order: "above",
          vfx_id: "slash", stamps: [],
        }],
      },
    },
  };
  // Add one legal body column because project semantics require non-empty states.
  const buffer = png1x1();
  const digest = require("node:crypto").createHash("sha256").update(buffer).digest("hex");
  document.assets.body = {
    entry: `assets/${digest}.png`, sha256: digest, width: 64, height: 64,
    kind: "body", source_state: "idle", source_index: 0,
  };
  document.states.idle.columns.push({
    id: "column", asset_id: "body", duration: 0.1,
    transform: {x: 0, y: 0, scale_x: 1, scale_y: 1, opacity: 1},
  });
  const session = new ProjectSession().replace({
    document,
    assets: new Map([["body", {...document.assets.body, buffer}]]),
  });
  const service = new ExportService({
    productRoot,
    session,
    compile: async () => ({
      packages: [{
        id: "slash", ok: true, bytes: Buffer.from("not-installed"),
        verifyReport: {all_ok: true, base_key: "vfx/wrong"},
      }],
    }),
    regenerateManifest: async () => ({files: 1}),
  });
  const result = await service.exportVfx(document, "idle", ["row"]);
  assert.equal(result.packages[0].ok, false);
  assert.equal(result.manifest.skipped, true);
  assert.equal(
    await fs.promises.stat(path.join(productRoot, "Game/resources/art/vfx/slash.hdanim"))
      .catch(() => null),
    null,
  );
});

test("VFX row selection is strict and manifest retries once without clearing dirty", async () => {
  const productRoot = await makeProduct();
  const bodyBuffer = Buffer.from("vfx-row-body");
  const bodyDigest = require("node:crypto")
    .createHash("sha256")
    .update(bodyBuffer)
    .digest("hex");
  const session = new ProjectSession().replace({
    dirty: true,
    document: {
      format: "HeroDefenseAnimationProject", project_version: 2, project_id: "p",
      base_key: "hero/test", canvas: [64, 64], assets: {
        body: {
          entry: `assets/${bodyDigest}.png`,
          sha256: bodyDigest,
          width: 64,
          height: 64,
          kind: "body",
          source_state: "attack",
          source_index: 0,
        },
      }, states: {
        attack: {
          loop: false, hide_hp: false, canvas_ext: [0, 0, 0], vfx_overlay_order: "above", columns: [{
            id: "column",
            asset_id: "body",
            duration: 0.1,
            transform: {x: 0, y: 0, scale_x: 1, scale_y: 1, opacity: 1},
          }],
          events: [], effect_rows: [
            {id: "a", name: "A", output: "vfx", embedded_order: "above", vfx_id: "slash", stamps: []},
            {id: "b", name: "B", output: "vfx", embedded_order: "above", vfx_id: "slash", stamps: []},
          ],
        },
      },
    },
    assets: new Map([["body", {
      entry: `assets/${bodyDigest}.png`,
      sha256: bodyDigest,
      width: 64,
      height: 64,
      kind: "body",
      source_state: "attack",
      source_index: 0,
      buffer: bodyBuffer,
    }]]),
  });
  let manifestCalls = 0;
  const service = new ExportService({
    productRoot,
    session,
    sleep: async () => {},
    compile: async ({kind, selectedVfxIds}) => ({
      packages: kind === "vfx"
        ? selectedVfxIds.map((id) => ({id, ok: true, bytes: Buffer.from(id)}))
        : [{id: "main", ok: true, bytes: Buffer.from("main")}],
    }),
    verify: async (_target, expectedBaseKey) => ({all_ok: true, base_key: expectedBaseKey}),
    regenerateManifest: async () => {
      manifestCalls += 1;
      if (manifestCalls < 3) throw new Error("manifest failed");
      return {files: 1};
    },
  });
  const result = await service.exportVfx(session.document, "attack", ["a", "b"]);
  assert.deepEqual(result.vfxIds, ["slash"]);
  assert.equal(result.manifest.degraded, true);
  assert.equal(manifestCalls, 2);
  assert.equal(session.dirty, true);
  await assert.rejects(() => service.exportVfx(session.document, "attack", ["missing"]), /checked row/);
});

test("desktop export uses the real JSONL worker compiler and installs verified packages", async () => {
  const productRoot = await makeProduct();
  const buffer = png1x1();
  const digest = require("node:crypto").createHash("sha256").update(buffer).digest("hex");
  const transform = {x: 0, y: 0, scale_x: 1, scale_y: 1, opacity: 1};
  const document = {
    format: "HeroDefenseAnimationProject",
    project_version: 2,
    project_id: "11111111-1111-4111-8111-111111111111",
    base_key: "hero/test",
    canvas: [64, 64],
    assets: {
      body: {
        entry: `assets/${digest}.png`, sha256: digest, width: 64, height: 64,
        kind: "body", source_state: "idle", source_index: 0,
      },
      effect: {
        entry: `assets/${digest}.png`, sha256: digest, width: 64, height: 64,
        kind: "effect", source_state: "fx", source_index: 0,
      },
    },
    states: {
      idle: {
        loop: true,
        hide_hp: false,
        canvas_ext: [0, 0, 0],
        vfx_overlay_order: "above",
        columns: [{id: "column", asset_id: "body", duration: 0.1, transform}],
        events: [],
        effect_rows: [{
          id: "slash-row",
          name: "Slash",
          output: "vfx",
          embedded_order: "above",
          vfx_id: "slash",
          stamps: [{
            id: "slash-stamp",
            column_id: "column",
            asset_id: "effect",
            transform,
          }],
        }],
      },
    },
  };
  const session = new ProjectSession().replace({
    document,
    dirty: true,
    assets: new Map([
      ["body", {...document.assets.body, buffer}],
      ["effect", {...document.assets.effect, buffer}],
    ]),
  });
  const workerClient = new WorkerClient({
    app: {isPackaged: false, getPath: () => temp},
  });
  const service = new ExportService({productRoot, session, workerClient});

  const main = await service.exportMain(document);
  const vfx = await service.exportVfx(document, "idle", ["slash-row"]);

  assert.equal(main.packages[0].ok, true);
  assert.equal(vfx.packages[0].ok, true);
  assert.equal(session.dirty, true);
  assert.equal(
    (await fs.promises.stat(path.join(productRoot, "Game/resources/art/hero/test.hdanim"))).isFile(),
    true,
  );
  assert.equal(
    (await fs.promises.stat(path.join(productRoot, "Game/resources/art/vfx/slash.hdanim"))).isFile(),
    true,
  );
  assert.equal(
    (await fs.promises.stat(path.join(productRoot, "Game/manifest.json"))).isFile(),
    true,
  );
});

test("project lifecycle rejects hdanim, saves defaults, and restores recovery copies", async () => {
  const productRoot = await makeProduct();
  const userData = path.join(temp, "user");
  const buffer = png1x1();
  const digest = require("node:crypto").createHash("sha256").update(buffer).digest("hex");
  const document = {
    format: "HeroDefenseAnimationProject",
    project_version: 2,
    project_id: "22222222-2222-4222-8222-222222222222",
    base_key: "hero/lifecycle",
    canvas: [64, 64],
    assets: {
      body: {
        entry: `assets/${digest}.png`, sha256: digest, width: 64, height: 64,
        kind: "body", source_state: "idle", source_index: 0,
      },
    },
    states: {
      idle: {
        loop: true, hide_hp: false, canvas_ext: [0, 0, 0], vfx_overlay_order: "above",
        columns: [{
          id: "column", asset_id: "body", duration: 0.1,
          transform: {x: 0, y: 0, scale_x: 1, scale_y: 1, opacity: 1},
        }],
        events: [],
        effect_rows: [],
      },
    },
  };
  const assets = new Map([["body", {...document.assets.body, buffer}]]);
  const session = new ProjectSession().replace({document, assets, dirty: true});
  let openTarget = path.join(temp, "runtime.hdanim");
  await fs.promises.writeFile(openTarget, "runtime");
  let saveDialogCalls = 0;
  const dialog = {
    showOpenDialog: async () => ({canceled: false, filePaths: [openTarget]}),
    showMessageBox: async () => ({response: 1}),
    showSaveDialog: async ({defaultPath}) => {
      saveDialogCalls += 1;
      return {canceled: false, filePath: defaultPath};
    },
  };
  const app = {getPath: (name) => name === "userData" ? userData : temp, getAppPath: () => temp};
  const services = createApplicationServices({
    app,
    dialog,
    session,
    productRoot,
    importService: {},
    exportService: {productRoot},
    workerClient: {getJob: () => null},
  });
  await assert.rejects(
    () => services.invoke(CHANNELS.openProject, []),
    /游戏运行包，不能编辑/,
  );

  session.markDirty(true);
  const saved = await services.invoke(CHANNELS.saveProject, [document]);
  assert.equal(saved.canceled, false);
  assert.equal(saveDialogCalls, 1);
  const formal = path.join(
    productRoot,
    "ArtResource/animation_projects/lifecycle.hdanimproj",
  );
  assert.equal((await fs.promises.stat(formal)).isFile(), true);
  assert.equal(session.dirty, false);

  const saveAsTarget = path.join(temp, "copy.hdanimproj");
  dialog.showSaveDialog = async () => ({canceled: false, filePath: saveAsTarget});
  session.markDirty(true);
  const saveAs = await services.invoke(CHANNELS.saveProjectAs, [document]);
  assert.equal(saveAs.canceled, false);
  assert.equal((await fs.promises.stat(saveAsTarget)).isFile(), true);
  assert.equal(session.filePath, saveAsTarget);

  session.markDirty(true);
  await services.invoke(CHANNELS.writeRecovery, [document]);
  const recovery = path.join(
    userData,
    "recovery",
    `${document.project_id}.hdanimproj.recovery`,
  );
  assert.equal((await fs.promises.stat(recovery)).isFile(), true);

  const restoredSession = new ProjectSession();
  dialog.showMessageBox = async () => ({response: 0});
  const restored = createApplicationServices({
    app,
    dialog,
    session: restoredSession,
    productRoot,
    importService: {},
    exportService: {productRoot},
    workerClient: {getJob: () => null},
  });
  const bootstrap = await restored.invoke(CHANNELS.bootstrap, []);
  assert.equal(bootstrap.recovery.restored, true);
  assert.equal(restoredSession.dirty, true);
  assert.equal(restoredSession.document.base_key, "hero/lifecycle");
});

test("opening the same dirty project after Save uses the newly saved disk document", async () => {
  const productRoot = await makeProduct();
  const target = path.join(temp, "same.hdanimproj");
  const userData = path.join(temp, "same-user");
  const app = {getPath: (name) => name === "userData" ? userData : temp, getAppPath: () => temp};
  const session = new ProjectSession().replace({
    document: blankDocument("same-project", "hero/before"),
    assets: new Map(),
    dirty: true,
  });
  const dialog = {
    showSaveDialog: async () => ({canceled: false, filePath: target}),
    showOpenDialog: async () => ({canceled: false, filePaths: [target]}),
    showMessageBox: async () => ({response: 0}),
  };
  const services = createApplicationServices({
    app, dialog, session, productRoot,
    importService: {}, exportService: {productRoot}, workerClient: {getJob: () => null},
  });
  await services.invoke(CHANNELS.saveProjectAs, [session.document]);
  const edited = blankDocument("same-project", "hero/after");
  await services.invoke(CHANNELS.setDirty, [edited]);
  const opened = await services.invoke(CHANNELS.openProject, []);
  const disk = await Archive.openProject(target);
  assert.equal(disk.document.base_key, "hero/after");
  assert.equal(opened.document.base_key, "hero/after");
  assert.equal(session.document.base_key, "hero/after");
  assert.equal(session.dirty, false);
});

test("clean and dirty exports preserve the caller's original dirty state", async () => {
  const productRoot = await makeProduct();
  const buffer = png1x1();
  const digest = require("node:crypto").createHash("sha256").update(buffer).digest("hex");
  const transform = {x: 0, y: 0, scale_x: 1, scale_y: 1, opacity: 1};
  const document = {
    ...blankDocument("export-dirty", "hero/export_dirty"),
    assets: {
      body: {
        entry: `assets/${digest}.png`, sha256: digest, width: 64, height: 64,
        kind: "body", source_state: "idle", source_index: 0,
      },
    },
    states: {
      idle: {
        loop: true, hide_hp: false, canvas_ext: [0, 0, 0], vfx_overlay_order: "above",
        columns: [{id: "column", asset_id: "body", duration: 0.1, transform}],
        events: [],
        effect_rows: [{
          id: "row", name: "Row", output: "vfx", embedded_order: "above",
          vfx_id: "slash", stamps: [],
        }],
      },
    },
  };
  const session = new ProjectSession().replace({
    document,
    assets: new Map([["body", {...document.assets.body, buffer}]]),
    dirty: false,
  });
  const exportService = new ExportService({
    productRoot,
    session,
    compile: async ({kind, selectedVfxIds = []}) => ({
      packages: kind === "main"
        ? [{id: "main", ok: true, bytes: Buffer.from("main")}]
        : selectedVfxIds.map((id) => ({id, ok: true, bytes: Buffer.from(id)})),
    }),
    verify: async (_file, expected) => ({all_ok: true, base_key: expected}),
    regenerateManifest: async () => ({files: 1}),
  });
  const services = createApplicationServices({
    app: {getPath: () => path.join(temp, "user"), getAppPath: () => temp},
    dialog: {},
    session,
    productRoot,
    importService: {},
    exportService,
    workerClient: {getJob: () => null},
  });
  await services.invoke(CHANNELS.exportMain, [document]);
  assert.equal(session.dirty, false);
  session.markDirty(true);
  await services.invoke(CHANNELS.exportVfx, [{document, state: "idle", rowIds: ["row"]}]);
  assert.equal(session.dirty, true);
});

test("Product revalidation cannot overwrite later edits and exports use frozen assets", async () => {
  const productRoot = await makeProduct();
  const buffer = png1x1();
  const digest = require("node:crypto").createHash("sha256").update(buffer).digest("hex");
  const original = {
    ...blankDocument("export-concurrent", "hero/before_export"),
    assets: {
      body: {
        entry: `assets/${digest}.png`,
        sha256: digest,
        width: 64,
        height: 64,
        kind: "body",
        source_state: "idle",
        source_index: 0,
      },
    },
  };
  const edited = blankDocument("export-concurrent", "hero/edited_during_export");
  const session = new ProjectSession().replace({
    document: original,
    assets: new Map([["body", {...original.assets.body, buffer}]]),
    dirty: false,
  });
  let signalValidationStarted;
  let releaseValidation;
  const validationStarted = new Promise((resolve) => { signalValidationStarted = resolve; });
  const validationGate = new Promise((resolve) => { releaseValidation = resolve; });
  const gatedPromises = Object.create(fs.promises);
  gatedPromises.lstat = async (candidate, ...args) => {
    if (path.resolve(candidate) === path.resolve(productRoot)) {
      signalValidationStarted();
      await validationGate;
    }
    return fs.promises.lstat(candidate, ...args);
  };
  let exported;
  const services = createApplicationServices({
    app: {getPath: () => path.join(temp, "user"), getAppPath: () => temp},
    dialog: {},
    session,
    productRoot,
    importService: {},
    fsImpl: {promises: gatedPromises},
    exportService: {
      productRoot,
      exportMain: async (document, assets) => {
        exported = {document, assets};
        return {packages: []};
      },
    },
    workerClient: {getJob: () => null},
  });

  const exporting = services.invoke(CHANNELS.exportMain, [original]);
  await validationStarted;
  await services.invoke(CHANNELS.setDirty, [edited]);
  assert.equal(session.assets.has("body"), false);
  releaseValidation();
  await exporting;

  assert.equal(session.document.base_key, edited.base_key);
  assert.equal(session.dirty, true);
  assert.equal(exported.document.base_key, original.base_key);
  assert.deepEqual([...exported.assets.keys()], ["body"]);
  assert.deepEqual(exported.assets.get("body").buffer, buffer);
  assert.notEqual(exported.assets.get("body").buffer, buffer);
});

test("Product selection cannot dirty a project saved while VFX export waits", async () => {
  const chosenProduct = await makeProduct(path.join(temp, "chosen"));
  const staleProduct = path.join(temp, "stale-product");
  const saveTarget = path.join(temp, "saved-during-export.hdanimproj");
  const saveDocument = blankDocument("export-save-concurrent", "hero/saved_during_export");
  await Archive.saveProject(saveTarget, saveDocument, new Map());
  const saveSession = new ProjectSession().replace({
    filePath: saveTarget,
    document: saveDocument,
    assets: new Map(),
    dirty: true,
  });
  let signalDialogStarted;
  let releaseDialog;
  const dialogStarted = new Promise((resolve) => { signalDialogStarted = resolve; });
  const dialogGate = new Promise((resolve) => { releaseDialog = resolve; });
  let exported;
  const saveServices = createApplicationServices({
    app: {
      getPath: (name) => name === "userData"
        ? path.join(temp, "save-user")
        : path.join(temp, "missing-temp"),
      getAppPath: () => path.join(temp, "missing-app", "app.asar"),
    },
    dialog: {
      showOpenDialog: async () => {
        signalDialogStarted();
        await dialogGate;
        return {canceled: false, filePaths: [chosenProduct]};
      },
    },
    session: saveSession,
    productRoot: staleProduct,
    importService: {},
    exportService: {
      productRoot: staleProduct,
      exportVfx: async (document, state, rowIds, assets) => {
        exported = {document, state, rowIds, assets};
        return {packages: []};
      },
    },
    workerClient: {getJob: () => null},
  });

  const vfxRequest = {
    document: saveDocument,
    state: "idle",
    rowIds: ["row"],
  };
  const saveExporting = saveServices.invoke(CHANNELS.exportVfx, [vfxRequest]);
  await dialogStarted;
  vfxRequest.state = "changed-after-request";
  vfxRequest.rowIds.push("later-row");
  await saveServices.invoke(CHANNELS.saveProject, [saveDocument]);
  assert.equal(saveSession.dirty, false);
  releaseDialog();
  await saveExporting;

  assert.equal(saveSession.document.base_key, saveDocument.base_key);
  assert.equal(saveSession.dirty, false);
  assert.equal(exported.document.base_key, saveDocument.base_key);
  assert.equal(exported.state, "idle");
  assert.deepEqual(exported.rowIds, ["row"]);
  assert.equal(exported.assets.size, 0);
});

test("failed Product selection cannot overwrite edits made while export waits", async () => {
  const staleProduct = path.join(temp, "failed-product");
  const original = blankDocument("failed-product-export", "hero/export_requested");
  const edited = blankDocument("failed-product-export", "hero/edited_while_waiting");
  const session = new ProjectSession().replace({
    document: original,
    assets: new Map(),
    dirty: false,
  });
  let signalDialogStarted;
  let releaseDialog;
  const dialogStarted = new Promise((resolve) => { signalDialogStarted = resolve; });
  const dialogGate = new Promise((resolve) => { releaseDialog = resolve; });
  const services = createApplicationServices({
    app: {
      getPath: (name) => name === "userData"
        ? path.join(temp, "failed-user")
        : path.join(temp, "missing-temp"),
      getAppPath: () => path.join(temp, "missing-app", "app.asar"),
    },
    dialog: {
      showOpenDialog: async () => {
        signalDialogStarted();
        await dialogGate;
        return {canceled: true, filePaths: []};
      },
    },
    session,
    productRoot: staleProduct,
    importService: {},
    exportService: {productRoot: staleProduct},
    workerClient: {getJob: () => null},
  });

  const exporting = services.invoke(CHANNELS.exportMain, [original]);
  await dialogStarted;
  await services.invoke(CHANNELS.setDirty, [edited]);
  releaseDialog();
  await assert.rejects(exporting, /Product root is required/);

  assert.equal(session.document.base_key, edited.base_key);
  assert.equal(session.dirty, true);
});

test("saving an existing project needs no Product and first Save As works without Product", async () => {
  const existing = path.join(temp, "existing.hdanimproj");
  const arbitrary = path.join(temp, "arbitrary", "picked.hdanimproj");
  const document = blankDocument("save-without-product", "hero/without_product");
  await fs.promises.mkdir(path.dirname(existing), {recursive: true});
  await Archive.saveProject(existing, document, new Map());
  const app = {
    getPath: (name) => name === "userData" ? path.join(temp, "user") : temp,
    getAppPath: () => path.join(temp, "missing", "app.asar"),
  };
  let directoryPrompts = 0;
  let savePrompts = 0;
  let saveResult = {canceled: false, filePath: arbitrary};
  const dialog = {
    showOpenDialog: async () => {
      directoryPrompts += 1;
      return {canceled: true, filePaths: []};
    },
    showSaveDialog: async (options) => {
      savePrompts += 1;
      assert.equal(Object.hasOwn(options, "defaultPath"), false);
      return saveResult;
    },
  };
  const existingSession = new ProjectSession().replace({
    filePath: existing,
    document,
    assets: new Map(),
    dirty: true,
  });
  const existingServices = createApplicationServices({
    app, dialog, session: existingSession, productRoot: null,
    importService: {}, exportService: {}, workerClient: {getJob: () => null},
  });
  const existingSaved = await existingServices.invoke(CHANNELS.saveProject, [document]);
  assert.equal(existingSaved.canceled, false);
  assert.equal(directoryPrompts, 0);
  assert.equal(savePrompts, 0);

  const freshSession = new ProjectSession().replace({
    document: blankDocument("fresh-save-without-product", "hero/fresh_without_product"),
    assets: new Map(),
    dirty: true,
  });
  const freshServices = createApplicationServices({
    app, dialog, session: freshSession, productRoot: null,
    importService: {}, exportService: {}, workerClient: {getJob: () => null},
  });
  saveResult = {canceled: true};
  const canceled = await freshServices.invoke(CHANNELS.saveProject, [freshSession.document]);
  assert.equal(canceled.canceled, true);
  assert.equal(freshSession.dirty, true);
  saveResult = {canceled: false, filePath: arbitrary};
  const saved = await freshServices.invoke(CHANNELS.saveProjectAs, [freshSession.document]);
  assert.equal(saved.canceled, false);
  assert.equal((await fs.promises.stat(arbitrary)).isFile(), true);
  assert.equal(directoryPrompts, 0);
  assert.equal(savePrompts, 2);
});

test("export and name-only importHero revalidate Product and pin ArtResource Raw_Sheet", async () => {
  const productRoot = await makeProduct();
  const heroDir = path.join(productRoot, "ArtResource", "Raw_Sheet", "cao_cao");
  await fs.promises.mkdir(heroDir, {recursive: true});
  const session = new ProjectSession();
  let importCalls = 0;
  let capturedOptions;
  let exportCalls = 0;
  const dialog = {
    showOpenDialog: async () => ({canceled: true, filePaths: []}),
  };
  const exportService = {
    productRoot,
    exportMain: async () => { exportCalls += 1; },
    exportVfx: async () => { exportCalls += 1; },
  };
  const services = createApplicationServices({
    app: {
      getPath: () => path.join(temp, "user"),
      getAppPath: () => path.join(temp, "missing", "app.asar"),
    },
    dialog,
    session,
    productRoot,
    importService: {
      run: async (_command, _request, options) => {
        importCalls += 1;
        capturedOptions = options;
        return {items: [], assetPatch: {}};
      },
    },
    exportService,
    workerClient: {getJob: () => null},
  });

  await services.invoke(CHANNELS.importHero, [{
    name: "cao_cao", kind: "body",
  }]);
  assert.equal(importCalls, 1);
  assert.equal(capturedOptions.sourcePath.import_root, path.join(productRoot, "ArtResource"));

  await fs.promises.rm(path.join(productRoot, "Game"), {recursive: true});
  await assert.rejects(() => services.invoke(CHANNELS.exportMain, [session.document]), /Product/);
  await assert.rejects(
    () => services.invoke(CHANNELS.exportVfx, [{
      document: session.document, state: "missing", rowIds: ["row"],
    }]),
    /Product/,
  );
  await assert.rejects(
    () => services.invoke(CHANNELS.importHero, [{
      name: "cao_cao", kind: "body",
    }]),
    /Product/,
  );
  assert.equal(exportCalls, 0);
  assert.equal(importCalls, 1);
  assert.equal(await fs.promises.stat(path.join(productRoot, "Game")).catch(() => null), null);
});

test("recovery writes and deletes serialize, and delete failure never clears dirty", async () => {
  const productRoot = await makeProduct();
  const target = path.join(temp, "queued.hdanimproj");
  const session = new ProjectSession().replace({
    document: blankDocument("queued-recovery", "hero/queued"),
    assets: new Map(),
    dirty: true,
  });
  let releaseWrite;
  let writeStarted;
  const started = new Promise((resolve) => { writeStarted = resolve; });
  const gate = new Promise((resolve) => { releaseWrite = resolve; });
  const order = [];
  const originalWrite = Archive.writeRecovery;
  const originalRemove = Archive.removeRecovery;
  Archive.writeRecovery = async () => {
    order.push("write-start");
    writeStarted();
    await gate;
    order.push("write-end");
  };
  Archive.removeRecovery = async () => {
    order.push("remove");
  };
  try {
    const services = createApplicationServices({
      app: {getPath: () => path.join(temp, "user"), getAppPath: () => temp},
      dialog: {
        showMessageBox: async () => ({response: 1}),
        showSaveDialog: async () => ({canceled: false, filePath: target}),
      },
      session,
      productRoot,
      importService: {},
      exportService: {productRoot},
      workerClient: {getJob: () => null},
    });
    const writing = services.invoke(CHANNELS.writeRecovery, [session.document]);
    await started;
    const discarding = services.confirmDirty();
    await new Promise((resolve) => setTimeout(resolve, 10));
    assert.equal(session.dirty, true);
    assert.deepEqual(order, ["write-start"]);
    releaseWrite();
    await Promise.all([writing, discarding]);
    assert.deepEqual(order, ["write-start", "write-end", "remove"]);
    assert.equal(session.dirty, false);

    session.markDirty(true);
    Archive.removeRecovery = async () => { throw new Error("delete blocked"); };
    await assert.rejects(() => services.confirmDirty(), /delete blocked/);
    assert.equal(session.dirty, true);
  } finally {
    Archive.writeRecovery = originalWrite;
    Archive.removeRecovery = originalRemove;
  }
});

test("save queues recovery deletion behind an in-flight write", async () => {
  const productRoot = await makeProduct();
  const target = path.join(temp, "queued-save.hdanimproj");
  const session = new ProjectSession().replace({
    document: blankDocument("queued-save", "hero/queued_save"),
    assets: new Map(),
    dirty: true,
  });
  let releaseWrite;
  let releaseRemove;
  let writeStarted;
  let removeStarted;
  const started = new Promise((resolve) => { writeStarted = resolve; });
  const gate = new Promise((resolve) => { releaseWrite = resolve; });
  const removing = new Promise((resolve) => { removeStarted = resolve; });
  const removeGate = new Promise((resolve) => { releaseRemove = resolve; });
  const order = [];
  let writeCount = 0;
  const originalWrite = Archive.writeRecovery;
  const originalRemove = Archive.removeRecovery;
  Archive.writeRecovery = async () => {
    writeCount += 1;
    order.push(`write-${writeCount}-start`);
    if (writeCount === 1) {
      writeStarted();
      await gate;
    }
    order.push(`write-${writeCount}-end`);
  };
  Archive.removeRecovery = async () => {
    order.push("remove-start");
    removeStarted();
    await removeGate;
    order.push("remove-end");
  };
  try {
    const services = createApplicationServices({
      app: {getPath: () => path.join(temp, "user"), getAppPath: () => temp},
      dialog: {showSaveDialog: async () => ({canceled: false, filePath: target})},
      session, productRoot,
      importService: {}, exportService: {productRoot}, workerClient: {getJob: () => null},
    });
    const writing = services.invoke(CHANNELS.writeRecovery, [session.document]);
    await started;
    const saving = services.invoke(CHANNELS.saveProjectAs, [session.document]);
    await new Promise((resolve) => setTimeout(resolve, 10));
    assert.deepEqual(order, ["write-1-start"]);
    assert.equal(session.dirty, true);
    releaseWrite();
    await removing;
    const timerWrite = services.invoke(CHANNELS.writeRecovery, [session.document]);
    const timerOutcome = await Promise.race([
      timerWrite.then(() => "resolved"),
      new Promise((resolve) => setTimeout(() => resolve("blocked"), 20)),
    ]);
    assert.equal(timerOutcome, "resolved");
    releaseRemove();
    await Promise.all([writing, saving, timerWrite]);
    assert.deepEqual(order, [
      "write-1-start", "write-1-end", "remove-start", "remove-end",
    ]);
    assert.equal(writeCount, 1);
    assert.equal(session.dirty, false);

    session.markDirty(true);
    Archive.removeRecovery = async () => { throw new Error("save delete blocked"); };
    await assert.rejects(
      () => services.invoke(CHANNELS.saveProject, [session.document]),
      /save delete blocked/,
    );
    assert.equal(session.dirty, true);
  } finally {
    Archive.writeRecovery = originalWrite;
    Archive.removeRecovery = originalRemove;
  }
});

test("worker domain failure flags reject import instead of returning an empty patch", async () => {
  const session = new ProjectSession().replace({
    document: blankDocument("import-failure"),
    assets: new Map(),
  });
  for (const [command, result] of [
    ["slice_sheet", {all_passed: false}],
    ["import_hero", {ok: false}],
    ["import_video", {ok: false}],
  ]) {
    const service = new ImportService({
      session,
      tempRoot: temp,
      workerClient: {run: async () => ({result})},
    });
    await assert.rejects(
      () => service.run(command, {}, {
        sourcePath: {},
        kind: "body",
        state: "idle",
      }),
      (error) => {
        assert.match(error.message, /import failed/i);
        assert.doesNotMatch(error.message, /[A-Za-z]:[\\/]|\\\\/);
        return true;
      },
    );
    assert.equal(service.pendingHeroImports.size, 0);
  }
});

test("formal temp package is always independently verified and failed verify preserves old bytes", async () => {
  const productRoot = await makeProduct();
  const target = path.join(productRoot, "Game", "resources", "art", "hero", "verify_temp.hdanim");
  await fs.promises.mkdir(path.dirname(target), {recursive: true});
  await fs.promises.writeFile(target, "old-package");
  const document = blankDocument("verify-temp", "hero/verify_temp");
  const session = new ProjectSession().replace({document, assets: new Map()});
  const calls = [];
  const service = new ExportService({
    productRoot,
    session,
    compile: async () => ({
      packages: [{
        id: "main",
        ok: true,
        bytes: Buffer.from("new-package"),
        verifyReport: {all_ok: true, base_key: document.base_key},
      }],
    }),
    verify: async (file, expected) => {
      calls.push({file, expected});
      throw new Error("temp verify failed");
    },
    regenerateManifest: async () => ({files: 1}),
  });
  const result = await service.exportMain(document);
  assert.equal(calls.length, 1);
  assert.equal(path.dirname(calls[0].file), path.dirname(target));
  assert.match(path.basename(calls[0].file), /^\.verify_temp\.hdanim\..+\.tmp$/);
  assert.equal(calls[0].expected, document.base_key);
  assert.equal(result.packages[0].ok, false);
  assert.equal(await fs.promises.readFile(target, "utf8"), "old-package");
});

test("default verifier receives the formal temp directly and leaves no verification copies", async () => {
  const productRoot = await makeProduct();
  const document = blankDocument("default-verify", "hero/default_verify");
  const session = new ProjectSession().replace({document, assets: new Map()});
  const payloads = [];
  let manifestFiles = [];
  const service = new ExportService({
    productRoot,
    session,
    compile: async () => ({
      packages: [{id: "main", ok: true, bytes: Buffer.from("package")}],
    }),
    workerClient: {
      run: async (command, payload) => {
        assert.equal(command, "verify_bundle");
        payloads.push(payload);
        const formalDir = path.join(productRoot, "Game", "resources", "art", "hero");
        assert.equal(path.dirname(payload.bundle), formalDir);
        assert.match(path.basename(payload.bundle), /^\.default_verify\.hdanim\..+\.tmp$/);
        const names = await fs.promises.readdir(formalDir);
        assert.deepEqual(
          names.filter((name) => name.startsWith(".frame-tuner-verify-")),
          [],
        );
        assert.deepEqual(names.filter((name) => name.endsWith(".hdanim")), []);
        assert.deepEqual(await fs.promises.readFile(payload.bundle), Buffer.from("package"));
        return {result: {all_ok: true, base_key: document.base_key}};
      },
    },
    regenerateManifest: async () => {
      const artRoot = path.join(productRoot, "Game", "resources", "art");
      manifestFiles = await fs.promises.readdir(artRoot, {recursive: true});
      assert.deepEqual(
        manifestFiles.filter((name) => name.includes(".frame-tuner-verify-")),
        [],
      );
      assert.equal(manifestFiles.filter((name) => name.endsWith(".hdanim")).length, 1);
      return {files: 1};
    },
  });
  const result = await service.exportMain(document);
  assert.equal(result.packages[0].ok, true, result.packages[0].error);
  assert.equal(payloads[0].expected_base_key, document.base_key);
  const formalDir = path.join(productRoot, "Game", "resources", "art", "hero");
  const installedNames = await fs.promises.readdir(formalDir);
  assert.deepEqual(
    installedNames.filter((name) => (
      name.startsWith(".frame-tuner-verify-") || name.endsWith(".tmp")
    )),
    [],
  );
  assert.deepEqual(
    installedNames.filter((name) => name.endsWith(".hdanim")),
    ["default_verify.hdanim"],
  );
  assert.equal(manifestFiles.some((name) => name.includes(".frame-tuner-verify-")), false);

  const failedDocument = blankDocument("default-verify-fail", "hero/default_verify_fail");
  const failedSession = new ProjectSession().replace({
    document: failedDocument,
    assets: new Map(),
  });
  let manifestCalls = 0;
  const failedService = new ExportService({
    productRoot,
    session: failedSession,
    compile: async () => ({
      packages: [{id: "main", ok: true, bytes: Buffer.from("failed-package")}],
    }),
    workerClient: {
      run: async (command, payload) => {
        assert.equal(command, "verify_bundle");
        assert.equal(path.dirname(payload.bundle), formalDir);
        assert.match(
          path.basename(payload.bundle),
          /^\.default_verify_fail\.hdanim\..+\.tmp$/,
        );
        const names = await fs.promises.readdir(formalDir);
        assert.deepEqual(
          names.filter((name) => name.startsWith(".frame-tuner-verify-")),
          [],
        );
        throw new Error("verify rejected");
      },
    },
    regenerateManifest: async () => {
      manifestCalls += 1;
      return {files: 1};
    },
  });
  const failed = await failedService.exportMain(failedDocument);
  assert.equal(failed.packages[0].ok, false);
  assert.equal(manifestCalls, 0);
  const afterFailureNames = await fs.promises.readdir(formalDir);
  assert.deepEqual(
    afterFailureNames.filter((name) => (
      name.startsWith(".frame-tuner-verify-") || name.endsWith(".tmp")
    )),
    [],
  );
  assert.deepEqual(
    afterFailureNames.filter((name) => name.endsWith(".hdanim")),
    ["default_verify.hdanim"],
  );
});

test("fresh session imports, syncs a timeline, round-trips save/open, then exports canonical data", async () => {
  const productRoot = await makeProduct();
  const userData = path.join(temp, "user-flow");
  const app = {
    isPackaged: false,
    getPath: (name) => name === "userData" ? userData : temp,
    getAppPath: () => temp,
  };
  const session = new ProjectSession();
  const workerClient = new WorkerClient({app});
  const importService = new ImportService({session, workerClient, tempRoot: temp});
  const exportService = new ExportService({productRoot, session, workerClient});
  const sheet = path.join(temp, "untitled_idle.png");
  const sheetBytes = pngWithTransparentMargin();
  await fs.promises.writeFile(sheet, sheetBytes);
  let openTarget = sheet;
  const dialog = {
    showOpenDialog: async () => ({canceled: false, filePaths: [openTarget]}),
    showMessageBox: async () => ({response: 1}),
    showSaveDialog: async ({defaultPath}) => ({canceled: false, filePath: defaultPath}),
  };
  const services = createApplicationServices({
    app,
    dialog,
    session,
    importService,
    exportService,
    workerClient,
    productRoot,
  });
  assert.equal(session.document.base_key, "hero/untitled");

  const selection = await services.invoke(CHANNELS.chooseSheet, []);
  const imported = await services.invoke(CHANNELS.importSheet, [{
    selectionId: selection.selectionId,
    name_prefix: "untitled",
    kind: "body",
    state: "idle",
    count: 1,
    cols: 1,
    rows: 1,
    split_mode: "cells",
    mode: "standard",
    canvas: [32, 32],
    fixed_canvas: true,
  }]);
  const assetId = imported.items[0].assetId;
  const normalizedDigest = imported.assetPatch[assetId].sha256;
  const editable = structuredClone(session.document);
  Object.assign(editable.assets, imported.assetPatch);
  editable.assets[assetId].sha256 = "a".repeat(64);
  editable.assets[assetId].entry = `assets/${"a".repeat(64)}.png`;
  editable.states.idle = {
    loop: true,
    hide_hp: false,
    canvas_ext: [0, 0, 0],
    vfx_overlay_order: "above",
    columns: [{
      id: "column", asset_id: assetId, duration: 0.1,
      transform: {x: 0, y: 0, scale_x: 1, scale_y: 1, opacity: 1},
    }],
    events: [],
    effect_rows: [],
  };
  await services.invoke(CHANNELS.setDirty, [editable]);
  assert.equal(session.dirty, true);

  const saved = await services.invoke(CHANNELS.saveProjectAs, [editable]);
  const actualDigest = normalizedDigest;
  assert.equal(saved.document.assets[assetId].sha256, actualDigest);
  assert.equal(session.document.assets[assetId].sha256, actualDigest);
  openTarget = path.join(
    productRoot,
    "ArtResource/animation_projects/untitled.hdanimproj",
  );
  const opened = await services.invoke(CHANNELS.openProject, []);
  assert.equal(opened.document.assets[assetId].sha256, actualDigest);
  const exported = await services.invoke(CHANNELS.exportMain, [opened.document]);
  assert.equal(exported.packages[0].ok, true);
  assert.equal(
    (await fs.promises.stat(path.join(productRoot, "Game/resources/art/hero/untitled.hdanim")))
      .isFile(),
    true,
  );
});

test("recovery always persists the latest synced session document", async () => {
  const productRoot = await makeProduct();
  const userData = path.join(temp, "recovery-latest");
  const app = {getPath: (name) => name === "userData" ? userData : temp, getAppPath: () => temp};
  const session = new ProjectSession();
  const dialog = {showMessageBox: async () => ({response: 0})};
  const services = createApplicationServices({
    app, dialog, session, productRoot,
    importService: {}, exportService: {productRoot}, workerClient: {getJob: () => null},
  });
  const first = structuredClone(session.document);
  first.base_key = "hero/first";
  await services.invoke(CHANNELS.writeRecovery, [first]);
  const latest = structuredClone(first);
  latest.base_key = "hero/latest";
  await services.invoke(CHANNELS.writeRecovery, [latest]);

  const restoredSession = new ProjectSession();
  const restored = createApplicationServices({
    app, dialog, session: restoredSession, productRoot,
    importService: {}, exportService: {productRoot}, workerClient: {getJob: () => null},
  });
  const bootstrap = await restored.invoke(CHANNELS.bootstrap, []);
  assert.equal(bootstrap.recovery.restored, true);
  assert.equal(restoredSession.document.base_key, "hero/latest");
});

test("close save, discard, and cancel branches each have one owner", async () => {
  const productRoot = await makeProduct();
  const userData = path.join(temp, "close");
  const app = {getPath: (name) => name === "userData" ? userData : temp, getAppPath: () => temp};
  let response = 2;
  let prompts = 0;
  const dialog = {
    showMessageBox: async () => {
      prompts += 1;
      await new Promise((resolve) => setTimeout(resolve, 5));
      return {response};
    },
    showSaveDialog: async ({defaultPath}) => ({canceled: false, filePath: defaultPath}),
  };
  const session = new ProjectSession();
  const services = createApplicationServices({
    app, dialog, session, productRoot,
    importService: {}, exportService: {productRoot}, workerClient: {getJob: () => null},
  });

  session.markDirty(true);
  assert.equal(await services.confirmDirty(), "cancel");
  assert.equal(session.dirty, true);

  response = 1;
  session.markDirty(true);
  assert.equal(await services.confirmDirty(), "discard");
  assert.equal(session.dirty, false);

  response = 0;
  session.markDirty(true);
  const before = prompts;
  const results = await Promise.all([services.confirmDirty(), services.confirmDirty()]);
  assert.deepEqual(results, ["save", "save"]);
  assert.equal(prompts, before + 1);
  assert.equal(session.dirty, false);
});

test("canceling the open-file dialog preserves dirty state and recovery", async () => {
  const productRoot = await makeProduct();
  const userData = path.join(temp, "open-cancel");
  const app = {getPath: (name) => name === "userData" ? userData : temp, getAppPath: () => temp};
  let promptCalls = 0;
  let openResult = {canceled: true, filePaths: []};
  const session = new ProjectSession();
  const dialog = {
    showOpenDialog: async () => openResult,
    showMessageBox: async () => { promptCalls += 1; return {response: 1}; },
  };
  const services = createApplicationServices({
    app, dialog, session, productRoot,
    importService: {}, exportService: {productRoot}, workerClient: {getJob: () => null},
  });
  session.markDirty(true);
  await services.invoke(CHANNELS.writeRecovery, [session.document]);
  const recovery = path.join(
    userData,
    "recovery",
    `${session.document.project_id}.hdanimproj.recovery`,
  );
  const result = await services.invoke(CHANNELS.openProject, []);
  assert.equal(result.canceled, true);
  assert.equal(promptCalls, 0);
  assert.equal(session.dirty, true);
  assert.equal((await fs.promises.stat(recovery)).isFile(), true);

  const corrupt = path.join(temp, "corrupt.hdanimproj");
  await fs.promises.writeFile(corrupt, "not a zip");
  openResult = {canceled: false, filePaths: [corrupt]};
  await assert.rejects(() => services.invoke(CHANNELS.openProject, []));
  assert.equal(promptCalls, 0);
  assert.equal(session.dirty, true);
  assert.equal((await fs.promises.stat(recovery)).isFile(), true);
});
