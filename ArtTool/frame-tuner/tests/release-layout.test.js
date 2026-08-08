"use strict";

const assert = require("node:assert/strict");
const crypto = require("node:crypto");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const {spawnSync} = require("node:child_process");
const test = require("node:test");

const root = path.resolve(__dirname, "..");
const helper = path.join(root, "scripts", "release-layout.ps1");

function quotePowerShell(value) {
  return `'${value.replaceAll("'", "''")}'`;
}

function runPowerShell(source) {
  const result = spawnSync(
    "powershell",
    ["-NoProfile", "-Command", source],
    {cwd: root, encoding: "utf8"},
  );
  assert.equal(result.status, 0, result.stderr || result.stdout);
  return result.stdout.trim();
}

test("release layout resolves source, sibling canonical, and owned temp roots", () => {
  const stdout = runPowerShell(`
    . ${quotePowerShell(helper)}
    Get-FrameTunerReleaseLayout | ConvertTo-Json -Compress
  `);
  const layout = JSON.parse(stdout);
  assert.equal(path.normalize(layout.ToolRoot), path.normalize(root));
  assert.equal(
    path.normalize(layout.CanonicalRoot),
    path.normalize(path.join(root, "..", "FrameTuner")),
  );
  assert.equal(
    path.normalize(layout.TempBase),
    path.normalize(path.join(os.tmpdir(), "HeroDefense-FrameTuner")),
  );
});

test("owned temp cleanup rejects paths outside HeroDefense-FrameTuner", () => {
  const outside = fs.mkdtempSync(path.join(os.tmpdir(), "frame-tuner-outside-"));
  const result = spawnSync(
    "powershell",
    [
      "-NoProfile",
      "-Command",
      `. ${quotePowerShell(helper)}; `
        + `Remove-FrameTunerOwnedTempRoot ${quotePowerShell(outside)}`,
    ],
    {cwd: root, encoding: "utf8"},
  );
  try {
    assert.notEqual(result.status, 0);
    assert.match(result.stderr + result.stdout, /owned temp root/i);
    assert.equal(fs.existsSync(outside), true);
  } finally {
    fs.rmSync(outside, {recursive: true, force: true});
  }
});

test("owned temp cleanup rejects a nested junction", () => {
  const outside = fs.mkdtempSync(path.join(os.tmpdir(), "frame-tuner-target-"));
  const owned = path.join(
    os.tmpdir(),
    "HeroDefense-FrameTuner",
    `stage-20260802-000000-${crypto.randomBytes(4).toString("hex")}`,
  );
  const junction = path.join(owned, "escape");
  fs.mkdirSync(owned, {recursive: true});
  fs.symlinkSync(outside, junction, "junction");
  const result = spawnSync(
    "powershell",
    [
      "-NoProfile",
      "-Command",
      `. ${quotePowerShell(helper)}; `
        + `Remove-FrameTunerOwnedTempRoot ${quotePowerShell(owned)}`,
    ],
    {cwd: root, encoding: "utf8"},
  );
  try {
    assert.notEqual(result.status, 0);
    assert.match(result.stderr + result.stdout, /reparse point/i);
    assert.equal(fs.existsSync(outside), true);
    assert.equal(fs.existsSync(owned), true);
  } finally {
    fs.rmSync(junction, {recursive: true, force: true});
    fs.rmSync(owned, {recursive: true, force: true});
    fs.rmSync(outside, {recursive: true, force: true});
  }
});
