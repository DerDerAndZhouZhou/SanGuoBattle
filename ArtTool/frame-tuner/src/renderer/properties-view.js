"use strict";

(function exposePropertiesView(root, factory) {
  const api = factory();
  if (typeof module === "object" && module.exports) {
    module.exports = api;
    return;
  }
  root.FrameTunerPropertiesView = api;
}(globalThis, function createPropertiesViewModule() {
  const FIELDS = Object.freeze([
    {id: "prop-asset", label: "使用素材", field: "asset_id", kind: "asset"},
    {id: "prop-x", label: "水平位置（像素）", field: "x", minimum: -8192, maximum: 8192},
    {id: "prop-y", label: "垂直位置（像素）", field: "y", minimum: -8192, maximum: 8192},
    {
      id: "prop-scale-x",
      label: "水平缩放（百分比）",
      field: "scale_x",
      minimum: 5,
      maximum: 800,
      percentage: true,
    },
    {
      id: "prop-scale-y",
      label: "垂直缩放（百分比）",
      field: "scale_y",
      minimum: 5,
      maximum: 800,
      percentage: true,
    },
    {
      id: "prop-opacity",
      label: "不透明度（百分比）",
      field: "opacity",
      minimum: 0,
      maximum: 100,
      percentage: true,
    },
  ]);

  function createPropertiesView({root, onTransformChange, onAssetChange}) {
    if (!root) throw new TypeError("properties root is required");
    root.replaceChildren();
    const title = element(root, "h2");
    title.textContent = "调整选中帧属性";
    const fieldsRoot = element(root, "div", "properties-fields");
    const controls = new Map();
    FIELDS.forEach((definition) => {
      const wrapper = element(root, "div", "property-field");
      const label = element(root, "label");
      label.htmlFor = definition.id;
      label.textContent = definition.label;
      let control;
      if (definition.kind === "asset") {
        control = element(root, "select");
        control.addEventListener("change", () => {
          if (control.value) onAssetChange(control.value);
        });
      } else {
        control = element(root, "input");
        control.type = "number";
        control.step = definition.percentage ? "1" : "0.1";
        control.min = String(definition.minimum);
        control.max = String(definition.maximum);
        control.addEventListener("change", () => {
          if (control.value === "") return;
          const shown = Number(control.value);
          if (!Number.isFinite(shown)) return;
          onTransformChange(
            definition.field,
            definition.percentage ? shown / 100 : shown,
          );
        });
      }
      control.id = definition.id;
      wrapper.append(label, control);
      fieldsRoot.append(wrapper);
      controls.set(definition.field, control);
    });
    const help = element(root, "p", "property-help");
    help.textContent = "多选时不同的值显示“多值”。每次只修改实际提交的字段，"
      + "不会改写原始 PNG；使用素材仅支持单项显式替换。";
    root.append(title, fieldsRoot, help);

    function render(snapshot, mixed) {
      const selection = snapshot.selection;
      const assetControl = controls.get("asset_id");
      renderAssetControl(assetControl, snapshot, selection);
      FIELDS.filter((field) => field.kind !== "asset").forEach((definition) => {
        const control = controls.get(definition.field);
        const value = mixed[definition.field];
        control.disabled = selection.length === 0;
        if (value === "mixed") {
          control.value = "";
          control.placeholder = "多值";
        } else if (value === null) {
          control.value = "";
          control.placeholder = "未选择";
        } else {
          control.value = String(definition.percentage ? value * 100 : value);
          control.placeholder = "";
        }
      });
    }

    function renderAssetControl(control, snapshot, selection) {
      control.replaceChildren();
      if (selection.length !== 1) {
        control.disabled = true;
        const option = element(root, "option");
        option.textContent = selection.length === 0 ? "未选择" : "多项选择不替换素材";
        option.value = "";
        control.append(option);
        return;
      }
      const target = resolveTarget(snapshot.document, snapshot.currentState, selection[0]);
      control.disabled = false;
      Object.entries(snapshot.document.assets)
        .filter(([, metadata]) => target.kind === "stamp" || metadata.kind === "body")
        .sort((left, right) => left[0].localeCompare(right[0]))
        .forEach(([assetId, metadata]) => {
          const option = element(root, "option");
          option.value = assetId;
          option.textContent = `${metadata.kind === "body" ? "本体" : "特效"} · `
            + `${metadata.source_state} #${metadata.source_index}`;
          option.selected = assetId === target.assetId;
          control.append(option);
        });
    }

    return Object.freeze({render});
  }

  function resolveTarget(document, stateName, token) {
    const state = document.states[stateName];
    if (token.kind === "body") {
      const column = state.columns.find((item) => item.id === token.columnId);
      return {kind: "body", assetId: column.asset_id};
    }
    const row = state.effect_rows.find((item) => item.id === token.rowId);
    const stamp = row.stamps.find((item) => item.column_id === token.columnId);
    return {kind: "stamp", assetId: stamp.asset_id};
  }

  function element(root, tagName, className = "") {
    const value = root.ownerDocument.createElement(tagName);
    if (className) value.className = className;
    return value;
  }

  return Object.freeze({createPropertiesView});
}));
