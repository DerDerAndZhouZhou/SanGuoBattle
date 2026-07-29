"use strict";

const fs = require("node:fs");
const path = require("node:path");

async function exists(target, fsImpl = fs) {
  return Boolean(await fsImpl.promises.stat(target).catch(() => null));
}

async function isDirectory(target, fsImpl = fs) {
  const stat = await fsImpl.promises.stat(target).catch(() => null);
  return Boolean(stat && stat.isDirectory());
}

function samePath(left, right) {
  return path.relative(path.resolve(left), path.resolve(right)) === "";
}

async function missingAsNull(operation) {
  try {
    return await operation();
  } catch (error) {
    if (error && error.code === "ENOENT") return null;
    throw error;
  }
}

async function resolveProductRoot(candidate, fsImpl = fs) {
  if (typeof candidate !== "string" || candidate.length === 0) return false;
  const absolute = path.resolve(candidate);
  const productStat = await missingAsNull(() => fsImpl.promises.lstat(absolute));
  if (!productStat || !productStat.isDirectory() || productStat.isSymbolicLink()) return null;
  const productReal = await missingAsNull(() => fsImpl.promises.realpath(absolute));
  if (!productReal || !samePath(productReal, absolute)) return null;

  const roots = {productRoot: productReal};
  for (const [name, key] of [
    ["Game", "gameRoot"],
    ["ArtResource", "artResourceRoot"],
  ]) {
    const expected = path.join(productReal, name);
    const childStat = await missingAsNull(() => fsImpl.promises.lstat(expected));
    if (!childStat || !childStat.isDirectory() || childStat.isSymbolicLink()) return null;
    const childReal = await missingAsNull(() => fsImpl.promises.realpath(expected));
    if (!childReal || !samePath(childReal, expected)) return null;
    roots[key] = childReal;
  }
  return roots;
}

async function isProductRoot(candidate, fsImpl = fs) {
  return Boolean(await resolveProductRoot(candidate, fsImpl));
}

async function searchUp(start, fsImpl = fs) {
  if (typeof start !== "string" || start.length === 0) return null;
  let current = path.resolve(start);
  const stat = await fsImpl.promises.stat(current).catch(() => null);
  if (stat && stat.isFile()) current = path.dirname(current);
  else if (path.extname(current) && !stat) current = path.dirname(current);
  while (true) {
    const resolved = await resolveProductRoot(current, fsImpl);
    if (resolved) return resolved.productRoot;
    const parent = path.dirname(current);
    if (parent === current) return null;
    current = parent;
  }
}

function testOverride(argv, env) {
  if (!env || env.FRAME_TUNER_TEST_MODE !== "1") return null;
  const index = Array.isArray(argv) ? argv.indexOf("--product-root") : -1;
  return index >= 0 && typeof argv[index + 1] === "string" ? argv[index + 1] : null;
}

async function readSetting(settingsPath, fsImpl = fs) {
  try {
    const value = JSON.parse(await fsImpl.promises.readFile(settingsPath, "utf8"));
    return typeof value.productRoot === "string" ? value.productRoot : null;
  } catch {
    return null;
  }
}

async function writeSetting(settingsPath, productRoot, fsImpl = fs) {
  await fsImpl.promises.mkdir(path.dirname(settingsPath), {recursive: true});
  const temporary = `${settingsPath}.${process.pid}.tmp`;
  await fsImpl.promises.writeFile(
    temporary,
    `${JSON.stringify({productRoot})}\n`,
    {encoding: "utf8", mode: 0o600},
  );
  await fsImpl.promises.rename(temporary, settingsPath);
}

async function findProductRoot({
  app,
  dialog = null,
  argv = process.argv,
  env = process.env,
  execPath = process.execPath,
  fsImpl = fs,
  forceDialog = false,
} = {}) {
  if (!app || typeof app.getAppPath !== "function" || typeof app.getPath !== "function") {
    throw new TypeError("app path services are required");
  }
  const settingsPath = path.join(app.getPath("userData"), "settings.json");
  if (!forceDialog) {
    const override = testOverride(argv, env);
    const overrideRoot = override && await resolveProductRoot(override, fsImpl);
    if (overrideRoot) return overrideRoot.productRoot;
    for (const start of [execPath, app.getAppPath()]) {
      const found = await searchUp(start, fsImpl);
      if (found) return found;
    }
    const remembered = await readSetting(settingsPath, fsImpl);
    const rememberedRoot = remembered && await resolveProductRoot(remembered, fsImpl);
    if (rememberedRoot) return rememberedRoot.productRoot;
  }
  if (!dialog || typeof dialog.showOpenDialog !== "function") return null;
  const selected = await dialog.showOpenDialog({
    title: "选择 HeroDefense Product 目录",
    properties: ["openDirectory"],
  });
  if (selected.canceled || !Array.isArray(selected.filePaths) || selected.filePaths.length !== 1) {
    return null;
  }
  const candidate = selected.filePaths[0];
  const candidateRoot = await resolveProductRoot(candidate, fsImpl);
  if (!candidateRoot) {
    throw new Error("所选目录不是有效 Product 根目录");
  }
  const resolved = candidateRoot.productRoot;
  await writeSetting(settingsPath, resolved, fsImpl);
  return resolved;
}

module.exports = {
  exists,
  findProductRoot,
  isDirectory,
  isProductRoot,
  readSetting,
  resolveProductRoot,
  samePath,
  searchUp,
  testOverride,
  writeSetting,
};
