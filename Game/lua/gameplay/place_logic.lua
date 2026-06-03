-- Game/lua/gameplay/place_logic.lua
-- Agent D / Step 7 — 拖放统一规则（Q16 相交即阻碍）
--
-- 规则（design.md §3.2 + Q16 拍板）：
--   状态评估 Place_EvalCell(row, col, source) → 4 态：
--     1 yellow      ：cell 在 player_area 且解锁 + 无相交 + 落位完全空
--     2 darkYellow  ：cell 占位与某场上单位完全重合 + 同种同级 + 同 occupy → 提示"升级"
--     3 green       ：cell 占位与某场上单位完全重合 + 同种同级 / 同种同 occupy（升级） OR 异种（合成）→ 可放下
--                     OR cell bbox 完全空 + 不出界不踩营地 → 直接放置
--     4 red         ：出界 / 踩营地 / 未解锁格 / 部分相交（Q16 相交即阻碍但 bbox 完全重合除外）
--
--   Q16 "相交即阻碍"：
--     绿色 only 当：
--       (a) 落位 bbox 与某单位**网格完全重合** 且 合成/升级判定通过
--       (b) 落位 bbox 完全空（不与任何单位相交）
--     部分相交（既不完全重合也不完全空）→ red
--
--   松手统一流程 Place_Resolve(row, col, source)（绿色态调用）：
--     1. 检测完全重合单位：
--        - 同种同级 → Unit_Upgrade（升级）
--        - 异种可合 → Unit_Synth（合成）→ 新单位生成
--          - 新占位被阻碍 → 入背包（卡片）
--     2. 完全空 → Unit_Place（直接放置）
--     3. 拖拽源是 unit_field：Unit_Destroy 原位
--     4. 触发事件 + 触觉反馈
--
-- 命名约定：CLAUDE.md §6
--   Place_* 全局函数

Place_State = Place_State or {
    ready = false,
}

function Place_Init()
    Place_State.ready = true
    print("[place] init done")
end

-- ============ 评估 cell 4 态 ============

