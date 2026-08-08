"use strict";

const crypto = require("node:crypto");
const fs = require("node:fs");
const path = require("node:path");
const {Readable} = require("node:stream");
const {pipeline} = require("node:stream/promises");
const zlib = require("node:zlib");
const Ajv2020 = require("ajv/dist/2020");
const yauzl = require("yauzl");
const yazl = require("yazl");
const ProjectModel = require("../shared/project-model");
const ProjectSchema = require("../shared/project-schema.json");

const LIMITS = Object.freeze({
  maxEntries: 5000,
  maxEntryBytes: 32 * 1024 * 1024,
  maxTotalBytes: 512 * 1024 * 1024,
  maxProjectJsonBytes: 8 * 1024 * 1024,
  maxPathLength: 240,
  commitGateBytes: 90 * 1024 * 1024,
});
const ASSET_ENTRY_PATTERN = /^assets\/([a-f0-9]{64})\.png$/;
const PNG_SIGNATURE = Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]);
const RECOVERY_ID_PATTERN = /^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$/;
const ZIP_MTIME = new Date("2020-01-01T00:00:00.000Z");
const validateSchema = new Ajv2020({
  allErrors: true,
  strict: false,
}).compile(ProjectSchema);

async function openProject(filePath) {
  let handle;
  try {
    handle = await fs.promises.open(filePath, "r");
    const ownedHandle = handle;
    handle = null;
    const opened = await inspectArchiveHandle(ownedHandle, {includeArchiveDigest: false});
    return {
      document: opened.document,
      assets: opened.assets,
      bytes: opened.fingerprint.bytes,
    };
  } catch (error) {
    if (handle) await closeHandleAfterError(handle, error);
    if (isArchiveError(error)) throw error;
    throw unsafeError(normalizeErrorMessage(error));
  }
}

async function saveProject(filePath, document, assets) {
  assertValidProject(document);
  const prepared = prepareArchive(document, assets);
  const directory = path.dirname(filePath);
  const fileName = path.basename(filePath);
  const operationId = crypto.randomUUID();
  const tempPath = path.join(directory, `.${fileName}.${operationId}.tmp`);
  const backupPath = path.join(directory, `.${fileName}.${operationId}.rollback`);
  let renameCompleted = false;
  let installedValidated = false;
  let backupHasRecoveryResponsibility = false;
  let snapshot = {existed: false, fingerprint: null};

  try {
    await writeArchive(tempPath, prepared.documentJson, prepared.uniqueAssets);
    const handle = await fs.promises.open(tempPath, "r+");
    try {
      await handle.sync();
    } catch (error) {
      await closeHandleAfterError(handle, error);
      throw error;
    }

    const reopened = await inspectArchiveHandle(handle, {includeArchiveDigest: true});
    if (JSON.stringify(reopened.document) !== prepared.documentJson.toString("utf8")) {
      throw unsafeError("临时工程 round-trip 文档不一致");
    }
    const preinstall = await fingerprintPath(tempPath);
    assertSameFingerprint(reopened.fingerprint, preinstall, "临时工程身份或摘要已变化");

    snapshot = await createRollbackSnapshot(filePath, backupPath);
    await fs.promises.rename(tempPath, filePath);
    renameCompleted = true;
    backupHasRecoveryResponsibility = snapshot.existed;

    const installed = await fingerprintPath(filePath);
    assertSameFingerprint(reopened.fingerprint, installed, "正式工程不是已验证临时文件");
    installedValidated = true;
    backupHasRecoveryResponsibility = false;

    return {
      bytes: reopened.fingerprint.bytes,
      overCommitGate: reopened.fingerprint.bytes >= LIMITS.commitGateBytes,
    };
  } catch (error) {
    if (renameCompleted && !installedValidated) {
      await rollbackFormal(filePath, backupPath, snapshot, error);
      backupHasRecoveryResponsibility = false;
    } else if (!renameCompleted) {
      if (snapshot.existed) {
        try {
          const unchanged = await fingerprintPath(filePath);
          assertSameContentFingerprint(
            snapshot.fingerprint,
            unchanged,
            "rename 失败后的正式工程与旧快照不一致",
          );
          backupHasRecoveryResponsibility = false;
        } catch (verificationError) {
          backupHasRecoveryResponsibility = true;
          throw unsafeError(
            `${normalizeErrorMessage(error)}; rename 失败后无法确认旧正式工程：`
            + `${normalizeErrorMessage(verificationError)}; recovery path: ${backupPath}`,
          );
        }
      } else {
        backupHasRecoveryResponsibility = false;
      }
    }
    if (isArchiveError(error)) throw error;
    throw unsafeError(normalizeErrorMessage(error));
  } finally {
    await fs.promises.rm(tempPath, {force: true}).catch(() => {});
    if (!backupHasRecoveryResponsibility) {
      await fs.promises.rm(backupPath, {force: true}).catch(() => {});
    }
  }
}

