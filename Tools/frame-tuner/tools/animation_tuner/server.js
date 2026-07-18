"use strict";

const http = require("node:http");
const fs = require("node:fs");
const fsp = require("node:fs/promises");
const path = require("node:path");
const crypto = require("node:crypto");
const Model = require("./model");
const rawConfig = require("./config.json");

const CONFIG = Object.freeze(Object.assign({}, Model.normalizeConfig(rawConfig), {
  port: Number.isInteger(rawConfig.port) ? rawConfig.port : 5179,
  bodyLimitBytes: Number.isInteger(rawConfig.bodyLimitBytes) ? rawConfig.bodyLimitBytes : 1024 * 1024,
}));
const PUBLIC_ROOT = path.join(__dirname, "public");
const DERIVED_ART_ROOT = path.resolve(
  __dirname,
  "..",
  "..",
  "..",
  "..",
  "Game",
  "resources",
  "art"
);
const HOST = "127.0.0.1";

class HttpError extends Error {
  constructor(status, message, code, details) {
    super(message);
    this.name = "HttpError";
    this.status = status;
    this.code = code || "REQUEST_ERROR";
    this.details = details || null;
  }
}

function isInside(childPath, parentPath) {
  const relative = path.relative(parentPath, childPath);
  return relative === ""
    || (relative !== ".." && !relative.startsWith(".." + path.sep) && !path.isAbsolute(relative));
}

function assertSafeRelative(requested, allowEmpty) {
  if (typeof requested !== "string") throw new HttpError(400, "Path must be a string", "BAD_PATH");
  if (requested.indexOf("\0") >= 0) throw new HttpError(400, "NUL is not allowed in paths", "BAD_PATH");
  if (/^[A-Za-z]:/.test(requested)) throw new HttpError(400, "Drive paths are not allowed", "BAD_PATH");
  if (/^[\\/]{2}/.test(requested)) throw new HttpError(400, "UNC paths are not allowed", "BAD_PATH");
  if (path.isAbsolute(requested)) throw new HttpError(400, "Absolute paths are not allowed", "BAD_PATH");
  if (!Model.isSafeRelativePath(requested, allowEmpty)) {
    throw new HttpError(400, "Only clean forward-slash relative paths are allowed", "BAD_PATH");
  }
  return requested;
}

function safeResolve(realRoot, requested, allowEmpty) {
  const relative = assertSafeRelative(requested, allowEmpty);
  const fullPath = relative === ""
    ? realRoot
    : path.resolve(realRoot, ...relative.split("/"));
  if (!isInside(fullPath, realRoot)) throw new HttpError(400, "Path escapes art root", "BAD_PATH");
  return fullPath;
}

async function lstatOrNull(target) {
  try {
    return await fsp.lstat(target);
  } catch (error) {
    if (error && error.code === "ENOENT") return null;
    throw error;
  }
}

async function assertNoLinkedSegments(realRoot, relative, includeLeaf) {
  if (!relative) return;
  const segments = relative.split("/");
  const limit = includeLeaf ? segments.length : Math.max(0, segments.length - 1);
  let cursor = realRoot;
  for (let index = 0; index < limit; index += 1) {
    cursor = path.join(cursor, segments[index]);
    const stat = await lstatOrNull(cursor);
    if (!stat) throw new HttpError(404, "Path does not exist", "NOT_FOUND");
    if (stat.isSymbolicLink()) throw new HttpError(400, "Symlink and junction paths are not allowed", "LINK_PATH");
  }
}

async function resolveReadTarget(realRoot, relative, expectedKind) {
  assertSafeRelative(relative, false);
  await assertNoLinkedSegments(realRoot, relative, true);
  const target = safeResolve(realRoot, relative, false);
  const stat = await lstatOrNull(target);
  if (!stat) throw new HttpError(404, "Path does not exist", "NOT_FOUND");
  if (stat.isSymbolicLink()) throw new HttpError(400, "Symlink and junction paths are not allowed", "LINK_PATH");
  if (expectedKind === "file" && !stat.isFile()) throw new HttpError(400, "Expected a regular file", "NOT_FILE");
  if (expectedKind === "directory" && !stat.isDirectory()) throw new HttpError(400, "Expected a directory", "NOT_DIRECTORY");
  const realTarget = await fsp.realpath(target);
  if (!isInside(realTarget, realRoot)) throw new HttpError(400, "Resolved path escapes art root", "BAD_PATH");
  return { path: realTarget, stat };
}

