-- Game/lua/managers/stash_manager.lua
-- Agent F / Phase 1 — 暂存盘 + 暂存背包
--
-- 设计文档原话：
--   - 暂存盘：开战清零（每局独立暂存空间）
--   - 看广告 +2 格扩容（一局上限 3 次）
--   - 与"背包"区分：背包是局内卡池缓存，暂存盘是手中已抓取但还未上场的卡
--
-- Phase 1 数据流：仅保留数据结构 + 看广告扩格 stub；
-- 真正的 UI 渲染由 inventory.lua 同款渲染，业务由 Agent D 后续接入。
--
-- 配合：
--   - 与 inventory_manager.lua（Agent D）分离：背包 = 全卡池，stash = 手持暂存
--   - P1-7（2026-05-18）：看广告入口 = 抽解锁卡（Stash_OnAdUnlockClicked）；
--     裁决 F 删看广告扩格入口（背包 Round 10 后无上限，扩格无意义 → 死代码已删）

-- Round 10 (2026-05-15) — 背包无容量上限，UI 改 5 列 × N 行 + 垂直 scroll。
-- capacity / base_capacity 保留字段以兼容老 UI 上限提示，但语义上不再约束。
-- base_capacity 设为 999（足够大），Stash_IsFull 永远 false，Stash_AddCard 永远成功。
Stash_State = Stash_State or {
    ready = false,
    cards = nil,             -- 暂存盘卡片列表 { {npc_id, lv, source}, ... } 或 { {kind="unlock_card", card_id, occupy_id, sprite_key, source}, ... }
    capacity = 0,            -- 当前容量快照（init/升级刷新；阻塞判定走 Stash_GetCapacity() 实时计算）
    base_capacity = 8,       -- v6：初始容量（economy.inventory_base_capacity 覆盖）
    capacity_per_level = 2,  -- v6：基地每升 1 级 +格数（economy.inventory_capacity_per_camp_level 覆盖）
    -- Phase 2.5 — 看广告抽解锁卡（每回合上限 1）
    ad_unlock_used_this_round = false,
    ad_unlock_per_round_limit = 1,
}

-- ============ 初始化（开战清零） ============

function Stash_Init()
    Stash_State.cards = {}
    -- v6：背包容量配置驱动（economy.inventory_base_capacity + per_camp_level）；随基地等级增长
    local cfg = CS and CS.HeroDefense and CS.HeroDefense.Config and CS.HeroDefense.Config.ConfigBridge
    if cfg ~= nil and Row_GetInt ~= nil then
        local b = cfg.GetTableInfo("economy", "key", "inventory_base_capacity")
        if b ~= nil then Stash_State.base_capacity = Row_GetInt(b, "value", 8) end
        local p = cfg.GetTableInfo("economy", "key", "inventory_capacity_per_camp_level")
        if p ~= nil then Stash_State.capacity_per_level = Row_GetInt(p, "value", 2) end
    end
    Stash_State.capacity = Stash_GetCapacity()
    Stash_State.ad_unlock_used_this_round = false
    Stash_State.ready = true
    -- T195：用玩法模式参数覆盖 refresh 默认值
    if Mode_GetDrawCount ~= nil then Stash_State.refresh_count = Mode_GetDrawCount() end
    if Mode_GetRefreshCost ~= nil then Stash_State.refresh_cost = Mode_GetRefreshCost() end
    if Event_Emit ~= nil then Event_Emit("StashChanged") end
    print(string.format("[stash] init done, capacity=%d(base %d +%d/级) refresh_count=%d",
        Stash_State.capacity, Stash_State.base_capacity, Stash_State.capacity_per_level or 2,
        Stash_State.refresh_count or 5))
end

function Stash_Clear()
    Stash_State.cards = {}
    if Event_Emit ~= nil then Event_Emit("StashChanged") end
end

-- ============ 增删 ============

