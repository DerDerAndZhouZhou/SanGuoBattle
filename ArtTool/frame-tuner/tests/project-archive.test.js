"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const crypto = require("node:crypto");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const zlib = require("node:zlib");
const Model = require("../src/shared/project-model");
const Archive = require("../src/main/project-archive");
const {ProjectSession} = require("../src/main/project-session");
const {
  crc32,
  listEntryNames,
  writeRawZip,
  writeZip,
} = require("./helpers/zip");

const MIB = 1024 * 1024;
const PNG_SIGNATURE = Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]);
let temp;

test.beforeEach(async () => {
  temp = await fs.promises.mkdtemp(path.join(os.tmpdir(), "frame-tuner-archive-"));
});

test.afterEach(async () => {
  await fs.promises.rm(temp, {recursive: true, force: true});
});

test("hdanimproj round-trips and deduplicates content-addressed PNG assets", async () => {
  const fixture = createProjectFixture({duplicateAsset: true});
  const target = path.join(temp, "cao_cao.hdanimproj");

  const saved = await Archive.saveProject(target, fixture.document, fixture.assets);
  assert.equal(saved.overCommitGate, false);
  assert.equal(saved.bytes, (await fs.promises.stat(target)).size);

  const opened = await Archive.openProject(target);
  assert.deepEqual(opened.document, fixture.document);
  assert.deepEqual(opened.assets.get("asset-a").buffer, fixture.assets.get("asset-a").buffer);
  assert.deepEqual(opened.assets.get("asset-b").buffer, fixture.assets.get("asset-b").buffer);
  assert.equal(opened.bytes, saved.bytes);

  const names = await listEntryNames(target);
  assert.deepEqual(names, ["project.json", fixture.document.assets["asset-a"].entry]);
});

test("open migrates a valid v1 project to v2 without rewriting its archive", async () => {
  const fixture = createProjectFixture();
  const legacy = structuredClone(fixture.document);
  legacy.project_version = 1;
  delete legacy.states.idle.canvas_ext;
  const target = path.join(temp, "legacy-v1.hdanimproj");
  await writeDocumentArchive(target, legacy, [{
    name: legacy.assets["asset-a"].entry,
    data: fixture.assets.get("asset-a").buffer,
  }]);
  const originalBytes = await fs.promises.readFile(target);

  const opened = await Archive.openProject(target);
  assert.equal(opened.document.project_version, 2);
  assert.deepEqual(opened.document.states.idle.canvas_ext, [0, 0, 0]);
  assert.deepEqual(await fs.promises.readFile(target), originalBytes);
});

test("save normalizes stale hashes and entries without mutating caller data", async () => {
  const fixture = createProjectFixture();
  fixture.document.assets["asset-a"].sha256 = "0".repeat(64);
  fixture.document.assets["asset-a"].entry = `assets/${"0".repeat(64)}.png`;
  const original = structuredClone(fixture.document);
  const target = path.join(temp, "normalized.hdanimproj");

  await Archive.saveProject(target, fixture.document, fixture.assets);
  const opened = await Archive.openProject(target);
  const actualHash = sha256(fixture.assets.get("asset-a").buffer);

  assert.deepEqual(fixture.document, original);
  assert.equal(opened.document.assets["asset-a"].sha256, actualHash);
  assert.equal(opened.document.assets["asset-a"].entry, `assets/${actualHash}.png`);
});

test("open binds bytes and archive reads to the same opened file handle", async () => {
  const fixture = createProjectFixture();
  const verified = path.join(temp, "verified.hdanimproj");
  const requested = path.join(temp, "requested.hdanimproj");
  await Archive.saveProject(verified, fixture.document, fixture.assets);
  await fs.promises.writeFile(requested, "different path contents");
  const verifiedBytes = (await fs.promises.stat(verified)).size;
  const open = fs.promises.open;
  fs.promises.open = async (filePath, ...args) => (
    open(filePath === requested ? verified : filePath, ...args)
  );

  try {
    const opened = await Archive.openProject(requested);
    assert.deepEqual(opened.document, fixture.document);
    assert.equal(opened.bytes, verifiedBytes);
  } finally {
    fs.promises.open = open;
  }
});

