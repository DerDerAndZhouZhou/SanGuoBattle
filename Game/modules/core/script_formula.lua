-- Game/lua/module/core/script_formula.lua
-- 统一随机池系统 — 脚本公式模块（门控引擎）
--
-- 设计文档：Docs/plans/2026-05-16-unified-pool-system.md 架构师 §2.1 / §3（Round 14 规格修订）
--
-- 职责（全 Lua 业务，AGENTS.md §1.1）：
--   - ScriptFormula_Check(formula_id, p1, p2, p3, ctx) 派发入口 → _G[func_name](p1,p2,p3,ctx)
--   - 15 个 Formula_XXX 公式实现（恒真 / 工兵 / lv 对 / 营地等级 / buff / 章节 / lv 条件 / 工兵合成）
--   - script_formula.txt 的「加载」由 C# ConfigManager 完成；本模块只读表 + 派发 + 判定
--
-- Round 14 修订：
--   - 全 bool 硬门控（删 ret_kind / 软门控 weight_mul）：true 进候选 / false 出局
--   - 公式签名统一 (p1, p2, p3, ctx)：参数从 formula_list 子项 [ID,p1,p2,p3] 取，上下文从 ctx 取
--   - 删旧公式 13(CampLevelWeightMul)；新增 13 NotHasBuff / 14 InputLvCondition / 15 EngineerSynth
--   - 找不到公式 / func 未定义 → 安全降级返回 false
--
-- 命名约定 AGENTS.md §6：全局函数 {Prefix}_{Action}，幂等 {Prefix}_State，禁 local M={}/return M

ScriptFormula_State = ScriptFormula_State or {
    ready         = false,
    formula_cache = {},   -- formula_cache[id] = { func_name=... }
}

-- ============ 内部枚举表：lv 条件（Formula_InputLvCondition 用，AGENTS.md 要求写在 Lua 内）============
-- LV_CONDITION[condition_id] = { {lvA,lvB}, ... }（无序对集合）
-- 1-4：稀有度档位解锁（lv_sum 渐进）；11-16：精确单对
LV_CONDITION = {
    [1]  = { {1,1}, {1,2}, {1,3}, {2,2}, {2,3}, {3,3} },  -- 任意（rRare 基础武将）
    [2]  = { {2,2}, {1,3}, {2,3}, {3,3} },                -- rEpic 解锁 lv_sum>=4
    [3]  = { {2,3}, {3,3} },                              -- rLegend 解锁 lv_sum>=5
    [4]  = { {3,3} },                                     -- rMythic 解锁 双 3 级
    [11] = { {1,1} }, [12] = { {1,2} }, [13] = { {2,2} },
    [14] = { {1,3} }, [15] = { {2,3} }, [16] = { {3,3} }, -- 精确单对
}

-- ============ 初始化 ============

-- 预热 script_formula.txt → formula_cache（懒加载亦可，此处一次性扫表）
function ScriptFormula_Init()
    ScriptFormula_State.formula_cache = {}
    if CS == nil or CS.HeroDefense == nil or CS.HeroDefense.Config == nil then
        print("[formula] ConfigBridge 不可用，公式表未预热（运行时懒查）")
        ScriptFormula_State.ready = true
        return
    end
    local cfg = CS.HeroDefense.Config.ConfigBridge
    local rows = Row_ListToArray(cfg.GetTableList("script_formula"))
    local n = 0
    for _, row in ipairs(rows) do
        local id = Row_GetInt(row, "id", 0)
        if id > 0 then
            ScriptFormula_State.formula_cache[id] = {
                func_name = Row_GetString(row, "func_name", ""),
            }
            n = n + 1
        end
    end
    ScriptFormula_State.ready = true
    print(string.format("[formula] init done, %d formulas cached", n))
end

