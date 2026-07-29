"use strict";

const crypto = require("node:crypto");
const fs = require("node:fs");
const path = require("node:path");
const CHANNELS = require("../shared/channels");
const ProjectModel = require("../shared/project-model");
const Archive = require("./project-archive");
const Locator = require("./product-locator");

const SAFE_ID = /^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$/;
const SAFE_TOKEN = /^[A-Za-z0-9_]+$/;
const SAFE_IMPORT_TOKEN = /^[a-f0-9]{64}$/;
const SAFE_HERO_NAME = /^[a-z0-9]+(?:_[a-z0-9]+)*$/;
const HERO_SOURCE_MISSING = "角色素材目录不存在，请刷新角色列表";

function registerIpcHandlers(ipcMain, services) {
  if (!ipcMain || typeof ipcMain.handle !== "function") throw new TypeError("ipcMain is required");
  for (const channel of Object.values(CHANNELS)) {
    if (channel === CHANNELS.jobProgress) continue;
    ipcMain.handle(channel, async (event, ...args) => {
      try {
        validateIpcInput(channel, args);
        return await services.invoke(channel, args, event);
      } catch (error) {
        throw toPublicError(error);
      }
    });
  }
}

function validateIpcInput(channel, args) {
  const none = new Set([
    CHANNELS.bootstrap, CHANNELS.chooseProductRoot, CHANNELS.chooseSheet,
    CHANNELS.chooseVideo, CHANNELS.openProject, CHANNELS.discardRecovery,
    CHANNELS.requestClose, CHANNELS.listHeroes,
  ]);
  if (none.has(channel)) return assertArity(args, 0);
  if (channel === CHANNELS.readAsset
      || channel === CHANNELS.getJob
      || channel === CHANNELS.jobCancel) {
    assertArity(args, 1);
    if (typeof args[0] !== "string" || !SAFE_ID.test(args[0])) {
      throw new TypeError("invalid identifier");
    }
    return;
  }
  if ([
    CHANNELS.saveProject, CHANNELS.saveProjectAs, CHANNELS.setDirty,
    CHANNELS.writeRecovery, CHANNELS.exportMain,
  ].includes(channel)) {
    assertArity(args, 1);
    assertDocument(args[0]);
    return;
  }
  if (channel === CHANNELS.replaceProject) {
    assertArity(args, 1);
    validateReplaceProject(args[0]);
    return;
  }
  if (channel === CHANNELS.exportVfx) {
    assertArity(args, 1);
    const value = args[0];
    assertFields(value, ["document", "state", "rowIds"], ["document", "state", "rowIds"]);
    assertDocument(value.document);
    assertToken(value.state, "state");
    if (!Array.isArray(value.rowIds) || value.rowIds.length < 1
        || value.rowIds.length > 5000
        || value.rowIds.some((id) => typeof id !== "string" || !SAFE_ID.test(id))
        || new Set(value.rowIds).size !== value.rowIds.length) {
      throw new TypeError("invalid VFX rowIds");
    }
    return;
  }
  assertArity(args, 1);
  if (channel === CHANNELS.importSheet) return validateImportSheet(args[0]);
  if (channel === CHANNELS.importHero) return validateImportHero(args[0]);
  if (channel === CHANNELS.importVideo) return validateImportVideo(args[0]);
  if (channel === CHANNELS.resizeFrames) return validateResize(args[0]);
  if (channel === CHANNELS.flattenFrames) return validateFlatten(args[0]);
  throw new TypeError("unsupported IPC channel");
}

