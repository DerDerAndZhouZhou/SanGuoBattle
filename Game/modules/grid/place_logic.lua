-- Game/lua/module/grid/place_logic.lua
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
    if Order_IsInteractionLocked ~= nil and Order_IsInteractionLocked() then return 4 end
    if source == nil then return 0 end
    local w = source.w or 1
    local h = source.h or 1

    -- 硬性红判
    if Battle_IsCellInBounds == nil then return 0 end
    if not Place_BboxInBounds(row, col, w, h) then return 4 end
    if Place_BboxHitsCamp(row, col, w, h) then return 4 end

    -- R1c (2026-06-10) 结构重设计·块1-D1.2 三区门控：
    --   背包卡（新部署 kind=inventory/card_inventory）只能落进【己方区】（左起 N 列，N=基地等级）→ 否则 red。
    --   场上单位移动（kind=unit_field）不受区限：可在网格内任意移动（含进入公共区/敌方区，见块2-2.2）。
    --   这是落点合法性的唯一门控点（Place_Resolve 只在 EvalCell 绿/暗黄态被调，Place_Replace 已死代码）。
    local is_deploy_from_bag = (source.kind == "card_inventory" or source.kind == "inventory")
    if is_deploy_from_bag and not Place_BboxInOwnZone(row, col, w, h) then
        return 4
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

    -- R2 玩家移动（2026-06-11，块2.2）：场上单位移动到空目标格必须存在可达路径（绕其它单位）→ 否则 red。
    -- 仅 1×1 自由移动单位适用（升级/合成等相交场景不走寻路，保持即时）。
    -- 2026-06-14 用户设计：己方区内移动=瞬间换位(不走路)→ 不需可达路径,直接放行;跨区/非己方才需路径。
    if #intersected == 0 and not Place_IsOwnZoneMove(source, row, col) then
        local p, applicable = Place_GetUnitMovePath(source, row, col)
        if applicable and p == nil then return 4 end
    end

    -- 2026-06-27 玩法重构 P1c：背包卡新部署到空格(非升级/合成) + 超人口上限 → red（建筑器械 cost=0 不拦）。
    if is_deploy_from_bag and #intersected == 0 and Pop_CanDeploy ~= nil and not Pop_CanDeploy(source.id) then
        return 4
    end

    -- 其余可放下场景（空格 / 任意相交 / fully cover / 不同占位 / partial intersect）→ green
    -- 落手时由 Place_Resolve 决定走 直接放置 / 升级 / 合成 / 把相交卡入包后替换
    return 3
end

-- R2 玩家移动（2026-06-11）：场上单位到 (row,col) 的移动路径。
-- 返回 path, applicable：applicable=false 表示该 source 不适用寻路（背包卡/多格/模块缺失），
-- applicable=true 且 path=nil 表示适用但不可达（eval 显红）。eval 与拖拽路径高亮共用本函数。
function Place_GetUnitMovePath(source, row, col)
    if Path_Find == nil or source == nil then return nil, false end
    if source.kind ~= "unit_field" or not source.from_handle or source.from_handle == 0 then return nil, false end
    local u = Unit_GetByHandle and Unit_GetByHandle(source.from_handle) or nil
    if u == nil or u.width ~= 1 or u.height ~= 1 then return nil, false end
    if Unit_PathBlockedFn == nil then return nil, false end
    -- 2026-06-14 用户：移动中单位拖拽 → 路径从它"当前视觉格"算(非 walk 目标);非移动=row/col。
    local cr, cc = u.row, u.col
    if Unit_GetCurrentCell ~= nil then
        local gr, gc = Unit_GetCurrentCell(source.from_handle)
        if gr ~= nil then cr, cc = gr, gc end
    end
    return Path_Find(cr, cc, row, col, Unit_PathBlockedFn(source.from_handle)), true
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

