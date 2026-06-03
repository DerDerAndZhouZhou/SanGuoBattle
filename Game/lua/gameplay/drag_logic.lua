-- Game/lua/gameplay/drag_logic.lua
-- Agent D / Step 7 — 拖拽 4 态视觉 + 长按 + 磁吸 + 触觉分层
--
-- 入口（C# DragInputBridge 调 Lua 全局，已由 Agent C 注入）：
--   Battle_OnDragBegin(src_id, src_kind, sx, sy)  — 长按 180ms 或 8px 短路触发
--   Battle_OnDragMove(sx, sy)
--   Battle_OnDragEnd(sx, sy)
--
-- 4 态颜色（与 BattleBridge.MapHighlightColor 对应）：
--   1 = yellow (淡黄/可放置区)
--   2 = darkYellow (深黄/升级提示，同种同级)
--   3 = green (可放下)
--   4 = red (不可放下/相交阻碍)
--
-- 拖拽源 (src_id, src_kind)：
--   src_kind = "card_inventory"  → 从背包卡片拖（新放置）
--   src_kind = "unit_field"      → 从场上单位拖（移动 / 合成 / 升级）
--
-- 命名约定：CLAUDE.md §6
--   Drag_* 全局 / Drag_State 幂等

Drag_State = Drag_State or {
    ready          = false,
    -- 当前拖拽源
    source         = nil,         -- { id, kind, lv, from_handle, w, h, occupy_id }
    -- ghost handle（C# 端临时单位，alpha=0.7）
    ghost_handle   = 0,
    -- 上一次的目标 cell 状态（4 态），变化时切换高亮 + 触觉
    last_target_state = nil,
    last_target_cell  = nil,      -- {row, col}
    -- 拖拽参数（从 GameConfig.txt 读，Agent B 已填）
    magnetic_radius_cell = 0.45,
    ghost_finger_offset  = 0.0,   -- 用户拍板：卡片中心对准鼠标，不抬高（之前 0.6 抬手指上方）
    -- 起始坐标（用于红色弹回）
    origin_row     = 0,
    origin_col     = 0,
}

-- ============ 初始化 ============

function Drag_Init()
    Drag_State.source = nil
    Drag_State.ghost_handle = 0
    Drag_State.last_target_state = nil
    Drag_State.last_target_cell  = nil
    Drag_State.ready = true
    print("[drag] init done")
end

-- ============ Battle_OnDragBegin（C# DragInputBridge 触发）============

