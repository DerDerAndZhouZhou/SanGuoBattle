"use strict";

const http = require("node:http");
const fs = require("node:fs");
const fsp = require("node:fs/promises");
const path = require("node:path");
const crypto = require("node:crypto");
const os = require("node:os");
const { spawn } = require("node:child_process");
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
  "ArtResource",
  "staging"
);
const HOST = "127.0.0.1";
// Import (sprite-sheet slicing) reads source sheets from Product/ArtResource (read-only)
// and shells out to the proven Python slicer; sliced frames are written into the tuner's
// art root (= game library, or a staging dir via FT_ART_ROOT).
const IMPORT_ROOT = path.resolve(__dirname, "..", "..", "..", "..", "ArtResource");
const PROCESS_SCRIPT = path.resolve(__dirname, "..", "..", "..", "图集切帧.py");
const VIDEO_SCRIPT = path.resolve(__dirname, "..", "视频抽帧.py");
const FX_MIX_SCRIPT = path.resolve(__dirname, "..", "帧混合.py");
const RESIZE_SCRIPT = path.resolve(__dirname, "..", "帧重设.py");
const BUNDLE_SCRIPT = path.resolve(__dirname, "..", "动画打包.py");
const MANIFEST_SCRIPT = path.resolve(__dirname, "..", "..", "..", "重生清单.py");
const GAME_ART_ROOT = path.resolve(__dirname, "..", "..", "..", "..", "Game", "resources", "art");
const PYTHON_CMD = process.env.FT_PYTHON && process.env.FT_PYTHON.trim() ? process.env.FT_PYTHON.trim() : "python";
const VIDEO_EXTENSIONS = Object.freeze([".mp4", ".mov", ".webm", ".gif"]);
const IMPORT_JOB_TTL_MS = 10 * 60 * 1000;
const IMPORT_JOB_LIMIT = 32;
const EXT_STEPS = Object.freeze([0, 16, 32, 64, 128]);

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

function fxMixJsonPath(baseKey, state) {
  if (!Model.isSafeBaseKey(baseKey)) {
    throw new HttpError(400, "base_key must be relative to art root", "BAD_BASE_KEY");
  }
  if (!Model.isSafeState(state)) {
    throw new HttpError(400, "state must contain only letters, digits, or underscores", "BAD_STATE");
  }
  const directory = dirnamePosix(baseKey);
  const leaf = basenamePosix(baseKey);
  return joinPosix(directory, leaf + "." + state + ".fxmix.json");
}

function canvasJsonPath(baseKey, state) {
  if (!Model.isSafeBaseKey(baseKey) || !Model.isSafeState(state)) {
    throw new HttpError(400, "invalid canvas sidecar base_key/state", "BAD_INPUT");
  }
  const directory = dirnamePosix(baseKey);
  const leaf = basenamePosix(baseKey);
  return joinPosix(directory, leaf + "." + state + ".canvas.json");
}

function validateExt(value, label) {
  if (!Array.isArray(value)
      || value.length !== 3
      || value.some((item) => !Number.isInteger(item) || !EXT_STEPS.includes(item))) {
    throw new HttpError(
      400,
      (label || "ext") + " must be [L,R,T] using 0/16/32/64/128",
      "BAD_EXT"
    );
  }
  return value.slice();
}

function validateCanvasShape(value, expectedBaseKey, expectedState) {
  if (!isPlainObject(value)
      || !hasOnlyKeys(value, ["version", "base_key", "state", "ext", "hide_hp"])) {
    throw new HttpError(422, "canvas sidecar has invalid fields", "INVALID_CANVAS");
  }
  if (value.version !== 1) {
    throw new HttpError(422, "canvas sidecar version must be 1", "INVALID_CANVAS");
  }
  if (!Model.isSafeBaseKey(value.base_key) || !Model.isSafeState(value.state)) {
    throw new HttpError(422, "canvas sidecar base_key/state is invalid", "INVALID_CANVAS");
  }
  if (value.base_key !== expectedBaseKey || value.state !== expectedState) {
    throw new HttpError(422, "canvas sidecar identity does not match", "INVALID_CANVAS");
  }
  const ext = validateExt(value.ext, "canvas ext");
  if (value.hide_hp !== undefined && typeof value.hide_hp !== "boolean") {
    throw new HttpError(422, "canvas hide_hp must be boolean", "INVALID_CANVAS");
  }
  const result = {
    version: 1,
    base_key: expectedBaseKey,
    state: expectedState,
    ext,
  };
  if (value.hide_hp !== undefined) result.hide_hp = value.hide_hp;
  return result;
}

function isPlainObject(value) {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}

function hasOnlyKeys(value, allowed) {
  return Object.keys(value).every((key) => allowed.includes(key));
}

function numberInRange(value, minimum, maximum) {
  return typeof value === "number"
    && Number.isFinite(value)
    && value >= minimum
    && value <= maximum;
}

function validateLegacyFxMixShape(value, expectedBaseKey, expectedState) {
  if (!isPlainObject(value)
      || !hasOnlyKeys(value, ["version", "base_key", "state", "tracks"])) {
    throw new HttpError(422, "fx mix must contain version, base_key, state, and tracks", "INVALID_FXMIX");
  }
  if (value.version !== 1) throw new HttpError(422, "fx mix version must be 1", "INVALID_FXMIX");
  if (!Model.isSafeBaseKey(value.base_key)) {
    throw new HttpError(422, "fx mix base_key is invalid", "INVALID_FXMIX");
  }
  if (!Model.isSafeState(value.state)) {
    throw new HttpError(422, "fx mix state is invalid", "INVALID_FXMIX");
  }
  if (expectedBaseKey !== undefined && value.base_key !== expectedBaseKey) {
    throw new HttpError(422, "fx mix base_key does not match the request", "INVALID_FXMIX");
  }
  if (expectedState !== undefined && value.state !== expectedState) {
    throw new HttpError(422, "fx mix state does not match the request", "INVALID_FXMIX");
  }
  if (!Array.isArray(value.tracks)) {
    throw new HttpError(422, "fx mix tracks must be an array", "INVALID_FXMIX");
  }

  const tracks = value.tracks.map((track, index) => {
    if (!isPlainObject(track)
        || !hasOnlyKeys(track, [
          "src_base_key", "src_state", "src_from", "start",
          "scale", "dx", "dy", "order", "alpha",
        ])) {
      throw new HttpError(422, "fx mix track " + index + " has invalid fields", "INVALID_FXMIX");
    }
    if (!Model.isSafeBaseKey(track.src_base_key) || !Model.isSafeState(track.src_state)) {
      throw new HttpError(422, "fx mix track " + index + " source is invalid", "INVALID_FXMIX");
    }
    if (!Number.isInteger(track.src_from) || track.src_from < 0) {
      throw new HttpError(422, "fx mix track " + index + " src_from must be a non-negative integer", "INVALID_FXMIX");
    }
    if (!Number.isInteger(track.start) || track.start < 0) {
      throw new HttpError(422, "fx mix track " + index + " start must be a non-negative integer", "INVALID_FXMIX");
    }
    if (!numberInRange(track.scale, 0.05, 8)) {
      throw new HttpError(422, "fx mix track " + index + " scale must be in 0.05..8", "INVALID_FXMIX");
    }
    if (typeof track.dx !== "number" || !Number.isFinite(track.dx)
        || typeof track.dy !== "number" || !Number.isFinite(track.dy)) {
      throw new HttpError(422, "fx mix track " + index + " dx and dy must be finite numbers", "INVALID_FXMIX");
    }
    if (track.order !== "above" && track.order !== "below") {
      throw new HttpError(422, "fx mix track " + index + " order must be above or below", "INVALID_FXMIX");
    }
    if (!numberInRange(track.alpha, 0, 1)) {
      throw new HttpError(422, "fx mix track " + index + " alpha must be in 0..1", "INVALID_FXMIX");
    }
    return {
      src_base_key: track.src_base_key,
      src_state: track.src_state,
      src_from: track.src_from,
      start: track.start,
      scale: track.scale,
      dx: track.dx,
      dy: track.dy,
      order: track.order,
      alpha: track.alpha,
    };
  });
  return {
    version: 1,
    base_key: value.base_key,
    state: value.state,
    tracks,
  };
}

function validateFxMixShape(value, expectedBaseKey, expectedState) {
  if (!isPlainObject(value)
      || !hasOnlyKeys(value, ["version", "base_key", "state", "rows"])) {
    throw new HttpError(
      422,
      "fx mix v2 must contain version, base_key, state, and rows",
      "INVALID_FXMIX"
    );
  }
  if (value.version !== 2) {
    throw new HttpError(422, "fx mix PUT accepts version 2 only", "INVALID_FXMIX");
  }
  if (!Model.isSafeBaseKey(value.base_key)) {
    throw new HttpError(422, "fx mix base_key is invalid", "INVALID_FXMIX");
  }
  if (!Model.isSafeState(value.state)) {
    throw new HttpError(422, "fx mix state is invalid", "INVALID_FXMIX");
  }
  if (expectedBaseKey !== undefined && value.base_key !== expectedBaseKey) {
    throw new HttpError(422, "fx mix base_key does not match the request", "INVALID_FXMIX");
  }
  if (expectedState !== undefined && value.state !== expectedState) {
    throw new HttpError(422, "fx mix state does not match the request", "INVALID_FXMIX");
  }
  if (!Array.isArray(value.rows)) {
    throw new HttpError(422, "fx mix rows must be an array", "INVALID_FXMIX");
  }

  const seenVfxTags = new Set();
  const rows = value.rows.map((row, rowIndex) => {
    const rowLabel = "fx mix row " + rowIndex;
    if (!isPlainObject(row)
        || !hasOnlyKeys(row, ["label", "route", "tag", "order", "stamps"])) {
      throw new HttpError(422, rowLabel + " has invalid fields", "INVALID_FXMIX");
    }
    const label = typeof row.label === "string" ? row.label.trim() : "";
    if (!label || label !== row.label || label.length > 80) {
      throw new HttpError(422, rowLabel + " label must be 1..80 trimmed characters", "INVALID_FXMIX");
    }
    if (row.route !== "bake" && row.route !== "vfx") {
      throw new HttpError(422, rowLabel + " route must be bake or vfx", "INVALID_FXMIX");
    }
    const tag = typeof row.tag === "string" ? row.tag : "";
    if (tag && !Model.isSafeState(tag)) {
      throw new HttpError(422, rowLabel + " tag is invalid", "INVALID_FXMIX");
    }
    if (row.route === "vfx") {
      if (!tag) throw new HttpError(422, rowLabel + " vfx route requires tag", "INVALID_FXMIX");
      if (seenVfxTags.has(tag)) {
        throw new HttpError(
          422,
          rowLabel + " duplicates vfx tag " + tag + " in state " + value.state,
          "INVALID_FXMIX"
        );
      }
      seenVfxTags.add(tag);
    }
    if (row.order !== "above" && row.order !== "below") {
      throw new HttpError(422, rowLabel + " order must be above or below", "INVALID_FXMIX");
    }
    if (!Array.isArray(row.stamps)) {
      throw new HttpError(422, rowLabel + " stamps must be an array", "INVALID_FXMIX");
    }
    let previousAt = -1;
    const stamps = row.stamps.map((stamp, stampIndex) => {
      const stampLabel = rowLabel + " stamp " + stampIndex;
      if (!isPlainObject(stamp)
          || !hasOnlyKeys(stamp, [
            "at", "src", "src_state", "f",
            "dx", "dy", "sx", "sy", "alpha",
          ])) {
        throw new HttpError(422, stampLabel + " has invalid fields", "INVALID_FXMIX");
      }
      if (!Number.isInteger(stamp.at) || stamp.at < 0 || stamp.at <= previousAt) {
        throw new HttpError(
          422,
          stampLabel + " at must be strictly increasing and unique",
          "INVALID_FXMIX"
        );
      }
      previousAt = stamp.at;
      if (typeof stamp.src !== "string"
          || (stamp.src && !Model.isSafeBaseKey(stamp.src))) {
        throw new HttpError(422, stampLabel + " src is invalid", "INVALID_FXMIX");
      }
      if (typeof stamp.src_state !== "string"
          || (stamp.src && !Model.isSafeState(stamp.src_state))) {
        throw new HttpError(422, stampLabel + " src_state is invalid", "INVALID_FXMIX");
      }
      if (!Number.isInteger(stamp.f) || stamp.f < 0) {
        throw new HttpError(422, stampLabel + " f must be a non-negative integer", "INVALID_FXMIX");
      }
      ["dx", "dy", "sx", "sy", "alpha"].forEach((field) => {
        if (typeof stamp[field] !== "number" || !Number.isFinite(stamp[field])) {
          throw new HttpError(422, stampLabel + " " + field + " must be finite", "INVALID_FXMIX");
        }
      });
      if (!numberInRange(stamp.sx, 0.05, 8) || !numberInRange(stamp.sy, 0.05, 8)) {
        throw new HttpError(422, stampLabel + " sx/sy must be in 0.05..8", "INVALID_FXMIX");
      }
      if (!numberInRange(stamp.alpha, 0, 1)) {
        throw new HttpError(422, stampLabel + " alpha must be in 0..1", "INVALID_FXMIX");
      }
      return {
        at: stamp.at,
        src: stamp.src,
        src_state: stamp.src_state,
        f: stamp.f,
        dx: stamp.dx,
        dy: stamp.dy,
        sx: stamp.sx,
        sy: stamp.sy,
        alpha: stamp.alpha,
      };
    });
    return { label, route: row.route, tag, order: row.order, stamps };
  });
  return {
    version: 2,
    base_key: value.base_key,
    state: value.state,
    rows,
  };
}