test("open rejects traversal, absolute paths, separators, dot segments and long names", async () => {
  const invalidNames = [
    "../project.json",
    "/project.json",
    "C:/project.json",
    "assets\\evil.png",
    "./project.json",
    "assets//evil.png",
    `${"a".repeat(241)}`,
  ];

  for (const [index, name] of invalidNames.entries()) {
    const archive = path.join(temp, `bad-path-${index}.zip`);
    await writeRawZip(archive, [{name, data: Buffer.from("{}")}]);
    await assert.rejects(
      () => Archive.openProject(archive),
      /项目包不安全/,
      name,
    );
  }
});

test("open rejects duplicate entries, symlinks and unexpected entries", async () => {
  const fixture = createProjectFixture();
  const duplicate = path.join(temp, "duplicate.zip");
  await writeRawZip(duplicate, [
    {name: "project.json", data: Buffer.from("{}")},
    {name: "project.json", data: Buffer.from("{}")},
  ]);

  const symlink = path.join(temp, "symlink.zip");
  await writeRawZip(symlink, [{
    name: "project.json",
    data: Buffer.from(JSON.stringify(fixture.document)),
    versionMadeBy: 0x0314,
    externalAttributes: (0o120777 << 16) >>> 0,
  }]);

  const unexpected = path.join(temp, "unexpected.zip");
  await writeZip(unexpected, [
    {name: "project.json", data: Buffer.from(JSON.stringify(fixture.document))},
    {name: "notes.txt", data: Buffer.from("not allowed")},
  ]);

  for (const archive of [duplicate, symlink, unexpected]) {
    await assert.rejects(() => Archive.openProject(archive), /项目包不安全/);
  }
});

test("open enforces entry count, entry, total and project.json size limits", async () => {
  const tooMany = path.join(temp, "too-many.zip");
  await writeRawZip(tooMany, Array.from({length: 5001}, (_, index) => ({
    name: `assets/${index.toString(16).padStart(64, "0")}.png`,
    data: Buffer.alloc(0),
  })));

  const tooLargeEntry = path.join(temp, "too-large-entry.zip");
  await writeRawZip(tooLargeEntry, [{
    name: `assets/${"a".repeat(64)}.png`,
    data: Buffer.alloc(0),
    method: 8,
    uncompressedSize: 32 * MIB + 1,
  }]);

  const tooLargeTotal = path.join(temp, "too-large-total.zip");
  await writeRawZip(tooLargeTotal, Array.from({length: 17}, (_, index) => ({
    name: `assets/${index.toString(16).padStart(64, "0")}.png`,
    data: Buffer.alloc(0),
    method: 8,
    uncompressedSize: 32 * MIB,
  })));

  const tooLargeJson = path.join(temp, "too-large-json.zip");
  await writeRawZip(tooLargeJson, [{
    name: "project.json",
    data: Buffer.alloc(0),
    method: 8,
    uncompressedSize: 8 * MIB + 1,
  }]);

  for (const archive of [tooMany, tooLargeEntry, tooLargeTotal, tooLargeJson]) {
    await assert.rejects(() => Archive.openProject(archive), /项目包不安全/);
  }
});

test("open rejects streams that expand beyond their declared size", async () => {
  const expanded = Buffer.alloc(33 * MIB);
  const archive = path.join(temp, "lying-size.zip");
  await writeRawZip(archive, [{
    name: `assets/${"a".repeat(64)}.png`,
    data: expanded,
    compressedData: zlib.deflateRawSync(expanded),
    method: 8,
    uncompressedSize: 32 * MIB,
  }]);

  await assert.rejects(() => Archive.openProject(archive), /项目包不安全/);
});