-- 返回 true 表示成功；Round 10 后无容量上限，仅 ready=false 才失败。
-- 兼容两种签名：
--   1) 旧 (npc_id, lv, source[, hp]) — 普通兵种/武将卡
--   2) Phase 2.5 新 ({kind="unlock_card", card_id=..., occupy_id=..., sprite_key=..., source=...}) — 解锁卡（或任意 table 透传）
-- 卡片血量持久化（2026-05-22）：可选 hp 参数 —— 从战场收回背包的卡传入当前血量；
--   nil = 满血/未受伤（重新上场时按 lv 算满血）。table 签名时 hp 直接写在 table 上。
function Stash_AddCard(npc_id_or_table, lv, source, hp)
    if not Stash_State.ready then return false end
    -- v6：恢复容量上限（背包满 → 拒绝；调用方据 false 处理：商场买卡改落网格 / 拖拽回弹）
    if Stash_GetCount() >= Stash_GetCapacity() then
        print("[stash] full, add rejected (cap=" .. tostring(Stash_GetCapacity()) .. ")")
        return false
    end

    local card
    if type(npc_id_or_table) == "table" then
        -- 直接透传 table（解锁卡 / 技能卡 / 等所有非 npc 卡）
        card = npc_id_or_table
        if card.kind == nil and card.npc_id ~= nil then
            card.kind = "unit"  -- 兜底
        end
        if card.source == nil then card.source = "drop" end
    else
        card = {
            npc_id = tonumber(npc_id_or_table) or 0,
            lv     = tonumber(lv) or 1,
            source = tostring(source or "drop"),
            kind   = "unit",
            hp     = tonumber(hp),  -- 可空：nil = 满血；有值 = 收回时的当前血量
        }
    end
    table.insert(Stash_State.cards, card)
    if Event_Emit ~= nil then Event_Emit("StashChanged") end
    return true
end

-- 卡片血量持久化（2026-05-22）：算某 npc 在某 lv 的满血值。
-- 背包内升级 = 生成全新满血卡 → 用此算新 lv 满血写回卡片。
-- 走 npc.txt base_hp × Unit_GetHpMul（与 Unit_Spawn 满血同一公式）；查不到表返回 nil（= 满血/未受伤语义）。
function Stash_FullHpFor(npc_id, lv)
    if npc_id == nil then return nil end
    lv = lv or 1
    local npc = Unit_GetNpcRow and Unit_GetNpcRow(npc_id) or nil
    if npc == nil then return nil end
    local base_hp = (Row_GetInt and Row_GetInt(npc, "hp", 100)) or 100
    local max_lv  = (Row_GetInt and Row_GetInt(npc, "max_lv", 3)) or 3
    local hp_mul  = Unit_GetHpMul and Unit_GetHpMul(lv, max_lv) or 1.0
    return math.floor(base_hp * hp_mul)
end

function Stash_RemoveAt(index)
    if not Stash_State.cards then return nil end
    if index < 1 or index > #Stash_State.cards then return nil end
    local card = table.remove(Stash_State.cards, index)
    if Event_Emit ~= nil then Event_Emit("StashChanged") end
    return card
end

-- 按 npc_id 移除第一个匹配（合成 / 使用时）
function Stash_RemoveByNpcId(npc_id)
    if not Stash_State.cards then return nil end
    npc_id = tonumber(npc_id) or 0
    for i, card in ipairs(Stash_State.cards) do
        if card.npc_id == npc_id then
            return Stash_RemoveAt(i)
        end
    end
    return nil
end

-- Phase 2.5 — 按 card_id 移除（解锁卡走 card_id 不走 npc_id）
function Stash_RemoveByCardId(card_id)
    if not Stash_State.cards then return nil end
    if card_id == nil then return nil end
    local target = tostring(card_id)
    for i, card in ipairs(Stash_State.cards) do
        if tostring(card.card_id or "") == target then
            return Stash_RemoveAt(i)
        end
    end
    return nil
end