function validateImportSheet(value) {
  assertSafeRequest(value);
  assertFields(value, [
    "selectionId", "state", "kind", "name_prefix", "count", "cols", "rows",
    "split_mode", "mode", "canvas", "fixed_canvas", "scale", "ext", "min_margin",
    "overlap_x", "overlap_y", "neighbor_pad", "attack_min_width",
    "boundary_alpha_limit",
  ], ["selectionId", "state", "kind", "name_prefix", "count"]);
  assertIdentifier(value.selectionId, "selectionId");
  assertToken(value.state, "state");
  assertKind(value.kind);
  assertToken(value.name_prefix, "name_prefix");
  optionalInteger(value, "count", 1, 64);
  optionalInteger(value, "cols", 1, 64);
  optionalInteger(value, "rows", 1, 8);
  optionalNumber(value, "scale", 0.000001, 1000);
  for (const key of [
    "min_margin", "overlap_x", "overlap_y", "neighbor_pad", "attack_min_width",
    "boundary_alpha_limit",
  ]) optionalInteger(value, key, 0, Number.MAX_SAFE_INTEGER);
  if (value.canvas !== undefined) assertCanvas(value.canvas);
  if (value.ext !== undefined) assertExt(value.ext);
  if (value.fixed_canvas !== undefined && typeof value.fixed_canvas !== "boolean") {
    throw new TypeError("fixed_canvas must be boolean");
  }
  if (value.split_mode !== undefined
      && !["cells", "components", "overlap", "overlap-clean", "bodyaware"]
        .includes(value.split_mode)) {
    throw new TypeError("invalid split_mode");
  }
  if (value.mode !== undefined
      && !["standard", "attack-overflow", "fixed-scale-overflow"].includes(value.mode)) {
    throw new TypeError("invalid mode");
  }
  if (value.scale !== undefined && value.fixed_canvas !== true) {
    throw new TypeError("scale requires fixed_canvas");
  }
  if (value.ext !== undefined) {
    const canvas = value.canvas === undefined ? [64, 64] : canvasAxes(value.canvas);
    if (canvas[0] !== 64 || canvas[1] !== 64 || value.fixed_canvas !== true) {
      throw new TypeError("ext requires 64x64 fixed_canvas");
    }
  }
}

function validateImportHero(value) {
  assertSafeRequest(value);
  if (Object.prototype.hasOwnProperty.call(value, "selectionId")) {
    throw new TypeError("selectionId fields are forbidden");
  }
  assertFields(value, ["name", "kind", "base_key", "canvas", "states"], ["name", "kind"]);
  if (typeof value.name !== "string" || !SAFE_HERO_NAME.test(value.name)) {
    throw new TypeError("invalid name");
  }
  assertKind(value.kind);
  if (value.base_key !== undefined && value.base_key !== `hero/${value.name}`) {
    throw new TypeError("base_key must match hero name");
  }
  if (value.canvas !== undefined) assertCanvas(value.canvas);
  if (value.states !== undefined) assertTokenArray(value.states, "states");
}

function validateImportVideo(value) {
  assertSafeRequest(value);
  assertFields(value, [
    "selectionId", "name_prefix", "state", "kind", "fps", "step", "start",
    "end", "max_frames", "canvas",
  ], ["selectionId", "name_prefix", "state", "kind"]);
  assertIdentifier(value.selectionId, "selectionId");
  assertToken(value.name_prefix, "name_prefix");
  assertToken(value.state, "state");
  assertKind(value.kind);
  optionalNumber(value, "fps", 0.001, 240);
  optionalInteger(value, "step", 1, 1000000);
  optionalNumber(value, "start", 0, Number.MAX_SAFE_INTEGER);
  optionalNumber(value, "end", 0, Number.MAX_SAFE_INTEGER);
  optionalInteger(value, "max_frames", 1, 500);
  if ((value.fps === undefined) === (value.step === undefined)) {
    throw new TypeError("set exactly one of fps or step");
  }
  if (value.end !== undefined && value.end <= (value.start || 0)) {
    throw new TypeError("end must be greater than start");
  }
  if (value.canvas !== undefined) assertCanvas(value.canvas);
}

function validateResize(value) {
  assertSafeRequest(value);
  assertFields(value, [
    "assetIds", "kind", "state", "contentScale", "contentHeight",
    "minMargin", "resample",
  ], ["assetIds", "kind", "state"]);
  assertAssetIds(value.assetIds);
  assertKind(value.kind);
  assertToken(value.state, "state");
  if ((value.contentScale === undefined) === (value.contentHeight === undefined)) {
    throw new TypeError("set exactly one of contentScale or contentHeight");
  }
  optionalNumber(value, "contentScale", 0.000001, 1000);
  optionalInteger(value, "contentHeight", 1, 2048);
  optionalInteger(value, "minMargin", 0, 2048);
  if (value.resample !== undefined && !["nearest", "lanczos"].includes(value.resample)) {
    throw new TypeError("invalid resample");
  }
}

function validateFlatten(value) {
  assertSafeRequest(value);
  assertFields(value, ["frames", "kind", "state"], ["frames", "kind", "state"]);
  assertKind(value.kind);
  assertToken(value.state, "state");
  if (!Array.isArray(value.frames) || value.frames.length < 1 || value.frames.length > 10000) {
    throw new TypeError("frames must be a non-empty bounded array");
  }
  for (const frame of value.frames) {
    assertFields(frame, ["baseAssetId", "effects"], ["baseAssetId", "effects"]);
    assertIdentifier(frame.baseAssetId, "baseAssetId");
    if (!Array.isArray(frame.effects) || frame.effects.length > 1000) {
      throw new TypeError("effects must be an array");
    }
    for (const effect of frame.effects) {
      assertFields(effect, ["assetId", "transform", "order"], ["assetId", "transform", "order"]);
      assertIdentifier(effect.assetId, "assetId");
      if (!["above", "below"].includes(effect.order)) throw new TypeError("invalid effect order");
      assertTransform(effect.transform);
    }
  }
}

