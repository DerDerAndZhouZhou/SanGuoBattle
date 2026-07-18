-- Game/lua/module/grid/drag_logic.lua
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
    Drag_State.last_bbox = nil   -- 审查 I：幂等表跨局/热重载残留兜底
    Drag_State.last_path = nil
    Drag_State.ready = true
    print("[drag] init done")
end

-- ============ Battle_OnDragBegin（C# DragInputBridge 触发）============

-- src_id_str: C# 端的 srcId（卡片 / 单位的标识 string）
-- src_kind_str: "card_inventory" / "unit_field" / "unit_test"
function Battle_OnDragBegin(src_id_str, src_kind_str, sx, sy)
    if not Drag_State.ready then return end
    if Order_IsInteractionLocked ~= nil and Order_IsInteractionLocked() then return end
    if Drag_State.source ~= nil then
        -- 已在拖拽 → 忽略（DragInputBridge 已锁定第一指）
        return
    end
    local src_kind = tostring(src_kind_str or "card_inventory")
    local src_id

    src_id = tonumber(tostring(src_id_str)) or 0
    if src_id == 0 then
        print("[drag] OnDragBegin invalid src_id=" .. tostring(src_id_str))
        return
    end
    if src_kind == "squad_shop" then
        if Order_SelectSquadByNpcId == nil or not Order_SelectSquadByNpcId(src_id) then
            if Shop_ShowToast ~= nil then Shop_ShowToast("当前不能挂载该队伍") end
            return
        end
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
            -- 2026-06-14 用户：鼠标【按下】不改变卡片任何状态 → 移动中的单位被再拖时【继续走】(不停)。
            --   拖拽中按它"当前视觉格"动态算路径(Place_GetUnitMovePath→Unit_GetCurrentCell);
            --   松手(OnDragEnd)才停在当前格 + 移到新目标(= 先停下再移动)。此处刻意不动 u.moving / 位置。
            -- 批2 (2026-06-14)：施法前摇态单位不可拖（释技中位置锁定，拖走会丢落点/动画错位）
            if u.cast_state ~= nil then
                print(string.format("[drag] 拒绝起拖: handle=%d 施法前摇中", src_id))
                if Feedback_VibrateReject ~= nil then Feedback_VibrateReject() end
                return
            end
            -- 审查 B (2026-06-11)：die 窗口（0.6s 延迟销毁）尸体不可拖——否则可走路/入包 1hp 复活/卖钱
            if u.state == "die" or (u.hp or 0) <= 0 then
                print(string.format("[drag] 拒绝起拖: handle=%d 已死亡(待销毁)", src_id))
                return
            end
            source.id = u.npc_id
            source.lv = u.lv
            source.from_handle = src_id
            source.w = u.width; source.h = u.height
            source.occupy_id = u.occupy_id
            Drag_State.origin_row = u.row
            Drag_State.origin_col = u.col
            -- 批1c：拖起我方单位 → 取消挂起的出手（行走/被拖期间不应有挂起的 t_hit 结算）
            if Attack_CancelPending ~= nil then Attack_CancelPending(u) end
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

    -- Issue 3 — 拖拽 ghost 统一走 UI ghost 路径（inventory + unit_field 同源同层级）。
    -- 2026-07-01 用户修正：C# ghost 以鼠标为锚点，鼠标落在卡图底部向上 1/4 高度处；
    -- 这里的 center_offset 仍只用于战场落点/高亮 snap。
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

    -- 2026-07-06 用户验收：已部署卡再次起拖(unit_field)也要显示己方可操作区域淡黄。
    --   黄=己方可操作区域/途经路径；绿=当前确切落点。drag end(行~399 Broadcast 0)必清。
    if Drag_ShouldShowOwnZoneHint(source) then
        Drag_BroadcastHighlight(1)  -- 可放置区域满场淡黄
    else
        Drag_BroadcastHighlight(0)  -- base（三区淡色）
    end
    print(string.format("[drag] begin src_id=%d kind=%s w=%d h=%d slot=%s",
        source.id, source.kind, source.w, source.h, tostring(source.source_slot or "nil")))
    Event_Emit("DragBegin", source)
end

-- ============ Battle_OnDragMove ============