function migrateFxMixV1(value, baseKey, state, animationFrames, baseSources, sourceCatalogs) {
  const legacy = validateLegacyFxMixShape(value, baseKey, state);
  const basePositions = new Map(baseSources.map((source, index) => [source.img, index]));
  return {
    version: 2,
    base_key: baseKey,
    state,
    rows: legacy.tracks.map((track, trackIndex) => {
      const sourceKey = track.src_base_key + "\n" + track.src_state;
      const sources = sourceCatalogs.get(sourceKey) || [];
      const sourceImgs = new Set(sources.map((source) => source.img));
      const stamps = [];
      animationFrames.forEach((entry, at) => {
        const basePosition = basePositions.get(entry.img);
        if (basePosition === undefined) return;
        const offset = basePosition - track.start;
        const sourceImg = track.src_from + offset;
        if (offset < 0 || !sourceImgs.has(sourceImg)) return;
        const local = track.src_base_key === baseKey;
        stamps.push({
          at,
          src: local ? "" : track.src_base_key,
          src_state: local && track.src_state === state ? "" : track.src_state,
          f: sourceImg,
          dx: track.dx,
          dy: track.dy,
          sx: track.scale,
          sy: track.scale,
          alpha: track.alpha,
        });
      });
      return {
        label: "轨道" + (trackIndex + 1),
        route: "bake",
        tag: "",
        order: track.order,
        stamps,
      };
    }),
  };
}

function parseCanvasSpec(value) {
  if (typeof value !== "string" || !/^\d{2,4}x\d{2,4}$/.test(value)) {
    throw new HttpError(400, "canvas must use WxH", "BAD_CANVAS");
  }
  const parts = value.split("x").map(Number);
  if (parts.some((size) => size < 16 || size > 2048)) {
    throw new HttpError(400, "canvas width and height must be in 16..2048", "BAD_CANVAS");
  }
  return { value: parts[0] + "x" + parts[1], width: parts[0], height: parts[1] };
}

function importCanvasArgs(body) {
  const value = body || {};
  const args = [];
  const ext = value.ext === undefined ? null : validateExt(value.ext, "ext");
  if (ext) {
    const logical = value.canvas === undefined ? "64x64" : parseCanvasSpec(value.canvas).value;
    if (logical !== "64x64") {
      throw new HttpError(400, "extended canvas requires logical canvas 64x64", "BAD_CANVAS");
    }
    if (value.fixed_canvas === false) {
      throw new HttpError(400, "extended canvas requires fixed_canvas", "BAD_CANVAS");
    }
    args.push("--canvas", String(64 + ext[0] + ext[1]) + "x" + String(64 + ext[2]));
    args.push("--fixed-canvas");
  }
  if (!ext && value.canvas !== undefined) {
    args.push("--canvas", parseCanvasSpec(value.canvas).value);
  }
  if (value.fixed_canvas !== undefined && typeof value.fixed_canvas !== "boolean") {
    throw new HttpError(400, "fixed_canvas must be boolean", "BAD_INPUT");
  }
  if (!ext && value.fixed_canvas === true) args.push("--fixed-canvas");
  if (value.scale !== undefined) {
    if (typeof value.scale !== "number" || !Number.isFinite(value.scale) || value.scale <= 0) {
      throw new HttpError(400, "scale must be a positive finite number", "BAD_INPUT");
    }
    if (value.fixed_canvas !== true) {
      throw new HttpError(400, "scale requires fixed_canvas", "BAD_INPUT");
    }
    args.push("--scale", String(value.scale));
  }
  return args;
}

function validateHeroImportRequest(body) {
  if (!isPlainObject(body)
      || !hasOnlyKeys(body, ["name", "base_key", "canvas", "chroma"])) {
    throw new HttpError(400, "hero import accepts name, base_key, canvas, and chroma", "BAD_INPUT");
  }
  const name = String(body.name || "").trim();
  if (!/^[a-z0-9]+(?:_[a-z0-9]+)*$/.test(name)) {
    throw new HttpError(400, "name must be lowercase pinyin tokens", "BAD_INPUT");
  }
  const baseKey = String(body.base_key || ("hero/" + name + "_lv1")).trim();
  if (!Model.isSafeBaseKey(baseKey) || !/^[A-Za-z0-9_-]+(?:\/[A-Za-z0-9_-]+)*$/.test(baseKey)) {
    throw new HttpError(400, "bad base_key", "BAD_INPUT");
  }
  if (body.chroma !== undefined
      && body.chroma !== null
      && typeof body.chroma !== "boolean"
      && typeof body.chroma !== "string") {
    throw new HttpError(400, "chroma must be a string or boolean when provided", "BAD_INPUT");
  }
  return {
    name,
    base_key: baseKey,
    canvas: parseCanvasSpec(body.canvas === undefined ? "64x64" : body.canvas).value,
    chroma: body.chroma === undefined ? null : body.chroma,
  };
}

function validateVideoImportRequest(body) {
  if (!isPlainObject(body)
      || !hasOnlyKeys(body, [
        "video_rel", "base_key", "state", "fps", "step", "start", "end", "canvas",
      ])) {
    throw new HttpError(400, "video import contains unsupported fields", "BAD_INPUT");
  }
  const videoRel = String(body.video_rel || "").trim();
  assertSafeRelative(videoRel, false);
  if (!VIDEO_EXTENSIONS.includes(path.posix.extname(videoRel).toLowerCase())) {
    throw new HttpError(400, "video must be .mp4, .mov, .webm, or .gif", "BAD_INPUT");
  }
  const baseKey = String(body.base_key || "").trim();
  const state = String(body.state || "").trim();
  if (!Model.isSafeBaseKey(baseKey) || !/^[A-Za-z0-9_-]+(?:\/[A-Za-z0-9_-]+)*$/.test(baseKey)) {
    throw new HttpError(400, "bad base_key", "BAD_INPUT");
  }
  if (!Model.isSafeState(state)) {
    throw new HttpError(400, "bad state", "BAD_INPUT");
  }
  const hasFps = body.fps !== undefined && body.fps !== null && body.fps !== "";
  const hasStep = body.step !== undefined && body.step !== null && body.step !== "";
  if (hasFps === hasStep) {
    throw new HttpError(400, "set exactly one of fps or step", "BAD_INPUT");
  }
  const fps = hasFps ? Number(body.fps) : null;
  const step = hasStep ? Number(body.step) : null;
  if (hasFps && (!Number.isFinite(fps) || fps <= 0 || fps > 240)) {
    throw new HttpError(400, "fps must be greater than zero and at most 240", "BAD_INPUT");
  }
  if (hasStep && (!Number.isInteger(step) || step <= 0 || step > 1000000)) {
    throw new HttpError(400, "step must be a positive integer", "BAD_INPUT");
  }
  const start = body.start === undefined || body.start === null || body.start === ""
    ? 0
    : Number(body.start);
  const end = body.end === undefined || body.end === null || body.end === ""
    ? null
    : Number(body.end);
  if (!Number.isFinite(start) || start < 0) {
    throw new HttpError(400, "start must be zero or greater", "BAD_INPUT");
  }
  if (end !== null && (!Number.isFinite(end) || end <= start)) {
    throw new HttpError(400, "end must be greater than start", "BAD_INPUT");
  }
  return {
    video_rel: videoRel,
    base_key: baseKey,
    state,
    fps,
    step,
    start,
    end,
    canvas: parseCanvasSpec(body.canvas === undefined ? "64x64" : body.canvas).value,
  };
}

function validateBakeRequest(body) {
  if (!isPlainObject(body)) throw new HttpError(400, "request body must be an object", "BAD_INPUT");
  const baseKey = String(body.base_key || "").trim();
  const state = String(body.state || "").trim();
  const outState = String(body.out_state || "").trim();
  if (!Model.isSafeBaseKey(baseKey)) throw new HttpError(400, "bad base_key", "BAD_INPUT");
  if (!Model.isSafeState(state) || !Model.isSafeState(outState)) {
    throw new HttpError(400, "bad state or out_state", "BAD_INPUT");
  }
  if (outState === state && body.overwrite !== true) {
    throw new HttpError(409, "overwriting the source state requires overwrite=true", "OVERWRITE_REQUIRED");
  }
  if (body.use_saved !== true && !isPlainObject(body.mix)) {
    throw new HttpError(400, "mix is required unless use_saved is true", "BAD_INPUT");
  }
  return {
    base_key: baseKey,
    state,
    out_state: outState,
    overwrite: body.overwrite === true,
    use_saved: body.use_saved === true,
    mix: body.mix,
  };
}

