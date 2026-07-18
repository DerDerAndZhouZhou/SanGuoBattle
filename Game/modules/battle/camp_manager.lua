-- Game/lua/module/battle/camp_manager.lua
-- Agent D / Step 6-7 — 营地（castle）
--
-- 职责：
--   - 营地 HP（关 1=300 / 关 2=500 / 关 3=800 / 关 4=1000 / 关 5=1200）从 camp.txt 读 (id, level=1)
--   - 升级 cost 150/400/800/1500（economy.camp_upgrade_cost_curve）
--   - aura 影响半径（格数）+ aura_effects（buff list）
--   - 受伤回调 → 调 Battle_OnFailed 检测
--
-- 命名约定：CLAUDE.md §6
--   - Camp_* 全局函数
--   - Camp_State 幂等 table

Camp_State = Camp_State or {
    ready          = false,
    camp_id        = 1,        -- 当前关卡的营地 id（来自 level.camp_id）
    level          = 1,        -- 营地等级 1-3（Phase6-A 上限 5→3 提节奏）
    max_hp         = 300,
    hp             = 300,
    regen          = 0,        -- 每秒回血
    aura_range     = 3,        -- 格数
    aura_effects   = "[]",
    upgrade_cost   = 150,
    description    = "",
    -- 缓存
    cost_curve     = {},       -- {"1":150,"2":400,...} 来自 economy
    regen_timer_id = 0,
}

-- ============ 初始化 ============

-- 关卡进入时调；camp_id 来自 level.txt 的 camp_id 字段
function Camp_Init(camp_id)
    Camp_State.camp_id = camp_id or 1
    Camp_State.level   = 1
    Camp_LoadCostCurve()           -- F1/D-2：缓存 economy 升级费用曲线（单源）
    Camp_Reload_FromConfig()
    Camp_State.hp = Camp_State.max_hp
    Camp_State.ready = true
    -- 启动回血 timer（每 1s 一次）
    if Camp_State.regen_timer_id ~= 0 then
        Timer_Cancel(Camp_State.regen_timer_id)
    end
    Camp_State.regen_timer_id = Timer_Every(1.0, Camp_TickRegen)
    print(string.format("[camp] init camp_id=%d level=%d hp=%d/%d aura=%d",
        Camp_State.camp_id, Camp_State.level, Camp_State.hp, Camp_State.max_hp, Camp_State.aura_range))
    Event_Emit("CampHpChanged", Camp_State.hp, Camp_State.max_hp)
end

-- 重新查 camp.txt 当前 (camp_id, level) 行
function Camp_Reload_FromConfig()
    if CS == nil or CS.HeroDefense == nil or CS.HeroDefense.Config == nil then
        return
    end
    local cfg = CS.HeroDefense.Config.ConfigBridge
    -- camp.txt 主键 (id, level)，ConfigBridge.GetTableInfoMulti 需 Dictionary<string,object>
    -- 用 GetTableInfoList 按 id 取出后 Lua 端按 level 过滤（更兼容）
    local rows = cfg.GetTableInfoList("camp", "id", tostring(Camp_State.camp_id))
    if rows == nil then
        print("[camp] camp.txt id=" .. Camp_State.camp_id .. " no rows")
        return
    end
    local found = nil
    local arr = Row_ListToArray(rows)
    for _, r in ipairs(arr) do
        if Row_GetInt(r, "level", -1) == Camp_State.level then
            found = r
            break
        end
    end
    if found == nil then
        print(string.format("[camp] camp.txt (id=%d,level=%d) no match — 使用默认 hp=300", Camp_State.camp_id, Camp_State.level))
        Camp_State.max_hp = 300
        Camp_State.regen = 0
        Camp_State.aura_range = 3
        Camp_State.upgrade_cost = 150
        return
    end
    Camp_State.max_hp       = Row_GetInt(found, "max_hp", 300)
    Camp_State.regen        = Row_GetInt(found, "regen", 0)
    Camp_State.aura_range   = Row_GetInt(found, "aura_range", 3)
    Camp_State.aura_effects = Row_GetString(found, "aura_effects", "[]")
    Camp_State.upgrade_cost = Row_GetInt(found, "upgrade_cost_gold", 150)
    Camp_State.description  = tostring(found["description"] or found.description or "")