async function writeRecovery(recoveryRoot, document, assets) {
  const projectId = assertSafeRecoveryId(document && document.project_id);
  await fs.promises.mkdir(recoveryRoot, {recursive: true});
  const recoveryPath = path.join(recoveryRoot, `${projectId}.hdanimproj.recovery`);
  await saveProject(recoveryPath, document, assets);
  return recoveryPath;
}

async function removeRecovery(recoveryRoot, projectId) {
  const safeProjectId = assertSafeRecoveryId(projectId);
  const recoveryPath = path.join(recoveryRoot, `${safeProjectId}.hdanimproj.recovery`);
  await fs.promises.rm(recoveryPath, {force: true});
}

async function inspectArchiveHandle(handle, {includeArchiveDigest}) {
  let reader;
  let zip;
  let result;
  let primaryError;
  let zipError;

  try {
    const fileStat = await handle.stat({bigint: true});
    if (!fileStat.isFile()) throw unsafeError("目标不是普通文件");
    if (fileStat.size > BigInt(Number.MAX_SAFE_INTEGER)) {
      throw unsafeError("ZIP 文件尺寸超过安全整数范围");
    }
    const bytes = Number(fileStat.size);
    reader = new FileHandleReader(handle);
    zip = await yauzl.fromRandomAccessReaderPromise(reader, bytes, {
      autoClose: false,
      strictFileNames: true,
      validateEntrySizes: true,
    });
    zip.on("error", (error) => {
      if (!zipError) zipError = error;
    });
    const digestBefore = includeArchiveDigest ? await hashFileHandle(handle, bytes) : null;
    result = await readZipContents(zip);
    const archiveSha256 = includeArchiveDigest ? await hashFileHandle(handle, bytes) : null;
    const fileStatAfter = await handle.stat({bigint: true});
    assertStableFileStat(fileStat, fileStatAfter);
    if (includeArchiveDigest && digestBefore !== archiveSha256) {
      throw unsafeError("ZIP 在校验期间发生变化");
    }
    result.fingerprint = {
      bytes,
      archiveSha256,
      dev: fileStat.dev,
      ino: fileStat.ino,
    };
  } catch (error) {
    primaryError = error;
  }

  let closeError = null;
  if (reader) {
    if (zip) zip.close();
    else if (reader.refCount > 0) reader.unref();
    closeError = await reader.closed;
  } else {
    try {
      await handle.close();
    } catch (error) {
      closeError = error;
    }
  }

  if (!primaryError && zipError) primaryError = zipError;
  if (closeError) {
    primaryError = primaryError
      ? new Error(`${normalizeErrorMessage(primaryError)}; close failed: ${normalizeErrorMessage(closeError)}`)
      : closeError;
  }
  if (primaryError) throw primaryError;
  return result;
}

async function readZipContents(zip) {
  if (zip.entryCount > LIMITS.maxEntries) {
    throw unsafeError(`entry 数量超过 ${LIMITS.maxEntries}`);
  }

  const seenNames = new Set();
  const assetEntries = new Map();
  let projectJson = null;
  let entryCount = 0;
  let declaredTotal = 0;
  const actualTotal = {value: 0};
  const entries = [];

  for await (const entry of zip.eachEntry()) {
    entryCount += 1;
    if (entryCount > LIMITS.maxEntries) {
      throw unsafeError(`entry 数量超过 ${LIMITS.maxEntries}`);
    }
    assertSafeEntryName(entry.fileName);
    if (seenNames.has(entry.fileName)) {
      throw unsafeError(`重复 ZIP entry ${entry.fileName}`);
    }
    seenNames.add(entry.fileName);
    assertNotSymlink(entry);

    const isProjectJson = entry.fileName === "project.json";
    const assetMatch = ASSET_ENTRY_PATTERN.exec(entry.fileName);
    if (!isProjectJson && !assetMatch) {
      throw unsafeError(`不允许的 ZIP entry ${entry.fileName}`);
    }
    if (entry.uncompressedSize > LIMITS.maxEntryBytes) {
      throw unsafeError(`entry 解压尺寸超过 ${LIMITS.maxEntryBytes}`);
    }
    if (isProjectJson && entry.uncompressedSize > LIMITS.maxProjectJsonBytes) {
      throw unsafeError(`project.json 超过 ${LIMITS.maxProjectJsonBytes}`);
    }
    declaredTotal += entry.uncompressedSize;
    if (declaredTotal > LIMITS.maxTotalBytes) {
      throw unsafeError(`总解压尺寸超过 ${LIMITS.maxTotalBytes}`);
    }
    entries.push({entry, isProjectJson});
  }

  for (const {entry, isProjectJson} of entries) {
    const buffer = await readEntryBuffer(
      zip,
      entry,
      isProjectJson ? LIMITS.maxProjectJsonBytes : LIMITS.maxEntryBytes,
      actualTotal,
    );
    if (isProjectJson) projectJson = buffer;
    else assetEntries.set(entry.fileName, buffer);
  }

  if (projectJson === null) throw unsafeError("缺少 project.json");
  const document = ProjectModel.upgradeProject(decodeProjectDocument(projectJson));
  assertValidProject(document);
  const assets = validateArchiveAssets(document, assetEntries);
  return {document, assets};
}