test("open requires strict UTF-8 JSON plus schema and semantic validity", async () => {
  const invalidUtf8 = path.join(temp, "invalid-utf8.zip");
  await writeZip(invalidUtf8, [{name: "project.json", data: Buffer.from([0xc3, 0x28])}]);

  const invalidJson = path.join(temp, "invalid-json.zip");
  await writeZip(invalidJson, [{name: "project.json", data: Buffer.from("{")}]);

  const invalidSchema = path.join(temp, "invalid-schema.zip");
  await writeZip(invalidSchema, [{
    name: "project.json",
    data: Buffer.from(JSON.stringify({format: "HeroDefenseAnimationProject"})),
  }]);

  const fixture = createProjectFixture();
  const invalidSemanticDocument = structuredClone(fixture.document);
  invalidSemanticDocument.states.idle.columns[0].asset_id = "missing";
  const invalidSemantic = path.join(temp, "invalid-semantic.zip");
  await writeZip(invalidSemantic, [{
    name: "project.json",
    data: Buffer.from(JSON.stringify(invalidSemanticDocument)),
  }]);

  for (const archive of [invalidUtf8, invalidJson, invalidSchema, invalidSemantic]) {
    await assert.rejects(() => Archive.openProject(archive), /项目包不安全/);
  }
});

test("open validates PNG signature, IHDR dimensions, hash metadata and entry hash", async () => {
  const fixture = createProjectFixture();
  const badSignature = Buffer.from(fixture.assets.get("asset-a").buffer);
  badSignature[0] = 0;
  const badDimensions = makePng(9, 7);
  const badHash = makePng(2, 3, Buffer.from("different"));

  const archives = [
    await writeDocumentArchive(path.join(temp, "bad-signature.zip"), fixture.document, [
      {name: fixture.document.assets["asset-a"].entry, data: badSignature},
    ]),
    await writeDocumentArchive(path.join(temp, "bad-dimensions.zip"), fixture.document, [
      {name: fixture.document.assets["asset-a"].entry, data: badDimensions},
    ]),
    await writeDocumentArchive(path.join(temp, "bad-hash.zip"), fixture.document, [
      {name: fixture.document.assets["asset-a"].entry, data: badHash},
    ]),
  ];

  for (const archive of archives) {
    await assert.rejects(() => Archive.openProject(archive), /素材校验失败/);
  }
});

test("open rejects a valid project whose central-directory CRC-32 was tampered", async () => {
  const fixture = createProjectFixture();
  const projectJson = Buffer.from(JSON.stringify(fixture.document));
  const asset = fixture.assets.get("asset-a").buffer;
  const archive = path.join(temp, "bad-central-crc.zip");
  await writeRawZip(archive, [
    {
      name: "project.json",
      data: projectJson,
      centralCrc32: (crc32(projectJson) ^ 0xffffffff) >>> 0,
    },
    {
      name: fixture.document.assets["asset-a"].entry,
      data: asset,
    },
  ]);

  await assert.rejects(() => Archive.openProject(archive), /项目包不安全.*CRC-32/);
});

test("open enforces the metadata-to-entry reference closure in both directions", async () => {
  const fixture = createProjectFixture();
  const missing = path.join(temp, "missing.zip");
  await writeDocumentArchive(missing, fixture.document, []);

  const orphanHash = "f".repeat(64);
  const orphan = path.join(temp, "orphan.zip");
  await writeDocumentArchive(orphan, fixture.document, [
    {name: fixture.document.assets["asset-a"].entry, data: fixture.assets.get("asset-a").buffer},
    {name: `assets/${orphanHash}.png`, data: makePng(1, 1)},
  ]);

  await assert.rejects(() => Archive.openProject(missing), /项目包不安全/);
  await assert.rejects(() => Archive.openProject(orphan), /项目包不安全/);
});

