(function runFrameTuner() {
  "use strict";

  var Model = window.FrameTunerModel;
  var byId = function (id) { return document.getElementById(id); };
  var ui = {
    status: byId("status"),
    save: byId("save-button"),
    folderUp: byId("folder-up"),
    folderPath: byId("folder-path"),
    directoryList: byId("directory-list"),
    pngCount: byId("png-count"),
    pngList: byId("png-list"),
    scan: byId("scan-button"),
    baseSelect: byId("base-select"),
    ungrouped: byId("ungrouped-list"),
    manualBase: byId("manual-base"),
    manualState: byId("manual-state"),
    manualButton: byId("manual-button"),
    loadError: byId("load-error"),
    loadErrorMessage: byId("load-error-message"),
    reset: byId("reset-button"),
    editorTitle: byId("editor-title"),
    loadSource: byId("load-source"),
    stateSelect: byId("state-select"),
    loop: byId("loop-toggle"),
    previewStage: byId("preview-stage"),
    previewImage: byId("preview-image"),
    referenceImage: byId("reference-image"),
    previewEmpty: byId("preview-empty"),
    play: byId("play-button"),
    stop: byId("stop-button"),
    background: byId("background-select"),
    reference: byId("reference-button"),
    clearReference: byId("clear-reference-button"),
    previewReadout: byId("preview-readout"),
    sourceGrid: byId("source-grid"),
    addSource: byId("add-source-button"),
    sequenceGrid: byId("sequence-grid"),
    dropEnd: byId("sequence-drop-end"),
    copy: byId("copy-button"),
    delete: byId("delete-button"),
    selectedDuration: byId("selected-duration"),
    applySelectedDuration: byId("apply-selected-duration"),
    stateDuration: byId("state-duration"),
    applyStateDuration: byId("apply-state-duration"),
    eventName: byId("event-name"),
    addEvent: byId("add-event-button"),
  };

  var app = {
    config: null,
    currentPath: "",
    tree: null,
    groups: new Map(),
    document: null,
    currentState: null,
    selectedSources: new Set(),
    sourceAnchor: null,
    selectedSequence: new Set(),
    sequenceAnchor: null,
    blocked: false,
    lastLoad: null,
    playing: false,
    previewIndex: 0,
    previewTimer: null,
    previewDeadline: 0,
    referencePath: null,
  };

  function setStatus(message, tone) {
    ui.status.textContent = message;
    ui.status.dataset.tone = tone || "normal";
  }

  function clear(node) {
    while (node.firstChild) node.removeChild(node.firstChild);
  }

  function imageUrl(relativePath) {
    return "/api/image?path=" + encodeURIComponent(relativePath);
  }

  async function api(relativeUrl, options) {
    var settings = Object.assign({}, options || {});
    settings.headers = Object.assign({}, settings.headers || {});
    if (settings.body !== undefined) settings.headers["content-type"] = "application/json";
    var response = await fetch(relativeUrl, settings);
    var payload;
    try {
      payload = await response.json();
    } catch (error) {
      payload = { error: "本地服务返回了无法识别的响应", code: "BAD_RESPONSE" };
    }
    if (!response.ok) {
      var requestError = new Error(payload.error || ("HTTP " + response.status));
      requestError.payload = payload;
      requestError.status = response.status;
      throw requestError;
    }
    return payload;
  }

  function setEditorAvailability() {
    var ready = Boolean(app.document && app.currentState && app.document.states[app.currentState]);
    var selectedCount = app.selectedSequence.size;
    ui.save.disabled = !ready || app.blocked;
    ui.stateSelect.disabled = !app.document;
    ui.loop.disabled = !ready;
    ui.play.disabled = !ready || app.document.states[app.currentState].sequence.length === 0;
    ui.stop.disabled = !app.playing;
    ui.reference.disabled = !ready || selectedCount === 0;
    ui.clearReference.disabled = !app.referencePath;
    ui.addSource.disabled = !ready || app.selectedSources.size === 0;
    ui.copy.disabled = !ready || selectedCount === 0;
    ui.delete.disabled = !ready || selectedCount === 0;
    ui.applySelectedDuration.disabled = !ready || selectedCount === 0;
    ui.applyStateDuration.disabled = !ready;
    ui.addEvent.disabled = !ready || selectedCount === 0;
  }

  async function loadTree(relativePath) {
    try {
      var tree = await api("/api/tree?path=" + encodeURIComponent(relativePath || ""));
      app.currentPath = tree.path;
      app.tree = tree;
      renderTree();
      setStatus("目录已载入：" + (tree.path || "/"), "ok");
    } catch (error) {
      setStatus(error.message, "error");
    }
  }

  function renderTree() {
    clear(ui.directoryList);
    clear(ui.pngList);
    ui.folderPath.textContent = app.currentPath ? "/" + app.currentPath : "/";
    ui.folderUp.disabled = !app.tree || app.tree.parent === null;
    (app.tree ? app.tree.directories : []).forEach(function (directory) {
      var button = document.createElement("button");
      button.className = "folder-button";
      button.textContent = "▸ " + directory.name;
      button.addEventListener("click", function () { loadTree(directory.path); });
      ui.directoryList.appendChild(button);
    });
    if (app.tree && app.tree.directories.length === 0) {
      var empty = document.createElement("span");
      empty.className = "muted";
      empty.textContent = "无直属子目录";
      ui.directoryList.appendChild(empty);
    }
    var pngs = app.tree ? app.tree.pngs : [];
    ui.pngCount.textContent = String(pngs.length);
    pngs.forEach(function (png) {
      var item = document.createElement("li");
      item.textContent = png.name;
      ui.pngList.appendChild(item);
    });
  }

  async function scanCurrent() {
    try {
      var result = await api("/api/scan?path=" + encodeURIComponent(app.currentPath));
      app.groups = new Map(result.groups.map(function (group) { return [group.base_key, group]; }));
      clear(ui.baseSelect);
      var prompt = document.createElement("option");
      prompt.value = "";
      prompt.textContent = result.groups.length ? "选择 base_key…" : "本目录没有已分组帧";
      ui.baseSelect.appendChild(prompt);
      result.groups.forEach(function (group) {
        var option = document.createElement("option");
        option.value = group.base_key;
        option.textContent = group.base_key + "（" + Object.keys(group.states).join(", ") + "）";
        ui.baseSelect.appendChild(option);
      });
      ui.baseSelect.disabled = result.groups.length === 0;

      clear(ui.ungrouped);
      result.ungrouped.forEach(function (item) {
        var option = document.createElement("option");
        option.value = item.path;
        option.textContent = item.path + " [" + item.reason + "]";
        ui.ungrouped.appendChild(option);
      });
      ui.ungrouped.disabled = result.ungrouped.length === 0;
      ui.manualButton.disabled = result.ungrouped.length === 0;
      setStatus(
        "扫描完成：" + result.groups.length + " 个动画组，" + result.ungrouped.length + " 个未分组 PNG",
        "ok"
      );
    } catch (error) {
      setStatus(error.message, "error");
    }
  }

  function showLoadBlock(error) {
    var payload = error.payload || {};
    if (payload.code !== "BAD_ANIM_JSON" && payload.code !== "INVALID_ANIM_JSON") {
      setStatus(error.message, "error");
      return;
    }
    stopPreview();
    app.document = null;
    app.currentState = null;
    app.blocked = true;
    ui.loadErrorMessage.textContent = error.message;
    ui.loadError.classList.remove("hidden");
    ui.editorTitle.textContent = payload.base_key || "动画载入失败";
    ui.loadSource.textContent = "保存已锁定，必须明确重置。";
    clear(ui.stateSelect);
    clear(ui.sourceGrid);
    clear(ui.sequenceGrid);
    ui.sourceGrid.textContent = "载入被阻止";
    ui.sequenceGrid.textContent = "载入被阻止";
    setEditorAvailability();
    setStatus("坏 JSON 已阻止载入和保存", "error");
  }

  async function loadGroup(group) {
    if (!group) return;
    app.lastLoad = { kind: "group", group: group, base_key: group.base_key };
    try {
      var loaded = await api("/api/animation?base_key=" + encodeURIComponent(group.base_key));
      openLoaded(loaded);
    } catch (error) {
      showLoadBlock(error);
    }
  }

  async function loadManual(reset) {
    var files = Array.from(ui.ungrouped.selectedOptions).map(function (option) { return option.value; });
    var request = {
      files: files,
      base_key: ui.manualBase.value.trim(),
      state: ui.manualState.value.trim(),
      reset: Boolean(reset),
    };
    try {
      if (!reset
          && !app.blocked
          && app.document
          && app.document.base_key === request.base_key) {
        request.animation = Model.animationFromDocument(app.document);
      }
      app.lastLoad = { kind: "manual", request: request, base_key: request.base_key };
      var loaded = await api("/api/manual", { method: "POST", body: JSON.stringify(request) });
      openLoaded(loaded);
    } catch (error) {
      showLoadBlock(error);
    }
  }

  function openLoaded(loaded) {
    stopPreview();
    app.document = Model.documentFromAnimation(loaded.animation, loaded.catalog);
    app.currentState = loaded.selected_state && app.document.states[loaded.selected_state]
      ? loaded.selected_state
      : (Object.keys(app.document.states)[0] || null);
    app.selectedSources = new Set();
    app.selectedSequence = new Set();
    app.sourceAnchor = null;
    app.sequenceAnchor = null;
    app.blocked = false;
    ui.loadError.classList.add("hidden");
    ui.editorTitle.textContent = app.document.base_key;
    if (loaded.source === "json") {
      ui.loadSource.textContent = "已从现有 " + loaded.output + " 完整读回";
    } else if (loaded.source === "manual-merge") {
      ui.loadSource.textContent = "已把手动 state 合并进当前动画，尚未保存";
    } else if (loaded.source === "explicit-reset") {
      ui.loadSource.textContent = "已明确重置为 PNG 默认序列，尚未保存";
    } else {
      ui.loadSource.textContent = "未找到 JSON，已采用 PNG 默认序列";
    }
    ui.selectedDuration.value = String(app.config.defaultDur);
    ui.stateDuration.value = String(app.config.defaultDur);
    renderDocument();
    setStatus("动画已载入：" + app.document.base_key, "ok");
  }

  function renderDocument() {
    clear(ui.stateSelect);
    if (!app.document) {
      setEditorAvailability();
      return;
    }
    Object.keys(app.document.states).sort().forEach(function (stateName) {
      var option = document.createElement("option");
      option.value = stateName;
      option.textContent = stateName;
      option.selected = stateName === app.currentState;
      ui.stateSelect.appendChild(option);
    });
    if (!app.currentState || !app.document.states[app.currentState]) {
      app.currentState = ui.stateSelect.value || null;
    }
    renderState();
  }

  function sourcePathFor(stateName, img) {
    var sources = (app.document && app.document.sources[stateName]) || [];
    var source = sources.find(function (item) { return item.img === img; });
    return source ? source.path : null;
  }

  function selectionAfterClick(items, value, index, selected, anchor, event) {
    var next = new Set(selected);
    var nextAnchor = index;
    if (event.shiftKey && anchor !== null) {
      next.clear();
      var start = Math.min(anchor, index);
      var end = Math.max(anchor, index);
      for (var cursor = start; cursor <= end; cursor += 1) next.add(items[cursor]);
      nextAnchor = anchor;
    } else if (event.ctrlKey || event.metaKey) {
      if (next.has(value)) next.delete(value);
      else next.add(value);
    } else {
      next.clear();
      next.add(value);
    }
    return { selected: next, anchor: nextAnchor };
  }

  function renderState() {
    if (!app.document || !app.currentState) {
      setEditorAvailability();
      return;
    }
    stopPreview();
    var stateData = app.document.states[app.currentState];
    ui.loop.checked = stateData.loop;
    app.selectedSequence = new Set(Array.from(app.selectedSequence).filter(function (uid) {
      return stateData.sequence.some(function (entry) { return entry.uid === uid; });
    }));
    var sourcePaths = new Set((app.document.sources[app.currentState] || []).map(function (source) {
      return source.path;
    }));
    app.selectedSources = new Set(Array.from(app.selectedSources).filter(function (sourcePath) {
      return sourcePaths.has(sourcePath);
    }));
    renderSources();
    renderSequence();
    if (stateData.sequence.length) showPreview(Math.min(app.previewIndex, stateData.sequence.length - 1));
    else clearPreview("当前状态没有序列帧");
    setEditorAvailability();
  }

  function makeFrameImage(relativePath, alt) {
    var image = document.createElement("img");
    image.src = imageUrl(relativePath);
    image.alt = alt;
    image.loading = "lazy";
    image.draggable = false;
    return image;
  }

  function renderSources() {
    clear(ui.sourceGrid);
    var sources = app.document.sources[app.currentState] || [];
    ui.sourceGrid.classList.toggle("empty-grid", sources.length === 0);
    if (!sources.length) {
      ui.sourceGrid.textContent = "当前状态没有源 PNG";
      return;
    }
    sources.forEach(function (source, index) {
      var card = document.createElement("button");
      card.type = "button";
      card.className = "frame-card source-card";
      card.dataset.path = source.path;
      if (app.selectedSources.has(source.path)) card.classList.add("selected");
      card.appendChild(makeFrameImage(source.path, app.currentState + " 源帧 " + source.img));
      var caption = document.createElement("span");
      caption.textContent = "img " + source.img;
      card.appendChild(caption);
      card.addEventListener("click", function (event) {
        var items = sources.map(function (item) { return item.path; });
        var changed = selectionAfterClick(
          items,
          source.path,
          index,
          app.selectedSources,
          app.sourceAnchor,
          event
        );
        app.selectedSources = changed.selected;
        app.sourceAnchor = changed.anchor;
        renderSources();
        setEditorAvailability();
      });
      ui.sourceGrid.appendChild(card);
    });
  }

  function renderSequence() {
    clear(ui.sequenceGrid);
    var sequence = app.document.states[app.currentState].sequence;
    ui.sequenceGrid.classList.toggle("empty-grid", sequence.length === 0);
    ui.dropEnd.classList.toggle("hidden", sequence.length === 0);
    if (!sequence.length) {
      ui.sequenceGrid.textContent = "序列为空；请从源帧库加入帧。";
      return;
    }
    sequence.forEach(function (entry, index) {
      var card = document.createElement("div");
      card.className = "frame-card sequence-card";
      card.tabIndex = 0;
      card.draggable = true;
      card.dataset.uid = entry.uid;
      card.dataset.index = String(index);
      if (app.selectedSequence.has(entry.uid)) card.classList.add("selected");
      var sourcePath = sourcePathFor(app.currentState, entry.img);
      if (sourcePath) card.appendChild(makeFrameImage(sourcePath, app.currentState + " 序列帧 " + index));
      var caption = document.createElement("span");
      caption.className = "frame-caption";
      caption.textContent = index + " · img " + entry.img + " · " + entry.dur + "s";
      card.appendChild(caption);

      var events = document.createElement("div");
      events.className = "event-list";
      entry.events.forEach(function (name, eventIndex) {
        var badge = document.createElement("span");
        badge.className = "event-badge";
        badge.appendChild(document.createTextNode(name + " "));
        var remove = document.createElement("button");
        remove.type = "button";
        remove.textContent = "×";
        remove.title = "删除事件";
        remove.addEventListener("click", function (event) {
          event.stopPropagation();
          stopPreview();
          try {
            app.document.states[app.currentState].sequence = Model.removeEvent(
              sequence,
              entry.uid,
              eventIndex
            );
            renderSequence();
          } catch (error) {
            setStatus(error.message, "error");
          }
        });
        badge.appendChild(remove);
        events.appendChild(badge);
      });
      card.appendChild(events);

      card.addEventListener("click", function (event) {
        if (event.target.tagName === "BUTTON") return;
        var items = sequence.map(function (item) { return item.uid; });
        var changed = selectionAfterClick(
          items,
          entry.uid,
          index,
          app.selectedSequence,
          app.sequenceAnchor,
          event
        );
        app.selectedSequence = changed.selected;
        app.sequenceAnchor = changed.anchor;
        renderSequence();
        showPreview(index);
        setEditorAvailability();
      });
      card.addEventListener("keydown", function (event) {
        if (event.key === " " || event.key === "Enter") {
          event.preventDefault();
          card.click();
        }
      });
      card.addEventListener("dragstart", function (event) {
        if (!app.selectedSequence.has(entry.uid)) {
          app.selectedSequence = new Set([entry.uid]);
          app.sequenceAnchor = index;
          Array.from(ui.sequenceGrid.children).forEach(function (child) {
            child.classList.toggle("selected", child.dataset.uid === entry.uid);
          });
          setEditorAvailability();
        }
        event.dataTransfer.effectAllowed = "move";
        event.dataTransfer.setData("text/plain", "herodefense-frame-block");
      });
      card.addEventListener("dragover", function (event) {
        event.preventDefault();
        event.dataTransfer.dropEffect = "move";
        card.classList.add("drag-target");
      });
      card.addEventListener("dragleave", function () { card.classList.remove("drag-target"); });
      card.addEventListener("drop", function (event) {
        event.preventDefault();
        moveSelection(index);
      });
      ui.sequenceGrid.appendChild(card);
    });
  }

  function moveSelection(targetIndex) {
    stopPreview();
    try {
      var stateData = app.document.states[app.currentState];
      var moved = Model.moveSelected(stateData.sequence, Array.from(app.selectedSequence), targetIndex);
      stateData.sequence = moved.sequence;
      app.selectedSequence = new Set(moved.selected);
      renderSequence();
      setEditorAvailability();
    } catch (error) {
      setStatus(error.message, "error");
    }
  }

  function clearPreview(message) {
    ui.previewImage.classList.add("hidden");
    ui.previewEmpty.classList.remove("hidden");
    ui.previewEmpty.textContent = message || "无预览";
    ui.previewReadout.textContent = "帧 - / 时间 -";
  }

  function showPreview(index) {
    if (!app.document || !app.currentState) return;
    var sequence = app.document.states[app.currentState].sequence;
    if (!sequence.length) {
      clearPreview("当前状态没有序列帧");
      return;
    }
    app.previewIndex = Math.max(0, Math.min(sequence.length - 1, index));
    var entry = sequence[app.previewIndex];
    var sourcePath = sourcePathFor(app.currentState, entry.img);
    if (!sourcePath) {
      clearPreview("找不到 img " + entry.img + " 的源 PNG");
      return;
    }
    ui.previewImage.src = imageUrl(sourcePath);
    ui.previewImage.classList.remove("hidden");
    ui.previewEmpty.classList.add("hidden");
    var elapsed = sequence.slice(0, app.previewIndex).reduce(function (sum, frame) {
      return sum + frame.dur;
    }, 0);
    ui.previewReadout.textContent = "帧 " + app.previewIndex + "/" + (sequence.length - 1)
      + " · " + elapsed.toFixed(4) + "s · 当前 " + entry.dur + "s";
  }

  function stopPreview() {
    if (app.previewTimer !== null) window.clearTimeout(app.previewTimer);
    app.previewTimer = null;
    app.playing = false;
    setEditorAvailability();
  }

  function scheduleAdvance() {
    var delay = Math.max(0, app.previewDeadline - performance.now());
    app.previewTimer = window.setTimeout(function () {
      var stateData = app.document && app.document.states[app.currentState];
      if (!app.playing || !stateData || !stateData.sequence.length) {
        stopPreview();
        return;
      }
      var next = app.previewIndex + 1;
      if (next >= stateData.sequence.length) {
        if (!stateData.loop) {
          app.playing = false;
          app.previewTimer = null;
          setEditorAvailability();
          return;
        }
        next = 0;
      }
      app.previewIndex = next;
      showPreview(next);
      app.previewDeadline += stateData.sequence[next].dur * 1000;
      scheduleAdvance();
    }, delay);
  }

  function playPreview() {
    stopPreview();
    if (!app.document || !app.currentState) return;
    var sequence = app.document.states[app.currentState].sequence;
    if (!sequence.length) return;
    var firstSelected = sequence.findIndex(function (entry) {
      return app.selectedSequence.has(entry.uid);
    });
    app.previewIndex = firstSelected >= 0 ? firstSelected : 0;
    app.playing = true;
    showPreview(app.previewIndex);
    app.previewDeadline = performance.now() + sequence[app.previewIndex].dur * 1000;
    setEditorAvailability();
    scheduleAdvance();
  }

  function updateReference() {
    if (!app.referencePath) {
      ui.referenceImage.classList.add("hidden");
      ui.clearReference.disabled = true;
      return;
    }
    ui.referenceImage.src = imageUrl(app.referencePath);
    ui.referenceImage.classList.remove("hidden");
    ui.clearReference.disabled = false;
  }

  async function resetBlockedLoad() {
    if (!app.lastLoad) return;
    try {
      var loaded;
      if (app.lastLoad.kind === "manual") {
        var request = Object.assign({}, app.lastLoad.request, { reset: true });
        delete request.animation;
        loaded = await api("/api/manual", { method: "POST", body: JSON.stringify(request) });
      } else {
        loaded = await api("/api/animation/default?base_key=" + encodeURIComponent(app.lastLoad.base_key));
      }
      openLoaded(loaded);
      setStatus("已明确重置为 PNG 默认；保存前原坏 JSON 仍未改写", "ok");
    } catch (error) {
      setStatus(error.message, "error");
    }
  }

  async function saveAnimation() {
    if (app.blocked || !app.document) return;
    try {
      var animation = Model.animationFromDocument(app.document);
      var result = await api("/api/animation", { method: "PUT", body: JSON.stringify(animation) });
      setStatus("已保存 " + result.output + "；改动需重生 manifest 后生效", "ok");
      ui.loadSource.textContent = "已保存至 " + result.output + "；改动需重生 manifest 后生效";
    } catch (error) {
      var code = error.payload && error.payload.code;
      if (code === "BAD_ANIM_JSON" || code === "INVALID_ANIM_JSON") showLoadBlock(error);
      else setStatus(error.message, "error");
    }
  }

  ui.folderUp.addEventListener("click", function () {
    if (app.tree && app.tree.parent !== null) loadTree(app.tree.parent);
  });
  ui.scan.addEventListener("click", scanCurrent);
  ui.baseSelect.addEventListener("change", function () {
    var group = app.groups.get(ui.baseSelect.value);
    if (group) loadGroup(group);
  });
  ui.manualButton.addEventListener("click", function () { loadManual(false); });
  ui.reset.addEventListener("click", resetBlockedLoad);
  ui.stateSelect.addEventListener("change", function () {
    app.currentState = ui.stateSelect.value;
    app.selectedSources = new Set();
    app.selectedSequence = new Set();
    app.sourceAnchor = null;
    app.sequenceAnchor = null;
    app.previewIndex = 0;
    renderState();
  });
  ui.loop.addEventListener("change", function () {
    if (app.document && app.currentState) app.document.states[app.currentState].loop = ui.loop.checked;
  });
  ui.background.addEventListener("change", function () {
    ui.previewStage.className = "preview-stage bg-" + ui.background.value;
  });
  ui.play.addEventListener("click", playPreview);
  ui.stop.addEventListener("click", stopPreview);
  ui.reference.addEventListener("click", function () {
    var sequence = app.document.states[app.currentState].sequence;
    var selected = sequence.find(function (entry) { return app.selectedSequence.has(entry.uid); });
    if (!selected) return;
    app.referencePath = sourcePathFor(app.currentState, selected.img);
    updateReference();
    setEditorAvailability();
  });
  ui.clearReference.addEventListener("click", function () {
    app.referencePath = null;
    updateReference();
    setEditorAvailability();
  });
  ui.addSource.addEventListener("click", function () {
    stopPreview();
    try {
      var sources = app.document.sources[app.currentState] || [];
      var imgs = sources.filter(function (source) {
        return app.selectedSources.has(source.path);
      }).map(function (source) { return source.img; });
      var stateData = app.document.states[app.currentState];
      var changed = Model.addSources(stateData.sequence, imgs, app.config.defaultDur);
      stateData.sequence = changed.sequence;
      app.selectedSequence = new Set(changed.selected);
      renderState();
    } catch (error) {
      setStatus(error.message, "error");
    }
  });
  ui.copy.addEventListener("click", function () {
    stopPreview();
    var stateData = app.document.states[app.currentState];
    var changed = Model.copySelected(stateData.sequence, Array.from(app.selectedSequence));
    stateData.sequence = changed.sequence;
    app.selectedSequence = new Set(changed.selected);
    renderState();
  });
  ui.delete.addEventListener("click", function () {
    stopPreview();
    var stateData = app.document.states[app.currentState];
    var changed = Model.deleteSelected(stateData.sequence, Array.from(app.selectedSequence));
    stateData.sequence = changed.sequence;
    app.selectedSequence = new Set();
    renderState();
  });
  ui.applySelectedDuration.addEventListener("click", function () {
    stopPreview();
    try {
      var stateData = app.document.states[app.currentState];
      stateData.sequence = Model.setDuration(
        stateData.sequence,
        Array.from(app.selectedSequence),
        ui.selectedDuration.value
      );
      renderState();
    } catch (error) {
      setStatus(error.message, "error");
    }
  });
  ui.applyStateDuration.addEventListener("click", function () {
    stopPreview();
    try {
      var stateData = app.document.states[app.currentState];
      stateData.sequence = Model.setAllDuration(stateData.sequence, ui.stateDuration.value);
      renderState();
    } catch (error) {
      setStatus(error.message, "error");
    }
  });
  ui.addEvent.addEventListener("click", function () {
    stopPreview();
    try {
      var stateData = app.document.states[app.currentState];
      var target = stateData.sequence.find(function (entry) {
        return app.selectedSequence.has(entry.uid);
      });
      if (!target) throw new Error("请先选择一个序列帧");
      stateData.sequence = Model.addEvent(stateData.sequence, target.uid, ui.eventName.value);
      ui.eventName.value = "";
      renderSequence();
      setStatus("事件已加入帧 " + stateData.sequence.findIndex(function (entry) {
        return entry.uid === target.uid;
      }), "ok");
    } catch (error) {
      setStatus(error.message, "error");
    }
  });
  ui.dropEnd.addEventListener("dragover", function (event) {
    event.preventDefault();
    event.dataTransfer.dropEffect = "move";
    ui.dropEnd.classList.add("drag-target");
  });
  ui.dropEnd.addEventListener("dragleave", function () { ui.dropEnd.classList.remove("drag-target"); });
  ui.dropEnd.addEventListener("drop", function (event) {
    event.preventDefault();
    ui.dropEnd.classList.remove("drag-target");
    var sequence = app.document.states[app.currentState].sequence;
    moveSelection(sequence.length);
  });
  ui.save.addEventListener("click", saveAnimation);

  async function boot() {
    if (!Model) {
      setStatus("纯模型脚本未载入", "error");
      return;
    }
    try {
      app.config = await api("/api/config");
      ui.selectedDuration.value = String(app.config.defaultDur);
      ui.stateDuration.value = String(app.config.defaultDur);
      await loadTree("");
      setStatus("本地服务已连接", "ok");
    } catch (error) {
      setStatus(error.message, "error");
    }
    setEditorAvailability();
  }

  boot();
}());