-- R1c (2026-06-10) 三区门控：bbox 内每一格都在【己方区】才算 true（背包卡部署落点判定）。
-- Battle_IsCellInOwnZone 由 C# GridMap 判定；Scene2D Cell.zone 优先，旧列阈值仅作 fallback。
function Place_BboxInOwnZone(row, col, w, h)
    if Battle_IsCellInOwnZone == nil then return true end  -- API 不可用时不卡（向后兼容）
    for r = row, row + h - 1 do
        for c = col, col + w - 1 do
            if not Battle_IsCellInOwnZone(r, c) then return false end
        end
    end
    return true
end

-- 2026-06-14 用户设计：判定本次拖拽是否"己方区内移动"(场上单位 + 源格&目标格都在己方区)。
--   true → 瞬间换位(Unit_MoveTo / Unit_SwapCells,不走路、不需可达路径);
--   false(跨区 / 非己方区的卡) → 走路移动(Unit_WalkTo + 寻路,块2.2)。
-- 仅 unit_field(场上单位)适用;背包部署(inventory)是"直接放入"不走本判定。
function Place_IsOwnZoneMove(source, row, col)
    if source == nil or source.kind ~= "unit_field" then return false end
    if source.from_handle == nil or source.from_handle == 0 then return false end
    if Battle_IsCellInOwnZone == nil then return false end
    local u = Unit_GetByHandle and Unit_GetByHandle(source.from_handle) or nil
    if u == nil then return false end
    -- 2026-06-14 用户：移动中按"当前视觉格"判己方区(非 walk 目标);非移动=row/col。
    local cr, cc = u.row, u.col
    if Unit_GetCurrentCell ~= nil then
        local gr, gc = Unit_GetCurrentCell(source.from_handle)
        if gr ~= nil then cr, cc = gr, gc end
    end
    return Battle_IsCellInOwnZone(cr, cc) and Battle_IsCellInOwnZone(row, col)
end

-- ============ 落手统一流程 ============

