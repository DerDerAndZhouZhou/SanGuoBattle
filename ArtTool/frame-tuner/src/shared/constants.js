"use strict";

(function exposeConstants(root, factory) {
  const api = factory();
  if (typeof module === "object" && module.exports) {
    module.exports = api;
    return;
  }
  root.FrameTunerConstants = api;
}(globalThis, function createConstants() {
  const PROJECT_FORMAT = "HeroDefenseAnimationProject";
  const PROJECT_VERSION = 2;
  const DEFAULT_PROJECT_CANVAS = Object.freeze([32, 32]);
  const OUTPUTS = Object.freeze(["embedded", "vfx"]);
  const ORDERS = Object.freeze(["above", "below"]);
  const TRANSFORM_FIELDS = Object.freeze(["x", "y", "scale_x", "scale_y", "opacity"]);
  const DEFAULT_TRANSFORM = Object.freeze({
    x: 0,
    y: 0,
    scale_x: 1,
    scale_y: 1,
    opacity: 1,
  });

  return Object.freeze({
    PROJECT_FORMAT,
    PROJECT_VERSION,
    DEFAULT_PROJECT_CANVAS,
    OUTPUTS,
    ORDERS,
    TRANSFORM_FIELDS,
    DEFAULT_TRANSFORM,
  });
}));
