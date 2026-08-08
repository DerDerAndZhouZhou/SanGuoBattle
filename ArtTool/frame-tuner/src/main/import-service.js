"use strict";

const crypto = require("node:crypto");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const ProjectModel = require("../shared/project-model");

const IMPORT_TOKEN_PATTERN = /^[a-f0-9]{64}$/;
const DEFAULT_TRANSACTION_TTL_MS = 5 * 60 * 1000;
const DEFAULT_MAX_PENDING_TRANSACTIONS = 4;
const DEFAULT_MAX_STAGED_FILES = 10000;
const DEFAULT_MAX_STAGED_BYTES = 256 * 1024 * 1024;

class ImportService {
  constructor({
    session,
    workerClient = null,
    tempRoot = os.tmpdir(),
    fsImpl = fs,
    transactionTtlMs = DEFAULT_TRANSACTION_TTL_MS,
    maxPendingTransactions = DEFAULT_MAX_PENDING_TRANSACTIONS,
    maxStagedFiles = DEFAULT_MAX_STAGED_FILES,
    maxStagedBytes = DEFAULT_MAX_STAGED_BYTES,
  } = {}) {
    if (!session) throw new TypeError("session is required");
    for (const [label, value] of [
      ["transactionTtlMs", transactionTtlMs],
      ["maxPendingTransactions", maxPendingTransactions],
      ["maxStagedFiles", maxStagedFiles],
      ["maxStagedBytes", maxStagedBytes],
    ]) {
      if (!Number.isInteger(value) || value < 1) throw new TypeError(`${label} must be positive`);
    }
    this.session = session;
    this.workerClient = workerClient;
    this.tempRoot = tempRoot;
    this.fs = fsImpl;
    this.transactionTtlMs = transactionTtlMs;
    this.maxPendingTransactions = maxPendingTransactions;
    this.maxStagedFiles = maxStagedFiles;
    this.maxStagedBytes = maxStagedBytes;
    this.pendingHeroImports = new Map();
  }

  async registerNormalizedFrames(root, {kind, state, states = []}) {
    if (!this.session.document) throw new Error("project session has no document");
    if (kind !== "body" && kind !== "effect") throw new Error("invalid asset kind");
    if (typeof state !== "string" || !/^[A-Za-z0-9_]+$/.test(state)) {
      throw new Error("invalid source state");
    }
    const files = await listPngFiles(root, this.fs);
    const byLogicalKey = new Map();
    for (const [id, metadata] of Object.entries(this.session.document.assets)) {
      byLogicalKey.set(`${metadata.sha256}:${metadata.kind}`, id);
    }
    for (const [id, value] of this.session.assets) {
      if (value && value.sha256 && value.kind) {
        byLogicalKey.set(`${value.sha256}:${value.kind}`, id);
      }
    }
    const items = [];
    const assetPatch = {};
    for (const [index, file] of files.entries()) {
      const buffer = await this.fs.promises.readFile(file);
      const digest = crypto.createHash("sha256").update(buffer).digest("hex");
      const dimensions = readPngDimensions(buffer);
      const source = inferSource(path.basename(file), states, state, index);
      const logicalKey = `${digest}:${kind}`;
      let assetId = byLogicalKey.get(logicalKey);
      if (!assetId) {
        assetId = `asset_${kind}_${digest}`;
        byLogicalKey.set(logicalKey, assetId);
        const metadata = {
          entry: `assets/${digest}.png`,
          sha256: digest,
          width: dimensions.width,
          height: dimensions.height,
          kind,
          source_state: source.state,
          source_index: source.index,
        };
        assetPatch[assetId] = metadata;
        this.session.assets.set(assetId, {...metadata, buffer});
      } else if (!Object.hasOwn(this.session.document.assets, assetId)) {
        const pending = this.session.assets.get(assetId);
        assetPatch[assetId] = archiveMetadata(pending);
      }
      items.push({
        assetId,
        width: dimensions.width,
        height: dimensions.height,
        preview: `data:image/png;base64,${buffer.toString("base64")}`,
      });
    }
    return {items, assetPatch};
  }