function Battle_OnDragMove(sx, sy)
    if Drag_State.source == nil then return end
    if Order_IsInteractionLocked ~= nil and Order_IsInteractionLocked() then
        Drag_ResetAll()
        return
    end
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
        -- 清旧 bbox → 回"静息态"(拖卡时可放置区淡黄/否则 base)。2026-06-14:配合恢复满场可放置黄;
        --   drag end(行~399 Broadcast 0)兜底全清 → 无 stale 残留(旧 R1f 漏改问题已由 end 全清覆盖)。
        if Drag_State.last_bbox ~= nil then
            local b = Drag_State.last_bbox
            for r = b.row, b.row + b.h - 1 do
                for c = b.col, b.col + b.w - 1 do
                    Battle_SetCellHighlight(r, c, Drag_CellRestState(r, c))
                end
            end
            Drag_State.last_bbox = nil
        end
        Drag_ClearMovePath()
        Drag_State.last_target_cell = nil
        Drag_State.last_target_state = nil
        return
    end

    local cursor_row = Battle_ScreenToCellRow(sx, sy)
    local cursor_col = Battle_ScreenToCellCol(sx, sy)
    if cursor_row == -1 or cursor_col == -1 then
        -- 无 main camera / 坐标失效：同 over_inv 清 bbox → 回静息态(拖卡时可放置区淡黄/否则 base)（审查 J）
        if Drag_State.last_bbox ~= nil then
            local b = Drag_State.last_bbox
            for r = b.row, b.row + b.h - 1 do
                for c = b.col, b.col + b.w - 1 do
                    Battle_SetCellHighlight(r, c, Drag_CellRestState(r, c))
                end
            end
            Drag_State.last_bbox = nil
        end
        Drag_ClearMovePath()
        Drag_State.last_target_cell = nil
        Drag_State.last_target_state = nil
        return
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

    if source.kind == "squad_shop" then
        local hero = Unit_GetByCell ~= nil and Unit_GetByCell(row, col) or nil
        local summary = hero ~= nil and Order_GetHeroSummary ~= nil and Order_GetHeroSummary(hero.handle) or nil
        local new_state = summary ~= nil and summary.alive and 3 or 4
        Drag_ClearMovePath()
        Drag_SetHighlightForBbox(row, col, 1, 1, new_state)
        Drag_State.last_target_cell = { row = row, col = col }
        Drag_State.last_target_state = new_state
        return
    end

    -- 跨 cell 时计算新状态（用 anchor row/col 而非 cursor row/col 当 cache key，避免同一 anchor 重复刷）
    if Drag_State.last_target_cell == nil
        or Drag_State.last_target_cell.row ~= row
        or Drag_State.last_target_cell.col ~= col then

        local new_state = Place_EvalCell(row, col, source)
        Drag_ClearMovePath()   -- R2：先清旧路径（再恢复/覆盖 bbox，避免次序互踩）
        Drag_SetHighlightForBbox(row, col, source.w, source.h, new_state)
        Drag_DrawMovePath(source, row, col, new_state)   -- R2：黄=途经路径（绿目标由 bbox 显示）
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

-- ============ Battle_OnDragEnd ============

function Battle_OnDragEnd(sx, sy)
    if Drag_State.source == nil then return end
    if Order_IsInteractionLocked ~= nil and Order_IsInteractionLocked() then
        Drag_ResetAll()
        return
    end
    -- 2026-06-14 用户：松手(释放)时才改变卡片状态。若拖的是【移动中】单位 → 此刻先停在它"当前视觉格"
    --   (按下时没停、一直在走),后续 eval/resolve 都从当前格算 = "先停下来再移动";拖回当前格即原地停。
    do
        local _s = Drag_State.source
        if _s.kind == "unit_field" and _s.from_handle and _s.from_handle > 0 and Unit_StopWalk ~= nil then
            local _u = Unit_GetByHandle and Unit_GetByHandle(_s.from_handle) or nil
            if _u ~= nil and _u.moving then Unit_StopWalk(_s.from_handle) end
        end
    end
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
    if source.kind == "squad_shop" then
        local ok = false
        if over_inv and Battle_GetInventorySlotAtScreen ~= nil then
            local hero_index = Battle_GetInventorySlotAtScreen(sx, sy)
            local hero_handle = BattleV2_State and BattleV2_State.own_hero_handles
                and BattleV2_State.own_hero_handles[hero_index] or nil
            ok = hero_handle ~= nil and Order_AttachPendingToHero ~= nil
                and Order_AttachPendingToHero(hero_handle)
        elseif not over_shop and row > 0 and col > 0 and Order_AttachPendingAtCell ~= nil then
            ok = Order_AttachPendingAtCell(row, col)
        end
        if ok then
            if Shop_ShowToast ~= nil then Shop_ShowToast("队伍已挂载") end
            if Feedback_VibrateSuccess ~= nil then Feedback_VibrateSuccess() end
        else
            Drag_AnimateReturn(source)
            if Shop_ShowToast ~= nil then
                local err = (Order_State and Order_State.last_error) or ""
                if err == "gold" then Shop_ShowToast("基金不足")
                elseif err == "squad_limit" then Shop_ShowToast("该武将队伍已满")
                else Shop_ShowToast("请拖到己方武将所在格") end
            end
        end
    elseif sell_eligible then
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
    elseif over_inv and BattleV2_IsCoreMode ~= nil and BattleV2_IsCoreMode() then
        -- mode 6 的该命中区是左上武将卡，仅接兵种 SKU；武将重摆不能借此收回背包。
        Drag_AnimateReturn(source)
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
            else
                -- 落手失败（如非己方区"走过去合成"不可达 / 背包满）→ 弹回原位
                Drag_AnimateReturn(source)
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
    Drag_State.last_bbox         = nil   -- 2026-06-11 验收修复②：不清会被下次拖拽 over_inv 分支当 stale bbox 重染
    Drag_State.last_path         = nil   -- 路径高亮缓存同清（格子已被上面 Broadcast(0) 清掉）
    Event_Emit("DragEnd", source, row, col)
