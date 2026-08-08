"use strict";

(function exposeProjectCommands(root, factory) {
  const projectModel = typeof module === "object" && module.exports
    ? require("../shared/project-model")
    : root.FrameTunerProjectModel;
  const api = factory(projectModel, root);
  if (typeof module === "object" && module.exports) {
    module.exports = api;
    return;
  }
  root.FrameTunerProjectCommands = api;
}(globalThis, function createProjectCommands(ProjectModel, root) {
  const ASSET_FIELDS = Object.freeze([
    "entry", "sha256", "width", "height", "kind", "source_state", "source_index",
  ]);
  const TRANSFORM_FIELDS = Object.freeze(["x", "y", "scale_x", "scale_y", "opacity"]);
  const STATE_SETTING_FIELDS = Object.freeze(["loop", "hide_hp", "vfx_overlay_order"]);
  const EFFECT_SETTING_FIELDS = Object.freeze([
    "name", "output", "embedded_order", "vfx_id",
  ]);
  const SAFE_STATE = /^[A-Za-z0-9_]+$/;
  const GENERIC_DEFAULT_DURATION = 0.0625;
  const HERO_ACTION_DEFAULTS = Object.freeze({
    idle_down: Object.freeze({loop: true, duration: 0.08}),
    combat_idle: Object.freeze({loop: true, duration: 0.08}),
    combat_idle_left: Object.freeze({loop: true, duration: 0.08}),
    walk: Object.freeze({loop: true, duration: 0.05}),
    walk_left: Object.freeze({loop: true, duration: 0.05}),
    walk_up: Object.freeze({loop: true, duration: 0.05}),
    walk_down: Object.freeze({loop: true, duration: 0.05}),
    attack: Object.freeze({loop: false, duration: 0.04}),
    attack_left: Object.freeze({loop: false, duration: 0.04}),
    die: Object.freeze({loop: false, duration: 0.06}),
    die_left: Object.freeze({loop: false, duration: 0.06}),
  });
  const HERO_ACTION_STATES = Object.freeze(Object.keys(HERO_ACTION_DEFAULTS));

  if (!ProjectModel || typeof ProjectModel.validateProject !== "function") {
    throw new Error("FrameTunerProjectModel is required");
  }

  function mergeImportedAssets(document, assetPatch) {
    assertValidProject(document);
    assertPlainObject(assetPatch, "assetPatch");
    const result = clone(document);
    Object.entries(assetPatch).forEach(([assetId, metadata]) => {
      assertNonEmptyString(assetId, "asset id");
      assertExactFields(metadata, ASSET_FIELDS, `assetPatch.${assetId}`);
      const copy = clone(metadata);
      if (Object.hasOwn(result.assets, assetId)) {
        if (!ASSET_FIELDS.every((field) => result.assets[assetId][field] === copy[field])) {
          throw new Error(`asset ${assetId} conflicts with existing metadata`);
        }
        return;
      }
      result.assets[assetId] = copy;
    });
    return finalize(result);
  }

  function appendBodyAssets(document, stateName, assetIds, options = {}) {
    assertValidProject(document);
    assertStateName(stateName);
    assertStringArray(assetIds, "assetIds", {allowDuplicates: true, nonEmpty: true});
    assertOptions(options, ["duration", "loop", "canvasExt", "idFactory"]);
    const duration = options.duration === undefined
      ? defaultDurationForState(stateName)
      : options.duration;
    assertNumberRange(duration, "duration", 0.001, 60);
    if (options.loop !== undefined && typeof options.loop !== "boolean") {
      throw new TypeError("options.loop must be boolean");
    }
    const existingState = document.states[stateName];
    const canvasExt = options.canvasExt === undefined
      ? (existingState ? existingState.canvas_ext.slice() : [0, 0, 0])
      : validateCanvasExt(document.canvas, options.canvasExt);
    if (existingState && options.canvasExt !== undefined
        && !sameArray(existingState.canvas_ext, canvasExt)) {
      throw new Error("options.canvasExt cannot change an existing state's canvas extension");
    }
    assetIds.forEach((assetId) => {
      const metadata = document.assets[assetId];
      if (!metadata) throw new Error(`asset ${assetId} does not exist`);
      if (metadata.kind !== "body") throw new Error(`asset ${assetId} is not a body asset`);
    });
    const idFactory = resolveIdFactory(options.idFactory);
    const result = clone(document);
    const exists = Object.hasOwn(result.states, stateName);
    if (!exists) {
      result.states[stateName] = {
        loop: options.loop === undefined
          ? defaultLoopForState(stateName)
          : options.loop,
        hide_hp: canvasExt.some((amount) => amount > 0),
        canvas_ext: canvasExt,
        vfx_overlay_order: "above",
        columns: [],
        events: [],
        effect_rows: [],
      };
    } else if (options.loop !== undefined) {
      throw new Error("options.loop is only valid when creating a state");
    }
    assetIds.forEach((assetId) => {
      result.states[stateName].columns.push({
        id: nextId(idFactory, "column"),
        asset_id: assetId,
        duration,
        transform: defaultTransform(),
      });
    });
    return finalize(result);
  }

  function validateCanvasExt(canvas, value) {
    try {
      ProjectModel.physicalCanvas(canvas, value);
    } catch (error) {
      throw new RangeError(`options.canvasExt is invalid: ${error.message}`);
    }
    return value.slice();
  }

  function sameArray(left, right) {
    return left.length === right.length && left.every((value, index) => value === right[index]);
  }

  function addEffectRow(document, stateName, settings = {}, options = {}) {
    assertValidProject(document);
    const state = requireState(document, stateName);
    assertPlainObject(settings, "settings");
    assertAllowedFields(settings, EFFECT_SETTING_FIELDS, "settings");
    assertOptions(options, ["idFactory"]);
    const row = {
      id: nextId(resolveIdFactory(options.idFactory), "row"),
      name: settings.name === undefined ? "新特效行" : settings.name,
      output: settings.output === undefined ? "embedded" : settings.output,
      embedded_order: settings.embedded_order === undefined ? "above" : settings.embedded_order,
      vfx_id: settings.vfx_id === undefined ? "" : settings.vfx_id,
      stamps: [],
    };
    if (row.output === "embedded") row.vfx_id = "";
    const result = clone(document);
    result.states[stateName].effect_rows.push(row);
    void state;
    return finalize(result);
  }

  function updateEffectRow(document, stateName, rowId, changedPatch) {
    assertValidProject(document);
    const state = requireState(document, stateName);
    const row = requireRow(state, rowId);
    assertPlainObject(changedPatch, "changedPatch");
    assertAllowedFields(changedPatch, EFFECT_SETTING_FIELDS, "changedPatch");
    if (Object.keys(changedPatch).length === 0) return clone(document);
    const effectiveOutput = changedPatch.output === undefined ? row.output : changedPatch.output;
    if (effectiveOutput === "embedded"
        && Object.hasOwn(changedPatch, "vfx_id")
        && changedPatch.vfx_id !== "") {
      throw new Error("embedded effect rows require an empty vfx_id");
    }
    const result = clone(document);
    const target = requireRow(result.states[stateName], row.id);
    Object.entries(changedPatch).forEach(([field, value]) => {
      target[field] = value;
    });
    if (target.output === "embedded") target.vfx_id = "";
    return finalize(result);
  }

  function removeEffectRow(document, stateName, rowId) {
    assertValidProject(document);
    const state = requireState(document, stateName);
    const row = requireRow(state, rowId);
    const result = clone(document);
    const rows = result.states[stateName].effect_rows;
    rows.splice(state.effect_rows.indexOf(row), 1);
    return finalize(result);
  }

  function placeStamp(document, stateName, rowId, columnId, assetId, options = {}) {
    assertValidProject(document);
    const state = requireState(document, stateName);
    const row = requireRow(state, rowId);
    requireColumn(state, columnId);
    const metadata = document.assets[assetId];
    if (!metadata) throw new Error(`asset ${assetId} does not exist`);
    if (metadata.kind !== "body" && metadata.kind !== "effect") {
      throw new Error(`asset ${assetId} cannot be stamped`);
    }
    if (row.stamps.some((stamp) => stamp.column_id === columnId)) {
      throw new Error(`row ${rowId} already has a stamp in column ${columnId}`);
    }
    assertOptions(options, ["idFactory", "transform"]);
    const stampTransform = options.transform === undefined
      ? defaultTransform()
      : validateTransform(options.transform);
    const result = clone(document);
    requireRow(result.states[stateName], rowId).stamps.push({
      id: nextId(resolveIdFactory(options.idFactory), "stamp"),
      column_id: columnId,
      asset_id: assetId,
      transform: stampTransform,
    });
    return finalize(result);
  }

  function removeSelections(document, stateName, selections) {
    assertValidProject(document);
    const state = requireState(document, stateName);
    const tokens = uniqueSelections(selections);
    const bodyIds = new Set();
    const stampKeys = new Set();
    tokens.forEach((token) => {
      if (token.kind === "body") {
        requireColumn(state, token.columnId);
        bodyIds.add(token.columnId);
        return;
      }
      const row = requireRow(state, token.rowId);
      const matches = row.stamps.filter((stamp) => stamp.column_id === token.columnId);
      if (matches.length !== 1) {
        throw new Error(`stamp ${token.rowId}/${token.columnId} is ${
          matches.length === 0 ? "missing" : "ambiguous"
        }`);
      }
      stampKeys.add(selectionKey(token));
    });
    if (state.columns.length - bodyIds.size < 1) {
      throw new Error("a state must retain at least one body column");
    }

    const result = clone(document);
    const target = result.states[stateName];
    target.columns = target.columns.filter((column) => !bodyIds.has(column.id));
    target.events = target.events.filter((event) => !bodyIds.has(event.column_id));
    target.effect_rows.forEach((row) => {
      row.stamps = row.stamps.filter((stamp) => (
        !bodyIds.has(stamp.column_id)
        && !stampKeys.has(selectionKey({
          kind: "stamp",
          rowId: row.id,
          columnId: stamp.column_id,
        }))
      ));
    });
    return finalize(result);
  }

  function duplicateColumns(document, stateName, columnIds, options = {}) {
    assertValidProject(document);
    const state = requireState(document, stateName);
    assertStringArray(columnIds, "columnIds", {allowDuplicates: true, nonEmpty: true});
    assertOptions(options, ["idFactory"]);
    const selectedIds = new Set(columnIds);
    selectedIds.forEach((columnId) => requireColumn(state, columnId));
    const selected = state.columns.filter((column) => selectedIds.has(column.id));
    const lastSelectedIndex = Math.max(...selected.map((column) => state.columns.indexOf(column)));
    const idFactory = resolveIdFactory(options.idFactory);
    const result = clone(document);
    const target = result.states[stateName];
    const duplicatedColumns = [];

    selected.forEach((sourceColumn) => {
      const newColumnId = nextId(idFactory, "column");
      duplicatedColumns.push({
        ...clone(sourceColumn),
        id: newColumnId,
      });
      state.events
        .filter((event) => event.column_id === sourceColumn.id)
        .forEach((event) => {
          target.events.push({
            ...clone(event),
            id: nextId(idFactory, "event"),
            column_id: newColumnId,
          });
        });
      state.effect_rows.forEach((sourceRow, rowIndex) => {
        sourceRow.stamps
          .filter((stamp) => stamp.column_id === sourceColumn.id)
          .forEach((stamp) => {
            target.effect_rows[rowIndex].stamps.push({
              ...clone(stamp),
              id: nextId(idFactory, "stamp"),
              column_id: newColumnId,
            });
          });
      });
    });
    target.columns.splice(lastSelectedIndex + 1, 0, ...duplicatedColumns);
    return finalize(result);
  }

  function moveColumns(document, stateName, columnIds, targetIndex) {
    assertValidProject(document);
    const state = requireState(document, stateName);
    assertStringArray(columnIds, "columnIds", {allowDuplicates: true, nonEmpty: true});
    const selectedIds = new Set(columnIds);
    selectedIds.forEach((columnId) => requireColumn(state, columnId));
    const selected = state.columns.filter((column) => selectedIds.has(column.id));
    const remaining = state.columns.filter((column) => !selectedIds.has(column.id));
    if (!Number.isInteger(targetIndex) || targetIndex < 0 || targetIndex > remaining.length) {
      throw new RangeError(`targetIndex must be in 0..${remaining.length}`);
    }
    const result = clone(document);
    result.states[stateName].columns = [
      ...remaining.slice(0, targetIndex),
      ...selected,
      ...remaining.slice(targetIndex),
    ].map(clone);
    return finalize(result);
  }

  function replaceSelectionAsset(document, selection, assetId) {
    assertValidProject(document);
    const token = validateSelection(selection);
    assertNonEmptyString(assetId, "assetId");
    const metadata = document.assets[assetId];
    if (!metadata) throw new Error(`asset ${assetId} does not exist`);
    const resolved = resolveSelection(document, token);
    if (token.kind === "body" && metadata.kind !== "body") {
      throw new Error("body columns can only use body assets");
    }
    const result = clone(document);
    if (token.kind === "body") {
      result.states[resolved.stateName].columns[resolved.index].asset_id = assetId;
    } else {
      result.states[resolved.stateName].effect_rows[resolved.rowIndex]
        .stamps[resolved.stampIndex].asset_id = assetId;
    }
    return finalize(result);
  }

  function setStateSettings(document, stateName, changedPatch) {
    assertValidProject(document);
    requireState(document, stateName);
    assertPlainObject(changedPatch, "changedPatch");
    assertAllowedFields(changedPatch, STATE_SETTING_FIELDS, "changedPatch");
    const result = clone(document);
    Object.entries(changedPatch).forEach(([field, value]) => {
      result.states[stateName][field] = value;
    });
    return finalize(result);
  }

  function resolveSelection(document, token) {
    const matches = [];
    Object.entries(document.states).forEach(([stateName, state]) => {
      if (token.kind === "body") {
        state.columns.forEach((column, index) => {
          if (column.id === token.columnId) matches.push({stateName, index});
        });
        return;
      }
      state.effect_rows.forEach((row, rowIndex) => {
        if (row.id !== token.rowId) return;
        row.stamps.forEach((stamp, stampIndex) => {
          if (stamp.column_id === token.columnId) {
            matches.push({stateName, rowIndex, stampIndex});
          }
        });
      });
    });
    if (matches.length !== 1) {
      throw new Error(`selection ${selectionKey(token)} is ${
        matches.length === 0 ? "missing" : "ambiguous"
      }`);
    }
    return matches[0];
  }

  function uniqueSelections(selections) {
    if (!Array.isArray(selections)) throw new TypeError("selections must be an array");
    const result = [];
    const seen = new Set();
    selections.forEach((selection) => {
      const token = validateSelection(selection);
      const key = selectionKey(token);
      if (seen.has(key)) return;
      seen.add(key);
      result.push(token);
    });
    return result;
  }

  function validateSelection(selection) {
    assertPlainObject(selection, "selection");
    if (selection.kind === "body") {
      assertExactFields(selection, ["kind", "columnId"], "selection");
      assertNonEmptyString(selection.columnId, "selection.columnId");
      return clone(selection);
    }
    if (selection.kind === "stamp") {
      assertExactFields(selection, ["kind", "rowId", "columnId"], "selection");
      assertNonEmptyString(selection.rowId, "selection.rowId");
      assertNonEmptyString(selection.columnId, "selection.columnId");
      return clone(selection);
    }
    throw new TypeError("selection.kind must be body or stamp");
  }

  function selectionKey(token) {
    return token.kind === "body"
      ? JSON.stringify(["body", token.columnId])
      : JSON.stringify(["stamp", token.rowId, token.columnId]);
  }

  function requireState(document, stateName) {
    assertStateName(stateName);
    const state = document.states[stateName];
    if (!state) throw new Error(`state ${stateName} does not exist`);
    return state;
  }

  function requireColumn(state, columnId) {
    assertNonEmptyString(columnId, "columnId");
    const matches = state.columns.filter((column) => column.id === columnId);
    if (matches.length !== 1) throw new Error(`column ${columnId} does not exist`);
    return matches[0];
  }

  function requireRow(state, rowId) {
    assertNonEmptyString(rowId, "rowId");
    const matches = state.effect_rows.filter((row) => row.id === rowId);
    if (matches.length !== 1) throw new Error(`effect row ${rowId} does not exist`);
    return matches[0];
  }

  function validateTransform(value) {
    assertExactFields(value, TRANSFORM_FIELDS, "transform");
    const copy = clone(value);
    assertNumberRange(copy.x, "transform.x", -8192, 8192);
    assertNumberRange(copy.y, "transform.y", -8192, 8192);
    assertNumberRange(copy.scale_x, "transform.scale_x", 0.05, 8);
    assertNumberRange(copy.scale_y, "transform.scale_y", 0.05, 8);
    assertNumberRange(copy.opacity, "transform.opacity", 0, 1);
    return copy;
  }

  function defaultTransform() {
    return clone(ProjectModel.DEFAULT_TRANSFORM);
  }

  function defaultDurationForState(stateName) {
    assertStateName(stateName);
    const settings = HERO_ACTION_DEFAULTS[stateName];
    return settings ? settings.duration : GENERIC_DEFAULT_DURATION;
  }

  function defaultLoopForState(stateName) {
    assertStateName(stateName);
    const settings = HERO_ACTION_DEFAULTS[stateName];
    return settings ? settings.loop : false;
  }

  function assertValidProject(document) {
    const validation = ProjectModel.validateProject(document);
    if (!validation.ok) {
      throw new Error(`invalid project: ${validation.errors.join("; ")}`);
    }
  }

  function finalize(document) {
    assertValidProject(document);
    return clone(document);
  }

  function assertStateName(value) {
    if (typeof value !== "string" || !SAFE_STATE.test(value)) {
      throw new TypeError("stateName must contain only letters, digits, or underscore");
    }
  }

  function assertOptions(value, fields) {
    assertPlainObject(value, "options");
    assertAllowedFields(value, fields, "options");
  }

  function assertAllowedFields(value, fields, label) {
    Object.keys(value).forEach((field) => {
      if (!fields.includes(field)) throw new TypeError(`${label}.${field} is not allowed`);
    });
  }

  function assertExactFields(value, fields, label) {
    assertPlainObject(value, label);
    assertAllowedFields(value, fields, label);
    fields.forEach((field) => {
      if (!Object.hasOwn(value, field)) throw new TypeError(`${label}.${field} is required`);
    });
  }

  function assertPlainObject(value, label) {
    if (value === null || typeof value !== "object" || Array.isArray(value)) {
      throw new TypeError(`${label} must be an object`);
    }
  }

  function assertStringArray(value, label, {allowDuplicates, nonEmpty}) {
    if (!Array.isArray(value) || (nonEmpty && value.length === 0)
        || value.some((item) => typeof item !== "string" || item.length === 0)) {
      throw new TypeError(`${label} must be a non-empty string array`);
    }
    if (!allowDuplicates && new Set(value).size !== value.length) {
      throw new TypeError(`${label} must not contain duplicates`);
    }
  }

  function assertNonEmptyString(value, label) {
    if (typeof value !== "string" || value.length === 0) {
      throw new TypeError(`${label} must be a non-empty string`);
    }
  }

  function assertNumberRange(value, label, minimum, maximum) {
    if (typeof value !== "number" || !Number.isFinite(value)
        || value < minimum || value > maximum) {
      throw new RangeError(`${label} must be in ${minimum}..${maximum}`);
    }
  }

  function resolveIdFactory(idFactory) {
    if (idFactory === undefined) return defaultIdFactory;
    if (typeof idFactory !== "function") throw new TypeError("idFactory must be a function");
    return idFactory;
  }

  function defaultIdFactory(prefix) {
    const uuid = root.crypto && typeof root.crypto.randomUUID === "function"
      ? root.crypto.randomUUID()
      : `${Date.now().toString(36)}-${Math.random().toString(36).slice(2)}`;
    return `${prefix}-${uuid}`;
  }

  function nextId(idFactory, prefix) {
    const value = idFactory(prefix);
    assertNonEmptyString(value, `${prefix} id`);
    return value.startsWith(`${prefix}-`) ? value : `${prefix}-${value}`;
  }

  function clone(value) {
    return JSON.parse(JSON.stringify(value));
  }

  return Object.freeze({
    HERO_ACTION_STATES,
    defaultDurationForState,
    defaultLoopForState,
    mergeImportedAssets,
    appendBodyAssets,
    addEffectRow,
    updateEffectRow,
    removeEffectRow,
    placeStamp,
    removeSelections,
    duplicateColumns,
    moveColumns,
    replaceSelectionAsset,
    setStateSettings,
  });
}));