  async stageNormalizedFrames(root, {
    kind,
    state,
    states = [],
    targetBaseKey = null,
  }) {
    validateStagedImportOptions({kind, state, targetBaseKey});
    const reservation = this.reserveHeroImport({targetBaseKey});
    try {
      return await this.populateHeroReservation(reservation, root, {kind, state, states});
    } catch (error) {
      this.releaseHeroImport(reservation);
      throw error;
    }
  }

  reserveHeroImport({targetBaseKey = null} = {}) {
    if (!this.session.document) throw new Error("project session has no document");
    if (targetBaseKey !== null
        && (typeof targetBaseKey !== "string" || !/^hero\/[a-z0-9_]+$/.test(targetBaseKey))) {
      throw new Error("invalid staged project base_key");
    }
    this.purgeExpiredHeroImports();
    if (this.pendingHeroImports.size >= this.maxPendingTransactions) {
      throw new Error("too many pending hero imports");
    }
    let importToken;
    do {
      importToken = crypto.randomBytes(32).toString("hex");
    } while (this.pendingHeroImports.has(importToken));
    const reservation = {
      importToken,
      status: "staging",
      sourceSession: this.session,
      sourceDocument: this.session.document,
      sourceAssets: this.session.assets,
      sourceProjectId: this.session.document.project_id,
      targetBaseKey,
      targetCanvas: null,
      stateCanvasExt: null,
      expiresAt: Number.POSITIVE_INFINITY,
      assetPatch: null,
      assets: null,
    };
    this.pendingHeroImports.set(importToken, reservation);
    return reservation;
  }

  async populateHeroReservation(reservation, root, {
    kind,
    state,
    states = [],
    targetCanvas = null,
    stateCanvasExt = null,
  }) {
    if (!reservation
        || this.pendingHeroImports.get(reservation.importToken) !== reservation
        || reservation.status !== "staging") {
      throw new Error("hero import reservation is unavailable");
    }
    this.assertHeroImportIdentity(reservation);
    const files = await listPngFiles(root, this.fs);
    this.assertHeroImportIdentity(reservation);
    if (files.length > this.maxStagedFiles) throw new Error("hero import has too many frames");
    const byLogicalKey = new Map();
    const items = [];
    const assetPatch = {};
    const assets = new Map();
    let totalBytes = 0;
    for (const [index, file] of files.entries()) {
      const buffer = await this.fs.promises.readFile(file);
      this.assertHeroImportIdentity(reservation);
      totalBytes += buffer.length;
      if (totalBytes > this.maxStagedBytes) throw new Error("hero import is too large");
      const digest = crypto.createHash("sha256").update(buffer).digest("hex");
      const dimensions = readPngDimensions(buffer);
      const source = inferSource(path.basename(file), states, state, index);
      const logicalKey = `${digest}:${kind}`;
      let assetId = byLogicalKey.get(logicalKey);
      if (!assetId) {
        assetId = `asset_${kind}_${digest}`;
        byLogicalKey.set(logicalKey, assetId);
        const metadata = {
          entry: `assets/${digest}.png`,
          sha256: digest,
          width: dimensions.width,
          height: dimensions.height,
          kind,
          source_state: source.state,
          source_index: source.index,
        };
        assetPatch[assetId] = metadata;
        assets.set(assetId, {...metadata, buffer: Buffer.from(buffer)});
      }
      items.push({
        assetId,
        width: dimensions.width,
        height: dimensions.height,
        source_state: source.state,
        source_index: source.index,
        preview: `data:image/png;base64,${buffer.toString("base64")}`,
      });
    }
    this.assertHeroImportIdentity(reservation);
    reservation.status = "ready";
    reservation.expiresAt = Date.now() + this.transactionTtlMs;
    reservation.assetPatch = structuredClone(assetPatch);
    reservation.assets = assets;
    reservation.targetCanvas = targetCanvas === null ? null : structuredClone(targetCanvas);
    reservation.stateCanvasExt = stateCanvasExt === null ? null : structuredClone(stateCanvasExt);
    return {
      items,
      assetPatch,
      importToken: reservation.importToken,
      ...(targetCanvas === null ? {} : {canvas: structuredClone(targetCanvas)}),
      ...(stateCanvasExt === null ? {} : {stateCanvasExt: structuredClone(stateCanvasExt)}),
    };
  }