end

-- ============ 回血 tick（1s 一次）============

function Camp_TickRegen()
    if not Camp_State.ready then return end
    if (Camp_State.regen or 0) <= 0 then return end
    -- R1e：回血走基地格（单一血量源）；满血/已亡则跳过
    if GridState_GetBaseHp == nil or GridState_GetBaseMaxHp == nil then return end
    local hp, maxhp = GridState_GetBaseHp("own"), GridState_GetBaseMaxHp("own")
    if hp <= 0 or hp >= maxhp then return end
    if GridState_RefillBase ~= nil then GridState_RefillBase("own", hp + Camp_State.regen) end
end

-- ============ 受伤 ============

-- R1e (2026-06-10)：基地血量已迁到 grid_state 己方基地目标格（单一真相源 Base_State.left）。
-- 本函数保留为受伤反馈门面（怪 reach 末点 / 近战 仍调它），实际扣血+失败分流路由到 GridState_DamageBase('own')。
function Camp_TakeDamage(dmg)
    if BattleV2_IsCoreMode ~= nil and BattleV2_IsCoreMode() then return end
    dmg = math.floor(dmg or 0)
    if dmg <= 0 then return end
    if GridState_IsBaseAlive ~= nil and not GridState_IsBaseAlive("own") then return end
    Event_Emit("CampDamaged", dmg)
    if Feedback_RedDenied ~= nil then Feedback_RedDenied() end
    if GridState_DamageBase ~= nil then GridState_DamageBase("own", dmg) end  -- 内部扣 Base_State + hp<=0→Battle_OnFailed
end

-- 营帐回血（技能 9003 救援令 / 后续治疗类技能用）。封顶 max_hp。
function Camp_Heal(amount)
    amount = math.floor(amount or 0)
    if amount <= 0 then return end
    if GridState_IsBaseAlive ~= nil and not GridState_IsBaseAlive("own") then return end
    -- R1e：回血路由到己方基地格（单一血量源）
    if GridState_RefillBase ~= nil and GridState_GetBaseHp ~= nil then
        GridState_RefillBase("own", GridState_GetBaseHp("own") + amount)
    end
end

-- ============ 升级 ============

-- F1/D-2 (2026-06-01)：营帐升级费用单源 = economy.camp_upgrade_cost_curve（{"1":150,"2":400,"3":800,"4":1500}）。
-- 曲线键 = 升级次序（1→2 用 "1"，4→5 用 "4"）= next_lv-1。Camp_Init 调一次缓存到 Camp_State.cost_curve。
function Camp_LoadCostCurve()
    Camp_State.cost_curve = {}
    if CS == nil or CS.HeroDefense == nil or CS.HeroDefense.Config == nil then return end
    local cfg = CS.HeroDefense.Config.ConfigBridge
    if cfg == nil or cfg.GetTableInfo == nil then return end
    local row = cfg.GetTableInfo("economy", "key", "camp_upgrade_cost_curve")
    if row == nil then return end
    local s = (Row_GetString and Row_GetString(row, "value", "")) or ""
    for k, v in string.gmatch(s, '"(%d+)"%s*:%s*(%d+)') do
        Camp_State.cost_curve[k] = tonumber(v)
    end
end

-- 升到 next_lv 的费用（economy 曲线单源；缺值兜底 150）
function Camp_GetUpgradeCostForLevel(next_lv)
    local key = tostring((next_lv or 2) - 1)
    return (Camp_State.cost_curve and Camp_State.cost_curve[key]) or 150
end

function Camp_GetUpgradeCost()
    return Camp_State.upgrade_cost or 150