function dirnamePosix(relative) {
  const slash = relative.lastIndexOf("/");
  return slash < 0 ? "" : relative.slice(0, slash);
}

function basenamePosix(relative) {
  const slash = relative.lastIndexOf("/");
  return slash < 0 ? relative : relative.slice(slash + 1);
}

function joinPosix(left, right) {
  return left ? left + "/" + right : right;
}

function animationJsonPath(baseKey) {
  if (!Model.isSafeBaseKey(baseKey)) {
    throw new HttpError(400, "base_key must be relative to art root", "BAD_BASE_KEY");
  }
  const directory = dirnamePosix(baseKey);
  const leaf = basenamePosix(baseKey);
  return joinPosix(directory, leaf + ".anim.json");
}

function resolveDerivedArtRoot() {
  const stat = fs.lstatSync(DERIVED_ART_ROOT);
  if (!stat.isDirectory() || stat.isSymbolicLink()) {
    throw new Error("Derived art root is not a normal directory: " + DERIVED_ART_ROOT);
  }
  return fs.realpathSync.native(DERIVED_ART_ROOT);
}

function createRepository(rootPath, config) {
  const configuredRoot = path.resolve(rootPath);
  const rootStat = fs.lstatSync(configuredRoot);
  if (!rootStat.isDirectory() || rootStat.isSymbolicLink()) {
    throw new Error("Repository art root must be a normal directory");
  }
  const realRoot = fs.realpathSync.native(configuredRoot);
  const cfg = Model.normalizeConfig(config || CONFIG);
  const resetAuthorizations = new Set();

  async function tree(relative) {
    const selected = relative || "";
    assertSafeRelative(selected, true);
    const target = selected === ""
      ? { path: realRoot, stat: await fsp.lstat(realRoot) }
      : await resolveReadTarget(realRoot, selected, "directory");
    const entries = await fsp.readdir(target.path, { withFileTypes: true });
    const directories = [];
    const pngs = [];
    for (const entry of entries) {
      if (entry.isSymbolicLink()) continue;
      const childRelative = joinPosix(selected, entry.name);
      const childPath = path.join(target.path, entry.name);
      const stat = await lstatOrNull(childPath);
      if (!stat || stat.isSymbolicLink()) continue;
      if (stat.isDirectory()) {
        directories.push({ name: entry.name, path: childRelative });
      } else if (stat.isFile() && entry.name.endsWith(".png")) {
        const realChild = await fsp.realpath(childPath);
        if (isInside(realChild, realRoot)) {
          pngs.push({ name: entry.name, path: childRelative, size: stat.size });
        }
      }
    }
    directories.sort((left, right) => left.name.localeCompare(right.name));
    pngs.sort((left, right) => left.name.localeCompare(right.name));
    return {
      path: selected,
      parent: selected ? dirnamePosix(selected) : null,
      directories,
      pngs,
    };
  }

  async function scan(relative) {
    const listing = await tree(relative || "");
    const grouped = Model.groupPngPaths(listing.pngs.map((item) => item.path), cfg);
    return Object.assign({ path: listing.path }, grouped);
  }

  async function findGroup(baseKey) {
    if (!Model.isSafeBaseKey(baseKey)) throw new HttpError(400, "Invalid base_key", "BAD_BASE_KEY");
    const scanned = await scan(dirnamePosix(baseKey));
    return scanned.groups.find((group) => group.base_key === baseKey) || null;
  }

  function mergeFrameGroups(baseKey, groups) {
    const states = Object.create(null);
    (groups || []).filter(Boolean).forEach((group) => {
      if (group.base_key !== baseKey) {
        throw new HttpError(422, "Manual PNG group base_key mismatch", "BAD_BASE_KEY");
      }
      Object.entries(group.states || {}).forEach(([state, sources]) => {
        if (!states[state]) states[state] = [];
        sources.forEach((source) => {
          if (!states[state].some((existing) => existing.path === source.path)) {
            states[state].push({ img: source.img, path: source.path });
          }
        });
      });
    });
    Object.values(states).forEach((sources) => {
      sources.sort((left, right) => left.img - right.img || left.path.localeCompare(right.path));
    });
    return { base_key: baseKey, states };
  }

  async function ensurePng(relative) {
    if (typeof relative !== "string" || !relative.endsWith(".png")) {
      throw new HttpError(400, "Only lowercase .png files are supported", "NOT_PNG");
    }
    return resolveReadTarget(realRoot, relative, "file");
  }

  async function catalogForStates(baseKey, stateNames) {
    const directory = dirnamePosix(baseKey);
    const leaf = basenamePosix(baseKey);
    const listing = await tree(directory);
    const catalog = {};
    stateNames.forEach((state) => {
      const prefix = leaf + "_" + state + "_";
      catalog[state] = listing.pngs.map((item) => {
        if (!item.name.startsWith(prefix) || !item.name.endsWith(".png")) return null;
        const suffix = item.name.slice(prefix.length, -4);
        if (!/^[0-9]+$/.test(suffix)) return null;
        return { img: Number(suffix), path: item.path };
      }).filter(Boolean).sort((left, right) => left.img - right.img || left.path.localeCompare(right.path));
    });
    return catalog;
  }

  async function readJsonFile(jsonRelative) {
    const target = safeResolve(realRoot, jsonRelative, false);
    const stat = await lstatOrNull(target);
    if (!stat) return null;
    if (stat.isSymbolicLink() || !stat.isFile()) {
      throw new HttpError(422, "Animation JSON is not a regular file", "INVALID_ANIM_JSON");
    }
    await assertNoLinkedSegments(realRoot, jsonRelative, true);
    const realTarget = await fsp.realpath(target);
    if (!isInside(realTarget, realRoot)) {
      throw new HttpError(422, "Animation JSON escapes art root", "INVALID_ANIM_JSON");
    }
    return fsp.readFile(realTarget, "utf8");
  }

  async function load(baseKey, options) {
    if (!Model.isSafeBaseKey(baseKey)) throw new HttpError(400, "Invalid base_key", "BAD_BASE_KEY");
    const settings = options || {};
    const fallbackGroup = settings.fallbackGroup || await findGroup(baseKey);
    const jsonRelative = animationJsonPath(baseKey);
    const jsonText = await readJsonFile(jsonRelative);
    if (settings.forceDefault && jsonText !== null) resetAuthorizations.add(baseKey);
    if (jsonText !== null && !settings.forceDefault) {
      let animation;
      try {
        animation = JSON.parse(jsonText);
      } catch (error) {
        throw new HttpError(
          422,
          "Existing animation JSON is malformed. Reset explicitly before overwriting it.",
          "BAD_ANIM_JSON",
          { base_key: baseKey, can_reset: true }
        );
      }
      const basic = Model.validateAnimation(animation);
      if (!basic.ok || animation.base_key !== baseKey) {
        throw new HttpError(
          422,
          "Existing animation JSON is invalid: " + basic.errors.join("; "),
          "INVALID_ANIM_JSON",
          { base_key: baseKey, can_reset: true, errors: basic.errors }
        );
      }
      const catalog = await catalogForStates(baseKey, Object.keys(animation.states));
      const checked = Model.validateAnimation(animation, { sourceCatalog: catalog });
      if (!checked.ok) {
        throw new HttpError(
          422,
          "Existing animation JSON references invalid or missing PNG files: " + checked.errors.join("; "),
          "INVALID_ANIM_JSON",
          { base_key: baseKey, can_reset: true, errors: checked.errors }
        );
      }
      resetAuthorizations.delete(baseKey);
      return {
        source: "json",
        output: jsonRelative,
        animation,
        catalog,
      };
    }
    if (!fallbackGroup || !Object.keys(fallbackGroup.states || {}).length) {
      throw new HttpError(404, "No grouped PNG frames exist for base_key", "NO_PNG_GROUP");
    }
    const animation = Model.createDefaultAnimation(fallbackGroup, cfg);
    return {
      source: jsonText === null ? "png-default" : "explicit-reset",
      output: jsonRelative,
      animation,
      catalog: Model.catalogFromGroup(fallbackGroup),
    };
  }

  async function manual(files, baseKey, state, forceDefault, currentAnimation) {
    const group = Model.validateManualAssignment(files, baseKey, state);
    for (const file of files) await ensurePng(file);
    const automaticGroup = await findGroup(baseKey);
    const fallbackGroup = mergeFrameGroups(baseKey, [automaticGroup, group]);
    const hasCurrent = currentAnimation !== undefined && currentAnimation !== null;
    let loaded;
    if (hasCurrent && resetAuthorizations.has(baseKey) && !forceDefault) {
      loaded = {
        source: "explicit-reset-current",
        output: animationJsonPath(baseKey),
        animation: currentAnimation,
      };
    } else {
      loaded = await load(baseKey, {
        fallbackGroup,
        forceDefault: Boolean(forceDefault),
      });
    }

    const animation = JSON.parse(JSON.stringify(
      hasCurrent && !forceDefault ? currentAnimation : loaded.animation
    ));
    const basic = Model.validateAnimation(animation);
    if (!basic.ok || animation.base_key !== baseKey) {
      throw new HttpError(
        422,
        "Current editor animation is not strict anim json v1: " + basic.errors.join("; "),
        "INVALID_ANIMATION",
        { errors: basic.errors }
      );
    }
    const currentCatalog = await catalogForStates(baseKey, Object.keys(animation.states));
    const currentChecked = Model.validateAnimation(animation, { sourceCatalog: currentCatalog });
    if (!currentChecked.ok) {
      throw new HttpError(
        422,
        "Current editor animation references missing PNG files: " + currentChecked.errors.join("; "),
        "MISSING_PNG",
        { errors: currentChecked.errors }
      );
    }
    if (!animation.states[state]) {
      animation.states[state] = Model.createDefaultAnimation(group, cfg).states[state];
    }
    const catalog = await catalogForStates(baseKey, Object.keys(animation.states));
    const mergedChecked = Model.validateAnimation(animation, { sourceCatalog: catalog });
    if (!mergedChecked.ok) {
      throw new HttpError(
        422,
        "Merged manual state is invalid: " + mergedChecked.errors.join("; "),
        "INVALID_ANIMATION",
        { errors: mergedChecked.errors }
      );
    }
    return {
      group,
      source: "manual-merge",
      output: animationJsonPath(baseKey),
      animation,
      catalog,
      selected_state: state,
    };
  }

  async function save(animation) {
    const basic = Model.validateAnimation(animation);
    if (!basic.ok) {
      throw new HttpError(422, "Animation is invalid: " + basic.errors.join("; "), "INVALID_ANIMATION", {
        errors: basic.errors,
      });
    }
    const stateNames = Object.keys(animation.states);
    const catalog = await catalogForStates(animation.base_key, stateNames);
    const checked = Model.validateAnimation(animation, { sourceCatalog: catalog });
    if (!checked.ok) {
      throw new HttpError(422, "Animation references missing PNG files: " + checked.errors.join("; "), "MISSING_PNG", {
        errors: checked.errors,
      });
    }
    for (const state of stateNames) {
      for (const frame of animation.states[state].frames) {
        await ensurePng(Model.framePath(animation.base_key, state, frame.img));
      }
    }
    const jsonRelative = animationJsonPath(animation.base_key);
    const previousJson = await readJsonFile(jsonRelative);
    if (previousJson !== null && !resetAuthorizations.has(animation.base_key)) {
      let previousAnimation;
      try {
        previousAnimation = JSON.parse(previousJson);
      } catch (error) {
        throw new HttpError(
          409,
          "Existing animation JSON is malformed. Load it and reset explicitly before saving.",
          "BAD_ANIM_JSON",
          { base_key: animation.base_key, can_reset: true }
        );
      }
      const previousBasic = Model.validateAnimation(previousAnimation);
      if (!previousBasic.ok || previousAnimation.base_key !== animation.base_key) {
        throw new HttpError(
          409,
          "Existing animation JSON is invalid. Load it and reset explicitly before saving.",
          "INVALID_ANIM_JSON",
          { base_key: animation.base_key, can_reset: true, errors: previousBasic.errors }
        );
      }
      const previousCatalog = await catalogForStates(
        animation.base_key,
        Object.keys(previousAnimation.states)
      );
      const previousChecked = Model.validateAnimation(previousAnimation, {
        sourceCatalog: previousCatalog,
      });
      if (!previousChecked.ok) {
        throw new HttpError(
          409,
          "Existing animation JSON references missing PNG files. Reset explicitly before saving.",
          "INVALID_ANIM_JSON",
          { base_key: animation.base_key, can_reset: true, errors: previousChecked.errors }
        );
      }
    }
    const parentRelative = dirnamePosix(jsonRelative);
    const parent = parentRelative === ""
      ? { path: realRoot }
      : await resolveReadTarget(realRoot, parentRelative, "directory");
    await assertNoLinkedSegments(realRoot, parentRelative, true);
    const destination = safeResolve(realRoot, jsonRelative, false);
    const existing = await lstatOrNull(destination);
    if (existing && (existing.isSymbolicLink() || !existing.isFile())) {
      throw new HttpError(422, "Animation output is not a regular file", "INVALID_OUTPUT");
    }
    const tempName = "." + basenamePosix(jsonRelative) + "." + process.pid + "."
      + crypto.randomBytes(8).toString("hex") + ".tmp";
    const tempPath = path.join(parent.path, tempName);
    const payload = JSON.stringify(animation, null, 2) + "\n";
    let handle;
    try {
      handle = await fsp.open(tempPath, "wx", 0o600);
      await handle.writeFile(payload, "utf8");
      await handle.sync();
      await handle.close();
      handle = null;
      await fsp.rename(tempPath, destination);
      resetAuthorizations.delete(animation.base_key);
    } catch (error) {
      if (handle) await handle.close().catch(() => {});
      await fsp.unlink(tempPath).catch(() => {});
      throw error;
    }
    return { saved: true, output: jsonRelative, bytes: Buffer.byteLength(payload) };
  }

  async function image(relative) {
    return ensurePng(relative);
  }

  return Object.freeze({
    root: realRoot,
    config: cfg,
    tree,
    scan,
    findGroup,
    load,
    manual,
    save,
    image,
  });
}

