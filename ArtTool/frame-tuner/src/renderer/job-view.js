"use strict";

(function exposeJobView(root, factory) {
  const api = factory();
  if (typeof module === "object" && module.exports) {
    module.exports = api;
    return;
  }
  root.FrameTunerJobView = api;
}(globalThis, function createJobViewModule() {
  const PHASE_LABELS = Object.freeze({
    starting: "准备任务",
    measuring: "预处理动作图",
    importing: "生成标准帧",
    extracting: "视频抽帧",
    normalizing: "标准化视频帧",
    slicing: "切分图集",
    resizing: "调整帧尺寸",
    flattening: "烘焙派生帧",
    packing: "打包动画",
    verifying: "校验动画包",
    manifest: "重生资源清单",
  });
  const SAFE_JOB_ID = /^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$/;

  function phaseLabel(phase) {
    return typeof phase === "string" && Object.hasOwn(PHASE_LABELS, phase)
      ? PHASE_LABELS[phase]
      : "处理中";
  }

  function progressPercent(kind, progress = {}) {
    const phase = typeof progress.phase === "string" ? progress.phase : "";
    if (phase === "starting") return 0;
    const total = finiteNumber(progress.total);
    if (total <= 0) return 0;
    const ratio = clamp(finiteNumber(progress.current) / total, 0, 1);
    let value;
    if (kind === "hero" && phase === "measuring") {
      value = 70 * ratio;
    } else if (kind === "hero" && phase === "importing") {
      value = 70 + 30 * ratio;
    } else if (kind === "video" && phase === "extracting") {
      value = 50 * ratio;
    } else if (kind === "video" && phase === "normalizing") {
      value = 50 + 50 * ratio;
    } else {
      value = 100 * ratio;
    }
    return clamp(Math.round(value), 0, 100);
  }

  function monotonicPercent(previous, next) {
    return Math.max(normalizePercent(previous), normalizePercent(next));
  }

  function createJobView({surfaces, onCancel}) {
    if (!surfaces || !surfaces.import || !surfaces.header
        || typeof onCancel !== "function") {
      throw new TypeError("job view surfaces and cancel callback are required");
    }
    const surfaceNames = Object.freeze(["import", "header"]);
    surfaceNames.forEach((name) => validateSurface(surfaces[name]));
    let activeSurface = "";
    let operationKind = "";
    let operationLabel = "";
    let lastPercent = 0;

    const cancelListener = () => {
      const elements = activeSurface ? activeElements() : null;
      if (!elements || elements.cancelButton.disabled) return;
      Promise.resolve(onCancel()).catch(() => {});
    };
    surfaceNames.forEach((name) => {
      surfaces[name].cancelButton.addEventListener("click", cancelListener);
    });

    function activeElements() {
      if (!activeSurface) throw new Error("job view has no active surface");
      return surfaces[activeSurface];
    }

    function begin({kind = "", label: nextLabel = "", surface = "import"} = {}) {
      if (!surfaceNames.includes(surface)) {
        throw new TypeError(`unknown job surface ${surface}`);
      }
      finish();
      activeSurface = surface;
      operationKind = safeText(kind, 32);
      operationLabel = safeText(nextLabel, 80) || "当前任务";
      lastPercent = 0;
      const {panel, label, bar, percent, detail, cancelButton} = activeElements();
      panel.hidden = false;
      label.textContent = `${operationLabel} · ${phaseLabel("starting")}`;
      bar.value = 0;
      percent.textContent = "0%";
      detail.textContent = "等待任务进度";
      cancelButton.hidden = true;
      cancelButton.disabled = true;
      cancelButton.textContent = surface === "header" ? "取消" : "取消当前任务";
    }

    function update(progress = {}) {
      const {label, bar, percent, detail, cancelButton} = activeElements();
      const nextPercent = progressPercent(operationKind, progress);
      lastPercent = monotonicPercent(lastPercent, nextPercent);
      label.textContent = `${operationLabel} · ${phaseLabel(progress.phase)}`;
      bar.value = lastPercent;
      percent.textContent = `${lastPercent}%`;
      const current = nonNegativeInteger(progress.current);
      const total = nonNegativeInteger(progress.total);
      const ratio = total > 0 ? `${Math.min(current, total)}/${total}` : "";
      const message = safeText(progress.message, 160);
      detail.textContent = [ratio, message].filter(Boolean).join(" · ");
      const cancelAvailable = typeof progress.jobId === "string"
        && SAFE_JOB_ID.test(progress.jobId);
      cancelButton.hidden = !cancelAvailable;
      cancelButton.disabled = !cancelAvailable;
      cancelButton.textContent = "取消当前任务";
    }

    function markCanceling() {
      const {cancelButton, detail} = activeElements();
      cancelButton.disabled = true;
      cancelButton.textContent = "正在取消…";
      detail.textContent = "正在取消当前任务…";
    }

    function markApplying() {
      const {cancelButton, detail} = activeElements();
      cancelButton.disabled = true;
      cancelButton.textContent = "正在应用结果…";
      detail.textContent = "正在应用结果…";
    }

    function clearSurface(elements) {
      elements.panel.hidden = true;
      elements.label.textContent = "";
      elements.bar.value = 0;
      elements.percent.textContent = "0%";
      elements.detail.textContent = "";
      elements.cancelButton.hidden = true;
      elements.cancelButton.disabled = true;
    }

    function finish() {
      surfaceNames.forEach((name) => clearSurface(surfaces[name]));
      const {panel, label, bar, percent, detail, cancelButton} = surfaces.import;
      panel.hidden = true;
      activeSurface = "";
      operationKind = "";
      operationLabel = "";
      lastPercent = 0;
      label.textContent = "";
      bar.value = 0;
      percent.textContent = "0%";
      detail.textContent = "";
      cancelButton.disabled = true;
      cancelButton.textContent = "取消当前任务";
    }

    function destroy() {
      surfaceNames.forEach((name) => {
        surfaces[name].cancelButton.removeEventListener("click", cancelListener);
      });
      finish();
    }

    finish();
    return Object.freeze({
      begin,
      destroy,
      finish,
      markApplying,
      markCanceling,
      update,
    });
  }

  function validateSurface(surface) {
    if (!surface || !surface.panel || !surface.label || !surface.bar
        || !surface.percent || !surface.detail || !surface.cancelButton) {
      throw new TypeError("job view surfaces and cancel callback are required");
    }
  }

  function finiteNumber(value) {
    const number = Number(value);
    return Number.isFinite(number) ? number : 0;
  }

  function nonNegativeInteger(value) {
    return Math.max(0, Math.trunc(finiteNumber(value)));
  }

  function normalizePercent(value) {
    return clamp(Math.round(finiteNumber(value)), 0, 100);
  }

  function safeText(value, maximum) {
    if (typeof value !== "string") return "";
    return value.replace(/[\u0000-\u001f\u007f]/g, " ").trim().slice(0, maximum);
  }

  function clamp(value, minimum, maximum) {
    return Math.max(minimum, Math.min(maximum, value));
  }

  return Object.freeze({
    createJobView,
    monotonicPercent,
    phaseLabel,
    progressPercent,
  });
}));