  async commitStagedHeroImport(importToken, document, replaceOperation) {
    if (typeof importToken !== "string" || !IMPORT_TOKEN_PATTERN.test(importToken)) {
      throw new Error("invalid import token");
    }
    if (typeof replaceOperation !== "function") throw new TypeError("replace operation is required");
    this.purgeExpiredHeroImports();
    const transaction = this.pendingHeroImports.get(importToken);
    if (!transaction || transaction.status !== "ready") {
      throw new Error("import token is unknown or already used");
    }
    try {
      this.assertHeroImportIdentity(transaction);
      if (transaction.targetBaseKey !== null && document.base_key !== transaction.targetBaseKey) {
        throw new Error("replacement project does not match the staged hero");
      }
      assertExactAssetClosure(document.assets, transaction.assetPatch);
      assertHeroCanvasClosure(document, transaction.targetCanvas, transaction.stateCanvasExt);
      const assets = cloneStagedAssets(transaction.assets);
      transaction.status = "committing";
      const assertSourceCurrent = () => this.assertHeroImportIdentity(transaction);
      assertSourceCurrent();
      const result = await replaceOperation(assets, assertSourceCurrent);
      this.pendingHeroImports.delete(importToken);
      return result;
    } catch (error) {
      if (this.pendingHeroImports.get(importToken) === transaction) {
        this.pendingHeroImports.delete(importToken);
      }
      throw error;
    }
  }

  assertHeroImportIdentity(transaction) {
    if (!transaction
        || this.session !== transaction.sourceSession
        || !this.session.document
        || this.session.document !== transaction.sourceDocument
        || this.session.assets !== transaction.sourceAssets
        || this.session.document.project_id !== transaction.sourceProjectId) {
      throw new Error("import token belongs to another project session identity");
    }
  }

  releaseHeroImport(transaction) {
    if (transaction
        && this.pendingHeroImports.get(transaction.importToken) === transaction) {
      this.pendingHeroImports.delete(transaction.importToken);
    }
  }

  purgeExpiredHeroImports(now = Date.now()) {
    for (const [token, transaction] of this.pendingHeroImports) {
      if (transaction.status === "ready" && transaction.expiresAt <= now) {
        this.pendingHeroImports.delete(token);
      }
    }
  }

  async run(command, request, {sourcePath, kind = "body", state} = {}) {
    if (!this.workerClient) throw new Error("worker client is unavailable");
    const isHeroImport = command === "import_hero";
    const targetBaseKey = isHeroImport && request ? request.base_key || null : null;
    if (isHeroImport) validateStagedImportOptions({kind, state, targetBaseKey});
    const reservation = isHeroImport ? this.reserveHeroImport({targetBaseKey}) : null;
    let staging = null;
    try {
      staging = await this.fs.promises.mkdtemp(path.join(this.tempRoot, "frame-tuner-import-"));
      if (reservation) this.assertHeroImportIdentity(reservation);
      const workerOptions = isHeroImport ? {timeoutMs: 600000} : {};
      const result = await this.workerClient.run(command, (jobDir) => {
        const payload = {
          ...request,
          temp_dir: jobDir,
          ...(sourcePath || {}),
        };
        if (command === "import_hero") payload.output_root = staging;
        else payload.out_dir = staging;
        return payload;
      }, workerOptions);
      if (reservation) this.assertHeroImportIdentity(reservation);
      assertImportSucceeded(command, result.result);
      const resultStates = Array.isArray(result.result && result.result.results)
        ? result.result.results.map((item) => item && item.state).filter(Boolean)
        : [];
      if (reservation) {
        const canvasContract = readHeroCanvasContract(result.result);
        return await this.populateHeroReservation(
          reservation,
          staging,
          {
            kind,
            state,
            states: resultStates,
            targetCanvas: canvasContract.canvas,
            stateCanvasExt: canvasContract.stateCanvasExt,
          },
        );
      }
      return await this.registerNormalizedFrames(staging, {
        kind,
        state,
        states: resultStates,
      });
    } catch (error) {
      this.releaseHeroImport(reservation);
      throw error;
    } finally {
      if (staging !== null) {
        try {
          await this.fs.promises.rm(staging, {recursive: true, force: true});
        } catch (error) {
          this.releaseHeroImport(reservation);
          throw error;
        }
      }
    }
  }
}