-- 查 formula meta（缓存未命中时回查 script_formula.txt）
function ScriptFormula_GetMeta(formula_id)
    if formula_id == nil then return nil end
    local cached = ScriptFormula_State.formula_cache[formula_id]
    if cached ~= nil then return cached end
    if CS == nil or CS.HeroDefense == nil or CS.HeroDefense.Config == nil then return nil end
    local cfg = CS.HeroDefense.Config.ConfigBridge
    local row = cfg.GetTableInfo("script_formula", "id", tostring(formula_id))
    if row == nil then return nil end
    local meta = {
        func_name = Row_GetString(row, "func_name", ""),
    }
    ScriptFormula_State.formula_cache[formula_id] = meta
    return meta
end

-- ============ 派发入口 ============

-- formula_id：script_formula.txt 的 id
-- p1/p2/p3：formula_list 子项 [ID,p1,p2,p3] 的整数参数（公式用不到的填 0）
-- ctx：pool.lua 组装的抽池上下文表
-- 返回 bool（true 进候选 / false 出局）
function ScriptFormula_Check(formula_id, p1, p2, p3, ctx)
    local meta = ScriptFormula_GetMeta(formula_id)
    if meta == nil then
        print("[formula] formula id not found: " .. tostring(formula_id))
        return false
    end
    local fn = _G[meta.func_name]
    if type(fn) ~= "function" then
        print("[formula] func not found: " .. tostring(meta.func_name))
        return false
    end
    return fn(p1 or 0, p2 or 0, p3 or 0, ctx or {}) == true
end

-- ============ 15 个公式实现（签名统一 (p1, p2, p3, ctx)）============

-- id 1：恒真兜底
function Formula_AlwaysTrue(p1, p2, p3, ctx)
    return true
end

-- id 2：合成输入含工兵（任一 input is_engineer）
function Formula_HasEngineer(p1, p2, p3, ctx)
    ctx = ctx or {}
    if ctx.has_engineer ~= nil then return ctx.has_engineer == true end
    local inputs = ctx.inputs
    if inputs == nil then return false end
    for _, u in ipairs(inputs) do
        if u.is_engineer == true then return true end
    end
    return false
end

-- id 3：合成输入不含工兵
function Formula_NoEngineer(p1, p2, p3, ctx)
    return not Formula_HasEngineer(p1, p2, p3, ctx)
end

-- id 4：两输入卡 lv 无序匹配 (p1,p2)
function Formula_InputLvPair(p1, p2, p3, ctx)
    ctx = ctx or {}
    local inputs = ctx.inputs
    if inputs == nil or #inputs < 2 then return false end
    if p1 == 0 and p2 == 0 then return false end
    local lv_a = inputs[1].lv or 1
    local lv_b = inputs[2].lv or 1
    return (lv_a == p1 and lv_b == p2) or (lv_a == p2 and lv_b == p1)
end

-- id 5：两输入卡 lv_sum 落在 [p1,p2,p3] 任一（0 跳过）
function Formula_InputLvSumIn(p1, p2, p3, ctx)
    ctx = ctx or {}
    local lv_sum = ctx.lv_sum
    if lv_sum == nil then return false end
    if p1 ~= 0 and lv_sum == p1 then return true end
    if p2 ~= 0 and lv_sum == p2 then return true end
    if p3 ~= 0 and lv_sum == p3 then return true end
    return false
end

-- id 6：两输入卡 npc_id 无序匹配 (p1,p2)
function Formula_InputUnitKindPair(p1, p2, p3, ctx)
    ctx = ctx or {}
    local inputs = ctx.inputs
    if inputs == nil or #inputs < 2 then return false end
    if p1 == 0 and p2 == 0 then return false end
    local in_a = inputs[1].npc_id
    local in_b = inputs[2].npc_id
    return (in_a == p1 and in_b == p2) or (in_a == p2 and in_b == p1)
end

-- id 7：输入含某 npc_id(p1)
function Formula_InputUnitKindHas(p1, p2, p3, ctx)
    ctx = ctx or {}
    local inputs = ctx.inputs
    if inputs == nil then return false end
    if p1 == 0 then return false end
    for _, u in ipairs(inputs) do
        if u.npc_id == p1 then return true end
    end
    return false