-- ============ 刷新（设计文档：固定 15 金币 → 抽 5 张卡片） ============
-- 抽卡池范围（设计文档）：6 种基础兵种 + 建筑卡片 + 解锁格子卡片
-- MVP Phase 1.3.5：暂时只从 6 种基础兵种抽（建筑卡片 / 解锁格子卡片 → Phase 2 接入）
-- "刷新" 语义：本次 MVP 采取「清空当前 + 抽 5 新」（避免容量爆表）。Phase 2 容量扩到 3×5=15 后改成「追加 5 张」并扣空时溢出
Stash_State.refresh_cost = Stash_State.refresh_cost or 15
Stash_State.refresh_count = Stash_State.refresh_count or 5

-- 统一随机池迁移（2026-05-16）：刷新池迁入 random_pool.txt（pool_id=1002），抽卡走 Pool_Generate(1002)。

-- 抽 1 张刷新卡 → 返回 card table（与 Stash_AddCard 兼容）
-- 统一随机池 1002：上下文含 camp_level（营地等级解锁武将）+ buff_list（buff 特定条目）
function Stash_RollOneRefreshCard()
    if Pool_Generate ~= nil then
        local ctx = {
            camp_level = (Camp_GetLevel and Camp_GetLevel()) or 1,
            buff_list  = (Rogue_GetActiveBuffIds and Rogue_GetActiveBuffIds()) or {},
        }
        local result = Pool_Generate(1002, ctx)
        if result ~= nil then
            -- result 已是 {kind="unit"/"unlock_card",...}，与 Stash_AddCard 兼容；补 source 标签
            if result.source == nil then result.source = "gacha" end
            return result
        end
        -- 空池降级（理论不该发生，1002 有恒真兜底条目）
        print("[stash] Pool_Generate(1002) 返回 nil，降级发兵种卡")
    end
    -- Pool 模块未就位 / 空池兜底
    return { npc_id = math.random(1, 6), lv = 1, source = "gacha", kind = "unit" }
end

function Stash_OnRefreshClicked()
    local cost = Stash_State.refresh_cost or 15
    if Economy_GetGold == nil or Economy_SpendGold == nil then
        print("[stash] refresh failed: economy not initialized")
        return false
    end
    if Economy_GetGold() < cost then
        print(string.format("[stash] refresh failed: gold=%d < cost=%d", Economy_GetGold(), cost))
        if Event_Emit ~= nil then Event_Emit("StashRefreshFailed", "gold") end
        return false
    end
    Economy_SpendGold(cost, "stash_refresh")
    -- MVP：清空当前 + 抽 5 新（避免容量爆表）
    -- 统一随机池 1002：多池抽卡（兵种/武将/建筑/解锁卡）
    Stash_State.cards = {}
    local draw_n = Stash_State.refresh_count or 5
    for i = 1, draw_n do
        local card = Stash_RollOneRefreshCard()
        if card ~= nil then
            table.insert(Stash_State.cards, card)
        end
    end
    if Event_Emit ~= nil then
        Event_Emit("StashChanged")
        Event_Emit("InventoryRefreshed")   -- P1-5 任务进度（refresh_count）
    end
    print(string.format("[stash] refresh ok, spent %dg, drew %d cards", cost, draw_n))
    return true
end

-- ============ P1-7 — 看广告抽解锁卡入口 ============
--
-- 由背包面板「看广告」按钮（InventoryController.Btn_Ad）调。
-- 流程：先播激励视频 → 成功回调 Stash_OnAdRewardFixed2Cell 发 1 张 2 格解锁卡。
-- 频次：Stash_OnAdRewardFixed2Cell 内已有每波 1 次上限（ad_unlock_used_this_round）。
function Stash_OnAdUnlockClicked()
    if not Stash_State.ready then return false end
    if Stash_State.ad_unlock_used_this_round then
        print("[stash] ad unlock already used this round")
        return false
    end
    if Ad_Show ~= nil then
        Ad_Show("ad_unlock_card", Stash_OnAdRewardFixed2Cell)
    else
        -- 桥未就位兜底（编辑器早期）→ 直接发卡
        print("[stash] Ad_Show not injected, simulating unlock card reward")
        Stash_OnAdRewardFixed2Cell()
    end
    return true