end

-- ============ 弹回原位（红色态 / 落屏外）============

function Drag_AnimateReturn(source)
    -- 若 unit_field 拖出：原 unit 仍在场上（DragBegin 不删原），无需操作
    -- 若 card_inventory 拖出：回退到背包（什么都不做即可，UI 自动还原）
    -- TODO: 200ms cubic-ease-in 视觉过渡（需 C# 端 BattleBridge.SetWorldPositionAnim 扩展）
end

-- ============ 全场 / bbox 高亮（调 Battle_SetCellHighlight）============

-- 2026-06-14 用户最终设计：拖卡片(inventory)放置时,单元格"静息"高亮 = 可放置"区域"(己方区非营帐)淡黄(1),否则 base(0)。
-- 2026-07-06：场上卡(unit_field)再次起拖也显示己方区域淡黄，避免部署后移动缺失可操作范围提示。
--   高亮区分(用户拍板):黄=可放置"区域"(部署范围提示,满场) / 绿=光标当前"目标格"(确切落点,Place_EvalCell→bbox 显绿) / 红=非法。
--   即"黄=哪里能放、绿=放这一格",两色同屏区分开。移动(unit_field)的途经路径也用黄(同属"范围"语义,与部署不同时出现)。
--   拖拽中各处"清回静息态"统一调本函数(避免淡黄被光标走过 punch 成洞);drag end 必 Broadcast(0) 全清(行~399)→无残留。
function Drag_ShouldShowOwnZoneHint(source)
    if source == nil then return false end
    return source.kind == "inventory" or source.kind == "card_inventory" or source.kind == "unit_field"
end

function Drag_CellRestState(r, c)
    local s = Drag_State.source
    if s == nil then return 0 end
    if not Drag_ShouldShowOwnZoneHint(s) then return 0 end
    local in_camp = (Battle_IsCellInCamp ~= nil) and Battle_IsCellInCamp(r, c) or false
    if in_camp then return 0 end
    if Battle_IsCellInOwnZone ~= nil then return Battle_IsCellInOwnZone(r, c) and 1 or 0 end
    return 1   -- 无三区 API 时回退:非营帐即可放(旧全场行为)
end