end

-- id 8：营地等级 >= p1
function Formula_CampLevelGte(p1, p2, p3, ctx)
    ctx = ctx or {}
    local lv = ctx.camp_level or 0
    return lv >= p1
end

-- id 9：营地等级 == p1
function Formula_CampLevelEq(p1, p2, p3, ctx)
    ctx = ctx or {}
    local lv = ctx.camp_level or 0
    return lv == p1
end

-- id 10：玩家持有指定通关 buff(p1 ∈ ctx.buff_list)
function Formula_HasBuff(p1, p2, p3, ctx)
    ctx = ctx or {}
    local buff_list = ctx.buff_list
    if buff_list == nil then return false end
    if p1 == 0 then return false end
    for _, b in ipairs(buff_list) do
        if b == p1 then return true end
    end
    return false
end

-- id 11：持有 [p1,p2,p3] 中任一 buff（0 跳过）
function Formula_HasAnyBuff(p1, p2, p3, ctx)
    ctx = ctx or {}
    local buff_list = ctx.buff_list
    if buff_list == nil then return false end
    local owned = {}
    for _, b in ipairs(buff_list) do owned[b] = true end
    if p1 ~= 0 and owned[p1] then return true end
    if p2 ~= 0 and owned[p2] then return true end
    if p3 ~= 0 and owned[p3] then return true end
    return false
end

-- id 12：当前章节 == p1
function Formula_ChapterIs(p1, p2, p3, ctx)
    ctx = ctx or {}
    local chapter = ctx.chapter or 0
    return chapter == p1
end

-- id 13：玩家不持有指定 buff(p1)（3006 分支用 — 非 3006 条目挂此公式）
function Formula_NotHasBuff(p1, p2, p3, ctx)
    return not Formula_HasBuff(p1, p2, p3, ctx)
end

-- id 14：两合成卡 lv 无序对 ∈ LV_CONDITION[p1]（p1=condition_id）
function Formula_InputLvCondition(p1, p2, p3, ctx)
    ctx = ctx or {}
    local inputs = ctx.inputs
    if inputs == nil or #inputs < 2 then return false end
    local pairs_set = LV_CONDITION[p1]
    if pairs_set == nil then return false end
    local lv_a = inputs[1].lv or 1
    local lv_b = inputs[2].lv or 1
    for _, pr in ipairs(pairs_set) do
        local c1, c2 = pr[1], pr[2]
        if (lv_a == c1 and lv_b == c2) or (lv_a == c2 and lv_b == c1) then
            return true
        end
    end
    return false
end

-- id 15：工兵合成 — 输入含工兵(is_engineer，R4 取代旧 npc_id=4 硬编码) 且工兵 lv 满足 p1、另一卡 npc_id 匹配 p2
-- p1：0=不限 / 1-3=工兵恰好该等级
-- p2：0=另一卡不限 / 其他=另一卡 npc_id 必须等于该值
-- 注：合成主链已迁颜色模型（merge_logic.Merge_RollColorModel，块2.5.3），本公式仅供存量池条目门控复用。
function Formula_EngineerSynth(p1, p2, p3, ctx)
    ctx = ctx or {}
    local inputs = ctx.inputs
    if inputs == nil or #inputs < 2 then return false end
    -- 定位工兵卡与另一张卡（is_engineer 由 pool.Pool_BuildContext 查 npc.tab 列补全）
    local eng = nil
    local other = nil
    for _, u in ipairs(inputs) do
        if eng == nil and u.is_engineer == true then
            eng = u
        else
            other = u
        end
    end
    if eng == nil then return false end
    -- 工兵 lv 条件
    if p1 ~= 0 and (eng.lv or 1) ~= p1 then return false end
    -- 另一卡 npc_id 条件
    if p2 ~= 0 then
        if other == nil or other.npc_id ~= p2 then return false end
    end
    return true
end