end

-- ============ Issue 4 — 背包内互换（A index <-> B index） ============
-- 用于"背包内 A→B 拖拽互换位置"。返回 ok。
-- index 1-based；越界返回 false。
function Stash_SwapByIndex(a_idx, b_idx)
    if not Stash_State.cards then return false end
    if a_idx == b_idx then return true end
    local n = #Stash_State.cards
    if a_idx < 1 or a_idx > n then return false end
    if b_idx < 1 or b_idx > n then return false end
    Stash_State.cards[a_idx], Stash_State.cards[b_idx] = Stash_State.cards[b_idx], Stash_State.cards[a_idx]
    if Event_Emit ~= nil then Event_Emit("StashChanged") end
    return true
end

-- ============ 查询 ============

function Stash_GetCards()
    return Stash_State.cards or {}
end

function Stash_GetCount()
    return Stash_State.cards and #Stash_State.cards or 0
end

-- v5 round 4 (2026-05-15)：场上→背包面板空隙时退到"首空 slot"
-- 返回 1-based 索引；slot 空判定 = nil 或 cards 不到该 index（按容量填补 nil）
-- Round 10：无上限后语义改为"附加到末尾的下一个"，永远返回 #cards+1（不会再返回 -1）
function Stash_FindFirstEmptySlot()
    if Stash_State.cards == nil then return 1 end
    -- 优先填中间空位（旧 swap 路径可能留 nil hole），其次 append
    for i = 1, #Stash_State.cards do
        if Stash_State.cards[i] == nil then return i end
    end
    return #Stash_State.cards + 1
end

function Stash_GetCapacity()
    -- v6：容量 = 初始 + 基地每升 1 级 × per（基地等级即时读，升级后自动增长）
    local base = Stash_State.base_capacity or 8
    local per  = Stash_State.capacity_per_level or 2
    local lv   = (Camp_GetLevel and Camp_GetLevel()) or 1
    return base + math.max(0, lv - 1) * per
end

function Stash_IsFull()
    -- v6：背包恢复容量上限（初始 8，基地升级 +2/级）
    return Stash_GetCount() >= Stash_GetCapacity()
end

-- ============ Phase 2.5 — 看广告抽解锁卡（每回合 1 次上限） ============

-- 由 AdManager Ad_OnReward callback 调（kind == "unlock_card"）
-- 流程：
--   1. 检查每回合上限
--   2. 滚 unlock_card.txt 按 gacha_weight 抽 1 variant
--   3. 加入暂存盘（table 形式：kind="unlock_card"）
function Stash_OnAdReward()
    if not Stash_State.ready then return false end
    if Stash_State.ad_unlock_used_this_round then
        print("[stash] ad unlock already used this round")
        return false
    end
    if Stash_IsFull() then
        print("[stash] full, ad unlock blocked")
        return false
    end
    local variant = Gacha_RollUnlockVariant()
    if variant == nil then
        print("[stash] Gacha_RollUnlockVariant returned nil")
        return false
    end
    local ok = Stash_AddCard({
        kind       = "unlock_card",
        card_id    = variant.card_id,
        occupy_id  = variant.occupy_id,
        sprite_key = variant.sprite_key,
        source     = "ad_reward",
    })
    if ok then
        Stash_State.ad_unlock_used_this_round = true
        print(string.format("[stash] ad reward unlock card %s (occupy=%d)",
            tostring(variant.card_id), variant.occupy_id))
    end
    return ok
end

-- 波次开始时重置 per-round flag（每回合恢复 1 次广告机会）
function Stash_OnWaveStart()
    Stash_State.ad_unlock_used_this_round = false
end