function assertSafeEntryName(name) {
  if (typeof name !== "string" || name.length === 0 || name.length > LIMITS.maxPathLength
      || name.includes("\\") || name.startsWith("/") || /^[A-Za-z]:/.test(name)
      || name.split("/").some((part) => part === "" || part === "." || part === "..")) {
    throw unsafeError(`非法 ZIP 路径 ${String(name)}`);
  }
}

function assertValidProject(document) {
  const schemaOk = validateSchema(document);
  const semantic = ProjectModel.validateProject(document);
  if (!schemaOk || !semantic.ok) {
    const schemaErrors = (validateSchema.errors || [])
      .map((error) => `${error.instancePath || "/"} ${error.message}`)
      .join("; ");
    const semanticErrors = semantic.errors.join("; ");
    throw unsafeError(`project.json 校验失败 ${[schemaErrors, semanticErrors].filter(Boolean).join("; ")}`);
  }
}

function prepareArchive(document, assets) {
  if (!(assets instanceof Map)) throw unsafeError("assets 必须是 Map");
  const normalized = JSON.parse(JSON.stringify(document));
  const uniqueAssets = new Map();
  const documentAssetIds = new Set(Object.keys(normalized.assets));
  let totalAssetBytes = 0;

  for (const [assetId, metadata] of Object.entries(normalized.assets)) {
    if (!assets.has(assetId)) throw unsafeError(`素材 ${assetId} 缺少 buffer`);
    const buffer = getAssetBuffer(assets.get(assetId), assetId);
    if (buffer.length > LIMITS.maxEntryBytes) {
      throw unsafeError(`素材 ${assetId} 超过单 entry 上限`);
    }
    const dimensions = readPngDimensions(buffer, assetId);
    if (dimensions.width !== metadata.width || dimensions.height !== metadata.height) {
      throw assetError(`素材 ${assetId} IHDR 尺寸与元数据不一致`);
    }

    const hash = sha256(buffer);
    const entry = `assets/${hash}.png`;
    metadata.sha256 = hash;
    metadata.entry = entry;
    if (!uniqueAssets.has(entry)) {
      uniqueAssets.set(entry, buffer);
      totalAssetBytes += buffer.length;
    }
  }

  for (const assetId of assets.keys()) {
    if (!documentAssetIds.has(assetId)) {
      throw unsafeError(`buffer ${String(assetId)} 未被项目元数据引用`);
    }
  }

  assertValidProject(normalized);
  const documentJson = Buffer.from(JSON.stringify(normalized), "utf8");
  if (documentJson.length > LIMITS.maxProjectJsonBytes) {
    throw unsafeError(`project.json 超过 ${LIMITS.maxProjectJsonBytes}`);
  }
  if (uniqueAssets.size + 1 > LIMITS.maxEntries) {
    throw unsafeError(`entry 数量超过 ${LIMITS.maxEntries}`);
  }
  if (documentJson.length + totalAssetBytes > LIMITS.maxTotalBytes) {
    throw unsafeError(`总解压尺寸超过 ${LIMITS.maxTotalBytes}`);
  }

  return {documentJson, uniqueAssets};
}

