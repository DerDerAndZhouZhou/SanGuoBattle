"use strict";

(function exposeEditorStore(root, factory) {
  const commonJs = typeof module === "object" && module.exports;
  const projectModel = commonJs
    ? require("../shared/project-model")
    : root.FrameTunerProjectModel;
  const timelineModel = commonJs
    ? require("../shared/timeline-model")
    : root.FrameTunerTimelineModel;
  const api = factory(projectModel, timelineModel);
  if (commonJs) {
    module.exports = api;
    return;
  }
  root.FrameTunerEditorStore = api;
}(globalThis, function createEditorStoreModule(ProjectModel, TimelineModel) {
  if (!ProjectModel || typeof ProjectModel.validateProject !== "function") {
    throw new Error("FrameTunerProjectModel is required");
  }
  if (!TimelineModel || typeof TimelineModel.selectionKey !== "function") {
    throw new Error("FrameTunerTimelineModel is required");
  }

  function createEditorStore(document, options = {}) {
    if (!isObject(options)) throw new TypeError("options must be an object");
    if (options.dirty !== undefined && typeof options.dirty !== "boolean") {
      throw new TypeError("options.dirty must be boolean");
    }
    const state = {
      document: null,
      currentState: null,
      selection: [],
      anchor: null,
      checkedVfxRowIds: [],
      dirty: false,
    };
    installDocument(document, options.currentState, options.dirty === true);

    function getState() {
      return {
        document: clone(state.document),
        currentState: state.currentState,
        selection: state.selection.map(cloneToken),
        selectionKeys: state.selection.map((token) => TimelineModel.selectionKey(token)),
        anchor: state.anchor === null ? null : cloneToken(state.anchor),
        checkedVfxRowIds: state.checkedVfxRowIds.slice(),
        dirty: state.dirty,
      };
    }

    function getTimeline(pixelsPerSecond) {
      const columns = state.currentState === null
        ? []
        : state.document.states[state.currentState].columns;
      return TimelineModel.computeTimeline(columns, pixelsPerSecond);
    }

    function getMixedTransform() {
      return TimelineModel.readMixedTransform(state.document, state.selection);
    }

    function changeState(stateName) {
      requireStateName(stateName);
      state.currentState = stateName;
      clearTransientState();
      return getState();
    }

    function select(token, modifiers = {}) {
      if (!isObject(modifiers)) throw new TypeError("modifiers must be an object");
      const target = requireSelectableToken(token);
      const additive = modifiers.ctrlKey === true || modifiers.metaKey === true;
      const wantsRange = modifiers.shiftKey === true;

      if (wantsRange && state.anchor !== null && sameLogicalRow(state.anchor, target)) {
        const range = selectionRange(state.anchor, target);
        state.selection = additive ? unionTokens(state.selection, range) : range;
        return getState();
      }
      if (wantsRange) {
        state.selection = [target];
        state.anchor = target;
        return getState();
      }
      if (additive) {
        const key = TimelineModel.selectionKey(target);
        const existingIndex = state.selection.findIndex(
          (selected) => TimelineModel.selectionKey(selected) === key,
        );
        if (existingIndex === -1) state.selection.push(target);
        else state.selection.splice(existingIndex, 1);
        state.anchor = target;
        return getState();
      }
      state.selection = [target];
      state.anchor = target;
      return getState();
    }

    function boxSelect(tokens, boxOptions = {}) {
      if (!Array.isArray(tokens)) throw new TypeError("box selection must be an array");
      if (!isObject(boxOptions)) throw new TypeError("box options must be an object");
      const selected = uniqueTokens(tokens.map(requireSelectableToken));
      state.selection = boxOptions.additive === true
        ? unionTokens(state.selection, selected)
        : selected;
      state.anchor = null;
      return getState();
    }

    function clearSelection() {
      state.selection = [];
      state.anchor = null;
      return getState();
    }

    function setCheckedVfxRow(rowId, checked) {
      assertNonEmptyString(rowId, "rowId");
      if (typeof checked !== "boolean") throw new TypeError("checked must be boolean");
      const current = requireCurrentState();
      const matches = current.effect_rows.filter((row) => row.id === rowId);
      if (matches.length !== 1 || matches[0].output !== "vfx") {
        throw new Error(`row ${rowId} is not a current-state vfx row`);
      }
      const checkedIds = new Set(state.checkedVfxRowIds);
      if (checked) checkedIds.add(rowId);
      else checkedIds.delete(rowId);
      state.checkedVfxRowIds = current.effect_rows
        .filter((row) => row.output === "vfx" && checkedIds.has(row.id))
        .map((row) => row.id);
      return getState();
    }

    function applySelectionTransform(changedPatch) {
      commitMutation(TimelineModel.applySelectionTransform(
        state.document,
        state.selection,
        changedPatch,
      ));
      return getState();
    }

    function applySelectedDuration(duration) {
      requireCurrentState();
      commitMutation(TimelineModel.applySelectedDuration(
        state.document,
        state.currentState,
        state.selection,
        duration,
      ));
      return getState();
    }

    function applyAllDuration(duration) {
      requireCurrentState();
      commitMutation(TimelineModel.applyAllDuration(
        state.document,
        state.currentState,
        duration,
      ));
      return getState();
    }

    function addEvent(columnId, name, eventId) {
      requireCurrentState();
      commitMutation(TimelineModel.addEvent(
        state.document,
        state.currentState,
        columnId,
        name,
        eventId,
      ));
      return getState();
    }

    function renameEvent(eventId, name) {
      requireCurrentState();
      commitMutation(TimelineModel.renameEvent(
        state.document,
        state.currentState,
        eventId,
        name,
      ));
      return getState();
    }

    function removeEvent(eventId) {
      requireCurrentState();
      commitMutation(TimelineModel.removeEvent(
        state.document,
        state.currentState,
        eventId,
      ));
      return getState();
    }

    function moveEvent(eventId, targetColumnId) {
      requireCurrentState();
      commitMutation(TimelineModel.moveEvent(
        state.document,
        state.currentState,
        eventId,
        targetColumnId,
      ));
      return getState();
    }

    function replaceDocument(nextDocument, replaceOptions = {}) {
      if (!isObject(replaceOptions)) throw new TypeError("replace options must be an object");
      installDocument(nextDocument, replaceOptions.currentState);
      return getState();
    }

    function commitDocument(nextDocument, commitOptions = {}) {
      if (!isObject(commitOptions)) throw new TypeError("commit options must be an object");
      if (commitOptions.preserveTransient !== undefined
          && typeof commitOptions.preserveTransient !== "boolean") {
        throw new TypeError("preserveTransient must be boolean");
      }
      assertValidProject(nextDocument);
      const installed = clone(nextDocument);
      const stateNames = Object.keys(installed.states);
      let nextState = state.currentState;
      if (commitOptions.currentState !== undefined) {
        assertNonEmptyString(commitOptions.currentState, "currentState");
        if (!Object.hasOwn(installed.states, commitOptions.currentState)) {
          throw new Error(`state ${commitOptions.currentState} does not exist`);
        }
        nextState = commitOptions.currentState;
      } else if (nextState === null || !Object.hasOwn(installed.states, nextState)) {
        nextState = stateNames[0] || null;
      }

      let nextSelection = [];
      let nextAnchor = null;
      let nextChecked = [];
      if (commitOptions.preserveTransient === true && nextState !== null) {
        nextSelection = state.selection
          .filter((token) => selectableIn(installed, nextState, token))
          .map(cloneToken);
        nextAnchor = state.anchor !== null
          && selectableIn(installed, nextState, state.anchor)
          ? cloneToken(state.anchor)
          : null;
        const current = installed.states[nextState];
        const allowedChecks = new Set(current.effect_rows
          .filter((row) => row.output === "vfx")
          .map((row) => row.id));
        nextChecked = state.checkedVfxRowIds.filter((rowId) => allowedChecks.has(rowId));
      }

      state.document = installed;
      state.currentState = nextState;
      state.selection = nextSelection;
      state.anchor = nextAnchor;
      state.checkedVfxRowIds = nextChecked;
      state.dirty = true;
      return getState();
    }

    function markSaved(canonicalDocument) {
      if (canonicalDocument !== undefined) {
        installDocument(canonicalDocument, state.currentState);
      } else {
        state.dirty = false;
      }
      return getState();
    }

    function installDocument(nextDocument, preferredState, dirty = false) {
      assertValidProject(nextDocument);
      const installed = clone(nextDocument);
      const stateNames = Object.keys(installed.states);
      state.document = installed;
      state.currentState = typeof preferredState === "string"
        && Object.hasOwn(installed.states, preferredState)
        ? preferredState
        : stateNames[0] || null;
      state.dirty = dirty;
      clearTransientState();
    }

    function clearTransientState() {
      state.selection = [];
      state.anchor = null;
      state.checkedVfxRowIds = [];
    }

    function commitMutation(nextDocument) {
      state.document = nextDocument;
      state.dirty = true;
    }

    function requireCurrentState() {
      if (state.currentState === null) throw new Error("the project has no current state");
      return state.document.states[state.currentState];
    }

    function requireStateName(stateName) {
      assertNonEmptyString(stateName, "stateName");
      if (!Object.hasOwn(state.document.states, stateName)) {
        throw new Error(`state ${stateName} does not exist`);
      }
    }

    function requireSelectableToken(token) {
      const copy = cloneToken(token);
      TimelineModel.selectionKey(copy);
      const current = requireCurrentState();
      if (copy.kind === "body") {
        const matches = current.columns.filter((column) => column.id === copy.columnId);
        if (matches.length !== 1) {
          throw new Error(`body column ${copy.columnId} is not selectable in the current state`);
        }
        return copy;
      }
      const rowMatches = current.effect_rows.filter((row) => row.id === copy.rowId);
      if (rowMatches.length !== 1) {
        throw new Error(`stamp row ${copy.rowId} is not selectable in the current state`);
      }
      const stampMatches = rowMatches[0].stamps.filter(
        (stamp) => stamp.column_id === copy.columnId,
      );
      if (stampMatches.length !== 1) {
        const reason = stampMatches.length === 0 ? "missing" : "ambiguous";
        throw new Error(`stamp ${copy.rowId}/${copy.columnId} is ${reason}`);
      }
      return copy;
    }

    function selectionRange(anchor, target) {
      const current = requireCurrentState();
      const columnIds = current.columns.map((column) => column.id);
      const anchorIndex = columnIds.indexOf(anchor.columnId);
      const targetIndex = columnIds.indexOf(target.columnId);
      if (anchorIndex === -1 || targetIndex === -1) {
        throw new Error("selection range references a missing column");
      }
      const first = Math.min(anchorIndex, targetIndex);
      const last = Math.max(anchorIndex, targetIndex);
      const rangeColumnIds = columnIds.slice(first, last + 1);
      if (anchor.kind === "body") {
        return rangeColumnIds.map((columnId) => ({kind: "body", columnId}));
      }
      const row = current.effect_rows.find((candidate) => candidate.id === anchor.rowId);
      return rangeColumnIds
        .filter((columnId) => row.stamps.some((stamp) => stamp.column_id === columnId))
        .map((columnId) => requireSelectableToken({
          kind: "stamp",
          rowId: anchor.rowId,
          columnId,
        }));
    }

    return Object.freeze({
      getState,
      getTimeline,
      getMixedTransform,
      changeState,
      select,
      boxSelect,
      clearSelection,
      setCheckedVfxRow,
      applySelectionTransform,
      applySelectedDuration,
      applyAllDuration,
      addEvent,
      renameEvent,
      removeEvent,
      moveEvent,
      commitDocument,
      replaceDocument,
      markSaved,
    });
  }

  function uniqueTokens(tokens) {
    const unique = [];
    const seen = new Set();
    tokens.forEach((token) => {
      const key = TimelineModel.selectionKey(token);
      if (seen.has(key)) return;
      seen.add(key);
      unique.push(cloneToken(token));
    });
    return unique;
  }

  function unionTokens(left, right) {
    return uniqueTokens([...left, ...right]);
  }

  function sameLogicalRow(left, right) {
    if (left.kind !== right.kind) return false;
    if (left.kind === "body") return true;
    return left.rowId === right.rowId;
  }

  function selectableIn(document, stateName, token) {
    let copy;
    try {
      copy = cloneToken(token);
      TimelineModel.selectionKey(copy);
    } catch {
      return false;
    }
    const current = document.states[stateName];
    if (!current) return false;
    if (copy.kind === "body") {
      return current.columns.filter((column) => column.id === copy.columnId).length === 1;
    }
    const rows = current.effect_rows.filter((row) => row.id === copy.rowId);
    return rows.length === 1
      && rows[0].stamps.filter((stamp) => stamp.column_id === copy.columnId).length === 1;
  }

  function cloneToken(token) {
    if (!isObject(token)) throw new TypeError("selection token must be an object");
    return {...token};
  }

  function assertValidProject(document) {
    const validation = ProjectModel.validateProject(document);
    if (!validation.ok) {
      throw new Error(`invalid project: ${validation.errors.join("; ")}`);
    }
  }

  function assertNonEmptyString(value, label) {
    if (typeof value !== "string" || value.length === 0) {
      throw new TypeError(`${label} must be a non-empty string`);
    }
  }

  function clone(value) {
    return JSON.parse(JSON.stringify(value));
  }

  function isObject(value) {
    return value !== null && typeof value === "object" && !Array.isArray(value);
  }

  return Object.freeze({createEditorStore});
}));
