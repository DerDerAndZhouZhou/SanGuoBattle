(function runFrameTuner() {
  "use strict";

  var Model = window.FrameTunerModel;
  var byId = function (id) { return document.getElementById(id); };
  var ui = {
    status: byId("status"),
    save: byId("save-button"),
    bundleExport: byId("bundle-export-button"),
    bundleResult: byId("bundle-result"),
    bundleResultStatus: byId("bundle-result-status"),
    bundleResultBody: byId("bundle-result-body"),
    loadError: byId("load-error"),
    loadErrorMessage: byId("load-error-message"),
    reset: byId("reset-button"),
    editorTitle: byId("editor-title"),
    loadSource: byId("load-source"),
    stateSelect: byId("state-select"),
    loop: byId("loop-toggle"),
    previewStage: byId("preview-stage"),
    previewCanvas: byId("preview-canvas"),
    previewGuides: byId("preview-guides"),
    extendedCanvasGuide: byId("extended-canvas-guide"),
    logicalCanvasGuide: byId("logical-canvas-guide"),
    standingLineGuide: byId("standing-line-guide"),
    referenceImage: byId("reference-image"),
    previewEmpty: byId("preview-empty"),
    play: byId("play-button"),
    stop: byId("stop-button"),
    background: byId("background-select"),
    reference: byId("reference-button"),
    clearReference: byId("clear-reference-button"),
    previewReadout: byId("preview-readout"),
    sourceGrid: byId("source-grid"),
    sourceLibraryMode: byId("source-library-mode"),
    sourceLibraryState: byId("source-library-state"),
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
    importSheet: byId("import-sheet"),
    importRefresh: byId("import-refresh"),
    importPreview: byId("import-preview"),
    importBase: byId("import-base"),
    importState: byId("import-state"),
    importCount: byId("import-count"),
    importRows: byId("import-rows"),
    importCols: byId("import-cols"),
    importSplitMode: byId("import-split-mode"),
    importMode: byId("import-mode"),
    importCanvasPreset: byId("import-canvas-preset"),
    importCanvasCustom: byId("import-canvas-custom"),
    importFixedCanvas: byId("import-fixed-canvas"),
    importExtLeft: byId("import-ext-left"),
    importExtRight: byId("import-ext-right"),
    importExtTop: byId("import-ext-top"),
    importHideHp: byId("import-hide-hp"),
    importRun: byId("import-run"),
    importStatus: byId("import-status"),
    heroRefresh: byId("hero-refresh"),
    heroList: byId("hero-list"),
    heroProgress: byId("hero-progress"),
    heroProgressLabel: byId("hero-progress-label"),
    heroProgressBar: byId("hero-progress-bar"),
    heroProgressValue: byId("hero-progress-value"),
    heroProgressCurrent: byId("hero-progress-current"),
    heroResultList: byId("hero-result-list"),
    heroStatus: byId("hero-status"),
    heroDialog: byId("hero-import-dialog"),
    heroDialogForm: byId("hero-import-form"),
    heroDialogSummary: byId("hero-dialog-summary"),
    heroDialogBase: byId("hero-dialog-base"),
    heroDialogCanvas: byId("hero-dialog-canvas"),
    heroDialogStatus: byId("hero-dialog-status"),
    heroDialogCancel: byId("hero-dialog-cancel"),
    heroDialogConfirm: byId("hero-dialog-confirm"),
    videoFile: byId("video-file"),
    videoBase: byId("video-base"),
    videoState: byId("video-state"),
    videoSampling: byId("video-sampling"),
    videoSamplingValue: byId("video-sampling-value"),
    videoStart: byId("video-start"),
    videoEnd: byId("video-end"),
    videoCanvas: byId("video-canvas"),
    videoRun: byId("video-run"),
    videoProgress: byId("video-progress"),
    videoProgressLabel: byId("video-progress-label"),
    videoProgressBar: byId("video-progress-bar"),
    videoProgressValue: byId("video-progress-value"),
    videoProgressCurrent: byId("video-progress-current"),
    videoStatus: byId("video-status"),
    resizeButton: byId("resize-button"),
    resizeDialog: byId("resize-dialog"),
    resizeTarget: byId("resize-target"),
    resizeCanvasPreset: byId("resize-canvas-preset"),
    resizeCanvasCustom: byId("resize-canvas-custom"),
    resizeSizeValue: byId("resize-size-value"),
    resizeSizeUnit: byId("resize-size-unit"),
    resizeResample: byId("resize-resample"),
    resizeOverwrite: byId("resize-overwrite"),
    resizeStatus: byId("resize-status"),
    resizeConfirm: byId("resize-confirm"),
    fxSection: byId("fxmix-section"),
    fxState: byId("fx-state"),
    fxAddTrack: byId("fx-add-track"),
    fxSave: byId("fx-save"),
    fxExportOpen: byId("fx-export-open"),
    fxStatus: byId("fx-status"),
    fxTimeline: byId("fx-timeline"),
    fxTrackUp: byId("fx-track-up"),
    fxTrackDown: byId("fx-track-down"),
    fxTrackDelete: byId("fx-track-delete"),
    fxProperties: byId("fx-properties"),
    fxStampFrame: byId("fx-stamp-frame"),
    fxScaleRange: byId("fx-scale-range"),
    fxScale: byId("fx-scale"),
    fxSy: byId("fx-sy"),
    fxDx: byId("fx-dx"),
    fxDy: byId("fx-dy"),
    fxAlphaRange: byId("fx-alpha-range"),
    fxAlpha: byId("fx-alpha"),
    fxOutState: byId("fx-out-state"),
    fxBake: byId("fx-bake"),
    fxBakeStatus: byId("fx-bake-status"),
    fxAddDialog: byId("fx-add-dialog"),
    fxRowLabel: byId("fx-row-label"),
    fxRowRoute: byId("fx-row-route"),
    fxRowTag: byId("fx-row-tag"),
    fxRowOrder: byId("fx-row-order"),
    fxAddConfirm: byId("fx-add-confirm"),
    fxExportDialog: byId("fx-export-dialog"),
    fxExportForm: byId("fx-export-form"),
    fxExportList: byId("fx-export-list"),
    fxExportStatus: byId("fx-export-status"),
    fxExportCancel: byId("fx-export-cancel"),
    fxExportConfirm: byId("fx-export-confirm"),
  };

  var app = {
    config: null,
    importSheets: [],
    importVideos: [],
    importHeroes: [],
    selectedHero: null,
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
    imageCache: new Map(),
    previewDrawToken: 0,
    frameLibrary: null,
    fxMix: null,
    fxState: null,
    fxSelectedRow: -1,
    fxSelectedAt: -1,
    fxMaterial: null,
    fxBlocked: false,
    draggedStamp: null,
    canvasMetaCache: new Map(),
    currentCanvas: null,
    bundleExporting: false,
    heroJob: null,
    videoJob: null,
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
    ui.bundleExport.disabled = !app.document || app.blocked || app.bundleExporting;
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
    ui.resizeButton.disabled = !ready || app.blocked;
    var hasFxMix = Boolean(app.fxMix && app.fxState);
    var hasRow = hasFxMix
      && app.fxSelectedRow >= 0
      && app.fxSelectedRow < app.fxMix.rows.length;
    var hasStamp = Boolean(selectedFxStamp());
    ui.fxState.disabled = !app.document;
    ui.fxAddTrack.disabled = !hasFxMix;
    ui.fxSave.disabled = !hasFxMix;
    ui.fxExportOpen.disabled = !app.document;
    ui.fxBake.disabled = !hasFxMix || app.fxBlocked;
    ui.fxTrackUp.disabled = !hasRow || app.fxSelectedRow === 0;
    ui.fxTrackDown.disabled = !hasRow || app.fxSelectedRow === app.fxMix.rows.length - 1;
    ui.fxTrackDelete.disabled = !hasRow;
    ui.fxProperties.disabled = !hasStamp;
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
    app.fxMix = null;
    app.fxState = null;
    app.fxSelectedRow = -1;
    app.fxSelectedAt = -1;
    app.fxBlocked = true;
    ui.loadErrorMessage.textContent = error.message;
    ui.loadError.classList.remove("hidden");
    ui.editorTitle.textContent = payload.base_key || "动画载入失败";
    ui.loadSource.textContent = "保存已锁定，必须明确重置。";
    clear(ui.stateSelect);
    clear(ui.sourceGrid);
    clear(ui.sequenceGrid);
    clear(ui.fxState);
    clear(ui.fxTimeline);
    ui.bundleResult.classList.add("hidden");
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
    app.fxMix = null;
    app.fxState = app.currentState;
    app.fxSelectedRow = -1;
    app.fxSelectedAt = -1;
    app.fxMaterial = null;
    app.fxBlocked = false;
    app.bundleExporting = false;
    app.imageCache.clear();
    app.canvasMetaCache.clear();
    app.currentCanvas = null;
    ui.loadError.classList.add("hidden");
    ui.bundleResult.classList.add("hidden");
    ui.editorTitle.textContent = app.document.base_key;
    if (loaded.source === "json") {
      ui.loadSource.textContent = "已从现有 " + loaded.output + " 完整读回";
    } else if (loaded.source === "explicit-reset") {
      ui.loadSource.textContent = "已明确重置为 PNG 默认序列，尚未保存";
    } else {
      ui.loadSource.textContent = "未找到 JSON，已采用 PNG 默认序列";
    }
    ui.selectedDuration.value = String(app.config.defaultDur);
    ui.stateDuration.value = String(app.config.defaultDur);
    renderDocument();
    renderFxStateOptions();
    loadFxMix();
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
    if (ui.sourceLibraryMode.value === "base") {
      ui.sourceLibraryState.value = app.currentState;
    }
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
    if (!app.document) return;
    var mode = ui.sourceLibraryMode.value || "base";
    var options = [];
    if (mode === "base") {
      Object.keys(app.document.sources || {}).sort().forEach(function (state) {
        options.push({
          value: state,
          label: state,
          baseKey: app.document.base_key,
          state: state,
          sources: app.document.sources[state] || [],
        });
      });
    } else {
      if (!app.frameLibrary) {
        ui.sourceGrid.textContent = "正在载入 vfx staging…";
        loadFrameLibrary(false).then(renderSources).catch(function (error) {
          ui.sourceGrid.textContent = error.message;
        });
        return;
      }
      Array.from(app.frameLibrary.values()).filter(function (group) {
        return group.base_key.indexOf("vfx/") === 0;
      }).sort(function (left, right) {
        return left.base_key.localeCompare(right.base_key);
      }).forEach(function (group) {
        Object.keys(group.states || {}).sort().forEach(function (state) {
          options.push({
            value: group.base_key + "|" + state,
            label: group.base_key + " / " + state,
            baseKey: group.base_key,
            state: state,
            sources: group.states[state] || [],
          });
        });
      });
    }
    var previous = ui.sourceLibraryState.value;
    clear(ui.sourceLibraryState);
    options.forEach(function (item) {
      var option = document.createElement("option");
      option.value = item.value;
      option.textContent = item.label;
      ui.sourceLibraryState.appendChild(option);
    });
    var fallback = mode === "base" && options.some(function (item) {
      return item.value === app.currentState;
    }) ? app.currentState : (options[0] && options[0].value);
    ui.sourceLibraryState.value = options.some(function (item) {
      return item.value === previous;
    }) ? previous : (fallback || "");
    var selectedLibrary = options.find(function (item) {
      return item.value === ui.sourceLibraryState.value;
    });
    var sources = selectedLibrary ? selectedLibrary.sources : [];
    ui.sourceGrid.classList.toggle("empty-grid", sources.length === 0);
    if (!sources.length) {
      ui.sourceGrid.textContent = mode === "vfx" ? "vfx staging 暂无源 PNG" : "当前状态没有源 PNG";
      return;
    }
    sources.forEach(function (source, index) {
      var card = document.createElement("button");
      card.type = "button";
      card.className = "frame-card source-card";
      card.dataset.path = source.path;
      if (app.selectedSources.has(source.path)
          || (app.fxMaterial && app.fxMaterial.path === source.path)) {
        card.classList.add("selected");
      }
      card.appendChild(makeFrameImage(
        source.path,
        selectedLibrary.state + " 源帧 " + source.img
      ));
      var caption = document.createElement("span");
      caption.textContent = "img " + source.img;
      card.appendChild(caption);
      card.addEventListener("click", function (event) {
        app.fxMaterial = {
          src: selectedLibrary.baseKey === app.document.base_key ? "" : selectedLibrary.baseKey,
          src_state: selectedLibrary.baseKey === app.document.base_key
            && selectedLibrary.state === app.fxState ? "" : selectedLibrary.state,
          f: source.img,
          path: source.path,
        };
        if (mode === "base" && selectedLibrary.state === app.currentState) {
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
        } else {
          app.selectedSources = new Set();
          app.sourceAnchor = null;
        }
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
    app.previewDrawToken += 1;
    ui.previewCanvas.classList.add("hidden");
    ui.previewGuides.classList.add("hidden");
    ui.previewEmpty.classList.remove("hidden");
    ui.previewEmpty.textContent = message || "无预览";
    ui.previewReadout.textContent = "帧 - / 时间 -";
  }

  function loadPreviewImage(relativePath) {
    if (!app.imageCache.has(relativePath)) {
      app.imageCache.set(relativePath, new Promise(function (resolve, reject) {
        var image = new Image();
        image.onload = function () { resolve(image); };
        image.onerror = function () { reject(new Error("图片载入失败：" + relativePath)); };
        image.src = imageUrl(relativePath);
      }));
    }
    return app.imageCache.get(relativePath);
  }

  function libraryGroup(baseKey) {
    return app.frameLibrary && app.frameLibrary.get(baseKey);
  }

  function loadCanvasMeta(baseKey, state) {
    var key = baseKey + "\n" + state;
    if (!app.canvasMetaCache.has(key)) {
      app.canvasMetaCache.set(key, api(
        "/api/canvas?base_key=" + encodeURIComponent(baseKey)
          + "&state=" + encodeURIComponent(state)
      ).then(function (result) { return result.canvas; }));
    }
    return app.canvasMetaCache.get(key);
  }

  function sourceForStamp(stamp, stateName) {
    var baseKey = stamp.src || app.document.base_key;
    var sourceState = stamp.src_state || stateName;
    var sources;
    if (baseKey === app.document.base_key) {
      sources = app.document.sources[sourceState] || [];
    } else {
      var group = libraryGroup(baseKey);
      sources = (group && group.states[sourceState]) || [];
    }
    var source = sources.find(function (item) { return item.img === stamp.f; });
    return source ? {
      path: source.path,
      baseKey: baseKey,
      state: sourceState,
    } : null;
  }

  function effectsForPreview(stateName, timelineIndex) {
    if (!app.fxMix || app.fxMix.state !== stateName) return [];
    var effects = [];
    app.fxMix.rows.forEach(function (row, rowIndex) {
      var stamp = row.stamps.find(function (item) { return item.at === timelineIndex; });
      if (!stamp) return;
      var source = sourceForStamp(stamp, stateName);
      if (!source) return;
      effects.push({
        row: row,
        rowIndex: rowIndex,
        stamp: stamp,
        path: source.path,
        sourceBaseKey: source.baseKey,
        sourceState: source.state,
      });
    });
    return effects;
  }

  function drawEffect(context, canvas, image, effect, targetMeta, sourceMeta) {
    var stamp = effect.stamp;
    var sx = Number(stamp.sx);
    var sy = Number(stamp.sy);
    var width = Math.max(1, Math.round(image.naturalWidth * sx));
    var height = Math.max(1, Math.round(image.naturalHeight * sy));
    var targetExt = (targetMeta && targetMeta.ext) || [0, 0, 0];
    var sourceExt = (sourceMeta && sourceMeta.ext) || [0, 0, 0];
    var targetAnchorX = targetExt[0] + 32;
    var sourceAnchorX = (sourceExt[0] + 32) * sx;
    var x = Math.round(targetAnchorX + Number(stamp.dx) - sourceAnchorX);
    var y = Math.round(canvas.height - Number(stamp.dy) - height);
    context.imageSmoothingEnabled = sx < 1 || sy < 1;
    context.globalAlpha = Number(stamp.alpha);
    context.drawImage(image, x, y, width, height);
    context.globalAlpha = 1;
  }

  function updatePreviewGuides(meta, zoom, width, height) {
    var ext = (meta && meta.ext) || [0, 0, 0];
    ui.previewGuides.style.width = Math.round(width * zoom) + "px";
    ui.previewGuides.style.height = Math.round(height * zoom) + "px";
    ui.extendedCanvasGuide.style.inset = "0";
    ui.logicalCanvasGuide.style.left = Math.round(ext[0] * zoom) + "px";
    ui.logicalCanvasGuide.style.top = Math.round(ext[2] * zoom) + "px";
    ui.logicalCanvasGuide.style.width = Math.round(64 * zoom) + "px";
    ui.logicalCanvasGuide.style.height = Math.round(64 * zoom) + "px";
    ui.standingLineGuide.style.left = Math.round(ext[0] * zoom) + "px";
    ui.standingLineGuide.style.width = Math.round(64 * zoom) + "px";
    ui.standingLineGuide.style.bottom = Math.round(2 * zoom) + "px";
    ui.previewGuides.classList.remove("hidden");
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
    var elapsed = sequence.slice(0, app.previewIndex).reduce(function (sum, frame) {
      return sum + frame.dur;
    }, 0);
    ui.previewReadout.textContent = "帧 " + app.previewIndex + "/" + (sequence.length - 1)
      + " · " + elapsed.toFixed(4) + "s · 当前 " + entry.dur + "s";
    var effects = effectsForPreview(app.currentState, app.previewIndex);
    var token = ++app.previewDrawToken;
    Promise.all([
      loadPreviewImage(sourcePath),
      Promise.all(effects.map(function (effect) { return loadPreviewImage(effect.path); })),
      loadCanvasMeta(app.document.base_key, app.currentState),
      Promise.all(effects.map(function (effect) {
        return loadCanvasMeta(effect.sourceBaseKey, effect.sourceState);
      })),
    ]).then(function (loaded) {
      if (token !== app.previewDrawToken) return;
      var base = loaded[0];
      var effectImages = loaded[1];
      var targetMeta = loaded[2];
      var sourceMetas = loaded[3];
      app.currentCanvas = targetMeta;
      ui.previewCanvas.width = base.naturalWidth;
      ui.previewCanvas.height = base.naturalHeight;
      var maxWidth = Math.max(1, ui.previewStage.clientWidth * 0.92);
      var zoom = Math.min(4, maxWidth / base.naturalWidth, 280 / base.naturalHeight);
      zoom = Math.max(1, zoom);
      ui.previewCanvas.style.width = Math.round(base.naturalWidth * zoom) + "px";
      ui.previewCanvas.style.height = Math.round(base.naturalHeight * zoom) + "px";
      var context = ui.previewCanvas.getContext("2d");
      context.clearRect(0, 0, ui.previewCanvas.width, ui.previewCanvas.height);
      effects.forEach(function (effect, effectIndex) {
        if (effect.row.order === "below") {
          drawEffect(
            context,
            ui.previewCanvas,
            effectImages[effectIndex],
            effect,
            targetMeta,
            sourceMetas[effectIndex]
          );
        }
      });
      context.imageSmoothingEnabled = false;
      context.drawImage(base, 0, 0);
      effects.forEach(function (effect, effectIndex) {
        if (effect.row.order === "above") {
          drawEffect(
            context,
            ui.previewCanvas,
            effectImages[effectIndex],
            effect,
            targetMeta,
            sourceMetas[effectIndex]
          );
        }
      });
      ui.previewCanvas.classList.remove("hidden");
      ui.previewEmpty.classList.add("hidden");
      updatePreviewGuides(
        targetMeta,
        zoom,
        base.naturalWidth,
        base.naturalHeight
      );
    }).catch(function (error) {
      if (token !== app.previewDrawToken) return;
      clearPreview(error.message);
    });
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
      var loaded = await api(
        "/api/animation/default?base_key=" + encodeURIComponent(app.lastLoad.base_key)
      );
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

  function formatBytes(value) {
    var bytes = Number(value);
    if (!Number.isFinite(bytes) || bytes < 0) return "-";
    if (bytes < 1024) return bytes + " B";
    if (bytes < 1024 * 1024) return (bytes / 1024).toFixed(1) + " KiB";
    return (bytes / (1024 * 1024)).toFixed(2) + " MiB";
  }

  function appendBundleResult(label, value) {
    var item = document.createElement("div");
    item.className = "bundle-result-item";
    var name = document.createElement("span");
    name.textContent = label;
    var detail = document.createElement("strong");
    detail.textContent = value;
    item.appendChild(name);
    item.appendChild(detail);
    ui.bundleResultBody.appendChild(item);
  }

  function showBundleResult(result, error) {
    clear(ui.bundleResultBody);
    ui.bundleResult.classList.remove("hidden");
    if (error) {
      ui.bundleResult.dataset.tone = "error";
      ui.bundleResultStatus.textContent = "FAIL";
      appendBundleResult("原因", error.message || String(error));
      return;
    }
    ui.bundleResult.dataset.tone = "ok";
    ui.bundleResultStatus.textContent = "PASS · Product/Game/resources/art/" + result.output;
    appendBundleResult(
      "帧",
      String(result.frames_total) + " 引用 / " + String(result.frames_unique) + " 去重后"
    );
    appendBundleResult("文件", formatBytes(result.bytes));
    appendBundleResult("状态", (result.states || []).join(", ") || "-");
    (result.atlases || []).forEach(function (atlas, index) {
      var fill = Number(atlas.fill_rate);
      var fillText = Number.isFinite(fill) ? (fill * 100).toFixed(1) + "%" : "-";
      appendBundleResult(
        "图集 " + (index + 1),
        atlas.w + "×" + atlas.h + " · 占用 " + fillText
      );
    });
    if (result.manifest && result.manifest.ok) {
      appendBundleResult(
        "manifest",
        "manifest 已重生：" + result.manifest.files + " 文件 / 版本 " + result.manifest.version
      );
    } else {
      var manifestError = result.manifest && result.manifest.error
        ? result.manifest.error
        : "未返回重生结果";
      ui.bundleResult.dataset.tone = "warning";
      ui.bundleResultStatus.textContent = "PASS · 动画包已导出 / MANIFEST FAIL";
      appendBundleResult(
        "manifest",
        "导出成功，manifest 重生失败：" + manifestError + "，请手工重生"
      );
    }
  }

  async function exportBundle() {
    if (!app.document || app.blocked || app.bundleExporting) return;
    app.bundleExporting = true;
    ui.bundleExport.textContent = "导出中…";
    setEditorAvailability();
    setStatus("正在导出动画包…", "");
    try {
      var result = await api("/api/bundle/export", {
        method: "POST",
        body: JSON.stringify({ base_key: app.document.base_key }),
      });
      showBundleResult(result, null);
      if (result.manifest && result.manifest.ok) {
        setStatus(
          "已导出 Product/Game/resources/art/" + result.output
            + "；manifest 已重生：" + result.manifest.files + " 文件 / 版本 "
            + result.manifest.version,
          "ok"
        );
      } else {
        setStatus(
          "导出成功，manifest 重生失败："
            + ((result.manifest && result.manifest.error) || "未返回重生结果")
            + "，请手工重生",
          "error"
        );
      }
    } catch (error) {
      showBundleResult(null, error);
      setStatus("动画包导出失败：" + error.message, "error");
    } finally {
      app.bundleExporting = false;
      ui.bundleExport.textContent = "导出动画包";
      setEditorAvailability();
    }
  }

  function renderFxStateOptions() {
    clear(ui.fxState);
    if (!app.document) {
      ui.fxState.disabled = true;
      return;
    }
    var states = Object.keys(app.document.sources || {}).sort();
    states.forEach(function (state) {
      var option = document.createElement("option");
      option.value = state;
      option.textContent = state;
      option.selected = state === app.fxState;
      ui.fxState.appendChild(option);
    });
    if (!app.fxState || states.indexOf(app.fxState) < 0) app.fxState = states[0] || null;
    ui.fxState.value = app.fxState || "";
    ui.fxState.disabled = states.length === 0;
  }

  async function loadFrameLibrary(force) {
    if (app.frameLibrary && !force) return app.frameLibrary;
    var result = await api("/api/frame-library");
    app.frameLibrary = new Map((result.groups || []).map(function (group) {
      return [group.base_key, group];
    }));
    return app.frameLibrary;
  }

  function newFxMix(baseKey, state) {
    return { version: 2, base_key: baseKey, state: state, rows: [] };
  }

  async function loadFxMix() {
    if (!app.document || !app.fxState) return;
    app.fxSelectedRow = -1;
    app.fxSelectedAt = -1;
    app.fxBlocked = false;
    ui.fxStatus.textContent = "载入方案中…";
    try {
      await loadFrameLibrary(false);
      var loaded = await api("/api/fxmix?base_key="
        + encodeURIComponent(app.document.base_key)
        + "&state=" + encodeURIComponent(app.fxState));
      app.fxMix = loaded.mix;
      ui.fxStatus.textContent = loaded.source === "json"
        ? "已读回 " + loaded.output
        : (loaded.source === "migrated-v1"
          ? "已将 v1 方案迁移到 v2；保存后落盘。"
          : "尚无侧车文件，当前是空方案。");
    } catch (error) {
      app.fxMix = newFxMix(app.document.base_key, app.fxState);
      app.fxBlocked = true;
      var code = error.payload && error.payload.code;
      ui.fxStatus.textContent = (code === "BAD_FXMIX_JSON" || code === "INVALID_FXMIX")
        ? "侧车文件损坏或引用缺帧；烘焙已锁定，可重新编辑并保存修复。"
        : "特效方案载入失败：" + error.message;
    }
    ui.fxOutState.value = app.fxState;
    renderFxTimeline();
    renderFxProperties();
    showPreview(app.previewIndex);
    setEditorAvailability();
  }

  function makeFxLabel(title, detail) {
    var label = document.createElement("div");
    label.className = "fx-row-label";
    var strong = document.createElement("strong");
    strong.textContent = title;
    label.appendChild(strong);
    var text = document.createElement("span");
    text.textContent = detail;
    label.appendChild(text);
    return label;
  }

  function makeFxCell(source, caption, className) {
    var cell = document.createElement("button");
    cell.type = "button";
    cell.className = "fx-cell " + (className || "");
    if (source) cell.appendChild(makeFrameImage(source.path, caption));
    var text = document.createElement("span");
    text.textContent = caption;
    cell.appendChild(text);
    return cell;
  }

  function selectedFxRow() {
    return app.fxMix
      && app.fxSelectedRow >= 0
      && app.fxSelectedRow < app.fxMix.rows.length
      ? app.fxMix.rows[app.fxSelectedRow]
      : null;
  }

  function selectedFxStamp() {
    var row = selectedFxRow();
    if (!row || app.fxSelectedAt < 0) return null;
    return row.stamps.find(function (stamp) { return stamp.at === app.fxSelectedAt; }) || null;
  }

  function normalizeStamps(row) {
    row.stamps.sort(function (left, right) { return left.at - right.at; });
  }

  function materialStamp(at) {
    if (!app.fxMaterial) return null;
    return {
      at: at,
      src: app.fxMaterial.src,
      src_state: app.fxMaterial.src_state,
      f: app.fxMaterial.f,
      dx: 0,
      dy: 0,
      sx: 1,
      sy: 1,
      alpha: 1,
    };
  }

  function placeFxStamp(rowIndex, at, extend) {
    var row = app.fxMix && app.fxMix.rows[rowIndex];
    if (!row) return;
    var existing = row.stamps.find(function (stamp) { return stamp.at === at; });
    if (existing) {
      app.fxSelectedRow = rowIndex;
      app.fxSelectedAt = at;
      renderFxTimeline();
      renderFxProperties();
      showPreview(at);
      return;
    }
    var next = materialStamp(at);
    if (!next) {
      ui.fxStatus.textContent = "请先在底部源帧库选择一帧素材。";
      return;
    }
    if (extend && app.fxSelectedRow === rowIndex && selectedFxStamp()) {
      var start = selectedFxStamp();
      var low = Math.min(start.at, at);
      var high = Math.max(start.at, at);
      for (var cursor = low; cursor <= high; cursor += 1) {
        if (row.stamps.some(function (stamp) { return stamp.at === cursor; })) continue;
        var ratio = high === low ? 1 : (cursor - low) / (high - low);
        var clone = Object.assign({}, next, {
          at: cursor,
          dx: start.dx + (next.dx - start.dx) * ratio,
          dy: start.dy + (next.dy - start.dy) * ratio,
          sx: start.sx + (next.sx - start.sx) * ratio,
          sy: start.sy + (next.sy - start.sy) * ratio,
          alpha: start.alpha + (next.alpha - start.alpha) * ratio,
        });
        row.stamps.push(clone);
      }
    } else {
      row.stamps.push(next);
    }
    normalizeStamps(row);
    app.fxSelectedRow = rowIndex;
    app.fxSelectedAt = at;
    renderFxTimeline();
    renderFxProperties();
    showPreview(at);
    setEditorAvailability();
  }

  function moveFxStamp(rowIndex, fromAt, toAt) {
    var row = app.fxMix && app.fxMix.rows[rowIndex];
    if (!row || row.stamps.some(function (stamp) { return stamp.at === toAt; })) return;
    var stamp = row.stamps.find(function (item) { return item.at === fromAt; });
    if (!stamp) return;
    stamp.at = toAt;
    normalizeStamps(row);
    app.fxSelectedRow = rowIndex;
    app.fxSelectedAt = toAt;
    renderFxTimeline();
    renderFxProperties();
    showPreview(toAt);
  }

  function renderFxTimeline() {
    clear(ui.fxTimeline);
    if (!app.fxMix || !app.document || !app.fxState) {
      ui.fxTimeline.textContent = "尚未载入时间线";
      return;
    }
    var sequence = app.document.states[app.fxState]
      ? app.document.states[app.fxState].sequence
      : [];
    if (!sequence.length) {
      ui.fxTimeline.textContent = "目标 state 没有时间线条目";
      return;
    }
    var columns = "260px repeat(" + sequence.length + ", 76px)";
    var baseRow = document.createElement("div");
    baseRow.className = "fx-row base";
    baseRow.style.gridTemplateColumns = columns;
    baseRow.appendChild(makeFxLabel("本体 · " + app.fxState, sequence.length + " 条目"));
    sequence.forEach(function (entry, at) {
      var path = sourcePathFor(app.fxState, entry.img);
      var source = path ? { path: path, img: entry.img } : null;
      var cell = makeFxCell(source, at + " · img " + entry.img, "target");
      cell.addEventListener("click", function () {
        app.previewIndex = at;
        showPreview(at);
      });
      baseRow.appendChild(cell);
    });
    ui.fxTimeline.appendChild(baseRow);

    app.fxMix.rows.forEach(function (rowData, rowIndex) {
      var row = document.createElement("div");
      row.className = "fx-row" + (rowIndex === app.fxSelectedRow ? " selected" : "");
      row.style.gridTemplateColumns = columns;
      var label = document.createElement("div");
      label.className = "fx-row-label fx-row-head";
      var name = document.createElement("input");
      name.value = rowData.label;
      name.title = "行名称";
      var route = document.createElement("select");
      ["bake", "vfx"].forEach(function (value) {
        var option = document.createElement("option");
        option.value = value;
        option.textContent = value;
        option.selected = value === rowData.route;
        route.appendChild(option);
      });
      var tag = document.createElement("input");
      tag.value = rowData.tag;
      tag.placeholder = "tag";
      var order = document.createElement("select");
      ["above", "below"].forEach(function (value) {
        var option = document.createElement("option");
        option.value = value;
        option.textContent = value;
        option.selected = value === rowData.order;
        order.appendChild(option);
      });
      [name, route, tag, order].forEach(function (control) {
        control.addEventListener("click", function (event) { event.stopPropagation(); });
      });
      name.addEventListener("change", function () { rowData.label = name.value.trim(); });
      route.addEventListener("change", function () { rowData.route = route.value; });
      tag.addEventListener("change", function () { rowData.tag = tag.value.trim(); });
      order.addEventListener("change", function () {
        rowData.order = order.value;
        showPreview(app.previewIndex);
      });
      label.appendChild(name);
      label.appendChild(route);
      label.appendChild(tag);
      label.appendChild(order);
      label.addEventListener("click", function () {
        app.fxSelectedRow = rowIndex;
        app.fxSelectedAt = -1;
        renderFxTimeline();
        renderFxProperties();
        setEditorAvailability();
      });
      row.appendChild(label);

      for (let column = 0; column < sequence.length; column += 1) {
        var stamp = rowData.stamps.find(function (item) { return item.at === column; });
        var material = stamp ? sourceForStamp(stamp, app.fxState) : null;
        var source = material ? { path: material.path, img: stamp.f } : null;
        var effectCell = makeFxCell(
          source,
          stamp ? "★ f" + stamp.f : "·",
          stamp ? "effect" : ""
        );
        if (stamp && rowIndex === app.fxSelectedRow && column === app.fxSelectedAt) {
          effectCell.classList.add("selected");
        }
        effectCell.addEventListener("click", function (event) {
          if (stamp) {
            app.fxSelectedRow = rowIndex;
            app.fxSelectedAt = column;
            renderFxTimeline();
            renderFxProperties();
            showPreview(column);
            setEditorAvailability();
          } else {
            placeFxStamp(rowIndex, column, event.shiftKey);
          }
        });
        if (stamp) {
          effectCell.draggable = true;
          effectCell.addEventListener("pointerdown", function (event) {
            effectCell.dataset.extendDrag = event.offsetX >= effectCell.clientWidth - 12
              ? "true"
              : "false";
          });
          effectCell.addEventListener("dragstart", function (event) {
            app.draggedStamp = {
              row: rowIndex,
              at: column,
              extend: effectCell.dataset.extendDrag === "true",
            };
            event.dataTransfer.effectAllowed = "move";
            event.dataTransfer.setData("text/plain", "fx-stamp");
          });
          effectCell.addEventListener("dblclick", function () {
            if (column + 1 >= sequence.length) return;
            app.fxMaterial = {
              src: stamp.src,
              src_state: stamp.src_state,
              f: stamp.f,
              path: material && material.path,
            };
            app.fxSelectedRow = rowIndex;
            app.fxSelectedAt = column;
            placeFxStamp(rowIndex, column + 1, true);
          });
        }
        effectCell.addEventListener("dragover", function (event) {
          if (app.draggedStamp && app.draggedStamp.row === rowIndex) event.preventDefault();
        });
        effectCell.addEventListener("drop", function (event) {
          event.preventDefault();
          if (app.draggedStamp && app.draggedStamp.row === rowIndex) {
            if (app.draggedStamp.extend) {
              var sourceStamp = rowData.stamps.find(function (item) {
                return item.at === app.draggedStamp.at;
              });
              var sourceMaterial = sourceStamp && sourceForStamp(sourceStamp, app.fxState);
              if (sourceStamp && sourceMaterial) {
                app.fxMaterial = {
                  src: sourceStamp.src,
                  src_state: sourceStamp.src_state,
                  f: sourceStamp.f,
                  path: sourceMaterial.path,
                };
                app.fxSelectedRow = rowIndex;
                app.fxSelectedAt = sourceStamp.at;
                placeFxStamp(rowIndex, column, true);
              }
            } else {
              moveFxStamp(rowIndex, app.draggedStamp.at, column);
            }
          }
          app.draggedStamp = null;
        });
        effectCell.addEventListener("dragend", function () { app.draggedStamp = null; });
        row.appendChild(effectCell);
      }
      ui.fxTimeline.appendChild(row);
    });
  }

  function renderFxProperties() {
    var stamp = selectedFxStamp();
    ui.fxProperties.disabled = !stamp;
    if (!stamp) return;
    ui.fxStampFrame.value = String(stamp.f);
    ui.fxScaleRange.value = String(stamp.sx);
    ui.fxScale.value = String(stamp.sx);
    ui.fxSy.value = String(stamp.sy);
    ui.fxDx.value = String(stamp.dx);
    ui.fxDy.value = String(stamp.dy);
    ui.fxAlphaRange.value = String(stamp.alpha);
    ui.fxAlpha.value = String(stamp.alpha);
  }

  function updateFxStamp(field, value) {
    var stamp = selectedFxStamp();
    if (!stamp) return;
    stamp[field] = value;
    renderFxTimeline();
    showPreview(app.previewIndex);
  }

  async function saveFxMix(rethrow) {
    if (!app.fxMix) return;
    ui.fxStatus.textContent = "保存方案中…";
    try {
      var result = await api("/api/fxmix", {
        method: "PUT",
        body: JSON.stringify(app.fxMix),
      });
      app.fxBlocked = false;
      ui.fxStatus.textContent = "已保存 " + result.output;
      return result;
    } catch (error) {
      ui.fxStatus.textContent = "保存失败：" + error.message;
      if (rethrow) throw error;
      return null;
    }
    setEditorAvailability();
  }

  async function openFxAddDialog() {
    ui.fxRowLabel.value = "新特效行";
    ui.fxRowRoute.value = "bake";
    ui.fxRowTag.value = "";
    ui.fxRowOrder.value = app.fxState === "attack_up" ? "below" : "above";
    ui.fxAddDialog.showModal();
  }

  function addFxTrack() {
    if (!app.fxMix) return;
    var label = ui.fxRowLabel.value.trim();
    var tag = ui.fxRowTag.value.trim();
    if (!label || (ui.fxRowRoute.value === "vfx" && !/^[A-Za-z0-9_]+$/.test(tag))) {
      ui.fxStatus.textContent = "行名称不能为空；vfx 路由必须填写安全 tag。";
      return;
    }
    app.fxMix.rows.push({
      label: label,
      route: ui.fxRowRoute.value,
      tag: tag,
      order: ui.fxRowOrder.value,
      stamps: [],
    });
    app.fxSelectedRow = app.fxMix.rows.length - 1;
    app.fxSelectedAt = -1;
    ui.fxAddDialog.close();
    renderFxTimeline();
    renderFxProperties();
    showPreview(app.previewIndex);
    setEditorAvailability();
  }

  function moveFxTrack(delta) {
    var index = app.fxSelectedRow;
    var next = index + delta;
    if (!app.fxMix || index < 0 || next < 0 || next >= app.fxMix.rows.length) return;
    var moved = app.fxMix.rows.splice(index, 1)[0];
    app.fxMix.rows.splice(next, 0, moved);
    app.fxSelectedRow = next;
    renderFxTimeline();
    renderFxProperties();
    showPreview(app.previewIndex);
    setEditorAvailability();
  }

  function deleteFxTrack() {
    if (!app.fxMix || app.fxSelectedRow < 0) return;
    app.fxMix.rows.splice(app.fxSelectedRow, 1);
    app.fxSelectedRow = Math.min(app.fxSelectedRow, app.fxMix.rows.length - 1);
    app.fxSelectedAt = -1;
    renderFxTimeline();
    renderFxProperties();
    showPreview(app.previewIndex);
    setEditorAvailability();
  }

  async function bakeFxMix() {
    if (!app.fxMix || app.fxBlocked) return;
    var outState = ui.fxOutState.value.trim();
    if (!/^[A-Za-z0-9_]+$/.test(outState)) {
      ui.fxBakeStatus.textContent = "输出 state 只能用字母、数字和下划线。";
      return;
    }
    var overwrite = false;
    if (outState === app.fxState) {
      overwrite = window.confirm(
        "将直接覆写 " + app.document.base_key + " / " + app.fxState
        + " 的源帧。源图集可从 ArtResource 重导入还原，工具不另做备份。确定继续？"
      );
      if (!overwrite) return;
    }
    ui.fxBake.disabled = true;
    ui.fxBakeStatus.textContent = "烘焙中…";
    try {
      var result = await api("/api/fxmix/bake", {
        method: "POST",
        body: JSON.stringify({
          base_key: app.document.base_key,
          state: app.fxState,
          out_state: outState,
          overwrite: overwrite,
          mix: app.fxMix,
        }),
      });
      var remapped = (result.img_map || []).some(function (item) { return item.from !== item.to; });
      ui.fxBakeStatus.textContent = "已产出 " + result.frames.length + " 帧"
        + "，裁出画布像素 " + result.clipped
        + (remapped ? "；img 号已连续化，如 anim.json 引用了跳号 img 需重存。" : "。");
      app.imageCache.clear();
      app.frameLibrary = null;
      if (outState === app.currentState) showPreview(app.previewIndex);
    } catch (error) {
      ui.fxBakeStatus.textContent = "烘焙失败：" + error.message;
    } finally {
      setEditorAvailability();
    }
  }

  async function loadAllFxTags() {
    await saveFxMix(true);
    var states = Object.keys(app.document.states || {});
    var mixes = await Promise.all(states.map(function (state) {
      if (state === app.fxState && app.fxMix) return Promise.resolve({ mix: app.fxMix });
      return api("/api/fxmix?base_key=" + encodeURIComponent(app.document.base_key)
        + "&state=" + encodeURIComponent(state));
    }));
    var tags = new Set();
    mixes.forEach(function (loaded) {
      (loaded.mix.rows || []).forEach(function (row) {
        if (row.route === "vfx" && row.tag) tags.add(row.tag);
      });
    });
    return Array.from(tags).sort();
  }

  async function openFxExportDialog() {
    ui.fxExportStatus.textContent = "正在汇总 vfx 标签…";
    clear(ui.fxExportList);
    ui.fxExportDialog.showModal();
    try {
      var tags = await loadAllFxTags();
      var leaf = app.document.base_key.split("/").pop().replace(/_lv1$/, "");
      tags.forEach(function (tag) {
        var row = document.createElement("label");
        row.className = "fx-export-item";
        var check = document.createElement("input");
        check.type = "checkbox";
        check.checked = true;
        check.dataset.tag = tag;
        var name = document.createElement("input");
        name.value = leaf + "_" + tag;
        name.dataset.outName = tag;
        row.appendChild(check);
        row.appendChild(document.createTextNode(tag));
        row.appendChild(name);
        ui.fxExportList.appendChild(row);
      });
      ui.fxExportStatus.textContent = tags.length
        ? "选择要导出的标签与文件名。"
        : "当前武将没有 route=vfx 的标签。";
      ui.fxExportConfirm.disabled = tags.length === 0;
    } catch (error) {
      ui.fxExportStatus.textContent = "标签汇总失败：" + error.message;
      ui.fxExportConfirm.disabled = true;
    }
  }

  async function exportFxBundles(event) {
    event.preventDefault();
    var selected = Array.from(ui.fxExportList.querySelectorAll(".fx-export-item")).map(function (row) {
      var check = row.querySelector('input[type="checkbox"]');
      var name = row.querySelector('input[data-out-name]');
      return check.checked ? { tag: check.dataset.tag, out_name: name.value.trim() } : null;
    }).filter(Boolean);
    if (!selected.length || selected.some(function (item) {
      return !/^[A-Za-z0-9_]+$/.test(item.out_name);
    })) {
      ui.fxExportStatus.textContent = "至少勾选一个标签，且命名只能含字母、数字、下划线。";
      return;
    }
    ui.fxExportConfirm.disabled = true;
    try {
      for (var index = 0; index < selected.length; index += 1) {
        var item = selected[index];
        ui.fxExportStatus.textContent = "正在导出 " + item.tag + "（"
          + (index + 1) + "/" + selected.length + "）…";
        await api("/api/fxmix/export-fx", {
          method: "POST",
          body: JSON.stringify({
            base_key: app.document.base_key,
            tag: item.tag,
            out_name: item.out_name,
          }),
        });
      }
      ui.fxExportStatus.textContent = "已导出 " + selected.length + " 个独立特效包。";
      app.frameLibrary = null;
    } catch (error) {
      ui.fxExportStatus.textContent = "导出失败：" + error.message;
    } finally {
      ui.fxExportConfirm.disabled = false;
    }
  }

  function dialogCanvas(presetNode, customNode) {
    var canvas = presetNode.value === "custom"
      ? customNode.value.trim().toLowerCase()
      : presetNode.value;
    if (!/^\d{2,4}x\d{2,4}$/.test(canvas)) {
      throw new Error("目标画布请填写 WxH，例如 64x64");
    }
    return canvas;
  }

  function openResizeDialog() {
    if (!app.document || !app.currentState) return;
    ui.resizeTarget.textContent = app.document.base_key + " / " + app.currentState;
    ui.resizeOverwrite.checked = false;
    ui.resizeStatus.textContent = "";
    ui.resizeDialog.showModal();
  }

  async function resizeFrames(event) {
    event.preventDefault();
    if (!ui.resizeOverwrite.checked) {
      ui.resizeStatus.textContent = "请先确认覆写当前 state 的源 PNG。";
      return;
    }
    var payload;
    try {
      payload = {
        base_key: app.document.base_key,
        state: app.currentState,
        canvas: dialogCanvas(ui.resizeCanvasPreset, ui.resizeCanvasCustom),
        overwrite: true,
      };
      var amount = Number(ui.resizeSizeValue.value);
      if (!Number.isFinite(amount) || amount <= 0) throw new Error("内容大小必须大于 0");
      if (ui.resizeSizeUnit.value === "px") {
        if (!Number.isInteger(amount)) throw new Error("内容高度必须是整数像素");
        payload.content_height = amount;
      } else {
        payload.content_scale = amount / 100;
      }
      if (ui.resizeResample.value) payload.resample = ui.resizeResample.value;
    } catch (error) {
      ui.resizeStatus.textContent = error.message;
      return;
    }
    ui.resizeConfirm.disabled = true;
    ui.resizeStatus.textContent = "调整中…";
    try {
      var result = await api("/api/frames/resize", {
        method: "POST",
        body: JSON.stringify(payload),
      });
      ui.resizeDialog.close();
      app.imageCache.clear();
      app.frameLibrary = null;
      await loadGroup({ base_key: payload.base_key });
      setStatus(
        "尺寸调整完成：" + result.frames.length + " 帧 → "
        + result.canvas_w + "×" + result.canvas_h,
        "ok"
      );
    } catch (error) {
      ui.resizeStatus.textContent = "尺寸调整失败：" + error.message;
    } finally {
      ui.resizeConfirm.disabled = false;
    }
  }

  ui.fxSection.addEventListener("toggle", function () {
    if (ui.fxSection.open) loadFxMix();
    else showPreview(app.previewIndex);
  });
  ui.fxState.addEventListener("change", function () {
    app.fxState = ui.fxState.value;
    if (app.document && app.document.states[app.fxState]) {
      app.currentState = app.fxState;
      ui.stateSelect.value = app.currentState;
      app.selectedSources = new Set();
      app.selectedSequence = new Set();
      app.previewIndex = 0;
      renderState();
    }
    loadFxMix();
  });
  ui.fxAddTrack.addEventListener("click", openFxAddDialog);
  ui.fxAddConfirm.addEventListener("click", function (event) {
    event.preventDefault();
    addFxTrack();
  });
  ui.fxSave.addEventListener("click", function () { saveFxMix(false); });
  ui.fxTrackUp.addEventListener("click", function () { moveFxTrack(-1); });
  ui.fxTrackDown.addEventListener("click", function () { moveFxTrack(1); });
  ui.fxTrackDelete.addEventListener("click", deleteFxTrack);
  ui.fxStampFrame.addEventListener("change", function () {
    var value = Number(ui.fxStampFrame.value);
    if (Number.isInteger(value) && value >= 0) updateFxStamp("f", value);
  });
  ui.fxScaleRange.addEventListener("input", function () {
    ui.fxScale.value = ui.fxScaleRange.value;
    updateFxStamp("sx", Number(ui.fxScaleRange.value));
  });
  ui.fxScale.addEventListener("change", function () {
    var value = Number(ui.fxScale.value);
    if (value >= 0.05 && value <= 8) {
      ui.fxScaleRange.value = String(value);
      updateFxStamp("sx", value);
    }
  });
  ui.fxSy.addEventListener("change", function () {
    var value = Number(ui.fxSy.value);
    if (value >= 0.05 && value <= 8) updateFxStamp("sy", value);
  });
  ui.fxDx.addEventListener("change", function () {
    var value = Number(ui.fxDx.value);
    if (Number.isFinite(value)) updateFxStamp("dx", value);
  });
  ui.fxDy.addEventListener("change", function () {
    var value = Number(ui.fxDy.value);
    if (Number.isFinite(value)) updateFxStamp("dy", value);
  });
  ui.fxAlphaRange.addEventListener("input", function () {
    ui.fxAlpha.value = ui.fxAlphaRange.value;
    updateFxStamp("alpha", Number(ui.fxAlphaRange.value));
  });
  ui.fxAlpha.addEventListener("change", function () {
    var value = Number(ui.fxAlpha.value);
    if (value >= 0 && value <= 1) {
      ui.fxAlphaRange.value = String(value);
      updateFxStamp("alpha", value);
    }
  });
  ui.fxBake.addEventListener("click", bakeFxMix);
  ui.fxExportOpen.addEventListener("click", openFxExportDialog);
  ui.fxExportCancel.addEventListener("click", function () { ui.fxExportDialog.close(); });
  ui.fxExportForm.addEventListener("submit", exportFxBundles);
  ui.sourceLibraryMode.addEventListener("change", function () {
    app.selectedSources = new Set();
    renderSources();
    setEditorAvailability();
  });
  ui.sourceLibraryState.addEventListener("change", renderSources);
  document.addEventListener("keydown", function (event) {
    if (event.key !== "Delete" || !selectedFxStamp()) return;
    if (/^(INPUT|SELECT|TEXTAREA)$/.test(document.activeElement.tagName)) return;
    event.preventDefault();
    var row = selectedFxRow();
    row.stamps = row.stamps.filter(function (stamp) { return stamp.at !== app.fxSelectedAt; });
    app.fxSelectedAt = -1;
    renderFxTimeline();
    renderFxProperties();
    showPreview(app.previewIndex);
    setEditorAvailability();
  });
  ui.resizeButton.addEventListener("click", openResizeDialog);
  ui.resizeCanvasPreset.addEventListener("change", function () {
    ui.resizeCanvasCustom.classList.toggle("hidden", ui.resizeCanvasPreset.value !== "custom");
  });
  ui.resizeSizeUnit.addEventListener("change", function () {
    ui.resizeSizeValue.step = ui.resizeSizeUnit.value === "px" ? "1" : "0.1";
  });
  ui.resizeConfirm.addEventListener("click", resizeFrames);

  function inferFromSheet(relPath) {
    var matchedHero = app.importHeroes.find(function (hero) {
      return hero.sheets.some(function (sheet) { return sheet.rel === relPath; });
    });
    if (matchedHero) {
      var matchedSheet = matchedHero.sheets.find(function (sheet) { return sheet.rel === relPath; });
      return {
        state: matchedSheet.state,
        base: matchedHero.base_key,
        mode: matchedSheet.state.indexOf("attack") === 0 ? "attack-overflow"
          : (matchedSheet.state === "die" ? "fixed-scale-overflow" : "standard"),
        split_mode: "components",
      };
    }
    var leaf = String(relPath).split("/").pop().replace(/\.png$/i, "");
    var words = ((app.config && app.config.stateWords) || [])
      .slice().sort(function (left, right) { return right.length - left.length; });
    var state = words.find(function (word) { return leaf.endsWith("_" + word); }) || "";
    var name = state ? leaf.slice(0, -(state.length + 1)) : "";
    return {
      state: state,
      base: name ? "hero/" + name + "_lv1" : "",
      mode: state.indexOf("attack") === 0 ? "attack-overflow"
        : (state === "die" ? "fixed-scale-overflow" : "standard"),
      split_mode: "cells",
    };
  }

  var IMPORT_PHASE_LABELS = {
    measuring: "测量缩放中",
    importing: "导入中",
    extracting: "抽帧中",
    normalizing: "标准化中",
    done: "已完成",
    failed: "失败",
  };

  function importJobKey(kind) {
    return kind === "hero" ? "heroJob" : "videoJob";
  }

  function importProgressUi(kind) {
    return kind === "hero" ? {
      progress: ui.heroProgress,
      label: ui.heroProgressLabel,
      bar: ui.heroProgressBar,
      value: ui.heroProgressValue,
      current: ui.heroProgressCurrent,
    } : {
      progress: ui.videoProgress,
      label: ui.videoProgressLabel,
      bar: ui.videoProgressBar,
      value: ui.videoProgressValue,
      current: ui.videoProgressCurrent,
    };
  }

  function setImportControls(kind) {
    var busy = Boolean(app[importJobKey(kind)]);
    if (kind === "hero") {
      ui.heroRefresh.disabled = busy;
      ui.heroDialogConfirm.disabled = busy;
      Array.from(ui.heroList.querySelectorAll(".hero-card")).forEach(function (button) {
        button.disabled = busy;
      });
      return;
    }
    ui.videoRun.disabled = busy || !ui.videoFile.value;
  }

  function renderImportProgress(kind, job) {
    var controls = importProgressUi(kind);
    var percent = Math.max(0, Math.min(100, Math.round(Number(job.percent) || 0)));
    var completedWithFailure = job.finished === true && job.ok === false;
    var label = completedWithFailure && job.phase === "done"
      ? "完成但有失败"
      : (IMPORT_PHASE_LABELS[job.phase] || "处理中");
    var count = job.total > 0 ? " " + job.done + "/" + job.total : "";
    controls.progress.classList.remove("hidden");
    controls.progress.dataset.tone = job.phase === "failed" || completedWithFailure
      ? "error"
      : (job.phase === "done" ? "ok" : "active");
    controls.label.textContent = label;
    controls.bar.value = percent;
    controls.bar.textContent = percent + "%";
    controls.value.value = percent + "%";
    controls.value.textContent = percent + "%";
    controls.current.textContent = label + count + " (" + percent + "%)"
      + (job.current ? " · " + job.current : "");
  }

  function pauseImportPolling(kind) {
    var record = app[importJobKey(kind)];
    if (!record) return;
    if (record.timer !== null) {
      clearTimeout(record.timer);
      record.timer = null;
    }
    record.polling = false;
  }

  function canPollImport(kind) {
    var controls = importProgressUi(kind);
    var entry = controls.progress.closest("[data-import-entry]");
    return !document.hidden && (!entry || entry.open);
  }

  async function pollImportJob(kind) {
    var key = importJobKey(kind);
    var record = app[key];
    if (!record || !record.id || !record.polling) return;
    try {
      var job = await api("/api/import/job?id=" + encodeURIComponent(record.id));
      if (app[key] !== record || !record.polling) return;
      renderImportProgress(kind, job);
      if (job.finished) {
        pauseImportPolling(kind);
        app[key] = null;
        setImportControls(kind);
        await record.onComplete(job);
        return;
      }
      record.timer = setTimeout(function () { pollImportJob(kind); }, 300);
    } catch (error) {
      if (app[key] !== record) return;
      pauseImportPolling(kind);
      app[key] = null;
      setImportControls(kind);
      renderImportProgress(kind, {
        phase: "failed",
        done: 0,
        total: 0,
        percent: 0,
        current: error.message,
      });
      record.onError(error);
    }
  }

  function resumeImportPolling(kind) {
    var record = app[importJobKey(kind)];
    if (!record || !record.id || record.polling || !canPollImport(kind)) return;
    record.polling = true;
    pollImportJob(kind);
  }

  function beginImportRequest(kind) {
    pauseImportPolling(kind);
    app[importJobKey(kind)] = {
      id: null,
      timer: null,
      polling: false,
      onComplete: null,
      onError: null,
    };
    setImportControls(kind);
    renderImportProgress(kind, {
      phase: kind === "hero" ? "measuring" : "extracting",
      done: 0,
      total: 0,
      percent: 0,
      current: "正在创建后台作业",
    });
  }

  function startImportPolling(kind, id, onComplete, onError) {
    pauseImportPolling(kind);
    app[importJobKey(kind)] = {
      id: id,
      timer: null,
      polling: false,
      onComplete: onComplete,
      onError: onError,
    };
    setImportControls(kind);
    resumeImportPolling(kind);
  }

  function failImportRequest(kind, error) {
    pauseImportPolling(kind);
    app[importJobKey(kind)] = null;
    setImportControls(kind);
    renderImportProgress(kind, {
      phase: "failed",
      done: 0,
      total: 0,
      percent: 0,
      current: error.message,
    });
  }

  async function loadImportSources() {
    try {
      var data = await api("/api/import/sheets");
      app.importSheets = data.sheets || [];
      app.importVideos = data.videos || [];
      clear(ui.importSheet);
      var sheetHead = document.createElement("option");
      sheetHead.value = "";
      sheetHead.textContent = app.importSheets.length
        ? "选择图集…（" + app.importSheets.length + "）"
        : "ArtResource 下无 PNG";
      ui.importSheet.appendChild(sheetHead);
      app.importSheets.forEach(function (sheet) {
        var option = document.createElement("option");
        option.value = sheet.path;
        option.textContent = sheet.path;
        ui.importSheet.appendChild(option);
      });

      clear(ui.videoFile);
      var videoHead = document.createElement("option");
      videoHead.value = "";
      videoHead.textContent = app.importVideos.length
        ? "选择视频…（" + app.importVideos.length + "）"
        : "ArtResource 下无视频";
      ui.videoFile.appendChild(videoHead);
      app.importVideos.forEach(function (video) {
        var option = document.createElement("option");
        option.value = video.path;
        option.textContent = video.path;
        ui.videoFile.appendChild(option);
      });
      ui.videoRun.disabled = Boolean(app.videoJob) || !ui.videoFile.value;
    } catch (error) {
      setStatus("素材列表载入失败：" + error.message, "error");
    }
  }

  function renderHeroList() {
    clear(ui.heroList);
    if (!app.importHeroes.length) {
      var empty = document.createElement("span");
      empty.className = "muted";
      empty.textContent = "Raw_Sheet 下没有发现定稿图集，也没有 staged 武将。";
      ui.heroList.appendChild(empty);
      return;
    }
    app.importHeroes.forEach(function (hero) {
      var button = document.createElement("button");
      button.type = "button";
      button.className = "hero-card";
      button.disabled = Boolean(app.heroJob);
      var title = document.createElement("span");
      title.className = "hero-card-title";
      title.textContent = hero.name;
      var meta = document.createElement("span");
      meta.className = "hero-card-meta";
      meta.textContent = hero.sheets.length
        ? hero.sheets.length + " 个 sheet 状态"
        : "仅 staged 帧组";
      button.appendChild(title);
      button.appendChild(meta);
      if (hero.staged) {
        var staged = document.createElement("span");
        staged.className = "hero-staged";
        staged.textContent = "已入库（staging）";
        button.appendChild(staged);
      }
      button.addEventListener("click", function () { chooseHero(hero); });
      ui.heroList.appendChild(button);
    });
  }

  async function loadImportHeroes(keepStatus) {
    ui.heroRefresh.disabled = true;
    try {
      app.importHeroes = await api("/api/import/heroes");
      renderHeroList();
      if (!keepStatus) {
        ui.heroStatus.textContent = "已发现 " + app.importHeroes.length + " 名武将。";
      }
    } catch (error) {
      ui.heroStatus.textContent = "武将发现失败：" + error.message;
    } finally {
      ui.heroRefresh.disabled = Boolean(app.heroJob);
    }
  }

  async function chooseHero(hero) {
    if (app.heroJob) return;
    clear(ui.heroResultList);
    if (hero.staged && hero.sheets.length === 0) {
      ui.heroStatus.textContent = "正在载入 " + hero.base_key + "…";
      try {
        await loadGroup({ base_key: hero.base_key });
        ui.heroStatus.textContent = "已从 staging 载入 " + hero.base_key + "。";
      } catch (error) {
        ui.heroStatus.textContent = "载入失败：" + error.message;
      }
      return;
    }
    app.selectedHero = hero;
    ui.heroDialogBase.value = hero.base_key;
    ui.heroDialogCanvas.value = "64x64";
    ui.heroDialogSummary.textContent = hero.name + " · "
      + hero.sheets.map(function (sheet) { return sheet.state; }).join("、");
    ui.heroDialogStatus.textContent = "";
    ui.heroDialogConfirm.disabled = false;
    ui.heroDialog.showModal();
  }

  function renderHeroResults(results) {
    clear(ui.heroResultList);
    (results || []).forEach(function (result) {
      var row = document.createElement("div");
      row.className = "import-result " + (result.ok ? "ok" : "error");
      row.textContent = result.ok
        ? "✓ " + result.state + " · " + result.frames + " 帧"
        : "✕ " + result.state + " · " + (result.error || "导入失败");
      ui.heroResultList.appendChild(row);
    });
  }

  async function importSelectedHero(event) {
    event.preventDefault();
    var hero = app.selectedHero;
    if (!hero || app.heroJob) return;
    var baseKey = ui.heroDialogBase.value.trim();
    var canvas = ui.heroDialogCanvas.value.trim().toLowerCase();
    if (!baseKey || !/^\d{2,4}x\d{2,4}$/.test(canvas)) {
      ui.heroDialogStatus.textContent = "请检查 base_key 与 WxH 画布。";
      return;
    }
    ui.heroDialog.close();
    ui.heroStatus.textContent = "正在一键导入 " + hero.name + " 的 " + hero.sheets.length + " 个状态…";
    clear(ui.heroResultList);
    beginImportRequest("hero");
    try {
      var accepted = await api("/api/import/hero", {
        method: "POST",
        body: JSON.stringify({ name: hero.name, base_key: baseKey, canvas: canvas }),
      });
      if (!accepted.job_id) throw new Error("本地服务未返回 job_id");
      startImportPolling("hero", accepted.job_id, async function (job) {
        if (job.phase === "failed" || !job.results) {
          ui.heroStatus.textContent = "一键导入失败：" + (job.error || "后台作业失败");
          return;
        }
        var response = job.results;
        var results = response.results || [];
        renderHeroResults(results);
        var successful = results.filter(function (item) { return item.ok; }).length;
        ui.heroStatus.textContent = response.ok
          ? "导入完成：" + successful + "/" + results.length + " 状态，已自动载入 " + baseKey + "。"
          : "导入未全部通过：" + successful + "/" + results.length + " 状态。";
        if (response.ok || successful > 0) {
          app.frameLibrary = null;
          app.imageCache.clear();
          await loadGroup({ base_key: baseKey });
        }
        await loadImportHeroes(true);
      }, function (error) {
        ui.heroStatus.textContent = "一键导入进度读取失败：" + error.message;
      });
    } catch (error) {
      failImportRequest("hero", error);
      ui.heroStatus.textContent = "一键导入失败：" + error.message;
    }
  }

  function onImportSheetChange() {
    var rel = ui.importSheet.value;
    ui.importRun.disabled = !rel;
    if (!rel) {
      ui.importPreview.classList.add("hidden");
      return;
    }
    ui.importPreview.src = "/api/import/image?path=" + encodeURIComponent(rel);
    ui.importPreview.classList.remove("hidden");
    var guess = inferFromSheet(rel);
    if (guess.base && !ui.importBase.value.trim()) ui.importBase.value = guess.base;
    if (guess.state) ui.importState.value = guess.state;
    if (guess.mode) ui.importMode.value = guess.mode;
    if (guess.split_mode) ui.importSplitMode.value = guess.split_mode;
  }

  function importCanvasSettings() {
    var canvas = ui.importCanvasPreset.value === "custom"
      ? ui.importCanvasCustom.value.trim().toLowerCase()
      : ui.importCanvasPreset.value;
    if (!/^\d{2,4}x\d{2,4}$/.test(canvas)) {
      throw new Error("目标画布请填写 WxH，例如 64x64");
    }
    var ext = [
      Number(ui.importExtLeft.value),
      Number(ui.importExtRight.value),
      Number(ui.importExtTop.value),
    ];
    var hide = ui.importHideHp.value;
    var hasSidecar = ext.some(function (value) { return value > 0; }) || hide !== "";
    if (hasSidecar && (canvas !== "64x64" || !ui.importFixedCanvas.checked)) {
      throw new Error("扩展画布仅支持逻辑 64x64 + fixed_canvas");
    }
    var settings = { canvas: canvas, fixed_canvas: ui.importFixedCanvas.checked };
    if (hasSidecar) {
      settings.ext = ext;
      if (hide !== "") settings.hide_hp = hide === "true";
    }
    return settings;
  }

  function onImportCanvasPresetChange() {
    var preset = ui.importCanvasPreset.value;
    ui.importCanvasCustom.classList.toggle("hidden", preset !== "custom");
    if (preset === "64x64") ui.importFixedCanvas.checked = true;
    if (preset === "256x384") ui.importFixedCanvas.checked = false;
  }

  async function runImportSheet() {
    var payload;
    try {
      payload = Object.assign({
        sheet: ui.importSheet.value,
        base_key: ui.importBase.value.trim(),
        state: ui.importState.value.trim(),
        count: parseInt(ui.importCount.value, 10),
        rows: parseInt(ui.importRows.value, 10),
        cols: parseInt(ui.importCols.value, 10),
        split_mode: ui.importSplitMode.value,
        mode: ui.importMode.value,
      }, importCanvasSettings());
    } catch (error) {
      ui.importStatus.textContent = error.message;
      return;
    }
    if (!payload.sheet || !payload.base_key || !payload.state) {
      ui.importStatus.textContent = "需选择图集并填写 base_key 与 state。";
      return;
    }
    ui.importRun.disabled = true;
    ui.importStatus.textContent = "切帧中…";
    try {
      var response = await api("/api/import/run", {
        method: "POST",
        body: JSON.stringify(payload),
      });
      if (!response.ok) {
        ui.importStatus.textContent = "切帧失败：" + (response.error || "未知错误");
        return;
      }
      var frames = (response.result && response.result.frames) || [];
      app.frameLibrary = null;
      app.imageCache.clear();
      await loadGroup({ base_key: payload.base_key });
      ui.importStatus.textContent = "已导入 " + frames.length + " 帧并载入："
        + payload.base_key + " / " + payload.state + "。";
      await loadImportHeroes(true);
    } catch (error) {
      ui.importStatus.textContent = "切帧失败：" + error.message;
    } finally {
      ui.importRun.disabled = !ui.importSheet.value;
    }
  }

  function onVideoChange() {
    var rel = ui.videoFile.value;
    ui.videoRun.disabled = Boolean(app.videoJob) || !rel;
    if (!rel) return;
    var syntheticSheet = rel.replace(/\.(?:mp4|mov|webm|gif)$/i, ".png");
    var guess = inferFromSheet(syntheticSheet);
    if (guess.base && !ui.videoBase.value.trim()) ui.videoBase.value = guess.base;
    if (guess.state && !ui.videoState.value.trim()) ui.videoState.value = guess.state;
  }

  function onVideoSamplingChange() {
    var byStep = ui.videoSampling.value === "step";
    ui.videoSamplingValue.min = byStep ? "1" : "0.1";
    ui.videoSamplingValue.step = byStep ? "1" : "0.1";
    ui.videoSamplingValue.value = byStep ? "1" : "12";
  }

  async function runVideoImport() {
    if (app.videoJob) return;
    var samplingValue = Number(ui.videoSamplingValue.value);
    var payload = {
      video_rel: ui.videoFile.value,
      base_key: ui.videoBase.value.trim(),
      state: ui.videoState.value.trim(),
      canvas: ui.videoCanvas.value.trim().toLowerCase(),
    };
    payload[ui.videoSampling.value] = samplingValue;
    if (ui.videoStart.value.trim()) payload.start = Number(ui.videoStart.value);
    if (ui.videoEnd.value.trim()) payload.end = Number(ui.videoEnd.value);
    if (!payload.video_rel || !payload.base_key || !payload.state
        || !/^\d{2,4}x\d{2,4}$/.test(payload.canvas)
        || !Number.isFinite(samplingValue) || samplingValue <= 0) {
      ui.videoStatus.textContent = "请检查视频、base_key、state、抽帧数值与 WxH 画布。";
      return;
    }
    ui.videoStatus.textContent = "正在抽帧并标准化…";
    beginImportRequest("video");
    try {
      var accepted = await api("/api/import/video", {
        method: "POST",
        body: JSON.stringify(payload),
      });
      if (!accepted.job_id) throw new Error("本地服务未返回 job_id");
      startImportPolling("video", accepted.job_id, async function (job) {
        if (job.phase === "failed" || !job.results) {
          ui.videoStatus.textContent = "视频导入失败：" + (job.error || "后台作业失败");
          return;
        }
        var response = job.results;
        if (!response.ok) {
          ui.videoStatus.textContent = "视频导入失败：" + (response.error || job.error || "未知错误");
          return;
        }
        app.frameLibrary = null;
        app.imageCache.clear();
        await loadGroup({ base_key: payload.base_key });
        ui.videoStatus.textContent = "已导入 " + response.extracted.frames + " 帧并载入 "
          + payload.base_key + (response.extracted.truncated ? "（达到 500 帧上限，已截断）" : "") + "。";
        await loadImportHeroes(true);
      }, function (error) {
        ui.videoStatus.textContent = "视频导入进度读取失败：" + error.message;
      });
    } catch (error) {
      failImportRequest("video", error);
      ui.videoStatus.textContent = "视频导入失败：" + error.message;
    }
  }

  Array.from(document.querySelectorAll("[data-import-entry]")).forEach(function (entry) {
    entry.addEventListener("toggle", function () {
      if (!entry.open) {
        if (entry.contains(ui.heroProgress)) pauseImportPolling("hero");
        if (entry.contains(ui.videoProgress)) pauseImportPolling("video");
        return;
      }
      document.querySelectorAll("[data-import-entry]").forEach(function (other) {
        if (other !== entry) other.open = false;
      });
      if (entry.contains(ui.heroProgress)) resumeImportPolling("hero");
      if (entry.contains(ui.videoProgress)) resumeImportPolling("video");
    });
  });
  document.addEventListener("visibilitychange", function () {
    if (document.hidden) {
      pauseImportPolling("hero");
      pauseImportPolling("video");
    } else {
      resumeImportPolling("hero");
      resumeImportPolling("video");
    }
  });
  window.addEventListener("pagehide", function () {
    pauseImportPolling("hero");
    pauseImportPolling("video");
  });
  window.addEventListener("pageshow", function () {
    resumeImportPolling("hero");
    resumeImportPolling("video");
  });
  ui.importRefresh.addEventListener("click", function () {
    loadImportSources();
    loadImportHeroes();
  });
  ui.importSheet.addEventListener("change", onImportSheetChange);
  ui.importCanvasPreset.addEventListener("change", onImportCanvasPresetChange);
  ui.importRun.addEventListener("click", runImportSheet);
  ui.heroRefresh.addEventListener("click", function () { loadImportHeroes(); });
  ui.heroDialogCancel.addEventListener("click", function () { ui.heroDialog.close(); });
  ui.heroDialogForm.addEventListener("submit", importSelectedHero);
  ui.videoFile.addEventListener("change", onVideoChange);
  ui.videoSampling.addEventListener("change", onVideoSamplingChange);
  ui.videoRun.addEventListener("click", runVideoImport);

  ui.reset.addEventListener("click", resetBlockedLoad);
  ui.stateSelect.addEventListener("change", function () {
    app.currentState = ui.stateSelect.value;
    app.fxState = app.currentState;
    app.selectedSources = new Set();
    app.selectedSequence = new Set();
    app.sourceAnchor = null;
    app.sequenceAnchor = null;
    app.previewIndex = 0;
    renderState();
    renderFxStateOptions();
    loadFxMix();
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
  ui.bundleExport.addEventListener("click", exportBundle);

  async function boot() {
    if (!Model) {
      setStatus("纯模型脚本未载入", "error");
      return;
    }
    try {
      app.config = await api("/api/config");
      ui.selectedDuration.value = String(app.config.defaultDur);
      ui.stateDuration.value = String(app.config.defaultDur);
      await Promise.all([loadImportSources(), loadImportHeroes()]);
      setStatus("本地服务已连接", "ok");
    } catch (error) {
      setStatus(error.message, "error");
    }
    setEditorAvailability();
  }

  boot();
}());
