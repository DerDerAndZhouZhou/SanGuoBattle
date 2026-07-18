"use strict";

const assert = require("node:assert/strict");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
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

function clone(value) {
  return JSON.parse(JSON.stringify(value));
}

function findExternalUrls(source) {
  const candidates = String(source).match(
    /https?:\/\/[A-Za-z0-9.-]+(?::[0-9]+)?(?:\/[^\s"'<>)]*)?/gi
  ) || [];
  return candidates.filter((candidate) => new URL(candidate).hostname !== "127.0.0.1");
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

test("PNG defaults use 0.0625 and the fixed loop rules", () => {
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
  Object.values(animation.states).forEach((state) => {
    state.frames.forEach((frame) => assert.equal(frame.dur, 0.0625));
  });
  assert.equal(animation.states.idle.loop, true);
  assert.equal(animation.states.walk.loop, true);
  assert.equal(animation.states.walk_up.loop, true);
  assert.equal(animation.states.attack.loop, false);
  assert.equal(animation.states.attack_down.loop, false);
  assert.equal(animation.states.die.loop, false);
  assert.equal(animation.states.cast.loop, false);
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

test("manual ungrouped assignment must reconstruct an existing flat PNG name", () => {
  const group = Model.validateManualAssignment(
    ["hero/wei_general_mystery_0.png", "hero/wei_general_mystery_12.png"],
    "hero/wei_general",
    "mystery"
  );
  assert.deepEqual(group.states.mystery.map((source) => source.img), [0, 12]);
  assert.throws(() => Model.validateManualAssignment(
    ["hero/other_mystery_0.png"],
    "hero/wei_general",
    "mystery"
  ), /does not reconstruct/);
  assert.throws(() => Model.validateManualAssignment(
    ["hero/wei_general_toString_0.png"],
    "hero/wei_general",
    "toString"
  ), /non-reserved/);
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
    assert.equal(initial.animation.states.attack.frames[0].dur, 0.0625);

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

    const manualMystery = await repository.manual(
      ["hero/wei_general_mystery_0.png"],
      "hero/wei_general",
      "mystery",
      false
    );
    assert.equal(manualMystery.source, "manual-merge");
    assert.equal(manualMystery.selected_state, "mystery");
    assert.deepEqual(Object.keys(manualMystery.animation.states).sort(), ["attack", "mystery"]);
    manualMystery.animation.states.mystery.frames[0].dur = 0.11;

    const manualEmote = await repository.manual(
      ["hero/wei_general_emote_0.png"],
      "hero/wei_general",
      "emote",
      false,
      manualMystery.animation
    );
    assert.deepEqual(Object.keys(manualEmote.animation.states).sort(), ["attack", "emote", "mystery"]);
    assert.equal(manualEmote.animation.states.mystery.frames[0].dur, 0.11);
    assert.equal(manualEmote.animation.states.emote.frames[0].dur, 0.0625);
    await repository.save(manualEmote.animation);
    assert.deepEqual(
      Object.keys((await repository.load("hero/wei_general")).animation.states).sort(),
      ["attack", "emote", "mystery"]
    );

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
    await assert.rejects(
      () => repository.manual(
        ["hero/wei_general_mystery_0.png"],
        "hero/wei_general",
        "mystery",
        false
      ),
      (error) => error && error.code === "BAD_ANIM_JSON"
    );
    const reset = await repository.manual(
      ["hero/wei_general_mystery_0.png"],
      "hero/wei_general",
      "mystery",
      true
    );
    assert.equal(reset.source, "manual-merge");
    const continuedAfterReset = await repository.manual(
      ["hero/wei_general_emote_0.png"],
      "hero/wei_general",
      "emote",
      false,
      reset.animation
    );
    assert.ok(continuedAfterReset.animation.states.mystery);
    assert.ok(continuedAfterReset.animation.states.emote);
    await repository.save(continuedAfterReset.animation);
    assert.deepEqual(
      Object.keys((await repository.load("hero/wei_general")).animation.states).sort(),
      Object.keys(continuedAfterReset.animation.states).sort()
    );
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
