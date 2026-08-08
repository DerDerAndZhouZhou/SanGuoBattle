"use strict";

(function exposeFrameTunerApp(root, factory) {
  const commonJs = typeof module === "object" && module.exports;
  const api = factory(
    commonJs ? require("../shared/project-model") : root.FrameTunerProjectModel,
    commonJs ? require("../shared/timeline-model") : root.FrameTunerTimelineModel,
    commonJs ? require("./project-commands") : root.FrameTunerProjectCommands,
    commonJs ? require("./editor-store") : root.FrameTunerEditorStore,
    commonJs ? require("./job-view") : root.FrameTunerJobView,
    commonJs ? require("./import-view") : root.FrameTunerImportView,
    commonJs ? require("./properties-view") : root.FrameTunerPropertiesView,
    commonJs ? require("./timeline-view") : root.FrameTunerTimelineView,
    commonJs ? require("./preview-interaction") : root.FrameTunerPreviewInteraction,
    root,
  );
  if (commonJs) {
    module.exports = api;
    return;
  }
  root.FrameTunerApp = api;
}(globalThis, function createAppModule(
  ProjectModel,
  TimelineModel,
  Commands,
  EditorStore,
  JobView,
  ImportView,
  PropertiesView,
  TimelineView,
  PreviewInteraction,
  root,
) {
  function foregroundSurface(kind) {
    return ImportView.inlineActionForKind(kind) ? "import" : "header";
  }

  let activeInstance = null;

  async function start({api = root.frameTuner, documentRef = root.document} = {}) {
    if (!api || typeof api.bootstrap !== "function") {
      throw new Error("Frame Tuner desktop API is unavailable");
    }
    if (!documentRef) throw new Error("renderer document is unavailable");
    if (activeInstance) activeInstance.destroy();
    const instance = createApp({api, documentRef, windowRef: documentRef.defaultView || root});
    activeInstance = instance;
    try {
      await instance.initialize();
      return instance;
    } catch (error) {
      if (activeInstance === instance) activeInstance = null;
      instance.destroy();
      throw error;
    }
  }

  function destroy() {
    if (!activeInstance) return;
    const instance = activeInstance;
    activeInstance = null;
    instance.destroy();
  }

  function instance() {
    return activeInstance;
  }

  function getSnapshot() {
    if (!activeInstance) throw new Error("Frame Tuner is not started");
    return activeInstance.getSnapshot();
  }

  function getPlacementTarget() {
    if (!activeInstance) throw new Error("Frame Tuner is not started");
    return activeInstance.getPlacementTarget();
  }

  function actions() {
    if (!activeInstance) throw new Error("Frame Tuner is not started");
    return activeInstance.actions;
  }

  function createApp({api, documentRef, windowRef}) {
    const elements = requiredElements(documentRef);
    const previewCache = new Map();
    const previewPromises = new Map();
    const previewImages = new Map();
    const removers = [];
    let store = null;
    let jobView = null;
    let importView = null;
    let propertiesView = null;
    let timelineView = null;
    let offProgress = null;
    let placementTarget = null;
    let pixelsPerSecond = Number(elements.pixelsPerSecond.value);
    let fileName = "";
    let currentTime = 0;
    let playing = false;
    let animationFrame = null;
    let lastTick = null;
    let drawVersion = 0;
    let previewDrag = null;
    let disposed = false;
    let operationTail = Promise.resolve();
    let foregroundOperation = null;

    function enqueueOperation(operation) {
      const task = operationTail.then(() => {
        if (disposed) throw new Error("Frame Tuner is closed");
        return operation();
      });
      operationTail = task.catch(() => {});
      return task;
    }

    function runQueued(operation) {
      return enqueueOperation(() => {
        clearError();
        return operation();
      }).catch((error) => {
        showError(error);
        render();
        return undefined;
      });
    }

    function beginForeground(kind, label) {
      if (foregroundOperation) throw new Error("当前任务仍在执行");
      const inlineAction = ImportView.inlineActionForKind(kind);
      const operation = {
        kind,
        label,
        surface: foregroundSurface(kind),
        inlineAction,
        jobId: "",
        cancelRequested: false,
        cancelPending: false,
        cancelDecision: null,
        lastProgress: null,
        progressOpen: false,
        applying: false,
      };
      foregroundOperation = operation;
      clearError();
      if (operation.inlineAction) {
        showStatus("");
        clearError();
        importView.beginInlineTask(operation.inlineAction, elements.jobProgress);
      }
      importView.setBusy(true);
      elements.saveAnimation.disabled = true;
      elements.exportAnimation.disabled = true;
      elements.exportVfx.disabled = true;
      elements.flattenFrames.disabled = true;
      jobView.begin({kind, label, surface: operation.surface});
      elements.messageStack.hidden = operation.surface === "header";
      return operation;
    }

    function finishForeground(operation) {
      if (foregroundOperation !== operation) return;
      jobView.finish();
      importView.finishInlineTask(operation.inlineAction);
      elements.messageStack.hidden = false;
      importView.setBusy(false);
      elements.saveAnimation.disabled = false;
      elements.exportAnimation.disabled = false;
      elements.exportVfx.disabled = false;
      elements.flattenFrames.disabled = false;
      foregroundOperation = null;
    }

    function runForeground(kind, label, operation) {
      let foreground;
      try {
        foreground = beginForeground(kind, label);
      } catch (error) {
        showError(error);
        return Promise.resolve(undefined);
      }
      let callbackStarted = false;
      return enqueueOperation(async () => {
        callbackStarted = true;
        foreground.progressOpen = true;
        try {
          const result = await operation();
          await settleForegroundCancellation(foreground);
          if (foreground.cancelRequested) {
            presentForegroundResult(
              foreground,
              "canceled",
              `已取消${label}；当前工程未改变。`,
            );
            return undefined;
          }
          if (foreground.inlineAction) {
            const tone = result && result.tone === "canceled" ? "canceled" : "success";
            presentForegroundResult(
              foreground,
              tone,
              result && result.message || (tone === "canceled" ? "操作已取消" : "操作完成"),
            );
          }
          return result;
        } catch (error) {
          await settleForegroundCancellation(foreground);
          if (foreground.cancelRequested) {
            presentForegroundResult(
              foreground,
              "canceled",
              `已取消${label}；当前工程未改变。`,
            );
            return undefined;
          }
          const displayError = kind === "hero"
            ? new Error(
              `一键导入整角色失败；当前工程未改变：${safeErrorMessage(error)}`,
            )
            : error;
          presentForegroundResult(
            foreground,
            "failed",
            safeErrorMessage(displayError),
          );
          return undefined;
        } finally {
          finishForeground(foreground);
        }
      }).catch((error) => {
        if (!callbackStarted && !disposed) {
          presentForegroundResult(foreground, "failed", safeErrorMessage(error));
          finishForeground(foreground);
        }
        return undefined;
      });
    }

    function presentForegroundResult(operation, tone, text) {
      if (operation.inlineAction) {
        importView.showInlineResult(operation.inlineAction, tone, text);
        return;
      }
      if (tone === "failed") showError(new Error(text));
      else showStatus(text);
    }

    async function cancelForeground() {
      const operation = foregroundOperation;
      if (!operation || !operation.jobId || operation.cancelRequested || operation.cancelPending
          || operation.applying) return;
      operation.cancelPending = true;
      jobView.markCanceling();
      let request;
      try {
        request = api.cancelJob(operation.jobId);
      } catch (error) {
        request = Promise.reject(error);
      }
      const decision = Promise.resolve(request).then((result) => {
        if (!result || result.accepted !== true) throw new Error("取消请求未被接受");
        if (foregroundOperation === operation) {
          operation.cancelPending = false;
          operation.cancelRequested = true;
        }
        return true;
      }, (error) => {
        if (foregroundOperation !== operation) return;
        operation.cancelPending = false;
        operation.cancelRequested = false;
        if (operation.lastProgress) jobView.update(operation.lastProgress);
        presentForegroundResult(operation, "failed", safeErrorMessage(error));
        return false;
      }).catch((error) => {
        if (foregroundOperation !== operation) return false;
        operation.cancelPending = false;
        operation.cancelRequested = false;
        if (operation.lastProgress) jobView.update(operation.lastProgress);
        presentForegroundResult(operation, "failed", safeErrorMessage(error));
        return false;
      });
      operation.cancelDecision = decision;
      await decision;
    }

    async function settleForegroundCancellation(operation) {
      if (operation.cancelPending && operation.cancelDecision) {
        await operation.cancelDecision;
      }
      if (foregroundOperation !== operation) return false;
      if (operation.cancelRequested) return false;
      if (!operation.applying) {
        operation.progressOpen = false;
        operation.applying = true;
      }
      return true;
    }

    function acceptProgress(value) {
      const operation = foregroundOperation;
      if (!operation || !operation.progressOpen || operation.applying
          || !isJobProgress(value)) return;
      if (!operation.jobId) operation.jobId = value.jobId;
      if (operation.jobId !== value.jobId) return;
      if (operation.cancelRequested || operation.cancelPending) return;
      operation.lastProgress = {...value};
      jobView.update(value);
    }

    async function beginApplyingResult() {
      const operation = foregroundOperation;
      if (!operation) throw new Error("当前前台任务状态已失效");
      if (operation.applying) throw new Error("当前任务已在应用结果");
      if (!(await settleForegroundCancellation(operation))) return false;
      jobView.markApplying();
      return true;
    }

    const capturedAction = (capture, operation) => (...args) => {
      const operands = capture(...args);
      return runQueued(() => operation(operands));
    };

    function captureStateOperands() {
      return {stateName: store.getState().currentState};
    }

    function captureSelectionOperands(selections) {
      const snapshot = store.getState();
      return {
        stateName: snapshot.currentState,
        selection: cloneTokens(selections === undefined ? snapshot.selection : selections),
      };
    }

    const publicActions = Object.freeze({
      select: (token, modifiers) => {
        store.select(token, modifiers);
        placementTarget = null;
        cancelPreviewDrag();
        stopPlayback();
        const snapshot = requireCurrentState();
        currentTime = PreviewInteraction.columnStart(
          snapshot.document.states[snapshot.currentState].columns,
          token.columnId,
        );
        render();
      },
      boxSelect: (tokens, options) => {
        store.boxSelect(tokens, options);
        placementTarget = null;
        render();
      },
      checkRow: (rowId, checked) => {
        store.setCheckedVfxRow(rowId, checked);
        render();
      },
      setPlacementTarget: (rowId, columnId) => {
        placementTarget = {rowId, columnId};
        render();
      },
      updateRow: capturedAction((rowId, patch) => ({
        ...captureStateOperands(),
        rowId,
        patch: {...patch},
      }), async ({stateName, rowId, patch}) => {
        const snapshot = requireStateName(stateName);
        const candidate = Commands.updateEffectRow(
          snapshot.document,
          stateName,
          rowId,
          patch,
        );
        await commitCandidate(candidate);
      }),
      removeRow: capturedAction((rowId) => ({
        ...captureStateOperands(),
        rowId,
      }), async ({stateName, rowId}) => {
        const snapshot = requireStateName(stateName);
        const candidate = Commands.removeEffectRow(
          snapshot.document,
          stateName,
          rowId,
        );
        await commitCandidate(candidate);
      }),
      addEvent: capturedAction((columnId, name) => ({
        ...captureStateOperands(),
        columnId,
        name,
      }), async ({stateName, columnId, name}) => {
        if (!name) throw new Error("事件名称不能为空");
        const snapshot = requireStateName(stateName);
        const candidate = TimelineModel.addEvent(
          snapshot.document,
          stateName,
          columnId,
          name,
          randomId("event"),
        );
        await commitCandidate(candidate);
      }),
      renameEvent: capturedAction((eventId, name) => ({
        ...captureStateOperands(),
        eventId,
        name,
      }), async ({stateName, eventId, name}) => {
        if (!name) throw new Error("事件名称不能为空");
        const snapshot = requireStateName(stateName);
        const candidate = TimelineModel.renameEvent(
          snapshot.document,
          stateName,
          eventId,
          name,
        );
        await commitCandidate(candidate);
      }),
      removeEvent: capturedAction((eventId) => ({
        ...captureStateOperands(),
        eventId,
      }), async ({stateName, eventId}) => {
        const snapshot = requireStateName(stateName);
        const candidate = TimelineModel.removeEvent(
          snapshot.document,
          stateName,
          eventId,
        );
        await commitCandidate(candidate);
      }),
      moveEvent: capturedAction((eventId, columnId) => ({
        ...captureStateOperands(),
        eventId,
        columnId,
      }), async ({stateName, eventId, columnId}) => {
        const snapshot = requireStateName(stateName);
        const candidate = TimelineModel.moveEvent(
          snapshot.document,
          stateName,
          eventId,
          columnId,
        );
        await commitCandidate(candidate);
      }),
      duplicateColumns: capturedAction((columnIds) => {
        const snapshot = store.getState();
        return {
          stateName: snapshot.currentState,
          columnIds: [...(columnIds || selectedBodyColumnIds(snapshot))],
        };
      }, async ({stateName, columnIds}) => {
        const snapshot = requireStateName(stateName);
        const ids = columnIds;
        if (ids.length === 0) throw new Error("请先选择要复制的本体帧");
        const candidate = Commands.duplicateColumns(
          snapshot.document,
          stateName,
          ids,
        );
        await commitCandidate(candidate, {preserveTransient: true});
      }),
      moveColumns: capturedAction((columnIds, targetIndex) => ({
        ...captureStateOperands(),
        columnIds: [...columnIds],
        targetIndex,
      }), async ({stateName, columnIds, targetIndex}) => {
        const snapshot = requireStateName(stateName);
        const candidate = Commands.moveColumns(
          snapshot.document,
          stateName,
          columnIds,
          targetIndex,
        );
        await commitCandidate(candidate, {preserveTransient: true});
      }),
      removeSelections: capturedAction(
        (selections) => captureSelectionOperands(selections),
        async ({stateName, selection}) => {
          const snapshot = requireStateName(stateName);
          const targets = selection;
          if (targets.length === 0) throw new Error("请先选择要删除的帧或印记");
          const candidate = Commands.removeSelections(
            snapshot.document,
            stateName,
            targets,
          );
          await commitCandidate(candidate, {preserveTransient: true});
        }),
    });

    async function initialize() {
      installViews();
      bindControls();
      const response = await api.bootstrap();
      const recovery = response && response.recovery || {};
      const document = response && response.document;
      if (!document) throw new Error("启动时没有收到合法动画工程");
      store = EditorStore.createEditorStore(document, {dirty: recovery.restored === true});
      importView.setHeroNames(response && response.heroNames, currentProjectHeroName());
      importView.setHeroRefreshEnabled(true);
      if (recovery.restored) {
        showStatus("已恢复异常退出副本；请保存动画以保留修改。");
      } else if (!response.productConfigured) {
        showStatus("尚未配置 Product 目录；导出时将提示选择。");
      } else {
        showStatus("已就绪");
      }
      if (typeof api.onProgress === "function") {
        offProgress = api.onProgress(acceptProgress);
      }
      render();
    }

    function installViews() {
      jobView = JobView.createJobView({
        surfaces: {
          import: {
            panel: elements.jobProgress,
            label: elements.jobProgressLabel,
            bar: elements.jobProgressBar,
            percent: elements.jobProgressPercent,
            detail: elements.jobProgressDetail,
            cancelButton: elements.cancelJob,
          },
          header: {
            panel: elements.headerJobProgress,
            label: elements.headerJobLabel,
            bar: elements.headerJobBar,
            percent: elements.headerJobPercent,
            detail: elements.headerJobDetail,
            cancelButton: elements.headerCancelJob,
          },
        },
        onCancel: cancelForeground,
      });
      importView = ImportView.createImportView({
        root: elements.importSidebar,
        library: elements.assetLibrary,
        onAction: (action, settings) => {
          const labels = {
            sheet: "单图导入",
            hero: "一键导入整角色",
            video: "视频导入",
            open: "打开动画包",
          };
          runForeground(action, labels[action] || "当前任务", () => (
            handleImportAction(action, {...settings})
          ));
        },
        onAssetAction: (action, assetId) => {
          const operands = {
            ...captureSelectionOperands(),
            action,
            assetId,
            placement: readPlacementTarget(),
          };
          runQueued(() => handleAssetAction(operands));
        },
        onRequestPreview: loadPreview,
        onRefreshHeroes: () => {
          if (!store) return;
          runForeground("refresh", "刷新角色列表", refreshHeroNames);
        },
      });
      propertiesView = PropertiesView.createPropertiesView({
        root: elements.propertiesPanel,
        onTransformChange: (field, value) => {
          const operands = captureSelectionOperands();
          runQueued(() => applyTransform(field, value, operands));
        },
        onAssetChange: (assetId) => {
          const operands = captureSelectionOperands();
          runQueued(() => replaceSelectedAsset(assetId, operands));
        },
      });
      timelineView = TimelineView.createTimelineView({
        root: elements.timelineRoot,
        actions: publicActions,
        getPreview: (assetId) => previewCache.get(assetId) || "",
      });
    }

    function bindControls() {
      listen(elements.stateSelect, "change", () => {
        const stateName = elements.stateSelect.value;
        store.changeState(stateName);
        syncRecommendedFrameDuration(stateName);
        placementTarget = null;
        currentTime = 0;
        stopPlayback();
        render();
      });
      listen(elements.stateLoop, "change", () => {
        const checked = elements.stateLoop.checked;
        const operands = captureStateOperands();
        runQueued(() => updateStateSettings({loop: checked}, operands));
      });
      listen(elements.stateHideHp, "change", () => {
        const checked = elements.stateHideHp.checked;
        const operands = captureStateOperands();
        runQueued(() => updateStateSettings({hide_hp: checked}, operands));
      });
      listen(elements.overlayOrder, "change", () => {
        const value = elements.overlayOrder.value;
        const operands = captureStateOperands();
        runQueued(() => updateStateSettings({vfx_overlay_order: value}, operands));
      });
      listen(elements.durationSelected, "click", () => {
        const operands = {
          ...captureSelectionOperands(),
          duration: Number(elements.frameDuration.value),
        };
        runQueued(() => applyDuration(false, operands));
      });
      listen(elements.durationAll, "click", () => {
        const operands = {
          ...captureStateOperands(),
          duration: Number(elements.frameDuration.value),
        };
        runQueued(() => applyDuration(true, operands));
      });
      listen(elements.addEffectRow, "click", () => {
        const operands = captureStateOperands();
        runQueued(() => addEffectRow(operands));
      });
      listen(elements.saveAnimation, "click", () => (
        runForeground("save", "保存动画", save)
      ));
      listen(elements.exportVfx, "click", () => {
        const snapshot = store.getState();
        const operands = {
          stateName: snapshot.currentState,
          rowIds: [...snapshot.checkedVfxRowIds],
        };
        runForeground("export-vfx", "导出特效包", () => exportVfx(operands));
      });
      listen(elements.exportAnimation, "click", () => (
        runForeground("export-main", "导出动画包", exportMain)
      ));
      listen(elements.addBodyAssets, "click", () => {
        const assetIds = [...importView.getSelectedBodyAssetIds()];
        const operands = captureStateOperands();
        runQueued(() => appendBodyAssets(assetIds, operands));
      });
      listen(elements.duplicateColumns, "click", () => {
        publicActions.duplicateColumns().catch(() => {});
      });
      listen(elements.deleteSelections, "click", () => {
        publicActions.removeSelections().catch(() => {});
      });
      listen(elements.fitTimeline, "click", fitTimeline);
      listen(elements.pixelsPerSecond, "input", () => {
        pixelsPerSecond = Number(elements.pixelsPerSecond.value);
        render();
      });
      listen(elements.playToggle, "click", togglePlayback);
      listen(elements.previewCanvas, "pointerdown", beginPreviewDrag);
      listen(documentRef, "pointermove", movePreviewDrag);
      listen(documentRef, "pointerup", finishPreviewDrag);
      listen(elements.previewCanvas, "pointercancel", cancelPreviewDrag);
      listen(elements.previewCanvas, "lostpointercapture", (event) => {
        if (previewDrag && event.pointerId === previewDrag.pointerId) {
          cancelPreviewDrag();
        }
      });
      listen(elements.flattenFrames, "click", () => {
        const operands = captureStateOperands();
        runForeground("flatten", "烘焙派生帧", () => flattenFrames(operands));
      });
      listen(elements.timelineRoot, "wheel", (event) => {
        if (!event.ctrlKey) return;
        event.preventDefault();
        const factor = event.deltaY < 0 ? 1.15 : 1 / 1.15;
        pixelsPerSecond = clamp(pixelsPerSecond * factor, 40, 1600);
        elements.pixelsPerSecond.value = String(Math.round(pixelsPerSecond));
        render();
      }, {passive: false});
      listen(documentRef, "keydown", (event) => {
        if (event.key === "Escape" && previewDrag) {
          event.preventDefault();
          cancelPreviewDrag();
          return;
        }
        if ((event.ctrlKey || event.metaKey) && event.key.toLowerCase() === "s") {
          event.preventDefault();
          if (!foregroundOperation) runForeground("save", "保存动画", save);
        }
      });
    }

    async function commitCandidate(candidate, {
      preserveTransient = true,
      currentState,
    } = {}) {
      const response = await api.setDirty(candidate);
      const accepted = response && response.document || candidate;
      store.commitDocument(accepted, {
        preserveTransient,
        ...(currentState === undefined ? {} : {currentState}),
      });
      placementTarget = preserveTransient ? placementTarget : null;
      validatePlacementTarget();
      render();
      return store.getState();
    }

    function validatePlacementTarget() {
      if (!placementTarget) return;
      const snapshot = store.getState();
      const state = snapshot.currentState === null
        ? null
        : snapshot.document.states[snapshot.currentState];
      const hasColumn = state
        && state.columns.some((column) => column.id === placementTarget.columnId);
      const hasRow = state
        && state.effect_rows.some((row) => row.id === placementTarget.rowId);
      if (!hasColumn || !hasRow) placementTarget = null;
    }

    async function updateStateSettings(patch, {stateName}) {
      const snapshot = requireStateName(stateName);
      const candidate = Commands.setStateSettings(
        snapshot.document,
        stateName,
        patch,
      );
      await commitCandidate(candidate);
    }

    async function applyDuration(all, {stateName, selection = [], duration}) {
      const snapshot = requireStateName(stateName);
      if (!all && selection.length === 0) {
        throw new Error("请先选择要修改时长的帧");
      }
      const candidate = all
        ? TimelineModel.applyAllDuration(snapshot.document, stateName, duration)
        : TimelineModel.applySelectedDuration(
          snapshot.document,
          stateName,
          selection,
          duration,
        );
      await commitCandidate(candidate);
    }

    async function addEffectRow({stateName}) {
      const snapshot = requireStateName(stateName);
      const candidate = Commands.addEffectRow(snapshot.document, stateName, {
        name: "新特效行",
        output: "embedded",
        embedded_order: "above",
        vfx_id: "",
      });
      await commitCandidate(candidate);
    }

    async function applyTransform(field, value, operands) {
      await applyTransformPatch({[field]: value}, operands);
    }

    async function applyTransformPatch(patch, {stateName, selection}) {
      const snapshot = requireStateName(stateName);
      if (selection.length === 0) throw new Error("请先选择本体帧或特效印记");
      const candidate = TimelineModel.applySelectionTransform(
        snapshot.document,
        selection,
        patch,
      );
      await commitCandidate(candidate);
    }

    function beginPreviewDrag(event) {
      if (event.button !== 0 || event.isPrimary === false || playing || previewDrag) return;
      const snapshot = requireCurrentState();
      const token = PreviewInteraction.singleBodySelection(snapshot);
      if (!token) return;
      const state = snapshot.document.states[snapshot.currentState];
      const column = state.columns.find((candidate) => candidate.id === token.columnId);
      if (!column) return;
      const bounds = elements.previewCanvas.getBoundingClientRect();
      const displayWidth = elements.previewCanvas.clientWidth || bounds.width;
      const displayHeight = elements.previewCanvas.clientHeight || bounds.height;
      if (displayWidth <= 0 || displayHeight <= 0) return;

      currentTime = PreviewInteraction.columnStart(state.columns, token.columnId);
      timelineView.setPlayhead(currentTime);
      previewDrag = {
        pointerId: event.pointerId,
        token: {...token},
        stateName: snapshot.currentState,
        startClientX: event.clientX,
        startClientY: event.clientY,
        displayWidth,
        displayHeight,
        canvasWidth: elements.previewCanvas.width,
        canvasHeight: elements.previewCanvas.height,
        start: {
          x: column.transform.x,
          y: column.transform.y,
        },
        current: {
          x: column.transform.x,
          y: column.transform.y,
        },
        moved: false,
        finishing: false,
      };
      if (typeof elements.previewCanvas.setPointerCapture === "function") {
        elements.previewCanvas.setPointerCapture(event.pointerId);
      }
      elements.previewOffset.textContent = offsetLabel(previewDrag.current);
      elements.previewOffset.hidden = false;
      updatePreviewDragAffordance(snapshot);
      drawPreview();
      event.preventDefault();
    }

    function movePreviewDrag(event) {
      if (!previewDrag
          || previewDrag.finishing
          || event.pointerId !== previewDrag.pointerId) return;
      const delta = PreviewInteraction.logicalDragDelta({
        startClientX: previewDrag.startClientX,
        startClientY: previewDrag.startClientY,
        clientX: event.clientX,
        clientY: event.clientY,
        rectWidth: previewDrag.displayWidth,
        rectHeight: previewDrag.displayHeight,
        canvasWidth: previewDrag.canvasWidth,
        canvasHeight: previewDrag.canvasHeight,
      });
      const moved = delta.x !== 0 || delta.y !== 0;
      previewDrag.current = moved
        ? PreviewInteraction.offsetFromDrag(previewDrag.start, delta)
        : {...previewDrag.start};
      previewDrag.moved = moved && (
        previewDrag.current.x !== previewDrag.start.x
        || previewDrag.current.y !== previewDrag.start.y
      );
      elements.previewOffset.textContent = offsetLabel(previewDrag.current);
      drawPreview();
      event.preventDefault();
    }

    function finishPreviewDrag(event) {
      if (!previewDrag
          || previewDrag.finishing
          || event.pointerId !== previewDrag.pointerId) return;
      const drag = previewDrag;
      if (!drag.moved) {
        clearPreviewDragState({redraw: true});
        return;
      }
      drag.finishing = true;
      releasePreviewPointer(drag);
      const operands = {
        stateName: drag.stateName,
        selection: [{...drag.token}],
      };
      const patch = {...drag.current};
      runQueued(async () => {
        try {
          await applyTransformPatch(patch, operands);
        } finally {
          if (previewDrag === drag) {
            clearPreviewDragState({redraw: false});
            render();
          }
        }
      });
      event.preventDefault();
    }

    function cancelPreviewDrag(event) {
      if (!previewDrag || previewDrag.finishing) return;
      if (event && Number.isInteger(event.pointerId)
          && event.pointerId !== previewDrag.pointerId) return;
      clearPreviewDragState({redraw: true});
    }

    function clearPreviewDragState({redraw}) {
      const drag = previewDrag;
      previewDrag = null;
      if (drag) releasePreviewPointer(drag);
      elements.previewOffset.hidden = true;
      elements.previewStage.classList.remove("dragging");
      if (store && !disposed) updatePreviewDragAffordance(store.getState());
      if (redraw && store && !disposed) drawPreview();
    }

    function releasePreviewPointer(drag) {
      if (!drag || typeof elements.previewCanvas.hasPointerCapture !== "function") return;
      if (elements.previewCanvas.hasPointerCapture(drag.pointerId)) {
        elements.previewCanvas.releasePointerCapture(drag.pointerId);
      }
    }

    function validatePreviewDrag(snapshot) {
      if (!previewDrag) return;
      const selected = PreviewInteraction.singleBodySelection(snapshot);
      if (previewDrag.stateName === snapshot.currentState
          && selected
          && selected.columnId === previewDrag.token.columnId) return;
      clearPreviewDragState({redraw: false});
    }

    function updatePreviewDragAffordance(snapshot) {
      const enabled = !playing && PreviewInteraction.singleBodySelection(snapshot) !== null;
      elements.previewStage.classList.toggle("drag-enabled", enabled);
      elements.previewStage.classList.toggle("dragging", previewDrag !== null);
    }

    function offsetLabel(offset) {
      return `水平位置 ${offset.x} · 垂直位置 ${offset.y}`;
    }

    async function replaceSelectedAsset(assetId, {stateName, selection}) {
      const snapshot = requireStateName(stateName);
      if (selection.length !== 1) throw new Error("换素材只支持单项选择");
      const candidate = Commands.replaceSelectionAsset(
        snapshot.document,
        selection[0],
        assetId,
      );
      await commitCandidate(candidate);
    }

    async function appendBodyAssets(assetIds, {stateName: capturedStateName}) {
      const snapshot = store.getState();
      if (!Array.isArray(assetIds) || assetIds.length === 0) {
        throw new Error("请先在素材库勾选本体素材");
      }
      const fallback = snapshot.document.assets[assetIds[0]].source_state;
      const stateName = capturedStateName || safeStateName(fallback, "imported");
      const candidate = Commands.appendBodyAssets(
        snapshot.document,
        stateName,
        assetIds,
      );
      await commitCandidate(candidate, {currentState: stateName, preserveTransient: false});
    }

    async function handleAssetAction({
      action,
      assetId,
      stateName,
      selection,
      placement,
    }) {
      if (action === "append-body") {
        await appendBodyAssets([assetId], {stateName});
        return;
      }
      if (action !== "place-stamp") return;
      const snapshot = requireStateName(stateName);
      let candidate;
      let placedAtTarget = false;
      if (placement) {
        candidate = Commands.placeStamp(
          snapshot.document,
          stateName,
          placement.rowId,
          placement.columnId,
          assetId,
        );
        placedAtTarget = true;
      } else if (selection.length === 1
          && selection[0].kind === "stamp") {
        candidate = Commands.replaceSelectionAsset(
          snapshot.document,
          selection[0],
          assetId,
        );
      } else {
        throw new Error("请先点击特效行中的目标空格，或只选中一枚现有印记");
      }
      await commitCandidate(candidate, {preserveTransient: true});
      if (placedAtTarget && samePlacementTarget(placementTarget, placement)) {
        placementTarget = null;
        render();
      }
    }

    async function handleImportAction(action, settings) {
      clearError();
      if (action === "open") {
        const result = await api.openProject();
        if (!result || result.canceled) {
          return {tone: "canceled", message: "已取消打开动画包"};
        }
        previewCache.clear();
        previewPromises.clear();
        previewImages.clear();
        fileName = result.fileName || "";
        store.replaceDocument(result.document);
        placementTarget = null;
        currentTime = 0;
        stopPlayback();
        render();
        return {tone: "success", message: `已打开 ${fileName}`};
      }
      if (action === "hero") {
        return importHero(settings);
      }
      return importSheetOrVideo(action, settings);
    }

    async function importSheetOrVideo(action, settings) {
      assertImportSettings(action, settings);
      const selection = action === "video"
        ? await api.chooseVideo()
        : await api.chooseSheet();
      if (!selection || selection.canceled) {
        return {
          tone: "canceled",
          message: action === "video" ? "已取消视频导入" : "已取消单图导入",
        };
      }
      const snapshot = store.getState();
      const baseName = snapshot.document.base_key.split("/").at(-1);
      let result;
      if (action === "video") {
        const sampling = settings.videoSampling === "step"
          ? {step: settings.step}
          : {fps: settings.fps};
        result = await api.importVideo({
          selectionId: selection.selectionId,
          name_prefix: baseName,
          state: settings.state,
          kind: settings.kind,
          ...sampling,
          max_frames: 500,
          canvas: snapshot.document.canvas,
        });
      } else {
        result = await api.importSheet({
          selectionId: selection.selectionId,
          state: settings.state,
          kind: settings.kind,
          name_prefix: baseName,
          count: settings.count,
          cols: settings.cols,
          rows: settings.rows,
          split_mode: "cells",
          mode: "standard",
          canvas: snapshot.document.canvas,
          fixed_canvas: true,
        });
      }
      const applied = await consumeImportResult(result, {
        appendBody: settings.kind === "body",
        stateName: settings.state,
      });
      if (!applied) return {tone: "canceled", message: "操作已取消"};
      return {
        tone: "success",
        message: `${action === "video" ? "视频" : "单图"}导入完成`,
      };
    }

    async function importHero(settings) {
      if (!/^[a-z0-9]+(?:_[a-z0-9]+)*$/.test(settings.heroName)) {
        throw new Error("角色拼音名只能使用小写字母、数字和下划线");
      }
      if (store.getState().dirty
          && !windowRef.confirm("当前工程有未保存修改，仍要新建角色工程吗？")) {
        return {tone: "canceled", message: "已取消一键导入整角色"};
      }
      const blank = ProjectModel.createProject({
        baseKey: `hero/${settings.heroName}`,
      });
      const result = await api.importHero({
        name: settings.heroName,
        kind: "body",
        base_key: `hero/${settings.heroName}`,
        canvas: blank.canvas,
        states: [...Commands.HERO_ACTION_STATES],
      });
      if (!result || !Array.isArray(result.items) || !result.assetPatch
          || !Array.isArray(result.canvas) || !sameNumberArray(result.canvas, blank.canvas)
          || !result.stateCanvasExt || typeof result.stateCanvasExt !== "object"
          || Array.isArray(result.stateCanvasExt)
          || typeof result.importToken !== "string"
          || !/^[a-f0-9]{64}$/.test(result.importToken)) {
        throw new Error("整角色导入结果不完整");
      }
      let candidate = Commands.mergeImportedAssets(blank, result.assetPatch);
      const groups = new Map();
      result.items.forEach((item, occurrenceIndex) => {
        const metadata = result.assetPatch[item.assetId];
        if (!metadata) throw new Error("整角色导入帧缺少素材");
        if (metadata.kind !== "body") return;
        if (typeof item.source_state !== "string" || !/^[A-Za-z0-9_]+$/.test(item.source_state)
            || !Number.isInteger(item.source_index) || item.source_index < 0) {
          throw new Error("整角色导入帧缺少来源信息");
        }
        if (!groups.has(item.source_state)) groups.set(item.source_state, []);
        groups.get(item.source_state).push({
          assetId: item.assetId,
          index: item.source_index,
          occurrenceIndex,
        });
      });
      const states = [
        ...Commands.HERO_ACTION_STATES.filter((stateName) => groups.has(stateName)),
        ...[...groups.keys()]
          .filter((stateName) => !Commands.HERO_ACTION_STATES.includes(stateName))
          .sort(),
      ];
      if (states.length === 0) throw new Error("整角色导入没有产生本体帧");
      states.forEach((stateName) => {
        if (!Object.hasOwn(result.stateCanvasExt, stateName)) {
          throw new Error("整角色导入状态缺少画布扩展信息");
        }
        const assetIds = groups.get(stateName)
          .sort((left, right) => left.index - right.index
            || left.occurrenceIndex - right.occurrenceIndex)
          .map((value) => value.assetId);
        candidate = Commands.appendBodyAssets(candidate, stateName, assetIds, {
          canvasExt: result.stateCanvasExt[stateName],
        });
      });
      const validation = ProjectModel.validateProject(candidate);
      if (!validation.ok) {
        throw new Error(`整角色工程不合法：${validation.errors.join("; ")}`);
      }
      const frameCount = states.reduce(
        (sum, stateName) => sum + groups.get(stateName).length,
        0,
      );
      if (!(await beginApplyingResult())) {
        return {tone: "canceled", message: "操作已取消"};
      }
      const replaced = await api.replaceProject({
        document: candidate,
        importToken: result.importToken,
      });
      if (!replaced || !replaced.document
          || replaced.document.project_id !== candidate.project_id) {
        throw new Error("整角色工程替换失败");
      }
      const canonicalValidation = ProjectModel.validateProject(replaced.document);
      if (!canonicalValidation.ok) {
        throw new Error(`替换后的整角色工程不合法：${canonicalValidation.errors.join("; ")}`);
      }
      previewCache.clear();
      previewPromises.clear();
      previewImages.clear();
      rememberImportPreviews(result);
      fileName = "";
      placementTarget = null;
      currentTime = 0;
      stopPlayback();
      store.commitDocument(replaced.document, {
        currentState: states[0],
        preserveTransient: false,
      });
      render();
      return {
        tone: "success",
        message: `整角色导入完成：${settings.heroName} · ${states.length} 状态 / ${frameCount} 帧`,
      };
    }

    function currentProjectHeroName() {
      const baseKey = store.getState().document.base_key;
      const match = /^hero\/([a-z0-9]+(?:_[a-z0-9]+)*)$/.exec(baseKey);
      return match ? match[1] : "";
    }

    async function refreshHeroNames() {
      clearError();
      const result = await api.listHeroes();
      if (!result) return {tone: "canceled", message: "未选择 Product 目录"};
      const selected = importView.setHeroNames(
        result.canceled ? [] : result.names,
        currentProjectHeroName(),
      );
      if (result.canceled) {
        return {tone: "canceled", message: "未选择 Product 目录"};
      }
      return selected
        ? {
          tone: "success",
          message: `已刷新角色列表，共 ${Array.isArray(result.names) ? result.names.length : 0} 个`,
        }
        : {tone: "success", message: "未发现可导入的角色目录"};
    }

    async function consumeImportResult(result, {appendBody, stateName}) {
      if (!result || !result.assetPatch || !Array.isArray(result.items)) {
        throw new Error("导入结果不完整");
      }
      const snapshot = store.getState();
      let candidate = Commands.mergeImportedAssets(snapshot.document, result.assetPatch);
      if (appendBody) {
        const assetIds = result.items.map((item) => item.assetId);
        if (assetIds.length === 0) throw new Error("导入没有产生帧");
        candidate = Commands.appendBodyAssets(candidate, stateName, assetIds);
      }
      if (!(await beginApplyingResult())) return false;
      await commitCandidate(candidate, appendBody
        ? {currentState: stateName, preserveTransient: false}
        : {preserveTransient: false});
      rememberImportPreviews(result);
      render();
      return true;
    }

    function rememberImportPreviews(result) {
      result.items.forEach((item) => {
        if (item.preview) {
          previewCache.set(item.assetId, item.preview);
          previewImages.delete(item.assetId);
        }
      });
    }

    async function save() {
      const snapshot = store.getState();
      const result = await api.saveProject(snapshot.document);
      if (!result || result.canceled) return;
      store.markSaved(result.document);
      fileName = result.fileName || fileName;
      const size = formatBytes(result.bytes || 0);
      showStatus(result.overCommitGate
        ? `已保存 ${fileName}（${size}）；超过 90 MiB，可保存但不可标记为可提交`
        : `已保存 ${fileName}（${size}）`);
      render();
    }

    async function exportMain() {
      const before = store.getState().dirty;
      await api.exportMain(store.getState().document);
      if (store.getState().dirty !== before) throw new Error("导出意外改变了未保存状态");
      showStatus("动画包导出完成");
      render();
    }

    async function exportVfx({stateName, rowIds}) {
      const snapshot = requireStateName(stateName);
      if (rowIds.length === 0) {
        throw new Error("请先勾选当前状态中要导出的独立特效行");
      }
      const before = snapshot.dirty;
      await api.exportVfx(
        snapshot.document,
        stateName,
        rowIds,
      );
      if (store.getState().dirty !== before) throw new Error("导出意外改变了未保存状态");
      showStatus("独立特效包导出完成");
      render();
    }

    async function flattenFrames({stateName}) {
      const snapshot = requireStateName(stateName);
      const state = snapshot.document.states[stateName];
      const derivedState = uniqueDerivedState(snapshot.document, `${stateName}_baked`);
      const frames = state.columns.map((column) => ({
        baseAssetId: column.asset_id,
        effects: state.effect_rows
          .filter((row) => row.output === "embedded")
          .flatMap((row) => row.stamps
            .filter((stamp) => stamp.column_id === column.id)
            .map((stamp) => ({
              assetId: stamp.asset_id,
              transform: stamp.transform,
              order: row.embedded_order,
            }))),
      }));
      const result = await api.flattenFrames({
        frames,
        kind: "body",
        state: derivedState,
      });
      const applied = await consumeImportResult(
        result,
        {appendBody: true, stateName: derivedState},
      );
      if (!applied) return;
      showStatus(`已生成派生状态 ${derivedState}`);
    }

    async function loadPreview(assetId) {
      if (previewCache.has(assetId)) return previewCache.get(assetId);
      if (previewPromises.has(assetId)) return previewPromises.get(assetId);
      const promise = Promise.resolve(api.readAsset(assetId))
        .then((result) => {
          const preview = result && result.preview || "";
          previewCache.set(assetId, preview);
          previewPromises.delete(assetId);
          if (!disposed) {
            render();
            drawPreview();
          }
          return preview;
        })
        .catch((error) => {
          previewPromises.delete(assetId);
          throw error;
        });
      previewPromises.set(assetId, promise);
      return promise;
    }

    async function loadPreviewImage(assetId) {
      const source = await loadPreview(assetId);
      const cached = previewImages.get(assetId);
      if (cached && cached.source === source) return cached.promise;
      const entry = {
        source,
        promise: null,
      };
      entry.promise = loadImage(source, windowRef).catch((error) => {
        if (previewImages.get(assetId) === entry) previewImages.delete(assetId);
        throw error;
      });
      previewImages.set(assetId, entry);
      return entry.promise;
    }

    function render() {
      if (!store || disposed) return;
      const snapshot = store.getState();
      validatePreviewDrag(snapshot);
      updateTitle(snapshot);
      renderStateControls(snapshot);
      importView.renderAssets(snapshot.document, previewCache);
      timelineView.render(snapshot, {pixelsPerSecond, placementTarget});
      propertiesView.render(snapshot, store.getMixedTransform());
      elements.pixelsPerSecond.value = String(Math.round(pixelsPerSecond));
      elements.pixelsPerSecondValue.textContent = `${Math.round(pixelsPerSecond)} px/s`;
      timelineView.setPlayhead(currentTime);
      updatePreviewDragAffordance(snapshot);
      drawPreview();
    }

    function renderStateControls(snapshot) {
      const previous = elements.stateSelect.value;
      elements.stateSelect.replaceChildren();
      Object.keys(snapshot.document.states).forEach((stateName) => {
        const option = documentRef.createElement("option");
        option.value = stateName;
        option.textContent = stateName;
        option.selected = stateName === snapshot.currentState;
        elements.stateSelect.append(option);
      });
      elements.stateSelect.disabled = snapshot.currentState === null;
      const state = snapshot.currentState === null
        ? null
        : snapshot.document.states[snapshot.currentState];
      elements.stateLoop.disabled = !state;
      elements.stateHideHp.disabled = !state;
      elements.overlayOrder.disabled = !state;
      elements.stateLoop.checked = state ? state.loop : false;
      elements.stateHideHp.checked = state ? state.hide_hp : false;
      elements.overlayOrder.value = state ? state.vfx_overlay_order : "above";
      if (snapshot.currentState !== null && previous !== snapshot.currentState) {
        syncRecommendedFrameDuration(snapshot.currentState);
      }
    }

    function syncRecommendedFrameDuration(stateName) {
      elements.frameDuration.value = String(Commands.defaultDurationForState(stateName));
    }

    function updateTitle(snapshot) {
      const leaf = fileName || snapshot.document.base_key.split("/").at(-1) || "未保存动画";
      const [canvasWidth, canvasHeight] = snapshot.document.canvas;
      const legacyCanvas = canvasWidth === 64 && canvasHeight === 64;
      elements.projectName.textContent = leaf;
      elements.canvasModeBadge.textContent = legacyCanvas
        ? "旧 64×64 画布项目"
        : `${canvasWidth}×${canvasHeight} 逻辑画布`;
      elements.canvasModeBadge.dataset.legacy = String(legacyCanvas);
      documentRef.title = `Frame Tuner — ${leaf}${snapshot.dirty ? "*" : ""}`;
    }

    function fitTimeline() {
      const snapshot = requireCurrentState();
      const state = snapshot.document.states[snapshot.currentState];
      const duration = state.columns.reduce((sum, column) => sum + column.duration, 0);
      const available = Math.max(100, elements.timelineRoot.clientWidth - 486);
      pixelsPerSecond = clamp(available / duration, 40, 1600);
      render();
    }

    function togglePlayback() {
      if (playing) {
        stopPlayback();
        return;
      }
      cancelPreviewDrag();
      const snapshot = requireCurrentState();
      const total = TimelineModel.computeTimeline(
        snapshot.document.states[snapshot.currentState].columns,
        pixelsPerSecond,
      ).totalDuration;
      if (currentTime >= total) currentTime = 0;
      playing = true;
      lastTick = null;
      elements.playToggle.textContent = "暂停";
      updatePreviewDragAffordance(snapshot);
      animationFrame = windowRef.requestAnimationFrame(tick);
    }

    function tick(timestamp) {
      if (!playing || disposed) return;
      const snapshot = requireCurrentState();
      const state = snapshot.document.states[snapshot.currentState];
      const timeline = TimelineModel.computeTimeline(state.columns, pixelsPerSecond);
      if (lastTick !== null) currentTime += (timestamp - lastTick) / 1000;
      lastTick = timestamp;
      if (currentTime >= timeline.totalDuration) {
        if (state.loop) currentTime %= timeline.totalDuration;
        else {
          currentTime = timeline.totalDuration;
          stopPlayback();
        }
      }
      timelineView.setPlayhead(currentTime);
      drawPreview();
      if (playing) animationFrame = windowRef.requestAnimationFrame(tick);
    }

    function stopPlayback() {
      playing = false;
      lastTick = null;
      elements.playToggle.textContent = "播放";
      if (animationFrame !== null) windowRef.cancelAnimationFrame(animationFrame);
      animationFrame = null;
      if (store && !disposed) updatePreviewDragAffordance(store.getState());
    }

    async function drawPreview() {
      if (!store) return;
      const version = ++drawVersion;
      const snapshot = store.getState();
      const canvas = elements.previewCanvas;
      const state = snapshot.currentState === null
        ? null
        : snapshot.document.states[snapshot.currentState];
      const geometry = PreviewInteraction.previewGeometry(
        snapshot.document.canvas,
        state ? state.canvas_ext : [0, 0, 0],
      );
      applyPreviewGeometry(elements, geometry);
      const [canvasWidth, canvasHeight] = geometry.physicalCanvas;
      if (canvas.width !== canvasWidth) canvas.width = canvasWidth;
      if (canvas.height !== canvasHeight) canvas.height = canvasHeight;
      const context = canvas.getContext("2d");
      context.imageSmoothingEnabled = false;
      if (snapshot.currentState === null) {
        context.clearRect(0, 0, canvas.width, canvas.height);
        return;
      }
      const timeline = TimelineModel.computeTimeline(state.columns, 1);
      const time = Math.min(currentTime, Math.max(0, timeline.totalDuration - Number.EPSILON));
      const item = timeline.items.find((value) => time >= value.start && time < value.end)
        || timeline.items.at(-1);
      if (!item) return;
      const column = state.columns.find((value) => value.id === item.id);
      const below = [];
      const above = [];
      state.effect_rows.forEach((row) => {
        const stamp = row.stamps.find((value) => value.column_id === column.id);
        if (!stamp) return;
        const order = row.output === "embedded"
          ? row.embedded_order
          : state.vfx_overlay_order;
        (order === "below" ? below : above).push(stamp);
      });
      const bodyTransform = previewDrag
        && previewDrag.stateName === snapshot.currentState
        && previewDrag.token.columnId === column.id
        ? {...column.transform, ...previewDrag.current}
        : column.transform;
      const layers = [
        ...below.map((stamp) => ({assetId: stamp.asset_id, transform: stamp.transform})),
        {assetId: column.asset_id, transform: bodyTransform},
        ...above.map((stamp) => ({assetId: stamp.asset_id, transform: stamp.transform})),
      ];
      const loaded = await Promise.all(layers.map(async (layer) => ({
        ...layer,
        image: await loadPreviewImage(layer.assetId),
      }))).catch(() => null);
      if (version !== drawVersion || disposed) return;
      if (!loaded) {
        context.clearRect(0, 0, canvas.width, canvas.height);
        return;
      }
      context.clearRect(0, 0, canvas.width, canvas.height);
      loaded.forEach((layer) => drawLayer(context, geometry, layer.image, layer.transform));
    }

    function requireCurrentState() {
      const snapshot = store.getState();
      if (snapshot.currentState === null) throw new Error("当前工程还没有动画状态");
      return snapshot;
    }

    function requireStateName(stateName) {
      const snapshot = store.getState();
      if (stateName === null || !Object.hasOwn(snapshot.document.states, stateName)) {
        throw new Error("操作触发时的动画状态已不存在");
      }
      return snapshot;
    }

    function getSnapshot() {
      return store ? store.getState() : null;
    }

    function readPlacementTarget() {
      return placementTarget === null ? null : {...placementTarget};
    }

    function showStatus(message) {
      elements.statusMessage.textContent = String(message || "");
    }

    function clearError() {
      elements.errorMessage.textContent = "";
    }

    function showError(error) {
      elements.errorMessage.textContent = safeErrorMessage(error);
      return undefined;
    }

    function listen(target, eventName, listener, options) {
      target.addEventListener(eventName, listener, options);
      removers.push(() => target.removeEventListener(eventName, listener, options));
    }

    function destroyInstance() {
      if (disposed) return;
      cancelPreviewDrag();
      disposed = true;
      stopPlayback();
      if (offProgress) offProgress();
      removers.splice(0).forEach((remove) => remove());
      if (timelineView) timelineView.destroy();
      if (importView) importView.destroy();
      if (jobView) jobView.destroy();
      previewImages.clear();
    }

    return Object.freeze({
      actions: publicActions,
      destroy: destroyInstance,
      getPlacementTarget: readPlacementTarget,
      getSnapshot,
      initialize,
    });
  }

  function requiredElements(documentRef) {
    const selectors = {
      importSidebar: "#import-sidebar",
      propertiesPanel: "#properties-panel",
      timelineRoot: "#timeline-root",
      assetLibrary: "#asset-library",
      projectName: "#project-name",
      canvasModeBadge: "#canvas-mode-badge",
      messageStack: ".message-stack",
      statusMessage: "#status-message",
      errorMessage: "#error-message",
      jobProgress: "#job-progress",
      jobProgressLabel: "#job-progress-label",
      jobProgressBar: "#job-progress-bar",
      jobProgressPercent: "#job-progress-percent",
      jobProgressDetail: "#job-progress-detail",
      cancelJob: "#cancel-job",
      importSheet: "#import-sheet",
      importHero: "#import-hero",
      importVideo: "#import-video",
      openProject: "#open-project",
      refreshHeroes: "#refresh-heroes",
      headerJobProgress: "#header-job-progress",
      headerJobLabel: "#header-job-label",
      headerJobBar: "#header-job-bar",
      headerJobPercent: "#header-job-percent",
      headerJobDetail: "#header-job-detail",
      headerCancelJob: "#header-cancel-job",
      stateSelect: "#state-select",
      stateLoop: "#state-loop",
      stateHideHp: "#state-hide-hp",
      overlayOrder: "#vfx-overlay-order",
      frameDuration: "#frame-duration",
      durationSelected: "#duration-selected",
      durationAll: "#duration-all",
      addEffectRow: "#add-effect-row",
      saveAnimation: "#save-animation",
      exportVfx: "#export-vfx",
      exportAnimation: "#export-animation",
      addBodyAssets: "#add-body-assets",
      duplicateColumns: "#duplicate-columns",
      deleteSelections: "#delete-selections",
      fitTimeline: "#fit-timeline",
      pixelsPerSecond: "#pixels-per-second",
      pixelsPerSecondValue: "#pixels-per-second-value",
      playToggle: "#play-toggle",
      flattenFrames: "#flatten-frames",
      previewStage: "#preview-stage",
      previewCanvas: "#preview-canvas",
      previewLogicalGuide: "#preview-logical-guide",
      previewOffset: "#preview-offset",
    };
    return Object.fromEntries(Object.entries(selectors).map(([key, selector]) => {
      const value = documentRef.querySelector(selector);
      if (!value) throw new Error(`renderer element ${selector} is missing`);
      return [key, value];
    }));
  }

  function assertImportSettings(action, settings) {
    if (action !== "sheet" && action !== "video") {
      throw new TypeError(`unsupported settings action ${action}`);
    }
    if (!/^[A-Za-z0-9_]+$/.test(settings.state)) {
      throw new Error("状态名不合法");
    }
    if (settings.kind !== "body" && settings.kind !== "effect") {
      throw new Error("素材类型不合法");
    }
    if (action === "sheet") {
      for (const [name, value, minimum, maximum] of [
        ["横向切分", settings.cols, 1, 64],
        ["纵向切分", settings.rows, 1, 8],
        ["帧数", settings.count, 1, 64],
      ]) {
        if (!Number.isInteger(value) || value < minimum || value > maximum) {
          throw new Error(`${name}超出范围`);
        }
      }
      return;
    }
    if (settings.videoSampling !== "fps" && settings.videoSampling !== "step") {
      throw new Error("视频采样方式不合法");
    }
    if (settings.videoSampling === "fps"
        && (!Number.isFinite(settings.fps) || settings.fps <= 0 || settings.fps > 240)) {
      throw new Error("视频 FPS 超出范围");
    }
    if (settings.videoSampling === "step"
        && (!Number.isInteger(settings.step) || settings.step < 1)) {
      throw new Error("视频步长不合法");
    }
  }

  function isJobProgress(value) {
    return Boolean(value
      && typeof value.jobId === "string"
      && /^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$/.test(value.jobId)
      && typeof value.phase === "string"
      && value.phase.length > 0
      && Number.isInteger(value.current)
      && value.current >= 0
      && Number.isInteger(value.total)
      && value.total >= 0
      && typeof value.message === "string");
  }

  function selectedBodyColumnIds(snapshot) {
    return [...new Set(snapshot.selection
      .filter((token) => token.kind === "body")
      .map((token) => token.columnId))];
  }

  function cloneTokens(tokens) {
    if (!Array.isArray(tokens)) return [];
    return tokens.map((token) => ({...token}));
  }

  function samePlacementTarget(left, right) {
    return Boolean(left && right
      && left.rowId === right.rowId
      && left.columnId === right.columnId);
  }

  function sameNumberArray(left, right) {
    return Array.isArray(left) && Array.isArray(right)
      && left.length === right.length
      && left.every((value, index) => Number.isFinite(value) && value === right[index]);
  }

  function randomId(prefix) {
    const value = root.crypto && typeof root.crypto.randomUUID === "function"
      ? root.crypto.randomUUID()
      : `${Date.now().toString(36)}-${Math.random().toString(36).slice(2)}`;
    return `${prefix}-${value}`;
  }

  function safeStateName(value, fallback) {
    return typeof value === "string" && /^[A-Za-z0-9_]+$/.test(value) ? value : fallback;
  }

  function uniqueDerivedState(document, base) {
    let candidate = safeStateName(base, "baked");
    let suffix = 2;
    while (Object.hasOwn(document.states, candidate)) {
      candidate = `${base}_${suffix}`;
      suffix += 1;
    }
    return candidate;
  }

  function formatBytes(bytes) {
    if (bytes < 1024) return `${bytes} B`;
    if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(1)} KiB`;
    return `${(bytes / (1024 * 1024)).toFixed(1)} MiB`;
  }

  function safeErrorMessage(error) {
    return String(error && error.message || error || "操作失败")
      .replace(/^Error invoking remote method '[^']+':\s*/, "")
      .replace(/[\u0000-\u001f\u007f]/g, " ")
      .trim()
      .slice(0, 500) || "操作失败";
  }

  function loadImage(source, windowRef) {
    return new Promise((resolve, reject) => {
      if (!source) {
        reject(new Error("asset preview is unavailable"));
        return;
      }
      const image = new windowRef.Image();
      image.onload = () => resolve(image);
      image.onerror = () => reject(new Error("asset preview cannot be decoded"));
      image.src = source;
    });
  }

  function applyPreviewGeometry(elements, geometry) {
    const canvasLeft = (1 - geometry.display.widthScale) / 2;
    const canvasTop = (1 - geometry.display.heightScale) / 2;
    Object.assign(elements.previewCanvas.style, {
      left: `${canvasLeft * 100}%`,
      top: `${canvasTop * 100}%`,
      width: `${geometry.display.widthScale * 100}%`,
      height: `${geometry.display.heightScale * 100}%`,
    });
    Object.assign(elements.previewLogicalGuide.style, {
      left: `${(0.5 + geometry.guide.leftScale) * 100}%`,
      top: `${(0.5 + geometry.guide.topScale) * 100}%`,
      width: `${geometry.guide.widthScale * 100}%`,
      height: `${geometry.guide.heightScale * 100}%`,
    });
  }

  function drawLayer(context, geometry, image, transform) {
    const isStateCanvas = image.naturalWidth === geometry.physicalCanvas[0]
      && image.naturalHeight === geometry.physicalCanvas[1];
    const sourceAnchor = isStateCanvas
      ? geometry.logicalCenter
      : {x: image.naturalWidth / 2, y: image.naturalHeight / 2};
    context.save();
    context.globalAlpha = transform.opacity;
    context.translate(
      geometry.logicalCenter.x + transform.x,
      geometry.logicalCenter.y - transform.y,
    );
    context.scale(transform.scale_x, transform.scale_y);
    context.drawImage(image, -sourceAnchor.x, -sourceAnchor.y);
    context.restore();
  }

  function clamp(value, minimum, maximum) {
    return Math.max(minimum, Math.min(maximum, value));
  }

  const publicApi = Object.freeze({
    actions,
    destroy,
    foregroundSurface,
    getPlacementTarget,
    getSnapshot,
    instance,
    start,
  });

  if (root.document && root.frameTuner) {
    const autoStart = () => {
      start({api: root.frameTuner}).catch((error) => {
        const target = root.document.querySelector("#error-message");
        if (target) target.textContent = String(error && error.message || error);
      });
    };
    if (root.document.readyState === "loading") {
      root.document.addEventListener("DOMContentLoaded", autoStart, {once: true});
    } else {
      autoStart();
    }
  }

  return publicApi;
}));
