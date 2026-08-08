"use strict";

(function exposePreviewInteraction(root, factory) {
  const api = factory();
  if (typeof module === "object" && module.exports) {
    module.exports = api;
    return;
  }
  root.FrameTunerPreviewInteraction = api;
}(globalThis, function createPreviewInteraction() {
  const MIN_OFFSET = -8192;
  const MAX_OFFSET = 8192;

  function columnStart(columns, columnId) {
    if (!Array.isArray(columns)) throw new TypeError("columns must be an array");
    let start = 0;
    for (const column of columns) {
      if (column.id === columnId) return start;
      start += column.duration;
    }
    throw new Error(`column ${columnId} is missing`);
  }

  function singleBodySelection(snapshot) {
    if (!snapshot || !Array.isArray(snapshot.selection)) return null;
    if (snapshot.selection.length !== 1) return null;
    const token = snapshot.selection[0];
    return token && token.kind === "body" ? {...token} : null;
  }

  function logicalDragDelta(input) {
    if (!input || typeof input !== "object") {
      throw new TypeError("drag geometry must be an object");
    }
    const values = [
      input.startClientX,
      input.startClientY,
      input.clientX,
      input.clientY,
      input.rectWidth,
      input.rectHeight,
      input.canvasWidth,
      input.canvasHeight,
    ];
    if (!values.every(Number.isFinite)
        || input.rectWidth <= 0
        || input.rectHeight <= 0
        || input.canvasWidth <= 0
        || input.canvasHeight <= 0) {
      throw new TypeError("drag geometry must contain positive finite dimensions");
    }
    return {
      x: Math.round(
        (input.clientX - input.startClientX) * input.canvasWidth / input.rectWidth,
      ),
      y: Math.round(
        (input.startClientY - input.clientY) * input.canvasHeight / input.rectHeight,
      ),
    };
  }

  function previewGeometry(logicalCanvas, canvasExt) {
    if (!Array.isArray(logicalCanvas) || logicalCanvas.length !== 2
        || logicalCanvas.some((axis) => !Number.isInteger(axis) || axis <= 0)) {
      throw new TypeError("logical canvas must contain two positive integers");
    }
    if (!Array.isArray(canvasExt) || canvasExt.length !== 3
        || canvasExt.some((axis) => !Number.isInteger(axis) || axis < 0)) {
      throw new TypeError("canvas extension must contain left, right, and top integers");
    }
    const [width, height] = logicalCanvas;
    const [left, right, top] = canvasExt;
    const physicalWidth = width + left + right;
    const physicalHeight = height + top;
    const maximum = Math.max(physicalWidth, physicalHeight);
    return {
      physicalCanvas: [physicalWidth, physicalHeight],
      logicalOrigin: {x: left, y: top},
      logicalCenter: {x: left + width / 2, y: top + height / 2},
      display: {
        widthScale: physicalWidth / maximum,
        heightScale: physicalHeight / maximum,
      },
      guide: {
        leftScale: -physicalWidth / (2 * maximum) + left / maximum,
        topScale: -physicalHeight / (2 * maximum) + top / maximum,
        widthScale: width / maximum,
        heightScale: height / maximum,
      },
    };
  }

  function offsetFromDrag(start, delta) {
    if (!start || !delta
        || !Number.isFinite(start.x)
        || !Number.isFinite(start.y)
        || !Number.isFinite(delta.x)
        || !Number.isFinite(delta.y)) {
      throw new TypeError("drag offsets must be finite");
    }
    return {
      x: clamp(Math.round(start.x + delta.x), MIN_OFFSET, MAX_OFFSET),
      y: clamp(Math.round(start.y + delta.y), MIN_OFFSET, MAX_OFFSET),
    };
  }

  function clamp(value, minimum, maximum) {
    return Math.max(minimum, Math.min(maximum, value));
  }

  return Object.freeze({
    columnStart,
    logicalDragDelta,
    offsetFromDrag,
    previewGeometry,
    singleBodySelection,
  });
}));
