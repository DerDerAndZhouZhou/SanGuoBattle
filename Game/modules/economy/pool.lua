-- Game/lua/module/economy/pool.lua
-- 统一随机池系统 — 池生成模块
--
-- 设计文档：Docs/plans/2026-05-16-unified-pool-system.md 架构师 §2.2
--
-- 职责（全 Lua 业务，CLAUDE.md §1.1）：
--   - Pool_Generate(pool_id, context) 统一池生成入口
--   - 遍历 random_pool.txt 条目 → formula_list 门控（多公式 AND）→ 加权随机 → 按 GenerateType 产出物
--   - 接入点（merge_logic / stash_manager / levelup）改调本模块
--
-- Round 14 修订：
--   - 门控改读单列 formula_list（json：[[ID,p1,p2,p3],...]）；子项全 true 才进候选，空 {} = 恒真兜底
--   - 删软门控（weight_mul）；weight 静态整数，候选集内归一化加权随机
--
-- 池 ID：1001 合成 / 1002 刷新 / 1003 等级奖励
--
-- Pool_Generate 返回的产物描述表（调用方按 kind 消费）：
--   { kind="unit",        npc_id=N, lv=L }                            -- 武将/兵种/建筑
--   { kind="unlock_card", card_id=..., occupy_id=..., sprite_key=... } -- 解锁格子卡
--   { kind="buff",        buff_id=N }
--   { kind="skill_card",  skill_card_id=N }
--   { kind="gold"/"diamond"/"exp", amount=N }
--   或 nil（空池——理论上不该发生，每池有恒真兜底，调用方仍需降级）
--
-- 命名约定 CLAUDE.md §6：全局函数 {Prefix}_{Action}，幂等 {Prefix}_State，禁 local M={}/return M

Pool_State = Pool_State or {
    ready          = false,
    hero_unit_kind  = 1,        -- uHero 枚举值（npc.txt unit_kind）
    entry_cache     = {},       -- entry_cache[pool_id] = { rows={...} }
    hero_by_rarity  = nil,      -- { [2]={110,...}, [3]={...}, [4]={...}, [5]={...} } 按 npc.txt rarity int 缓存武将 id
    formal_hero_set = nil,      -- npc_card_sprite.tab 中已接入卡面资源的武将集合
    formal_hero_gate_active = false,
}
-- R4 (2026-06-11)：工兵判定改 npc.tab is_engineer 列（删旧 engineer_npc_id=4 硬编码——npc 已无 id=4 行，恒假死值）
function Pool_IsEngineerRow(row)
    return (Row_GetBool and Row_GetBool(row, "is_engineer", false)) == true
end

-- ============ 初始化 ============

function Pool_Init()
    Pool_State.entry_cache = {}
    Pool_State.hero_by_rarity = nil
    Pool_State.formal_hero_set = nil
    Pool_State.formal_hero_gate_active = false
    Pool_State.ready = true
    print("[pool] init done")
end

local function _cfg()
    if CS == nil or CS.HeroDefense == nil or CS.HeroDefense.Config == nil then return nil end
    return CS.HeroDefense.Config.ConfigBridge
end

-- 正式卡面放行表：以 npc_card_sprite.tab 作为游戏功能配置。
-- 表中存在有效卡面键时，所有“随机产武将”的入口只从这些武将里抽，避免产出未接入资源。
function Pool_LoadFormalHeroGate()
    if Pool_State.formal_hero_set ~= nil then return end
    local set = {}
    local active = false
    local cfg = _cfg()
    if cfg ~= nil then
        local ok, rows = pcall(function()
            return Row_ListToArray(cfg.GetTableList("npc_card_sprite"))
        end)
        if ok and rows ~= nil then
            for _, row in ipairs(rows) do
                local npc_id = Row_GetInt(row, "npc_id", 0)
                local card_sprite_key = Row_GetString(row, "card_sprite_key", "")
                if npc_id > 0 and card_sprite_key ~= "" then
                    set[npc_id] = true
                    active = true
                end
            end
        end
    end
    Pool_State.formal_hero_set = set
    Pool_State.formal_hero_gate_active = active
    if active then
        local count = 0
        for _, _ in pairs(set) do count = count + 1 end
        print("[pool] formal hero gate active, count=" .. tostring(count))
    end
end

function Pool_IsHeroProductionEnabled(npc_id)
    Pool_LoadFormalHeroGate()
    if Pool_State.formal_hero_gate_active ~= true then return true end
    return Pool_State.formal_hero_set[npc_id] == true