function validateResizeRequest(body) {
  if (!isPlainObject(body)) throw new HttpError(400, "request body must be an object", "BAD_INPUT");
  const baseKey = String(body.base_key || "").trim();
  const state = String(body.state || "").trim();
  if (!Model.isSafeBaseKey(baseKey) || !Model.isSafeState(state)) {
    throw new HttpError(400, "bad base_key or state", "BAD_INPUT");
  }
  if (body.overwrite !== true) {
    throw new HttpError(409, "frame resize requires overwrite=true", "OVERWRITE_REQUIRED");
  }
  const hasScale = body.content_scale !== undefined;
  const hasHeight = body.content_height !== undefined;
  if (hasScale === hasHeight) {
    throw new HttpError(400, "set exactly one of content_scale or content_height", "BAD_INPUT");
  }
  if (hasScale && !numberInRange(body.content_scale, Number.MIN_VALUE, Number.MAX_VALUE)) {
    throw new HttpError(400, "content_scale must be greater than zero", "BAD_INPUT");
  }
  if (hasHeight && (!Number.isInteger(body.content_height) || body.content_height <= 0)) {
    throw new HttpError(400, "content_height must be a positive integer", "BAD_INPUT");
  }
  if (body.resample !== undefined && !["nearest", "lanczos"].includes(body.resample)) {
    throw new HttpError(400, "resample must be nearest or lanczos", "BAD_INPUT");
  }
  return {
    base_key: baseKey,
    state,
    canvas: parseCanvasSpec(body.canvas).value,
    content_scale: hasScale ? body.content_scale : null,
    content_height: hasHeight ? body.content_height : null,
    resample: body.resample || null,
  };
}

function validateBundleExportRequest(body) {
  if (!isPlainObject(body) || !hasOnlyKeys(body, ["base_key"])) {
    throw new HttpError(
      400,
      "bundle export accepts only base_key",
      "BAD_INPUT"
    );
  }
  if (typeof body.base_key !== "string") {
    throw new HttpError(400, "base_key must be a string", "BAD_BASE_KEY");
  }
  const baseKey = body.base_key.trim();
  if (!Model.isSafeBaseKey(baseKey)) {
    throw new HttpError(400, "bad base_key", "BAD_BASE_KEY");
  }
  return { base_key: baseKey };
}

function validateFxExportRequest(body) {
  if (!isPlainObject(body)
      || !hasOnlyKeys(body, ["base_key", "tag", "out_name"])) {
    throw new HttpError(
      400,
      "fx export accepts base_key, tag, and out_name",
      "BAD_INPUT"
    );
  }
  const baseKey = typeof body.base_key === "string" ? body.base_key.trim() : "";
  const tag = typeof body.tag === "string" ? body.tag.trim() : "";
  const outName = typeof body.out_name === "string" ? body.out_name.trim() : "";
  if (!Model.isSafeBaseKey(baseKey)) {
    throw new HttpError(400, "bad base_key", "BAD_BASE_KEY");
  }
  if (!Model.isSafeState(tag)) {
    throw new HttpError(400, "tag must contain letters, digits, or underscores", "BAD_INPUT");
  }
  if (!Model.isSafeState(outName)) {
    throw new HttpError(400, "out_name must be one safe file name without extension", "BAD_INPUT");
  }
  return {
    base_key: baseKey,
    tag,
    out_name: outName,
    out_base_key: "vfx/" + outName,
  };
}

