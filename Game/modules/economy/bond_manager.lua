-- Game/lua/module/economy/bond_manager.lua
-- Task 2.8 — 关联技能（羁绊）MVP
--
-- 数据：Game/config/bond.tab（新 schema：bond_id / name / require_npc_ids / effect_type / effect_value / scope / description）
--   - effect_type ∈ { eAtkPct=1, eHpPct=2, eSkillCdPct=3 }（int 由 Enum_BOND_EFFECT 自动转）
--   - scope ∈ { eInBattle=1, ePermanent=2 }
--
-- 5 条羁绊（全 eInBattle；注释与 bond.tab 实表同步 — Phase6 校正旧 stale 注释）：
--   1. 桃园结义 (103,100,101) → eAtkPct 0.10
--   2. 五虎上将 (100,101,102,104,105) → eHpPct 0.20
--   3. 卧龙凤雏 (130,123) → eSkillCdPct 0.15
--   4. 东吴四英 (106,140,126,127) → eAtkPct 0.12
--   5. 魏武霸业 (132,107,108) → eAtkPct 0.10
--
-- 触发：unit_logic.lua Unit_Spawn / Unit_Destroy 末尾调 Bond_CheckActivate
-- 消费：attack_logic.lua 取 Bond_GetBuffs().atk_pct 乘进伤害（其他系统按需自取）
--
-- CLAUDE.md §6：全局 Bond_* 函数 / 状态用 Bond_State = Bond_State or {...} 幂等 table
-- Task 2.2 loop 3 经验：走 CS.HeroDefense.Config.ConfigBridge（非裸 global ConfigBridge），List 用 0-based 索引

Bond_State = Bond_State or {
    ready        = false,
    bond_defs    = nil,   -- 缓存：bond.tab 全表（lua array of def）
    active_bonds = {},    -- bond_id → true
    -- 汇总 buff（attack_logic / skill_manager 直接读）
    buffs = {
        atk_pct      = 0.0,
        hp_pct       = 0.0,
        skill_cd_pct = 0.0,
    },
}

-- BOND_EFFECT enum 值（Enum.tab 注入后 _G.BOND_EFFECT.eAtkPct=1 等；这里也保留本地常量作 fallback）
local BOND_EFFECT_ATK_PCT      = 1
local BOND_EFFECT_HP_PCT       = 2
local BOND_EFFECT_SKILL_CD_PCT = 3
local BOND_SCOPE_IN_BATTLE     = 1
local BOND_SCOPE_PERMANENT     = 2

-- ============ 初始化 ============