end

-- ============ 条目缓存 ============

-- 按 pool_id 查 random_pool.txt 条目行（缓存）
function Pool_GetEntries(pool_id)
    local cached = Pool_State.entry_cache[pool_id]
    if cached ~= nil then return cached.rows end
    local cfg = _cfg()
    if cfg == nil then
        Pool_State.entry_cache[pool_id] = { rows = {} }
        return {}
    end
    local rows = Row_ListToArray(cfg.GetTableInfoList("random_pool", "pool_id", tostring(pool_id)))
    Pool_State.entry_cache[pool_id] = { rows = rows }
    return rows
end

-- ============ 武将稀有度索引（gtHeroByRarity 用）============

-- 扫 npc.txt 把 unit_kind==uHero 的武将按 rarity(int) 分组缓存
function Pool_LoadHeroIndex()
    if Pool_State.hero_by_rarity ~= nil then return end
    local by_rarity = {}
    local cfg = _cfg()
    if cfg == nil then
        Pool_State.hero_by_rarity = by_rarity
        return
    end
    local rows = Row_ListToArray(cfg.GetTableList("npc"))
    for _, row in ipairs(rows) do
        local kind = Row_GetInt(row, "unit_kind", -1)
        -- R4：工兵不进按稀有度索引——抽卡走 1004 专属固定权重行（C3 抽率恒定），
        --     混进 rRare 索引会让工兵额外吃到各档 gtHeroByRarity 抽取、破坏恒定语义；
        --     合成产出同理（升阶/取高随机不应抽中工兵）。
        if kind == Pool_State.hero_unit_kind and not Pool_IsEngineerRow(row) then
            local rarity = Row_GetInt(row, "rarity", 0)
            local id = Row_GetInt(row, "id", 0)
            if id > 0 and rarity > 0 and Pool_IsHeroProductionEnabled(id) then
                by_rarity[rarity] = by_rarity[rarity] or {}
                local lst = by_rarity[rarity]
                lst[#lst + 1] = id
            end
        end
    end
    Pool_State.hero_by_rarity = by_rarity
    print(string.format("[pool] hero index loaded (rRare=%d rEpic=%d rLegend=%d rMythic=%d)",
        #(by_rarity[2] or {}), #(by_rarity[3] or {}), #(by_rarity[4] or {}), #(by_rarity[5] or {})))
end

-- 按 rarity(int) 取一个武将 id（等概率），无则 nil
function Pool_PickHeroByRarity(rarity_int)
    Pool_LoadHeroIndex()
    local lst = Pool_State.hero_by_rarity[rarity_int]
    if lst == nil or #lst == 0 then return nil end
    return lst[math.random(1, #lst)]
end

-- ============ 上下文规范化 ============

-- 把输入卡补全 unit_kind / rarity / is_engineer（查 npc.txt）
local function _enrich_input(u)
    local out = {
        npc_id    = u.npc_id,
        lv        = u.lv or 1,
        occupy_id = u.occupy_id,
    }
    out.is_engineer = false
    local cfg = _cfg()
    if cfg ~= nil and out.npc_id ~= nil then
        local row = cfg.GetTableInfo("npc", "id", tostring(out.npc_id))
        if row ~= nil then
            out.unit_kind = Row_GetInt(row, "unit_kind", 0)
            out.rarity    = Row_GetInt(row, "rarity", 0)
            out.is_engineer = Pool_IsEngineerRow(row)   -- R4：is_engineer 列取代 npc_id==4 硬编码
            if out.occupy_id == nil then
                out.occupy_id = Row_GetInt(row, "occupy_id", 1)
            end
        end
    end
    return out
end

-- 组装规范化 ctx（补便利字段 lv_sum / has_engineer）
-- Round 14 修复：camp_level / buff_list / chapter 调用方未显式传时自动从游戏状态取
--   （merge_logic 调 1001 只传 inputs → 否则 Part1 武将的 CampLevelGte 门控全失败）。
function Pool_BuildContext(pool_id, context)
    context = context or {}
    local ctx = {
        pool_id    = pool_id,
        -- 2026-06-27 玩法重构 P1b：进度轴迁到商店等级（主城去等级化）。池门控公式 CampLevelGte/Eq 读 ctx.camp_level，
        --   这里改喂 Shop_GetLevel → 1002/1003 等池随商店等级解锁（不再随营帐）。回退 context/camp/1 保安全。
        camp_level = (Shop_GetLevel and Shop_GetLevel()) or context.camp_level or (Camp_GetLevel and Camp_GetLevel()) or 1,
        buff_list  = context.buff_list or (Rogue_GetActiveBuffIds and Rogue_GetActiveBuffIds()) or {},
        chapter    = context.chapter or (Battle_State and Battle_State.chapter_id) or 1,
    }
    if context.inputs ~= nil then
        local inputs = {}
        for i, u in ipairs(context.inputs) do
            inputs[i] = _enrich_input(u)
        end
        ctx.inputs = inputs
        local lv_sum = 0
        local has_engineer = false
        for _, u in ipairs(inputs) do
            lv_sum = lv_sum + (u.lv or 0)
            if u.is_engineer then has_engineer = true end
        end
        ctx.lv_sum = lv_sum
        ctx.has_engineer = has_engineer
    end
    return ctx
end

-- ============ formula_list 门控求值 ============

-- 对一条目的 formula_list（json 嵌套数组 [[ID,p1,p2,p3],...]）逐子项求值
-- 全部公式返回 true → 进候选；空 {} / nil → 恒真兜底返回 true
function Pool_EvalFormulaList(row, ctx)
    local list = Row_GetTable(row, "formula_list")
    if list == nil or #list == 0 then
        return true  -- 空 = 恒真兜底
    end
    for _, item in ipairs(list) do
        -- item = {公式ID, p1, p2, p3}，公式用不到的参数为 0
        if type(item) == "table" and item[1] ~= nil then
            local fid = item[1]
            local p1  = item[2] or 0
            local p2  = item[3] or 0
            local p3  = item[4] or 0
            if ScriptFormula_Check(fid, p1, p2, p3, ctx) ~= true then
                return false  -- AND：任一公式不通过 → 出局
            end
        end
    end
    return true
end

-- ============ 加权随机 ============

-- candidates: { {row=row, weight=W}, ... } → 选 1 个 row，空集返回 nil
function Pool_WeightedPick(candidates)
    if candidates == nil or #candidates == 0 then return nil end
    local total = 0
    for _, c in ipairs(candidates) do
        total = total + (c.weight or 0)
    end
    if total <= 0 then return nil end
    local roll = math.random() * total
    local acc = 0
    for _, c in ipairs(candidates) do
        acc = acc + (c.weight or 0)
        if roll <= acc then return c end
    end
    return candidates[#candidates]
end

-- ============ 产出物生成 ============

-- 数值型产出取量：gen_amount 有值用之，否则 gen_amount_min~max 区间随机
local function _resolve_amount(row)
    local fixed = Row_GetInt(row, "gen_amount", 0)
    if fixed > 0 then return fixed end
    local lo = Row_GetInt(row, "gen_amount_min", 0)
    local hi = Row_GetInt(row, "gen_amount_max", 0)
    if hi > lo then return math.random(lo, hi) end
    return lo
end

-- 集合随机取一个 id；filter_fn 用于正式美术放行过滤等场景。
local function _pick_from_set(row, filter_fn)
    local set = Row_GetIntArray(row, "gen_id_set")
    if set == nil or #set == 0 then return nil end
    if filter_fn == nil then return set[math.random(1, #set)] end
    local candidates = {}
    for _, id in ipairs(set) do
        if filter_fn(id) then candidates[#candidates + 1] = id end
    end
    if #candidates == 0 then return nil end
    return candidates[math.random(1, #candidates)]
end

-- 按 generate_type + gen_* 列产出实际物
-- 架构师 §2.2：武将/兵种/建筑统一产 kind="unit"（同在 npc.txt 靠 unit_kind 区分）
function Pool_Produce(row, ctx)
    if row == nil then return nil end
    local gtype = Row_GetInt(row, "generate_type", 0)
    local gen_level = Row_GetInt(row, "gen_level", 1)
    local GT = GENERATE_TYPE or {}

    -- gtHeroById / gtSoldier / gtBuilding：先指定 id，无则集合随机 → kind="unit"
    if gtype == GT.gtHeroById or gtype == GT.gtHeroFromSet then
        local npc_id = Row_GetInt(row, "gen_id", 0)
        if npc_id <= 0 then
            npc_id = _pick_from_set(row, Pool_IsHeroProductionEnabled)
        end
        if npc_id ~= nil and npc_id > 0 and not Pool_IsHeroProductionEnabled(npc_id) then return nil end
        if npc_id == nil or npc_id <= 0 then return nil end
        return { kind = "unit", npc_id = npc_id, lv = gen_level }
    end

    if gtype == GT.gtSoldier or gtype == GT.gtBuilding then
        local npc_id = Row_GetInt(row, "gen_id", 0)
        if npc_id <= 0 then
            npc_id = _pick_from_set(row)
        end
        if npc_id == nil or npc_id <= 0 then return nil end
        return { kind = "unit", npc_id = npc_id, lv = gen_level }
    end

    -- gtHeroByRarity：查 npc.txt 取该 rarity 全部武将等概率选 1
    if gtype == GT.gtHeroByRarity then
        local rarity_int = Row_GetInt(row, "gen_rarity", 0)
        local npc_id = Pool_PickHeroByRarity(rarity_int)
        if npc_id == nil then
            print("[pool] gtHeroByRarity: no hero for rarity " .. tostring(rarity_int))
            return nil
        end
        return { kind = "unit", npc_id = npc_id, lv = gen_level }
    end

    -- gtBuff：指定 buff_id 或集合随机
    if gtype == GT.gtBuff then
        local buff_id = Row_GetInt(row, "gen_id", 0)
        if buff_id <= 0 then buff_id = _pick_from_set(row) end
        if buff_id == nil or buff_id <= 0 then return nil end
        return { kind = "buff", buff_id = buff_id }
    end

    -- gtSkillCard
    if gtype == GT.gtSkillCard then
        local skill_card_id = Row_GetInt(row, "gen_id", 0)
        if skill_card_id <= 0 then skill_card_id = _pick_from_set(row) end
        if skill_card_id == nil or skill_card_id <= 0 then return nil end
        return { kind = "skill_card", skill_card_id = skill_card_id }
    end

    -- gtGold / gtDiamond / gtExp：数值型
    if gtype == GT.gtGold then
        return { kind = "gold", amount = _resolve_amount(row) }
    end
    if gtype == GT.gtDiamond then
        return { kind = "diamond", amount = _resolve_amount(row) }
    end
    if gtype == GT.gtExp then
        return { kind = "exp", amount = _resolve_amount(row) }
    end

    print("[pool] unknown generate_type: " .. tostring(gtype))
    return nil
end

-- ============ 统一池生成入口 ============

-- pool_id：1001 合成 / 1002 刷新 / 1003 等级奖励
-- context：抽池上下文表，按池类型填不同字段
--   1001 → { inputs = { {npc_id,lv,occupy_id}, {npc_id,lv,occupy_id} } }
--   1002 → { camp_level = N, buff_list = {id,...} }
--   1003 → { camp_level = N, chapter = N }
-- 返回产物描述表，或 nil（空池）
function Pool_Generate(pool_id, context)
    local rows = Pool_GetEntries(pool_id)
    if rows == nil or #rows == 0 then
        print("[pool] pool " .. tostring(pool_id) .. " 无条目")
        return nil
    end
    local ctx = Pool_BuildContext(pool_id, context)

    local GT = GENERATE_TYPE or {}   -- 与 Pool_Produce 内别名一致

    -- 遍历条目 → formula_list 门控（多公式 AND）→ 候选集
    local candidates = {}
    for _, row in ipairs(rows) do
        local base_w = Row_GetInt(row, "weight", 0)
        local gtype  = Row_GetInt(row, "generate_type", 0)
        -- formula_list 全 true（或空 {}）且 weight>0 → 进候选；weight 静态整数，候选集内归一化加权随机
        if Pool_EvalFormulaList(row, ctx) and base_w > 0 then
            candidates[#candidates + 1] = { row = row, weight = base_w }
        end
    end

    local picked = Pool_WeightedPick(candidates)
    if picked == nil then
        print("[pool] pool " .. tostring(pool_id) .. " 候选集为空（所有条目门控未通过）")
        return nil
    end
    return Pool_Produce(picked.row, ctx)
end

-- ============ 连抽 N（Phase4-D 商店刷新用）============
-- 循环 Pool_Generate n 次（可重复，TFT 商店同款），返回产物数组（过滤 nil）。
function Pool_GenerateN(pool_id, context, n)
    local out = {}
    for _ = 1, (n or 1) do
        local p = Pool_Generate(pool_id, context)
        if p ~= nil then out[#out + 1] = p end
    end
    return out
end

-- ============ Dry-run（v5 §6.4 合成概率公示）============
-- 与 Pool_Generate 同样跑门控 + 候选集，但不调 Pool_Produce / WeightedPick。
-- 返回所有候选条目 + 各自归一化概率，供合成预览 UI / 营帐档位 UI 显示。

-- 返回：{ entries = { {row=row, weight=W, prob=P, generate_type=GT}, ... }, total_weight=N }
function Pool_GenerateDryRun(pool_id, context)
    local rows = Pool_GetEntries(pool_id)
    if rows == nil or #rows == 0 then return { entries = {}, total_weight = 0 } end
    local ctx = Pool_BuildContext(pool_id, context)
    local GT = GENERATE_TYPE or {}

    local candidates = {}
    local total = 0
    for _, row in ipairs(rows) do
        local base_w = Row_GetInt(row, "weight", 0)
        local gtype  = Row_GetInt(row, "generate_type", 0)
        if Pool_EvalFormulaList(row, ctx) and base_w > 0 then
            candidates[#candidates + 1] = { row = row, weight = base_w, generate_type = gtype }
            total = total + base_w
        end
    end
    if total > 0 then
        for _, c in ipairs(candidates) do c.prob = c.weight / total end
    end
    return { entries = candidates, total_weight = total }
end

-- 高级聚合：按梯度 + 产出 kind 分组累加概率，供 UI 一行一行展示
-- 返回：{ by_tier = { ["1"]=0.40, ["2"]=0.30, "3a"=0.10, "3b"=0.05, "4"=0.02 },
--        by_kind = { ["unit_t2"]=0.30, ["building"]=0.20, ["buff"]=0.10, ... },
--        total_weight = N }
function Pool_DryRunByTier(pool_id, context)
    local dry = Pool_GenerateDryRun(pool_id, context)
    local by_tier = {}
    local by_kind = {}
    local GT = GENERATE_TYPE or {}
    -- rarity int → tier_key（与 Unit_GetTier 推导一致）
    local function rarity_to_tier_key(rarity)
        if rarity == 2 then return "2" end
        if rarity == 3 then return "3a" end
        if rarity == 4 then return "3b" end
        if rarity == 5 then return "4" end
        return nil
    end
    for _, c in ipairs(dry.entries) do
        local row = c.row
        local gtype = c.generate_type
        local kind_label = "other"
        if gtype == GT.gtHeroByRarity then
            local rarity = Row_GetInt(row, "gen_rarity", 0)
            local tk = rarity_to_tier_key(rarity)
            if tk ~= nil then by_tier[tk] = (by_tier[tk] or 0) + (c.prob or 0) end
            kind_label = "hero_t" .. (tk or "?")
        elseif gtype == GT.gtSoldier then
            by_tier["1"] = (by_tier["1"] or 0) + (c.prob or 0)
            kind_label = "soldier_t1"
        elseif gtype == GT.gtHeroById or gtype == GT.gtHeroFromSet then
            -- 由具体 id 决定 tier（取一个 npc_id 查 rarity）
            local set = Row_GetIntArray(row, "gen_id_set")
            local sample_id = Row_GetInt(row, "gen_id", 0)
            if (sample_id == nil or sample_id == 0) and set ~= nil and #set > 0 then sample_id = set[1] end
            if sample_id and sample_id > 0 then
                local cfg = _cfg()
                if cfg ~= nil then
                    local npc_row = cfg.GetTableInfo("npc", "id", tostring(sample_id))
                    if npc_row ~= nil then
                        local rarity = Row_GetInt(npc_row, "rarity", 0)
                        local tk = rarity_to_tier_key(rarity)
                        if tk ~= nil then by_tier[tk] = (by_tier[tk] or 0) + (c.prob or 0) end
                        kind_label = "hero_set_t" .. (tk or "?")
                    end
                end
            end
        elseif gtype == GT.gtBuilding then
            kind_label = "building"
        elseif gtype == GT.gtBuff then
            kind_label = "buff"
        elseif gtype == GT.gtSkillCard then
            kind_label = "skill_card"
        elseif gtype == GT.gtGold then
            kind_label = "gold"
        elseif gtype == GT.gtDiamond then
            kind_label = "diamond"
        elseif gtype == GT.gtExp then
            kind_label = "exp"
        end
        by_kind[kind_label] = (by_kind[kind_label] or 0) + (c.prob or 0)
    end
    return { by_tier = by_tier, by_kind = by_kind, total_weight = dry.total_weight }
end

