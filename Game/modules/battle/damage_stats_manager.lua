-- Game/lua/module/battle/damage_stats_manager.lua
-- Phase 2.10 — 单位伤害累计统计
--
-- 职责：
--   - 维护 by_unit dict：attacker_handle → {npc_id, lv, total_damage}
--   - 提供 DamageStats_OnDamage(attacker_handle, npc_id, lv, dmg) 累加接口（由 attack_logic.lua 调）
--   - 提供 DamageStats_GetSortedList() 返回伤害降序 list（C# DamageStatsController 拉取）
--   - 提供 DamageStats_GetDPS(handle) 当前 DPS
--   - DamageStats_Init() 在每波开始时清零（由 Wave_Start 调）
--
-- 命名约定（CLAUDE.md §6）：
--   - DamageStats_* 全局函数
--   - DamageStats_State 幂等

DamageStats_State = DamageStats_State or {
    by_unit = {},          -- {attacker_handle = {npc_id, lv, total_damage}}
    wave_start_ts = 0,
}

-- ============ 初始化（每波 Wave_Start 时清零）============

function DamageStats_Init()
    DamageStats_State.by_unit = {}
    -- 兼容多种 game-time 接口：优先 Battle_GetGameTime（enemy_manager 已用），其次 Battle_GetTime，否则 0
    if Battle_GetGameTime ~= nil then
        DamageStats_State.wave_start_ts = Battle_GetGameTime()
    elseif Battle_GetTime ~= nil then
        DamageStats_State.wave_start_ts = Battle_GetTime()
    else
        DamageStats_State.wave_start_ts = 0
    end
    print("[damage_stats] init (cleared)")
end

-- ============ 累加 ============

-- 由 attack_logic.lua 在伤害结算后 hook 调用
-- attacker_handle: long（C# UnitView.Handle）
-- attacker_npc_id: int
-- attacker_lv:     int
-- dmg:             int（已 floor 后的实伤）
-- is_skill:        bool（v2 批2 metric）—— true=技能伤害，false/nil=普攻伤害；
--                  按 card_id 累 skill/total → skill_dmg_share[card_id] 选率健康带校验
function DamageStats_OnDamage(attacker_handle, attacker_npc_id, attacker_lv, dmg, is_skill)
    if attacker_handle == nil or attacker_handle == 0 then return end
    if dmg == nil or dmg <= 0 then return end
    local rec = DamageStats_State.by_unit[attacker_handle]
    if rec == nil then
        rec = {
            npc_id = attacker_npc_id or 0,
            lv = attacker_lv or 1,
            total_damage = 0,
        }
        DamageStats_State.by_unit[attacker_handle] = rec
    end
    -- 等级若后续升级（unit_lv 改变），保持最新
    if attacker_lv ~= nil and attacker_lv > (rec.lv or 0) then
        rec.lv = attacker_lv
    end
    local d = math.floor(dmg)
    rec.total_damage = (rec.total_damage or 0) + d

    -- v2 批2 metric: skill_dmg_share[card_id] —— 按 card(npc_id) 累技能/总伤害额，落 metric_collector
    if Metric_OnDamageDealt ~= nil and attacker_npc_id ~= nil and attacker_npc_id ~= 0 then
        Metric_OnDamageDealt(attacker_npc_id, d, is_skill == true)
    end
end

-- ============ 查询 ============

-- 返回伤害降序 list：{ {handle, npc_id, lv, total_damage, dps}, ... }
-- C# DamageStatsController 每 0.5s poll 一次
function DamageStats_GetSortedList()
    local list = {}
    local now
    if Battle_GetGameTime ~= nil then
        now = Battle_GetGameTime()
    elseif Battle_GetTime ~= nil then
        now = Battle_GetTime()
    else
        now = 0
    end
    local elapsed = math.max(1, now - (DamageStats_State.wave_start_ts or 0))

    for h, r in pairs(DamageStats_State.by_unit) do
        local dps = (r.total_damage or 0) / elapsed
        table.insert(list, {
            handle = h,
            npc_id = r.npc_id or 0,
            lv = r.lv or 1,
            total_damage = r.total_damage or 0,
            dps = dps,
        })
    end
    table.sort(list, function(a, b) return a.total_damage > b.total_damage end)
    return list
end

-- 单个单位的 DPS（备用查询）
function DamageStats_GetDPS(unit_handle)
    local rec = DamageStats_State.by_unit[unit_handle]
    if rec == nil then return 0 end
    local now
    if Battle_GetGameTime ~= nil then
        now = Battle_GetGameTime()
    elseif Battle_GetTime ~= nil then
        now = Battle_GetTime()
    else
        now = 0
    end
    local elapsed = math.max(1, now - (DamageStats_State.wave_start_ts or 0))
    return (rec.total_damage or 0) / elapsed
end

-- 总计 stats（调试用）
function DamageStats_GetTotalRows()
    local cnt = 0
    for _ in pairs(DamageStats_State.by_unit) do cnt = cnt + 1 end
    return cnt
end

print("[damage_stats_manager] loaded")