-- 2026-05-20 用户拍板：放下判定大幅简化
-- 旧规则：「相交即阻碍」partial intersect → red
-- 新规则：只要解锁 + 形状能完整放下（不出界/不踩营/全解锁）→ green/dYlw；
--        落手时相交的卡片全部回背包（Place_ReplaceAll）
-- 高亮分级：
--   - 同种同级未满级 + 严格重合 → darkYellow (升级预告 state=2)
--   - 其它情况可放 → green (state=3)
--   - 出界/营帐/未解锁 → red (state=4)
function Place_EvalCell(row, col, source)
    if source == nil then return 0 end
    local w = source.w or 1
    local h = source.h or 1

    -- 硬性红判
    if Battle_IsCellInBounds == nil then return 0 end
    if not Place_BboxInBounds(row, col, w, h) then return 4 end
    if Place_BboxHitsCamp(row, col, w, h) then return 4 end

    -- T194 (2026-05-21)：解锁中 cell 允许放单格卡（覆盖 BboxAllUnlocked 的 C# 端 locked 判）
    -- 单格卡 + 落点是 unlocking → 跳过 BboxAllUnlocked，视为可放
    local is_single = (w == 1 and h == 1)
    local single_on_unlocking = is_single and GridState_IsUnlocking ~= nil and GridState_IsUnlocking(row, col)
    if not single_on_unlocking then
        if Place_BboxAllUnlocked(row, col, w, h) == false then return 4 end
    end

    -- 多占位卡（w>1 / h>1）落到含 unlocking 格子的 bbox → red
    if (w > 1 or h > 1) and GridState_IsUnlocking ~= nil then
        for r = row, row + h - 1 do
            for c = col, col + w - 1 do
                if GridState_IsUnlocking(r, c) then return 4 end
            end
        end
    end

    -- 收集相交单位（排除自己）
    if Unit_FindIntersecting == nil then return 3 end
    local intersected = Unit_FindIntersecting(row, col, w, h)
    if source.from_handle and source.from_handle ~= 0 then
        local filtered = {}
        for _, hd in ipairs(intersected) do
            if hd ~= source.from_handle then filtered[#filtered + 1] = hd end
        end
        intersected = filtered
    end

    -- 升级预告（darkYellow）：严格重合 + 同种同级未满级
    if #intersected == 1 and Unit_FindFullyOverlapping ~= nil then
        local overlap = Unit_FindFullyOverlapping(row, col, w, h)
        if overlap and (source.from_handle == 0 or overlap.handle ~= source.from_handle) then
            local same_kind = overlap.npc_id == source.id
            local same_lv   = overlap.lv == (source.lv or 1)
            local max_lv    = (Synthesis_GetMaxLv and Synthesis_GetMaxLv(overlap.npc_id)) or 3
            if same_kind and same_lv and overlap.lv < max_lv then
                return 2  -- darkYellow（升级预告）
            end
        end
    end

    -- 其余可放下场景（空格 / 任意相交 / fully cover / 不同占位 / partial intersect）→ green
    -- 落手时由 Place_Resolve 决定走 直接放置 / 升级 / 合成 / 把相交卡入包后替换
    return 3
end

function Place_BboxInBounds(row, col, w, h)
    for r = row, row + h - 1 do
        for c = col, col + w - 1 do
            if not Battle_IsCellInBounds(r, c) then return false end
        end
    end
    return true
end

function Place_BboxHitsCamp(row, col, w, h)
    if Battle_IsCellInCamp == nil then return false end
    for r = row, row + h - 1 do
        for c = col, col + w - 1 do
            if Battle_IsCellInCamp(r, c) then return true end
        end
    end
    return false
end

-- bbox 内每一格都已解锁才算 true（用户文档：完全放入解锁格 = 绿色 / 部分 = 红色）
function Place_BboxAllUnlocked(row, col, w, h)
    if Battle_IsCellUnlocked == nil then return true end  -- API 不可用时不卡（向后兼容）
    for r = row, row + h - 1 do
        for c = col, col + w - 1 do
            if not Battle_IsCellUnlocked(r, c) then return false end
        end
    end
    return true
end

-- ============ 落手统一流程 ============

-- 2026-05-20 用户拍板：落手流程大幅简化
-- 1) 空格 → Place_Direct
-- 2) 1 单位 fully-overlap + 同种同级未满级 → Merge_Upgrade
-- 3) 1 单位 fully-overlap + 异种 + Merge_CanSynthesize（双方均兵种） → Merge_Synth
-- 4) 其余任何相交（partial / multi / 异占位 cover / 非合成对 / 合成池 miss）→ Place_ReplaceAll：
--    所有相交卡 → 背包，source → target
function Place_Resolve(row, col, source)
    if source == nil then return false end
    local w = source.w or 1
    local h = source.h or 1

    -- 收集相交单位（排除自己）
    local intersected = Unit_FindIntersecting and Unit_FindIntersecting(row, col, w, h) or {}
    if source.from_handle and source.from_handle ~= 0 then
        local filtered = {}
        for _, hd in ipairs(intersected) do
            if hd ~= source.from_handle then filtered[#filtered + 1] = hd end
        end
        intersected = filtered
    end

    -- 1) 空格 → 直接放置
    if #intersected == 0 then
        return Place_Direct(row, col, source)
    end

    -- 2/3) 1 单位 严格 fully-overlap → 检查升级 / 合成
    if #intersected == 1 then
        local overlap = Unit_FindFullyOverlapping and Unit_FindFullyOverlapping(row, col, w, h) or nil
        if overlap and (source.from_handle == 0 or overlap.handle ~= source.from_handle) then
            local same_kind = overlap.npc_id == source.id
            local same_lv   = overlap.lv == (source.lv or 1)
            local max_lv    = (Synthesis_GetMaxLv and Synthesis_GetMaxLv(overlap.npc_id)) or 3
            -- 升级：同种同级 + 未满级
            if same_kind and same_lv and overlap.lv < max_lv then
                return Merge_Upgrade(overlap, source)
            end
            -- 合成：异种 + 双方兵种（Merge_CanSynthesize 内部门控）
            if not same_kind and Merge_CanSynthesize and Merge_CanSynthesize(source.id, overlap.npc_id) then
                local ok = Merge_Synth(overlap, source, row, col)
                if ok then return true end
                -- 合成池 miss → 落到下面 ReplaceAll
            end
        end
    end

    -- 4) 其余所有相交场景（partial、cover、多单位、同种满级、异种非兵种对、合成 miss）
    --    → 把所有相交卡入背包，source 落到 target
    return Place_ReplaceAll(row, col, source, intersected)
end

