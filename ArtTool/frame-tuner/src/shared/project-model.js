"use strict";

(function exposeProjectModel(root, factory) {
  const constants = typeof module === "object" && module.exports
    ? require("./constants")
    : root.FrameTunerConstants;
  const api = factory(constants, root);
  if (typeof module === "object" && module.exports) {
    module.exports = api;
    return;
  }
  root.FrameTunerProjectModel = api;
}(globalThis, function createProjectModel(Constants, root) {
  const {
    DEFAULT_PROJECT_CANVAS,
    DEFAULT_TRANSFORM,
    ORDERS,
    OUTPUTS,
    PROJECT_FORMAT,
    PROJECT_VERSION,
  } = Constants;
  const ROOT_FIELDS = ["format", "project_version", "project_id", "base_key", "canvas", "assets", "states"];
  const ASSET_FIELDS = ["entry", "sha256", "width", "height", "kind", "source_state", "source_index"];
  const STATE_FIELDS = ["loop", "hide_hp", "canvas_ext", "vfx_overlay_order", "columns", "events", "effect_rows"];
  const COLUMN_FIELDS = ["id", "asset_id", "duration", "transform"];
  const EVENT_FIELDS = ["id", "column_id", "name"];
  const EFFECT_ROW_FIELDS = ["id", "name", "output", "embedded_order", "vfx_id", "stamps"];
  const STAMP_FIELDS = ["id", "column_id", "asset_id", "transform"];
  const TRANSFORM_FIELDS = ["x", "y", "scale_x", "scale_y", "opacity"];
  const BASE_KEY_PATTERN = /^hero\/[a-z0-9_]+$/;
  const ASSET_ENTRY_PATTERN = /^assets\/(?:(?!\.\.?\/)[^/\\\u0000]+\/)*[^/\\\u0000]+\.png$/;
  const SHA256_PATTERN = /^[a-f0-9]{64}$/;
  const VFX_ID_PATTERN = /^(|[a-z0-9_]+)$/;

  function createProject({baseKey = "hero/untitled", canvas = DEFAULT_PROJECT_CANVAS, projectId} = {}) {
    return {
      format: PROJECT_FORMAT,
      project_version: PROJECT_VERSION,
      project_id: projectId || createProjectId(),
      base_key: baseKey,
      canvas: Array.isArray(canvas) ? canvas.slice() : canvas,
      assets: {},
      states: {},
    };
  }

  function upgradeProject(document) {
    const upgraded = clone(document);
    if (!isObject(upgraded) || upgraded.project_version !== 1) return upgraded;
    upgraded.project_version = PROJECT_VERSION;
    if (isObject(upgraded.states)) {
      Object.values(upgraded.states).forEach((state) => {
        if (isObject(state) && !Object.hasOwn(state, "canvas_ext")) {
          state.canvas_ext = [0, 0, 0];
        }
      });
    }
    return upgraded;
  }

  function extensionStepsForCanvas(canvas) {
    if (!Array.isArray(canvas) || canvas.length !== 2) return [];
    if (canvas[0] === 32 && canvas[1] === 32) return [0, 8, 16, 32, 64];
    if (canvas[0] === 64 && canvas[1] === 64) return [0, 16, 32, 64, 128];
    return [0];
  }

  function physicalCanvas(canvas, canvasExt) {
    if (!Array.isArray(canvas) || canvas.length !== 2
        || canvas.some((axis) => !Number.isInteger(axis) || axis < 1 || axis > 2048)) {
      throw new TypeError("canvas must contain two positive integer axes");
    }
    const allowed = extensionStepsForCanvas(canvas);
    if (!Array.isArray(canvasExt) || canvasExt.length !== 3
        || canvasExt.some((amount) => !allowed.includes(amount))) {
      throw new RangeError(`canvasExt must contain three values from ${allowed.join(",")}`);
    }
    return [canvas[0] + canvasExt[0] + canvasExt[1], canvas[1] + canvasExt[2]];
  }

  function createProjectId() {
    if (root.crypto && typeof root.crypto.randomUUID === "function") {
      return root.crypto.randomUUID();
    }
    const bytes = Array.from({length: 16}, () => Math.floor(Math.random() * 256));
    bytes[6] = (bytes[6] & 15) | 64;
    bytes[8] = (bytes[8] & 63) | 128;
    const hex = bytes.map((byte) => byte.toString(16).padStart(2, "0")).join("");
    return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-${hex.slice(12, 16)}-${hex.slice(16, 20)}-${hex.slice(20)}`;
  }

  function validateProject(document) {
    const errors = [];
    validateRoot(document, errors);
    if (errors.length > 0) return {ok: false, errors};
    validateSemantics(document, errors);
    return {ok: errors.length === 0, errors};
  }

  function validateRoot(document, errors) {
    if (!validateObject(document, ROOT_FIELDS, "project", errors)) return;
    if (document.format !== PROJECT_FORMAT) addError(errors, "project.format must equal HeroDefenseAnimationProject");
    if (document.project_version !== PROJECT_VERSION) {
      addError(errors, `project.project_version must equal ${PROJECT_VERSION}`);
    }
    validateNonEmptyString(document.project_id, "project.project_id", errors);
    if (typeof document.base_key !== "string" || !BASE_KEY_PATTERN.test(document.base_key)) {
      addError(errors, "project.base_key must match hero/<a-z0-9_>");
    }
    validateCanvas(document.canvas, errors);
    validateAssets(document.assets, errors);
    validateStates(document.states, document.canvas, errors);
  }

  function validateCanvas(canvas, errors) {
    if (!Array.isArray(canvas) || canvas.length !== 2) {
      addError(errors, "project.canvas must contain exactly two axes");
      return;
    }
    canvas.forEach((axis, index) => validateIntegerRange(axis, `project.canvas[${index}]`, 1, 2048, errors));
  }

  function validateAssets(assets, errors) {
    if (!isObject(assets)) {
      addError(errors, "project.assets must be an object");
      return;
    }
    Object.entries(assets).forEach(([assetId, asset]) => {
      const path = `project.assets.${assetId}`;
      validateNonEmptyString(assetId, `${path} id`, errors);
      if (!validateObject(asset, ASSET_FIELDS, path, errors)) return;
      if (typeof asset.entry !== "string" || !ASSET_ENTRY_PATTERN.test(asset.entry)) {
        addError(errors, `${path}.entry must be an assets/ POSIX-relative .png path`);
      }
      if (typeof asset.sha256 !== "string" || !SHA256_PATTERN.test(asset.sha256)) {
        addError(errors, `${path}.sha256 must be a lowercase SHA-256`);
      }
      validateIntegerRange(asset.width, `${path}.width`, 1, Number.MAX_SAFE_INTEGER, errors);
      validateIntegerRange(asset.height, `${path}.height`, 1, Number.MAX_SAFE_INTEGER, errors);
      if (asset.kind !== "body" && asset.kind !== "effect") addError(errors, `${path}.kind must be body or effect`);
      validateNonEmptyString(asset.source_state, `${path}.source_state`, errors);
      validateIntegerRange(asset.source_index, `${path}.source_index`, 0, Number.MAX_SAFE_INTEGER, errors);
    });
  }

  function validateStates(states, canvas, errors) {
    if (!isObject(states)) {
      addError(errors, "project.states must be an object");
      return;
    }
    Object.entries(states).forEach(([stateName, state]) => {
      const path = `project.states.${stateName}`;
      validateNonEmptyString(stateName, `${path} name`, errors);
      if (!validateObject(state, STATE_FIELDS, path, errors)) return;
      if (typeof state.loop !== "boolean") addError(errors, `${path}.loop must be boolean`);
      if (typeof state.hide_hp !== "boolean") addError(errors, `${path}.hide_hp must be boolean`);
      validateCanvasExt(state.canvas_ext, canvas, `${path}.canvas_ext`, errors);
      if (!ORDERS.includes(state.vfx_overlay_order)) addError(errors, `${path}.vfx_overlay_order is invalid`);
      validateColumns(state.columns, path, errors);
      validateEvents(state.events, path, errors);
      validateEffectRows(state.effect_rows, path, errors);
    });
  }

  function validateCanvasExt(canvasExt, canvas, path, errors) {
    if (!Array.isArray(canvasExt) || canvasExt.length !== 3) {
      addError(errors, `${path} must contain exactly left, right, and top extensions`);
      return;
    }
    const allowed = extensionStepsForCanvas(canvas);
    canvasExt.forEach((amount, index) => {
      if (!Number.isInteger(amount) || !allowed.includes(amount)) {
        addError(errors, `${path}[${index}] must be one of ${allowed.join(",")}`);
      }
    });
  }

  function validateColumns(columns, statePath, errors) {
    if (!Array.isArray(columns)) {
      addError(errors, `${statePath}.columns must be an array`);
      return;
    }
    columns.forEach((column, index) => {
      const path = `${statePath}.columns[${index}]`;
      if (!validateObject(column, COLUMN_FIELDS, path, errors)) return;
      validateNonEmptyString(column.id, `${path}.id`, errors);
      validateNonEmptyString(column.asset_id, `${path}.asset_id`, errors);
      validateNumberRange(column.duration, `${path}.duration`, 0.001, 60, errors);
      validateTransform(column.transform, `${path}.transform`, errors);
    });
  }

  function validateEvents(events, statePath, errors) {
    if (!Array.isArray(events)) {
      addError(errors, `${statePath}.events must be an array`);
      return;
    }
    events.forEach((event, index) => {
      const path = `${statePath}.events[${index}]`;
      if (!validateObject(event, EVENT_FIELDS, path, errors)) return;
      validateNonEmptyString(event.id, `${path}.id`, errors);
      validateNonEmptyString(event.column_id, `${path}.column_id`, errors);
      validateTrimmedName(event.name, `${path}.name`, errors);
    });
  }

  function validateEffectRows(rows, statePath, errors) {
    if (!Array.isArray(rows)) {
      addError(errors, `${statePath}.effect_rows must be an array`);
      return;
    }
    rows.forEach((row, rowIndex) => {
      const path = `${statePath}.effect_rows[${rowIndex}]`;
      if (!validateObject(row, EFFECT_ROW_FIELDS, path, errors)) return;
      validateNonEmptyString(row.id, `${path}.id`, errors);
      validateTrimmedName(row.name, `${path}.name`, errors);
      if (!OUTPUTS.includes(row.output)) addError(errors, `${path}.output is invalid`);
      if (!ORDERS.includes(row.embedded_order)) addError(errors, `${path}.embedded_order is invalid`);
      if (typeof row.vfx_id !== "string" || !VFX_ID_PATTERN.test(row.vfx_id)) {
        addError(errors, `${path}.vfx_id must be empty or <a-z0-9_>`);
      }
      validateStamps(row.stamps, path, errors);
    });
  }

  function validateStamps(stamps, rowPath, errors) {
    if (!Array.isArray(stamps)) {
      addError(errors, `${rowPath}.stamps must be an array`);
      return;
    }
    stamps.forEach((stamp, stampIndex) => {
      const path = `${rowPath}.stamps[${stampIndex}]`;
      if (!validateObject(stamp, STAMP_FIELDS, path, errors)) return;
      validateNonEmptyString(stamp.id, `${path}.id`, errors);
      validateNonEmptyString(stamp.column_id, `${path}.column_id`, errors);
      validateNonEmptyString(stamp.asset_id, `${path}.asset_id`, errors);
      validateTransform(stamp.transform, `${path}.transform`, errors);
    });
  }

  function validateTransform(transform, path, errors) {
    if (!validateObject(transform, TRANSFORM_FIELDS, path, errors)) return;
    validateNumberRange(transform.x, `${path}.x`, -8192, 8192, errors);
    validateNumberRange(transform.y, `${path}.y`, -8192, 8192, errors);
    validateNumberRange(transform.scale_x, `${path}.scale_x`, 0.05, 8, errors);
    validateNumberRange(transform.scale_y, `${path}.scale_y`, 0.05, 8, errors);
    validateNumberRange(transform.opacity, `${path}.opacity`, 0, 1, errors);
  }

  function validateSemantics(document, errors) {
    const ids = new Set();
    Object.keys(document.assets).forEach((assetId) => registerId(assetId, `asset ${assetId}`, ids, errors));
    Object.entries(document.states).forEach(([stateName, state]) => {
      if (state.columns.length === 0) addError(errors, `state ${stateName} must have at least one column`);
      const expectedCanvas = physicalCanvas(document.canvas, state.canvas_ext);
      const columnIds = new Set();
      state.columns.forEach((column) => {
        registerId(column.id, `column ${column.id}`, ids, errors);
        columnIds.add(column.id);
        const asset = document.assets[column.asset_id];
        if (!asset) addError(errors, `column ${column.id} references missing asset ${column.asset_id}`);
        else if (asset.kind !== "body") addError(errors, `column ${column.id} must reference a body asset`);
        else if (asset.width !== expectedCanvas[0] || asset.height !== expectedCanvas[1]) {
          addError(errors, `column ${column.id} body asset must be ${expectedCanvas[0]}x${expectedCanvas[1]}`);
        }
      });
      state.events.forEach((event) => {
        registerId(event.id, `event ${event.id}`, ids, errors);
        if (!columnIds.has(event.column_id)) {
          addError(errors, `event ${event.id} references a column outside state ${stateName}`);
        }
      });
      state.effect_rows.forEach((row) => {
        registerId(row.id, `effect row ${row.id}`, ids, errors);
        if (row.output === "embedded" && row.vfx_id !== "") {
          addError(errors, `embedded effect row ${row.id} must have an empty vfx_id`);
        }
        if (row.output === "vfx" && row.vfx_id === "") {
          addError(errors, `vfx effect row ${row.id} must have a vfx_id`);
        }
        row.stamps.forEach((stamp) => {
          registerId(stamp.id, `stamp ${stamp.id}`, ids, errors);
          if (!columnIds.has(stamp.column_id)) {
            addError(errors, `stamp ${stamp.id} references a column outside state ${stateName}`);
          }
          const asset = document.assets[stamp.asset_id];
          if (!asset) addError(errors, `stamp ${stamp.id} references missing asset ${stamp.asset_id}`);
          else if (asset.kind !== "body" && asset.kind !== "effect") {
            addError(errors, `stamp ${stamp.id} references an invalid asset kind`);
          }
        });
      });
    });
  }

  function buildSelfKeys(state) {
    const hasTransform = state.columns.some((column) => {
      const transform = column.transform;
      return transform.x !== 0 || transform.y !== 0 || transform.scale_x !== 1
        || transform.scale_y !== 1 || transform.opacity !== 1;
    });
    if (!hasTransform) return [];
    return state.columns.map((column, at) => ({
      at,
      dx: column.transform.x,
      dy: column.transform.y,
      sx: column.transform.scale_x,
      sy: column.transform.scale_y,
      alpha: column.transform.opacity,
    }));
  }

  function collectVfxIds(document, stateName, checkedRowIds) {
    const state = document && document.states && document.states[stateName];
    if (!state || !Array.isArray(state.effect_rows) || !Array.isArray(checkedRowIds)) return [];
    const selected = new Set(checkedRowIds);
    const vfxIds = [];
    const seen = new Set();
    state.effect_rows.forEach((row) => {
      if (selected.has(row.id) && row.output === "vfx" && row.vfx_id && !seen.has(row.vfx_id)) {
        seen.add(row.vfx_id);
        vfxIds.push(row.vfx_id);
      }
    });
    return vfxIds;
  }

  function validateObject(value, fields, path, errors) {
    if (!isObject(value)) {
      addError(errors, `${path} must be an object`);
      return false;
    }
    fields.forEach((field) => {
      if (!Object.hasOwn(value, field)) addError(errors, `${path}.${field} is required`);
    });
    Object.keys(value).forEach((field) => {
      if (!fields.includes(field)) addError(errors, `${path}.${field} is not allowed`);
    });
    return true;
  }

  function validateTrimmedName(value, path, errors) {
    if (typeof value !== "string" || value.length < 1 || value.length > 80 || value.trim() !== value) {
      addError(errors, `${path} must be a trimmed string of 1..80 characters`);
    }
  }

  function validateNonEmptyString(value, path, errors) {
    if (typeof value !== "string" || value.length === 0) addError(errors, `${path} must be a non-empty string`);
  }

  function validateIntegerRange(value, path, minimum, maximum, errors) {
    if (!Number.isInteger(value) || value < minimum || value > maximum) {
      addError(errors, `${path} must be an integer in ${minimum}..${maximum}`);
    }
  }

  function validateNumberRange(value, path, minimum, maximum, errors) {
    if (typeof value !== "number" || !Number.isFinite(value) || value < minimum || value > maximum) {
      addError(errors, `${path} must be a number in ${minimum}..${maximum}`);
    }
  }

  function registerId(id, label, ids, errors) {
    if (ids.has(id)) addError(errors, `duplicate id ${id} at ${label}`);
    ids.add(id);
  }

  function isObject(value) {
    return value !== null && typeof value === "object" && !Array.isArray(value);
  }

  function clone(value) {
    return JSON.parse(JSON.stringify(value));
  }

  function addError(errors, message) {
    errors.push(message);
  }

  return Object.freeze({
    DEFAULT_TRANSFORM,
    buildSelfKeys,
    collectVfxIds,
    createProject,
    extensionStepsForCanvas,
    physicalCanvas,
    upgradeProject,
    validateProject,
  });
}));