-- src_id_str: C# 端的 srcId（卡片 / 单位的标识 string）
-- src_kind_str: "card_inventory" / "unit_field" / "unit_test"
function Battle_OnDragBegin(src_id_str, src_kind_str, sx, sy)
    if not Drag_State.ready then return end
    if Drag_State.source ~= nil then
        -- 已在拖拽 → 忽略（DragInputBridge 已锁定第一指）
        return
    end
    local src_kind = tostring(src_kind_str or "card_inventory")
    local src_id

    -- Phase 2.5 — unlock_card kind 走 card_id (string) 而非 npc_id (int)
    if src_kind == "unlock_card" then
        local card_id_str = tostring(src_id_str or "")
        if card_id_str == "" or card_id_str == "0" then
            print("[drag] OnDragBegin unlock_card empty card_id")
            return
        end
        local source = { id = 0, kind = src_kind, card_id = card_id_str }
        -- 从 unlock_card.txt 查 occupy_id + sprite_key
        local occupy_id = 100  -- 默认 unlock_1
        local sprite_key = "unlock_card/v01_1"
        if CS and CS.HeroDefense and CS.HeroDefense.Config then
            local cfg = CS.HeroDefense.Config.ConfigBridge
            local row = cfg.GetTableInfo("unlock_card", "card_id", card_id_str)
            if row ~= nil then
                if Row_GetInt ~= nil then occupy_id = Row_GetInt(row, "occupy_id", 100) end
                if Row_GetString ~= nil then sprite_key = Row_GetString(row, "sprite_key", sprite_key) end
            end
        end
        source.occupy_id = occupy_id
        source.sprite_key = sprite_key
        -- mask 外接矩形 → w/h（仅展示用，落位走 mask）
        local mask = Drag_GetShapeMask(occupy_id)
        local h = (type(mask) == "table") and #mask or 1
        local w = (h > 0 and type(mask[1]) == "table") and #mask[1] or 1
        source.w = w
        source.h = h
        source.lv = 0  -- 解锁卡无 lv 概念
        source.from_handle = 0
        -- 2026-05-20 形状中心锚：取 occupy.center_offset 缓存到 source，供 OnDragMove/End 用
        source.center_dr, source.center_dc = Drag_GetCenterOffset(occupy_id)
        Drag_State.source = source

        if Feedback_VibratePickup ~= nil then Feedback_VibratePickup() end

        -- UI Ghost 用 sprite_key 直接（已是 unlock_card/v0X_xx），并把 pivot 设到形状中心格
        if Battle_ShowUIGhost ~= nil then
            local px, py = Drag_ComputePivot(w, h, source.center_dr, source.center_dc)
            Battle_ShowUIGhost(sprite_key, sx, sy, px, py)
            Drag_State.ghost_handle = -1
        end

        -- Issue 5 — 拖解锁卡：全场刷"未解锁可解锁区域"的灰色引导（不是 yellow）
        Drag_BroadcastHighlight(6)  -- grey: 未解锁 cell 灰色提示（已解锁/营帐 cell 跳过）
        print(string.format("[drag] begin unlock_card card_id=%s occupy=%d w=%d h=%d", card_id_str, occupy_id, w, h))
        if Event_Emit ~= nil then Event_Emit("DragBegin", source) end
        return
    end

    src_id = tonumber(tostring(src_id_str)) or 0
    if src_id == 0 then
        print("[drag] OnDragBegin invalid src_id=" .. tostring(src_id_str))
        return
    end

    -- 解析 source（lv / occupy / from_handle）
    local source = { id = src_id, kind = src_kind }
    if src_kind == "unit_field" then
        -- src_id_str 可能是 unit handle（如果 C# 端约定），或 npc_id
        -- Phase 1 简化：src_id_str 是 unit handle，from_handle 即 src_id
        local u = Unit_GetByHandle and Unit_GetByHandle(src_id) or nil
        if u then
            -- T193 (2026-05-21)：movable 判断 — 部分建筑/武将放下后不可拖
            -- npc.txt 加 movable 字段（默认 true），false 时此 unit 放下后固定，拒绝起拖
            local npc = Unit_GetNpcRow and Unit_GetNpcRow(u.npc_id) or nil
            local movable = true
            if npc ~= nil and Row_GetBool ~= nil then
                movable = Row_GetBool(npc, "movable", true)
            end
            if not movable then
                print(string.format("[drag] 拒绝起拖: npc_id=%d 配置 movable=false (放置后固定)", u.npc_id))
                if Feedback_VibrateReject ~= nil then Feedback_VibrateReject() end
                return  -- Drag_State.source 仍 nil，后续 OnDragMove/End 自动 no-op
            end
            source.id = u.npc_id
            source.lv = u.lv
            source.from_handle = src_id
            source.w = u.width; source.h = u.height
            source.occupy_id = u.occupy_id
            Drag_State.origin_row = u.row
            Drag_State.origin_col = u.col
            -- T203 (2026-05-21)：起拖时隐藏 unit 头顶血量条；OnDragEnd 恢复（unit 仍存活时）
            if Battle_SetUnitHpBarVisible ~= nil then
                Battle_SetUnitHpBarVisible(src_id, false)
            end
        else
            -- 退化为 npc_id 1 lv 1
            source.lv = 1
            source.from_handle = 0
            source.w = 1; source.h = 1
            source.occupy_id = 1
        end
    else
        -- 背包卡片拖：默认 lv=1 / w h 由 npc.occupy_id 查
        source.lv = 1
        source.from_handle = 0
        local npc = Unit_GetNpcRow and Unit_GetNpcRow(source.id) or nil
        if npc then
            -- xLua C# Dictionary 用 Row_GetInt 读
            source.occupy_id = (Row_GetInt and Row_GetInt(npc, "occupy_id", 1)) or 1
            if Unit_GetOccupy then
                local occ = Unit_GetOccupy(source.occupy_id)
                if occ and occ.width and occ.height then
                    source.w = occ.width; source.h = occ.height
                else
                    source.w = 1; source.h = 1
                end
            else
                source.w = 1; source.h = 1
            end
        else
            source.w = 1; source.h = 1
            source.occupy_id = 1
        end
    end
    -- 2026-05-20 形状中心锚：取 occupy.center_offset 缓存到 source
    source.center_dr, source.center_dc = Drag_GetCenterOffset(source.occupy_id)
    Drag_State.source = source

    -- 触觉：起手震动（最轻 10ms）
    if Feedback_VibratePickup ~= nil then
        Feedback_VibratePickup()
    end

    -- Issue 3 — 拖拽 ghost 统一走 UI ghost 路径（inventory + unit_field 同源同层级）
    -- 渲染顺序由 BattleHud Canvas hierarchy 保证；pivot 按 center_offset 对齐形状中心格
    if Battle_ShowUIGhost ~= nil then
        local skey = ""
        if source.kind == "unit_field" then
            -- 场上单位：直接读 unit.sprite_key（Unit_Spawn 时已缓存）
            local u = Unit_GetByHandle and Unit_GetByHandle(source.from_handle or 0) or nil
            if u and u.sprite_key and u.sprite_key ~= "" then
                skey = u.sprite_key
            else
                local npc = Unit_GetNpcRow and Unit_GetNpcRow(source.id) or nil
                if npc and Row_GetString then skey = Row_GetString(npc, "sprite_key", "") end
            end
        else
            -- inventory / card_inventory：从 npc.txt 查 sprite_key
            local npc = Unit_GetNpcRow and Unit_GetNpcRow(source.id) or nil
            if npc and Row_GetString then skey = Row_GetString(npc, "sprite_key", "") end
        end
        local px, py = Drag_ComputePivot(source.w, source.h, source.center_dr, source.center_dc)
        Battle_ShowUIGhost(skey, sx, sy, px, py)
        Drag_State.ghost_handle = -1  -- 标记 UI ghost 模式（区分 world ghost handle>0）
    end

    -- Issue 3 — inventory drag 记录起手 slot index（背包→背包 落手时配对 target slot）
    -- card_inventory / inventory 都查；unit_field 不需要
    if (source.kind == "inventory" or source.kind == "card_inventory")
        and Battle_GetInventorySlotAtScreen ~= nil then
        local idx = Battle_GetInventorySlotAtScreen(sx, sy)
        if idx and idx > 0 then
            source.source_slot = idx
        end
        -- 卡片血量持久化（2026-05-22）：把背包卡当前 hp 读进 source.hp，
        -- 拖到场上 spawn 时透传给 Unit_Spawn(init_hp)；nil = 满血。
        local cards = Stash_GetCards and Stash_GetCards() or nil
        if cards ~= nil then
            local card = nil
            if source.source_slot ~= nil then
                card = cards[source.source_slot]
            end
            -- source_slot 没命中时按 npc_id 找第一张（与 Place_StashDrop 同款兜底）
            if card == nil then
                for _, c in ipairs(cards) do
                    if c.npc_id == source.id then card = c; break end
                end
            end
            if card ~= nil then source.hp = card.hp end
        end
        -- Round 6 — Issue 2 诊断：source_slot 没记到时打详细日志
        print(string.format("[drag] inventory begin src_slot=%s sx=%.1f sy=%.1f",
            tostring(idx), sx, sy))
    end

    -- 全场可放置格高亮（淡黄）
    Drag_BroadcastHighlight(1)  -- yellow
    print(string.format("[drag] begin src_id=%d kind=%s w=%d h=%d slot=%s",
        source.id, source.kind, source.w, source.h, tostring(source.source_slot or "nil")))
    Event_Emit("DragBegin", source)