function validateArchiveAssets(document, assetEntries) {
  const referencedEntries = new Set();
  const assets = new Map();

  for (const [assetId, metadata] of Object.entries(document.assets)) {
    const match = ASSET_ENTRY_PATTERN.exec(metadata.entry);
    if (!match || match[1] !== metadata.sha256) {
      throw assetError(`素材 ${assetId} 的 entry 与 SHA-256 元数据不一致`);
    }
    const buffer = assetEntries.get(metadata.entry);
    if (!buffer) throw unsafeError(`素材 ${assetId} 缺少 ZIP entry ${metadata.entry}`);
    const dimensions = readPngDimensions(buffer, assetId);
    if (dimensions.width !== metadata.width || dimensions.height !== metadata.height) {
      throw assetError(`素材 ${assetId} IHDR 尺寸与元数据不一致`);
    }
    const actualHash = sha256(buffer);
    if (actualHash !== metadata.sha256 || actualHash !== match[1]) {
      throw assetError(`素材 ${assetId} SHA-256 不一致`);
    }
    referencedEntries.add(metadata.entry);
    assets.set(assetId, {...metadata, buffer});
  }

  for (const entryName of assetEntries.keys()) {
    if (!referencedEntries.has(entryName)) {
      throw unsafeError(`素材 entry ${entryName} 未被项目元数据引用`);
    }
  }
  return assets;
}

function decodeProjectDocument(buffer) {
  let text;
  try {
    text = new TextDecoder("utf-8", {fatal: true}).decode(buffer);
  } catch (error) {
    throw unsafeError(`project.json 不是严格 UTF-8：${normalizeErrorMessage(error)}`);
  }
  try {
    return JSON.parse(text);
  } catch (error) {
    throw unsafeError(`project.json 不是有效 JSON：${normalizeErrorMessage(error)}`);
  }
}

async function readEntryBuffer(zip, entry, entryLimit, actualTotal) {
  const stream = await zip.openReadStreamPromise(entry);
  const chunks = [];
  let size = 0;
  let crc32 = 0;
  try {
    for await (const chunk of stream) {
      size += chunk.length;
      actualTotal.value += chunk.length;
      if (size > entryLimit || actualTotal.value > LIMITS.maxTotalBytes) {
        throw unsafeError("ZIP 解压流超过尺寸上限");
      }
      crc32 = zlib.crc32(chunk, crc32);
      chunks.push(chunk);
    }
  } catch (error) {
    stream.destroy();
    throw error;
  }
  if (size !== entry.uncompressedSize) {
    throw unsafeError(`entry ${entry.fileName} 实际解压尺寸不一致`);
  }
  if ((crc32 >>> 0) !== (entry.crc32 >>> 0)) {
    throw unsafeError(`entry ${entry.fileName} CRC-32 不一致`);
  }
  return Buffer.concat(chunks, size);
}

async function writeArchive(filePath, documentJson, uniqueAssets) {
  const zip = new yazl.ZipFile();
  zip.addBuffer(documentJson, "project.json", {
    compress: true,
    mode: 0o100600,
    mtime: ZIP_MTIME,
  });
  for (const [entryName, buffer] of [...uniqueAssets.entries()].sort(([left], [right]) => (
    left.localeCompare(right)
  ))) {
    zip.addBuffer(buffer, entryName, {
      compress: true,
      mode: 0o100600,
      mtime: ZIP_MTIME,
    });
  }
  zip.end();
  await pipeline(zip.outputStream, fs.createWriteStream(filePath, {
    flags: "wx",
    mode: 0o600,
  }));
}

function readPngDimensions(buffer, assetId) {
  if (buffer.length < 33 || !buffer.subarray(0, PNG_SIGNATURE.length).equals(PNG_SIGNATURE)
      || buffer.readUInt32BE(8) !== 13 || buffer.toString("ascii", 12, 16) !== "IHDR") {
    throw assetError(`素材 ${assetId} 不是有效 PNG signature/IHDR`);
  }
  const width = buffer.readUInt32BE(16);
  const height = buffer.readUInt32BE(20);
  if (width === 0 || height === 0 || width > 0x7fffffff || height > 0x7fffffff) {
    throw assetError(`素材 ${assetId} 的 IHDR 尺寸非法`);
  }
  return {width, height};
}

function getAssetBuffer(value, assetId) {
  const buffer = Buffer.isBuffer(value) ? value : value && value.buffer;
  if (!Buffer.isBuffer(buffer)) throw unsafeError(`素材 ${assetId} 缺少 Buffer`);
  return buffer;
}

