"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");

const root = path.resolve(__dirname, "..");

test("versioned desktop package and legal files exist", () => {
  for (const relative of [
    "package.json",
    "package-lock.json",
    "LICENSE",
    "THIRD_PARTY_NOTICES.md",
    "scripts/check-source.mjs",
  ]) {
    assert.equal(fs.existsSync(path.join(root, relative)), true, relative);
  }
  const pkg = JSON.parse(fs.readFileSync(path.join(root, "package.json"), "utf8"));
  assert.equal(pkg.main, "src/main/main.js");
  assert.equal(pkg.dependencies.ajv, "8.20.0");
  assert.equal(pkg.devDependencies.electron, "43.2.0");
});