test("failed saves preserve the original formal file and remove temporary files", async () => {
  const fixture = createProjectFixture();
  fixture.assets.set("asset-a", {buffer: Buffer.from("not a png")});
  const target = path.join(temp, "existing.hdanimproj");
  const original = Buffer.from("old formal project");
  await fs.promises.writeFile(target, original);

  await assert.rejects(
    () => Archive.saveProject(target, fixture.document, fixture.assets),
    /素材校验失败/,
  );
  assert.deepEqual(await fs.promises.readFile(target), original);
  assert.deepEqual(
    (await fs.promises.readdir(temp)).filter((name) => name.startsWith(".existing.hdanimproj.")),
    [],
  );
});

test("successful saves atomically replace an existing formal project", async () => {
  const fixture = createProjectFixture();
  const target = path.join(temp, "existing.hdanimproj");
  await fs.promises.writeFile(target, "old formal project");

  await Archive.saveProject(target, fixture.document, fixture.assets);

  assert.deepEqual((await Archive.openProject(target)).document, fixture.document);
});

test("successful replacement does not depend on a post-rename path stat", async () => {
  const fixture = createProjectFixture();
  const target = path.join(temp, "no-post-stat.hdanimproj");
  await fs.promises.writeFile(target, "old formal project");
  const stat = fs.promises.stat;
  fs.promises.stat = async () => {
    const error = new Error("simulated post-rename stat EIO");
    error.code = "EIO";
    throw error;
  };

  let saved;
  try {
    saved = await Archive.saveProject(target, fixture.document, fixture.assets);
  } finally {
    fs.promises.stat = stat;
  }

  assert.equal(saved.bytes, (await stat(target)).size);
  assert.deepEqual((await Archive.openProject(target)).document, fixture.document);
});

test("replacement failures preserve the original formal file and remove temporary files", async () => {
  const fixture = createProjectFixture();
  const target = path.join(temp, "rename-fails.hdanimproj");
  const original = Buffer.from("old formal project");
  await fs.promises.writeFile(target, original);
  const rename = fs.promises.rename;
  fs.promises.rename = async () => {
    const error = new Error("simulated replacement failure");
    error.code = "EACCES";
    throw error;
  };

  try {
    await assert.rejects(() => Archive.saveProject(target, fixture.document, fixture.assets), /项目包不安全/);
  } finally {
    fs.promises.rename = rename;
  }

  assert.deepEqual(await fs.promises.readFile(target), original);
  assert.deepEqual(
    (await fs.promises.readdir(temp)).filter((name) => name.startsWith(".rename-fails.hdanimproj.")),
    [],
  );
});

test("a temp-path swap at rename is detected by digest and rolls back the old formal file", async () => {
  const fixture = createProjectFixture();
  const target = path.join(temp, "swap-at-rename.hdanimproj");
  const original = Buffer.from("old formal project");
  await fs.promises.writeFile(target, original);
  const rename = fs.promises.rename;
  fs.promises.rename = async (from, to) => {
    if (to === target && from.endsWith(".tmp")) {
      await fs.promises.writeFile(from, "attacker replacement");
    }
    return rename(from, to);
  };

  try {
    await assert.rejects(() => Archive.saveProject(target, fixture.document, fixture.assets), /项目包不安全/);
  } finally {
    fs.promises.rename = rename;
  }

  assert.deepEqual(await fs.promises.readFile(target), original);
  assert.deepEqual(
    (await fs.promises.readdir(temp)).filter((name) => name.includes("swap-at-rename.hdanimproj.")),
    [],
  );
});

