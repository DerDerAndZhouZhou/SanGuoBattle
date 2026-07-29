"use strict";

(function exposeTimelineModel(root, factory) {
  const projectModel = typeof module === "object" && module.exports
    ? require("./project-model")
    : root.FrameTunerProjectModel;
  const api = factory(projectModel);
  if (typeof module === "object" && module.exports) {
    module.exports = api;
    return;
  }
  root.FrameTunerTimelineModel = api;
}(globalThis, function createTimelineModel(ProjectModel) {
  const TRANSFORM_FIELDS = Object.freeze(["x", "y", "scale_x", "scale_y", "opacity"]);
  const TRANSFORM_RANGES = Object.freeze({
    x: [-8192, 8192],
    y: [-8192, 8192],
    scale_x: [0.05, 8],
    scale_y: [0.05, 8],
    opacity: [0, 1],
  });

  if (!ProjectModel || typeof ProjectModel.validateProject !== "function") {
    throw new Error("FrameTunerProjectModel is required");
  }

  function computeTimeline(columns, pixelsPerSecond) {
    if (!Array.isArray(columns)) throw new TypeError("columns must be an array");
    assertFiniteNumber(pixelsPerSecond, "pixelsPerSecond");
    if (pixelsPerSecond <= 0) throw new RangeError("pixelsPerSecond must be positive");

    let start = 0;
    const items = columns.map((column, index) => {
      if (!isObject(column)) throw new TypeError(`columns[${index}] must be an object`);
      assertNonEmptyString(column.id, `columns[${index}].id`);
      assertFiniteNumber(column.duration, `columns[${index}].duration`);
      if (column.duration <= 0) {
        throw new RangeError(`columns[${index}].duration must be positive`);
      }
      const end = start + column.duration;
      const item = {
        id: column.id,
        duration: column.duration,
        start,
        end,
        width: column.duration * pixelsPerSecond,
      };
      start = end;
      return item;
    });
    return {
      items,
      totalDuration: start,
      totalWidth: start * pixelsPerSecond,
    };
  }

  function selectionKey(token) {
    assertSelectionToken(token);
    return token.kind === "body"
      ? JSON.stringify(["body", token.columnId])
      : JSON.stringify(["stamp", token.rowId, token.columnId]);
  }

  function readMixedTransform(document, selections) {
    assertValidProject(document);
    const targets = resolveSelections(document, selections);
    if (targets.length === 0) {
      return Object.fromEntries(TRANSFORM_FIELDS.map((field) => [field, null]));
    }
    return Object.fromEntries(TRANSFORM_FIELDS.map((field) => {
      const first = targets[0].transform[field];
      const same = targets.every((target) => target.transform[field] === first);
      return [field, same ? first : "mixed"];
    }));
  }

  function applySelectionTransform(document, selections, changedPatch) {
    assertValidProject(document);
    const patchFields = validateTransformPatch(changedPatch);
    resolveSelections(document, selections);
    const result = cloneDocument(document);
    const targets = resolveSelections(result, selections);
    targets.forEach((target) => {
      patchFields.forEach((field) => {
        target.transform[field] = changedPatch[field];
      });
    });
    return finalizeMutation(result);
  }

  function applySelectedDuration(document, stateName, selections, duration) {
    assertValidProject(document);
    const state = requireState(document, stateName);
    assertDuration(duration);
    const targets = resolveSelections(document, selections);
    const selectedColumnIds = new Set();
    targets.forEach((target) => {
      if (target.stateName !== stateName) {
        throw new Error(`selection ${target.key} is outside state ${stateName}`);
      }
      selectedColumnIds.add(target.columnId);
    });
    selectedColumnIds.forEach((columnId) => requireColumn(state, columnId, stateName));

    const result = cloneDocument(document);
    result.states[stateName].columns.forEach((column) => {
      if (selectedColumnIds.has(column.id)) column.duration = duration;
    });
    return finalizeMutation(result);
  }

  function applyAllDuration(document, stateName, duration) {
    assertValidProject(document);
    requireState(document, stateName);
    assertDuration(duration);
    const result = cloneDocument(document);
    result.states[stateName].columns.forEach((column) => {
      column.duration = duration;
    });
    return finalizeMutation(result);
  }

  function addEvent(document, stateName, columnId, name, eventId) {
    assertValidProject(document);
    const state = requireState(document, stateName);
    requireColumn(state, columnId, stateName);
    assertEventName(name);
    assertNonEmptyString(eventId, "eventId");

    const result = cloneDocument(document);
    result.states[stateName].events.push({
      id: eventId,
      column_id: columnId,
      name,
    });
    return finalizeMutation(result);
  }

  function renameEvent(document, stateName, eventId, name) {
    assertValidProject(document);
    const state = requireState(document, stateName);
    assertEventName(name);
    requireEvent(state, eventId, stateName);

    const result = cloneDocument(document);
    requireEvent(result.states[stateName], eventId, stateName).name = name;
    return finalizeMutation(result);
  }

  function removeEvent(document, stateName, eventId) {
    assertValidProject(document);
    const state = requireState(document, stateName);
    const event = requireEvent(state, eventId, stateName);
    const eventIndex = state.events.indexOf(event);

    const result = cloneDocument(document);
    result.states[stateName].events.splice(eventIndex, 1);
    return finalizeMutation(result);
  }

  function moveEvent(document, stateName, eventId, targetColumnId) {
    assertValidProject(document);
    const state = requireState(document, stateName);
    requireEvent(state, eventId, stateName);
    requireColumn(state, targetColumnId, stateName);

    const result = cloneDocument(document);
    requireEvent(result.states[stateName], eventId, stateName).column_id = targetColumnId;
    return finalizeMutation(result);
  }

  function validateTransformPatch(changedPatch) {
    if (!isObject(changedPatch)) throw new TypeError("changedPatch must be an object");
    const fields = Object.keys(changedPatch);
    fields.forEach((field) => {
      if (!TRANSFORM_FIELDS.includes(field)) {
        throw new TypeError(`changedPatch.${field} is not allowed`);
      }
      const [minimum, maximum] = TRANSFORM_RANGES[field];
      assertNumberRange(changedPatch[field], `changedPatch.${field}`, minimum, maximum);
    });
    return fields;
  }

  function resolveSelections(document, selections) {
    if (!Array.isArray(selections)) throw new TypeError("selections must be an array");
    const targets = [];
    const seen = new Set();
    selections.forEach((token) => {
      const key = selectionKey(token);
      if (seen.has(key)) return;
      seen.add(key);
      targets.push(resolveSelection(document, token, key));
    });
    return targets;
  }

  function resolveSelection(document, token, key) {
    const matches = [];
    Object.entries(document.states).forEach(([stateName, state]) => {
      if (token.kind === "body") {
        state.columns.forEach((column) => {
          if (column.id === token.columnId) {
            matches.push({
              key,
              kind: "body",
              stateName,
              columnId: column.id,
              transform: column.transform,
            });
          }
        });
        return;
      }
      state.effect_rows.forEach((row) => {
        if (row.id !== token.rowId) return;
        row.stamps.forEach((stamp) => {
          if (stamp.column_id === token.columnId) {
            matches.push({
              key,
              kind: "stamp",
              stateName,
              columnId: stamp.column_id,
              rowId: row.id,
              transform: stamp.transform,
            });
          }
        });
      });
    });
    if (matches.length === 0) throw new Error(`selection ${key} does not exist`);
    if (matches.length > 1) throw new Error(`selection ${key} is ambiguous`);
    return matches[0];
  }

  function assertSelectionToken(token) {
    if (!isObject(token)) throw new TypeError("selection token must be an object");
    if (token.kind === "body") {
      assertExactFields(token, ["kind", "columnId"], "body selection");
      assertNonEmptyString(token.columnId, "body selection columnId");
      return;
    }
    if (token.kind === "stamp") {
      assertExactFields(token, ["kind", "rowId", "columnId"], "stamp selection");
      assertNonEmptyString(token.rowId, "stamp selection rowId");
      assertNonEmptyString(token.columnId, "stamp selection columnId");
      return;
    }
    throw new TypeError("selection kind must be body or stamp");
  }

  function assertExactFields(value, expectedFields, label) {
    const actualFields = Object.keys(value);
    if (actualFields.length !== expectedFields.length
      || actualFields.some((field) => !expectedFields.includes(field))) {
      throw new TypeError(`${label} has invalid fields`);
    }
  }

  function requireState(document, stateName) {
    assertNonEmptyString(stateName, "stateName");
    if (!Object.hasOwn(document.states, stateName)) {
      throw new Error(`state ${stateName} does not exist`);
    }
    return document.states[stateName];
  }

  function requireColumn(state, columnId, stateName) {
    assertNonEmptyString(columnId, "columnId");
    const matches = state.columns.filter((column) => column.id === columnId);
    if (matches.length !== 1) {
      throw new Error(`column ${columnId} does not belong to state ${stateName}`);
    }
    return matches[0];
  }

  function requireEvent(state, eventId, stateName) {
    assertNonEmptyString(eventId, "eventId");
    const matches = state.events.filter((event) => event.id === eventId);
    if (matches.length !== 1) {
      throw new Error(`event ${eventId} does not belong to state ${stateName}`);
    }
    return matches[0];
  }

  function assertDuration(duration) {
    assertNumberRange(duration, "duration", 0.001, 60);
  }

  function assertEventName(name) {
    if (typeof name !== "string" || name.length < 1 || name.length > 80 || name.trim() !== name) {
      throw new TypeError("event name must be a trimmed string of 1..80 characters");
    }
  }

  function assertValidProject(document) {
    const validation = ProjectModel.validateProject(document);
    if (!validation.ok) {
      throw new Error(`invalid project: ${validation.errors.join("; ")}`);
    }
  }

  function finalizeMutation(document) {
    const validation = ProjectModel.validateProject(document);
    if (!validation.ok) {
      throw new Error(`mutation produced invalid project: ${validation.errors.join("; ")}`);
    }
    return document;
  }

  function cloneDocument(document) {
    return JSON.parse(JSON.stringify(document));
  }

  function assertNumberRange(value, label, minimum, maximum) {
    assertFiniteNumber(value, label);
    if (value < minimum || value > maximum) {
      throw new RangeError(`${label} must be in ${minimum}..${maximum}`);
    }
  }

  function assertFiniteNumber(value, label) {
    if (typeof value !== "number" || !Number.isFinite(value)) {
      throw new TypeError(`${label} must be a finite number`);
    }
  }

  function assertNonEmptyString(value, label) {
    if (typeof value !== "string" || value.length === 0) {
      throw new TypeError(`${label} must be a non-empty string`);
    }
  }

  function isObject(value) {
    return value !== null && typeof value === "object" && !Array.isArray(value);
  }

  return Object.freeze({
    computeTimeline,
    selectionKey,
    readMixedTransform,
    applySelectionTransform,
    applySelectedDuration,
    applyAllDuration,
    addEvent,
    renameEvent,
    removeEvent,
    moveEvent,
  });
}));
