(function attachFrameTunerModel(root, factory) {
  if (typeof module === "object" && module.exports) module.exports = factory();
  else root.FrameTunerModel = factory();
}(typeof globalThis !== "undefined" ? globalThis : this, function createFrameTunerModel() {
  "use strict";

  var FALLBACK_CONFIG = Object.freeze({
    stateWords: Object.freeze([
      "idle", "walk", "walk_up", "walk_down", "attack",
      "attack_up", "attack_down", "die", "cast",
    ]),
    defaultDur: 0.0625,
    stateDurations: Object.freeze({}),
    loopRules: Object.freeze({ exact: Object.freeze(["idle"]), prefix: Object.freeze(["walk"]) }),
  });
  var uidCounter = 0;

  function nextUid() {
    uidCounter += 1;
    return "frame-" + uidCounter.toString(36);
  }

  function isObject(value) {
    return value !== null && typeof value === "object" && !Array.isArray(value);
  }

  function clone(value) {
    return JSON.parse(JSON.stringify(value));
  }

  function normalizeConfig(config) {
    var source = isObject(config) ? config : FALLBACK_CONFIG;
    var stateWords = Array.isArray(source.stateWords)
      ? source.stateWords.filter(isSafeState)
      : Array.from(FALLBACK_CONFIG.stateWords);
    var defaultDur = Number(source.defaultDur);
    var rules = isObject(source.loopRules) ? source.loopRules : FALLBACK_CONFIG.loopRules;
    var stateDurations = {};
    if (isObject(source.stateDurations)) {
      Object.keys(source.stateDurations).forEach(function (state) {
        var total = Number(source.stateDurations[state]);
        if (isSafeState(state) && Number.isFinite(total) && total > 0) stateDurations[state] = total;
      });
    }
    return {
      stateWords: Array.from(new Set(stateWords.length ? stateWords : FALLBACK_CONFIG.stateWords)),
      defaultDur: Number.isFinite(defaultDur) && defaultDur > 0 ? defaultDur : FALLBACK_CONFIG.defaultDur,
      stateDurations: stateDurations,
      loopRules: {
        exact: Array.isArray(rules.exact) ? rules.exact.filter(function (value) {
          return typeof value === "string";
        }) : ["idle"],
        prefix: Array.isArray(rules.prefix) ? rules.prefix.filter(function (value) {
          return typeof value === "string";
        }) : ["walk"],
      },
    };
  }

  function isSafeRelativePath(value, allowEmpty) {
    if (typeof value !== "string") return false;
    if (value === "") return Boolean(allowEmpty);
    if (value.indexOf("\0") >= 0 || value.indexOf("\\") >= 0 || value.indexOf(":") >= 0) return false;
    if (value.charAt(0) === "/" || value.charAt(value.length - 1) === "/" || value.indexOf("//") >= 0) return false;
    return value.split("/").every(function (segment) {
      return segment.length > 0
        && segment !== "."
        && segment !== ".."
        && !/[\u0000-\u001f]/.test(segment);
    });
  }

  function isSafeBaseKey(value) {
    return isSafeRelativePath(value, false)
      && !value.toLowerCase().endsWith(".png")
      && !value.toLowerCase().endsWith(".json");
  }

  function isSafeState(value) {
    return typeof value === "string"
      && /^[A-Za-z0-9_]+$/.test(value)
      && value !== "__proto__"
      && value !== "constructor"
      && value !== "prototype"
      && !Object.prototype.hasOwnProperty.call(Object.prototype, value);
  }

  function defaultLoopForState(state, config) {
    var cfg = normalizeConfig(config);
    if (cfg.loopRules.exact.indexOf(state) >= 0) return true;
    return cfg.loopRules.prefix.some(function (prefix) {
      return state === prefix || state.indexOf(prefix + "_") === 0;
    });
  }

  function framePath(baseKey, state, img) {
    if (!isSafeBaseKey(baseKey)) throw new Error("base_key must be a safe path relative to art root");
    if (!isSafeState(state)) throw new Error("state must contain only letters, digits, or underscores");
    if (!Number.isInteger(img) || img < 0) throw new Error("img must be a non-negative integer");
    return baseKey + "_" + state + "_" + img + ".png";
  }

  function parsePngPath(relativePath, stateWords) {
    if (!isSafeRelativePath(relativePath, false) || !relativePath.endsWith(".png")) return null;
    var slash = relativePath.lastIndexOf("/");
    var directory = slash >= 0 ? relativePath.slice(0, slash) : "";
    var fileName = slash >= 0 ? relativePath.slice(slash + 1) : relativePath;
    var numbered = /^(.*)_([0-9]+)\.png$/.exec(fileName);
    if (!numbered) return null;
    var beforeNumber = numbered[1];
    var words = Array.from(new Set(stateWords || FALLBACK_CONFIG.stateWords))
      .filter(isSafeState)
      .sort(function (left, right) {
        return right.length - left.length || left.localeCompare(right);
      });
    var state = words.find(function (word) {
      return beforeNumber.endsWith("_" + word);
    });
    if (!state) return null;
    var leaf = beforeNumber.slice(0, -(state.length + 1));
    if (!leaf) return null;
    var baseKey = directory ? directory + "/" + leaf : leaf;
    if (!isSafeBaseKey(baseKey)) return null;
    return { path: relativePath, base_key: baseKey, state: state, img: Number(numbered[2]) };
  }

  function groupPngPaths(relativePaths, config) {
    var cfg = normalizeConfig(config);
    var groups = new Map();
    var ungrouped = [];
    var seen = new Set();
    (relativePaths || []).forEach(function (relativePath) {
      if (seen.has(relativePath)) return;
      seen.add(relativePath);
      var parsed = parsePngPath(relativePath, cfg.stateWords);
      if (!parsed) {
        var numbered = typeof relativePath === "string" ? /_([0-9]+)\.png$/.exec(relativePath) : null;
        ungrouped.push({
          path: relativePath,
          img: numbered ? Number(numbered[1]) : null,
          reason: numbered ? "unknown_state" : "missing_numeric_suffix",
        });
        return;
      }
      if (!groups.has(parsed.base_key)) groups.set(parsed.base_key, {});
      var states = groups.get(parsed.base_key);
      if (!states[parsed.state]) states[parsed.state] = [];
      states[parsed.state].push({ img: parsed.img, path: parsed.path });
    });
    var result = Array.from(groups, function (pair) {
      var orderedStates = {};
      Object.keys(pair[1]).sort().forEach(function (state) {
        orderedStates[state] = pair[1][state].sort(function (left, right) {
          return left.img - right.img || left.path.localeCompare(right.path);
        });
      });
      return { base_key: pair[0], states: orderedStates };
    }).sort(function (left, right) {
      return left.base_key.localeCompare(right.base_key);
    });
    ungrouped.sort(function (left, right) {
      return String(left.path).localeCompare(String(right.path));
    });
    return { groups: result, ungrouped: ungrouped };
  }

  function catalogFromGroup(group) {
    if (!isObject(group) || !isSafeBaseKey(group.base_key) || !isObject(group.states)) {
      throw new Error("Invalid PNG group");
    }
    var catalog = {};
    Object.entries(group.states).forEach(function (pair) {
      var state = pair[0];
      var sources = pair[1];
      if (!isSafeState(state) || !Array.isArray(sources)) throw new Error("Invalid PNG group state");
      catalog[state] = sources.map(function (source) {
        return { img: source.img, path: source.path };
      });
    });
    return catalog;
  }

  function createDefaultAnimation(group, config) {
    var cfg = normalizeConfig(config);
    var catalog = catalogFromGroup(group);
    var states = {};
    Object.keys(catalog).sort().forEach(function (state) {
      var sources = catalog[state];
      // Per-state total from config.stateDurations (user-tunable), else the flat defaultDur.
      var total = cfg.stateDurations[state];
      var perFrame = (Number.isFinite(total) && total > 0 && sources.length > 0)
        ? total / sources.length
        : cfg.defaultDur;
      states[state] = {
        loop: defaultLoopForState(state, cfg),
        frames: sources.map(function (source) {
          return { img: source.img, dur: perFrame };
        }),
        events: [],
      };
    });
    return { version: 1, base_key: group.base_key, states: states };
  }

  function onlyKeys(object, allowed) {
    return Object.keys(object).every(function (key) {
      return allowed.indexOf(key) >= 0;
    });
  }

  function validateAnimation(animation, options) {
    var errors = [];
    var catalog = options && isObject(options.sourceCatalog) ? options.sourceCatalog : null;
    if (!isObject(animation)) return { ok: false, errors: ["animation must be an object"] };
    if (!onlyKeys(animation, ["version", "base_key", "states"])) errors.push("animation contains unsupported fields");
    if (animation.version !== 1) errors.push("version must be 1");
    if (!isSafeBaseKey(animation.base_key)) errors.push("base_key must be a safe path relative to art root");
    if (!isObject(animation.states) || Object.keys(animation.states).length === 0) {
      errors.push("states must be a non-empty object");
    } else {
      Object.entries(animation.states).forEach(function (pair) {
        var state = pair[0];
        var stateData = pair[1];
        if (!isSafeState(state)) {
          errors.push("state '" + state + "' is invalid");
          return;
        }
        if (!isObject(stateData)) {
          errors.push("state '" + state + "' must be an object");
          return;
        }
        if (!onlyKeys(stateData, ["loop", "frames", "events"])) errors.push("state '" + state + "' contains unsupported fields");
        if (typeof stateData.loop !== "boolean") errors.push("state '" + state + "'.loop must be boolean");
        if (!Array.isArray(stateData.frames) || stateData.frames.length === 0) {
          errors.push("state '" + state + "'.frames must be a non-empty array");
        } else {
          stateData.frames.forEach(function (frame, index) {
            if (!isObject(frame) || !onlyKeys(frame, ["img", "dur"])) {
              errors.push("state '" + state + "' frame " + index + " must contain only img and dur");
              return;
            }
            if (!Number.isInteger(frame.img) || frame.img < 0) errors.push("state '" + state + "' frame " + index + ".img is invalid");
            if (!Number.isFinite(frame.dur) || frame.dur <= 0) errors.push("state '" + state + "' frame " + index + ".dur must be > 0");
            if (catalog && !Array.isArray(catalog[state])) {
              errors.push("state '" + state + "' has no PNG source catalog");
            } else if (catalog && !catalog[state].some(function (source) {
              return source.img === frame.img;
            })) {
              errors.push("state '" + state + "' frame " + index + " references missing PNG img " + frame.img);
            }
          });
        }
        var events = stateData.events === undefined ? [] : stateData.events;
        if (!Array.isArray(events)) {
          errors.push("state '" + state + "'.events must be an array");
        } else {
          events.forEach(function (event, eventIndex) {
            if (!isObject(event) || !onlyKeys(event, ["frame", "name"])) {
              errors.push("state '" + state + "' event " + eventIndex + " must contain only frame and name");
              return;
            }
            if (!Number.isInteger(event.frame)
                || !Array.isArray(stateData.frames)
                || event.frame < 0
                || event.frame >= stateData.frames.length) {
              errors.push("state '" + state + "' event " + eventIndex + ".frame is out of range");
            }
            if (typeof event.name !== "string" || event.name.trim().length === 0) {
              errors.push("state '" + state + "' event " + eventIndex + ".name must not be blank");
            } else if (event.name !== event.name.trim()) {
              errors.push("state '" + state + "' event " + eventIndex + ".name must not have leading or trailing whitespace");
            }
          });
        }
      });
    }
    return { ok: errors.length === 0, errors: errors };
  }

  function assertAnimation(animation, options) {
    var validation = validateAnimation(animation, options);
    if (!validation.ok) {
      var error = new Error(validation.errors.join("; "));
      error.validationErrors = validation.errors;
      throw error;
    }
    return animation;
  }

  function documentFromAnimation(animation, sourceCatalog) {
    assertAnimation(animation, sourceCatalog ? { sourceCatalog: sourceCatalog } : undefined);
    var sources = clone(sourceCatalog || {});
    var states = {};
    Object.entries(animation.states).forEach(function (pair) {
      var state = pair[0];
      var stateData = pair[1];
      var eventsByFrame = new Map();
      (stateData.events || []).forEach(function (event) {
        if (!eventsByFrame.has(event.frame)) eventsByFrame.set(event.frame, []);
        eventsByFrame.get(event.frame).push(event.name);
      });
      states[state] = {
        loop: stateData.loop,
        sequence: stateData.frames.map(function (frame, index) {
          return {
            uid: nextUid(),
            img: frame.img,
            dur: frame.dur,
            events: Array.from(eventsByFrame.get(index) || []),
          };
        }),
      };
      if (!sources[state]) {
        sources[state] = Array.from(new Set(stateData.frames.map(function (frame) {
          return frame.img;
        }))).sort(function (left, right) {
          return left - right;
        }).map(function (img) {
          return { img: img, path: framePath(animation.base_key, state, img) };
        });
      }
    });
    return { version: 1, base_key: animation.base_key, sources: sources, states: states };
  }

  function animationFromDocument(document) {
    if (!isObject(document) || !isSafeBaseKey(document.base_key) || !isObject(document.states)) {
      throw new Error("Invalid editor document");
    }
    var states = {};
    Object.entries(document.states).forEach(function (pair) {
      var state = pair[0];
      var stateData = pair[1];
      if (!isObject(stateData) || !Array.isArray(stateData.sequence)) throw new Error("Invalid sequence for state '" + state + "'");
      var events = [];
      var frames = stateData.sequence.map(function (entry, frameIndex) {
        if (!isObject(entry) || !Array.isArray(entry.events)) throw new Error("Invalid sequence entry " + frameIndex);
        entry.events.forEach(function (name) {
          events.push({ frame: frameIndex, name: name });
        });
        return { img: entry.img, dur: entry.dur };
      });
      states[state] = { loop: stateData.loop, frames: frames, events: events };
    });
    var animation = { version: 1, base_key: document.base_key, states: states };
    assertAnimation(animation, { sourceCatalog: document.sources || {} });
    return animation;
  }

  function createDefaultDocument(group, config) {
    var catalog = catalogFromGroup(group);
    return documentFromAnimation(createDefaultAnimation(group, config), catalog);
  }

  function ensureDuration(value) {
    var duration = Number(value);
    if (!Number.isFinite(duration) || duration <= 0) throw new Error("Duration must be greater than zero");
    return duration;
  }

  function selectedSet(uids) {
    return new Set(Array.isArray(uids) ? uids : []);
  }

  function addSources(sequence, imgs, duration) {
    var dur = ensureDuration(duration);
    var result = (sequence || []).map(function (entry) {
      return Object.assign({}, entry, { events: Array.from(entry.events || []) });
    });
    var added = [];
    (imgs || []).forEach(function (img) {
      if (!Number.isInteger(img) || img < 0) throw new Error("Source img must be a non-negative integer");
      var entry = { uid: nextUid(), img: img, dur: dur, events: [] };
      result.push(entry);
      added.push(entry.uid);
    });
    return { sequence: result, selected: added };
  }

  function copySelected(sequence, uids) {
    var selected = selectedSet(uids);
    var original = sequence || [];
    var indexes = original.map(function (entry, index) {
      return selected.has(entry.uid) ? index : -1;
    }).filter(function (index) {
      return index >= 0;
    });
    if (!indexes.length) return { sequence: original.slice(), selected: [] };
    var copies = indexes.map(function (index) {
      return Object.assign({}, original[index], {
        uid: nextUid(),
        events: Array.from(original[index].events || []),
      });
    });
    var result = original.slice();
    result.splice.apply(result, [indexes[indexes.length - 1] + 1, 0].concat(copies));
    return { sequence: result, selected: copies.map(function (entry) { return entry.uid; }) };
  }

  function deleteSelected(sequence, uids) {
    var selected = selectedSet(uids);
    return {
      sequence: (sequence || []).filter(function (entry) { return !selected.has(entry.uid); }),
      selected: [],
    };
  }

  function moveSelected(sequence, uids, targetIndex) {
    var selected = selectedSet(uids);
    var original = sequence || [];
    var target = Math.max(0, Math.min(original.length, Number(targetIndex)));
    var moving = original.filter(function (entry) { return selected.has(entry.uid); });
    if (!moving.length) return { sequence: original.slice(), selected: [] };
    var beforeTarget = original.slice(0, target).filter(function (entry) {
      return selected.has(entry.uid);
    }).length;
    var remaining = original.filter(function (entry) { return !selected.has(entry.uid); });
    var insertAt = Math.max(0, Math.min(remaining.length, target - beforeTarget));
    remaining.splice.apply(remaining, [insertAt, 0].concat(moving));
    return { sequence: remaining, selected: moving.map(function (entry) { return entry.uid; }) };
  }

  function setDuration(sequence, uids, duration) {
    var dur = ensureDuration(duration);
    var selected = selectedSet(uids);
    return (sequence || []).map(function (entry) {
      return selected.has(entry.uid) ? Object.assign({}, entry, { dur: dur }) : entry;
    });
  }

  function setAllDuration(sequence, duration) {
    var dur = ensureDuration(duration);
    return (sequence || []).map(function (entry) {
      return Object.assign({}, entry, { dur: dur });
    });
  }

  function addEvent(sequence, uid, name) {
    if (typeof name !== "string" || name.trim().length === 0) {
      throw new Error("Event name must not be blank");
    }
    if (name !== name.trim()) {
      throw new Error("Event name must not have leading or trailing whitespace");
    }
    var eventName = name;
    var found = false;
    var result = (sequence || []).map(function (entry) {
      if (entry.uid !== uid) return entry;
      found = true;
      return Object.assign({}, entry, { events: (entry.events || []).concat([eventName]) });
    });
    if (!found) throw new Error("Selected sequence entry was not found");
    return result;
  }

  function removeEvent(sequence, uid, eventIndex) {
    return (sequence || []).map(function (entry) {
      if (entry.uid !== uid) return entry;
      var events = Array.from(entry.events || []);
      if (!Number.isInteger(eventIndex) || eventIndex < 0 || eventIndex >= events.length) {
        throw new Error("Event index is out of range");
      }
      events.splice(eventIndex, 1);
      return Object.assign({}, entry, { events: events });
    });
  }

  function validateManualAssignment(files, baseKey, state) {
    if (!isSafeBaseKey(baseKey)) throw new Error("Manual base_key is not a safe relative path");
    if (!isSafeState(state)) throw new Error("Manual state must use non-reserved letters, digits, or underscores");
    if (!Array.isArray(files) || files.length === 0) throw new Error("Select at least one PNG");
    var sources = files.map(function (file) {
      if (!isSafeRelativePath(file, false) || !file.endsWith(".png")) {
        throw new Error("Manual source must be a relative .png path");
      }
      var match = /_([0-9]+)\.png$/.exec(file);
      if (!match) throw new Error("PNG '" + file + "' has no numeric suffix");
      var img = Number(match[1]);
      var expected = framePath(baseKey, state, img);
      if (file !== expected) throw new Error("PNG '" + file + "' does not reconstruct as '" + expected + "'");
      return { img: img, path: file };
    }).sort(function (left, right) {
      return left.img - right.img || left.path.localeCompare(right.path);
    });
    var states = {};
    states[state] = sources;
    return { base_key: baseKey, states: states };
  }

  return Object.freeze({
    FALLBACK_CONFIG: FALLBACK_CONFIG,
    normalizeConfig: normalizeConfig,
    isSafeRelativePath: isSafeRelativePath,
    isSafeBaseKey: isSafeBaseKey,
    isSafeState: isSafeState,
    defaultLoopForState: defaultLoopForState,
    framePath: framePath,
    parsePngPath: parsePngPath,
    groupPngPaths: groupPngPaths,
    catalogFromGroup: catalogFromGroup,
    createDefaultAnimation: createDefaultAnimation,
    createDefaultDocument: createDefaultDocument,
    validateAnimation: validateAnimation,
    assertAnimation: assertAnimation,
    documentFromAnimation: documentFromAnimation,
    animationFromDocument: animationFromDocument,
    addSources: addSources,
    copySelected: copySelected,
    deleteSelected: deleteSelected,
    moveSelected: moveSelected,
    setDuration: setDuration,
    setAllDuration: setAllDuration,
    addEvent: addEvent,
    removeEvent: removeEvent,
    validateManualAssignment: validateManualAssignment,
  });
}));