test("post-install open EIO rolls back the old formal bytes before save rejects", async () => {
  const fixture = createProjectFixture();
  const target = path.join(temp, "post-install-eio.hdanimproj");
  const original = Buffer.from("old formal project");
  await fs.promises.writeFile(target, original);
  const rename = fs.promises.rename;
  const open = fs.promises.open;
  let installed = false;
  let injected = false;
  fs.promises.rename = async (from, to) => {
    const result = await rename(from, to);
    if (to === target && from.endsWith(".tmp")) installed = true;
    return result;
  };
  fs.promises.open = async (filePath, ...args) => {
    if (installed && !injected && filePath === target) {
      injected = true;
      const error = new Error("simulated installed-file open EIO");
      error.code = "EIO";
      throw error;
    }
    return open(filePath, ...args);
  };

  try {
    await assert.rejects(() => Archive.saveProject(target, fixture.document, fixture.assets), /项目包不安全/);
  } finally {
    fs.promises.rename = rename;
    fs.promises.open = open;
  }

  assert.equal(injected, true);
  assert.deepEqual(await fs.promises.readFile(target), original);
  assert.deepEqual(
    (await fs.promises.readdir(temp)).filter((name) => name.includes("post-install-eio.hdanimproj.")),
    [],
  );
});

test("rollback rename EACCES falls back to copy, fsync and verified old bytes", async () => {
  const fixture = createProjectFixture();
  const target = path.join(temp, "rollback-fallback.hdanimproj");
  const original = Buffer.from("old formal project");
  await fs.promises.writeFile(target, original);
  const rename = fs.promises.rename;
  const open = fs.promises.open;
  const copyFile = fs.promises.copyFile;
  let installed = false;
  let installedOpenFailed = false;
  let atomicRollbackFailed = false;
  let fallbackCopied = false;

  fs.promises.rename = async (from, to) => {
    if (to === target && from.endsWith(".restore")) {
      atomicRollbackFailed = true;
      const error = new Error("simulated rollback rename EACCES");
      error.code = "EACCES";
      throw error;
    }
    const result = await rename(from, to);
    if (to === target && from.endsWith(".tmp")) installed = true;
    return result;
  };
  fs.promises.open = async (filePath, ...args) => {
    if (installed && !installedOpenFailed && filePath === target) {
      installedOpenFailed = true;
      const error = new Error("simulated installed-file open EIO");
      error.code = "EIO";
      throw error;
    }
    return open(filePath, ...args);
  };
  fs.promises.copyFile = async (from, to, ...args) => {
    if (to === target && from.endsWith(".rollback")) fallbackCopied = true;
    return copyFile(from, to, ...args);
  };

  try {
    await assert.rejects(() => Archive.saveProject(target, fixture.document, fixture.assets), /项目包不安全/);
  } finally {
    fs.promises.rename = rename;
    fs.promises.open = open;
    fs.promises.copyFile = copyFile;
  }

  assert.equal(atomicRollbackFailed, true);
  assert.equal(fallbackCopied, true);
  assert.deepEqual(await fs.promises.readFile(target), original);
  assert.deepEqual(
    (await fs.promises.readdir(temp)).filter((name) => name.includes("rollback-fallback.hdanimproj.")),
    [],
  );
});

test("failed rename and copy rollback retain verified old bytes and expose recovery path", async () => {
  const fixture = createProjectFixture();
  const target = path.join(temp, "rollback-retained.hdanimproj");
  const original = Buffer.from("old formal project");
  await fs.promises.writeFile(target, original);
  const rename = fs.promises.rename;
  const open = fs.promises.open;
  const copyFile = fs.promises.copyFile;
  let installed = false;
  let installedOpenFailed = false;
  let fallbackFailed = false;

  fs.promises.rename = async (from, to) => {
    if (to === target && from.endsWith(".restore")) {
      const error = new Error("simulated rollback rename EACCES");
      error.code = "EACCES";
      throw error;
    }
    const result = await rename(from, to);
    if (to === target && from.endsWith(".tmp")) installed = true;
    return result;
  };
  fs.promises.open = async (filePath, ...args) => {
    if (installed && !installedOpenFailed && filePath === target) {
      installedOpenFailed = true;
      const error = new Error("simulated installed-file open EIO");
      error.code = "EIO";
      throw error;
    }
    return open(filePath, ...args);
  };
  fs.promises.copyFile = async (from, to, ...args) => {
    if (to === target && from.endsWith(".rollback")) {
      fallbackFailed = true;
      const error = new Error("simulated fallback copy EACCES");
      error.code = "EACCES";
      throw error;
    }
    return copyFile(from, to, ...args);
  };

  let failure;
  try {
    await Archive.saveProject(target, fixture.document, fixture.assets);
    assert.fail("saveProject should reject when every rollback strategy fails");
  } catch (error) {
    failure = error;
  } finally {
    fs.promises.rename = rename;
    fs.promises.open = open;
    fs.promises.copyFile = copyFile;
  }

  assert.equal(fallbackFailed, true);
  const rollbackFiles = (await fs.promises.readdir(temp))
    .filter((name) => name.startsWith(".rollback-retained.hdanimproj.") && name.endsWith(".rollback"));
  assert.equal(rollbackFiles.length, 1);
  const recoveryPath = path.join(temp, rollbackFiles[0]);
  assert.deepEqual(await fs.promises.readFile(recoveryPath), original);
  assert.match(failure.message, /recovery path:/);
  assert.ok(failure.message.includes(recoveryPath), failure.message);
});