function validateReplaceProject(value) {
  assertSafeRequest(value);
  assertFields(value, ["document", "importToken"], ["document", "importToken"]);
  assertDocument(value.document);
  if (typeof value.importToken !== "string" || !SAFE_IMPORT_TOKEN.test(value.importToken)) {
    throw new TypeError("invalid import token");
  }
}

function assertTransform(value) {
  assertFields(value, ["x", "y", "scale_x", "scale_y", "opacity"],
    ["x", "y", "scale_x", "scale_y", "opacity"]);
  numberInRange(value.x, "x", -8192, 8192);
  numberInRange(value.y, "y", -8192, 8192);
  numberInRange(value.scale_x, "scale_x", 0.05, 8);
  numberInRange(value.scale_y, "scale_y", 0.05, 8);
  numberInRange(value.opacity, "opacity", 0, 1);
}

function assertDocument(document) {
  const result = ProjectModel.validateProject(document);
  if (!result.ok) throw new TypeError(`invalid project: ${result.errors.join("; ")}`);
}

function assertSafeRequest(value) {
  if (!plainObject(value)) throw new TypeError("request must be an object");
  const encoded = JSON.stringify(value);
  if (Buffer.byteLength(encoded) > 1024 * 1024) throw new TypeError("request is too large");
  function inspect(item) {
    if (Array.isArray(item)) return item.forEach(inspect);
    if (!plainObject(item)) {
      if (typeof item === "string" && (path.isAbsolute(item) || /^\\\\/.test(item))) {
        throw new TypeError("renderer request cannot contain paths or secrets");
      }
      return;
    }
    for (const [key, nested] of Object.entries(item)) {
      if (/path|file|dir|root|environment|api.?key/i.test(key)) {
        throw new TypeError("renderer request cannot contain paths or secrets");
      }
      inspect(nested);
    }
  }
  inspect(value);
}

function assertFields(value, allowed, required) {
  if (!plainObject(value)) throw new TypeError("request must be an object");
  for (const key of Object.keys(value)) {
    if (!allowed.includes(key)) throw new TypeError(`unexpected field ${key}`);
  }
  for (const key of required) {
    if (!Object.hasOwn(value, key)) throw new TypeError(`missing field ${key}`);
  }
}

function assertArity(args, count) {
  if (args.length !== count) throw new TypeError("unexpected IPC arguments");
}

function assertIdentifier(value, label) {
  if (typeof value !== "string" || !SAFE_ID.test(value)) throw new TypeError(`invalid ${label}`);
}

function assertToken(value, label) {
  if (typeof value !== "string" || !SAFE_TOKEN.test(value)) throw new TypeError(`invalid ${label}`);
}

function assertKind(value) {
  if (value !== "body" && value !== "effect") throw new TypeError("kind must be body or effect");
}

function assertAssetIds(value) {
  if (!Array.isArray(value) || value.length < 1 || value.length > 10000
      || value.some((id) => typeof id !== "string" || !SAFE_ID.test(id))
      || new Set(value).size !== value.length) {
    throw new TypeError("invalid assetIds");
  }
}

function assertTokenArray(value, label) {
  if (!Array.isArray(value) || value.length < 1 || value.length > 100
      || value.some((item) => typeof item !== "string" || !SAFE_TOKEN.test(item))
      || new Set(value).size !== value.length) throw new TypeError(`invalid ${label}`);
}

function assertCanvas(value) {
  canvasAxes(value);
}

function canvasAxes(value) {
  let axes = value;
  if (typeof value === "string") {
    const match = /^([1-9][0-9]{0,3})x([1-9][0-9]{0,3})$/.exec(value);
    if (!match) throw new TypeError("invalid canvas");
    axes = [Number(match[1]), Number(match[2])];
  }
  if (!Array.isArray(axes) || axes.length !== 2) throw new TypeError("invalid canvas");
  axes.forEach((axis) => integerInRange(axis, "canvas axis", 16, 2048));
  return axes;
}

function assertExt(value) {
  const allowed = new Set([0, 16, 32, 64, 128]);
  if (!Array.isArray(value) || value.length !== 3
      || value.some((axis) => !Number.isInteger(axis) || !allowed.has(axis))) {
    throw new TypeError("ext must be [L,R,T] using 0/16/32/64/128");
  }
}