end

-- ============ Battle_OnDragMove ============

function Battle_OnDragMove(sx, sy)
    if Drag_State.source == nil then return end
    if Battle_ScreenToCellRow == nil or Battle_ScreenToCellCol == nil then return end

    -- ghost 位置始终跟随鼠标（无论在哪个 UI 区域都要显示）
    if Drag_State.ghost_handle == -1 then
        if Battle_MoveUIGhost ~= nil then Battle_MoveUIGhost(sx, sy) end
    elseif Drag_State.ghost_handle > 0 and Battle_ScreenToWorldX ~= nil and Battle_SetWorldPosition ~= nil then
        local wx = Battle_ScreenToWorldX(sx, sy)
        local wy = Battle_ScreenToWorldY(sx, sy) + Drag_State.ghost_finger_offset
        Battle_SetWorldPosition(Drag_State.ghost_handle, wx, wy)
    end

    -- Bug 2 fix：鼠标在背包面板内 → 背包"挡住"战场，跳过 cell 判定 + 清旧 bbox 高亮
    local over_inv = (Battle_IsPointerOverInventory ~= nil) and Battle_IsPointerOverInventory(sx, sy) or false
    if over_inv then
        -- 清旧 bbox：普通拖回 yellow/None；解锁卡拖回 grey/None
        local is_unlock_card_2 = (Drag_State.source ~= nil and Drag_State.source.kind == "unlock_card")
        if Drag_State.last_bbox ~= nil then
            local b = Drag_State.last_bbox
            for r = b.row, b.row + b.h - 1 do
                for c = b.col, b.col + b.w - 1 do
                    local unlocked = (Battle_IsCellUnlocked ~= nil) and Battle_IsCellUnlocked(r, c) or false
                    local in_camp  = (Battle_IsCellInCamp   ~= nil) and Battle_IsCellInCamp(r, c)   or false
                    if is_unlock_card_2 then
                        if (not unlocked) and (not in_camp) then
                            Battle_SetCellHighlight(r, c, 6)
                        else
                            Battle_SetCellHighlight(r, c, 0)
                        end
                    else
                        if unlocked and not in_camp then
                            Battle_SetCellHighlight(r, c, 1)
                        else
                            Battle_SetCellHighlight(r, c, 0)
                        end
                    end
                end
            end
            Drag_State.last_bbox = nil
        end
        Drag_State.last_target_cell = nil
        Drag_State.last_target_state = nil
        return
    end

    local cursor_row = Battle_ScreenToCellRow(sx, sy)
    local cursor_col = Battle_ScreenToCellCol(sx, sy)
    if cursor_row == -1 or cursor_col == -1 then
        return  -- 无 main camera
    end

    -- 2026-05-20 形状中心锚（user 拍板）：鼠标位置 = 形状中心格 → top-left = cursor - center_offset
    -- 中心格规则：1 格自身/2 格左上/3 格直中间/3 格 L 拐点/田字左上；数据在 occupy.center_offset
    -- 解锁卡与普通卡统一走此规则（取代旧 floor((dim-1)/2) 公式 + 解锁卡 oaTopLeft 偏支路）
    local source = Drag_State.source
    local center_dr = source.center_dr or 0
    local center_dc = source.center_dc or 0
    local row = cursor_row - center_dr
    local col = cursor_col - center_dc
    -- 同尺寸 snap：落位 bbox 触到同尺寸单位时锚点吸附到目标（修「偏 1 格就 red」体验问题）
    row, col = Drag_SnapAnchorToTarget(row, col, source)

    -- 跨 cell 时计算新状态（用 anchor row/col 而非 cursor row/col 当 cache key，避免同一 anchor 重复刷）
    if Drag_State.last_target_cell == nil
        or Drag_State.last_target_cell.row ~= row
        or Drag_State.last_target_cell.col ~= col then

        local new_state
        if source.kind == "unlock_card" then
            -- Phase 2.5 — 解锁卡走 shape-based 检测（mask 内全 cell 必须未解锁 + 不踩营帐 + 不出界）
            local mask = Drag_GetShapeMask(source.occupy_id)
            if Drag_ShapeBboxAllLocked(row, col, mask) then
                new_state = 3  -- green (落手判定 OK)
            else
                new_state = 4  -- red (落手判定阻碍)
            end
            -- Issue 5 — 解锁卡专用：逐 cell 上色（未解锁 cell 涂 grey, 已解锁/营/越界 涂 red）
            -- 仍传 new_state 给 Drag_SetHighlightForMask 仅作为「整体判定结果」，
            -- 内部按 cell 自行判定具体颜色。
            Drag_SetHighlightForMask(row, col, mask, new_state)
        else
            new_state = Place_EvalCell(row, col, source)
            Drag_SetHighlightForBbox(row, col, source.w, source.h, new_state)
        end
        Drag_State.last_target_cell = { row = row, col = col }

        if new_state ~= Drag_State.last_target_state then
            if (new_state == 2 or new_state == 3) and Feedback_VibrateGreen ~= nil then
                -- DeepYellow（升级预告）与 Green（合成/普通可放）都触发"可放"触觉
                Feedback_VibrateGreen()
            end
            -- v5 round 3 用户拍板（2026-05-15）：拖拽失败（red state=4）不震动；只保留成功震动
            Drag_State.last_target_state = new_state
        end
    end