test("open awaits close EIO and rejects without an unhandled error", async () => {
  const fixture = createProjectFixture();
  const target = path.join(temp, "close-eio.hdanimproj");
  await Archive.saveProject(target, fixture.document, fixture.assets);
  const open = fs.promises.open;
  const unhandled = [];
  const onUnhandled = (error) => unhandled.push(error);
  process.on("unhandledRejection", onUnhandled);
  fs.promises.open = async (filePath, ...args) => {
    const handle = await open(filePath, ...args);
    if (filePath === target) {
      const close = handle.close.bind(handle);
      handle.close = async () => {
        await close();
        const error = new Error("simulated close EIO");
        error.code = "EIO";
        throw error;
      };
    }
    return handle;
  };

  try {
    await assert.rejects(() => Archive.openProject(target), /项目包不安全.*close|项目包不安全.*EIO/);
    await new Promise((resolve) => setImmediate(resolve));
  } finally {
    fs.promises.open = open;
    process.removeListener("unhandledRejection", onUnhandled);
  }
  assert.deepEqual(unhandled, []);
});

test("save reports the exact 90 MiB commit gate from the formal archive", async (context) => {
  const fixture = createProjectFixture();
  for (let index = 0; index < 3; index += 1) {
    const buffer = makePng(2, 3, crypto.randomBytes(30 * MIB - 33));
    const id = `large-${index}`;
    const hash = sha256(buffer);
    fixture.document.assets[id] = createAssetMetadata(hash, 2, 3, "body", index + 1);
    fixture.assets.set(id, {buffer});
  }
  const target = path.join(temp, "large.hdanimproj");

  const saved = await Archive.saveProject(target, fixture.document, fixture.assets);

  assert.equal(saved.bytes, (await fs.promises.stat(target)).size);
  assert.ok(saved.bytes >= 90 * MIB, `expected >= 90 MiB, got ${saved.bytes}`);
  assert.equal(saved.overCommitGate, true);
  context.diagnostic(`commit gate bytes=${saved.bytes}, overCommitGate=${saved.overCommitGate}`);
});

test("recovery uses a validated sidecar package and never overwrites the formal project", async () => {
  const fixture = createProjectFixture();
  const recoveryRoot = path.join(temp, "recovery");
  const formal = path.join(temp, "formal.hdanimproj");
  await fs.promises.writeFile(formal, "formal stays");

  const recovery = await Archive.writeRecovery(recoveryRoot, fixture.document, fixture.assets);

  assert.equal(
    recovery,
    path.join(recoveryRoot, `${fixture.document.project_id}.hdanimproj.recovery`),
  );
  assert.equal(await fs.promises.readFile(formal, "utf8"), "formal stays");
  assert.deepEqual((await Archive.openProject(recovery)).document, fixture.document);
  await Archive.removeRecovery(recoveryRoot, fixture.document.project_id);
  await assert.rejects(() => fs.promises.stat(recovery), {code: "ENOENT"});

  await assert.rejects(
    () => Archive.removeRecovery(recoveryRoot, "../formal"),
    /项目包不安全/,
  );
  assert.equal(await fs.promises.readFile(formal, "utf8"), "formal stays");
});