function assertNotSymlink(entry) {
  const unixMode = (entry.externalFileAttributes >>> 16) & 0xffff;
  if ((unixMode & 0o170000) === 0o120000) {
    throw unsafeError(`ZIP entry ${entry.fileName} 不得为 symlink`);
  }
}

function assertSafeRecoveryId(projectId) {
  if (typeof projectId !== "string" || !RECOVERY_ID_PATTERN.test(projectId)
      || projectId === "." || projectId === "..") {
    throw unsafeError(`非法 project_id ${String(projectId)}`);
  }
  return projectId;
}

async function fingerprintPath(filePath) {
  const handle = await fs.promises.open(filePath, "r");
  let fingerprint;
  let primaryError;
  try {
    const fileStatBefore = await handle.stat({bigint: true});
    if (!fileStatBefore.isFile()) throw unsafeError("目标不是普通文件");
    if (fileStatBefore.size > BigInt(Number.MAX_SAFE_INTEGER)) {
      throw unsafeError("文件尺寸超过安全整数范围");
    }
    const bytes = Number(fileStatBefore.size);
    const archiveSha256 = await hashFileHandle(handle, bytes);
    const fileStatAfter = await handle.stat({bigint: true});
    assertStableFileStat(fileStatBefore, fileStatAfter);
    fingerprint = {
      bytes,
      archiveSha256,
      dev: fileStatAfter.dev,
      ino: fileStatAfter.ino,
    };
  } catch (error) {
    primaryError = error;
  }
  try {
    await handle.close();
  } catch (error) {
    primaryError = primaryError
      ? new Error(`${normalizeErrorMessage(primaryError)}; close failed: ${normalizeErrorMessage(error)}`)
      : error;
  }
  if (primaryError) throw primaryError;
  return fingerprint;
}

async function hashFileHandle(handle, bytes) {
  const hash = crypto.createHash("sha256");
  const buffer = Buffer.allocUnsafe(Math.min(1024 * 1024, Math.max(bytes, 1)));
  let position = 0;
  while (position < bytes) {
    const length = Math.min(buffer.length, bytes - position);
    const {bytesRead} = await handle.read(buffer, 0, length, position);
    if (bytesRead === 0) throw unsafeError("读取 ZIP 原始摘要时提前 EOF");
    hash.update(buffer.subarray(0, bytesRead));
    position += bytesRead;
  }
  return hash.digest("hex");
}

function assertSameFingerprint(expected, actual, message) {
  assertSameContentFingerprint(expected, actual, message);
  const identityAvailable = expected.dev !== 0n && expected.ino !== 0n
    && actual.dev !== 0n && actual.ino !== 0n;
  const identityMatches = !identityAvailable
    || (expected.dev === actual.dev && expected.ino === actual.ino);
  if (!identityMatches) throw unsafeError(message);
}

function assertSameContentFingerprint(expected, actual, message) {
  const contentMatches = expected.bytes === actual.bytes
    && expected.archiveSha256 === actual.archiveSha256;
  if (!contentMatches) throw unsafeError(message);
}

function assertStableFileStat(before, after) {
  const stable = before.isFile() && after.isFile()
    && before.dev === after.dev
    && before.ino === after.ino
    && before.size === after.size
    && before.mtimeNs === after.mtimeNs
    && before.ctimeNs === after.ctimeNs;
  if (!stable) throw unsafeError("文件在读取期间发生变化");
}

async function createRollbackSnapshot(filePath, backupPath) {
  try {
    await fs.promises.copyFile(filePath, backupPath, fs.constants.COPYFILE_EXCL);
  } catch (error) {
    if (error && error.code === "ENOENT") return {existed: false, fingerprint: null};
    throw error;
  }

  return {
    existed: true,
    fingerprint: await syncAndFingerprintPath(backupPath),
  };
}