end

-- 玩家点 升级 按钮（UI 调）
function Camp_TryUpgrade()
    do return false end  -- 2026-06-27 玩法重构 P1b：主城去等级化，禁止升级（升级体系移到商店）
    if not Camp_State.ready then return false end
    if Camp_State.level >= 3 then return false end   -- Phase6-A 营帐上限 5→3
    local cost = Camp_GetUpgradeCost()
    if not Economy_SpendGold(cost, "camp_upgrade") then return false end
    Camp_State.level = Camp_State.level + 1
    local old_max_hp = Camp_State.max_hp
    Camp_Reload_FromConfig()
    -- 升级后回满血
    Camp_State.hp = Camp_State.max_hp
    Camp_SyncBaseMaxHp(true)  -- R1e：同步基地格 max_hp + 回满
    print(string.format("[camp] upgrade to lv=%d hp=%d/%d aura=%d cost=%d",
        Camp_State.level, Camp_State.hp, Camp_State.max_hp, Camp_State.aura_range, cost))
    Event_Emit("CampUpgraded", Camp_State.level, Camp_State.max_hp)
    Event_Emit("CampHpChanged", Camp_State.hp, Camp_State.max_hp)
    -- 升级特效（Agent E 提供）
    if Feedback_LevelUp ~= nil then
        -- v6 左基地中心：整列(col 1)的纵向中点行
        if Battle_CellToWorldX ~= nil and Battle_CellToWorldY ~= nil then
            local cr = math.floor((((GridState_State and GridState_State.rows) or 8)) / 2)
            if cr < 1 then cr = 1 end
            local wx = Battle_CellToWorldX(cr, 1)
            local wy = Battle_CellToWorldY(cr, 1)
            Feedback_LevelUp(wx, wy)
        end
    end
    return true
end

-- ============ Aura（光环范围影响）============

-- 给定单位 (row, col)，是否在营地光环范围内
-- aura_range=99 表示全场
function Camp_IsInAura(row, col)
    if not Camp_State.ready then return false end
    if Camp_State.aura_range >= 99 then return true end
    -- v6 左基地 = col 1 整列(8 行)。到最近左基地格的 Chebyshev 距离 = 水平距离 (col-1)。
    local base_col = 1
    return col >= base_col and (col - base_col) <= Camp_State.aura_range
end

-- R1e：升级后同步己方基地格 max_hp（配置上限增长）+ 按需回满（base 未就位时跳过）。
function Camp_SyncBaseMaxHp(refill_full)
    if Base_State == nil or (Base_State.left_max_hp or 0) <= 0 then return end
    Base_State.left_max_hp = Camp_State.max_hp
    local newhp = refill_full and Camp_State.max_hp or math.min(Base_State.left_hp or 0, Camp_State.max_hp)
    if GridState_RefillBase ~= nil then GridState_RefillBase("own", newhp) end
end

-- 营地查询接口（给 attack_logic / unit_logic 用）
-- R1e：基地血量真相在 grid_state 己方基地格（Base_State.left）；base 未就位时回退 Camp_State.hp（init 期）
local function _base_ready() return Base_State ~= nil and (Base_State.left_max_hp or 0) > 0 end
function Camp_GetHp()
    if _base_ready() and GridState_GetBaseHp ~= nil then return GridState_GetBaseHp("own") end
    return Camp_State.hp or 0
end
function Camp_GetMaxHp() return Camp_State.max_hp or 1 end  -- 配置上限（= Base_State.left_max_hp 镜像源）
function Camp_GetLevel() return Camp_State.level or 1 end
function Camp_IsAlive()
    if _base_ready() and GridState_IsBaseAlive ~= nil then return GridState_IsBaseAlive("own") end
    return (Camp_State.hp or 0) > 0
end