-- 2026-05-20 — 通用「相交即入包，source 落 target」replacement
-- intersected: Unit_FindIntersecting 返回的 handle 列表（排除自己后的）
-- 1. 所有 intersected → Stash_AddCard + Unit_Destroy（背包无上限，无需 pre-check）
-- 2. source 落 target：unit_field → Unit_MoveTo；inventory → Unit_Spawn + 扣卡
function Place_ReplaceAll(row, col, source, intersected)
    if source == nil then return false end
    intersected = intersected or {}
    -- v6 背包恢复上限：相交卡要入包，先确认有空位（来自背包的 source 落场后腾出 1 格）。
    -- 不够 → 拒绝整次替换（避免被删单位丢失）。
    if #intersected > 0 and Stash_GetCapacity ~= nil and Stash_GetCount ~= nil then
        local freeing = (source.kind == "card_inventory" or source.kind == "inventory") and 1 or 0
        local free_slots = Stash_GetCapacity() - Stash_GetCount() + freeing
        if free_slots < #intersected then
            print(string.format("[place] ReplaceAll 拒绝: 背包空位 %d < 待入包 %d", free_slots, #intersected))
            return false
        end
    end
    -- 1. 相交卡片入包（卡片血量持久化：收回背包携带当前 hp）
    for _, hd in ipairs(intersected) do
        local u = Unit_GetByHandle and Unit_GetByHandle(hd) or nil
        if u then
            if Stash_AddCard ~= nil then Stash_AddCard(u.npc_id, u.lv, "replace_to_stash", u.hp) end
            if Event_Emit ~= nil then Event_Emit("InventoryCardAdded", u.npc_id, u.lv) end
            if Unit_Destroy ~= nil then Unit_Destroy(hd) end
        end
    end
    -- 2. source 落 target
    -- 卡片血量持久化：spawn_hp = source 当前血量。
    --   unit_field → 删原前先抓 live unit.hp；card_inventory → 用 source.hp（drag 时从卡片读入）。
    local spawn_hp = source.hp
    if source.kind == "unit_field" and source.from_handle and source.from_handle ~= 0 then
        if Unit_MoveTo and Unit_MoveTo(source.from_handle, row, col) then
            if Feedback_VibrateSuccess ~= nil then Feedback_VibrateSuccess() end
            print(string.format("[place] ReplaceAll: 场上单位 %d 移动到 (%d,%d)，%d 张相交卡入包",
                source.from_handle, row, col, #intersected))
            return true
        end
        -- MoveTo 失败 → 删原 + 重 spawn（删原前抓 hp，避免重 spawn 满血）
        local from_u = Unit_GetByHandle and Unit_GetByHandle(source.from_handle) or nil
        if from_u ~= nil then spawn_hp = from_u.hp end
        if Unit_Destroy then Unit_Destroy(source.from_handle) end
    end
    local new_u = Unit_Spawn and Unit_Spawn(source.id, row, col, source.lv or 1, spawn_hp) or nil
    if new_u == nil then
        print(string.format("[place] ReplaceAll fail: Unit_Spawn nil npc=%d (%d,%d)", source.id or -1, row, col))
        return false
    end
    if source.kind == "card_inventory" or source.kind == "inventory" then
        if Event_Emit ~= nil then Event_Emit("InventoryCardConsumed", source.id, source.lv or 1) end
        if Stash_RemoveByNpcId ~= nil then Stash_RemoveByNpcId(source.id) end
    end
    if Feedback_VibrateSuccess ~= nil then Feedback_VibrateSuccess() end
    print(string.format("[place] ReplaceAll: source npc=%d 落 (%d,%d)，%d 张相交卡入包",
        source.id or -1, row, col, #intersected))
    return true
end

-- ============ Issue 4 — 替换分支（overlap + 不升级 / 不合成 时）============
--
-- 拍板规则：
--   背包 X → 场上 Y: 删 Y，spawn X 到 Y 位置；Y 卡入背包
--   场上 A → 场上 B: A/B 交换 row/col；若 A 原位置放不下 B 形状 → B 回背包
--
-- 参数：
--   overlap = 场上单位 (target 位置上已有的，将被替换)
--   source  = 拖拽源 (kind="inventory"/"card_inventory" 或 "unit_field")
--   row,col = 落位 bbox 左上 cell
function Place_Replace(overlap, source, row, col)
    if overlap == nil or source == nil then return false end

    if source.kind == "unit_field" and source.from_handle and source.from_handle ~= 0 then
        -- 场上 A → 场上 B: A/B 互换 row/col
        local from_h = source.from_handle
        local a = Unit_GetByHandle and Unit_GetByHandle(from_h) or nil
        local b = overlap
        if a == nil then return false end

        local a_row, a_col = a.row, a.col
        local b_row, b_col = b.row, b.col

        -- 先把双方占位都从 cells_occupied 抹掉，避免互换时校验冲突
        Unit_ForEachOccupyCell(a_row, a_col, a.width, a.height, function(r, c)
            if Unit_State.cells_occupied[Unit_Cell_Key(r, c)] == a.handle then
                Unit_State.cells_occupied[Unit_Cell_Key(r, c)] = nil
            end
        end)
        Unit_ForEachOccupyCell(b_row, b_col, b.width, b.height, function(r, c)
            if Unit_State.cells_occupied[Unit_Cell_Key(r, c)] == b.handle then
                Unit_State.cells_occupied[Unit_Cell_Key(r, c)] = nil
            end
        end)

        -- 校验 B 在 A 原位置能否放下（B 占位形状要 fit 到 A 的 cell）
        local b_can_fit_a = Unit_CanFit and Unit_CanFit(a_row, a_col, b.width, b.height) or false
        -- A 移到 B 位置一定可以（B 原本在那），但仍保险 CanFit 一下
        local a_can_fit_b = Unit_CanFit and Unit_CanFit(b_row, b_col, a.width, a.height) or false

        if not a_can_fit_b then
            -- 罕见：A 占位放不进 B 位置（B 是多格子但 A 单格无碍；此处主要防出界/营帐）→ 恢复占位回退
            Unit_ForEachOccupyCell(a_row, a_col, a.width, a.height, function(r, c)
                Unit_State.cells_occupied[Unit_Cell_Key(r, c)] = a.handle
            end)
            Unit_ForEachOccupyCell(b_row, b_col, b.width, b.height, function(r, c)
                Unit_State.cells_occupied[Unit_Cell_Key(r, c)] = b.handle
            end)
            print("[place] swap fail: A 形状放不进 B 位置")
            return false
        end

        -- A 搬到 B 位置
        a.row = b_row; a.col = b_col
        Unit_ForEachOccupyCell(b_row, b_col, a.width, a.height, function(r, c)
            Unit_State.cells_occupied[Unit_Cell_Key(r, c)] = a.handle
        end)
        if Battle_CellToWorldX ~= nil and Battle_SetWorldPosition ~= nil then
            Battle_SetWorldPosition(a.handle,
                Battle_CellToWorldX(b_row, b_col), Battle_CellToWorldY(b_row, b_col))
        end

        if b_can_fit_a then
            -- B 搬到 A 原位置
            b.row = a_row; b.col = a_col
            Unit_ForEachOccupyCell(a_row, a_col, b.width, b.height, function(r, c)
                Unit_State.cells_occupied[Unit_Cell_Key(r, c)] = b.handle
            end)
            if Battle_CellToWorldX ~= nil and Battle_SetWorldPosition ~= nil then
                Battle_SetWorldPosition(b.handle,
                    Battle_CellToWorldX(a_row, a_col), Battle_CellToWorldY(a_row, a_col))
            end
            print(string.format("[place] swap units %d<->%d (%d,%d)<->(%d,%d)",
                a.handle, b.handle, a_row, a_col, b_row, b_col))
        else
            -- A 占位形状放不下 B → 原计划：B 回背包，A 顶 B 位置
            -- Round 9 Issue 3+4 — pre-check stash 容量；满 → 拒绝整次替换（A 恢复原位 / B 也回原位）
            -- 注意此时已执行的副作用（需在 stash 满时全部回滚）：
            --   a.row/a.col 已 = b_row/b_col（line 267）
            --   cells_occupied[b 范围] = a.handle（line 268-270 — 把 A 在 b 位置打了占位）
            --   B 占位还没回写（line 243-247 已清），B 在 field 上"无占位但仍 unit_by_handle 中"
            if Stash_IsFull ~= nil and Stash_IsFull() then
                -- 回滚：清 A 在 b 位置的占位 → 把 A 还原到 a 位置 → 把 B 还原到 b 位置
                Unit_ForEachOccupyCell(b_row, b_col, a.width, a.height, function(r, c)
                    if Unit_State.cells_occupied[Unit_Cell_Key(r, c)] == a.handle then
                        Unit_State.cells_occupied[Unit_Cell_Key(r, c)] = nil
                    end
                end)
                a.row = a_row; a.col = a_col
                Unit_ForEachOccupyCell(a_row, a_col, a.width, a.height, function(r, c)
                    Unit_State.cells_occupied[Unit_Cell_Key(r, c)] = a.handle
                end)
                Unit_ForEachOccupyCell(b_row, b_col, b.width, b.height, function(r, c)
                    Unit_State.cells_occupied[Unit_Cell_Key(r, c)] = b.handle
                end)
                -- A 的 world position 也回 a_row/a_col
                if Battle_CellToWorldX ~= nil and Battle_SetWorldPosition ~= nil then
                    Battle_SetWorldPosition(a.handle,
                        Battle_CellToWorldX(a_row, a_col), Battle_CellToWorldY(a_row, a_col))
                end
                print(string.format("[place] swap fail: stash 满, B npc=%d lv=%d 无处去 → 拒绝, A/B 都回原位",
                    b.npc_id, b.lv))
                return false
            end
            if Stash_AddCard ~= nil then
                -- 卡片血量持久化：B 收回背包携带当前 hp
                local ok = Stash_AddCard(b.npc_id, b.lv, "replace_to_stash", b.hp)
                if not ok then
                    print(string.format("[place] WARN: Stash_AddCard 失败但 B handle=%d 即将被删 (pre-check 穿透; npc=%d lv=%d)",
                        b.handle, b.npc_id, b.lv))
                end
            end
            if Unit_Destroy ~= nil then Unit_Destroy(b.handle) end
            -- A 现在搬到 B 位置（B 已删，cells_occupied 已清；上面 a.row/a.col 已置 b_row/b_col 并写 cells）
            print(string.format("[place] swap fail B-fit-A: B handle=%d 入背包，A 顶 B 位置(%d,%d)",
                b.handle, b_row, b_col))
        end
        if Feedback_VibrateSuccess ~= nil then Feedback_VibrateSuccess() end
        return true
    end

    -- 背包 X → 场上 Y: 删 Y，spawn X 到 Y 位置；Y 卡入背包
    if source.kind == "card_inventory" or source.kind == "inventory" then
        local b = overlap
        local b_row, b_col = b.row, b.col
        local b_npc_id, b_lv = b.npc_id, b.lv
        local b_hp = b.hp  -- 卡片血量持久化：B 当前 hp，删 B 前抓存（还原/入包都要用）
        local src_w = source.w or 1
        local src_h = source.h or 1

        -- Round 9 Issue 3+4 — pre-check: 在删 B 之前确认 stash 有空 + source 占位能落在 B 位置
        --   1) Stash 满 → B 永远丢失 → 拒绝 replace
        --   2) source 占位在 B 锚点 (b_row,b_col) 出界 / 营帐 / 未解锁 → 也要拒绝
        --      (cover 分支 Place_EvalCell 只校验了 source bbox 当前落点，但 Place_Replace 把 source 移到 B 锚点
        --       — 如果 B 在 (1,1) 1×1，source 是 3×1，落 B 后 col 1..3 可能跨营/出界)
        if Stash_IsFull ~= nil and Stash_IsFull() then
            print(string.format("[place] replace fail: stash 已满，B npc=%d lv=%d 无处去 → 拒绝 (X 仍在 bag, B 仍在 field)",
                b_npc_id, b_lv))
            return false
        end
        if not Place_BboxInBounds(b_row, b_col, src_w, src_h) then
            print(string.format("[place] replace fail: source wxh=%dx%d 在 B 锚点 (%d,%d) 出界",
                src_w, src_h, b_row, b_col))
            return false
        end
        if Place_BboxHitsCamp(b_row, b_col, src_w, src_h) then
            print(string.format("[place] replace fail: source wxh=%dx%d 在 B 锚点 (%d,%d) 踩营帐",
                src_w, src_h, b_row, b_col))
            return false
        end
        if Place_BboxAllUnlocked(b_row, b_col, src_w, src_h) == false then
            print(string.format("[place] replace fail: source wxh=%dx%d 在 B 锚点 (%d,%d) 含未解锁 cell",
                src_w, src_h, b_row, b_col))
            return false
        end

        if Unit_Destroy ~= nil then Unit_Destroy(b.handle) end
        -- 卡片血量持久化：source 是背包卡 → 用 source.hp 上场（init_hp 透传）
        local new_u = Unit_Spawn and Unit_Spawn(source.id, b_row, b_col, source.lv or 1, source.hp) or nil
        if new_u == nil then
            -- 罕见：spawn 失败 → 还原 B（带回 B 原 hp）
            if Unit_Spawn ~= nil then Unit_Spawn(b_npc_id, b_row, b_col, b_lv, b_hp) end
            print("[place] replace fail: source spawn 失败，已还原 B")
            return false
        end
        -- 把 B 卡放回背包（pre-check 已确认 stash 有空位，理论必成功；仍兜底）
        if Stash_AddCard ~= nil then
            -- 卡片血量持久化：B 收回背包携带当前 hp
            local ok = Stash_AddCard(b_npc_id, b_lv, "replace_to_stash", b_hp)
            if not ok then
                print(string.format("[place] WARN: Stash_AddCard 失败但 B handle=%d 已删 (pre-check 穿透；npc=%d lv=%d)",
                    b.handle, b_npc_id, b_lv))
            end
        end
        -- 从背包扣 source 卡
        if Stash_RemoveByNpcId ~= nil then
            Stash_RemoveByNpcId(source.id)
        end
        Event_Emit("InventoryCardConsumed", source.id, source.lv or 1)
        if Feedback_VibrateSuccess ~= nil then Feedback_VibrateSuccess() end
        print(string.format("[place] replace bag->field src=%d wxh=%dx%d @(%d,%d), B npc=%d lv=%d 入背包",
            source.id, src_w, src_h, b_row, b_col, b_npc_id, b_lv))
        return true
    end

    print("[place] replace fail: unknown source.kind=" .. tostring(source.kind))
    return false
end

-- ============ 直接放置 ============

function Place_Direct(row, col, source)
    -- 卡片血量持久化：spawn_hp = source 当前血量（card_inventory 用 source.hp）
    local spawn_hp = source.hp
    -- unit_field 拖拽：移动（删原 → 新 spawn）
    if source.kind == "unit_field" and source.from_handle and source.from_handle ~= 0 then
        local from_h = source.from_handle
        -- 用 Unit_MoveTo 不动 handle 更省事（MoveTo 不改 hp，残血自然保留）
        if Unit_MoveTo and Unit_MoveTo(from_h, row, col) then
            return true
        end
        -- MoveTo 失败 → 删原 + 重 spawn（删原前抓 hp，避免重 spawn 满血）
        local u = Unit_GetByHandle and Unit_GetByHandle(from_h) or nil
        if u then
            spawn_hp = u.hp
            Unit_Destroy(from_h)
        end
    end

    -- card_inventory：新 spawn
    local new_u = Unit_Spawn and Unit_Spawn(source.id, row, col, source.lv or 1, spawn_hp) or nil
    if new_u == nil then
        print(string.format("[place] direct spawn fail npc=%d (%d,%d)", source.id, row, col))
        return false
    end
    -- 通知背包扣卡（事件 + 兜底直接调）。InventoryController 用 "inventory"，旧代码用 "card_inventory"，都视为背包来源
    if source.kind == "card_inventory" or source.kind == "inventory" then
        Event_Emit("InventoryCardConsumed", source.id, source.lv or 1)
        -- 兜底：直接调 Stash_RemoveByNpcId 立即移卡（避免 event 监听漏）
        if Stash_RemoveByNpcId ~= nil then
            Stash_RemoveByNpcId(source.id)
        end
    end
    return true
end

-- ============ Issue 3 — 落手在背包 slot 上的统一分派 ============
--
-- source: 拖拽源 { id, kind, lv, from_handle, source_slot, ... }
-- target_slot: 1-based slot index（Battle_GetInventorySlotAtScreen 返回）
--
-- 分支：
--   1. source.kind == "unit_field"      → 场上单位拖回背包某 slot：
--      target slot 为空 → 直接将场上 unit 放入背包（删 unit + Stash_AddCard）
--      target slot 有卡 → 同 id 同 lv 升级 / 否则当作互换语义（背包+场上 共占两位）暂走"放不下"返回 false
--   2. source.kind == "inventory|card_inventory" → 背包内拖拽：
--      a. target_slot == source.source_slot   → noop true
--      b. 同 id 同 lv 未满级                 → Merge_UpgradeInStash
--      c. 异种 + lv_sum 2..6                 → Merge_SynthInStash
--      d. 其他（异种但不合成 / 同种满级 / 目标空） → Stash_SwapByIndex
--
-- 返回 ok（true = 已处理；false = 未识别合法语义，让 drag_logic 走 AnimateReturn）
function Place_StashDrop(source, target_slot)
    -- Round 6 — Issue 2 诊断：入口日志
    if source == nil then
        print("[place] StashDrop fail: source=nil")
        return false
    end
    print(string.format("[place] StashDrop enter kind=%s id=%s src_idx=%s target_slot=%s",
        tostring(source.kind), tostring(source.id or "?"),
        tostring(source.source_slot or "nil"), tostring(target_slot)))
    if target_slot == nil or target_slot < 1 then
        print(string.format("[place] StashDrop fail: target_slot invalid (%s)", tostring(target_slot)))
        return false
    end
    if Stash_GetCards == nil then
        print("[place] StashDrop fail: Stash_GetCards nil")
        return false
    end
    local cards = Stash_GetCards()
    if cards == nil then return false end
    local target_card = cards[target_slot]
    print(string.format("[place] StashDrop target_card=%s",
        (target_card == nil) and "nil" or string.format("npc=%s lv=%s",
            tostring(target_card.npc_id), tostring(target_card.lv))))

    -- ===== unit_field 场上 → 背包 =====
    -- Round 11 (2026-05-15) — Issue 2a 修复：
    --   背包已无上限（Round 10）→ 场上单位拖到背包永远能成功落地。
    --   target slot 有卡时：先试升级 / 再试合成 / 都不行 → 直接把战场单位存入背包（不再 return false 回弹）。
    if source.kind == "unit_field" and source.from_handle and source.from_handle ~= 0 then
        local u = Unit_GetByHandle and Unit_GetByHandle(source.from_handle) or nil
        if u == nil then return false end
        if target_card == nil then
            -- 目标 slot 空 → 直接放入（卡片血量持久化：携带当前 hp）
            if Stash_AddCard ~= nil then
                local ok = Stash_AddCard(u.npc_id, u.lv, "field_to_stash", u.hp)
                if not ok then return false end
            end
            if Unit_Destroy ~= nil then Unit_Destroy(u.handle) end
            print(string.format("[place] field unit %d (npc=%d lv=%d) → stash slot=%d",
                u.handle, u.npc_id, u.lv, target_slot))
            return true
        end
        -- 目标 slot 有卡：
        -- 1) 同 id 同 lv 未满级 → 升级（unit 转换为升级源消失）
        if target_card.npc_id == u.npc_id and (target_card.lv or 1) == u.lv then
            local max_lv = (Synthesis_GetMaxLv and Synthesis_GetMaxLv(u.npc_id)) or 3
            if (target_card.lv or 1) < max_lv then
                target_card.lv = (target_card.lv or 1) + 1
                -- 卡片血量持久化：升级 = 全新卡 → 新 lv 满血写回卡片
                if Stash_FullHpFor ~= nil then
                    target_card.hp = Stash_FullHpFor(target_card.npc_id, target_card.lv)
                else
                    target_card.hp = nil
                end
                if Unit_Destroy ~= nil then Unit_Destroy(u.handle) end
                if Event_Emit ~= nil then Event_Emit("StashChanged") end
                print(string.format("[place] field unit %d → stash upgrade slot=%d to lv=%d",
                    u.handle, target_slot, target_card.lv))
                return true
            end
        end
        -- 2) 异种 lv_sum∈[2,6] → 合成：destroy 战场单位 + target_card 改为合成产物
        if target_card.npc_id ~= nil and u.npc_id ~= target_card.npc_id then
            local lv_sum = u.lv + (target_card.lv or 1)
            if lv_sum >= 2 and lv_sum <= 6 and Pool_Generate ~= nil then
                -- occupy_id：战场单位 u 自带；背包卡未存 occupy_id → 按 npc.txt 查
                local function _occupy_of(npc_id)
                    local r = Unit_GetNpcRow and Unit_GetNpcRow(npc_id) or nil
                    if r and Row_GetInt then return Row_GetInt(r, "occupy_id", 1) end
                    return 1
                end
                local a = { npc_id = u.npc_id, lv = u.lv, occupy_id = u.occupy_id or _occupy_of(u.npc_id) }
                local b = { npc_id = target_card.npc_id, lv = target_card.lv or 1, occupy_id = _occupy_of(target_card.npc_id) }
                -- 统一随机池迁移：场上→背包合成走 1001 池（formula 门控工兵/等级分流，与 merge_logic 一致）
                local result = Pool_Generate(1001, { inputs = {
                    { npc_id = a.npc_id, lv = a.lv, occupy_id = a.occupy_id },
                    { npc_id = b.npc_id, lv = b.lv, occupy_id = b.occupy_id },
                } })
                local output_npc_id = result and result.npc_id or nil
                if output_npc_id ~= nil then
                    local output_rarity = Merge_GetRarityByNpcId and Merge_GetRarityByNpcId(output_npc_id) or "rNone"
                    local pool_id = 1001
                    if Unit_Destroy ~= nil then Unit_Destroy(u.handle) end
                    -- 参考 Merge_SynthInStash 产物写法保持一致
                    target_card.npc_id = output_npc_id
                    target_card.lv = 1
                    target_card.kind = "unit"
                    target_card.source = "synth"
                    target_card.hp = nil  -- 卡片血量持久化：合成产物是全新卡 → 清残血 → 满血
                    if Event_Emit ~= nil then
                        Event_Emit("StashChanged")
                        Event_Emit("UnitSynthesized", 0, output_npc_id, output_rarity, pool_id)
                    end
                    print(string.format("[place] field→stash synth %d+%d (lv_sum=%d) → npc=%d (rarity=%s pool=%d) slot=%d",
                        a.npc_id, b.npc_id, lv_sum, output_npc_id, tostring(output_rarity or "?"),
                        pool_id or -1, target_slot))
                    return true
                end
                -- 合成 pool 空 → 落到下面"直接存包"分支
            end
        end
        -- 3) 同 id 满级 / 异种不可合 / 其他 → 直接把战场单位存入背包（背包无上限，必成功）
        if Stash_AddCard ~= nil then
            -- 卡片血量持久化：携带当前 hp
            local ok = Stash_AddCard(u.npc_id, u.lv, "field_to_stash", u.hp)
            if not ok then
                print(string.format("[place] field→stash slot=%d 非升级/合成, Stash_AddCard 失败", target_slot))
                return false
            end
        end
        if Unit_Destroy ~= nil then Unit_Destroy(u.handle) end
        print(string.format("[place] field unit %d (npc=%d lv=%d) → stash 追加入包（target slot=%d 有卡但不可升级/合成）",
            u.handle, u.npc_id, u.lv, target_slot))
        return true
    end

    -- ===== inventory / card_inventory 背包内 =====
    if source.kind ~= "inventory" and source.kind ~= "card_inventory" then
        return false
    end
    local src_idx = source.source_slot
    if src_idx == nil or src_idx < 1 then
        -- 起手没记到 source_slot（旧路径或失败兜底）→ 回退按 npc_id 找第一张
        if Stash_State and Stash_State.cards then
            for i, c in ipairs(Stash_State.cards) do
                if c.npc_id == source.id then src_idx = i; break end
            end
        end
    end
    if src_idx == nil then return false end
    if src_idx == target_slot then
        return true  -- 拖回原 slot
    end
    local src_card = cards[src_idx]
    if src_card == nil then return false end

    -- 目标 slot 空 → 互换（等价 swap：src 卡移到 target，原 target 空 ← 也移到 src 即可一致）
    if target_card == nil then
        if Stash_SwapByIndex ~= nil then return Stash_SwapByIndex(src_idx, target_slot) end
        return false
    end

    local same_id = (src_card.npc_id == target_card.npc_id) and src_card.npc_id ~= nil
    local same_lv = ((src_card.lv or 1) == (target_card.lv or 1))
    local src_lv  = src_card.lv or 1
    local tgt_lv  = target_card.lv or 1
    local max_lv  = (Synthesis_GetMaxLv and src_card.npc_id and Synthesis_GetMaxLv(src_card.npc_id)) or 3

    if same_id and same_lv and tgt_lv < max_lv then
        return Merge_UpgradeInStash and Merge_UpgradeInStash(src_idx, target_slot) or false
    end
    if (not same_id) and src_card.npc_id ~= nil and target_card.npc_id ~= nil then
        local lv_sum = src_lv + tgt_lv
        if lv_sum >= 2 and lv_sum <= 6 then
            local ok = Merge_SynthInStash and Merge_SynthInStash(src_idx, target_slot)
            if ok then return true end
            -- 合成失败 fall through 到 swap
        end
    end
    -- 默认互换
    if Stash_SwapByIndex ~= nil then return Stash_SwapByIndex(src_idx, target_slot) end
    return false
end

-- ============ Phase 2.5 解锁卡落位 ============
--
-- source: { kind="unlock_card", card_id="unlock_L1", occupy_id=105, sprite_key="unlock_card/v06_L1", w, h }
-- top_row, top_col: bbox 左上 cell
--
-- 落位规则：
--   1. 二次校验 mask 内所有 cell 未解锁 / 不出界 / 不踩营帐
--   2. 调 Battle_UnlockCell 把 mask=1 的 cell 全置 IsUnlocked=true
--   3. 派发 UnlockCardConsumed 事件 + 从背包移除该卡
--
-- 返回 ok, errmsg
function Place_DropUnlockCard(source, top_row, top_col)
    if source == nil then return false, "source nil" end
    if source.occupy_id == nil then return false, "occupy_id nil" end

    local mask = nil
    -- 优先调 drag_logic.Drag_GetShapeMask（同一份读取链），降级现场读
    if Drag_GetShapeMask ~= nil then
        mask = Drag_GetShapeMask(source.occupy_id)
    end
    if mask == nil or type(mask) ~= "table" or #mask == 0 then
        mask = {{1}}
    end

    -- 二次校验
    for dr = 1, #mask do
        local row_arr = mask[dr]
        if type(row_arr) == "table" then
            for dc = 1, #row_arr do
                if row_arr[dc] == 1 then
                    local r = top_row + dr - 1
                    local c = top_col + dc - 1
                    if Battle_IsCellInBounds == nil or not Battle_IsCellInBounds(r, c) then
                        return false, "out of bounds"
                    end
                    if Battle_IsCellInCamp ~= nil and Battle_IsCellInCamp(r, c) then
                        return false, "hit camp"
                    end
                    if Battle_IsCellUnlocked ~= nil and Battle_IsCellUnlocked(r, c) then
                        return false, "already unlocked"
                    end
                end
            end
        end
    end

    -- T194 (2026-05-21)：改调 GridState_StartUnlock 统一入口
    --   - grid.txt unlock_time=0 → 立即解锁（内部调 Battle_UnlockCell 同步 C# cell view）
    --   - unlock_time>0 → 进 unlocking 态 + Timer_After 后完成
    -- 老 Battle_UnlockCell 单调路径保留兜底（GridState_StartUnlock 未就位时退路）
    local unlocked_cells = 0
    for dr = 1, #mask do
        local row_arr = mask[dr]
        if type(row_arr) == "table" then
            for dc = 1, #row_arr do
                if row_arr[dc] == 1 then
                    local r = top_row + dr - 1
                    local c = top_col + dc - 1
                    if GridState_StartUnlock ~= nil then
                        GridState_StartUnlock(r, c)
                        unlocked_cells = unlocked_cells + 1
                    elseif Battle_UnlockCell ~= nil then
                        Battle_UnlockCell(r, c)
                        unlocked_cells = unlocked_cells + 1
                    end
                end
            end
        end
    end

    -- 通知事件 + 背包扣卡
    if Event_Emit ~= nil then
        Event_Emit("UnlockCardConsumed", source.card_id, unlocked_cells)
        Event_Emit("GridUnlocked", unlocked_cells)   -- P1-5 任务进度（unlock_cells）
    end
    if Stash_RemoveByCardId ~= nil then
        Stash_RemoveByCardId(source.card_id)
    end
    print(string.format("[place] unlock card %s @(%d,%d) unlocked %d cells",
        tostring(source.card_id or "?"), top_row, top_col, unlocked_cells))
    return true
end