const SECURITY_HEADERS = Object.freeze({
  "cache-control": "no-store",
  "content-security-policy": "default-src 'self'; img-src 'self'; script-src 'self'; style-src 'self'; connect-src 'self'; object-src 'none'; base-uri 'none'; frame-ancestors 'none'",
  "x-content-type-options": "nosniff",
  "x-frame-options": "DENY",
  "referrer-policy": "no-referrer",
});

function send(res, status, body, contentType, method) {
  const buffer = Buffer.isBuffer(body) ? body : Buffer.from(String(body));
  res.writeHead(status, Object.assign({}, SECURITY_HEADERS, {
    "content-type": contentType || "text/plain; charset=utf-8",
    "content-length": buffer.length,
  }));
  res.end(method === "HEAD" ? undefined : buffer);
}

function sendJson(res, status, value, method) {
  send(res, status, JSON.stringify(value, null, 2), "application/json; charset=utf-8", method);
}

function assertSameOrigin(req) {
  const host = req.headers.host || "";
  const expectedHost = HOST + ":" + req.socket.localPort;
  if (host !== expectedHost) {
    throw new HttpError(400, "Host must match the local 127.0.0.1 listener", "BAD_HOST");
  }
  const origin = req.headers.origin;
  if (origin && origin !== "http://" + expectedHost) {
    throw new HttpError(403, "Cross-origin requests are not allowed", "BAD_ORIGIN");
  }
  const fetchSite = req.headers["sec-fetch-site"];
  if (fetchSite && fetchSite !== "same-origin" && fetchSite !== "none") {
    throw new HttpError(403, "Cross-site requests are not allowed", "BAD_ORIGIN");
  }
}