function optionalInteger(value, key, minimum, maximum) {
  if (value[key] !== undefined) integerInRange(value[key], key, minimum, maximum);
}

function optionalNumber(value, key, minimum, maximum) {
  if (value[key] !== undefined) numberInRange(value[key], key, minimum, maximum);
}

function integerInRange(value, label, minimum, maximum) {
  if (!Number.isInteger(value) || value < minimum || value > maximum) {
    throw new TypeError(`${label} is out of range`);
  }
}

function numberInRange(value, label, minimum, maximum) {
  if (typeof value !== "number" || !Number.isFinite(value) || value < minimum || value > maximum) {
    throw new TypeError(`${label} is out of range`);
  }
}

function plainObject(value) {
  return value !== null && typeof value === "object" && !Array.isArray(value)
    && (Object.getPrototypeOf(value) === Object.prototype || Object.getPrototypeOf(value) === null);
}

function createApplicationServices({
  app,
  dialog,
  session,
  importService,
  editService = null,
  exportService,
  workerClient,
  productRoot = null,
  fsImpl = fs,
} = {}) {
  if (!session) throw new TypeError("session is required");
  if (!session.document) {
    session.replace({document: ProjectModel.createProject(), assets: new Map(), dirty: false});
  }
  let currentProductRoot = productRoot;
  const selections = new Map();
  const recoveryRoot = path.join(app.getPath("userData"), "recovery");
  let recoveryChecked = false;
  let closeDecision = null;
  let recoveryTail = Promise.resolve();
  let recoveryDeleteDepth = 0;

  async function ensureProductRoot(forceDialog = false) {
    if (!forceDialog && currentProductRoot && await Locator.isProductRoot(currentProductRoot, fsImpl)) {
      return currentProductRoot;
    }
    const selected = await Locator.findProductRoot({app, dialog, fsImpl, forceDialog});
    if (selected) currentProductRoot = selected;
    else if (currentProductRoot && !await Locator.isProductRoot(currentProductRoot, fsImpl)) {
      currentProductRoot = null;
    }
    if (exportService) exportService.productRoot = currentProductRoot;
    return currentProductRoot;
  }

  async function chooseSource(kind) {
    const filters = kind === "video"
      ? [{name: "Video", extensions: ["mp4", "mov", "webm", "gif"]}]
      : [{name: "PNG", extensions: ["png"]}];
    const selected = await dialog.showOpenDialog({properties: ["openFile"], filters});
    if (selected.canceled || selected.filePaths.length !== 1) return null;
    const selectionId = crypto.randomUUID();
    selections.set(selectionId, selected.filePaths[0]);
    return {selectionId, name: path.basename(selected.filePaths[0])};
  }

  async function requireProductRoot() {
    const root = await ensureProductRoot();
    if (!root) throw new Error("Product root is required for this operation");
    return root;
  }

  function syncDocument(document, {dirty = true} = {}) {
    assertDocument(document);
    if (session.document && document.project_id !== session.document.project_id) {
      throw new Error("setDirty cannot change project_id");
    }
    for (const assetId of Object.keys(document.assets)) {
      const value = session.assets.get(assetId);
      const buffer = Buffer.isBuffer(value) ? value : value && value.buffer;
      if (!Buffer.isBuffer(buffer)) throw new Error(`asset ${assetId} has no buffer`);
    }
    for (const assetId of [...session.assets.keys()]) {
      if (!Object.hasOwn(document.assets, assetId)) session.assets.delete(assetId);
    }
    session.document = structuredClone(document);
    session.markDirty(dirty);
    return structuredClone(session.document);
  }

  async function replaceProject(request) {
    validateReplaceProject(request);
    if (request.document.project_id === session.document.project_id) {
      throw new Error("replacement project_id must be new");
    }
    if (!importService || typeof importService.commitStagedHeroImport !== "function") {
      throw new Error("staged hero import is unavailable");
    }
    const candidate = structuredClone(request.document);
    const sourceProjectId = session.document.project_id;
    return importService.commitStagedHeroImport(
      request.importToken,
      candidate,
      async (assets, assertSourceCurrent) => {
        const previous = {
          filePath: session.filePath,
          document: session.document,
          assets: session.assets,
          dirty: session.dirty,
          recoveryTime: session.recoveryTime,
        };
        return replaceSessionWithRecoveryTransaction(
          sourceProjectId,
          previous,
          () => {
            assertSourceCurrent();
            if (!session.document || session.document.project_id !== sourceProjectId) {
              throw new Error("project changed while replacement was pending");
            }
          },
          () => {
            session.replace({
              filePath: null,
              document: candidate,
              assets,
              dirty: true,
              recoveryTime: null,
            });
            return {document: structuredClone(session.document)};
          },
        );
      },
    );
  }

  async function replaceSessionWithRecoveryTransaction(
    projectId,
    previous,
    assertSourceCurrent,
    replaceOperation,
  ) {
    recoveryDeleteDepth += 1;
    try {
      return await enqueueRecovery(async () => {
        const recovery = await prepareRecoveryBackup(projectId);
        let replacementAttempted = false;
        try {
          assertSourceCurrent();
          replacementAttempted = true;
          const result = replaceOperation();
          await deleteRecoveryBackup(recovery);
          return result;
        } catch (error) {
          if (replacementAttempted) restoreSession(previous);
          let recoveryError = null;
          try {
            await restoreRecoveryBackup(recovery);
          } catch (rollbackError) {
            recoveryError = rollbackError;
          }
          if (recoveryError) throw combinedFailure(error, recoveryError);
          throw error;
        }
      });
    } finally {
      recoveryDeleteDepth -= 1;
    }
  }

  async function prepareRecoveryBackup(projectId) {
    if (typeof projectId !== "string" || !SAFE_ID.test(projectId)
        || projectId === "." || projectId === "..") {
      throw new Error("invalid recovery project id");
    }
    await fsImpl.promises.mkdir(recoveryRoot, {recursive: true});
    const sourcePath = path.join(recoveryRoot, `${projectId}.hdanimproj.recovery`);
    const backupPath = path.join(
      recoveryRoot,
      `.${projectId}.${crypto.randomUUID()}.replace-recovery`,
    );
    try {
      await fsImpl.promises.copyFile(sourcePath, backupPath, fs.constants.COPYFILE_EXCL);
      return {exists: true, sourcePath, backupPath};
    } catch (error) {
      if (error && error.code === "ENOENT") {
        return {exists: false, sourcePath, backupPath: null};
      }
      try {
        await fsImpl.promises.rm(backupPath, {force: true});
      } catch (cleanupError) {
        throw combinedFailure(error, cleanupError);
      }
      throw error;
    }
  }

  async function deleteRecoveryBackup(recovery) {
    if (!recovery.exists) return;
    await fsImpl.promises.rm(recovery.sourcePath, {force: true});
    await fsImpl.promises.rm(recovery.backupPath, {force: true});
  }

  async function restoreRecoveryBackup(recovery) {
    if (!recovery.exists) return;
    if (!await pathExists(recovery.sourcePath)) {
      try {
        await fsImpl.promises.rename(recovery.backupPath, recovery.sourcePath);
        return;
      } catch (renameError) {
        try {
          await fsImpl.promises.copyFile(
            recovery.backupPath,
            recovery.sourcePath,
            fs.constants.COPYFILE_EXCL,
          );
        } catch (copyError) {
          throw combinedFailure(renameError, copyError);
        }
      }
    }
    await fsImpl.promises.rm(recovery.backupPath, {force: true});
  }

  async function pathExists(target) {
    try {
      await fsImpl.promises.stat(target);
      return true;
    } catch (error) {
      if (error && error.code === "ENOENT") return false;
      throw error;
    }
  }

  function restoreSession(previous) {
    session.filePath = previous.filePath;
    session.document = previous.document;
    session.assets = previous.assets;
    session.dirty = previous.dirty;
    session.recoveryTime = previous.recoveryTime;
  }

  function combinedFailure(primary, rollback) {
    const error = new Error(
      `${String(primary && primary.message || primary)}; recovery rollback failed: `
        + String(rollback && rollback.message || rollback),
    );
    error.cause = primary;
    error.rollbackError = rollback;
    return error;
  }

  function enqueueRecovery(operation) {
    const task = recoveryTail.then(operation);
    recoveryTail = task.catch(() => {});
    return task;
  }

  async function clearRecovery(projectId = session.document && session.document.project_id) {
    if (!projectId) return;
    recoveryDeleteDepth += 1;
    try {
      await enqueueRecovery(() => Archive.removeRecovery(recoveryRoot, projectId));
      if (session.document && session.document.project_id === projectId) {
        session.recoveryTime = null;
      }
    } finally {
      recoveryDeleteDepth -= 1;
    }
  }

  async function confirmDirty() {
    if (closeDecision) return closeDecision;
    closeDecision = (async () => {
      if (!session.dirty) return "discard";
      const answer = await dialog.showMessageBox({
        type: "warning",
        message: "当前工程有未保存修改。",
        buttons: ["保存", "放弃", "取消"],
        cancelId: 2,
        defaultId: 0,
      });
      if (answer.response === 2) return "cancel";
      if (answer.response === 1) {
        await clearRecovery();
        session.markDirty(false);
        return "discard";
      }
      const result = await save(session.document, false);
      if (result.canceled) return "cancel";
      return "save";
    })();
    try {
      return await closeDecision;
    } finally {
      closeDecision = null;
    }
  }

  async function save(document, saveAs) {
    syncDocument(document);
    let target = saveAs ? null : session.filePath;
    if (!target) {
      const leaf = session.document.base_key.split("/").at(-1);
      const validRoot = currentProductRoot
        && await Locator.isProductRoot(currentProductRoot, fsImpl)
        ? currentProductRoot
        : null;
      const options = {
        filters: [{name: "Animation Project", extensions: ["hdanimproj"]}],
      };
      if (validRoot) {
        options.defaultPath = path.join(
          validRoot,
          "ArtResource",
          "animation_projects",
          `${leaf}.hdanimproj`,
        );
      }
      const selected = await dialog.showSaveDialog(options);
      if (selected.canceled || !selected.filePath) return {canceled: true};
      target = selected.filePath;
    }
    if (path.extname(target).toLowerCase() !== ".hdanimproj") {
      throw new Error("project must be saved as .hdanimproj");
    }
    await fsImpl.promises.mkdir(path.dirname(target), {recursive: true});
    const result = await Archive.saveProject(target, session.document, session.assets);
    const reopened = await Archive.openProject(target);
    const recoveryTime = session.recoveryTime;
    session.replace({
      filePath: target,
      document: reopened.document,
      assets: reopened.assets,
      dirty: true,
      recoveryTime,
    });
    await clearRecovery(reopened.document.project_id);
    session.markSaved(target);
    return {
      canceled: false,
      document: structuredClone(reopened.document),
      fileName: path.basename(target),
      bytes: result.bytes,
      overCommitGate: result.overCommitGate,
    };
  }

  async function openProject() {
    const selected = await dialog.showOpenDialog({
      properties: ["openFile"],
      filters: [{name: "Animation Project", extensions: ["hdanimproj", "hdanim"]}],
    });
    if (selected.canceled || selected.filePaths.length !== 1) return {canceled: true};
    const target = selected.filePaths[0];
    if (path.extname(target).toLowerCase() === ".hdanim") {
      throw new Error("游戏运行包，不能编辑");
    }
    if (path.extname(target).toLowerCase() !== ".hdanimproj") {
      throw new Error("only .hdanimproj can be opened");
    }
    let opened = await Archive.openProject(target);
    const decision = await confirmDirty();
    if (decision === "cancel") return {canceled: true};
    if (decision === "save") opened = await Archive.openProject(target);
    session.replace({filePath: target, document: opened.document, assets: opened.assets});
    return {
      canceled: false,
      document: structuredClone(opened.document),
      fileName: path.basename(target),
      bytes: opened.bytes,
    };
  }

  async function checkRecovery() {
    if (recoveryChecked) return {found: false};
    recoveryChecked = true;
    const names = await fsImpl.promises.readdir(recoveryRoot).catch(() => []);
    const candidates = [];
    for (const name of names) {
      if (!name.endsWith(".hdanimproj.recovery")) continue;
      const target = path.join(recoveryRoot, name);
      const stat = await fsImpl.promises.stat(target).catch(() => null);
      if (stat && stat.isFile()) candidates.push({target, mtime: stat.mtimeMs});
    }
    candidates.sort((left, right) => right.mtime - left.mtime);
    if (candidates.length === 0) return {found: false};
    const answer = await dialog.showMessageBox({
      type: "question",
      message: "发现异常退出后的恢复副本。",
      buttons: ["恢复副本", "丢弃", "取消"],
      defaultId: 0,
      cancelId: 2,
    });
    if (answer.response === 2) return {found: true, canceled: true};
    if (answer.response === 1) {
      await enqueueRecovery(() => fsImpl.promises.rm(candidates[0].target, {force: true}));
      return {found: true, discarded: true};
    }
    const opened = await Archive.openProject(candidates[0].target);
    session.replace({
      filePath: null,
      document: opened.document,
      assets: opened.assets,
      dirty: true,
      recoveryTime: new Date(candidates[0].mtime),
    });
    return {found: true, restored: true, document: structuredClone(opened.document)};
  }

  async function invoke(channel, args) {
    switch (channel) {
      case CHANNELS.bootstrap: {
        const root = await ensureProductRoot();
        return {
          productConfigured: Boolean(root),
          heroNames: root ? await listHeroNames(root, fsImpl) : [],
          recovery: await checkRecovery(),
          document: structuredClone(session.document),
        };
      }
      case CHANNELS.chooseProductRoot:
        return {productConfigured: Boolean(await ensureProductRoot(true))};
      case CHANNELS.listHeroes: {
        const root = await ensureProductRoot();
        if (!root) return {canceled: true, names: []};
        return {canceled: false, names: await listHeroNames(root, fsImpl)};
      }
      case CHANNELS.chooseSheet:
        return chooseSource("sheet");
      case CHANNELS.chooseVideo:
        return chooseSource("video");
      case CHANNELS.openProject:
        return openProject();
      case CHANNELS.saveProject:
        return save(args[0], false);
      case CHANNELS.saveProjectAs:
        return save(args[0], true);
      case CHANNELS.setDirty:
        return {document: syncDocument(args[0])};
      case CHANNELS.replaceProject:
        return replaceProject(args[0]);
      case CHANNELS.readAsset: {
        const value = session.assets.get(args[0]);
        const buffer = Buffer.isBuffer(value) ? value : value && value.buffer;
        const metadata = session.document.assets[args[0]];
        if (!buffer || !metadata) throw new Error("asset not found");
        return {
          assetId: args[0],
          width: metadata.width,
          height: metadata.height,
          preview: `data:image/png;base64,${buffer.toString("base64")}`,
        };
      }
      case CHANNELS.writeRecovery:
        if (recoveryDeleteDepth > 0) return {written: false, skipped: true};
        syncDocument(args[0]);
        {
          const document = structuredClone(session.document);
          const assets = snapshotAssets(session.assets, document);
          await enqueueRecovery(async () => {
            await Archive.writeRecovery(recoveryRoot, document, assets);
            if (session.document && session.document.project_id === document.project_id) {
              session.markRecoveryWritten();
            }
          });
        }
        return {written: true};
      case CHANNELS.discardRecovery:
        await clearRecovery();
        return {discarded: true};
      case CHANNELS.exportMain:
        {
          const dirty = session.dirty;
          syncDocument(args[0], {dirty});
          const document = structuredClone(session.document);
          const assets = snapshotAssets(session.assets, document);
          await requireProductRoot();
          return exportService.exportMain(document, assets);
        }
      case CHANNELS.exportVfx:
        {
          const dirty = session.dirty;
          syncDocument(args[0].document, {dirty});
          const document = structuredClone(session.document);
          const assets = snapshotAssets(session.assets, document);
          const state = args[0].state;
          const rowIds = [...args[0].rowIds];
          await requireProductRoot();
          return exportService.exportVfx(
            document,
            state,
            rowIds,
            assets,
          );
        }
      case CHANNELS.getJob:
        return workerClient.getJob(args[0]);
      case CHANNELS.jobCancel:
        return workerClient.cancel(args[0]);
      case CHANNELS.requestClose:
        return {allow: await confirmDirty() !== "cancel"};
      case CHANNELS.resizeFrames:
        return editService.resizeFrames(args[0]);
      case CHANNELS.flattenFrames:
        return editService.flattenFrames(args[0]);
      case CHANNELS.importHero:
        return invokeImport(
          channel,
          args[0],
          selections,
          importService,
          {productRoot: await requireProductRoot(), fsImpl},
        );
      default:
        return invokeImport(channel, args[0], selections, importService, {fsImpl});
    }
  }

  return {checkRecovery, confirmDirty, ensureProductRoot, invoke, syncDocument};
}

