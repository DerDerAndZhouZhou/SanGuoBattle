"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const Preview = require("../src/renderer/preview-interaction");

test("columnStart returns the exact cumulative start", () => {
  const columns = [
    {id: "a", duration: 0.1},
    {id: "b", duration: 0.25},
    {id: "c", duration: 0.4},
  ];
  assert.equal(Preview.columnStart(columns, "a"), 0);
  assert.equal(Preview.columnStart(columns, "b"), 0.1);
  assert.equal(Preview.columnStart(columns, "c"), 0.35);
  assert.throws(() => Preview.columnStart(columns, "missing"), /missing/);
});

test("logicalDragDelta converts CSS movement to 32 and 64 logical pixels", () => {
  assert.deepEqual(Preview.logicalDragDelta({
    startClientX: 100,
    startClientY: 100,
    clientX: 120,
    clientY: 70,
    rectWidth: 320,
    rectHeight: 320,
    canvasWidth: 32,
    canvasHeight: 32,
  }), {x: 2, y: 3});
  assert.deepEqual(Preview.logicalDragDelta({
    startClientX: 100,
    startClientY: 100,
    clientX: 120,
    clientY: 85,
    rectWidth: 320,
    rectHeight: 320,
    canvasWidth: 64,
    canvasHeight: 64,
  }), {x: 4, y: 3});
});

test("previewGeometry keeps an asymmetric extended frame around its logical canvas", () => {
  assert.deepEqual(
    Preview.previewGeometry([32, 32], [8, 16, 32]),
    {
      physicalCanvas: [56, 64],
      logicalOrigin: {x: 8, y: 32},
      logicalCenter: {x: 24, y: 48},
      display: {widthScale: 0.875, heightScale: 1},
      guide: {leftScale: -0.3125, topScale: 0, widthScale: 0.5, heightScale: 0.5},
    },
  );
  assert.deepEqual(
    Preview.previewGeometry([64, 64], [0, 0, 0]).physicalCanvas,
    [64, 64],
  );
  assert.throws(() => Preview.previewGeometry([32, 32], [8, 0]), /extension/);
});

test("offsetFromDrag clamps to the existing transform limits", () => {
  assert.deepEqual(
    Preview.offsetFromDrag({x: 8191, y: -8191}, {x: 20, y: -20}),
    {x: 8192, y: -8192},
  );
});

test("singleBodySelection rejects stamps and multiple body frames", () => {
  assert.deepEqual(
    Preview.singleBodySelection({selection: [{kind: "body", columnId: "a"}]}),
    {kind: "body", columnId: "a"},
  );
  assert.equal(Preview.singleBodySelection({selection: []}), null);
  assert.equal(Preview.singleBodySelection({
    selection: [{kind: "stamp", rowId: "fx", columnId: "a"}],
  }), null);
  assert.equal(Preview.singleBodySelection({
    selection: [
      {kind: "body", columnId: "a"},
      {kind: "body", columnId: "b"},
    ],
  }), null);
});
