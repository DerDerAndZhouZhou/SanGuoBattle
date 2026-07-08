-- Game/modules/core/population_manager.lua
-- 2026-06-27 玩法重构 P1c — 人口系统
--
-- 职责：限制沙盘上"武将"的数量/预算。每局一个全局人口上限（GameConfig.population_cap，默认 50）；
--   不同稀有度武将占不同人口（pop_cost.tab 稀有度→值）；**建筑/器械不占人口**。
--   部署入口（背包→网格新部署 / 商店买卡落网格）按 Pop_CanDeploy 拦截（见 place_logic / shop_manager）。
--   人口只计"场上单位"（Unit_GetAllOnField），背包卡不计。
--
-- 命名约定 AGENTS §6：全局 Pop_* + Pop_State 幂等 table；无 require / 不返回 module table。

Pop_State = Pop_State or {
    cap_cache  = nil,   -- GameConfig.population_cap 缓存
    cost_cache = nil,   -- pop_cost.tab 稀有度int→消耗 缓存
}

local function _cfg() return CS and CS.HeroDefense and CS.HeroDefense.Config and CS.HeroDefense.Config.ConfigBridge end

-- 全局人口上限（GameConfig.population_cap，默认 50）
function Pop_GetCap()
    if Pop_State.cap_cache ~= nil then return Pop_State.cap_cache end
    local cap = 50
    local cfg = _cfg()
    if cfg ~= nil then
        local row = cfg.GetTableInfo("GameConfig", "key", "population_cap")
        if row ~= nil then cap = Row_GetInt(row, "value", 50) end
    end
    Pop_State.cap_cache = cap
    return cap
end

-- 稀有度int→人口消耗（pop_cost.tab，缓存）
local function _load_cost()
    if Pop_State.cost_cache ~= nil then return Pop_State.cost_cache end
    local map = {}
    local cfg = _cfg()
    if cfg ~= nil and Row_ListToArray ~= nil and cfg.GetTableList ~= nil then
        local rows = cfg.GetTableList("pop_cost")
        if rows ~= nil then
            for _, r in ipairs(Row_ListToArray(rows)) do
                local rr = Row_GetInt(r, "rarity", -1)
                if rr >= 0 then map[rr] = Row_GetInt(r, "pop_cost", 0) end
            end
        end
    end
    Pop_State.cost_cache = map
    return map
end

-- 某稀有度int 的人口消耗（pop_cost.tab 缺项时兜底）
function Pop_CostByRarity(rarity_int)
    local v = _load_cost()[rarity_int]
    if v ~= nil then return v end
    local fb = { [0] = 2, [2] = 3, [3] = 5, [4] = 8, [5] = 12 }  -- rNone/rRare/rEpic/rLegend/rMythic
    return fb[rarity_int] or 2
end

-- 某 npc 的人口消耗：建筑/器械=0；否则按 npc.rarity 查表
function Pop_GetCost(npc_id)
    if Unit_GetNpcRow == nil then return 0 end
    local row = Unit_GetNpcRow(npc_id)
    if row == nil then return 0 end
    local utype = Row_GetInt(row, "type", 0)
    local UT = UNIT_TYPE or {}
    if utype == (UT.utBuilding or 2) or utype == (UT.utEquipment or 3) then return 0 end
    return Pop_CostByRarity(Row_GetInt(row, "rarity", 0))
end

-- 当前已占人口 = 场上单位人口消耗之和（建筑/器械 cost=0 自动豁免）
function Pop_GetUsed()
    local sum = 0
    if Unit_GetAllOnField == nil then return 0 end
    for _, u in ipairs(Unit_GetAllOnField()) do
        if u ~= nil and u.npc_id ~= nil then
            sum = sum + Pop_GetCost(u.npc_id)
        end
    end
    return sum
end

-- 能否再部署 npc_id（新增到场上）：已占 + 该卡消耗 ≤ 上限。建筑/器械(cost0)恒可。
function Pop_CanDeploy(npc_id)
    local cost = Pop_GetCost(npc_id)
    if cost <= 0 then return true end
    return (Pop_GetUsed() + cost) <= Pop_GetCap()
end

-- HUD 用：返回 used, cap
function Pop_GetUsedCap()
    return Pop_GetUsed(), Pop_GetCap()
end

-- 开局/热重载清缓存（配置可能变）
function Pop_Init()
    Pop_State.cap_cache = nil
    Pop_State.cost_cache = nil
    print(string.format("[pop] init cap=%d", Pop_GetCap()))
end

if Pop_State._loaded ~= true then Pop_State._loaded = true; print("[population_manager] loaded") end