function Bond_Init()
    Bond_State.bond_defs = {}
    Bond_State.active_bonds = {}
    Bond_State.buffs = { atk_pct = 0.0, hp_pct = 0.0, skill_cd_pct = 0.0 }

    -- 走 CS.HeroDefense.Config.ConfigBridge（Task 2.2 loop 3 经验，不裸调 global ConfigBridge）
    local Bridge = CS and CS.HeroDefense and CS.HeroDefense.Config and CS.HeroDefense.Config.ConfigBridge
    if Bridge == nil then
        print("[bond] init skip: ConfigBridge 不可达")
        Bond_State.ready = true
        return
    end
    local rows = Bridge.GetTableList("bond")
    if rows == nil then
        print("[bond] init skip: bond 表为空 / 未加载")
        Bond_State.ready = true
        return
    end

    -- C# List<Dictionary>：用 .Count + 0-based 索引
    local count = rows.Count
    for i = 0, count - 1 do
        local row = rows[i]
        local bond_id = Row_GetInt(row, "bond_id", 0)
        if bond_id > 0 then
            local def = {
                bond_id      = bond_id,
                name         = Row_GetString(row, "name", ""),
                require_ids  = Row_GetIntArray(row, "require_npc_ids"),
                effect_type  = Row_GetInt(row, "effect_type", 0),
                effect_value = Row_GetFloat(row, "effect_value", 0.0),
                scope        = Row_GetInt(row, "scope", BOND_SCOPE_IN_BATTLE),
                description  = Row_GetString(row, "description", ""),
            }
            table.insert(Bond_State.bond_defs, def)
        end
    end

    Bond_State.ready = true
    print(string.format("[bond] init done, bonds_loaded=%d", #Bond_State.bond_defs))
end

-- ============ 触发：扫描场上单位 → 激活/失活 ============

-- 由 Unit_Spawn / Unit_Destroy 末尾调用（事件驱动，不每帧）
function Bond_CheckActivate()
    if not Bond_State.ready then return end
    if not Bond_State.bond_defs or #Bond_State.bond_defs == 0 then return end

    -- 拿场上 npc_id 集合
    local on_field = Bond_GetOnFieldNpcIdSet()

    local changed = false
    for _, def in ipairs(Bond_State.bond_defs) do
        -- 仅 eInBattle 走对局触发；ePermanent 不归本扫描（由主菜单/存档系统驱动，Task 2.8 暂无）
        if def.scope == BOND_SCOPE_IN_BATTLE then
            local all_present = Bond_AllPresent(def.require_ids, on_field)
            local was_active = Bond_State.active_bonds[def.bond_id] == true
            if all_present and not was_active then
                Bond_State.active_bonds[def.bond_id] = true
                changed = true
                print(string.format("[bond] ACTIVATE %d %s effect=%d value=%.2f",
                    def.bond_id, def.name, def.effect_type, def.effect_value))
                if Event_Emit ~= nil then Event_Emit("BondActivated", def.bond_id, def.name) end
            elseif (not all_present) and was_active then
                Bond_State.active_bonds[def.bond_id] = nil
                changed = true
                print(string.format("[bond] DEACTIVATE %d %s", def.bond_id, def.name))
                if Event_Emit ~= nil then Event_Emit("BondDeactivated", def.bond_id, def.name) end
            end
        end
    end

    if changed then
        Bond_RecalcBuffs()
    end
end

-- 场上 { [npc_id]=true } 集合
function Bond_GetOnFieldNpcIdSet()
    local set = {}
    if Unit_GetAllOnField ~= nil then
        local list = Unit_GetAllOnField()
        if list then
            for _, u in ipairs(list) do
                if u and u.npc_id then set[tonumber(u.npc_id)] = true end
            end
        end
    end
    return set
end

function Bond_AllPresent(required, set)
    if required == nil or #required == 0 then return false end
    for _, id in ipairs(required) do
        if not set[tonumber(id)] then return false end
    end
    return true
end

-- 重新汇总当前激活羁绊的 buff（叠加加法 — atk_pct 0.10 + 0.20 = 0.30）
function Bond_RecalcBuffs()
    local atk, hp, cd = 0.0, 0.0, 0.0
    if Bond_State.bond_defs then
        for _, def in ipairs(Bond_State.bond_defs) do
            if Bond_State.active_bonds[def.bond_id] then
                if     def.effect_type == BOND_EFFECT_ATK_PCT      then atk = atk + def.effect_value
                elseif def.effect_type == BOND_EFFECT_HP_PCT       then hp  = hp  + def.effect_value
                elseif def.effect_type == BOND_EFFECT_SKILL_CD_PCT then cd  = cd  + def.effect_value
                end
            end
        end
    end
    Bond_State.buffs.atk_pct      = atk
    Bond_State.buffs.hp_pct       = hp
    Bond_State.buffs.skill_cd_pct = cd
end

-- ============ 查询接口（其他系统消费）============

-- 取汇总 buff（attack_logic 调用，atk_pct 乘进伤害）
function Bond_GetBuffs()
    return Bond_State.buffs
end

function Bond_IsActive(bond_id)
    return Bond_State.active_bonds[bond_id] == true
end

function Bond_GetActiveList()
    local out = {}
    for bid, _ in pairs(Bond_State.active_bonds) do
        for _, def in ipairs(Bond_State.bond_defs or {}) do
            if def.bond_id == bid then
                table.insert(out, def)
                break
            end
        end
    end
    return out
end

-- ============ 重置（场景退出时调用）============

function Bond_ResetAll()
    Bond_State.active_bonds = {}
    Bond_State.buffs = { atk_pct = 0.0, hp_pct = 0.0, skill_cd_pct = 0.0 }
end