-- 2026-05-20 用户拍板：落手流程大幅简化
-- 1) 空格 → Place_Direct
-- 2) 1 单位 fully-overlap + 同种同级未满级 → Merge_Upgrade
-- 3) 1 单位 fully-overlap + 异种 + Merge_CanSynthesize（双方均兵种） → Merge_Synth
-- 4) 其余任何相交（partial / multi / 异占位 cover / 非合成对 / 合成池 miss）→ Place_ReplaceAll：
--    所有相交卡 → 背包，source → target
function Place_Resolve(row, col, source)
    if Order_IsInteractionLocked ~= nil and Order_IsInteractionLocked() then return false end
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
            local can_upgrade = same_kind and same_lv and overlap.lv < max_lv
            -- 合成：异种 或 工兵对（R4：工兵 max_lv=1 升级路由失效，同 id 也走合成出器械）
            local eng_pair = Merge_IsEngineerPair ~= nil and Merge_IsEngineerPair(source.id, overlap.npc_id)
            local can_synth = (not same_kind or eng_pair) and Merge_CanSynthesize and Merge_CanSynthesize(source.id, overlap.npc_id)
            if can_upgrade or can_synth then
                -- 2026-06-18 用户：合成/升级只在【己方区】即时生效；【非己方区】(场上)要合成必须"走过去"——
                --   场上单位拖到可合成单位 B 上 = 沿路径走到 B 格，到达回调里再合成（Unit_WalkToMerge）。
                --   判据 = 目标格是否己方区（不用 Place_IsOwnZoneMove：它对背包卡恒 false，会误禁己方区内背包卡升级）。
                local target_in_own = (Battle_IsCellInOwnZone == nil) or Battle_IsCellInOwnZone(row, col)
                if not target_in_own then
                    -- 非己方区：场上单位"走过去"再合成（到达即 Merge）；不可达 → false（弹回）。
                    if source.kind == "unit_field" and source.from_handle and source.from_handle ~= 0
                        and Unit_WalkToMerge ~= nil then
                        return Unit_WalkToMerge(source.from_handle, overlap.handle)
                    end
                    return false   -- 背包卡(eval 已限己方区,理论不至此) → 不即时合成
                end
                -- 己方区：即时合成 / 升级（原行为）
                if can_upgrade then
                    return Merge_Upgrade(overlap, source)
                end
                local ok = Merge_Synth(overlap, source, row, col)
                if ok then return true end
                -- 颜色模型无候选 → 落到下面 ReplaceAll
            end
        end
    end

    -- 2026-06-14 用户设计：己方区内 拖到 已占格(升级/合成都不成立) → 两单位"换位置"(swap,瞬间),不入背包。
    if #intersected == 1 and Place_IsOwnZoneMove(source, row, col)
        and Unit_SwapCells ~= nil and source.from_handle and source.from_handle ~= 0 then
        if Unit_SwapCells(source.from_handle, intersected[1]) then
            if Feedback_VibrateSuccess ~= nil then Feedback_VibrateSuccess() end
            print(string.format("[place] 己方区换位 swap: %d <-> %d @ (%d,%d)", source.from_handle, intersected[1], row, col))
            return true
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
    if Order_IsInteractionLocked ~= nil and Order_IsInteractionLocked() then return false end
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
        -- R2 审查 C (2026-06-11)：相交卡已入包腾格 → 优先沿路径行走（与空格移动一致，堵寻路旁路）；
        -- 不可达时回退瞬移 Unit_MoveTo（卡已入包，必须保证 source 落位、不留破碎状态）。
        if Unit_WalkTo and Unit_WalkTo(source.from_handle, row, col) then
            if Feedback_VibrateSuccess ~= nil then Feedback_VibrateSuccess() end
            print(string.format("[place] ReplaceAll: 场上单位 %d 行走到 (%d,%d)，%d 张相交卡入包",
                source.from_handle, row, col, #intersected))
            return true
        end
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
    -- 批3 3c (A.1)：仅「从背包部署」(card_inventory/inventory) 触发 on_deploy；unit_field 移动/兜底重 spawn 不触发。
    local from_stash = (source.kind == "card_inventory" or source.kind == "inventory")
    local new_u = Unit_Spawn and Unit_Spawn(source.id, row, col, source.lv or 1, spawn_hp, from_stash) or nil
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

-- ============ 直接放置 ============

function Place_Direct(row, col, source)
    if Order_IsInteractionLocked ~= nil and Order_IsInteractionLocked() then return false end
    -- 卡片血量持久化：spawn_hp = source 当前血量（card_inventory 用 source.hp）
    local spawn_hp = source.hp
    -- unit_field 拖拽：移动（删原 → 新 spawn）
    if source.kind == "unit_field" and source.from_handle and source.from_handle ~= 0 then
        local from_h = source.from_handle
        -- 2026-06-14 用户设计：己方区内移动 = 瞬间换位(Unit_MoveTo);跨区/非己方 = 沿路径走(Unit_WalkTo,块2.2)。
        if Place_IsOwnZoneMove(source, row, col) then
            if Unit_MoveTo and Unit_MoveTo(from_h, row, col) then return true end
            -- 瞬移失败(目标被占等;eval 通常已挡)→ 落到走路兜底
        end
        -- R2 玩家移动（2026-06-11，块2.2）：跨区/非己方空格目标 → 沿路径行走（非瞬移）。
        -- Unit_WalkTo 内部：可达 → 占格先行转移 + GridMover 行走 → true；不可达 → false（eval 已显红，兜底拒绝）。
        if Unit_WalkTo ~= nil then
            return Unit_WalkTo(from_h, row, col)
        end
        -- 寻路模块缺失（热更老包兜底）→ 旧瞬移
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
    -- 批3 3c (A.1)：仅「从背包部署」(card_inventory/inventory) 传 from_stash=true 触发 on_deploy；
    --   unit_field 删原+重 spawn 兜底是「网格内移动」语义 → 不传（不触发指挥战法）。
    local from_stash = (source.kind == "card_inventory" or source.kind == "inventory")
    -- 2026-06-27 玩法重构 P1c：背包新部署超人口上限 → 拒绝（建筑器械 cost=0 恒通过；移动/合成不走此路）。
    if from_stash and Pop_CanDeploy ~= nil and not Pop_CanDeploy(source.id) then
        if Event_Emit ~= nil then Event_Emit("DeployBlocked", "population") end
        if Feedback_RedDenied ~= nil then Feedback_RedDenied() end
        print(string.format("[place] deploy blocked by population npc=%d", source.id or -1))
        return false
    end
    local new_u = Unit_Spawn and Unit_Spawn(source.id, row, col, source.lv or 1, spawn_hp, from_stash) or nil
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
    if Order_IsInteractionLocked ~= nil and Order_IsInteractionLocked() then return false end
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
        -- 2) 异种可合成 → 颜色模型合成：destroy 战场单位 + target_card 改为合成产物
        -- R4 (2026-06-11)：旧 1001 池 + lv_sum∈[2,6] 门控作废（合成只看颜色、与 lv 解耦，块2.5.3）；
        --   门控统一走 Merge_CanSynthesize（建筑器械拒；红+红可合成=同色随机红），与 merge_logic 两处同源。
        local fs_eng_pair = Merge_IsEngineerPair ~= nil and target_card.npc_id ~= nil
            and Merge_IsEngineerPair(u.npc_id, target_card.npc_id)
        if target_card.npc_id ~= nil and (u.npc_id ~= target_card.npc_id or fs_eng_pair)
            and Merge_CanSynthesize ~= nil and Merge_CanSynthesize(u.npc_id, target_card.npc_id)
            and Merge_RollColorModel ~= nil then
            local b_npc_id = target_card.npc_id
            local roll = Merge_RollColorModel(u.npc_id, b_npc_id)
            local output_npc_id = roll and roll.npc_id or nil
            if output_npc_id ~= nil then
                local output_rarity = Merge_GetRarityByNpcId and Merge_GetRarityByNpcId(output_npc_id) or "rNone"
                if Unit_Destroy ~= nil then Unit_Destroy(u.handle) end
                -- 参考 Merge_SynthInStash 产物写法保持一致
                target_card.npc_id = output_npc_id
                target_card.lv = 1
                target_card.kind = "unit"
                target_card.source = "synth"
                target_card.hp = nil  -- 卡片血量持久化：合成产物是全新卡 → 清残血 → 满血
                if Event_Emit ~= nil then
                    Event_Emit("StashChanged")
                    Event_Emit("UnitSynthesized", 0, output_npc_id, output_rarity, 0)
                end
                print(string.format("[place] field→stash synth %d+%d → npc=%d (rarity=%s via=%s) slot=%d",
                    u.npc_id, b_npc_id, output_npc_id, tostring(output_rarity or "?"),
                    tostring(roll.via), target_slot))
                return true
            end
            -- 颜色模型无候选 → 落到下面"直接存包"分支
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
    -- R4 (2026-06-11)：旧 lv_sum∈[2,6] 门控作废（颜色模型与 lv 解耦，块2.5.3）；
    --   工兵对（同 id）也进合成（工兵不可升级，唯一同 id 合成例外）。
    local eng_pair = Merge_IsEngineerPair ~= nil and src_card.npc_id ~= nil
        and Merge_IsEngineerPair(src_card.npc_id, target_card.npc_id)
    if (not same_id or eng_pair) and src_card.npc_id ~= nil and target_card.npc_id ~= nil then
        local ok = Merge_SynthInStash and Merge_SynthInStash(src_idx, target_slot)
        if ok then return true end
        -- 合成失败（门控拒/无候选）fall through 到 swap
    end
    -- 默认互换
    if Stash_SwapByIndex ~= nil then return Stash_SwapByIndex(src_idx, target_slot) end
    return false
end