function readHeroCanvasContract(result) {
  if (!result || !Array.isArray(result.canvas) || result.canvas.length !== 2
      || result.canvas.some((axis) => !Number.isInteger(axis) || axis < 1 || axis > 2048)
      || !Array.isArray(result.results) || result.results.length < 1) {
    throw new Error("hero import canvas contract is invalid");
  }
  const stateCanvasExt = {};
  for (const item of result.results) {
    if (!item || typeof item.state !== "string" || !/^[A-Za-z0-9_]+$/.test(item.state)
        || Object.hasOwn(stateCanvasExt, item.state)
        || !Array.isArray(item.ext) || item.ext.length !== 3
        || item.ext.some((amount) => !Number.isInteger(amount) || amount < 0)) {
      throw new Error("hero import state canvas contract is invalid");
    }
    try {
      ProjectModel.physicalCanvas(result.canvas, item.ext);
    } catch (_error) {
      throw new Error("hero import state canvas contract is invalid");
    }
    stateCanvasExt[item.state] = item.ext.slice();
  }
  return {canvas: result.canvas.slice(), stateCanvasExt};
}

function assertHeroCanvasClosure(document, targetCanvas, stateCanvasExt) {
  if (targetCanvas === null && stateCanvasExt === null) return;
  if (!Array.isArray(targetCanvas) || !sameArray(document.canvas, targetCanvas)) {
    throw new Error("replacement project canvas differs from the staged import");
  }
  if (!stateCanvasExt || typeof stateCanvasExt !== "object" || Array.isArray(stateCanvasExt)) {
    throw new Error("replacement state canvas closure is invalid");
  }
  const expectedStates = Object.keys(stateCanvasExt).sort();
  const actualStates = Object.keys(document.states).sort();
  if (!sameArray(actualStates, expectedStates)) {
    throw new Error("replacement state canvas closure must exactly match the staged import");
  }
  for (const stateName of expectedStates) {
    const state = document.states[stateName];
    if (!state || !sameArray(state.canvas_ext, stateCanvasExt[stateName])) {
      throw new Error(`replacement canvas extension differs for ${stateName}`);
    }
  }
}

function sameArray(left, right) {
  return Array.isArray(left) && Array.isArray(right)
    && left.length === right.length
    && left.every((value, index) => value === right[index]);
}

function validateStagedImportOptions({kind, state, targetBaseKey}) {
  if (kind !== "body" && kind !== "effect") throw new Error("invalid asset kind");
  if (typeof state !== "string" || !/^[A-Za-z0-9_]+$/.test(state)) {
    throw new Error("invalid source state");
  }
  if (targetBaseKey !== null
      && (typeof targetBaseKey !== "string" || !/^hero\/[a-z0-9_]+$/.test(targetBaseKey))) {
    throw new Error("invalid staged project base_key");
  }
}

function assertExactAssetClosure(documentAssets, stagedAssets) {
  if (!documentAssets || typeof documentAssets !== "object" || Array.isArray(documentAssets)) {
    throw new Error("replacement asset closure is invalid");
  }
  const documentIds = Object.keys(documentAssets).sort();
  const stagedIds = Object.keys(stagedAssets).sort();
  if (documentIds.length !== stagedIds.length
      || documentIds.some((assetId, index) => assetId !== stagedIds[index])) {
    throw new Error("replacement asset closure must exactly match the staged import");
  }
  for (const assetId of stagedIds) {
    const actual = documentAssets[assetId];
    const expected = stagedAssets[assetId];
    const actualFields = actual && Object.keys(actual).sort();
    const expectedFields = Object.keys(expected).sort();
    if (!actual || actualFields.length !== expectedFields.length
        || actualFields.some((field, index) => field !== expectedFields[index])
        || expectedFields.some((field) => actual[field] !== expected[field])) {
      throw new Error(`replacement asset closure differs for ${assetId}`);
    }
  }
}