-- 广播全场高亮态。
-- state_enum: 0=none(清回 base), 1=可放置"区域"满场提示(用户设计:部署范围→painted 黄1,区别于目标格的绿), 2=darkYellow, 3=green, 4=red
-- 2026-07-06 用户设计:背包卡/场上卡 begin 调 1 → 己方区非营帐刷淡黄;光标目标格由 bbox 转绿,移动路径仍可叠黄。
function Drag_BroadcastHighlight(state_enum)
    if Battle_SetCellHighlight == nil then return end
    -- 审查 G：GridState 未初始化时 rows/cols=0（Lua 0 为 truthy，`or` 兜底是死分支）→ 显式 <=0 兜底 8×10
    local _gr = (GridState_State and GridState_State.rows) or 0
    local _gc = (GridState_State and GridState_State.cols) or 0
    if _gr <= 0 then _gr = 8 end
    if _gc <= 0 then _gc = 10 end
    for r = 1, _gr do
        for c = 1, _gc do
            if state_enum == 0 then
                Battle_SetCellHighlight(r, c, 0)
            elseif state_enum == 1 then
                -- 可放置"区域" = 己方区非营帐格 淡黄(用户设计:黄=可放置区域,区别于光标目标格的绿);有三区 API 用之,否则回退非营帐即亮
                local in_camp = (Battle_IsCellInCamp ~= nil) and Battle_IsCellInCamp(r, c) or false
                local placeable
                if in_camp then placeable = false
                elseif Battle_IsCellInOwnZone ~= nil then placeable = Battle_IsCellInOwnZone(r, c)
                else placeable = true end
                Battle_SetCellHighlight(r, c, placeable and 1 or 0)
            end
        end
    end
end

-- ============ R2 玩家移动路径高亮（2026-06-11，块1.5 D1.5：黄=途经路径）============

-- 清上次绘制的路径格（回 base=0）。OnDragMove 跨格 / over_inv / 拖拽结束时调。
function Drag_ClearMovePath()
    if Drag_State.last_path == nil then return end
    if Battle_SetCellHighlight ~= nil then
        for _, cell in ipairs(Drag_State.last_path) do
                Battle_SetCellHighlight(cell.r, cell.c, Drag_CellRestState(cell.r, cell.c))
        end
    end
    Drag_State.last_path = nil
end

-- 拖场上单位 + 目标可放(green) → 画途经路径黄（不含目标格，目标由 bbox 显绿）。
-- 路径与 eval 同源（Place_GetUnitMovePath），eval=red(不可达) 时本函数不会被画（state~=3 早退）。
function Drag_DrawMovePath(source, row, col, state)
    if state ~= 3 or Battle_SetCellHighlight == nil or Place_GetUnitMovePath == nil then return end
    -- 2026-06-14 用户设计：己方区内移动=瞬间换位,无途经路径 → 不画黄路径(只光标目标格显绿)。
    if Place_IsOwnZoneMove ~= nil and Place_IsOwnZoneMove(source, row, col) then return end
    local p, applicable = Place_GetUnitMovePath(source, row, col)
    if not applicable or p == nil or #p < 2 then return end
    local drawn = {}
    for i = 1, #p - 1 do
        Battle_SetCellHighlight(p[i].r, p[i].c, 1)   -- 1=yellow 途经
        drawn[#drawn + 1] = p[i]
    end
    Drag_State.last_path = drawn
end

-- 2026-06-14 用户：拖拽【移动中】单位时,卡片自己走到新格 → 用上次光标目标重画路径(光标没动也刷新)。
-- 由 Unit_OnWalkStep(卡片每到一格)触发。只刷路径(黄),bbox 目标格(绿,光标没动不变)不重绘。
function Drag_RefreshMovePath()
    local s = Drag_State.source
    if s == nil then return end
    local tc = Drag_State.last_target_cell
    if tc == nil then return end
    local state = Place_EvalCell(tc.row, tc.col, s)
    Drag_ClearMovePath()
    Drag_DrawMovePath(s, tc.row, tc.col, state)
end

-- 仅对 bbox 范围的 cell 设态（避免每帧全场刷）
function Drag_SetHighlightForBbox(row, col, w, h, state_enum)
    if Battle_SetCellHighlight == nil then return end
    -- 2026-06-14:先恢复旧 bbox 回"静息态"(拖卡时可放置区→淡黄/否则 base),避免淡黄被光标走过 punch 成洞
    if Drag_State.last_bbox ~= nil then
        local b = Drag_State.last_bbox
        for r = b.row, b.row + b.h - 1 do
            for c = b.col, b.col + b.w - 1 do
                Battle_SetCellHighlight(r, c, Drag_CellRestState(r, c))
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
    if Drag_State.source ~= nil and Drag_State.source.kind == "unit_field"
        and Drag_State.source.from_handle and Drag_State.source.from_handle > 0
        and Battle_SetUnitHpBarVisible ~= nil then
        Battle_SetUnitHpBarVisible(Drag_State.source.from_handle, true)
    end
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
    Drag_State.last_path         = nil   -- 审查 I：场景退出清路径缓存（格子由下行 Broadcast(0) 全场清）
    Drag_BroadcastHighlight(0)
end