end

-- ============ 2026-05-20 形状中心锚（user 拍板） ============
-- 用户规则：拖拽时鼠标位置对准「占位形状的中心格」，而不是 bbox 几何中心：
--   1 格→该格;2 格→左/上;3 格直→中间;3 格 L→拐点;田字 4 格→左上首格
-- 数据落 occupy.txt 的 center_offset 列 [dr, dc]（0-indexed，bbox 内偏移）
-- 落位锚点：anchor_row = cursor_row - center_dr;ghost 视觉 pivot 同步对齐。

function Drag_GetCenterOffset(occupy_id)
    if occupy_id == nil then return 0, 0 end
    if CS == nil or CS.HeroDefense == nil or CS.HeroDefense.Config == nil then return 0, 0 end
    local cfg = CS.HeroDefense.Config.ConfigBridge
    local row = cfg.GetTableInfo("occupy", "id", tostring(occupy_id))
    if row == nil then return 0, 0 end
    local arr = nil
    if Row_GetTable ~= nil then arr = Row_GetTable(row, "center_offset") end
    if type(arr) == "table" and #arr >= 2 then
        return tonumber(arr[1]) or 0, tonumber(arr[2]) or 0
    end
    return 0, 0
end

-- pivot 规格化坐标（Unity RectTransform.pivot，0..1 在 bbox 内）
-- pivotX = (dc + 0.5) / W;pivotY = (H - dr - 0.5) / H（Unity pivot Y 从底起,翻 row）
function Drag_ComputePivot(w, h, dr, dc)
    w = w or 1; h = h or 1; dr = dr or 0; dc = dc or 0
    if w <= 0 or h <= 0 then return 0.5, 0.5 end
    local px = (dc + 0.5) / w
    local py = (h - dr - 0.5) / h
    return px, py
end