function snapshotAssets(assets, document) {
  const snapshot = new Map();
  for (const assetId of Object.keys(document.assets)) {
    const value = assets.get(assetId);
    const buffer = Buffer.isBuffer(value) ? value : value && value.buffer;
    if (!Buffer.isBuffer(buffer)) throw new Error(`asset ${assetId} has no buffer`);
    const bytes = Buffer.from(buffer);
    snapshot.set(assetId, Buffer.isBuffer(value) ? bytes : {...value, buffer: bytes});
  }
  return snapshot;
}

function toPublicError(error) {
  const publicError = new Error(
    String(error && error.message || error || "operation failed")
      .replace(/[A-Za-z]:[\\/][^"'<>|\r\n]*/g, "[path]")
      .replace(/\\\\[^"'<>|\r\n]*/g, "[path]")
      .replace(/[\r\n]+/g, " ")
      .slice(-512),
  );
  publicError.code = error && error.code || "FRAME_TUNER_ERROR";
  return publicError;
}

async function invokeImport(
  channel,
  request,
  selections,
  service,
  {productRoot = null, fsImpl = fs} = {},
) {
  const commands = {
    [CHANNELS.importSheet]: "slice_sheet",
    [CHANNELS.importHero]: "import_hero",
    [CHANNELS.importVideo]: "import_video",
  };
  const command = commands[channel];
  if (!command) throw new Error("unsupported IPC channel");
  const safe = {...request};
  delete safe.kind;
  if (Array.isArray(safe.canvas)) safe.canvas = `${safe.canvas[0]}x${safe.canvas[1]}`;
  let importSource;
  if (channel === CHANNELS.importHero) {
    importSource = await heroSourcePayload(productRoot, request.name, fsImpl);
  } else {
    const source = selections.get(request.selectionId);
    if (!source) throw new Error("source selection expired");
    delete safe.selectionId;
    importSource = sourcePayload(channel, source);
  }
  return service.run(command, safe, {
    sourcePath: importSource,
    kind: request.kind,
    state: request.state || "imported",
  });
}

async function resolveRawSheetRoot(productRoot, fsImpl, {allowMissing = false} = {}) {
  const roots = await Locator.resolveProductRoot(productRoot, fsImpl);
  if (!roots) throw new Error("Product root is no longer valid");
  const artResource = roots.artResourceRoot;
  const rawSheet = path.join(artResource, "Raw_Sheet");
  const rawStat = await fsImpl.promises.lstat(rawSheet).catch((error) => {
    if (allowMissing && error.code === "ENOENT") return null;
    throw error;
  });
  if (!rawStat) return {artReal: artResource, rawReal: null};
  if (!rawStat.isDirectory() || rawStat.isSymbolicLink()) {
    throw new Error("Raw_Sheet must be a real directory");
  }
  const rawReal = await fsImpl.promises.realpath(rawSheet);
  if (!Locator.samePath(path.dirname(rawReal), artResource)
      || !Locator.samePath(rawReal, rawSheet)) {
    throw new Error("Raw_Sheet escaped ArtResource");
  }
  return {artReal: artResource, rawReal};
}

async function listHeroNames(productRoot, fsImpl = fs) {
  const {rawReal} = await resolveRawSheetRoot(productRoot, fsImpl, {allowMissing: true});
  if (!rawReal) return [];
  const entries = await fsImpl.promises.readdir(rawReal, {withFileTypes: true});
  const names = [];
  for (const entry of entries) {
    if (!entry.isDirectory() || !SAFE_HERO_NAME.test(entry.name)) continue;
    const candidate = path.join(rawReal, entry.name);
    const stat = await fsImpl.promises.lstat(candidate).catch((error) => {
      if (error && error.code === "ENOENT") return null;
      throw error;
    });
    if (!stat || !stat.isDirectory() || stat.isSymbolicLink()) continue;
    const resolved = await fsImpl.promises.realpath(candidate).catch((error) => {
      if (error && error.code === "ENOENT") return null;
      throw error;
    });
    if (!resolved
        || !Locator.samePath(path.dirname(resolved), rawReal)
        || !Locator.samePath(resolved, candidate)) continue;
    names.push(entry.name);
  }
  return [...new Set(names)].sort();
}

async function heroSourcePayload(productRoot, name, fsImpl = fs) {
  if (!SAFE_HERO_NAME.test(name)) throw new Error("invalid hero name");
  let artReal;
  let rawReal;
  try {
    ({artReal, rawReal} = await resolveRawSheetRoot(productRoot, fsImpl));
  } catch (error) {
    if (error && error.code === "ENOENT") throw new Error(HERO_SOURCE_MISSING);
    throw error;
  }
  const candidate = path.join(rawReal, name);
  const stat = await fsImpl.promises.lstat(candidate).catch((error) => {
    if (error && error.code === "ENOENT") return null;
    throw error;
  });
  if (!stat || !stat.isDirectory() || stat.isSymbolicLink()) {
    throw new Error(HERO_SOURCE_MISSING);
  }
  const resolved = await fsImpl.promises.realpath(candidate).catch((error) => {
    if (error && error.code === "ENOENT") throw new Error(HERO_SOURCE_MISSING);
    throw error;
  });
  if (!Locator.samePath(path.dirname(resolved), rawReal)
      || !Locator.samePath(resolved, candidate)) {
    throw new Error("角色素材目录不安全，请刷新角色列表");
  }
  return {import_root: artReal};
}

function sourcePayload(channel, source) {
  if (channel === CHANNELS.importVideo) return {video: source};
  if (channel === CHANNELS.importSheet) return {sheet: source};
  throw new Error("unsupported import source");
}

module.exports = {
  assertDocument,
  assertSafeRequest,
  createApplicationServices,
  registerIpcHandlers,
  toPublicError,
  validateIpcInput,
};
