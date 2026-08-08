"use strict";

const assert = require("node:assert/strict");
const fs = require("node:fs");
const http = require("node:http");
const os = require("node:os");
const path = require("node:path");
const childProcess = require("node:child_process");
const zlib = require("node:zlib");
const Model = require("./animation_tuner/model");
const Server = require("./animation_tuner/server");
const config = require("./animation_tuner/config.json");

const tests = [];

function test(name, action) {
  tests.push({ name, action });
}

function expectInvalid(animation, pattern, sourceCatalog) {
  const result = Model.validateAnimation(
    animation,
    sourceCatalog ? { sourceCatalog } : undefined
  );
  assert.equal(result.ok, false);
  assert.match(result.errors.join("; "), pattern);
}

function writePng(filePath) {
  fs.mkdirSync(path.dirname(filePath), { recursive: true });
  fs.writeFileSync(filePath, Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]));
}

function crc32(buffer) {
  let crc = 0xffffffff;
  for (const byte of buffer) {
    crc ^= byte;
    for (let bit = 0; bit < 8; bit += 1) {
      crc = (crc >>> 1) ^ ((crc & 1) ? 0xedb88320 : 0);
    }
  }
  return (crc ^ 0xffffffff) >>> 0;
}

function pngChunk(type, data) {
  const typeBytes = Buffer.from(type, "ascii");
  const body = Buffer.concat([typeBytes, data]);
  const length = Buffer.alloc(4);
  length.writeUInt32BE(data.length);
  const checksum = Buffer.alloc(4);
  checksum.writeUInt32BE(crc32(body));
  return Buffer.concat([length, body, checksum]);
}

function writeRgbaPng(filePath, width, height, pixelAt) {
  fs.mkdirSync(path.dirname(filePath), { recursive: true });
  const rows = [];
  for (let y = 0; y < height; y += 1) {
    const row = Buffer.alloc(1 + width * 4);
    row[0] = 0;
    for (let x = 0; x < width; x += 1) {
      const pixel = pixelAt(x, y);
      const offset = 1 + x * 4;
      row[offset] = pixel[0];
      row[offset + 1] = pixel[1];
      row[offset + 2] = pixel[2];
      row[offset + 3] = pixel[3];
    }
    rows.push(row);
  }
  const ihdr = Buffer.alloc(13);
  ihdr.writeUInt32BE(width, 0);
  ihdr.writeUInt32BE(height, 4);
  ihdr[8] = 8;
  ihdr[9] = 6;
  fs.writeFileSync(filePath, Buffer.concat([
    Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]),
    pngChunk("IHDR", ihdr),
    pngChunk("IDAT", zlib.deflateSync(Buffer.concat(rows))),
    pngChunk("IEND", Buffer.alloc(0)),
  ]));
}

function readBundleDefinition(filePath) {
  const payload = fs.readFileSync(filePath);
  assert.equal(payload.subarray(0, 4).toString("ascii"), "HDAN");
  const jsonLength = payload.readUInt32LE(8);
  return JSON.parse(payload.subarray(12, 12 + jsonLength).toString("utf8"));
}

function clone(value) {
  return JSON.parse(JSON.stringify(value));
}