-- 2026-05-20 同尺寸 snap:source bbox 与 exact-1 个相交单位 w/h 相同时把 anchor snap 到那个目标。
-- 解决「同尺寸卡互相拖动时只有精确重合才触发升级/合成/替换,偏 1 格就 red」的体验问题。
-- 大小不一致或多单位相交时不 snap（cover 检测 + 「相交即阻碍」规则保持）。
function Drag_SnapAnchorToTarget(row, col, source)
    if source == nil or Unit_FindIntersecting == nil then return row, col end
    local w = source.w or 1
    local h = source.h or 1
    local list = Unit_FindIntersecting(row, col, w, h)
    -- 排除自己（unit_field 源）
    if source.from_handle and source.from_handle ~= 0 then
        local filtered = {}
        for _, hd in ipairs(list) do
            if hd ~= source.from_handle then filtered[#filtered + 1] = hd end
        end
        list = filtered
    end
    if #list ~= 1 then return row, col end
    local tgt = Unit_GetByHandle and Unit_GetByHandle(list[1]) or nil
    if tgt == nil then return row, col end
    if tgt.width == w and tgt.height == h then
        return tgt.row, tgt.col
    end
    return row, col
end

-- ============ Phase 2.5 解锁卡 shape-based 检测 ============
--
-- shape_mask 是 occupy.txt 的 json 列（"[[1,0],[1,1]]"）。读取链：
--   1. ConfigBridge.GetTableInfo("occupy", "id", occupy_id) → row
--   2. Row_GetTable(row, "shape_mask") → 嵌套 Lua table（C# 侧 GetFieldTable 解析 json）
--   3. 失败兜底 1×1 mask 避免崩
function Drag_GetShapeMask(occupy_id)
    if occupy_id == nil then return {{1}} end
    if CS == nil or CS.HeroDefense == nil or CS.HeroDefense.Config == nil then
        return {{1}}
    end
    local cfg = CS.HeroDefense.Config.ConfigBridge
    local row = cfg.GetTableInfo("occupy", "id", tostring(occupy_id))
    if row == nil then return {{1}} end

    local mask = nil
    if Row_GetTable ~= nil then
        mask = Row_GetTable(row, "shape_mask")
    end
    if mask == nil or type(mask) ~= "table" or #mask == 0 then
        return {{1}}
    end
    return mask
end

-- 检查 bbox 内 mask=1 的所有 cell 都未解锁 + 不出界 + 不踩营帐
-- 与 ShapeBboxAllUnlocked 语义相反：解锁卡要求目标 cell **全部未解锁**
function Drag_ShapeBboxAllLocked(top_row, top_col, mask)
    if mask == nil then return false end
    for dr = 1, #mask do
        local row_arr = mask[dr]
        if type(row_arr) ~= "table" then return false end
        for dc = 1, #row_arr do
            local v = row_arr[dc]
            if v == 1 then
                local r = top_row + dr - 1
                local c = top_col + dc - 1
                if Battle_IsCellInBounds == nil or not Battle_IsCellInBounds(r, c) then return false end
                if Battle_IsCellInCamp ~= nil and Battle_IsCellInCamp(r, c) then return false end
                -- 解锁卡：目标必须未解锁；已解锁 → 红
                if Battle_IsCellUnlocked ~= nil and Battle_IsCellUnlocked(r, c) then return false end
            end
        end
    end
    return true
end

-- 按 mask 形状刷高亮（仅 mask=1 的 cell 上色）；与 Drag_SetHighlightForBbox 类似但走 mask
-- Round 8 修复：解锁卡 unlock_card 与普通卡同语义 ——
--   bbox 内 mask=1 cell 统一刷 state_enum：
--     state_enum=3 (green)  → 全部 cell 可解锁（OnDragMove Drag_ShapeBboxAllLocked == true 时传入）
--     state_enum=4 (red)    → 整 bbox 冲突（未解锁 + 越界 + 踩营 任一不满足）
--   还原旧 bbox 时按 unlock_card / 普通卡区分背景色：
--     解锁卡：未解锁 + 非营 → grey (6)，已解锁 → None (0)（与 broadcast 引导一致）
--     普通卡：已解锁 + 非营 → yellow (1)，否则 None (0)
function Drag_SetHighlightForMask(top_row, top_col, mask, state_enum)
    if Battle_SetCellHighlight == nil then return end
    -- 是否解锁卡（恢复背景色逻辑分支）：source.kind == "unlock_card"
    local is_unlock_card = (Drag_State.source ~= nil and Drag_State.source.kind == "unlock_card")
    -- 先恢复旧 mask bbox 背景
    if Drag_State.last_bbox ~= nil then
        local b = Drag_State.last_bbox
        for r = b.row, b.row + b.h - 1 do
            for c = b.col, b.col + b.w - 1 do
                local unlocked = (Battle_IsCellUnlocked ~= nil) and Battle_IsCellUnlocked(r, c) or false
                local in_camp  = (Battle_IsCellInCamp   ~= nil) and Battle_IsCellInCamp(r, c)   or false
                if is_unlock_card then
                    if (not unlocked) and (not in_camp) then
                        Battle_SetCellHighlight(r, c, 6)  -- 回 grey（broadcast 引导色）
                    else
                        Battle_SetCellHighlight(r, c, 0)
                    end
                else
                    if unlocked and not in_camp then
                        Battle_SetCellHighlight(r, c, 1)  -- 回 yellow
                    else
                        Battle_SetCellHighlight(r, c, 0)
                    end
                end
            end
        end
    end
    -- 刷新 mask=1 的 cell —— 统一使用外层 state_enum（green=3 / red=4），
    -- 与常规卡片拖战场的 bbox 整体绿/红语义一致，反馈更明确。
    local h = #mask
    local w = (h > 0 and type(mask[1]) == "table") and #mask[1] or 1
    for dr = 1, h do
        local row_arr = mask[dr]
        if type(row_arr) == "table" then
            for dc = 1, #row_arr do
                if row_arr[dc] == 1 then
                    local r = top_row + dr - 1
                    local c = top_col + dc - 1
                    Battle_SetCellHighlight(r, c, state_enum)
                end
            end
        end
    end
    Drag_State.last_bbox = { row = top_row, col = top_col, w = w, h = h }
end

-- ============ Battle_OnDragEnd ============

function Battle_OnDragEnd(sx, sy)
    if Drag_State.source == nil then return end
    -- T203：拖拽结束统一恢复源 unit 头顶血量条（unit 已销毁时 BattleBridge 内自动 silent no-op）
    if Drag_State.source.kind == "unit_field"
        and Drag_State.source.from_handle
        and Drag_State.source.from_handle > 0
        and Battle_SetUnitHpBarVisible ~= nil
    then
        Battle_SetUnitHpBarVisible(Drag_State.source.from_handle, true)
    end
    local cursor_row, cursor_col = -1, -1
    if Battle_ScreenToCellRow ~= nil then
        cursor_row = Battle_ScreenToCellRow(sx, sy)
        cursor_col = Battle_ScreenToCellCol(sx, sy)
    end
    -- 2026-05-20 形状中心锚（与 Battle_OnDragMove 同步）：top-left = cursor - center_offset
    local source_for_anchor = Drag_State.source
    local row, col = cursor_row, cursor_col
    if cursor_row > 0 and cursor_col > 0 then
        local center_dr = source_for_anchor.center_dr or 0
        local center_dc = source_for_anchor.center_dc or 0
        row = cursor_row - center_dr
        col = cursor_col - center_dc
        -- 同尺寸 snap（与 OnDragMove 同步）
        row, col = Drag_SnapAnchorToTarget(row, col, source_for_anchor)
    end

    -- 清 ghost：UI 模式 hide，world 模式 destroy
    if Drag_State.ghost_handle == -1 then
        if Battle_HideUIGhost ~= nil then Battle_HideUIGhost() end
    elseif Drag_State.ghost_handle > 0 and Battle_DestroyUnit ~= nil then
        Battle_DestroyUnit(Drag_State.ghost_handle)
    end
    Drag_State.ghost_handle = 0

    -- 全场高亮清除
    Drag_BroadcastHighlight(0)  -- none

    local source = Drag_State.source
    -- F3/v6：场上单位 OR 背包卡 拖入商场 → 出售。优先级最高（商场顶带 / 背包左竖条 rect 不冲突）。
    local over_shop = (Battle_IsPointerOverShop ~= nil) and Battle_IsPointerOverShop(sx, sy) or false
    local sell_eligible = over_shop and (
        (source.kind == "unit_field" and source.from_handle and source.from_handle > 0)
        or source.kind == "inventory" or source.kind == "card_inventory")
    -- Bug 2 fix：松手落点在背包面板内 → 视为回退到背包（不走战场放置）
    local over_inv = (Battle_IsPointerOverInventory ~= nil) and Battle_IsPointerOverInventory(sx, sy) or false
    if sell_eligible then
        local pwx = (Battle_ScreenToWorldX ~= nil) and Battle_ScreenToWorldX(sx, sy) or sx
        local pwy = (Battle_ScreenToWorldY ~= nil) and Battle_ScreenToWorldY(sx, sy) or sy
        if source.kind == "unit_field" then
            -- 场上单位出售：删 unit + 加金
            local u = (Unit_GetByHandle ~= nil) and Unit_GetByHandle(source.from_handle) or nil
            local npc_id = (u and u.npc_id) or source.id
            local ulv = (u and u.lv) or source.lv or 1
            local usrc = u and u.source or nil
            local gain = (Shop_RecycleUnit ~= nil) and Shop_RecycleUnit(npc_id, ulv, usrc) or false
            if type(gain) == "number" and gain > 0 then
                local wx = (u and Battle_CellToWorldX) and Battle_CellToWorldX(u.row, u.col) or pwx
                local wy = (u and Battle_CellToWorldY) and Battle_CellToWorldY(u.row, u.col) or pwy
                if Unit_Destroy ~= nil then Unit_Destroy(source.from_handle) end
                if Feedback_Heal ~= nil then Feedback_Heal(wx, wy, gain) end
                if Feedback_VibrateSuccess ~= nil then Feedback_VibrateSuccess() end
                print(string.format("[drag] sell field npc=%s lv=%s gain=%dg", tostring(npc_id), tostring(ulv), gain))
            else
                Drag_AnimateReturn(source)
                if Feedback_RedDenied ~= nil then Feedback_RedDenied() end
                print(string.format("[drag] sell rejected(field) npc=%s (红卡/不可售)", tostring(npc_id)))
            end
        else
            -- 背包卡出售：定位卡(source_slot 优先,否则按 npc_id) → 删卡 + 加金
            local cards = (Stash_GetCards ~= nil) and Stash_GetCards() or {}
            local idx = source.source_slot
            local card = (idx and cards[idx]) or nil
            if card == nil then
                for i, c in ipairs(cards) do if c.npc_id == source.id then idx = i; card = c; break end end
            end
            local npc_id = (card and card.npc_id) or source.id
            local ulv = (card and card.lv) or source.lv or 1
            local usrc = card and card.source or nil
            local gain = (Shop_RecycleUnit ~= nil) and Shop_RecycleUnit(npc_id, ulv, usrc) or false
            if type(gain) == "number" and gain > 0 then
                if idx and Stash_RemoveAt ~= nil then Stash_RemoveAt(idx)
                elseif Stash_RemoveByNpcId ~= nil then Stash_RemoveByNpcId(npc_id) end
                if Feedback_Heal ~= nil then Feedback_Heal(pwx, pwy, gain) end
                if Feedback_VibrateSuccess ~= nil then Feedback_VibrateSuccess() end
                print(string.format("[drag] sell stash npc=%s lv=%s gain=%dg", tostring(npc_id), tostring(ulv), gain))
            else
                Drag_AnimateReturn(source)
                if Feedback_RedDenied ~= nil then Feedback_RedDenied() end
                print(string.format("[drag] sell rejected(stash) npc=%s (红卡/不可售)", tostring(npc_id)))
            end
        end
    elseif over_inv then
        -- Issue 3 — 落手在背包内 → 反查 target slot index → 触发合成/升级/互换
        -- 背包→背包：同 id 同 lv → 升级 / 异种可合 → 合成 / 否则 → SwapByIndex
        -- 场上→背包：source 是 unit_field → 走 Place_Replace 把场上 unit 放回 target slot
        local target_slot = (Battle_GetInventorySlotAtScreen ~= nil)
            and Battle_GetInventorySlotAtScreen(sx, sy) or -1
        -- Round 6 — Issue 2 诊断：over_inv 时打详细日志
        print(string.format("[drag] over_inv=true target_slot=%s src_slot=%s kind=%s sx=%.1f sy=%.1f",
            tostring(target_slot), tostring(source.source_slot or "nil"),
            tostring(source.kind), sx, sy))
        -- v5 round 4 (2026-05-15)：场上→背包面板空隙也应识别——退到"首空 slot"或"末尾追加"
        -- 仅 unit_field 走此 fallback；inventory→inventory 没具体目标就没意义
        if (not target_slot or target_slot < 1)
            and source.kind == "unit_field"
            and Stash_FindFirstEmptySlot ~= nil then
            local fb = Stash_FindFirstEmptySlot()
            if fb and fb > 0 then target_slot = fb end
        end
        if target_slot and target_slot > 0 and Place_StashDrop ~= nil then
            local ok = Place_StashDrop(source, target_slot)
            if ok then
                if Feedback_VibrateSuccess ~= nil then Feedback_VibrateSuccess() end
            else
                Drag_AnimateReturn(source)
            end
        else
            -- 没命中且没空 slot → 还原
            Drag_AnimateReturn(source)
        end
    elseif source.kind == "unlock_card" then
        -- Phase 2.5 — 解锁卡落位走 Place_DropUnlockCard（mask 内全 cell 解锁）
        if row > 0 and col > 0 then
            local mask = Drag_GetShapeMask(source.occupy_id)
            local ok_pre = Drag_ShapeBboxAllLocked(row, col, mask)
            if ok_pre and Place_DropUnlockCard ~= nil then
                local ok = Place_DropUnlockCard(source, row, col)
                if ok then
                    if Feedback_VibrateSuccess ~= nil then Feedback_VibrateSuccess() end
                else
                    -- v5 round 4 (2026-05-15)：拖拽失败不震动
                    Drag_AnimateReturn(source)
                end
            else
                -- v5 round 4 (2026-05-15)：拖拽失败不震动
                Drag_AnimateReturn(source)
            end
        else
            Drag_AnimateReturn(source)
        end
    elseif row > 0 and col > 0 then
        local state = Place_EvalCell(row, col, source)
        if state == 2 or state == 3 then
            -- DeepYellow(升级预告) / Green(合成或普通放置)：统一落手流程
            -- Place_Resolve 内部按 overlap 自动分派 Merge_Upgrade / Merge_Synth / Place_Direct
            local ok = Place_Resolve(row, col, source)
            if ok then
                if Feedback_VibrateSuccess ~= nil then
                    Feedback_VibrateSuccess()
                end
            end
        elseif state == 4 then
            -- 红色：弹回原位 — v5 round 4 (2026-05-15) 用户拍板：拖拽失败不震动
            Drag_AnimateReturn(source)
        else
            -- 黄/none：拖去无效区，弹回（不视为错误）
            Drag_AnimateReturn(source)
        end
    else
        -- 落屏外：弹回
        Drag_AnimateReturn(source)
    end

    Drag_State.source = nil
    Drag_State.last_target_state = nil
    Drag_State.last_target_cell  = nil
    Event_Emit("DragEnd", source, row, col)
end

-- ============ 弹回原位（红色态 / 落屏外）============

function Drag_AnimateReturn(source)
    -- 若 unit_field 拖出：原 unit 仍在场上（DragBegin 不删原），无需操作
    -- 若 card_inventory 拖出：回退到背包（什么都不做即可，UI 自动还原）
    -- TODO: 200ms cubic-ease-in 视觉过渡（需 C# 端 BattleBridge.SetWorldPositionAnim 扩展）
end

-- ============ 全场 / bbox 高亮（调 Battle_SetCellHighlight）============

-- 广播全场高亮态。
-- state_enum: 0=none(清除), 1=yellow(可放置区), 2=darkYellow, 3=green, 4=red, 6=grey(未解锁引导，Issue 5)
-- 1=yellow 时仅对**已解锁 + 非营帐**格点亮（设计文档原话："战场网格中已解锁的格子边框出现淡黄色的高亮"）
-- 6=grey  时仅对**未解锁 + 非营帐 + 在界内**格点亮（拖解锁卡引导）
function Drag_BroadcastHighlight(state_enum)
    if Battle_SetCellHighlight == nil then return end
    local _gr = (GridState_State and GridState_State.rows) or 8
    local _gc = (GridState_State and GridState_State.cols) or 12
    for r = 1, _gr do
        for c = 1, _gc do
            if state_enum == 0 then
                Battle_SetCellHighlight(r, c, 0)
            elseif state_enum == 1 then
                -- 仅在解锁 + 非营帐格点亮 yellow
                local unlocked = (Battle_IsCellUnlocked ~= nil) and Battle_IsCellUnlocked(r, c) or false
                local in_camp  = (Battle_IsCellInCamp   ~= nil) and Battle_IsCellInCamp(r, c)   or false
                if unlocked and not in_camp then
                    Battle_SetCellHighlight(r, c, 1)
                else
                    Battle_SetCellHighlight(r, c, 0)
                end
            elseif state_enum == 6 then
                -- Issue 5 — 拖解锁卡：仅未解锁 + 非营帐格涂灰
                local unlocked = (Battle_IsCellUnlocked ~= nil) and Battle_IsCellUnlocked(r, c) or false
                local in_camp  = (Battle_IsCellInCamp   ~= nil) and Battle_IsCellInCamp(r, c)   or false
                if (not unlocked) and (not in_camp) then
                    Battle_SetCellHighlight(r, c, 6)
                else
                    Battle_SetCellHighlight(r, c, 0)
                end
            end
        end
    end
end

-- 仅对 bbox 范围的 cell 设态（避免每帧全场刷）
function Drag_SetHighlightForBbox(row, col, w, h, state_enum)
    if Battle_SetCellHighlight == nil then return end
    -- 先恢复旧 bbox：解锁 cell 回 yellow（保持拖拽中的"可放置区"提示），未解锁回 None
    if Drag_State.last_bbox ~= nil then
        local b = Drag_State.last_bbox
        for r = b.row, b.row + b.h - 1 do
            for c = b.col, b.col + b.w - 1 do
                local unlocked = (Battle_IsCellUnlocked ~= nil) and Battle_IsCellUnlocked(r, c) or false
                local in_camp  = (Battle_IsCellInCamp   ~= nil) and Battle_IsCellInCamp(r, c)   or false
                if unlocked and not in_camp then
                    Battle_SetCellHighlight(r, c, 1)  -- 回 yellow
                else
                    Battle_SetCellHighlight(r, c, 0)  -- 回 None
                end
            end
        end
    end
    -- 设新 bbox
    for r = row, row + h - 1 do
        for c = col, col + w - 1 do
            Battle_SetCellHighlight(r, c, state_enum)
        end
    end
    Drag_State.last_bbox = { row = row, col = col, w = w, h = h }
end

-- 重置（场景退出）
function Drag_ResetAll()
    if Drag_State.ghost_handle == -1 then
        if Battle_HideUIGhost ~= nil then Battle_HideUIGhost() end
    elseif Drag_State.ghost_handle > 0 and Battle_DestroyUnit ~= nil then
        Battle_DestroyUnit(Drag_State.ghost_handle)
    end
    Drag_State.ghost_handle = 0
    Drag_State.source = nil
    Drag_State.last_target_state = nil
    Drag_State.last_target_cell  = nil
    Drag_State.last_bbox         = nil
    Drag_BroadcastHighlight(0)
end