function resolveDerivedArtRoot() {
  // FT_ART_ROOT lets the review flow point the tuner at a staging directory
  // (frames verified outside the game library, then committed in separately).
  const override = process.env.FT_ART_ROOT;
  const target = override && override.trim() ? path.resolve(override.trim()) : DERIVED_ART_ROOT;
  fs.mkdirSync(target, { recursive: true });
  const stat = fs.lstatSync(target);
  if (!stat.isDirectory() || stat.isSymbolicLink()) {
    throw new Error("Art root is not a normal directory: " + target);
  }
  return fs.realpathSync.native(target);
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

  async function frameLibrary() {
    const pngPaths = [];
    async function walk(absolute, relative) {
      const entries = await fsp.readdir(absolute, { withFileTypes: true });
      for (const entry of entries) {
        if (entry.name.startsWith(".") || entry.isSymbolicLink()) continue;
        const childAbsolute = path.join(absolute, entry.name);
        const childRelative = joinPosix(relative, entry.name);
        const stat = await lstatOrNull(childAbsolute);
        if (!stat || stat.isSymbolicLink()) continue;
        if (stat.isDirectory()) {
          await walk(childAbsolute, childRelative);
        } else if (stat.isFile() && entry.name.endsWith(".png")) {
          pngPaths.push(childRelative);
        }
      }
    }
    await walk(realRoot, "");
    return Model.groupPngPaths(pngPaths, cfg);
  }

  async function stateFrames(baseKey, state) {
    if (!Model.isSafeBaseKey(baseKey) || !Model.isSafeState(state)) {
      throw new HttpError(400, "Invalid base_key or state", "BAD_INPUT");
    }
    const group = await findGroup(baseKey);
    const sources = group && group.states && group.states[state];
    if (!Array.isArray(sources) || sources.length === 0) {
      throw new HttpError(422, "No source PNG frames exist for " + baseKey + " / " + state, "MISSING_FX_FRAME");
    }
    const resolved = [];
    for (const source of sources) {
      const target = await ensurePng(source.path);
      resolved.push({ img: source.img, relative: source.path, path: target.path });
    }
    return resolved;
  }

  async function validateFxMixReferences(value, expectedBaseKey, expectedState) {
    const mix = validateFxMixShape(value, expectedBaseKey, expectedState);
    const loadedAnimation = await load(mix.base_key);
    const stateValue = loadedAnimation.animation.states[mix.state];
    if (!stateValue) {
      throw new HttpError(422, "fx mix state is absent from anim.json", "INVALID_FXMIX");
    }
    for (let rowIndex = 0; rowIndex < mix.rows.length; rowIndex += 1) {
      const row = mix.rows[rowIndex];
      for (let stampIndex = 0; stampIndex < row.stamps.length; stampIndex += 1) {
        const stamp = row.stamps[stampIndex];
        if (stamp.at >= stateValue.frames.length) {
          throw new HttpError(
            422,
            "fx mix row " + rowIndex + " stamp " + stampIndex + " at exceeds timeline",
            "INVALID_FXMIX"
          );
        }
        const sourceBase = stamp.src || mix.base_key;
        const sourceState = stamp.src_state || mix.state;
        const sources = await stateFrames(sourceBase, sourceState);
        if (!sources.some((source) => source.img === stamp.f)) {
          throw new HttpError(
            422,
            "fx mix row " + rowIndex + " stamp " + stampIndex
              + " references missing source img " + stamp.f,
            "MISSING_FX_FRAME"
          );
        }
      }
    }
    return mix;
  }

  async function readFxMixFile(relative) {
    if (!relative.endsWith(".fxmix.json")) {
      throw new HttpError(400, "fx mix sidecar must end in .fxmix.json", "BAD_PATH");
    }
    const target = safeResolve(realRoot, relative, false);
    const stat = await lstatOrNull(target);
    if (!stat) return null;
    if (stat.isSymbolicLink() || !stat.isFile()) {
      throw new HttpError(422, "fx mix sidecar is not a regular file", "INVALID_FXMIX");
    }
    await assertNoLinkedSegments(realRoot, relative, true);
    const realTarget = await fsp.realpath(target);
    if (!isInside(realTarget, realRoot)) {
      throw new HttpError(422, "fx mix sidecar escapes art root", "INVALID_FXMIX");
    }
    return fsp.readFile(realTarget, "utf8");
  }

  async function loadFxMix(baseKey, state) {
    const output = fxMixJsonPath(baseKey, state);
    const text = await readFxMixFile(output);
    if (text === null) {
      await stateFrames(baseKey, state);
      return {
        source: "default",
        output,
        mix: { version: 2, base_key: baseKey, state, rows: [] },
      };
    }
    let value;
    try {
      value = JSON.parse(text);
    } catch (error) {
      throw new HttpError(
        422,
        "Existing fx mix sidecar is malformed. Baking is locked until it is repaired.",
        "BAD_FXMIX_JSON",
        { base_key: baseKey, state, bake_locked: true }
      );
    }
    try {
      let candidate = value;
      let source = "json";
      if (value && value.version === 1) {
        const legacy = validateLegacyFxMixShape(value, baseKey, state);
        const loadedAnimation = await load(baseKey);
        const stateValue = loadedAnimation.animation.states[state];
        if (!stateValue) {
          throw new HttpError(422, "legacy fx mix state is absent from anim.json", "INVALID_FXMIX");
        }
        const baseSources = await stateFrames(baseKey, state);
        const catalogs = new Map();
        for (const track of legacy.tracks) {
          const key = track.src_base_key + "\n" + track.src_state;
          if (!catalogs.has(key)) {
            catalogs.set(key, await stateFrames(track.src_base_key, track.src_state));
          }
        }
        candidate = migrateFxMixV1(
          legacy,
          baseKey,
          state,
          stateValue.frames,
          baseSources,
          catalogs
        );
        source = "migrated-v1";
      }
      const mix = await validateFxMixReferences(candidate, baseKey, state);
      return { source, output, mix };
    } catch (error) {
      const message = error instanceof HttpError ? error.message : "fx mix sidecar is invalid";
      throw new HttpError(
        422,
        "Existing fx mix sidecar is invalid: " + message,
        "INVALID_FXMIX",
        { base_key: baseKey, state, bake_locked: true }
      );
    }
  }

  async function saveFxMix(value) {
    const shaped = validateFxMixShape(value);
    const mix = await validateFxMixReferences(shaped, shaped.base_key, shaped.state);
    const output = fxMixJsonPath(mix.base_key, mix.state);
    const parentRelative = dirnamePosix(output);
    const parent = parentRelative === ""
      ? { path: realRoot }
      : await resolveReadTarget(realRoot, parentRelative, "directory");
    await assertNoLinkedSegments(realRoot, parentRelative, true);
    const destination = safeResolve(realRoot, output, false);
    const existing = await lstatOrNull(destination);
    if (existing && (existing.isSymbolicLink() || !existing.isFile())) {
      throw new HttpError(422, "fx mix output is not a regular file", "INVALID_OUTPUT");
    }

    const payload = JSON.stringify(mix, null, 2) + "\n";
    const tempName = "." + basenamePosix(output) + "." + process.pid + "."
      + crypto.randomBytes(8).toString("hex") + ".tmp";
    const tempPath = path.join(parent.path, tempName);
    let handle;
    try {
      handle = await fsp.open(tempPath, "wx", 0o600);
      await handle.writeFile(payload, "utf8");
      await handle.sync();
      await handle.close();
      handle = null;
      await fsp.rename(tempPath, destination);
    } catch (error) {
      if (handle) await handle.close().catch(() => {});
      await fsp.unlink(tempPath).catch(() => {});
      throw error;
    }
    return { saved: true, output, bytes: Buffer.byteLength(payload), mix };
  }

  async function expandFxMix(value, expectedBaseKey, expectedState) {
    const mix = await validateFxMixReferences(value, expectedBaseKey, expectedState);
    const loadedAnimation = await load(mix.base_key);
    const animationFrames = loadedAnimation.animation.states[mix.state].frames;
    const baseCatalog = await stateFrames(mix.base_key, mix.state);
    const baseByImg = new Map(baseCatalog.map((source) => [source.img, source]));
    const preparedRows = [];
    for (const row of mix.rows) {
      if (row.route !== "bake") continue;
      const stamps = [];
      for (const stamp of row.stamps) {
        const sourceBase = stamp.src || mix.base_key;
        const sourceState = stamp.src_state || mix.state;
        const sources = await stateFrames(sourceBase, sourceState);
        const source = sources.find((item) => item.img === stamp.f);
        stamps.push({ stamp, source });
      }
      preparedRows.push({ row, stamps: new Map(stamps.map((item) => [item.stamp.at, item])) });
    }
    return {
      version: 2,
      base_key: mix.base_key,
      state: mix.state,
      frames: animationFrames.map((entry, at) => {
        const base = baseByImg.get(entry.img);
        if (!base) {
          throw new HttpError(422, "anim timeline references a missing base frame", "MISSING_PNG");
        }
        const effects = [];
        preparedRows.forEach((prepared, rowIndex) => {
          const selected = prepared.stamps.get(at);
          if (!selected) return;
          effects.push({
            file: selected.source.path,
            sx: selected.stamp.sx,
            sy: selected.stamp.sy,
            dx: selected.stamp.dx,
            dy: selected.stamp.dy,
            order: prepared.row.order,
            alpha: selected.stamp.alpha,
            track: rowIndex,
          });
        });
        return { img: entry.img, base: base.path, effects };
      }),
    };
  }

  async function loadCanvas(baseKey, state) {
    const output = canvasJsonPath(baseKey, state);
    const text = await readJsonFile(output);
    if (text === null) {
      return {
        source: "default",
        output,
        canvas: {
          version: 1,
          base_key: baseKey,
          state,
          ext: [0, 0, 0],
        },
      };
    }
    let value;
    try {
      value = JSON.parse(text);
    } catch (error) {
      throw new HttpError(422, "canvas sidecar is malformed", "INVALID_CANVAS");
    }
    return {
      source: "json",
      output,
      canvas: validateCanvasShape(value, baseKey, state),
    };
  }

  async function saveCanvas(value) {
    if (!isPlainObject(value)) {
      throw new HttpError(400, "canvas sidecar must be an object", "BAD_INPUT");
    }
    const checked = validateCanvasShape(value, value.base_key, value.state);
    const saved = await writeCanvasSidecar(
      realRoot,
      checked.base_key,
      checked.state,
      checked.ext,
      checked.hide_hp
    );
    return {
      saved: true,
      output: canvasJsonPath(checked.base_key, checked.state),
      canvas: saved,
    };
  }

  return Object.freeze({
    root: realRoot,
    config: cfg,
    tree,
    scan,
    findGroup,
    load,
    save,
    image,
    frameLibrary,
    stateFrames,
    validateFxMixReferences,
    loadFxMix,
    saveFxMix,
    expandFxMix,
    loadCanvas,
    saveCanvas,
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

function spawnAsync(cmd, args) {
  return new Promise((resolve) => {
    let stdout = "";
    let stderr = "";
    let child;
    try {
      child = spawn(cmd, args, { windowsHide: true });
    } catch (err) {
      resolve({ code: -1, stdout: "", stderr: String((err && err.message) || err) });
      return;
    }
    child.on("error", (err) => resolve({ code: -1, stdout, stderr: stderr + String((err && err.message) || err) }));
    if (child.stdout) child.stdout.on("data", (chunk) => { stdout += chunk; });
    if (child.stderr) child.stderr.on("data", (chunk) => { stderr += chunk; });
    child.on("close", (code) => resolve({ code, stdout, stderr }));
  });
}

function delay(milliseconds) {
  return new Promise((resolve) => setTimeout(resolve, milliseconds));
}

function createImportJobStore(options) {
  const settings = options || {};
  const ttlMs = Number.isFinite(settings.ttlMs) && settings.ttlMs > 0
    ? settings.ttlMs
    : IMPORT_JOB_TTL_MS;
  const limit = Number.isInteger(settings.limit) && settings.limit > 0
    ? settings.limit
    : IMPORT_JOB_LIMIT;
  const now = typeof settings.now === "function" ? settings.now : Date.now;
  const idFactory = typeof settings.idFactory === "function"
    ? settings.idFactory
    : () => crypto.randomUUID();
  const jobs = new Map();

  function snapshot(job) {
    if (!job) return null;
    return {
      id: job.id,
      kind: job.kind,
      phase: job.phase,
      done: job.done,
      total: job.total,
      percent: job.percent,
      current: job.current,
      finished: job.finished,
      ok: job.ok,
      results: job.results,
      error: job.error,
    };
  }

  function pruneExpired() {
    const timestamp = now();
    for (const [id, job] of jobs) {
      if (job.finished
          && job.completedAt !== null
          && timestamp - job.completedAt >= ttlMs) {
        jobs.delete(id);
      }
    }
  }

  function scheduleExpiry(job, waitMs) {
    if (settings.scheduleCleanup === false) return;
    const timer = setTimeout(() => {
      const current = jobs.get(job.id);
      if (!current || current !== job || !job.finished || job.completedAt === null) return;
      const remaining = ttlMs - (now() - job.completedAt);
      if (remaining <= 0) jobs.delete(job.id);
      else scheduleExpiry(job, remaining);
    }, waitMs || ttlMs);
    if (typeof timer.unref === "function") timer.unref();
  }

  function create(kind) {
    pruneExpired();
    while (jobs.size >= limit) {
      const oldest = jobs.keys().next();
      if (oldest.done) break;
      jobs.delete(oldest.value);
    }
    let id = idFactory();
    while (jobs.has(id)) id = idFactory();
    const job = {
      id,
      kind,
      phase: kind === "video" ? "extracting" : "measuring",
      done: 0,
      total: 0,
      percent: 0,
      current: "",
      finished: false,
      ok: null,
      results: null,
      error: null,
      completedAt: null,
    };
    jobs.set(id, job);
    return job;
  }

  function update(job, patch) {
    if (!job || job.finished || jobs.get(job.id) !== job) return;
    const value = patch || {};
    if (typeof value.phase === "string") job.phase = value.phase;
    if (Number.isInteger(value.done) && value.done >= 0) job.done = value.done;
    if (Number.isInteger(value.total) && value.total >= 0) job.total = value.total;
    if (Number.isFinite(value.percent)) {
      job.percent = Math.max(0, Math.min(100, Math.round(value.percent)));
    }
    if (value.current !== undefined) job.current = String(value.current || "");
  }

  function finish(job, result) {
    if (!job || job.finished || jobs.get(job.id) !== job) return;
    job.phase = "done";
    job.done = job.total;
    job.percent = 100;
    job.finished = true;
    job.ok = Boolean(result && result.ok === true);
    job.results = result === undefined ? null : result;
    job.error = result && result.ok === false && result.error
      ? String(result.error)
      : null;
    job.completedAt = now();
    scheduleExpiry(job);
  }

  function fail(job, error) {
    if (!job || job.finished || jobs.get(job.id) !== job) return;
    job.phase = "failed";
    job.finished = true;
    job.ok = false;
    job.results = null;
    job.error = error && error.message ? error.message : String(error || "import failed");
    job.completedAt = now();
    scheduleExpiry(job);
  }

  function start(kind, action) {
    const job = create(kind);
    setImmediate(() => {
      Promise.resolve()
        .then(() => action((patch) => update(job, patch)))
        .then((result) => finish(job, result))
        .catch((error) => fail(job, error));
    });
    return job.id;
  }

  function get(id) {
    pruneExpired();
    return snapshot(jobs.get(id) || null);
  }

  return Object.freeze({ start, get });
}

async function realNormalDirectory(rootPath, label) {
  const configured = path.resolve(rootPath);
  const stat = await lstatOrNull(configured);
  if (!stat || !stat.isDirectory() || stat.isSymbolicLink()) {
    throw new Error((label || "Directory") + " is not a normal directory: " + configured);
  }
  return fsp.realpath(configured);
}

async function walkImportFiles(rootPath) {
  const realRoot = await realNormalDirectory(rootPath, "Import root");
  const files = [];
  async function walk(absolute, relative) {
    const entries = await fsp.readdir(absolute, { withFileTypes: true });
    entries.sort((left, right) => left.name.localeCompare(right.name));
    for (const entry of entries) {
      if (entry.name.startsWith(".") || entry.isSymbolicLink()) continue;
      const childAbsolute = path.join(absolute, entry.name);
      const childRelative = joinPosix(relative, entry.name);
      const stat = await lstatOrNull(childAbsolute);
      if (!stat || stat.isSymbolicLink()) continue;
      if (stat.isDirectory()) {
        await walk(childAbsolute, childRelative);
      } else if (stat.isFile()) {
        files.push({ path: childRelative, name: entry.name });
      }
    }
  }
  await walk(realRoot, "");
  return { root: realRoot, files };
}

function parseImportSheet(relativePath, stateWords) {
  if (!Model.isSafeRelativePath(relativePath, false)) return null;
  const segments = relativePath.split("/");
  if (segments.length !== 3 || segments[0] !== "Raw_Sheet") return null;
  const name = segments[1];
  if (!/^[a-z0-9]+(?:_[a-z0-9]+)*$/.test(name)) return null;
  const leaf = segments[2];
  const prefix = name + "_";
  if (!leaf.startsWith(prefix) || !leaf.endsWith(".png")) return null;
  const state = leaf.slice(prefix.length, -4);
  const words = Array.from(new Set(stateWords || CONFIG.stateWords))
    .filter(Model.isSafeState);
  if (!words.includes(state)) return null;
  return {
    name,
    base_key: "hero/" + name + "_lv1",
    state,
    rel: relativePath,
  };
}

async function listRawSheetFiles(rootPath) {
  const realRoot = await realNormalDirectory(rootPath, "Import root");
  const rawSheetPath = path.join(realRoot, "Raw_Sheet");
  const rawSheetStat = await lstatOrNull(rawSheetPath);
  if (!rawSheetStat) return [];
  if (!rawSheetStat.isDirectory() || rawSheetStat.isSymbolicLink()) {
    throw new Error("Raw_Sheet is not a normal directory: " + rawSheetPath);
  }
  const realRawSheet = await fsp.realpath(rawSheetPath);
  if (!isInside(realRawSheet, realRoot)) {
    throw new Error("Raw_Sheet resolves outside import root: " + rawSheetPath);
  }

  const files = [];
  const heroEntries = await fsp.readdir(realRawSheet, { withFileTypes: true });
  heroEntries.sort((left, right) => left.name.localeCompare(right.name));
  for (const heroEntry of heroEntries) {
    if (heroEntry.name.startsWith(".")
        || heroEntry.isSymbolicLink()
        || !heroEntry.isDirectory()
        || !/^[a-z0-9]+(?:_[a-z0-9]+)*$/.test(heroEntry.name)) {
      continue;
    }
    const heroPath = path.join(realRawSheet, heroEntry.name);
    const heroStat = await lstatOrNull(heroPath);
    if (!heroStat || !heroStat.isDirectory() || heroStat.isSymbolicLink()) continue;
    const realHeroPath = await fsp.realpath(heroPath);
    if (!isInside(realHeroPath, realRawSheet)) continue;

    const entries = await fsp.readdir(realHeroPath, { withFileTypes: true });
    entries.sort((left, right) => left.name.localeCompare(right.name));
    for (const entry of entries) {
      if (entry.name.startsWith(".") || entry.isSymbolicLink() || !entry.isFile()) continue;
      const filePath = path.join(realHeroPath, entry.name);
      const fileStat = await lstatOrNull(filePath);
      if (!fileStat || !fileStat.isFile() || fileStat.isSymbolicLink()) continue;
      const realFilePath = await fsp.realpath(filePath);
      if (!isInside(realFilePath, realHeroPath)) continue;
      files.push({
        path: joinPosix(joinPosix("Raw_Sheet", heroEntry.name), entry.name),
        name: entry.name,
      });
    }
  }
  return files;
}

async function listImportSources(options) {
  const settings = options || {};
  const walked = await walkImportFiles(settings.importRoot || IMPORT_ROOT);
  const hasGenerated = walked.files.some((item) => item.path.startsWith("generated/"));
  const sheetPool = hasGenerated
    ? walked.files.filter((item) => item.path.startsWith("generated/"))
    : walked.files;
  const sheets = sheetPool
    .filter((item) => /\.png$/i.test(item.name))
    .sort((left, right) => left.path.localeCompare(right.path));
  const videos = walked.files
    .filter((item) => VIDEO_EXTENSIONS.includes(path.posix.extname(item.name).toLowerCase()))
    .sort((left, right) => left.path.localeCompare(right.path));
  return {
    root: hasGenerated ? "Product/ArtResource/generated" : "Product/ArtResource",
    sheets,
    videos,
  };
}

async function listImportHeroes(repository, options) {
  const settings = options || {};
  const rawSheetFiles = await listRawSheetFiles(settings.importRoot || IMPORT_ROOT);
  const heroes = new Map();
  function ensureHero(name) {
    if (!heroes.has(name)) {
      heroes.set(name, {
        name,
        base_key: "hero/" + name + "_lv1",
        sheets: new Map(),
        staged: false,
      });
    }
    return heroes.get(name);
  }

  rawSheetFiles.forEach((item) => {
    const parsed = parseImportSheet(item.path, repository.config.stateWords);
    if (!parsed) return;
    const hero = ensureHero(parsed.name);
    if (!hero.sheets.has(parsed.state)) hero.sheets.set(parsed.state, parsed);
  });

  const stagedLibrary = await repository.frameLibrary();
  stagedLibrary.groups.forEach((group) => {
    const match = /^hero\/([a-z0-9]+(?:_[a-z0-9]+)*)_lv1$/.exec(group.base_key);
    if (!match || Object.keys(group.states || {}).length === 0) return;
    ensureHero(match[1]).staged = true;
  });

  return Array.from(heroes.values(), (hero) => ({
    name: hero.name,
    base_key: hero.base_key,
    sheets: Array.from(hero.sheets.values(), (sheet) => ({
      state: sheet.state,
      rel: sheet.rel,
    })).sort((left, right) => left.state.localeCompare(right.state)),
    staged: hero.staged,
  })).sort((left, right) => left.name.localeCompare(right.name));
}

async function resolveImportFile(rootPath, relativePath, extensions) {
  const realRoot = await realNormalDirectory(rootPath, "Import root");
  const target = await resolveReadTarget(realRoot, assertSafeRelative(relativePath, false), "file");
  if (extensions && !extensions.includes(path.extname(target.path).toLowerCase())) {
    throw new HttpError(400, "file type is not allowed", "BAD_INPUT");
  }
  return target.path;
}

async function ensureImportOutputDirectory(repositoryRoot, baseKey) {
  if (!Model.isSafeBaseKey(baseKey) || !/^[A-Za-z0-9_-]+(?:\/[A-Za-z0-9_-]+)*$/.test(baseKey)) {
    throw new HttpError(400, "bad base_key", "BAD_INPUT");
  }
  const directory = dirnamePosix(baseKey);
  let cursor = repositoryRoot;
  if (!directory) return cursor;
  for (const segment of directory.split("/")) {
    cursor = path.join(cursor, segment);
    let stat = await lstatOrNull(cursor);
    if (!stat) {
      await fsp.mkdir(cursor);
      stat = await fsp.lstat(cursor);
    }
    if (!stat.isDirectory() || stat.isSymbolicLink()) {
      throw new HttpError(400, "base_key crosses a linked or non-directory path", "BAD_INPUT");
    }
  }
  return cursor;
}

async function writeCanvasSidecar(repositoryRoot, baseKey, state, ext, hideHp) {
  const checkedExt = validateExt(ext, "ext");
  const relative = canvasJsonPath(baseKey, state);
  const destination = safeResolve(repositoryRoot, relative, false);
  const parent = path.dirname(destination);
  const parentStat = await fsp.lstat(parent);
  if (!parentStat.isDirectory() || parentStat.isSymbolicLink()) {
    throw new HttpError(422, "canvas sidecar parent must be a normal directory", "INVALID_OUTPUT");
  }
  const existing = await lstatOrNull(destination);
  if (existing && (existing.isSymbolicLink() || !existing.isFile())) {
    throw new HttpError(422, "canvas sidecar output must be a regular file", "INVALID_OUTPUT");
  }
  const payload = {
    version: 1,
    base_key: baseKey,
    state,
    ext: checkedExt,
  };
  if (hideHp !== undefined) {
    if (typeof hideHp !== "boolean") {
      throw new HttpError(400, "hide_hp must be boolean", "BAD_INPUT");
    }
    payload.hide_hp = hideHp;
  }
  const bytes = JSON.stringify(payload, null, 2) + "\n";
  const tempPath = path.join(
    parent,
    "." + path.basename(destination) + "." + process.pid + "."
      + crypto.randomBytes(8).toString("hex") + ".tmp"
  );
  let handle;
  try {
    handle = await fsp.open(tempPath, "wx", 0o600);
    await handle.writeFile(bytes, "utf8");
    await handle.sync();
    await handle.close();
    handle = null;
    await fsp.rename(tempPath, destination);
  } catch (error) {
    if (handle) await handle.close().catch(() => {});
    await fsp.unlink(tempPath).catch(() => {});
    throw error;
  }
  return payload;
}

async function readHeroExtMap(importRoot, heroName, knownStates) {
  const rawRoot = await realNormalDirectory(path.join(importRoot, "Raw_Sheet"), "Raw_Sheet");
  const candidate = path.join(rawRoot, heroName, "_ext.json");
  const stat = await lstatOrNull(candidate);
  if (!stat) return new Map();
  if (stat.isSymbolicLink() || !stat.isFile()) {
    throw new HttpError(422, "_ext.json must be a normal file", "BAD_EXT");
  }
  const realCandidate = await fsp.realpath(candidate);
  if (!isInside(realCandidate, rawRoot)) {
    throw new HttpError(400, "_ext.json escapes Raw_Sheet", "BAD_EXT");
  }
  let value;
  try {
    value = JSON.parse(await fsp.readFile(realCandidate, "utf8"));
  } catch (error) {
    throw new HttpError(422, "_ext.json is not valid UTF-8 JSON", "BAD_EXT");
  }
  if (!isPlainObject(value)) {
    throw new HttpError(422, "_ext.json root must be an object", "BAD_EXT");
  }
  const allowed = new Set(knownStates);
  const result = new Map();
  Object.keys(value).forEach((state) => {
    if (!Model.isSafeState(state) || !allowed.has(state)) {
      throw new HttpError(422, "_ext.json contains unknown state " + state, "BAD_EXT");
    }
    result.set(state, validateExt(value[state], "_ext.json " + state));
  });
  return result;
}

async function runImport(repositoryRoot, body, options) {
  const settings = options || {};
  const baseKey = String((body && body.base_key) || "").trim();
  const state = String((body && body.state) || "").trim();
  const count = parseInt(body && body.count, 10);
  const rows = parseInt(body && body.rows, 10) || 1;
  const cols = parseInt(body && body.cols, 10) || count;
  const mode = String((body && body.mode) || "standard");
  const splitMode = String((body && body.split_mode) || "cells");
  const sheetRel = String((body && body.sheet) || "");
  const canvasArgs = importCanvasArgs(body);
  if (!/^[A-Za-z0-9_/-]+$/.test(baseKey) || baseKey.includes("..")) throw new HttpError(400, "bad base_key", "BAD_INPUT");
  if (!/^[A-Za-z0-9_]+$/.test(state)) throw new HttpError(400, "bad state", "BAD_INPUT");
  if (!(count > 0 && count <= 64)) throw new HttpError(400, "count must be 1..64", "BAD_INPUT");
  if (!(rows >= 1 && rows <= 8) || !(cols >= 1 && cols <= 64)) throw new HttpError(400, "bad rows/cols", "BAD_INPUT");
  if (!["standard", "attack-overflow", "fixed-scale-overflow"].includes(mode)) throw new HttpError(400, "bad mode", "BAD_INPUT");
  if (!["cells", "components", "overlap", "overlap-clean", "bodyaware"].includes(splitMode)) {
    throw new HttpError(400, "bad split_mode", "BAD_INPUT");
  }

  const sheetAbs = await resolveImportFile(
    settings.importRoot || IMPORT_ROOT,
    sheetRel,
    [".png"]
  );
  const dir = path.posix.dirname(baseKey);
  const leaf = path.posix.basename(baseKey);
  const outDir = await ensureImportOutputDirectory(repositoryRoot, baseKey);
  const tempParent = path.resolve(settings.tempRoot || os.tmpdir());
  await fsp.mkdir(tempParent, { recursive: true });
  const tmp = await fsp.mkdtemp(path.join(tempParent, "ft-import-"));
  try {
    const stamp = (leaf + "_" + state).replace(/[^A-Za-z0-9_]/g, "_");
    const jsonOut = path.join(tmp, stamp + ".json");
    const args = [
      settings.processScript || PROCESS_SCRIPT,
      "--sheet", sheetAbs,
      "--alpha-sheet", path.join(tmp, stamp + "_alpha.png"),
      "--out-dir", outDir,
      "--name-prefix", leaf,
      "--state", state,
      "--count", String(count),
      "--cols", String(cols),
      "--rows", String(rows),
      "--split-mode", splitMode,
      "--mode", mode,
      "--preview", path.join(tmp, stamp + "_preview.png"),
      "--validation", path.join(tmp, stamp + "_val.tsv"),
      "--json", jsonOut,
    ];
    if (splitMode === "cells") args.push("--boundary-alpha-limit", "0");
    args.push(...canvasArgs);
    const runner = settings.spawnRunner || spawnAsync;
    const run = await runner(settings.python || PYTHON_CMD, args);
    let result = null;
    try { result = JSON.parse(await fsp.readFile(jsonOut, "utf8")); } catch (err) { result = null; }
    if (run.code === 0 && result) {
      let canvasSidecar = null;
      if (body && body.ext !== undefined) {
        canvasSidecar = await writeCanvasSidecar(
          repositoryRoot,
          baseKey,
          state,
          body.ext,
          body.hide_hp
        );
      }
      return {
        ok: result.all_passed === true,
        base_key: baseKey,
        state,
        dir: dir && dir !== "." ? dir : "",
        result,
        canvas_sidecar: canvasSidecar,
        error: result.all_passed === true ? null : "frame validation did not pass",
      };
    }
    return {
      ok: false,
      code: run.code,
      error: processErrorTail(run) || "import failed (no output)",
      result,
    };
  } finally {
    await fsp.rm(tmp, { recursive: true, force: true });
  }
}

async function runHeroImport(repository, body, options) {
  const settings = options || {};
  const request = validateHeroImportRequest(body);
  const heroes = await listImportHeroes(repository, settings);
  const hero = heroes.find((item) => item.name === request.name);
  if (!hero) throw new HttpError(404, "hero has no discovered sheets or staged frames", "NOT_FOUND");
  const totalStates = hero.sheets.length;
  const reportProgress = typeof settings.onProgress === "function"
    ? settings.onProgress
    : () => {};
  if (hero.sheets.length === 0) {
    return {
      ok: hero.staged,
      name: request.name,
      base_key: request.base_key,
      staged: hero.staged,
      imported: 0,
      results: [],
    };
  }
  const extMap = await readHeroExtMap(
    settings.importRoot || IMPORT_ROOT,
    request.name,
    hero.sheets.map((sheet) => sheet.state)
  );

  const tempParent = path.resolve(settings.tempRoot || os.tmpdir());
  await fsp.mkdir(tempParent, { recursive: true });
  const probeRoot = await fsp.mkdtemp(path.join(tempParent, "ft-hero-scale-"));
  const resultsByState = new Map();
  const probed = new Map();
  try {
    reportProgress({
      phase: "measuring",
      done: 0,
      total: totalStates,
      percent: 0,
      current: "",
    });
    for (let index = 0; index < hero.sheets.length; index += 1) {
      const sheet = hero.sheets[index];
      reportProgress({
        phase: "measuring",
        done: index,
        total: totalStates,
        percent: Math.round(40 * index / totalStates),
        current: sheet.state,
      });
      try {
        const probePayload = {
          sheet: sheet.rel,
          base_key: request.base_key,
          state: sheet.state,
          count: 12,
          rows: 1,
          cols: 12,
          split_mode: "components",
          mode: "standard",
          canvas: request.canvas,
          fixed_canvas: true,
        };
        if (extMap.has(sheet.state)) probePayload.ext = extMap.get(sheet.state);
        const imported = await runImport(probeRoot, probePayload, settings);
        const scale = imported.result ? Number(imported.result.scale) : NaN;
        if (imported.ok !== true || !Number.isFinite(scale) || scale <= 0) {
          resultsByState.set(sheet.state, {
            state: sheet.state,
            rel: sheet.rel,
            ok: false,
            frames: imported.result && Array.isArray(imported.result.frames)
              ? imported.result.frames.length
              : 0,
            error: imported.ok === true
              ? "import did not report a valid scale"
              : (imported.error || "import failed"),
          });
        } else {
          probed.set(sheet.state, { sheet, scale });
        }
      } catch (error) {
        resultsByState.set(sheet.state, {
          state: sheet.state,
          rel: sheet.rel,
          ok: false,
          frames: 0,
          error: error && error.message ? error.message : String(error),
        });
      }
      reportProgress({
        phase: "measuring",
        done: index + 1,
        total: totalStates,
        percent: Math.round(40 * (index + 1) / totalStates),
        current: sheet.state,
      });
    }

    const globalScale = probed.size > 0
      ? Math.min(...Array.from(probed.values(), (item) => item.scale))
      : null;
    reportProgress({
      phase: "importing",
      done: 0,
      total: totalStates,
      percent: 40,
      current: "",
    });
    for (let index = 0; index < hero.sheets.length; index += 1) {
      const sheet = hero.sheets[index];
      reportProgress({
        phase: "importing",
        done: index,
        total: totalStates,
        percent: 40 + Math.round(60 * index / totalStates),
        current: sheet.state,
      });
      if (probed.has(sheet.state)) {
        try {
          const importPayload = {
            sheet: sheet.rel,
            base_key: request.base_key,
            state: sheet.state,
            count: 12,
            rows: 1,
            cols: 12,
            split_mode: "components",
            mode: "standard",
            canvas: request.canvas,
            fixed_canvas: true,
            scale: globalScale,
          };
          if (extMap.has(sheet.state)) importPayload.ext = extMap.get(sheet.state);
          const imported = await runImport(repository.root, importPayload, settings);
          resultsByState.set(sheet.state, {
            state: sheet.state,
            rel: sheet.rel,
            ok: imported.ok === true,
            frames: imported.result && Array.isArray(imported.result.frames)
              ? imported.result.frames.length
              : 0,
            error: imported.ok === true ? null : (imported.error || "import failed"),
          });
        } catch (error) {
          resultsByState.set(sheet.state, {
            state: sheet.state,
            rel: sheet.rel,
            ok: false,
            frames: 0,
            error: error && error.message ? error.message : String(error),
          });
        }
      }
      reportProgress({
        phase: "importing",
        done: index + 1,
        total: totalStates,
        percent: 40 + Math.round(60 * (index + 1) / totalStates),
        current: sheet.state,
      });
    }
  } finally {
    await fsp.rm(probeRoot, { recursive: true, force: true });
  }
  const results = hero.sheets.map((sheet) => resultsByState.get(sheet.state));
  const importedCount = results.filter((item) => item.ok).length;
  return {
    ok: importedCount === results.length,
    name: request.name,
    base_key: request.base_key,
    staged: hero.staged || importedCount > 0,
    imported: importedCount,
    results,
  };
}

async function runVideoImport(repository, body, options) {
  const settings = options || {};
  const request = validateVideoImportRequest(body);
  const reportProgress = typeof settings.onProgress === "function"
    ? settings.onProgress
    : () => {};
  const videoAbs = await resolveImportFile(
    settings.importRoot || IMPORT_ROOT,
    request.video_rel,
    VIDEO_EXTENSIONS
  );
  const outDir = await ensureImportOutputDirectory(repository.root, request.base_key);
  const leaf = basenamePosix(request.base_key);
  const tempParent = path.resolve(settings.tempRoot || os.tmpdir());
  await fsp.mkdir(tempParent, { recursive: true });
  const tmp = await fsp.mkdtemp(path.join(tempParent, "ft-video-import-"));
  try {
    const framesDir = path.join(tmp, "frames");
    const extractJson = path.join(tmp, "extract.json");
    const extractArgs = [
      settings.videoScript || VIDEO_SCRIPT,
      "--video", videoAbs,
      "--out-dir", framesDir,
    ];
    if (request.fps !== null) extractArgs.push("--fps", String(request.fps));
    else extractArgs.push("--step", String(request.step));
    if (request.start > 0) extractArgs.push("--start", String(request.start));
    if (request.end !== null) extractArgs.push("--end", String(request.end));
    extractArgs.push("--max-frames", "500", "--json-out", extractJson);

    const runner = settings.spawnRunner || spawnAsync;
    reportProgress({
      phase: "extracting",
      done: 0,
      total: 2,
      percent: 0,
      current: basenamePosix(request.video_rel),
    });
    const extractRun = await runner(settings.python || PYTHON_CMD, extractArgs);
    let extracted = null;
    try { extracted = JSON.parse(await fsp.readFile(extractJson, "utf8")); } catch (err) { extracted = null; }
    if (extractRun.code !== 0 || !extracted || extracted.ok !== true) {
      const detail = extracted && extracted.error
        ? extracted.error
        : processErrorTail(extractRun);
      throw new HttpError(
        422,
        "视频抽帧失败: " + (detail || "imageio-ffmpeg did not return a result"),
        "VIDEO_EXTRACT_FAILED"
      );
    }
    if (!Number.isInteger(extracted.frames) || extracted.frames <= 0 || extracted.frames > 500) {
      throw new HttpError(422, "视频抽帧没有产生有效帧", "VIDEO_EXTRACT_FAILED");
    }
    const frameDescription = String(extracted.frames) + " 帧 · " + request.state;
    reportProgress({
      phase: "extracting",
      done: 1,
      total: 2,
      percent: 50,
      current: frameDescription,
    });

    const resultJson = path.join(tmp, "normalized.json");
    const slicerArgs = [
      settings.processScript || PROCESS_SCRIPT,
      "--frames-dir", framesDir,
      "--out-dir", outDir,
      "--name-prefix", leaf,
      "--state", request.state,
      "--count", String(extracted.frames),
      "--canvas", request.canvas,
      "--fixed-canvas",
      "--preview", path.join(tmp, "preview.png"),
      "--validation", path.join(tmp, "validation.tsv"),
      "--json", resultJson,
    ];
    reportProgress({
      phase: "normalizing",
      done: 1,
      total: 2,
      percent: 50,
      current: frameDescription,
    });
    const slicerRun = await runner(settings.python || PYTHON_CMD, slicerArgs);
    let result = null;
    try { result = JSON.parse(await fsp.readFile(resultJson, "utf8")); } catch (err) { result = null; }
    reportProgress({
      phase: "normalizing",
      done: 2,
      total: 2,
      percent: 100,
      current: frameDescription,
    });
    if (slicerRun.code !== 0 || !result) {
      return {
        ok: false,
        base_key: request.base_key,
        state: request.state,
        extracted,
        error: processErrorTail(slicerRun) || "frame normalization failed",
      };
    }
    return {
      ok: result.all_passed === true,
      base_key: request.base_key,
      state: request.state,
      extracted,
      result,
      error: result.all_passed === true ? null : "frame validation did not pass",
    };
  } finally {
    await fsp.rm(tmp, { recursive: true, force: true });
  }
}

function processErrorTail(run) {
  return String(run.stderr || run.stdout || "no output")
    .split(/\r?\n/)
    .filter(Boolean)
    .slice(-8)
    .join("\n");
}

function parseManifestResult(output) {
  const match = /manifest regenerated:.*\((\d+)\s+files,\s+version\s+([^)]+)\)\s*$/m
    .exec(String(output || ""));
  if (!match) return null;
  return {
    ok: true,
    files: Number(match[1]),
    version: match[2].trim(),
  };
}

async function regenerateManifest(options) {
  const settings = options || {};
  const python = settings.pythonCmd || PYTHON_CMD;
  const script = path.resolve(settings.manifestScript || MANIFEST_SCRIPT);
  const spawnRunner = settings.spawnRunner || spawnAsync;
  const sleep = settings.sleep || delay;
  let lastError = "manifest regeneration failed";
  for (let attempt = 0; attempt < 2; attempt += 1) {
    let run;
    try {
      run = await spawnRunner(python, [script]);
    } catch (error) {
      run = {
        code: -1,
        stdout: "",
        stderr: error && error.message ? error.message : String(error),
      };
    }
    const parsed = run.code === 0
      ? parseManifestResult(String(run.stdout || "") + "\n" + String(run.stderr || ""))
      : null;
    if (parsed) return parsed;
    lastError = run.code === 0
      ? "manifest 命令成功，但无法解析输出"
      : processErrorTail(run);
    if (attempt === 0) await sleep(2000);
  }
  return { ok: false, error: lastError };
}

async function ensureBundleOutputDirectory(realRoot, relativeDirectory) {
  assertSafeRelative(relativeDirectory, true);
  let cursor = realRoot;
  if (!relativeDirectory) return cursor;
  for (const segment of relativeDirectory.split("/")) {
    cursor = path.join(cursor, segment);
    let stat = await lstatOrNull(cursor);
    if (!stat) {
      await fsp.mkdir(cursor);
      stat = await fsp.lstat(cursor);
    }
    if (stat.isSymbolicLink() || !stat.isDirectory()) {
      throw new HttpError(
        422,
        "bundle output parent must be a normal directory",
        "INVALID_OUTPUT"
      );
    }
  }
  const resolved = await fsp.realpath(cursor);
  if (!isInside(resolved, realRoot)) {
    throw new HttpError(400, "bundle output escapes game art root", "BAD_PATH");
  }
  return resolved;
}

async function runBundleExport(repositoryRoot, body, options) {
  const request = validateBundleExportRequest(body);
  const settings = options || {};
  const configuredSourceRoot = path.resolve(repositoryRoot);
  const sourceRootStat = await fsp.lstat(configuredSourceRoot);
  if (!sourceRootStat.isDirectory() || sourceRootStat.isSymbolicLink()) {
    throw new HttpError(422, "art root must be a normal directory", "INVALID_ART_ROOT");
  }
  const realSourceRoot = await fsp.realpath(configuredSourceRoot);
  const directory = dirnamePosix(request.base_key);
  const leaf = basenamePosix(request.base_key);
  const sourceDirectory = directory
    ? await resolveReadTarget(realSourceRoot, directory, "directory")
    : { path: realSourceRoot };

  const animRelative = animationJsonPath(request.base_key);
  const animCandidate = safeResolve(realSourceRoot, animRelative, false);
  const animStat = await lstatOrNull(animCandidate);
  if (!animStat) {
    throw new HttpError(
      409,
      "未找到 anim.json，请先保存动画",
      "ANIMATION_NOT_SAVED",
      { base_key: request.base_key }
    );
  }
  const animTarget = await resolveReadTarget(realSourceRoot, animRelative, "file");

  const sidecars = [];
  const prefix = leaf + ".";
  const suffix = ".fxmix.json";
  const entries = await fsp.readdir(sourceDirectory.path, { withFileTypes: true });
  for (const entry of entries.sort((left, right) => left.name.localeCompare(right.name))) {
    if (!entry.name.startsWith(prefix) || !entry.name.endsWith(suffix)) continue;
    const state = entry.name.slice(prefix.length, -suffix.length);
    if (!Model.isSafeState(state)) continue;
    const relative = joinPosix(directory, entry.name);
    const target = await resolveReadTarget(realSourceRoot, relative, "file");
    sidecars.push(target.path);
  }

  const configuredGameRoot = path.resolve(settings.gameArtRoot || GAME_ART_ROOT);
  const gameRootStat = await fsp.lstat(configuredGameRoot);
  if (!gameRootStat.isDirectory() || gameRootStat.isSymbolicLink()) {
    throw new HttpError(
      422,
      "game art root must be a normal directory",
      "INVALID_GAME_ART_ROOT"
    );
  }
  const realGameRoot = await fsp.realpath(configuredGameRoot);
  await ensureBundleOutputDirectory(realGameRoot, directory);
  const outputRelative = request.base_key + ".hdanim";
  const outputPath = safeResolve(realGameRoot, outputRelative, false);
  const existingOutput = await lstatOrNull(outputPath);
  if (existingOutput && (existingOutput.isSymbolicLink() || !existingOutput.isFile())) {
    throw new HttpError(
      422,
      "bundle output must be a regular file",
      "INVALID_OUTPUT"
    );
  }

  const tempRoot = path.resolve(settings.tempRoot || os.tmpdir());
  const tempDir = await fsp.mkdtemp(path.join(tempRoot, "ft-bundle-"));
  const reportPath = path.join(tempDir, "result.json");
  const script = path.resolve(settings.bundleScript || BUNDLE_SCRIPT);
  const python = settings.pythonCmd || PYTHON_CMD;
  const spawnRunner = settings.spawnRunner || spawnAsync;
  try {
    const args = [
      script,
      "pack",
      "--src-dir", sourceDirectory.path,
      "--base-key", request.base_key,
      "--anim-json", animTarget.path,
    ];
    sidecars.forEach((sidecar) => args.push("--fxmix", sidecar));
    args.push(
      "--out", outputPath,
      "--json-out", reportPath
    );
    const run = await spawnRunner(python, args);
    let report = null;
    try {
      report = JSON.parse(await fsp.readFile(reportPath, "utf8"));
    } catch (error) {
      report = null;
    }
    if (run.code !== 0 || !report || report.all_ok !== true) {
      const reason = report && report.error
        ? String(report.error)
        : processErrorTail(run);
      throw new HttpError(
        422,
        "动画包导出失败：" + reason,
        "BUNDLE_EXPORT_FAILED"
      );
    }

    const outputStat = await lstatOrNull(outputPath);
    if (!outputStat || outputStat.isSymbolicLink() || !outputStat.isFile()) {
      throw new HttpError(
        422,
        "打包器未产出普通 .hdanim 文件",
        "BUNDLE_EXPORT_FAILED"
      );
    }
    const realOutput = await fsp.realpath(outputPath);
    if (!isInside(realOutput, realGameRoot)) {
      throw new HttpError(400, "bundle output escapes game art root", "BAD_PATH");
    }
    if (!Number.isInteger(report.bytes) || report.bytes !== outputStat.size) {
      throw new HttpError(
        422,
        "打包报告字节数与产物不一致",
        "BUNDLE_EXPORT_FAILED"
      );
    }
    const manifest = await regenerateManifest({
      manifestScript: settings.manifestScript || MANIFEST_SCRIPT,
      pythonCmd: python,
      spawnRunner,
      sleep: settings.sleep,
    });
    return {
      ok: true,
      output: outputRelative,
      frames_total: report.frames_total,
      frames_unique: report.frames_unique,
      atlases: report.atlases,
      bytes: outputStat.size,
      states: report.states,
      all_ok: true,
      manifest,
    };
  } finally {
    await fsp.rm(tempDir, { recursive: true, force: true });
  }
}

async function runFxBundleExport(repositoryRoot, body, options) {
  const request = validateFxExportRequest(body);
  const settings = options || {};
  const configuredSourceRoot = path.resolve(repositoryRoot);
  const sourceRootStat = await fsp.lstat(configuredSourceRoot);
  if (!sourceRootStat.isDirectory() || sourceRootStat.isSymbolicLink()) {
    throw new HttpError(422, "art root must be a normal directory", "INVALID_ART_ROOT");
  }
  const realSourceRoot = await fsp.realpath(configuredSourceRoot);
  const directory = dirnamePosix(request.base_key);
  const leaf = basenamePosix(request.base_key);
  const sourceDirectory = directory
    ? await resolveReadTarget(realSourceRoot, directory, "directory")
    : { path: realSourceRoot };
  const animRelative = animationJsonPath(request.base_key);
  const animCandidate = safeResolve(realSourceRoot, animRelative, false);
  if (!(await lstatOrNull(animCandidate))) {
    throw new HttpError(
      409,
      "未找到 anim.json，请先保存动画",
      "ANIMATION_NOT_SAVED",
      { base_key: request.base_key }
    );
  }
  const animTarget = await resolveReadTarget(realSourceRoot, animRelative, "file");
  const sidecars = [];
  const prefix = leaf + ".";
  const suffix = ".fxmix.json";
  const entries = await fsp.readdir(sourceDirectory.path, { withFileTypes: true });
  for (const entry of entries.sort((left, right) => left.name.localeCompare(right.name))) {
    if (!entry.name.startsWith(prefix) || !entry.name.endsWith(suffix)) continue;
    const state = entry.name.slice(prefix.length, -suffix.length);
    if (!Model.isSafeState(state)) continue;
    const target = await resolveReadTarget(
      realSourceRoot,
      joinPosix(directory, entry.name),
      "file"
    );
    sidecars.push(target.path);
  }

  const configuredGameRoot = path.resolve(settings.gameArtRoot || GAME_ART_ROOT);
  const gameRootStat = await fsp.lstat(configuredGameRoot);
  if (!gameRootStat.isDirectory() || gameRootStat.isSymbolicLink()) {
    throw new HttpError(422, "game art root must be a normal directory", "INVALID_GAME_ART_ROOT");
  }
  const realGameRoot = await fsp.realpath(configuredGameRoot);
  await ensureBundleOutputDirectory(realGameRoot, "vfx");
  const outputRelative = request.out_base_key + ".hdanim";
  const outputPath = safeResolve(realGameRoot, outputRelative, false);
  const existingOutput = await lstatOrNull(outputPath);
  if (existingOutput && (existingOutput.isSymbolicLink() || !existingOutput.isFile())) {
    throw new HttpError(422, "fx bundle output must be a regular file", "INVALID_OUTPUT");
  }

  const tempRoot = path.resolve(settings.tempRoot || os.tmpdir());
  const tempDir = await fsp.mkdtemp(path.join(tempRoot, "ft-export-fx-"));
  const reportPath = path.join(tempDir, "result.json");
  const verifyPath = path.join(tempDir, "verify.json");
  const script = path.resolve(settings.bundleScript || BUNDLE_SCRIPT);
  const python = settings.pythonCmd || PYTHON_CMD;
  const spawnRunner = settings.spawnRunner || spawnAsync;
  try {
    const args = [
      script,
      "--export-fx",
      "--src-dir", sourceDirectory.path,
      "--base-key", request.base_key,
      "--anim-json", animTarget.path,
      "--tag", request.tag,
      "--out-base-key", request.out_base_key,
    ];
    sidecars.forEach((sidecar) => args.push("--fxmix", sidecar));
    args.push("--out", outputPath, "--json-out", reportPath);
    const run = await spawnRunner(python, args);
    let report = null;
    try {
      report = JSON.parse(await fsp.readFile(reportPath, "utf8"));
    } catch (error) {
      report = null;
    }
    if (run.code !== 0 || !report || report.all_ok !== true) {
      throw new HttpError(
        422,
        "独立特效包导出失败：" + (report && report.error ? report.error : processErrorTail(run)),
        "FX_EXPORT_FAILED"
      );
    }
    const verifyRun = await spawnRunner(python, [
      script,
      "verify",
      "--bundle", outputPath,
      "--json-out", verifyPath,
    ]);
    let verify = null;
    try {
      verify = JSON.parse(await fsp.readFile(verifyPath, "utf8"));
    } catch (error) {
      verify = null;
    }
    if (verifyRun.code !== 0 || !verify || verify.all_ok !== true) {
      throw new HttpError(
        422,
        "独立特效包往返校验失败：" + processErrorTail(verifyRun),
        "FX_EXPORT_FAILED"
      );
    }
    const outputStat = await lstatOrNull(outputPath);
    if (!outputStat || outputStat.isSymbolicLink() || !outputStat.isFile()) {
      throw new HttpError(422, "打包器未产出普通 .hdanim 文件", "FX_EXPORT_FAILED");
    }
    const manifest = await regenerateManifest({
      manifestScript: settings.manifestScript || MANIFEST_SCRIPT,
      pythonCmd: python,
      spawnRunner,
      sleep: settings.sleep,
    });
    return {
      ok: true,
      output: outputRelative,
      tag: request.tag,
      frames_total: report.frames_total,
      frames_unique: report.frames_unique,
      atlases: report.atlases,
      bytes: outputStat.size,
      states: report.states,
      all_ok: true,
      manifest,
    };
  } finally {
    await fsp.rm(tempDir, { recursive: true, force: true });
  }
}

async function runFxMixBake(repository, body) {
  const request = validateBakeRequest(body);
  let mix;
  if (request.use_saved) {
    mix = (await repository.loadFxMix(request.base_key, request.state)).mix;
  } else {
    mix = request.mix;
  }
  const plan = await repository.expandFxMix(mix, request.base_key, request.state);
  const leaf = basenamePosix(request.base_key);
  const firstBase = plan.frames[0] && plan.frames[0].base;
  if (!firstBase || !isInside(firstBase, repository.root)) {
    throw new HttpError(422, "fx mix plan has no valid base frames", "INVALID_FXMIX");
  }
  const outDir = path.dirname(firstBase);
  if (!isInside(outDir, repository.root)) {
    throw new HttpError(400, "fx mix output escapes art root", "BAD_PATH");
  }

  const tempDir = await fsp.mkdtemp(path.join(os.tmpdir(), "ft-fxmix-"));
  const planPath = path.join(tempDir, "plan.json");
  const resultPath = path.join(tempDir, "result.json");
  try {
    await fsp.writeFile(planPath, JSON.stringify(plan), "utf8");
    const args = [
      FX_MIX_SCRIPT,
      "--plan", planPath,
      "--out-dir", outDir,
      "--name-prefix", leaf,
      "--state", request.out_state,
      "--json-out", resultPath,
    ];
    const run = await spawnAsync(PYTHON_CMD, args);
    let result = null;
    try {
      result = JSON.parse(await fsp.readFile(resultPath, "utf8"));
    } catch (error) {
      result = null;
    }
    if (run.code !== 0 || !result || result.all_ok !== true) {
      throw new HttpError(
        422,
        "fx mix bake failed: " + processErrorTail(run),
        "BAKE_FAILED"
      );
    }
    const clipped = result.frames.reduce(
      (sum, frame) => sum + (Number.isInteger(frame.clipped_px) ? frame.clipped_px : 0),
      0
    );
    return {
      ok: true,
      frames: result.frames,
      clipped,
      all_ok: true,
      img_map: result.img_map || [],
      out_state: request.out_state,
    };
  } finally {
    await fsp.rm(tempDir, { recursive: true, force: true });
  }
}

async function runFrameResize(repository, body) {
  const request = validateResizeRequest(body);
  const frames = await repository.stateFrames(request.base_key, request.state);
  const args = [
    RESIZE_SCRIPT,
    "--frames",
    ...frames.map((frame) => frame.path),
    "--canvas", request.canvas,
  ];
  if (request.content_scale !== null) {
    args.push("--content-scale", String(request.content_scale));
  } else {
    args.push("--content-height", String(request.content_height));
  }
  if (request.resample) args.push("--resample", request.resample);

  const run = await spawnAsync(PYTHON_CMD, args);
  let result = null;
  const lines = String(run.stdout || "").split(/\r?\n/).filter(Boolean);
  for (let index = lines.length - 1; index >= 0 && result === null; index -= 1) {
    try {
      result = JSON.parse(lines[index]);
    } catch (error) {
      result = null;
    }
  }
  if (run.code !== 0 || !result || result.ok !== true) {
    throw new HttpError(
      422,
      "frame resize failed: " + processErrorTail(run),
      "RESIZE_FAILED"
    );
  }
  return result;
}

function createHttpServer(repository, config) {
  const cfg = Object.assign({}, CONFIG, config || {});
  const importOptions = {
    importRoot: cfg.importRoot || IMPORT_ROOT,
    processScript: cfg.processScript || PROCESS_SCRIPT,
    videoScript: cfg.videoScript || VIDEO_SCRIPT,
    python: cfg.python || PYTHON_CMD,
    spawnRunner: cfg.spawnRunner,
    tempRoot: cfg.tempRoot,
  };
  const importJobs = cfg.importJobStore || createImportJobStore();
  return http.createServer(async (req, res) => {
    try {
      assertSameOrigin(req);
      const requestUrl = new URL(req.url, "http://" + req.headers.host);
      const pathname = requestUrl.pathname;
      const method = req.method || "GET";

      if ((method === "GET" || method === "HEAD") && STATIC_FILES[pathname]) {
        const asset = STATIC_FILES[pathname];
        const body = await fsp.readFile(asset.path);
        res.setHeader("Cache-Control", "no-cache");
        send(res, 200, body, asset.type, method);
        return;
      }
      if (method === "GET" && pathname === "/api/config") {
        sendJson(res, 200, {
          stateWords: repository.config.stateWords,
          defaultDur: repository.config.defaultDur,
          loopRules: repository.config.loopRules,
          artRoot: "Product/ArtResource/staging",
          formatVersion: 1,
        }, method);
        return;
      }
      if (method === "GET" && pathname === "/api/scan") {
        sendJson(res, 200, await repository.scan(requestUrl.searchParams.get("path") || ""), method);
        return;
      }
      if (method === "GET" && pathname === "/api/frame-library") {
        sendJson(res, 200, await repository.frameLibrary(), method);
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
      if (method === "PUT" && pathname === "/api/animation") {
        const body = await readJsonBody(req, cfg.bodyLimitBytes);
        sendJson(res, 200, await repository.save(body), method);
        return;
      }
      if (method === "POST" && pathname === "/api/bundle/export") {
        const body = await readJsonBody(req, cfg.bodyLimitBytes);
        sendJson(res, 200, await runBundleExport(repository.root, body), method);
        return;
      }
      if (method === "GET" && pathname === "/api/fxmix") {
        sendJson(
          res,
          200,
          await repository.loadFxMix(
            requestUrl.searchParams.get("base_key") || "",
            requestUrl.searchParams.get("state") || ""
          ),
          method
        );
        return;
      }
      if (method === "PUT" && pathname === "/api/fxmix") {
        const body = await readJsonBody(req, cfg.bodyLimitBytes);
        sendJson(res, 200, await repository.saveFxMix(body), method);
        return;
      }
      if (method === "GET" && pathname === "/api/canvas") {
        sendJson(
          res,
          200,
          await repository.loadCanvas(
            requestUrl.searchParams.get("base_key") || "",
            requestUrl.searchParams.get("state") || ""
          ),
          method
        );
        return;
      }
      if (method === "PUT" && pathname === "/api/canvas") {
        const body = await readJsonBody(req, cfg.bodyLimitBytes);
        sendJson(res, 200, await repository.saveCanvas(body), method);
        return;
      }
      if (method === "POST" && pathname === "/api/fxmix/bake") {
        const body = await readJsonBody(req, cfg.bodyLimitBytes);
        sendJson(res, 200, await runFxMixBake(repository, body), method);
        return;
      }
      if (method === "POST" && pathname === "/api/fxmix/export-fx") {
        const body = await readJsonBody(req, cfg.bodyLimitBytes);
        sendJson(res, 200, await runFxBundleExport(repository.root, body, cfg), method);
        return;
      }
      if (method === "POST" && pathname === "/api/frames/resize") {
        const body = await readJsonBody(req, cfg.bodyLimitBytes);
        sendJson(res, 200, await runFrameResize(repository, body), method);
        return;
      }
      if (method === "GET" && pathname === "/api/image") {
        const image = await repository.image(requestUrl.searchParams.get("path") || "");
        const bytes = await fsp.readFile(image.path);
        send(res, 200, bytes, "image/png", method);
        return;
      }
      if (method === "GET" && pathname === "/api/import/sheets") {
        sendJson(res, 200, await listImportSources(importOptions), method);
        return;
      }
      if (method === "GET" && pathname === "/api/import/heroes") {
        sendJson(res, 200, await listImportHeroes(repository, importOptions), method);
        return;
      }
      if (method === "GET" && pathname === "/api/import/image") {
        const abs = await resolveImportFile(
          importOptions.importRoot,
          requestUrl.searchParams.get("path") || "",
          [".png"]
        );
        const bytes = await fsp.readFile(abs);
        send(res, 200, bytes, "image/png", method);
        return;
      }
      if (method === "GET" && pathname === "/api/import/job") {
        const id = requestUrl.searchParams.get("id") || "";
        if (!id) throw new HttpError(400, "job id is required", "BAD_INPUT");
        const job = importJobs.get(id);
        if (!job) throw new HttpError(404, "import job not found", "NOT_FOUND");
        sendJson(res, 200, job, method);
        return;
      }
      if (method === "POST" && pathname === "/api/import/run") {
        const body = await readJsonBody(req, cfg.bodyLimitBytes);
        sendJson(res, 200, await runImport(repository.root, body, importOptions), method);
        return;
      }
      if (method === "POST" && pathname === "/api/import/hero") {
        const body = await readJsonBody(req, cfg.bodyLimitBytes);
        validateHeroImportRequest(body);
        const jobId = importJobs.start("hero", (onProgress) => runHeroImport(
          repository,
          body,
          Object.assign({}, importOptions, { onProgress })
        ));
        sendJson(res, 200, { job_id: jobId }, method);
        return;
      }
      if (method === "POST" && pathname === "/api/import/video") {
        const body = await readJsonBody(req, cfg.bodyLimitBytes);
        validateVideoImportRequest(body);
        const jobId = importJobs.start("video", (onProgress) => runVideoImport(
          repository,
          body,
          Object.assign({}, importOptions, { onProgress })
        ));
        sendJson(res, 200, { job_id: jobId }, method);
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
  IMPORT_ROOT,
  VIDEO_SCRIPT,
  MANIFEST_SCRIPT,
  HttpError,
  isInside,
  safeResolve,
  fxMixJsonPath,
  canvasJsonPath,
  validateExt,
  validateCanvasShape,
  validateLegacyFxMixShape,
  validateFxMixShape,
  migrateFxMixV1,
  parseCanvasSpec,
  importCanvasArgs,
  validateHeroImportRequest,
  validateVideoImportRequest,
  validateBakeRequest,
  validateResizeRequest,
  validateBundleExportRequest,
  validateFxExportRequest,
  resolveDerivedArtRoot,
  createRepository,
  createHttpServer,
  createImportJobStore,
  parseImportSheet,
  listImportSources,
  listImportHeroes,
  resolveImportFile,
  runImport,
  runHeroImport,
  runVideoImport,
  writeCanvasSidecar,
  readHeroExtMap,
  parseManifestResult,
  regenerateManifest,
  runBundleExport,
  runFxBundleExport,
});