function cloneStagedAssets(assets) {
  const result = new Map();
  for (const [assetId, value] of assets) {
    result.set(assetId, {...archiveMetadata(value), buffer: Buffer.from(value.buffer)});
  }
  return result;
}

function assertImportSucceeded(command, result) {
  const checks = {
    slice_sheet: {
      passed: result && result.all_passed === true,
      message: "Sheet import failed validation; adjust the slice settings and try again",
    },
    import_hero: {
      passed: result && result.ok === true,
      message: "Hero import failed; fix the selected Raw_Sheet assets and try again",
    },
    import_video: {
      passed: result && result.ok === true,
      message: "Video import failed; adjust sampling settings and try again",
    },
  };
  const check = checks[command];
  if (!check) throw new Error("unsupported import command");
  if (!check.passed) {
    const error = new Error(check.message);
    error.code = "IMPORT_VALIDATION_FAILED";
    throw error;
  }
}

function archiveMetadata(value) {
  const fields = [
    "entry", "sha256", "width", "height", "kind", "source_state", "source_index",
  ];
  const metadata = {};
  for (const field of fields) metadata[field] = value[field];
  return metadata;
}

function inferSource(fileName, states, fallbackState, fallbackIndex) {
  const candidates = [...new Set(states)]
    .filter((value) => typeof value === "string" && /^[A-Za-z0-9_]+$/.test(value))
    .sort((left, right) => right.length - left.length);
  for (const state of candidates) {
    const match = fileName.match(new RegExp(`_${state}_([0-9]+)\\.png$`));
    if (match) return {state, index: Number(match[1])};
  }
  const suffix = fileName.match(/_([0-9]+)\.png$/);
  return {
    state: fallbackState,
    index: suffix ? Number(suffix[1]) : fallbackIndex,
  };
}

function sanitizeWorkerResult(value) {
  if (Array.isArray(value)) return value.map(sanitizeWorkerResult);
  if (value === null || typeof value !== "object") {
    if (typeof value === "string" && (path.isAbsolute(value) || /^\\\\/.test(value))) {
      return "[path]";
    }
    return value;
  }
  const result = {};
  for (const [key, item] of Object.entries(value)) {
    if (/path|dir|file|preview|validation|environment|api.?key/i.test(key)) continue;
    result[key] = sanitizeWorkerResult(item);
  }
  return result;
}

async function listPngFiles(root, fsImpl = fs) {
  const result = [];
  async function visit(directory) {
    const entries = await fsImpl.promises.readdir(directory, {withFileTypes: true});
    for (const entry of entries.sort((left, right) => left.name.localeCompare(right.name))) {
      const target = path.join(directory, entry.name);
      if (entry.isSymbolicLink()) throw new Error("normalized output cannot contain links");
      if (entry.isDirectory()) await visit(target);
      else if (entry.isFile() && entry.name.toLowerCase().endsWith(".png")) result.push(target);
    }
  }
  await visit(root);
  return result;
}

function readPngDimensions(buffer) {
  const signature = Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]);
  if (!Buffer.isBuffer(buffer) || buffer.length < 24 || !buffer.subarray(0, 8).equals(signature)
      || buffer.toString("ascii", 12, 16) !== "IHDR") {
    throw new Error("normalized asset is not PNG");
  }
  const width = buffer.readUInt32BE(16);
  const height = buffer.readUInt32BE(20);
  if (width === 0 || height === 0) throw new Error("normalized PNG dimensions are invalid");
  return {width, height};
}

module.exports = {
  ImportService,
  archiveMetadata,
  assertImportSucceeded,
  inferSource,
  listPngFiles,
  readPngDimensions,
  sanitizeWorkerResult,
};