test("ProjectSession holds only project lifecycle state", () => {
  const fixture = createProjectFixture();
  const session = new ProjectSession();
  assert.equal(session.filePath, null);
  assert.equal(session.document, null);
  assert.deepEqual(session.assets, new Map());
  assert.equal(session.dirty, false);
  assert.equal(session.recoveryTime, null);

  session.replace({
    filePath: "cao_cao.hdanimproj",
    document: fixture.document,
    assets: fixture.assets,
  });
  session.markDirty();
  const recoveryTime = new Date("2026-07-28T00:00:00.000Z");
  session.markRecoveryWritten(recoveryTime);
  assert.equal(session.dirty, true);
  assert.equal(session.recoveryTime, recoveryTime);

  session.markSaved("cao_cao-v2.hdanimproj");
  assert.equal(session.filePath, "cao_cao-v2.hdanimproj");
  assert.equal(session.dirty, false);
  assert.equal(session.recoveryTime, null);
  assert.equal(session.assets, fixture.assets);
  session.clear();
  assert.equal(session.document, null);
  assert.deepEqual(session.assets, new Map());
});

function createProjectFixture({duplicateAsset = false} = {}) {
  const buffer = makePng(2, 3);
  const hash = sha256(buffer);
  const document = Model.createProject({
    baseKey: "hero/cao_cao",
    canvas: [2, 3],
    projectId: "11111111-1111-4111-8111-111111111111",
  });
  document.assets["asset-a"] = createAssetMetadata(hash, 2, 3, "body", 0);
  document.states.idle = {
    loop: true,
    hide_hp: false,
    canvas_ext: [0, 0, 0],
    vfx_overlay_order: "above",
    columns: [{
      id: "column-a",
      asset_id: "asset-a",
      duration: 0.1,
      transform: {x: 0, y: 0, scale_x: 1, scale_y: 1, opacity: 1},
    }],
    events: [],
    effect_rows: [],
  };
  const assets = new Map([["asset-a", {buffer}]]);

  if (duplicateAsset) {
    document.assets["asset-b"] = createAssetMetadata(hash, 2, 3, "effect", 1);
    document.states.idle.effect_rows.push({
      id: "row-a",
      name: "同包火花",
      output: "embedded",
      embedded_order: "above",
      vfx_id: "",
      stamps: [{
        id: "stamp-a",
        column_id: "column-a",
        asset_id: "asset-b",
        transform: {x: 0, y: 0, scale_x: 1, scale_y: 1, opacity: 1},
      }],
    });
    assets.set("asset-b", {buffer: Buffer.from(buffer)});
  }
  return {assets, document};
}

function createAssetMetadata(hash, width, height, kind, sourceIndex) {
  return {
    entry: `assets/${hash}.png`,
    sha256: hash,
    width,
    height,
    kind,
    source_state: "idle",
    source_index: sourceIndex,
  };
}

function makePng(width, height, tail = Buffer.alloc(0)) {
  const header = Buffer.alloc(33);
  PNG_SIGNATURE.copy(header, 0);
  header.writeUInt32BE(13, 8);
  header.write("IHDR", 12, 4, "ascii");
  header.writeUInt32BE(width, 16);
  header.writeUInt32BE(height, 20);
  header[24] = 8;
  header[25] = 6;
  return Buffer.concat([header, tail]);
}

function sha256(buffer) {
  return crypto.createHash("sha256").update(buffer).digest("hex");
}

async function writeDocumentArchive(filePath, document, assetEntries) {
  return writeZip(filePath, [
    {name: "project.json", data: Buffer.from(JSON.stringify(document))},
    ...assetEntries,
  ]);
}