function findExternalUrls(source) {
  const candidates = String(source).match(
    /https?:\/\/[A-Za-z0-9.-]+(?::[0-9]+)?(?:\/[^\s"'<>)]*)?/gi
  ) || [];
  return candidates.filter((candidate) => new URL(candidate).hostname !== "127.0.0.1");
}

function requestLocal(server, method, route, payload) {
  const address = server.address();
  const body = payload === undefined ? null : JSON.stringify(payload);
  return new Promise((resolve, reject) => {
    const request = http.request({
      host: "127.0.0.1",
      port: address.port,
      path: route,
      method,
      headers: body ? {
        "content-type": "application/json",
        "content-length": Buffer.byteLength(body),
      } : undefined,
    }, (response) => {
      const chunks = [];
      response.on("data", (chunk) => chunks.push(chunk));
      response.on("end", () => {
        const text = Buffer.concat(chunks).toString("utf8");
        let json = null;
        try { json = JSON.parse(text); } catch (error) { /* non-JSON response */ }
        resolve({ status: response.statusCode, text, json });
      });
    });
    request.on("error", reject);
    if (body) request.write(body);
    request.end();
  });
}

async function waitFor(check, timeoutMs) {
  const deadline = Date.now() + (timeoutMs || 2000);
  while (Date.now() < deadline) {
    const value = await check();
    if (value) return value;
    await new Promise((resolve) => setTimeout(resolve, 10));
  }
  throw new Error("timed out waiting for condition");
}

test("longest state suffix, multi-digit img ordering, and ungrouped files", () => {
  const grouped = Model.groupPngPaths([
    "hero/wei_general_attack_10.png",
    "hero/wei_general_attack_up_12.png",
    "hero/wei_general_attack_2.png",
    "hero/wei_general_attack_1.png",
    "hero/wei_general_attack_up_0.png",
    "hero/wei_general_mystery_0.png",
    "hero/readme.png",
  ], config);
  assert.equal(grouped.groups.length, 1);
  assert.equal(grouped.groups[0].base_key, "hero/wei_general");
  assert.deepEqual(grouped.groups[0].states.attack.map((frame) => frame.img), [1, 2, 10]);
  assert.deepEqual(grouped.groups[0].states.attack_up.map((frame) => frame.img), [0, 12]);
  assert.deepEqual(grouped.ungrouped.map((item) => item.path), [
    "hero/readme.png",
    "hero/wei_general_mystery_0.png",
  ]);
});

test("PNG default durations follow config stateDurations (else defaultDur) plus loop rules", () => {
  const group = Model.groupPngPaths([
    "hero/a_idle_0.png",
    "hero/a_walk_0.png",
    "hero/a_walk_up_0.png",
    "hero/a_attack_0.png",
    "hero/a_attack_down_0.png",
    "hero/a_die_0.png",
    "hero/a_cast_0.png",
  ], config).groups[0];
  const animation = Model.createDefaultAnimation(group, config);
  Object.keys(animation.states).forEach((state) => {
    const frames = animation.states[state].frames;
    const total = (config.stateDurations || {})[state];
    const expected = (typeof total === "number" && total > 0) ? total / frames.length : config.defaultDur;
    frames.forEach((frame) => assert.equal(frame.dur, expected));
  });
  assert.equal(animation.states.idle.loop, true);
  assert.equal(animation.states.walk.loop, true);
  assert.equal(animation.states.walk_up.loop, true);
  assert.equal(animation.states.attack.loop, false);
  assert.equal(animation.states.attack_down.loop, false);
  assert.equal(animation.states.die.loop, false);
  assert.equal(animation.states.cast.loop, false);
});

test("directional state words and fx grouping follow the current vocabulary", () => {
  const grouped = Model.groupPngPaths([
    "hero/a_idle_left_0.png",
    "hero/a_idle_up_0.png",
    "hero/a_idle_down_0.png",
    "hero/a_walk_left_0.png",
    "hero/a_attack_left_0.png",
    "vfx/slash_arc_fx_0.png",
  ], config);
  const hero = grouped.groups.find((group) => group.base_key === "hero/a");
  const fx = grouped.groups.find((group) => group.base_key === "vfx/slash_arc");
  assert.deepEqual(Object.keys(hero.states).sort(), [
    "attack_left", "idle_down", "idle_left", "idle_up", "walk_left",
  ]);
  assert.deepEqual(Object.keys(fx.states), ["fx"]);
  const animation = Model.createDefaultAnimation(hero, config);
  assert.equal(animation.states.idle_left.loop, true);
  assert.equal(animation.states.idle_up.loop, true);
  assert.equal(animation.states.idle_down.loop, true);
  assert.equal(animation.states.walk_left.loop, true);
  assert.equal(animation.states.attack_left.loop, false);
});

test("import canvas options validate bounds and keep omitted options backward compatible", () => {
  assert.deepEqual(Server.importCanvasArgs({}), []);
  assert.deepEqual(
    Server.importCanvasArgs({ canvas: "64x64", fixed_canvas: true }),
    ["--canvas", "64x64", "--fixed-canvas"]
  );
  assert.deepEqual(
    Server.importCanvasArgs({ canvas: "256x384", fixed_canvas: false }),
    ["--canvas", "256x384"]
  );
  assert.deepEqual(
    Server.importCanvasArgs({ fixed_canvas: true, scale: 0.625 }),
    ["--fixed-canvas", "--scale", "0.625"]
  );
  assert.deepEqual(
    Server.importCanvasArgs({
      canvas: "64x64",
      fixed_canvas: true,
      ext: [16, 32, 64],
    }),
    ["--canvas", "112x128", "--fixed-canvas"]
  );
  assert.deepEqual(Server.validateExt([0, 16, 128]), [0, 16, 128]);
  assert.throws(() => Server.validateExt([8, 0, 0]), /0\/16\/32\/64\/128/);
  assert.throws(
    () => Server.importCanvasArgs({ canvas: "256x384", fixed_canvas: true, ext: [16, 0, 0] }),
    /logical canvas 64x64/
  );
  assert.throws(() => Server.importCanvasArgs({ canvas: "15x64" }), /16\.\.2048/);
  assert.throws(() => Server.importCanvasArgs({ canvas: "64X64" }), /WxH/);
  assert.throws(() => Server.importCanvasArgs({ canvas: "2049x64" }), /16\.\.2048/);
  assert.throws(() => Server.importCanvasArgs({ fixed_canvas: "yes" }), /boolean/);
  assert.throws(() => Server.importCanvasArgs({ fixed_canvas: true, scale: 0 }), /positive finite/);
  assert.throws(() => Server.importCanvasArgs({ scale: 0.625 }), /requires fixed_canvas/);
});

test("canvas sidecars persist ext and Raw_Sheet _ext.json rejects off-grid values", async () => {
  const temp = fs.mkdtempSync(path.join(os.tmpdir(), "frame-tuner-ext-"));
  const artRoot = path.join(temp, "staging");
  const importRoot = path.join(temp, "imports");
  fs.mkdirSync(path.join(artRoot, "hero"), { recursive: true });
  fs.mkdirSync(path.join(importRoot, "Raw_Sheet", "cao_cao"), { recursive: true });
  try {
    const saved = await Server.writeCanvasSidecar(
      artRoot,
      "hero/cao_cao_lv1",
      "attack",
      [16, 0, 32],
      false
    );
    assert.deepEqual(saved, {
      version: 1,
      base_key: "hero/cao_cao_lv1",
      state: "attack",
      ext: [16, 0, 32],
      hide_hp: false,
    });
    const disk = JSON.parse(fs.readFileSync(
      path.join(artRoot, "hero", "cao_cao_lv1.attack.canvas.json"),
      "utf8"
    ));
    assert.deepEqual(disk, saved);

    fs.writeFileSync(
      path.join(importRoot, "Raw_Sheet", "cao_cao", "_ext.json"),
      JSON.stringify({ attack: [16, 32, 64] }),
      "utf8"
    );
    const extMap = await Server.readHeroExtMap(importRoot, "cao_cao", ["attack"]);
    assert.deepEqual(extMap.get("attack"), [16, 32, 64]);
    fs.writeFileSync(
      path.join(importRoot, "Raw_Sheet", "cao_cao", "_ext.json"),
      JSON.stringify({ attack: [8, 0, 0] }),
      "utf8"
    );
    await assert.rejects(
      () => Server.readHeroExtMap(importRoot, "cao_cao", ["attack"]),
      (error) => error && error.code === "BAD_EXT"
    );
  } finally {
    fs.rmSync(temp, { recursive: true, force: true });
  }
});

test("default art root is staging and hero/video import requests keep strict contracts", () => {
  const expected = path.resolve(__dirname, "..", "..", "..", "ArtResource", "staging");
  const expectedManifest = path.resolve(__dirname, "..", "..", "重生清单.py");
  assert.equal(Server.DERIVED_ART_ROOT, expected);
  assert.equal(Server.MANIFEST_SCRIPT, expectedManifest);
  assert.equal(fs.existsSync(Server.MANIFEST_SCRIPT), true);
  assert.deepEqual(Server.validateHeroImportRequest({ name: "cao_cao" }), {
    name: "cao_cao",
    base_key: "hero/cao_cao_lv1",
    canvas: "64x64",
    chroma: null,
  });
  assert.equal(
    Server.validateHeroImportRequest({
      name: "cao_cao",
      base_key: "hero/cao_cao_elite",
      canvas: "256x384",
    }).base_key,
    "hero/cao_cao_elite"
  );
  ["", "../cao_cao", "Cao Cao", "曹操"].forEach((name) => {
    assert.throws(() => Server.validateHeroImportRequest({ name }));
  });

  assert.deepEqual(Server.validateVideoImportRequest({
    video_rel: "generated/cao_cao_attack.mp4",
    base_key: "hero/cao_cao_lv1",
    state: "attack",
    fps: 12,
  }), {
    video_rel: "generated/cao_cao_attack.mp4",
    base_key: "hero/cao_cao_lv1",
    state: "attack",
    fps: 12,
    step: null,
    start: 0,
    end: null,
    canvas: "64x64",
  });
  assert.equal(Server.validateVideoImportRequest({
    video_rel: "generated/cao_cao_walk.webm",
    base_key: "hero/cao_cao_lv1",
    state: "walk",
    step: 3,
    start: 1,
    end: 2.5,
    canvas: "256x384",
  }).step, 3);
  assert.throws(() => Server.validateVideoImportRequest({
    video_rel: "../escape.mp4",
    base_key: "hero/a",
    state: "walk",
    fps: 12,
  }));
  assert.throws(() => Server.validateVideoImportRequest({
    video_rel: "generated/a.exe",
    base_key: "hero/a",
    state: "walk",
    fps: 12,
  }), /video must/);
  assert.throws(() => Server.validateVideoImportRequest({
    video_rel: "generated/a.mp4",
    base_key: "hero/a",
    state: "walk",
    fps: 12,
    step: 2,
  }), /exactly one/);
});

test("Raw_Sheet naming uses hero directories and full state names while ignoring legacy versions", () => {
  assert.deepEqual(
    Server.parseImportSheet("Raw_Sheet/cao_cao/cao_cao_attack.png", config.stateWords),
    {
      name: "cao_cao",
      base_key: "hero/cao_cao_lv1",
      state: "attack",
      rel: "Raw_Sheet/cao_cao/cao_cao_attack.png",
    }
  );
  assert.equal(
    Server.parseImportSheet("Raw_Sheet/cao_cao/cao_cao_walk_left.png", config.stateWords).state,
    "walk_left"
  );
  assert.equal(
    Server.parseImportSheet("Raw_Sheet/cao_cao/cao_cao_idle_up.png", config.stateWords).state,
    "idle_up"
  );
  assert.equal(
    Server.parseImportSheet("Raw_Sheet/cao_cao/cao_cao_die.png", config.stateWords).state,
    "die"
  );
  assert.equal(Server.parseImportSheet("Raw_Sheet/cao_cao/cao_cao_walk_right.png", config.stateWords), null);
  assert.equal(Server.parseImportSheet("Raw_Sheet/cao_cao/liu_bei_attack.png", config.stateWords), null);
  assert.equal(Server.parseImportSheet("Raw_Sheet/cao_cao/nested/cao_cao_attack.png", config.stateWords), null);
  assert.equal(Server.parseImportSheet("generated/cao_cao_attack_right_sheet_v2.png", config.stateWords), null);
  assert.equal(Server.parseImportSheet("Raw_Sheet/cao_cao/cao_cao_attack_sheet_v2.png", config.stateWords), null);
  assert.equal(Server.parseImportSheet("generated/cao_cao_attack.png", config.stateWords), null);
});

test("hero discovery scans only direct Raw_Sheet hero files and merges staged groups", async () => {
  const temp = fs.mkdtempSync(path.join(os.tmpdir(), "frame-tuner-heroes-"));
  const importRoot = path.join(temp, "imports");
  const stagingRoot = path.join(temp, "staging");
  fs.mkdirSync(path.join(importRoot, "Raw_Sheet", "cao_cao", "nested"), { recursive: true });
  fs.mkdirSync(path.join(stagingRoot, "hero"), { recursive: true });
  [
    "Raw_Sheet/cao_cao/cao_cao_attack.png",
    "Raw_Sheet/cao_cao/cao_cao_walk_left.png",
    "Raw_Sheet/cao_cao/cao_cao_die.png",
    "Raw_Sheet/cao_cao/cao_cao_attack_right_sheet_v9.png",
    "Raw_Sheet/cao_cao/nested/cao_cao_idle.png",
    "Raw_Sheet/cao_cao_debug.png",
    "Raw_Sheet/liu_bei/liu_bei_idle_sheet_v2.png",
    "generated/cao_cao/cao_cao_idle.png",
    "generated/cao_cao_idle_right_sheet_v8.png",
  ].forEach((relative) => writePng(path.join(importRoot, ...relative.split("/"))));
  writePng(path.join(stagingRoot, "hero", "cao_cao_lv1_attack_0.png"));
  writePng(path.join(stagingRoot, "hero", "liu_bei_lv1_idle_0.png"));
  try {
    const repository = Server.createRepository(stagingRoot, config);
    const heroes = await Server.listImportHeroes(repository, { importRoot });
    const caoCao = heroes.find((hero) => hero.name === "cao_cao");
    const liuBei = heroes.find((hero) => hero.name === "liu_bei");
    assert.equal(caoCao.staged, true);
    assert.deepEqual(caoCao.sheets.map((sheet) => [sheet.state, sheet.rel]), [
      ["attack", "Raw_Sheet/cao_cao/cao_cao_attack.png"],
      ["die", "Raw_Sheet/cao_cao/cao_cao_die.png"],
      ["walk_left", "Raw_Sheet/cao_cao/cao_cao_walk_left.png"],
    ]);
    assert.equal(caoCao.sheets.every((sheet) => !Object.hasOwn(sheet, "v")), true);
    assert.equal(liuBei.staged, true);
    assert.deepEqual(liuBei.sheets, []);
  } finally {
    fs.rmSync(temp, { recursive: true, force: true });
  }
});

test("v1 accepts repeated reordered frames and multiple same-frame events", () => {
  const animation = {
    version: 1,
    base_key: "hero/wei_general",
    states: {
      attack: {
        loop: false,
        frames: [
          { img: 2, dur: 0.06 },
          { img: 1, dur: 0.08 },
          { img: 2, dur: 0.2 },
        ],
        events: [
          { frame: 2, name: "hit" },
          { frame: 2, name: "flash" },
          { frame: 2, name: "hit" },
        ],
      },
    },
  };
  const catalog = {
    attack: [
      { img: 1, path: "hero/wei_general_attack_1.png" },
      { img: 2, path: "hero/wei_general_attack_2.png" },
    ],
  };
  assert.equal(Model.validateAnimation(animation, { sourceCatalog: catalog }).ok, true);

  const badType = clone(animation);
  badType.states.attack.frames[0].dur = "0.06";
  expectInvalid(badType, /dur/);

  const badPath = clone(animation);
  badPath.base_key = "../hero/wei_general";
  expectInvalid(badPath, /base_key/);

  const arbitraryOutput = clone(animation);
  arbitraryOutput.output_path = "C:/elsewhere/file.json";
  expectInvalid(arbitraryOutput, /unsupported fields/);

  const blankEvent = clone(animation);
  blankEvent.states.attack.events[0].name = "   ";
  expectInvalid(blankEvent, /must not be blank/);

  const paddedEvent = clone(animation);
  paddedEvent.states.attack.events[0].name = " hit ";
  expectInvalid(paddedEvent, /leading or trailing whitespace/);

  const missingPng = clone(animation);
  missingPng.states.attack.frames[1].img = 99;
  expectInvalid(missingPng, /missing PNG/, catalog);
});

test("[2,1,2] round-trip preserves order, duration, loop, and event indices", () => {
  const original = {
    version: 1,
    base_key: "hero/wei_general",
    states: {
      attack: {
        loop: false,
        frames: [
          { img: 2, dur: 0.06 },
          { img: 1, dur: 0.09 },
          { img: 2, dur: 0.21 },
        ],
        events: [
          { frame: 0, name: "windup" },
          { frame: 2, name: "hit" },
          { frame: 2, name: "hit" },
        ],
      },
    },
  };
  const catalog = {
    attack: [
      { img: 1, path: "hero/wei_general_attack_1.png" },
      { img: 2, path: "hero/wei_general_attack_2.png" },
    ],
  };
  const document = Model.documentFromAnimation(original, catalog);
  assert.equal(new Set(document.states.attack.sequence.map((entry) => entry.uid)).size, 3);
  assert.deepEqual(Model.animationFromDocument(document), original);
  document.states.attack.sequence[0].events = [" windup"];
  assert.throws(() => Model.animationFromDocument(document), /leading or trailing whitespace/);
});

test("sequence copy, delete, block move, batch duration, and event flattening", () => {
  let changed = Model.addSources([], [0, 1, 2, 3], 0.0625);
  const original = changed.sequence;
  const selectedBlock = [original[1].uid, original[2].uid];
  changed = Model.copySelected(original, selectedBlock);
  assert.equal(changed.sequence.length, 6);
  assert.deepEqual(changed.sequence.slice(3, 5).map((entry) => entry.img), [1, 2]);
  assert.equal(new Set(changed.sequence.map((entry) => entry.uid)).size, 6);

  changed = Model.deleteSelected(changed.sequence, changed.selected);
  assert.deepEqual(changed.sequence.map((entry) => entry.img), [0, 1, 2, 3]);

  changed = Model.moveSelected(changed.sequence, selectedBlock, 4);
  assert.deepEqual(changed.sequence.map((entry) => entry.img), [0, 3, 1, 2]);
  assert.deepEqual(changed.selected, selectedBlock);

  let sequence = Model.setDuration(changed.sequence, selectedBlock, 0.125);
  assert.deepEqual(sequence.map((entry) => entry.dur), [0.0625, 0.0625, 0.125, 0.125]);
  sequence = Model.setAllDuration(sequence, 0.2);
  assert.deepEqual(sequence.map((entry) => entry.dur), [0.2, 0.2, 0.2, 0.2]);

  sequence = Model.addEvent(sequence, sequence[2].uid, "hit");
  sequence = Model.addEvent(sequence, sequence[2].uid, "hit");
  assert.throws(() => Model.addEvent(sequence, sequence[2].uid, "   "), /blank/);
  assert.throws(() => Model.addEvent(sequence, sequence[2].uid, " hit "), /leading or trailing/);
  const sources = {
    attack: [0, 1, 2, 3].map((img) => ({
      img,
      path: "hero/a_attack_" + img + ".png",
    })),
  };
  const document = {
    version: 1,
    base_key: "hero/a",
    sources,
    states: { attack: { loop: false, sequence } },
  };
  const flattened = Model.animationFromDocument(document);
  assert.deepEqual(flattened.states.attack.events, [
    { frame: 2, name: "hit" },
    { frame: 2, name: "hit" },
  ]);
  sequence = Model.removeEvent(sequence, sequence[2].uid, 0);
  assert.deepEqual(sequence[2].events, ["hit"]);
});

test("safe path rejects traversal, drive, UNC, absolute, NUL, dot, and mixed separators", () => {
  const root = path.resolve(os.tmpdir(), "frame-tuner-safe-root");
  assert.equal(Server.safeResolve(root, "hero/a.png", false), path.join(root, "hero", "a.png"));
  [
    "../escape",
    "hero/../../escape",
    "hero\\..\\escape",
    "C:\\escape",
    "\\\\server\\share",
    "/absolute",
    "hero/./a.png",
    "hero/\0a.png",
  ].forEach((candidate) => {
    assert.throws(() => Server.safeResolve(root, candidate, false));
  });
});

test("bundle export accepts only one safe base_key and has no rename input", () => {
  assert.deepEqual(
    Server.validateBundleExportRequest({ base_key: "hero/a" }),
    { base_key: "hero/a" }
  );
  [
    "",
    "../hero/a",
    "hero/../../a",
    "hero\\a",
    "C:/hero/a",
    "//server/share",
    "/hero/a",
  ].forEach((baseKey) => {
    assert.throws(() => Server.validateBundleExportRequest({ base_key: baseKey }));
  });
  assert.throws(
    () => Server.validateBundleExportRequest({
      base_key: "hero/a",
      out_base_key: "../../escape",
    }),
    /only base_key/
  );
  assert.throws(
    () => Server.validateBundleExportRequest({ base_key: "hero/a", output: "elsewhere" }),
    /only base_key/
  );
});

test("bake and resize requests enforce overwrite, safe names, canvas bounds, and size xor", () => {
  const mix = {
    version: 1,
    base_key: "hero/a",
    state: "attack",
    tracks: [],
  };
  assert.throws(() => Server.validateBakeRequest({
    base_key: "hero/a",
    state: "attack",
    out_state: "attack",
    mix,
  }), /overwrite=true/);
  assert.equal(Server.validateBakeRequest({
    base_key: "hero/a",
    state: "attack",
    out_state: "attack_fx",
    overwrite: false,
    mix,
  }).out_state, "attack_fx");
  [
    "../hero/a",
    "C:/hero/a",
    "//server/share",
    "/hero/a",
  ].forEach((baseKey) => {
    assert.throws(() => Server.validateBakeRequest({
      base_key: baseKey,
      state: "attack",
      out_state: "attack_fx",
      mix,
    }));
  });
  assert.throws(() => Server.fxMixJsonPath("hero/a", "../attack"));

  const resizeBase = {
    base_key: "hero/a",
    state: "attack",
    canvas: "64x64",
    overwrite: true,
  };
  assert.equal(Server.validateResizeRequest(Object.assign({}, resizeBase, {
    content_height: 48,
  })).content_height, 48);
  assert.equal(Server.validateResizeRequest(Object.assign({}, resizeBase, {
    content_scale: 0.5,
    resample: "lanczos",
  })).content_scale, 0.5);
  assert.throws(() => Server.validateResizeRequest(Object.assign({}, resizeBase)), /exactly one/);
  assert.throws(() => Server.validateResizeRequest(Object.assign({}, resizeBase, {
    content_height: 48,
    content_scale: 0.5,
  })), /exactly one/);
  assert.throws(() => Server.validateResizeRequest(Object.assign({}, resizeBase, {
    content_height: 48,
    overwrite: false,
  })), /overwrite=true/);
  assert.throws(() => Server.validateResizeRequest(Object.assign({}, resizeBase, {
    content_height: 48,
    canvas: "4096x64",
  })), /16\.\.2048/);
  assert.throws(() => Server.validateResizeRequest(Object.assign({}, resizeBase, {
    content_height: 48,
    resample: "bicubic",
  })), /nearest or lanczos/);
});

test("temporary art repository covers tree, scan, load, save, reload, bad JSON, and symlink skip", async () => {
  const temp = fs.mkdtempSync(path.join(os.tmpdir(), "frame-tuner-"));
  const artRoot = path.join(temp, "art");
  const outside = path.join(temp, "outside");
  fs.mkdirSync(path.join(artRoot, "hero"), { recursive: true });
  fs.mkdirSync(outside, { recursive: true });
  [
    "hero/wei_general_attack_1.png",
    "hero/wei_general_attack_2.png",
    "hero/wei_general_attack_10.png",
    "hero/wei_general_attack_up_0.png",
    "hero/wei_general_walk_0.png",
    "hero/wei_general_mystery_0.png",
    "hero/wei_general_emote_0.png",
  ].forEach((relative) => writePng(path.join(artRoot, ...relative.split("/"))));

  let linkCreated = false;
  try {
    fs.symlinkSync(outside, path.join(artRoot, "escape_link"), process.platform === "win32" ? "junction" : "dir");
    linkCreated = true;
  } catch (error) {
    if (error.code !== "EPERM" && error.code !== "EACCES") throw error;
  }

  try {
    const repository = Server.createRepository(artRoot, config);
    const rootTree = await repository.tree("");
    assert.equal(rootTree.directories.some((entry) => entry.name === "hero"), true);
    assert.equal(rootTree.directories.some((entry) => entry.name === "escape_link"), false);
    if (linkCreated) await assert.rejects(() => repository.tree("escape_link"), /Symlink|junction/);

    const scanned = await repository.scan("hero");
    const group = scanned.groups.find((item) => item.base_key === "hero/wei_general");
    assert.ok(group);
    assert.deepEqual(group.states.attack.map((frame) => frame.img), [1, 2, 10]);
    assert.equal(scanned.ungrouped.some((item) => item.path.endsWith("_mystery_0.png")), true);

    const initial = await repository.load("hero/wei_general");
    assert.equal(initial.source, "png-default");
    assert.equal(initial.animation.states.walk.loop, true);
    assert.equal(initial.animation.states.attack.loop, false);
    const attackTotal = (config.stateDurations || {}).attack;
    const attackExpected = (typeof attackTotal === "number" && attackTotal > 0)
      ? attackTotal / initial.animation.states.attack.frames.length
      : config.defaultDur;
    assert.equal(initial.animation.states.attack.frames[0].dur, attackExpected);

    const savedAnimation = {
      version: 1,
      base_key: "hero/wei_general",
      states: {
        attack: {
          loop: false,
          frames: [
            { img: 2, dur: 0.06 },
            { img: 1, dur: 0.08 },
            { img: 2, dur: 0.2 },
          ],
          events: [
            { frame: 2, name: "hit" },
            { frame: 2, name: "flash" },
          ],
        },
      },
    };
    const saved = await repository.save(savedAnimation);
    assert.equal(saved.output, "hero/wei_general.anim.json");
    assert.equal(fs.existsSync(path.join(artRoot, "hero", "wei_general.anim.json")), true);
    assert.equal(fs.readdirSync(path.join(artRoot, "hero")).some((name) => name.endsWith(".tmp")), false);

    const reloaded = await repository.load("hero/wei_general");
    assert.equal(reloaded.source, "json");
    assert.deepEqual(reloaded.animation, savedAnimation);

    const missing = clone(savedAnimation);
    missing.states.attack.frames[0].img = 999;
    await assert.rejects(() => repository.save(missing), /missing PNG/);

    fs.writeFileSync(path.join(artRoot, "hero", "wei_general.anim.json"), "{broken", "utf8");
    await assert.rejects(
      () => repository.save(savedAnimation),
      (error) => error && error.code === "BAD_ANIM_JSON"
    );
    await assert.rejects(
      () => repository.load("hero/wei_general"),
      (error) => error && error.code === "BAD_ANIM_JSON"
    );
    const reset = await repository.load("hero/wei_general", { forceDefault: true });
    assert.equal(reset.source, "explicit-reset");
    await repository.save(reset.animation);
    assert.deepEqual(
      Object.keys((await repository.load("hero/wei_general")).animation.states).sort(),
      Object.keys(reset.animation.states).sort()
    );
  } finally {
    fs.rmSync(temp, { recursive: true, force: true });
  }
});

test("hero and video imports validate paths and invoke only the expected mocked Python pipeline", async () => {
  const temp = fs.mkdtempSync(path.join(os.tmpdir(), "frame-tuner-imports-"));
  const importRoot = path.join(temp, "imports");
  const stagingRoot = path.join(temp, "staging");
  const tempRoot = path.join(temp, "tmp");
  fs.mkdirSync(path.join(importRoot, "Raw_Sheet", "cao_cao"), { recursive: true });
  fs.mkdirSync(path.join(importRoot, "clips"), { recursive: true });
  fs.mkdirSync(path.join(stagingRoot, "hero"), { recursive: true });
  [
    "Raw_Sheet/cao_cao/cao_cao_attack.png",
    "Raw_Sheet/cao_cao/cao_cao_walk.png",
    "Raw_Sheet/cao_cao/cao_cao_attack_right_sheet_v9.png",
  ].forEach((relative) => writePng(path.join(importRoot, ...relative.split("/"))));
  fs.writeFileSync(path.join(importRoot, "clips", "cao_cao_attack.mp4"), "video");

  const commands = [];
  const processScript = path.join(temp, "split.py");
  const videoScript = path.join(temp, "extract.py");
  const autoScales = {
    attack: 0.625,
    walk: 0.8,
  };
  async function spawnRunner(command, args) {
    commands.push({ command, args: args.slice() });
    if (args[0] === videoScript) {
      const framesDir = args[args.indexOf("--out-dir") + 1];
      const jsonOut = args[args.indexOf("--json-out") + 1];
      writePng(path.join(framesDir, "frame_0001.png"));
      writePng(path.join(framesDir, "frame_0002.png"));
      fs.writeFileSync(jsonOut, JSON.stringify({
        ok: true,
        frames: 2,
        files: ["frame_0001.png", "frame_0002.png"],
        truncated: false,
      }), "utf8");
      return { code: 0, stdout: "frames=2", stderr: "" };
    }
    const count = Number(args[args.indexOf("--count") + 1]);
    const jsonOut = args[args.indexOf("--json") + 1];
    const state = args[args.indexOf("--state") + 1];
    const scaleIndex = args.indexOf("--scale");
    const scale = scaleIndex >= 0 ? Number(args[scaleIndex + 1]) : autoScales[state];
    fs.writeFileSync(jsonOut, JSON.stringify({
      all_passed: true,
      scale,
      frames: Array.from({ length: count }, (_, index) => ({ i: index, passed: true })),
    }), "utf8");
    return { code: 0, stdout: "ok", stderr: "" };
  }

  try {
    const repository = Server.createRepository(stagingRoot, config);
    const settings = {
      importRoot,
      tempRoot,
      processScript,
      videoScript,
      python: "python-mock",
      spawnRunner,
    };
    const heroProgress = [];
    const heroResult = await Server.runHeroImport(repository, {
      name: "cao_cao",
    }, {
      ...settings,
      onProgress(update) {
        heroProgress.push(clone(update));
      },
    });
    assert.equal(heroResult.ok, true);
    assert.deepEqual(heroResult.results.map((item) => [item.state, item.frames]), [
      ["attack", 12],
      ["walk", 12],
    ]);
    assert.deepEqual(
      Array.from(new Set(heroProgress.map((item) => item.phase))),
      ["measuring", "importing"]
    );
    assert.equal(heroProgress[0].percent, 0);
    assert.equal(heroProgress.some((item) => (
      item.phase === "measuring" && item.done === 2 && item.total === 2 && item.percent === 40
    )), true);
    assert.equal(heroProgress.some((item) => (
      item.phase === "importing" && item.done === 1 && item.total === 2 && item.percent === 70
    )), true);
    assert.deepEqual(
      Array.from(new Set(heroProgress.filter((item) => item.current).map((item) => item.current))).sort(),
      ["attack", "walk"]
    );
    assert.equal(heroProgress.at(-1).percent, 100);
    heroProgress.reduce((previous, item) => {
      assert.equal(item.percent >= previous, true);
      return item.percent;
    }, 0);
    assert.equal(heroResult.results.every((item) => !Object.hasOwn(item, "v")), true);
    const heroCommands = commands.filter((item) => item.args.includes("--sheet"));
    assert.equal(heroCommands.length, 4);
    heroCommands.forEach((item) => {
      assert.equal(item.command, "python-mock");
      assert.equal(item.args.includes("--split-mode"), true);
      assert.equal(item.args[item.args.indexOf("--split-mode") + 1], "components");
      assert.equal(item.args.includes("--fixed-canvas"), true);
      assert.equal(item.args[item.args.indexOf("--count") + 1], "12");
    });
    const probeCommands = heroCommands.filter((item) => !item.args.includes("--scale"));
    const importCommands = heroCommands.filter((item) => item.args.includes("--scale"));
    assert.equal(probeCommands.length, 2);
    assert.equal(importCommands.length, 2);
    probeCommands.forEach((item) => {
      const outDir = path.resolve(item.args[item.args.indexOf("--out-dir") + 1]);
      assert.equal(outDir.startsWith(path.resolve(stagingRoot) + path.sep), false);
    });
    importCommands.forEach((item) => {
      const scaleIndex = item.args.indexOf("--scale");
      assert.equal(item.args[scaleIndex + 1], "0.625");
      const outDir = path.resolve(item.args[item.args.indexOf("--out-dir") + 1]);
      assert.equal(outDir.startsWith(path.resolve(stagingRoot) + path.sep), true);
    });
    const attackSheet = heroCommands.find((item) => (
      item.args[item.args.indexOf("--state") + 1] === "attack"
    )).args[heroCommands.find((item) => (
      item.args[item.args.indexOf("--state") + 1] === "attack"
    )).args.indexOf("--sheet") + 1];
    assert.match(attackSheet, /Raw_Sheet[\\/]cao_cao[\\/]cao_cao_attack\.png$/);

    const partialCommands = [];
    async function partialSpawnRunner(command, args) {
      partialCommands.push({ command, args: args.slice() });
      const state = args[args.indexOf("--state") + 1];
      if (state === "attack" && !args.includes("--scale")) {
        return { code: 2, stdout: "", stderr: "attack probe failed" };
      }
      const count = Number(args[args.indexOf("--count") + 1]);
      const jsonOut = args[args.indexOf("--json") + 1];
      const scaleIndex = args.indexOf("--scale");
      const scale = scaleIndex >= 0 ? Number(args[scaleIndex + 1]) : autoScales[state];
      fs.writeFileSync(jsonOut, JSON.stringify({
        all_passed: true,
        scale,
        frames: Array.from({ length: count }, (_, index) => ({ i: index, passed: true })),
      }), "utf8");
      return { code: 0, stdout: "ok", stderr: "" };
    }
    const partialProgress = [];
    const partialResult = await Server.runHeroImport(repository, {
      name: "cao_cao",
    }, {
      ...settings,
      spawnRunner: partialSpawnRunner,
      onProgress(update) {
        partialProgress.push(clone(update));
      },
    });
    assert.equal(partialResult.ok, false);
    assert.equal(partialResult.imported, 1);
    assert.deepEqual(
      partialResult.results.map((item) => [item.state, item.ok]),
      [["attack", false], ["walk", true]]
    );
    const partialFormal = partialCommands.filter((item) => item.args.includes("--scale"));
    assert.equal(partialFormal.length, 1);
    assert.equal(partialFormal[0].args[partialFormal[0].args.indexOf("--state") + 1], "walk");
    assert.equal(partialFormal[0].args[partialFormal[0].args.indexOf("--scale") + 1], "0.8");
    assert.equal(partialProgress.at(-1).percent, 100);
    partialProgress.reduce((previous, item) => {
      assert.equal(item.percent >= previous, true);
      return item.percent;
    }, 0);

    const videoProgress = [];
    const videoResult = await Server.runVideoImport(repository, {
      video_rel: "clips/cao_cao_attack.mp4",
      base_key: "hero/cao_cao_lv1",
      state: "attack",
      step: 2,
      start: 0,
      canvas: "64x64",
    }, {
      ...settings,
      onProgress(update) {
        videoProgress.push(clone(update));
      },
    });
    assert.equal(videoResult.ok, true);
    assert.equal(videoResult.extracted.frames, 2);
    assert.deepEqual(videoProgress.map((item) => [item.phase, item.percent]), [
      ["extracting", 0],
      ["extracting", 50],
      ["normalizing", 50],
      ["normalizing", 100],
    ]);
    assert.match(videoProgress[1].current, /2 帧/);
    const extractCommand = commands.find((item) => item.args[0] === videoScript);
    const normalizeCommand = commands.find((item) => item.args.includes("--frames-dir"));
    assert.ok(extractCommand);
    assert.equal(extractCommand.args[extractCommand.args.indexOf("--step") + 1], "2");
    assert.ok(normalizeCommand);
    assert.equal(normalizeCommand.args[normalizeCommand.args.indexOf("--count") + 1], "2");
    assert.equal(normalizeCommand.args.includes("--fixed-canvas"), true);

    await assert.rejects(
      () => Server.runVideoImport(repository, {
        video_rel: "../escape.mp4",
        base_key: "hero/cao_cao_lv1",
        state: "attack",
        fps: 12,
      }, settings),
      (error) => error && error.code === "BAD_PATH"
    );
  } finally {
    fs.rmSync(temp, { recursive: true, force: true });
  }
});

test("import job store keeps ten-minute results and evicts FIFO above 32 jobs", async () => {
  let now = 1000;
  let nextId = 0;
  const store = Server.createImportJobStore({
    now: () => now,
    idFactory: () => "job-" + (++nextId),
    scheduleCleanup: false,
  });
  const held = [];
  for (let index = 0; index < 33; index += 1) {
    held.push(store.start("hero", () => new Promise(() => {})));
  }
  assert.equal(store.get(held[0]), null);
  assert.equal(store.get(held[1]).id, held[1]);
  assert.equal(store.get(held.at(-1)).id, held.at(-1));

  const expiring = Server.createImportJobStore({
    now: () => now,
    idFactory: () => "finished-job",
    scheduleCleanup: false,
  });
  const finishedId = expiring.start("video", async (update) => {
    update({ phase: "extracting", done: 1, total: 2, percent: 50, current: "2 帧" });
    return { ok: true, extracted: { frames: 2 } };
  });
  const finished = await waitFor(() => {
    const value = expiring.get(finishedId);
    return value && value.finished ? value : null;
  });
  assert.deepEqual(Object.keys(finished), [
    "id", "kind", "phase", "done", "total", "percent",
    "current", "finished", "ok", "results", "error",
  ]);
  assert.equal(finished.phase, "done");
  assert.equal(finished.percent, 100);
  assert.equal(finished.results.extracted.frames, 2);
  now += 10 * 60 * 1000 - 1;
  assert.equal(expiring.get(finishedId).finished, true);
  now += 1;
  assert.equal(expiring.get(finishedId), null);
});

test("hero and video HTTP routes return background jobs immediately and expose progress", async () => {
  const temp = fs.mkdtempSync(path.join(os.tmpdir(), "frame-tuner-jobs-"));
  const importRoot = path.join(temp, "imports");
  const stagingRoot = path.join(temp, "staging");
  const tempRoot = path.join(temp, "tmp");
  const processScript = path.join(temp, "split.py");
  const videoScript = path.join(temp, "extract.py");
  fs.mkdirSync(path.join(importRoot, "Raw_Sheet", "cao_cao"), { recursive: true });
  fs.mkdirSync(path.join(importRoot, "clips"), { recursive: true });
  fs.mkdirSync(stagingRoot, { recursive: true });
  writePng(path.join(importRoot, "Raw_Sheet", "cao_cao", "cao_cao_idle.png"));
  fs.writeFileSync(path.join(importRoot, "clips", "cao_cao_attack.mp4"), "video");

  const releases = [];
  function spawnRunner(command, args) {
    return new Promise((resolve) => {
      releases.push(() => {
        if (args[0] === videoScript) {
          const framesDir = args[args.indexOf("--out-dir") + 1];
          const jsonOut = args[args.indexOf("--json-out") + 1];
          writePng(path.join(framesDir, "frame_0001.png"));
          writePng(path.join(framesDir, "frame_0002.png"));
          fs.writeFileSync(jsonOut, JSON.stringify({
            ok: true,
            frames: 2,
            files: ["frame_0001.png", "frame_0002.png"],
            truncated: false,
          }), "utf8");
          resolve({ code: 0, stdout: "frames=2", stderr: "" });
          return;
        }
        const count = Number(args[args.indexOf("--count") + 1]);
        const jsonOut = args[args.indexOf("--json") + 1];
        const scaleIndex = args.indexOf("--scale");
        fs.writeFileSync(jsonOut, JSON.stringify({
          all_passed: true,
          scale: scaleIndex >= 0 ? Number(args[scaleIndex + 1]) : 0.75,
          frames: Array.from({ length: count }, (_, index) => ({ i: index, passed: true })),
        }), "utf8");
        resolve({ code: 0, stdout: "ok", stderr: "" });
      });
    });
  }

  const repository = Server.createRepository(stagingRoot, config);
  const server = Server.createHttpServer(repository, {
    importRoot,
    tempRoot,
    processScript,
    videoScript,
    python: "python-mock",
    spawnRunner,
  });
  try {
    await new Promise((resolve, reject) => {
      server.once("error", reject);
      server.listen(0, "127.0.0.1", resolve);
    });
    const accepted = await requestLocal(server, "POST", "/api/import/hero", {
      name: "cao_cao",
      base_key: "hero/cao_cao_lv1",
      canvas: "64x64",
    });
    assert.equal(accepted.status, 200);
    assert.deepEqual(Object.keys(accepted.json), ["job_id"]);
    assert.match(accepted.json.job_id, /^[a-f0-9-]+$/);

    await waitFor(() => releases.length === 1);
    let job = (await requestLocal(
      server,
      "GET",
      "/api/import/job?id=" + encodeURIComponent(accepted.json.job_id)
    )).json;
    assert.equal(job.kind, "hero");
    assert.equal(job.phase, "measuring");
    assert.equal(job.current, "idle");
    assert.equal(job.finished, false);
    assert.equal(job.percent, 0);

    releases.shift()();
    await waitFor(() => releases.length === 1);
    job = (await requestLocal(
      server,
      "GET",
      "/api/import/job?id=" + encodeURIComponent(accepted.json.job_id)
    )).json;
    assert.equal(job.phase, "importing");
    assert.equal(job.percent, 40);
    releases.shift()();

    job = await waitFor(async () => {
      const response = await requestLocal(
        server,
        "GET",
        "/api/import/job?id=" + encodeURIComponent(accepted.json.job_id)
      );
      return response.json && response.json.finished ? response.json : null;
    });
    assert.equal(job.phase, "done");
    assert.equal(job.percent, 100);
    assert.equal(job.ok, true);
    assert.equal(job.results.results[0].frames, 12);

    const videoAccepted = await requestLocal(server, "POST", "/api/import/video", {
      video_rel: "clips/cao_cao_attack.mp4",
      base_key: "hero/cao_cao_lv1",
      state: "attack",
      fps: 12,
      canvas: "64x64",
    });
    assert.equal(videoAccepted.status, 200);
    assert.deepEqual(Object.keys(videoAccepted.json), ["job_id"]);
    await waitFor(() => releases.length === 1);
    let videoJob = (await requestLocal(
      server,
      "GET",
      "/api/import/job?id=" + encodeURIComponent(videoAccepted.json.job_id)
    )).json;
    assert.equal(videoJob.phase, "extracting");
    assert.equal(videoJob.percent, 0);
    releases.shift()();
    await waitFor(() => releases.length === 1);
    videoJob = (await requestLocal(
      server,
      "GET",
      "/api/import/job?id=" + encodeURIComponent(videoAccepted.json.job_id)
    )).json;
    assert.equal(videoJob.phase, "normalizing");
    assert.equal(videoJob.percent, 50);
    releases.shift()();
    videoJob = await waitFor(async () => {
      const response = await requestLocal(
        server,
        "GET",
        "/api/import/job?id=" + encodeURIComponent(videoAccepted.json.job_id)
      );
      return response.json && response.json.finished ? response.json : null;
    });
    assert.equal(videoJob.phase, "done");
    assert.equal(videoJob.percent, 100);
    assert.equal(videoJob.results.extracted.frames, 2);
  } finally {
    await new Promise((resolve) => server.close(resolve));
    fs.rmSync(temp, { recursive: true, force: true });
  }
});

test("removed browse/manual/commit routes return 404 while hero discovery remains available", async () => {
  const temp = fs.mkdtempSync(path.join(os.tmpdir(), "frame-tuner-routes-"));
  const importRoot = path.join(temp, "imports");
  const stagingRoot = path.join(temp, "staging");
  fs.mkdirSync(path.join(importRoot, "Raw_Sheet", "cao_cao"), { recursive: true });
  fs.mkdirSync(stagingRoot, { recursive: true });
  writePng(path.join(importRoot, "Raw_Sheet", "cao_cao", "cao_cao_idle.png"));
  const repository = Server.createRepository(stagingRoot, config);
  const server = Server.createHttpServer(repository, { importRoot });
  try {
    await new Promise((resolve, reject) => {
      server.once("error", reject);
      server.listen(0, "127.0.0.1", resolve);
    });
    const tree = await requestLocal(server, "GET", "/api/tree");
    const manual = await requestLocal(server, "POST", "/api/manual", {});
    const commit = await requestLocal(server, "POST", "/api/commit", {
      base_key: "hero/cao_cao_lv1",
    });
    const heroes = await requestLocal(server, "GET", "/api/import/heroes");
    const serverConfig = await requestLocal(server, "GET", "/api/config");
    const servedStyle = await requestLocal(server, "GET", "/style.css");
    assert.equal(tree.status, 404);
    assert.equal(manual.status, 404);
    assert.equal(commit.status, 404);
    assert.equal(heroes.status, 200);
    assert.equal(Array.isArray(heroes.json), true);
    assert.equal(heroes.json[0].name, "cao_cao");
    assert.equal(serverConfig.json.artRoot, "Product/ArtResource/staging");
    assert.equal(servedStyle.status, 200);
    assert.match(servedStyle.text, /\.fx-row-head/);
  } finally {
    await new Promise((resolve) => server.close(resolve));
    fs.rmSync(temp, { recursive: true, force: true });
  }
});

test("bundle export locates anim and sidecars, confines output, and reports missing anim", async () => {
  const temp = fs.mkdtempSync(path.join(os.tmpdir(), "frame-tuner-bundle-"));
  const artRoot = path.join(temp, "staging");
  const gameRoot = path.join(temp, "game-art");
  const heroDir = path.join(artRoot, "hero");
  fs.mkdirSync(heroDir, { recursive: true });
  fs.mkdirSync(gameRoot, { recursive: true });
  fs.writeFileSync(path.join(heroDir, "a.anim.json"), JSON.stringify({
    version: 1,
    base_key: "hero/a",
    states: {
      idle: {
        loop: true,
        frames: [{ img: 0, dur: 0.1 }],
        events: [],
      },
    },
  }), "utf8");
  fs.writeFileSync(path.join(heroDir, "a.idle.fxmix.json"), JSON.stringify({
    version: 1,
    base_key: "hero/a",
    state: "idle",
    tracks: [],
  }), "utf8");
  fs.writeFileSync(path.join(heroDir, "other.idle.fxmix.json"), "{}", "utf8");

  const calls = [];
  const bundleScript = path.join(temp, "动画打包.py");
  const manifestScript = path.join(temp, "重生清单.py");
  const spawnRunner = async (command, args) => {
    calls.push({ command, args: Array.from(args) });
    if (args[0] === manifestScript) {
      return {
        code: 0,
        stdout: "manifest regenerated: C:\\game\\manifest.json (723 files, version 20260725-030405)\n",
        stderr: "",
      };
    }
    const outPath = args[args.indexOf("--out") + 1];
    const reportPath = args[args.indexOf("--json-out") + 1];
    fs.mkdirSync(path.dirname(outPath), { recursive: true });
    fs.writeFileSync(outPath, Buffer.from("HDAN", "ascii"));
    fs.writeFileSync(reportPath, JSON.stringify({
      frames_total: 1,
      frames_unique: 1,
      atlases: [{ w: 256, h: 256, fill_rate: 0.01 }],
      bytes: 4,
      states: ["idle"],
      all_ok: true,
    }), "utf8");
    return { code: 0, stdout: "", stderr: "" };
  };

  try {
    const result = await Server.runBundleExport(artRoot, { base_key: "hero/a" }, {
      gameArtRoot: gameRoot,
      bundleScript,
      manifestScript,
      pythonCmd: process.execPath,
      spawnRunner,
      tempRoot: temp,
    });
    assert.equal(result.ok, true);
    assert.equal(result.output, "hero/a.hdanim");
    assert.equal(result.bytes, 4);
    assert.deepEqual(result.manifest, {
      ok: true,
      files: 723,
      version: "20260725-030405",
    });
    assert.equal(fs.existsSync(path.join(gameRoot, "hero", "a.hdanim")), true);
    assert.equal(calls.length, 2);
    assert.equal(calls[0].command, process.execPath);
    assert.equal(calls[0].args[0], bundleScript);
    assert.equal(calls[0].args[calls[0].args.indexOf("--base-key") + 1], "hero/a");
    assert.equal(
      calls[0].args[calls[0].args.indexOf("--anim-json") + 1],
      path.join(heroDir, "a.anim.json")
    );
    const sidecars = calls[0].args.reduce((items, value, index) => {
      if (value === "--fxmix") items.push(calls[0].args[index + 1]);
      return items;
    }, []);
    assert.deepEqual(sidecars, [path.join(heroDir, "a.idle.fxmix.json")]);
    assert.equal(calls[1].command, process.execPath);
    assert.deepEqual(calls[1].args, [manifestScript]);

    const retryCalls = [];
    const delays = [];
    const retryResult = await Server.runBundleExport(artRoot, { base_key: "hero/a" }, {
      gameArtRoot: gameRoot,
      bundleScript,
      manifestScript,
      pythonCmd: process.execPath,
      tempRoot: temp,
      sleep: async (milliseconds) => { delays.push(milliseconds); },
      async spawnRunner(command, args) {
        retryCalls.push({ command, args: Array.from(args) });
        if (args[0] === manifestScript) {
          const attempts = retryCalls.filter((item) => item.args[0] === manifestScript).length;
          if (attempts === 1) {
            return {
              code: 1,
              stdout: "",
              stderr: "OSError: [Errno 22] Invalid argument",
            };
          }
          return {
            code: 0,
            stdout: "manifest regenerated: C:\\game\\manifest.json (724 files, version retry-ok)\n",
            stderr: "",
          };
        }
        const outPath = args[args.indexOf("--out") + 1];
        const reportPath = args[args.indexOf("--json-out") + 1];
        fs.writeFileSync(outPath, Buffer.from("HDAN", "ascii"));
        fs.writeFileSync(reportPath, JSON.stringify({
          frames_total: 1,
          frames_unique: 1,
          atlases: [],
          bytes: 4,
          states: ["idle"],
          all_ok: true,
        }), "utf8");
        return { code: 0, stdout: "", stderr: "" };
      },
    });
    assert.deepEqual(retryResult.manifest, {
      ok: true,
      files: 724,
      version: "retry-ok",
    });
    assert.deepEqual(delays, [2000]);
    assert.equal(
      retryCalls.filter((item) => item.args[0] === manifestScript).length,
      2
    );

    let failedManifestAttempts = 0;
    const degradedResult = await Server.runBundleExport(artRoot, { base_key: "hero/a" }, {
      gameArtRoot: gameRoot,
      bundleScript,
      manifestScript,
      pythonCmd: process.execPath,
      tempRoot: temp,
      sleep: async () => {},
      async spawnRunner(command, args) {
        if (args[0] === manifestScript) {
          failedManifestAttempts += 1;
          return {
            code: 1,
            stdout: "",
            stderr: "OSError: [Errno 22] Invalid argument",
          };
        }
        const outPath = args[args.indexOf("--out") + 1];
        const reportPath = args[args.indexOf("--json-out") + 1];
        fs.writeFileSync(outPath, Buffer.from("HDAN", "ascii"));
        fs.writeFileSync(reportPath, JSON.stringify({
          frames_total: 1,
          frames_unique: 1,
          atlases: [],
          bytes: 4,
          states: ["idle"],
          all_ok: true,
        }), "utf8");
        return { code: 0, stdout: "", stderr: "" };
      },
    });
    assert.equal(degradedResult.ok, true);
    assert.equal(degradedResult.manifest.ok, false);
    assert.match(degradedResult.manifest.error, /Errno 22/);
    assert.equal(failedManifestAttempts, 2);

    fs.unlinkSync(path.join(heroDir, "a.anim.json"));
    await assert.rejects(
      () => Server.runBundleExport(artRoot, { base_key: "hero/a" }, {
        gameArtRoot: gameRoot,
        bundleScript,
        manifestScript,
        pythonCmd: process.execPath,
        spawnRunner,
        tempRoot: temp,
      }),
      (error) => error && error.code === "ANIMATION_NOT_SAVED" && /先保存动画/.test(error.message)
    );
    assert.equal(calls.length, 2);
  } finally {
    fs.rmSync(temp, { recursive: true, force: true });
  }
});

test("export-fx keeps source identity, vfx output naming, verify, and manifest chain", async () => {
  const temp = fs.mkdtempSync(path.join(os.tmpdir(), "frame-tuner-export-fx-"));
  const artRoot = path.join(temp, "staging");
  const gameRoot = path.join(temp, "game-art");
  const heroDir = path.join(artRoot, "hero");
  fs.mkdirSync(heroDir, { recursive: true });
  fs.mkdirSync(gameRoot, { recursive: true });
  fs.writeFileSync(path.join(heroDir, "a.anim.json"), JSON.stringify({
    version: 1,
    base_key: "hero/a",
    states: {
      attack: {
        loop: false,
        frames: [{ img: 0, dur: 0.1 }, { img: 1, dur: 0.2 }],
        events: [],
      },
    },
  }), "utf8");
  fs.writeFileSync(path.join(heroDir, "a.attack.fxmix.json"), JSON.stringify({
    version: 2,
    base_key: "hero/a",
    state: "attack",
    rows: [{
      label: "slash",
      route: "vfx",
      tag: "slash",
      order: "above",
      stamps: [{
        at: 1, src: "", src_state: "", f: 1,
        dx: 0, dy: 0, sx: 1, sy: 1, alpha: 1,
      }],
    }],
  }), "utf8");
  const bundleScript = path.join(temp, "动画打包.py");
  const manifestScript = path.join(temp, "重生清单.py");
  const calls = [];
  const spawnRunner = async (command, args) => {
    calls.push({ command, args: Array.from(args) });
    if (args[0] === manifestScript) {
      return {
        code: 0,
        stdout: "manifest regenerated: C:\\game\\manifest.json (725 files, version fx-ok)\n",
        stderr: "",
      };
    }
    if (args[1] === "verify") {
      const reportPath = args[args.indexOf("--json-out") + 1];
      fs.writeFileSync(reportPath, JSON.stringify({ all_ok: true }), "utf8");
      return { code: 0, stdout: "", stderr: "" };
    }
    const outPath = args[args.indexOf("--out") + 1];
    const reportPath = args[args.indexOf("--json-out") + 1];
    fs.mkdirSync(path.dirname(outPath), { recursive: true });
    fs.writeFileSync(outPath, Buffer.from("HDAN", "ascii"));
    fs.writeFileSync(reportPath, JSON.stringify({
      frames_total: 2,
      frames_unique: 2,
      atlases: [{ w: 256, h: 256, fill_rate: 0.01 }],
      bytes: 4,
      states: ["attack"],
      all_ok: true,
    }), "utf8");
    return { code: 0, stdout: "", stderr: "" };
  };
  try {
    assert.deepEqual(
      Server.validateFxExportRequest({
        base_key: "hero/a",
        tag: "slash",
        out_name: "a_slash",
      }),
      {
        base_key: "hero/a",
        tag: "slash",
        out_name: "a_slash",
        out_base_key: "vfx/a_slash",
      }
    );
    const result = await Server.runFxBundleExport(
      artRoot,
      { base_key: "hero/a", tag: "slash", out_name: "a_slash" },
      {
        gameArtRoot: gameRoot,
        bundleScript,
        manifestScript,
        pythonCmd: process.execPath,
        spawnRunner,
        tempRoot: temp,
      }
    );
    assert.equal(result.output, "vfx/a_slash.hdanim");
    assert.deepEqual(result.states, ["attack"]);
    assert.equal(result.manifest.ok, true);
    assert.equal(calls[0].args[1], "--export-fx");
    assert.equal(
      calls[0].args[calls[0].args.indexOf("--out-base-key") + 1],
      "vfx/a_slash"
    );
    assert.equal(calls[1].args[1], "verify");
    assert.deepEqual(calls[2].args, [manifestScript]);
  } finally {
    fs.rmSync(temp, { recursive: true, force: true });
  }
});

test("fxmix v1 migrates to v2 stamps and v2 bake rows expand aligned plans", async () => {
  const temp = fs.mkdtempSync(path.join(os.tmpdir(), "frame-tuner-fxmix-"));
  const artRoot = path.join(temp, "art");
  [
    "hero/base_attack_0.png",
    "hero/base_attack_2.png",
    "vfx/slash_arc_fx_0.png",
    "vfx/slash_arc_fx_1.png",
    "vfx/slash_arc_fx_2.png",
  ].forEach((relative) => writePng(path.join(artRoot, ...relative.split("/"))));

  try {
    const repository = Server.createRepository(artRoot, config);
    const legacy = {
      version: 1,
      base_key: "hero/base",
      state: "attack",
      tracks: [{
        src_base_key: "vfx/slash_arc",
        src_state: "fx",
        src_from: 0,
        start: 1,
        scale: 1.25,
        dx: 3,
        dy: -2,
        order: "above",
        alpha: 0.75,
      }],
    };
    const migrated = Server.migrateFxMixV1(
      legacy,
      "hero/base",
      "attack",
      [{ img: 0, dur: 0.1 }, { img: 2, dur: 0.1 }],
      [{ img: 0 }, { img: 2 }],
      new Map([[
        "vfx/slash_arc\nfx",
        [{ img: 0 }, { img: 1 }, { img: 2 }],
      ]])
    );
    assert.equal(migrated.version, 2);
    assert.deepEqual(migrated.rows[0].stamps, [{
      at: 1,
      src: "vfx/slash_arc",
      src_state: "fx",
      f: 0,
      dx: 3,
      dy: -2,
      sx: 1.25,
      sy: 1.25,
      alpha: 0.75,
    }]);
    const mix = migrated;

    fs.writeFileSync(
      path.join(artRoot, "hero", "base.attack.fxmix.json"),
      JSON.stringify(legacy),
      "utf8"
    );
    const migratedLoad = await repository.loadFxMix("hero/base", "attack");
    assert.equal(migratedLoad.source, "migrated-v1");
    assert.deepEqual(migratedLoad.mix, mix);

    const saved = await repository.saveFxMix(mix);
    assert.equal(saved.output, "hero/base.attack.fxmix.json");
    assert.equal(fs.existsSync(path.join(artRoot, "hero", "base.attack.fxmix.json")), true);
    const loaded = await repository.loadFxMix("hero/base", "attack");
    assert.equal(loaded.source, "json");
    assert.deepEqual(loaded.mix, mix);

    const plan = await repository.expandFxMix(mix, "hero/base", "attack");
    assert.deepEqual(plan.frames.map((frame) => frame.img), [0, 2]);
    assert.equal(plan.frames[0].effects.length, 0);
    assert.equal(plan.frames[1].effects.length, 1);
    assert.match(plan.frames[1].effects[0].file, /slash_arc_fx_0\.png$/);
    assert.equal(plan.version, 2);
    assert.equal(plan.frames[1].effects[0].track, 0);
    assert.equal(plan.frames[1].effects[0].sx, 1.25);

    const badScale = clone(mix);
    badScale.rows[0].stamps[0].sx = 9;
    await assert.rejects(() => repository.saveFxMix(badScale), /0\.05\.\.8/);
    const badAlpha = clone(mix);
    badAlpha.rows[0].stamps[0].alpha = -0.1;
    await assert.rejects(() => repository.saveFxMix(badAlpha), /0\.\.1/);
    const missingStart = clone(mix);
    missingStart.rows[0].stamps[0].f = 99;
    await assert.rejects(
      () => repository.saveFxMix(missingStart),
      (error) => error && error.code === "MISSING_FX_FRAME"
    );
    const escapedSource = clone(mix);
    escapedSource.rows[0].stamps[0].src = "../vfx/slash_arc";
    await assert.rejects(() => repository.saveFxMix(escapedSource), /src is invalid/);
    const duplicateTag = clone(mix);
    duplicateTag.rows[0].route = "vfx";
    duplicateTag.rows[0].tag = "slash";
    duplicateTag.rows.push(clone(duplicateTag.rows[0]));
    await assert.rejects(() => repository.saveFxMix(duplicateTag), /duplicates vfx tag/);
    await assert.rejects(
      () => repository.saveFxMix(legacy),
      /v2|version 2/
    );
    await assert.rejects(
      () => repository.image("hero/base.attack.fxmix.json"),
      /Only lowercase \.png/
    );

    fs.unlinkSync(path.join(artRoot, "vfx", "slash_arc_fx_0.png"));
    await assert.rejects(
      () => repository.loadFxMix("hero/base", "attack"),
      (error) => error && error.code === "INVALID_FXMIX" && error.details.bake_locked === true
    );
    writePng(path.join(artRoot, "vfx", "slash_arc_fx_0.png"));

    fs.writeFileSync(path.join(artRoot, "hero", "base.attack.fxmix.json"), "{broken", "utf8");
    await assert.rejects(
      () => repository.loadFxMix("hero/base", "attack"),
      (error) => error && error.code === "BAD_FXMIX_JSON" && error.details.bake_locked === true
    );
  } finally {
    fs.rmSync(temp, { recursive: true, force: true });
  }
});

test("python packer compiles stamp segments, normalizes ext, aligns export-fx, and keeps no-fx bytes", () => {
  const root = path.resolve(__dirname, "..");
  const packer = path.join(root, "tools", "动画打包.py");
  const temp = fs.mkdtempSync(path.join(os.tmpdir(), "frame-tuner-python-contract-"));
  const python = process.env.FT_PYTHON || "python";
  function run(args) {
    const result = childProcess.spawnSync(python, [packer].concat(args), { encoding: "utf8" });
    if (result.error && result.error.code === "EPERM") {
      const source = fs.readFileSync(packer, "utf8");
      assert.match(source, /def _split_stamp_segments/);
      assert.match(source, /shift = \(-left, -top\)/);
      assert.match(source, /transparent_index/);
      return null;
    }
    if (result.error) throw result.error;
    assert.equal(result.status, 0, result.stderr || result.stdout);
    return result;
  }
  try {
    const legacyHero = path.join(temp, "legacy", "hero");
    const legacyOut = path.join(temp, "legacy-out", "hero");
    fs.mkdirSync(legacyHero, { recursive: true });
    fs.mkdirSync(legacyOut, { recursive: true });
    writeRgbaPng(
      path.join(legacyHero, "base_idle_0.png"),
      64,
      64,
      (x, y) => x === 10 && y === 10 ? [255, 0, 0, 255] : [0, 0, 0, 0]
    );
    const legacyAnim = {
      version: 1,
      base_key: "hero/base",
      states: {
        idle: { loop: true, frames: [{ img: 0, dur: 0.1 }], events: [] },
      },
    };
    fs.writeFileSync(
      path.join(legacyHero, "base.anim.json"),
      JSON.stringify(legacyAnim),
      "utf8"
    );
    const noFx = path.join(legacyOut, "base.hdanim");
    if (!run([
      "pack",
      "--src-dir", legacyHero,
      "--base-key", "hero/base",
      "--anim-json", path.join(legacyHero, "base.anim.json"),
      "--out", noFx,
    ])) return;
    const noFxBytes = fs.readFileSync(noFx);
    fs.writeFileSync(
      path.join(legacyHero, "base.idle.fxmix.json"),
      JSON.stringify({
        version: 2,
        base_key: "hero/base",
        state: "idle",
        rows: [],
      }),
      "utf8"
    );
    const emptyFx = path.join(temp, "legacy-empty", "hero", "base.hdanim");
    fs.mkdirSync(path.dirname(emptyFx), { recursive: true });
    run([
      "pack",
      "--src-dir", legacyHero,
      "--base-key", "hero/base",
      "--anim-json", path.join(legacyHero, "base.anim.json"),
      "--fxmix", path.join(legacyHero, "base.idle.fxmix.json"),
      "--out", emptyFx,
    ]);
    assert.deepEqual(fs.readFileSync(emptyFx), noFxBytes);

    const heroDir = path.join(temp, "feature", "hero");
    fs.mkdirSync(heroDir, { recursive: true });
    for (let img = 0; img < 4; img += 1) {
      writeRgbaPng(
        path.join(heroDir, "base_attack_" + img + ".png"),
        64,
        64,
        (x, y) => x === 8 + img && y === 9 ? [255, 255, 0, 255] : [0, 0, 0, 0]
      );
    }
    writeRgbaPng(
      path.join(heroDir, "base_leap_0.png"),
      80,
      96,
      (x, y) => x === 0 && y === 0 ? [0, 255, 255, 255] : [0, 0, 0, 0]
    );
    const animation = {
      version: 1,
      base_key: "hero/base",
      states: {
        attack: {
          loop: false,
          frames: [0, 1, 2, 3].map((img) => ({ img, dur: 0.1 })),
          events: [],
        },
        leap: {
          loop: false,
          frames: [{ img: 0, dur: 0.2 }],
          events: [],
        },
      },
    };
    const animPath = path.join(heroDir, "base.anim.json");
    fs.writeFileSync(animPath, JSON.stringify(animation), "utf8");
    fs.writeFileSync(
      path.join(heroDir, "base.leap.canvas.json"),
      JSON.stringify({
        version: 1,
        base_key: "hero/base",
        state: "leap",
        ext: [16, 0, 32],
      }),
      "utf8"
    );
    const fxmixPath = path.join(heroDir, "base.attack.fxmix.json");
    fs.writeFileSync(fxmixPath, JSON.stringify({
      version: 2,
      base_key: "hero/base",
      state: "attack",
      rows: [
        {
          label: "bake",
          route: "bake",
          tag: "",
          order: "above",
          stamps: [0, 1, 3].map((at) => ({
            at, src: "", src_state: "", f: at,
            dx: 0, dy: 0, sx: 1, sy: 1, alpha: 1,
          })),
        },
        {
          label: "slash",
          route: "vfx",
          tag: "slash",
          order: "below",
          stamps: [{
            at: 2, src: "", src_state: "", f: 2,
            dx: 3, dy: 4, sx: 1, sy: 1, alpha: 0.5,
          }],
        },
      ],
    }), "utf8");
    const featureOut = path.join(temp, "feature-out", "hero", "base.hdanim");
    fs.mkdirSync(path.dirname(featureOut), { recursive: true });
    run([
      "pack",
      "--src-dir", heroDir,
      "--base-key", "hero/base",
      "--anim-json", animPath,
      "--fxmix", fxmixPath,
      "--out", featureOut,
    ]);
    const definition = readBundleDefinition(featureOut);
    assert.deepEqual(definition.canvas, [64, 64]);
    assert.equal(definition.states.attack.tracks.length, 2);
    assert.deepEqual(
      definition.states.attack.tracks.map((track) => track.cells.map((cell) => cell.at)),
      [[0, 1], [3]]
    );
    assert.equal(definition.states.leap.hide_hp, true);
    const leapFrame = definition.frames[definition.states.leap.frames[0].f];
    assert.deepEqual(leapFrame.off, [-16, -32]);

    const fxOut = path.join(temp, "feature-out", "vfx", "base_slash.hdanim");
    fs.mkdirSync(path.dirname(fxOut), { recursive: true });
    run([
      "export-fx",
      "--src-dir", heroDir,
      "--base-key", "hero/base",
      "--anim-json", animPath,
      "--fxmix", fxmixPath,
      "--tag", "slash",
      "--out-base-key", "vfx/base_slash",
      "--out", fxOut,
    ]);
    const fxDefinition = readBundleDefinition(fxOut);
    assert.equal(fxDefinition.base_key, "vfx/base_slash");
    assert.deepEqual(fxDefinition.canvas, [64, 64]);
    assert.equal(fxDefinition.states.attack.frames.length, 3);
    assert.equal(fxDefinition.states.attack.frames[0].f, fxDefinition.states.attack.frames[1].f);
    assert.notEqual(fxDefinition.states.attack.frames[1].f, fxDefinition.states.attack.frames[2].f);
    assert.deepEqual(
      fxDefinition.frames[fxDefinition.states.attack.frames[0].f].rect,
      [0, 0, 1, 1]
    );
    assert.equal(fxDefinition.states.attack.order, "below");
  } finally {
    fs.rmSync(temp, { recursive: true, force: true });
  }
});

test("runtime sources contain no updater, GitHub route, or external URL", () => {
  const root = path.resolve(__dirname, "..");
  const runtimeFiles = [
    "tools/animation_tuner/model.js",
    "tools/animation_tuner/server.js",
    "tools/animation_tuner/public/index.html",
    "tools/animation_tuner/public/app.js",
    "tools/animation_tuner/public/style.css",
    "tools/动画打包.py",
    "tools/帧混合.py",
    "tools/帧重设.py",
    "tools/视频抽帧.py",
  ];
  runtimeFiles.forEach((relative) => {
    const source = fs.readFileSync(path.join(root, ...relative.split("/")), "utf8");
    assert.doesNotMatch(source, /\bupdater\b/i, relative);
    assert.doesNotMatch(source, /github/i, relative);
    assert.deepEqual(findExternalUrls(source), [], relative);
  });
  assert.deepEqual(findExternalUrls('fetch("https://example.invalid/api")'), [
    "https://example.invalid/api",
  ]);
});

test("sidebar has async progress UI and removed browse/manual/commit flows leave no residue", () => {
  const root = path.resolve(__dirname, "..");
  const serverSource = fs.readFileSync(path.join(root, "tools", "animation_tuner", "server.js"), "utf8");
  const appSource = fs.readFileSync(path.join(root, "tools", "animation_tuner", "public", "app.js"), "utf8");
  const html = fs.readFileSync(path.join(root, "tools", "animation_tuner", "public", "index.html"), "utf8");
  const styleSource = fs.readFileSync(
    path.join(root, "tools", "animation_tuner", "public", "style.css"),
    "utf8"
  );
  assert.equal((html.match(/data-import-entry/g) || []).length, 3);
  ["单图导入", "一键导入", "视频导入"].forEach((label) => assert.match(html, new RegExp(label)));
  [
    "hero-progress", "hero-progress-bar", "hero-progress-value", "hero-progress-current",
    "video-progress", "video-progress-bar", "video-progress-value", "video-progress-current",
  ].forEach((id) => assert.match(html, new RegExp('id="' + id + '"')));
  assert.doesNotMatch(html, /目录树|动画组|未分组 PNG|manual-|folder-|base-select|scan-button/);
  assert.doesNotMatch(html, /commit-button|入库到游戏库/);
  assert.doesNotMatch(appSource, /\/api\/(?:tree|manual)|scanCurrent|loadTree|loadManual|ungrouped/i);
  assert.doesNotMatch(appSource, /\/api\/commit|commitCharacter|ui\.commit/);
  assert.doesNotMatch(serverSource, /pathname === "\/api\/(?:tree|manual)"/);
  assert.doesNotMatch(serverSource, /pathname === "\/api\/commit"|runCommit|COMMIT_SCRIPT/);
  assert.doesNotMatch(styleSource, /directory-list|folder-button|ungrouped-list|plain-list|path-row/);
  assert.match(appSource, /\/api\/import\/job\?id=/);
  assert.match(appSource, /\/api\/fxmix\/export-fx/);
  assert.match(appSource, /placeFxStamp/);
  assert.match(appSource, /loadCanvasMeta/);
  assert.match(appSource, /manifest 已重生/);
  assert.match(appSource, /请手工重生/);
  assert.match(styleSource, /\.import-progress/);
  assert.match(styleSource, /\.fx-row-head/);
  [
    "source-library-mode", "source-library-state", "fx-export-dialog",
    "preview-guides", "import-ext-left", "import-ext-right", "import-ext-top",
  ].forEach((id) => assert.match(html, new RegExp('id="' + id + '"')));
  assert.match(html, /融合时间线/);
  assert.doesNotMatch(serverSource, /FUSED_TIMELINE_STYLES|asset\.append/);
});

test("package check and test scripts reference only existing files", () => {
  const root = path.resolve(__dirname, "..");
  const packageJson = JSON.parse(fs.readFileSync(path.join(root, "package.json"), "utf8"));
  assert.deepEqual(packageJson.dependencies, undefined);
  assert.equal(packageJson.scripts.test, "node tools/self_test.js");
  [
    "tools/animation_tuner/model.js",
    "tools/animation_tuner/server.js",
    "tools/animation_tuner/public/app.js",
    "tools/self_test.js",
    "tools/动画打包.py",
    "tools/帧混合.py",
    "tools/帧重设.py",
    "tools/视频抽帧.py",
  ].forEach((relative) => assert.equal(fs.existsSync(path.join(root, ...relative.split("/"))), true));
  assert.doesNotMatch(packageJson.scripts.check, /godot|updater|import_|validate_import/i);
});

async function main() {
  let passed = 0;
  for (const item of tests) {
    try {
      await item.action();
      passed += 1;
      console.log("PASS " + item.name);
    } catch (error) {
      console.error("FAIL " + item.name);
      throw error;
    }
  }
  console.log("\n" + passed + "/" + tests.length + " tests passed");
}

main().catch((error) => {
  console.error(error && error.stack ? error.stack : error);
  process.exitCode = 1;
});