async function rollbackFormal(filePath, backupPath, snapshot, originalError) {
  if (!snapshot.existed) {
    try {
      await fs.promises.rm(filePath, {force: true});
      try {
        await fs.promises.access(filePath);
        throw unsafeError("回滚未能移除新正式工程");
      } catch (error) {
        if (!error || error.code !== "ENOENT") throw error;
      }
      return;
    } catch (rollbackError) {
      throw unsafeError(
        `${normalizeErrorMessage(originalError)}; 正式工程回滚失败：${normalizeErrorMessage(rollbackError)}`,
      );
    }
  }

  const restorePath = `${backupPath}.${crypto.randomUUID()}.restore`;
  let atomicError;
  try {
    await fs.promises.copyFile(backupPath, restorePath, fs.constants.COPYFILE_EXCL);
    const candidate = await syncAndFingerprintPath(restorePath);
    assertSameContentFingerprint(snapshot.fingerprint, candidate, "原子回滚候选与旧快照不一致");
    await fs.promises.rename(restorePath, filePath);
    const restored = await fingerprintPath(filePath);
    assertSameContentFingerprint(snapshot.fingerprint, restored, "原子回滚后的正式工程与旧快照不一致");
    return;
  } catch (error) {
    atomicError = error;
  } finally {
    await fs.promises.rm(restorePath, {force: true}).catch(() => {});
  }

  let fallbackError;
  try {
    await fs.promises.copyFile(backupPath, filePath);
    const restored = await syncAndFingerprintPath(filePath);
    assertSameContentFingerprint(snapshot.fingerprint, restored, "覆盖回滚后的正式工程与旧快照不一致");
    return;
  } catch (error) {
    fallbackError = error;
  }

  let backupVerificationError;
  try {
    const retained = await fingerprintPath(backupPath);
    assertSameFingerprint(snapshot.fingerprint, retained, "保留的 rollback 与旧快照不一致");
  } catch (error) {
    backupVerificationError = error;
  }

  const verificationNote = backupVerificationError
    ? `; rollback 复核失败：${normalizeErrorMessage(backupVerificationError)}`
    : "; rollback 已按旧指纹复核";
  throw unsafeError(
    `${normalizeErrorMessage(originalError)}; 原子回滚失败：${normalizeErrorMessage(atomicError)}`
    + `; 覆盖回滚失败：${normalizeErrorMessage(fallbackError)}${verificationNote}`
    + `; recovery path: ${backupPath}`,
  );
}

async function syncAndFingerprintPath(filePath) {
  const handle = await fs.promises.open(filePath, "r+");
  try {
    await handle.sync();
  } catch (error) {
    await closeHandleAfterError(handle, error);
    throw error;
  }
  await handle.close();
  return fingerprintPath(filePath);
}

async function closeHandleAfterError(handle, originalError) {
  try {
    await handle.close();
  } catch (closeError) {
    throw new Error(
      `${normalizeErrorMessage(originalError)}; close failed: ${normalizeErrorMessage(closeError)}`,
    );
  }
}

class FileHandleReader extends yauzl.RandomAccessReader {
  constructor(handle) {
    super();
    this.handle = handle;
    this.closeStarted = false;
    this.closed = new Promise((resolve) => {
      this.resolveClosed = resolve;
    });
  }

  _readStreamForRange(start, end) {
    const handle = this.handle;
    let position = start;
    let reading = false;
    return new Readable({
      read(requestedSize) {
        if (reading) return;
        if (position >= end) {
          this.push(null);
          return;
        }
        reading = true;
        const length = Math.min(Math.max(requestedSize, 1), end - position);
        const buffer = Buffer.allocUnsafe(length);
        handle.read(buffer, 0, length, position).then(
          ({bytesRead}) => {
            reading = false;
            if (bytesRead === 0) {
              this.push(null);
              return;
            }
            position += bytesRead;
            this.push(buffer.subarray(0, bytesRead));
          },
          (error) => this.destroy(error),
        );
      },
    });
  }

  close(callback) {
    if (this.closeStarted) {
      this.closed.then((error) => callback(error || undefined));
      return;
    }
    this.closeStarted = true;
    this.handle.close().then(
      () => {
        this.resolveClosed(null);
        callback();
      },
      (error) => {
        this.resolveClosed(error);
        callback(error);
      },
    );
  }
}

function sha256(buffer) {
  return crypto.createHash("sha256").update(buffer).digest("hex");
}

function unsafeError(message) {
  return archiveError("项目包不安全", message);
}

function assetError(message) {
  return archiveError("素材校验失败", message);
}

function archiveError(prefix, message) {
  const error = new Error(`${prefix}：${message}`);
  error.code = prefix === "素材校验失败" ? "HDANIM_ASSET_INVALID" : "HDANIM_ARCHIVE_UNSAFE";
  return error;
}

function isArchiveError(error) {
  return error && (error.code === "HDANIM_ARCHIVE_UNSAFE" || error.code === "HDANIM_ASSET_INVALID");
}

function normalizeErrorMessage(error) {
  if (!error) return "未知错误";
  return String(error.message || error).replace(/[\r\n]+/g, " ");
}

module.exports = {
  LIMITS,
  assertSafeEntryName,
  openProject,
  removeRecovery,
  saveProject,
  writeRecovery,
};