function readJsonBody(req, limit) {
  return new Promise((resolve, reject) => {
    const contentType = String(req.headers["content-type"] || "").split(";")[0].trim();
    if (contentType !== "application/json") {
      reject(new HttpError(415, "Content-Type must be application/json", "BAD_CONTENT_TYPE"));
      req.resume();
      return;
    }
    const declared = Number(req.headers["content-length"]);
    if (Number.isFinite(declared) && declared > limit) {
      reject(new HttpError(413, "Request body is too large", "BODY_TOO_LARGE"));
      req.resume();
      return;
    }
    const chunks = [];
    let size = 0;
    let settled = false;
    req.on("data", (chunk) => {
      if (settled) return;
      size += chunk.length;
      if (size > limit) {
        settled = true;
        reject(new HttpError(413, "Request body is too large", "BODY_TOO_LARGE"));
        return;
      }
      chunks.push(chunk);
    });
    req.on("end", () => {
      if (settled) return;
      settled = true;
      try {
        resolve(JSON.parse(Buffer.concat(chunks).toString("utf8")));
      } catch (error) {
        reject(new HttpError(400, "Request body is not valid JSON", "BAD_JSON"));
      }
    });
    req.on("error", (error) => {
      if (!settled) {
        settled = true;
        reject(error);
      }
    });
  });
}

