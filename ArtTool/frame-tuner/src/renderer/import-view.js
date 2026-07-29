"use strict";

(function exposeImportView(root, factory) {
  const api = factory();
  if (typeof module === "object" && module.exports) {
    module.exports = api;
    return;
  }
  root.FrameTunerImportView = api;
}(globalThis, function createImportViewModule() {
  const IMPORT_ACTIONS = Object.freeze(["sheet", "hero", "video", "open"]);

  function inlineActionForKind(kind) {
    if (kind === "refresh") return "hero";
    return IMPORT_ACTIONS.includes(kind) ? kind : "";
  }

  function normalizeInlineResult(tone, text) {
    const safeTone = ["success", "canceled", "failed"].includes(tone)
      ? tone
      : "failed";
    const safeText = typeof text === "string" && text.trim()
      ? text.trim()
      : safeTone === "success" ? "操作完成"
        : safeTone === "canceled" ? "操作已取消"
          : "操作失败";
    return {tone: safeTone, text: safeText};
  }

  function nextActiveAction(currentAction, requestedAction, lockedAction = "") {
    if (!IMPORT_ACTIONS.includes(requestedAction)) return currentAction || "";
    if (lockedAction) return lockedAction;
    return currentAction === requestedAction ? "" : requestedAction;
  }

  function samplingVisibility(mode) {
    return mode === "step"
      ? {fps: false, step: true}
      : {fps: true, step: false};
  }

  function resetSessionSettings(root) {
    for (const [selector, value] of [
      ["#sheet-state", "attack"],
      ["#sheet-kind", "body"],
      ["#sheet-cols", "1"],
      ["#sheet-rows", "1"],
      ["#sheet-count", "1"],
      ["#video-state", "attack"],
      ["#video-kind", "body"],
      ["#video-sampling", "fps"],
      ["#video-fps", "12"],
      ["#video-step", "1"],
    ]) {
      root.querySelector(selector).value = value;
    }
  }

  function settingsForAction(root, action) {
    if (action === "sheet") {
      return {
        state: root.querySelector("#sheet-state").value.trim(),
        kind: root.querySelector("#sheet-kind").value,
        cols: numberValue(root.querySelector("#sheet-cols")),
        rows: numberValue(root.querySelector("#sheet-rows")),
        count: numberValue(root.querySelector("#sheet-count")),
      };
    }
    if (action === "hero") {
      return {heroName: root.querySelector("#hero-name").value.trim()};
    }
    if (action === "video") {
      const videoSampling = root.querySelector("#video-sampling").value;
      return {
        state: root.querySelector("#video-state").value.trim(),
        kind: root.querySelector("#video-kind").value,
        videoSampling,
        ...(videoSampling === "step"
          ? {step: numberValue(root.querySelector("#video-step"))}
          : {fps: numberValue(root.querySelector("#video-fps"))}),
      };
    }
    if (action === "open") return {};
    throw new TypeError(`unknown import action ${action}`);
  }

  function createImportView({
    root,
    library,
    onAction,
    onAssetAction,
    onRequestPreview,
    onRefreshHeroes,
  }) {
    if (!root || !library || typeof onRefreshHeroes !== "function") {
      throw new TypeError("import view roots and hero refresh are required");
    }
    const buttons = {
      sheet: root.querySelector("#import-sheet"),
      hero: root.querySelector("#import-hero"),
      video: root.querySelector("#import-video"),
      open: root.querySelector("#open-project"),
    };
    const heroSelect = root.querySelector("#hero-name");
    const refreshHeroes = root.querySelector("#refresh-heroes");
    const toggles = Object.fromEntries(IMPORT_ACTIONS.map((action) => [
      action,
      root.querySelector(`#import-toggle-${action}`),
    ]));
    const panels = Object.fromEntries(IMPORT_ACTIONS.map((action) => [
      action,
      root.querySelector(`#import-panel-${action}`),
    ]));
    const forms = Object.fromEntries(IMPORT_ACTIONS.map((action) => [
      action,
      root.querySelector(`[data-import-form="${action}"]`),
    ]));
    const jobSlots = Object.fromEntries(IMPORT_ACTIONS.map((action) => [
      action,
      root.querySelector(`[data-import-job-slot="${action}"]`),
    ]));
    const results = Object.fromEntries(IMPORT_ACTIONS.map((action) => [
      action,
      root.querySelector(`[data-import-result="${action}"]`),
    ]));
    const arrows = Object.fromEntries(IMPORT_ACTIONS.map((action) => [
      action,
      toggles[action].querySelector(".import-card-arrow"),
    ]));
    const videoSampling = root.querySelector("#video-sampling");
    const videoFields = {
      fps: root.querySelector('[data-video-field="fps"]'),
      step: root.querySelector('[data-video-field="step"]'),
    };
    const listeners = [];
    let observer = null;
    let globalBusy = false;
    let lockedAction = "";
    let activeAction = "";
    let heroNamesAvailable = false;
    let heroRefreshAllowed = false;

    resetSessionSettings(root);

    Object.entries(buttons).forEach(([action, button]) => {
      const listener = () => onAction(action, settingsForAction(root, action));
      button.addEventListener("click", listener);
      listeners.push(() => button.removeEventListener("click", listener));
    });
    IMPORT_ACTIONS.forEach((action) => {
      const listener = () => {
        activeAction = nextActiveAction(activeAction, action, lockedAction);
        renderAccordion();
      };
      toggles[action].addEventListener("click", listener);
      listeners.push(() => toggles[action].removeEventListener("click", listener));
    });
    const samplingListener = () => renderSamplingFields();
    videoSampling.addEventListener("change", samplingListener);
    listeners.push(() => videoSampling.removeEventListener("change", samplingListener));
    const refreshListener = () => {
      if (!refreshHeroes.disabled) onRefreshHeroes();
    };
    refreshHeroes.addEventListener("click", refreshListener);
    listeners.push(() => refreshHeroes.removeEventListener("click", refreshListener));
    renderAccordion();
    renderSamplingFields();
    applyAvailability();

    function renderAccordion() {
      IMPORT_ACTIONS.forEach((action) => {
        const expanded = activeAction === action;
        toggles[action].setAttribute("aria-expanded", String(expanded));
        panels[action].hidden = !expanded;
        arrows[action].textContent = expanded ? "▾" : "▸";
      });
    }

    function renderSamplingFields() {
      const visible = samplingVisibility(videoSampling.value);
      videoFields.fps.hidden = !visible.fps;
      videoFields.step.hidden = !visible.step;
    }

    function setHeroNames(names, preferredName = "") {
      const previous = heroSelect.value;
      const safe = [...new Set((Array.isArray(names) ? names : [])
        .filter((name) => typeof name === "string"
          && /^[a-z0-9]+(?:_[a-z0-9]+)*$/.test(name)))]
        .sort();
      heroSelect.replaceChildren();
      if (safe.length === 0) {
        const option = root.ownerDocument.createElement("option");
        option.value = "";
        option.textContent = "未发现角色目录";
        heroSelect.append(option);
        heroNamesAvailable = false;
        applyAvailability();
        return "";
      }
      safe.forEach((name) => {
        const option = root.ownerDocument.createElement("option");
        option.value = name;
        option.textContent = name;
        heroSelect.append(option);
      });
      const selected = safe.includes(previous)
        ? previous
        : safe.includes(preferredName) ? preferredName : safe[0];
      heroSelect.value = selected;
      heroNamesAvailable = true;
      applyAvailability();
      return selected;
    }

    function setHeroRefreshEnabled(enabled) {
      heroRefreshAllowed = enabled === true;
      applyAvailability();
    }

    function setBusy(value) {
      globalBusy = value === true;
      applyAvailability();
    }

    function applyAvailability() {
      const importLocked = Boolean(lockedAction);
      IMPORT_ACTIONS.forEach((action) => {
        toggles[action].disabled = importLocked;
        buttons[action].disabled = globalBusy || importLocked
          || (action === "hero" && !heroNamesAvailable);
      });
      refreshHeroes.disabled = globalBusy || importLocked || !heroRefreshAllowed;
      heroSelect.disabled = !heroNamesAvailable;
    }

    function beginInlineTask(action, jobPanel) {
      if (!IMPORT_ACTIONS.includes(action) || !jobPanel) {
        throw new TypeError("inline task action and panel are required");
      }
      lockedAction = action;
      activeAction = action;
      showInlineResult(action, "", "");
      jobSlots[action].append(jobPanel);
      forms[action].hidden = true;
      jobPanel.hidden = false;
      applyAvailability();
      renderAccordion();
    }

    function finishInlineTask(action) {
      if (!action || lockedAction !== action) return;
      forms[action].hidden = false;
      lockedAction = "";
      applyAvailability();
      renderAccordion();
    }

    function showInlineResult(action, tone, text) {
      const result = results[action];
      if (!tone && !text) {
        result.hidden = true;
        result.textContent = "";
        delete result.dataset.tone;
        result.removeAttribute("role");
        return;
      }
      const normalized = normalizeInlineResult(tone, text);
      result.dataset.tone = normalized.tone;
      result.textContent = normalized.text;
      if (normalized.tone === "failed") result.setAttribute("role", "alert");
      else result.removeAttribute("role");
      result.hidden = false;
    }

    function renderAssets(document, previewCache) {
      const selectedAssets = new Set(getSelectedBodyAssetIds());
      if (observer) observer.disconnect();
      library.replaceChildren();
      const entries = Object.entries(document.assets).sort((left, right) => {
        const byState = left[1].source_state.localeCompare(right[1].source_state);
        return byState || left[1].source_index - right[1].source_index
          || left[0].localeCompare(right[0]);
      });
      const count = root.ownerDocument.querySelector("#asset-count");
      if (count) count.textContent = `${entries.length} 项素材`;
      entries.forEach(([assetId, metadata]) => {
        const card = element(root, "article", "asset-card");
        card.dataset.assetId = assetId;
        const image = element(root, "img");
        image.alt = `${metadata.kind === "body" ? "本体" : "特效"} ${assetId}`;
        image.loading = "lazy";
        image.dataset.previewAsset = assetId;
        const cached = previewCache.get(assetId);
        if (cached) image.src = cached;

        const meta = element(root, "div", "asset-meta");
        meta.title = assetId;
        meta.textContent = `${metadata.kind === "body" ? "本体" : "特效"} · `
          + `${metadata.source_state} #${metadata.source_index}`;

        const actions = element(root, "div", "asset-actions");
        const pick = element(root, "label", "asset-pick-label");
        const checkbox = element(root, "input");
        checkbox.type = "checkbox";
        checkbox.className = "asset-pick";
        checkbox.dataset.assetId = assetId;
        checkbox.disabled = metadata.kind !== "body";
        checkbox.checked = selectedAssets.has(assetId);
        pick.append(checkbox, root.ownerDocument.createTextNode("选择"));
        actions.append(pick);
        if (metadata.kind === "body") {
          const append = element(root, "button");
          append.type = "button";
          append.textContent = "加入本体";
          append.addEventListener("click", () => onAssetAction("append-body", assetId));
          actions.append(append);
        }
        const stamp = element(root, "button");
        stamp.type = "button";
        stamp.textContent = "放入特效格";
        stamp.addEventListener("click", () => onAssetAction("place-stamp", assetId));
        actions.append(stamp);
        card.append(image, meta, actions);
        library.append(card);
      });
      installLazyPreview(previewCache);
    }

    function installLazyPreview(previewCache) {
      const images = [...library.querySelectorAll("img[data-preview-asset]")];
      if (typeof root.ownerDocument.defaultView.IntersectionObserver !== "function") {
        images.forEach(loadPreview);
        return;
      }
      observer = new root.ownerDocument.defaultView.IntersectionObserver((entries) => {
        entries.filter((entry) => entry.isIntersecting).forEach((entry) => {
          observer.unobserve(entry.target);
          loadPreview(entry.target);
        });
      }, {root: library.closest(".workbench"), rootMargin: "160px"});
      images.filter((image) => !previewCache.has(image.dataset.previewAsset))
        .forEach((image) => observer.observe(image));
    }

    async function loadPreview(image) {
      const assetId = image.dataset.previewAsset;
      try {
        const preview = await onRequestPreview(assetId);
        if (preview && image.isConnected) image.src = preview;
      } catch {
        image.alt = `${image.alt}（预览不可用）`;
      }
    }

    function getSelectedBodyAssetIds() {
      return [...library.querySelectorAll(".asset-pick:checked")]
        .map((checkbox) => checkbox.dataset.assetId);
    }

    function destroy() {
      if (observer) observer.disconnect();
      listeners.splice(0).forEach((remove) => remove());
      library.replaceChildren();
    }

    return Object.freeze({
      destroy,
      beginInlineTask,
      finishInlineTask,
      getActiveAction: () => activeAction,
      getSelectedBodyAssetIds,
      getSettings: (action) => settingsForAction(root, action),
      renderAssets,
      setBusy,
      setHeroRefreshEnabled,
      setHeroNames,
      showInlineResult,
    });
  }

  function numberValue(input) {
    return Number(input.value);
  }

  function element(root, tagName, className = "") {
    const value = root.ownerDocument.createElement(tagName);
    if (className) value.className = className;
    return value;
  }

  return Object.freeze({
    createImportView,
    inlineActionForKind,
    nextActiveAction,
    normalizeInlineResult,
    resetSessionSettings,
    samplingVisibility,
    settingsForAction,
  });
}));