-- Round 6 (2026-05-15) — 看广告固定发 2 格解锁卡（确定型奖励，与 Stash_OnAdReward 不冲突）
--   - 复用 ad_unlock_used_this_round 每回合 1 次上限
--   - 从 unlock_card.txt 过滤 occupy_id ∈ {101, 102}（2 格横/竖）
--   - 在过滤池内随机选 1 个 → Stash_AddCard table 形式
function Stash_OnAdRewardFixed2Cell()
    if not Stash_State.ready then return false end
    if Stash_State.ad_unlock_used_this_round then
        print("[stash] ad unlock already used this round")
        return false
    end
    if Stash_IsFull() then
        print("[stash] full, ad fixed-2cell blocked")
        return false
    end
    if CS == nil or CS.HeroDefense == nil or CS.HeroDefense.Config == nil then
        print("[stash] ConfigBridge not ready")
        return false
    end
    local cfg = CS.HeroDefense.Config.ConfigBridge
    local rows_clr = cfg.GetTableList("unlock_card")
    if rows_clr == nil then
        print("[stash] unlock_card table not found")
        return false
    end
    local candidates = {}
    local n = (rows_clr.Count ~= nil) and rows_clr.Count or 0
    for i = 0, n - 1 do
        local r = rows_clr[i]
        if r ~= nil then
            local occ = (Row_GetInt ~= nil) and Row_GetInt(r, "occupy_id", 0) or 0
            if occ == 101 or occ == 102 then
                candidates[#candidates + 1] = r
            end
        end
    end
    if #candidates == 0 then
        print("[stash] no 2-cell unlock_card variants found (occupy 101/102)")
        return false
    end
    local pick = candidates[math.random(1, #candidates)]
    local card_id    = (Row_GetString ~= nil) and Row_GetString(pick, "card_id", "") or ""
    local occupy_id  = (Row_GetInt ~= nil) and Row_GetInt(pick, "occupy_id", 101) or 101
    local sprite_key = (Row_GetString ~= nil) and Row_GetString(pick, "sprite_key", "") or ""
    local ok = Stash_AddCard({
        kind       = "unlock_card",
        card_id    = card_id,
        occupy_id  = occupy_id,
        sprite_key = sprite_key,
        source     = "ad_fixed_2cell",
    })
    if ok then
        Stash_State.ad_unlock_used_this_round = true
        print(string.format("[stash] ad fixed-2cell reward unlock card %s (occupy=%d)",
            tostring(card_id), occupy_id))
    end
    return ok
end

-- Phase 2.5 — 按 gacha_weight 抽 1 张 unlock_card variant
-- 返回 { card_id, occupy_id, sprite_key, gacha_weight } 或 nil（查不到表/总权重 0）
function Gacha_RollUnlockVariant()
    if CS == nil or CS.HeroDefense == nil or CS.HeroDefense.Config == nil then return nil end
    local cfg = CS.HeroDefense.Config.ConfigBridge
    local rows_clr = cfg.GetTableList("unlock_card")
    if rows_clr == nil then return nil end

    -- xLua C# List<Dictionary> → 遍历需用 .Count + 下标
    local total = 0
    local rows = {}
    local n = (rows_clr.Count ~= nil) and rows_clr.Count or 0
    for i = 0, n - 1 do
        local r = rows_clr[i]
        if r ~= nil then
            local w = (Row_GetInt ~= nil) and Row_GetInt(r, "gacha_weight", 0) or 0
            if w > 0 then
                rows[#rows + 1] = { row = r, weight = w }
                total = total + w
            end
        end
    end
    if total <= 0 or #rows == 0 then return nil end

    local pick = math.random(1, total)
    local acc = 0
    for _, item in ipairs(rows) do
        acc = acc + item.weight
        if pick <= acc then
            local r = item.row
            local card_id    = (Row_GetString ~= nil) and Row_GetString(r, "card_id", "") or ""
            local occupy_id  = (Row_GetInt ~= nil) and Row_GetInt(r, "occupy_id", 100) or 100
            local sprite_key = (Row_GetString ~= nil) and Row_GetString(r, "sprite_key", "") or ""
            return {
                card_id      = card_id,
                occupy_id    = occupy_id,
                sprite_key   = sprite_key,
                gacha_weight = item.weight,
            }
        end
    end
    return nil
end