const STATIC_FILES = Object.freeze({
  "/": { path: path.join(PUBLIC_ROOT, "index.html"), type: "text/html; charset=utf-8" },
  "/index.html": { path: path.join(PUBLIC_ROOT, "index.html"), type: "text/html; charset=utf-8" },
  "/app.js": { path: path.join(PUBLIC_ROOT, "app.js"), type: "text/javascript; charset=utf-8" },
  "/style.css": { path: path.join(PUBLIC_ROOT, "style.css"), type: "text/css; charset=utf-8" },
  "/model.js": { path: path.join(__dirname, "model.js"), type: "text/javascript; charset=utf-8" },
});

function createHttpServer(repository, config) {
  const cfg = Object.assign({}, CONFIG, config || {});
  return http.createServer(async (req, res) => {
    try {
      assertSameOrigin(req);
      const requestUrl = new URL(req.url, "http://" + req.headers.host);
      const pathname = requestUrl.pathname;
      const method = req.method || "GET";

      if ((method === "GET" || method === "HEAD") && STATIC_FILES[pathname]) {
        const asset = STATIC_FILES[pathname];
        const body = await fsp.readFile(asset.path);
        send(res, 200, body, asset.type, method);
        return;
      }
      if (method === "GET" && pathname === "/api/config") {
        sendJson(res, 200, {
          stateWords: repository.config.stateWords,
          defaultDur: repository.config.defaultDur,
          loopRules: repository.config.loopRules,
          artRoot: "Product/Game/resources/art",
          formatVersion: 1,
        }, method);
        return;
      }
      if (method === "GET" && pathname === "/api/tree") {
        sendJson(res, 200, await repository.tree(requestUrl.searchParams.get("path") || ""), method);
        return;
      }
      if (method === "GET" && pathname === "/api/scan") {
        sendJson(res, 200, await repository.scan(requestUrl.searchParams.get("path") || ""), method);
        return;
      }
      if (method === "GET" && pathname === "/api/animation") {
        sendJson(res, 200, await repository.load(requestUrl.searchParams.get("base_key") || ""), method);
        return;
      }
      if (method === "GET" && pathname === "/api/animation/default") {
        sendJson(res, 200, await repository.load(requestUrl.searchParams.get("base_key") || "", {
          forceDefault: true,
        }), method);
        return;
      }
      if (method === "POST" && pathname === "/api/manual") {
        const body = await readJsonBody(req, cfg.bodyLimitBytes);
        sendJson(
          res,
          200,
          await repository.manual(
            body.files,
            body.base_key,
            body.state,
            body.reset === true,
            body.animation
          ),
          method
        );
        return;
      }
      if (method === "PUT" && pathname === "/api/animation") {
        const body = await readJsonBody(req, cfg.bodyLimitBytes);
        sendJson(res, 200, await repository.save(body), method);
        return;
      }
      if (method === "GET" && pathname === "/api/image") {
        const image = await repository.image(requestUrl.searchParams.get("path") || "");
        const bytes = await fsp.readFile(image.path);
        send(res, 200, bytes, "image/png", method);
        return;
      }
      throw new HttpError(404, "Route not found", "NOT_FOUND");
    } catch (error) {
      const known = error instanceof HttpError;
      const status = known ? error.status : 500;
      const payload = {
        error: known ? error.message : "Internal server error",
        code: known ? error.code : "INTERNAL_ERROR",
      };
      if (known && error.details) Object.assign(payload, error.details);
      sendJson(res, status, payload, req.method || "GET");
      if (!known) console.error(error);
    }
  });
}

function start() {
  const artRoot = resolveDerivedArtRoot();
  const repository = createRepository(artRoot, CONFIG);
  const server = createHttpServer(repository, CONFIG);
  server.on("error", (error) => {
    console.error("[Frame Tuner] " + error.message);
    process.exitCode = 1;
  });
  server.listen(CONFIG.port, HOST, () => {
    console.log("[Frame Tuner] Art root: " + repository.root);
    console.log("[Frame Tuner] Open http://" + HOST + ":" + CONFIG.port + "/");
  });
}

if (require.main === module) start();

module.exports = Object.freeze({
  CONFIG,
  DERIVED_ART_ROOT,
  HttpError,
  isInside,
  safeResolve,
  resolveDerivedArtRoot,
  createRepository,
  createHttpServer,
});