-- ============ Phase 2 Task 2.6：营帐升级（camp_level.txt 驱动） ============
-- 与 Camp_TryUpgrade（camp.txt 全战场参数升级）并列：
--   - Camp_Upgrade() 读 camp_level.txt 的简化曲线（hp_mul / gacha_boost / reward_boost）
--   - CampDetailController.cs 通过 Camp_GetUpgradeInfo() 读弹窗数据，OnUpgradeClick 调 Camp_Upgrade()
--
-- 返回值约定：Camp_Upgrade() → (ok:bool, new_lv:int, msg:string)
--             Camp_GetUpgradeInfo() → table {is_max, current_lv, next_lv?, cost?, next_hp_mul?, gacha_boost?, reward_boost?}

local function _LookupCampLevelRow(level_id)
    if CS == nil or CS.HeroDefense == nil or CS.HeroDefense.Config == nil then
        return nil
    end
    local cfg = CS.HeroDefense.Config.ConfigBridge
    if cfg == nil or cfg.GetTableInfo == nil then return nil end
    return cfg.GetTableInfo("camp_level", "level_id", tostring(level_id))
end

function Camp_Upgrade()
    do return false, (Camp_State.level or 1), "主城已固定，不可升级" end  -- 2026-06-27 玩法重构 P1b
    local cur = Camp_State.level or 1
    local next_lv = cur + 1
    local row = _LookupCampLevelRow(next_lv)
    if row == nil then return false, cur, "已满级" end
    local cost = Camp_GetUpgradeCostForLevel(next_lv)  -- F1/D-2 单源 economy 曲线（不再读 camp_level.cost_gold）
    if Economy_SpendGold ~= nil then
        if not Economy_SpendGold(cost, "camp_upgrade_v2") then
            return false, cur, "金币不足"
        end
    end
    Camp_State.level = next_lv
    local hp_mul = Row_GetFloat(row, "hp_mul", 1.0)
    -- base_hp 取首次初始化值（兜底取当前 max_hp 反推；camp_manager 现有逻辑会被 Camp_Reload_FromConfig 覆盖，
    -- 但简化升级表是叠加倍率，存 Camp_State._base_hp 缓存以确保稳定）
    Camp_State._base_hp = Camp_State._base_hp or Camp_State.max_hp or 300
    Camp_State.max_hp = math.floor(Camp_State._base_hp * hp_mul)
    Camp_State.hp = math.min(Camp_State.hp or Camp_State.max_hp, Camp_State.max_hp)
    Camp_SyncBaseMaxHp(false)  -- R1e：基地格 max_hp 随升级增长（hp 不回满）
    Event_Emit("CampUpgraded", next_lv, Camp_State.max_hp)
    Event_Emit("CampHpChanged", Camp_State.hp, Camp_State.max_hp)
    return true, next_lv, "升级成功"
end

function Camp_GetUpgradeInfo()
    local cur = Camp_State.level or 1
    local next_lv = cur + 1
    local row = _LookupCampLevelRow(next_lv)
    if row == nil then
        return { is_max = true, current_lv = cur }
    end
    return {
        is_max        = false,
        current_lv    = cur,
        next_lv       = next_lv,
        cost          = Camp_GetUpgradeCostForLevel(next_lv),  -- F1/D-2 单源
        next_hp_mul   = Row_GetFloat(row, "hp_mul", 1.0),
        gacha_boost   = Row_GetInt(row, "gacha_legendary_boost", 0),
        reward_boost  = Row_GetInt(row, "levelup_reward_boost", 0),
    }
end

-- 旧接口保留：Scene2D Cell.zone 已成为己方/敌方区权威来源；该函数仅供无 zone 旧布局 fallback。
function Camp_GetOwnZoneCols()
    local lv = Camp_State.level or 1
    local row = _LookupCampLevelRow(lv)
    if row == nil then return 2 end  -- 兜底默认 2 列（与 GridMap.OwnZoneCols 默认一致）
    return (Row_GetInt and Row_GetInt(row, "own_zone_cols", 2)) or 2
end

