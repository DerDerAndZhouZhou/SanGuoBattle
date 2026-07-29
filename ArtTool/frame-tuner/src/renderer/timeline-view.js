"use strict";

(function exposeTimelineView(root, factory) {
  const timelineModel = typeof module === "object" && module.exports
    ? require("../shared/timeline-model")
    : root.FrameTunerTimelineModel;
  const api = factory(timelineModel);
  if (typeof module === "object" && module.exports) {
    module.exports = api;
    return;
  }
  root.FrameTunerTimelineView = api;
}(globalThis, function createTimelineViewModule(TimelineModel) {
  if (!TimelineModel || typeof TimelineModel.computeTimeline !== "function") {
    throw new Error("FrameTunerTimelineModel is required");
  }

  function createTimelineView({root, actions, getPreview}) {
    if (!root) throw new TypeError("timeline root is required");
    let pixelsPerSecond = 400;
    let suppressClick = false;
    let selectionCleanup = null;

    function render(snapshot, options = {}) {
      const previousScroll = root.querySelector(".timeline-scroll");
      const previousScrollLeft = previousScroll ? previousScroll.scrollLeft : 0;
      pixelsPerSecond = options.pixelsPerSecond;
      const state = snapshot.currentState === null
        ? null
        : snapshot.document.states[snapshot.currentState];
      root.replaceChildren();
      if (!state) {
        const empty = element(root, "p");
        empty.textContent = "当前工程还没有动画状态，请先导入本体素材。";
        root.append(empty);
        return;
      }
      const timeline = TimelineModel.computeTimeline(state.columns, pixelsPerSecond);
      const scroll = element(root, "div", "timeline-scroll");
      scroll.id = "timeline-scroll";
      const content = element(root, "div", "timeline-content");
      content.append(createBodyRow(snapshot, state, timeline));
      state.effect_rows.forEach((row) => {
        content.append(createEffectRow(snapshot, state, row, timeline, options.placementTarget));
      });
      content.append(createEventRow(snapshot, state, timeline));
      const playhead = element(root, "div", "playhead");
      playhead.setAttribute("aria-hidden", "true");
      content.append(playhead);
      scroll.append(content);
      root.append(scroll);
      scroll.scrollLeft = previousScrollLeft;
      installBoxSelection(scroll);
    }

    function createBodyRow(snapshot, state, timeline) {
      const row = rowElement("body");
      const head = element(root, "div", "timeline-row-head");
      const lock = element(root, "input");
      lock.type = "checkbox";
      lock.disabled = true;
      lock.checked = true;
      lock.title = "随动画包导出";
      const name = element(root, "span", "row-title");
      name.textContent = "本体";
      const note = element(root, "span", "row-route-note");
      note.textContent = "随动画包导出";
      head.append(lock, name, note);
      const cells = element(root, "div", "timeline-cells");
      timeline.items.forEach((item, index) => {
        const column = state.columns[index];
        const token = {kind: "body", columnId: column.id};
        const cell = timelineCell(item, index, token, snapshot);
        cell.classList.add("body-cell");
        cell.draggable = true;
        cell.addEventListener("dragstart", (event) => {
          const selected = snapshot.selection
            .filter((value) => value.kind === "body")
            .map((value) => value.columnId);
          const moving = selected.includes(column.id) ? selected : [column.id];
          event.dataTransfer.setData("application/x-frame-columns", JSON.stringify(moving));
          event.dataTransfer.effectAllowed = "move";
        });
        cell.addEventListener("dragover", (event) => {
          if (event.dataTransfer.types.includes("application/x-frame-columns")) {
            event.preventDefault();
            const bounds = cell.getBoundingClientRect();
            const after = event.clientX >= bounds.left + bounds.width / 2;
            cell.classList.toggle("drop-before", !after);
            cell.classList.toggle("drop-after", after);
          }
        });
        cell.addEventListener("dragleave", () => {
          cell.classList.remove("drop-before", "drop-after");
        });
        cell.addEventListener("drop", (event) => {
          cell.classList.remove("drop-before", "drop-after");
          const raw = event.dataTransfer.getData("application/x-frame-columns");
          if (!raw) return;
          event.preventDefault();
          const moving = JSON.parse(raw);
          if (moving.includes(column.id)) return;
          const remaining = state.columns.filter((value) => !moving.includes(value.id));
          const indexInRemaining = remaining.findIndex((value) => value.id === column.id);
          if (indexInRemaining === -1) return;
          const bounds = cell.getBoundingClientRect();
          const after = event.clientX >= bounds.left + bounds.width / 2;
          const targetIndex = indexInRemaining + (after ? 1 : 0);
          actions.moveColumns(moving, targetIndex);
        });
        appendPreview(cell, column.asset_id);
        cells.append(cell);
      });
      const endDropZone = element(root, "div", "timeline-end-drop-zone");
      endDropZone.title = "拖到时间线末尾";
      endDropZone.textContent = "↦";
      endDropZone.addEventListener("dragover", (event) => {
        if (!event.dataTransfer.types.includes("application/x-frame-columns")) return;
        event.preventDefault();
        endDropZone.classList.add("drag-over");
      });
      endDropZone.addEventListener("dragleave", () => {
        endDropZone.classList.remove("drag-over");
      });
      endDropZone.addEventListener("drop", (event) => {
        endDropZone.classList.remove("drag-over");
        const raw = event.dataTransfer.getData("application/x-frame-columns");
        if (!raw) return;
        event.preventDefault();
        const moving = JSON.parse(raw);
        const remaining = state.columns.filter((value) => !moving.includes(value.id));
        actions.moveColumns(moving, remaining.length);
      });
      cells.append(endDropZone);
      row.append(head, cells);
      return row;
    }

    function createEffectRow(snapshot, state, effectRow, timeline, placementTarget) {
      const row = rowElement(effectRow.output);
      row.dataset.rowId = effectRow.id;
      const head = element(root, "div", "timeline-row-head");
      const check = element(root, "input");
      check.type = "checkbox";
      check.checked = snapshot.checkedVfxRowIds.includes(effectRow.id);
      if (effectRow.output === "vfx") {
        check.dataset.exportRow = effectRow.id;
        check.title = "导出本独立特效行";
        check.addEventListener("change", () => actions.checkRow(effectRow.id, check.checked));
      } else {
        check.disabled = true;
        check.checked = true;
        check.title = "随动画包导出";
      }

      const rowName = element(root, "input");
      rowName.type = "text";
      rowName.className = "row-name";
      rowName.value = effectRow.name;
      rowName.title = "特效行名称";
      rowName.addEventListener("change", () => {
        actions.updateRow(effectRow.id, {name: rowName.value.trim()});
      });

      const output = element(root, "select", "row-output");
      [
        ["embedded", "包内分层"],
        ["vfx", "独立特效"],
      ].forEach(([value, text]) => output.append(option(root, value, text, effectRow.output)));
      output.addEventListener("change", () => {
        const patch = {output: output.value};
        if (output.value === "vfx") {
          patch.vfx_id = effectRow.vfx_id || safeVfxId(effectRow.id);
        }
        actions.updateRow(effectRow.id, patch);
      });

      const order = element(root, "select", "row-embedded-order");
      order.disabled = effectRow.output !== "embedded";
      [
        ["above", "人物上方"],
        ["below", "人物下方"],
      ].forEach(([value, text]) => order.append(option(
        root,
        value,
        text,
        effectRow.embedded_order,
      )));
      order.addEventListener("change", () => {
        actions.updateRow(effectRow.id, {embedded_order: order.value});
      });

      const vfxId = element(root, "input", "row-vfx-id");
      vfxId.type = "text";
      vfxId.value = effectRow.vfx_id;
      vfxId.placeholder = "特效包标识";
      vfxId.disabled = effectRow.output !== "vfx";
      vfxId.addEventListener("change", () => {
        actions.updateRow(effectRow.id, {vfx_id: vfxId.value.trim()});
      });
      const remove = element(root, "button", "delete-effect-row");
      remove.type = "button";
      remove.textContent = "删除";
      remove.addEventListener("click", () => actions.removeRow(effectRow.id));
      head.append(check, rowName, output, order, vfxId, remove);

      const cells = element(root, "div", "timeline-cells");
      timeline.items.forEach((item, index) => {
        const stamp = effectRow.stamps.find((candidate) => candidate.column_id === item.id);
        const token = stamp
          ? {kind: "stamp", rowId: effectRow.id, columnId: item.id}
          : null;
        const cell = timelineCell(item, index, token, snapshot);
        if (placementTarget && placementTarget.rowId === effectRow.id
            && placementTarget.columnId === item.id) {
          cell.classList.add("placement-target");
        }
        if (stamp) appendPreview(cell, stamp.asset_id);
        else {
          const empty = element(root, "span", "empty-stamp");
          empty.textContent = "+";
          cell.append(empty);
          cell.addEventListener("click", () => {
            if (!suppressClick) actions.setPlacementTarget(effectRow.id, item.id);
          });
        }
        cells.append(cell);
      });
      row.append(head, cells);
      return row;
    }

    function createEventRow(snapshot, state, timeline) {
      const row = rowElement("events");
      const head = element(root, "div", "timeline-row-head");
      const title = element(root, "span", "row-title");
      title.textContent = "事件轴";
      const note = element(root, "span", "row-route-note");
      note.textContent = "拖动事件可换帧";
      head.append(title, note);
      const cells = element(root, "div", "timeline-cells");
      timeline.items.forEach((item, index) => {
        const cell = timelineCell(item, index, null, snapshot);
        cell.classList.add("event-cell");
        cell.addEventListener("dragover", (event) => {
          if (event.dataTransfer.types.includes("application/x-frame-event")) {
            event.preventDefault();
          }
        });
        cell.addEventListener("drop", (event) => {
          const eventId = event.dataTransfer.getData("application/x-frame-event");
          if (!eventId) return;
          event.preventDefault();
          actions.moveEvent(eventId, item.id);
        });
        const add = element(root, "button", "add-event");
        add.type = "button";
        add.textContent = "+";
        add.title = `在第 ${index + 1} 帧添加事件`;
        add.dataset.addEvent = item.id;
        add.addEventListener("click", () => actions.addEvent(item.id, "事件"));
        cell.append(add);
        const columnEvents = state.events.filter((event) => event.column_id === item.id);
        if (columnEvents.length > 0) cell.classList.add("has-events");
        columnEvents.forEach((event) => {
          const chip = element(root, "div", "event-chip");
          chip.dataset.eventId = event.id;
          chip.draggable = true;
          chip.addEventListener("dragstart", (dragEvent) => {
            dragEvent.dataTransfer.setData("application/x-frame-event", event.id);
            dragEvent.dataTransfer.effectAllowed = "move";
          });
          const name = element(root, "input", "event-name");
          name.type = "text";
          name.value = event.name;
          name.addEventListener("change", () => actions.renameEvent(event.id, name.value.trim()));
          const remove = element(root, "button", "delete-event");
          remove.type = "button";
          remove.textContent = "×";
          remove.title = "删除事件";
          remove.addEventListener("click", () => actions.removeEvent(event.id));
          chip.append(name, remove);
          cell.append(chip);
        });
        cells.append(cell);
      });
      const duration = element(root, "div", "total-duration-cell");
      duration.id = "total-duration";
      duration.textContent = `总时长 ${timeline.totalDuration.toFixed(3)} 秒`;
      cells.append(duration);
      row.append(head, cells);
      return row;
    }

    function timelineCell(item, index, token, snapshot) {
      const cell = element(root, "div", "timeline-cell");
      cell.style.setProperty("--column-width", `${item.width}px`);
      cell.dataset.columnId = item.id;
      cell.title = `第 ${index + 1} 帧 · 时长 ${item.duration.toFixed(6)} 秒 · `
        + `${item.start.toFixed(6)}–${item.end.toFixed(6)} 秒`;
      if (token) {
        cell.classList.add("selectable");
        cell.dataset.selectionToken = "true";
        cell.dataset.selectionKind = token.kind;
        cell.dataset.selectionRow = token.rowId || "";
        if (snapshot.selectionKeys.includes(TimelineModel.selectionKey(token))) {
          cell.classList.add("selected");
        }
        cell.addEventListener("click", (event) => {
          if (suppressClick) return;
          actions.select(token, {
            ctrlKey: event.ctrlKey,
            metaKey: event.metaKey,
            shiftKey: event.shiftKey,
          });
        });
      }
      const number = element(root, "span", "frame-number");
      number.textContent = String(index + 1);
      cell.append(number);
      return cell;
    }

    function appendPreview(cell, assetId) {
      const preview = getPreview(assetId);
      if (!preview) return;
      const image = element(root, "img");
      image.alt = "";
      image.src = preview;
      cell.prepend(image);
    }

    function rowElement(kind) {
      const row = element(root, "div", "timeline-row");
      row.dataset.row = kind;
      return row;
    }

    function setPlayhead(seconds) {
      const playhead = root.querySelector(".playhead");
      if (!playhead) return;
      playhead.style.setProperty("--playhead-x", `${seconds * pixelsPerSecond}px`);
      playhead.style.left = "var(--row-head-width)";
    }

    function installBoxSelection(scroll) {
      if (selectionCleanup) selectionCleanup();
      const rectangle = element(root, "div", "selection-rectangle");
      root.ownerDocument.body.append(rectangle);
      let drag = null;
      const onPointerDown = (event) => {
        if (event.button !== 0 || event.target.closest("button,input,select,.event-chip")
            || event.target.closest(".body-cell")) return;
        drag = {x: event.clientX, y: event.clientY, moved: false, event};
      };
      const onPointerMove = (event) => {
        if (!drag) return;
        const left = Math.min(drag.x, event.clientX);
        const top = Math.min(drag.y, event.clientY);
        const width = Math.abs(event.clientX - drag.x);
        const height = Math.abs(event.clientY - drag.y);
        if (width + height < 5) return;
        drag.moved = true;
        rectangle.classList.add("visible");
        rectangle.style.left = `${left}px`;
        rectangle.style.top = `${top}px`;
        rectangle.style.width = `${width}px`;
        rectangle.style.height = `${height}px`;
      };
      const onPointerUp = (event) => {
        if (drag && drag.moved) {
          const box = rectangle.getBoundingClientRect();
          const tokens = [...scroll.querySelectorAll("[data-selection-token]")]
            .filter((node) => intersects(box, node.getBoundingClientRect()))
            .map((node) => ({
              kind: node.dataset.selectionKind,
              ...(node.dataset.selectionKind === "stamp"
                ? {rowId: node.dataset.selectionRow}
                : {}),
              columnId: node.dataset.columnId,
            }));
          actions.boxSelect(tokens, {additive: event.ctrlKey || event.metaKey});
          suppressClick = true;
          root.ownerDocument.defaultView.setTimeout(() => {
            suppressClick = false;
          }, 0);
        }
        drag = null;
        rectangle.classList.remove("visible");
      };
      scroll.addEventListener("pointerdown", onPointerDown);
      root.ownerDocument.addEventListener("pointermove", onPointerMove);
      root.ownerDocument.addEventListener("pointerup", onPointerUp);
      selectionCleanup = () => {
        scroll.removeEventListener("pointerdown", onPointerDown);
        root.ownerDocument.removeEventListener("pointermove", onPointerMove);
        root.ownerDocument.removeEventListener("pointerup", onPointerUp);
        rectangle.remove();
      };
    }

    function destroy() {
      if (selectionCleanup) selectionCleanup();
      selectionCleanup = null;
      root.replaceChildren();
    }

    return Object.freeze({destroy, render, setPlayhead});
  }

  function safeVfxId(rowId) {
    const value = `vfx_${String(rowId).toLowerCase().replace(/[^a-z0-9_]/g, "_")}`;
    return value.replace(/_+/g, "_");
  }

  function option(root, value, text, selectedValue) {
    const item = element(root, "option");
    item.value = value;
    item.textContent = text;
    item.selected = value === selectedValue;
    return item;
  }

  function intersects(left, right) {
    return left.left < right.right && left.right > right.left
      && left.top < right.bottom && left.bottom > right.top;
  }

  function element(root, tagName, className = "") {
    const value = root.ownerDocument.createElement(tagName);
    if (className) value.className = className;
    return value;
  }

  return Object.freeze({createTimelineView});
}));
