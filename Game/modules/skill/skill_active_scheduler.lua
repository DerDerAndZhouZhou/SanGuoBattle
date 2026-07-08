-- Game/lua/module/skill/skill_active_scheduler.lua
-- P1.5 新建（2026-05-26）— active_cd 类技能调度器
-- 按 Docs/skill-system-architecture.md §8
--
-- 职责:
--   - 单位上场（spawn）时扫描其 skill_ids 中 trigger=active_cd 的技能
--   - 为每个 (unit, skill) 创建 cd 计时器
--   - 每帧（battle_manager Tick）扫描计时器，到 cd 触发 Skill_Cast
--   - 单位死亡 / 离场 → 清理该单位所有计时器
--   - 业务暂停 → 计时暂停
--
-- 关系:
--   - 与 skill_card_manager 互补：scheduler 处理"单位主动 cd 释放"；
--     skill_card_manager 处理"玩家手放卡"（目前 castable 数据全 0）
--
-- 命名约定 AGENTS.md §6: 全局函数 + State 表幂等

SkillActive_State = SkillActive_State or {
    -- [unit_handle] = list of timer records
    timers  = {},
    _paused = false,
}

-- timer record:
--   {
--     unit_handle    = long,
--     skill_id       = int,
--     cd             = float (从 trigger_param.cd 读),
--     next_fire_time = float (下次触发时间)
--   }

-- ============ 单位 spawn / die 钩子 ============

-- unit_logic.lua 在 Unit_Spawn 末尾调用
function SkillActive_RegisterUnit(unit_handle, skill_ids)
    if unit_handle == nil or unit_handle == 0 then return end
    if skill_ids == nil then return end

    local now = (Battle_GetGameTime and Battle_GetGameTime()) or 0
    local timers = {}

    for _, sid in ipairs(skill_ids) do
        local row = Skill_GetRow and Skill_GetRow(sid) or nil
        if row ~= nil then
            local trigger = (Row_GetString and Row_GetString(row, 'trigger', '')) or ''
            if trigger == 'active_cd' or trigger == 'active' then  -- 兼容旧 'active'
                local param_raw = (Row_GetString and Row_GetString(row, 'trigger_param', '{}')) or '{}'
                local cd = tonumber(string.match(param_raw, '"cd"%s*:%s*([%d%.]+)')) or 0
                -- v6 兼容：trigger_param 还没填的旧数据回退到 skill.cd（旧字段已删，此处兜底 0）
                if cd <= 0 then
                    -- 兜底：旧 skill.tab 已有 cd 列被删；这里查 effect_json_legacy 的 cd（极少数）
                    -- 实际过渡期：等 P1.4+ 把 trigger_param 完整填充后此 fallback 失效
                    cd = 10
                end
                table.insert(timers, {
                    unit_handle    = unit_handle,
                    skill_id       = sid,
                    cd             = cd,
                    next_fire_time = now + cd,  -- 上场后第一次释放也要等 cd
                })
            end
        end
    end

    if #timers > 0 then
        SkillActive_State.timers[unit_handle] = timers
    end
end

-- enemy_manager / unit_logic 在 unit 死亡 / 撤场调用
function SkillActive_UnregisterUnit(unit_handle)
    if unit_handle == nil then return end
    SkillActive_State.timers[unit_handle] = nil
end

-- ============ 每帧 tick ============

function SkillActive_Update(dt)
    if SkillActive_State._paused then return end
    if Battle_GetGameTime == nil then return end
    local now = Battle_GetGameTime()

    for handle, timers in pairs(SkillActive_State.timers) do
        -- 批2 施法态互斥：施法者正在前摇（cast_state ~= nil）→ 本 tick 整个单位跳过（不抢拍二次起手）
        local unit = (Unit_GetByHandle ~= nil) and Unit_GetByHandle(handle) or nil
        local casting = (unit ~= nil and unit.cast_state ~= nil)
        if not casting then
            for _, t in ipairs(timers) do
                if t.next_fire_time <= now then
                    -- 批2 前置目标检查：按 aim_type 无合法目标 → 本 tick 不起手，CD 保持 0 待机（next_fire_time 不推进）
                    local srow = (Skill_GetRow ~= nil) and Skill_GetRow(t.skill_id) or nil
                    local has_target = true
                    if srow ~= nil and Skill_HasValidTarget ~= nil then
                        has_target = Skill_HasValidTarget(handle, srow)
                    end
                    if has_target then
                        -- 调主入口 Skill_Cast(caster, skill_id, target_hint=nil) → 进五段式起手
                        if Skill_Cast ~= nil then
                            local ok, err = pcall(Skill_Cast, handle, t.skill_id, nil)
                            if not ok then
                                print(string.format('[skill_active] Skill_Cast err unit=%s skill=%s err=%s', tostring(handle), tostring(t.skill_id), tostring(err)))
                            elseif err == true and Metric_OnSkillCast ~= nil then
                                -- v2 批2 metric: cast_count[skill_id]（Skill_Cast 返回 true=实际起手才计数）
                                Metric_OnSkillCast(t.skill_id)
                            end
                        end
                        -- 技能冷却缩减（双源合并）：bond(卧龙凤雏 eSkillCdPct) + synergy(枪线 eSkillCdPct)
                        -- 取和后 clamp ≤0.8，全队主动技 cd × (1 - cd_pct)。（v2 批3 切片3e 枪线接入）
                        local cd = t.cd
                        local cd_pct = 0
                        if Bond_GetBuffs ~= nil then
                            local b = Bond_GetBuffs()
                            if b and b.skill_cd_pct then cd_pct = cd_pct + b.skill_cd_pct end
                        end
                        if Synergy_GetBuffs ~= nil then
                            local s = Synergy_GetBuffs()
                            if s and s.skill_cd_pct then cd_pct = cd_pct + s.skill_cd_pct end
                        end
                        if cd_pct > 0 then cd = cd * (1 - math.min(0.8, cd_pct)) end
                        t.next_fire_time = now + cd
                    end
                    -- has_target=false：不推进 next_fire_time（CD 已到点，停在 ≤now 待机，下 tick 有目标即起手）
                end
            end
        end
    end
end

-- 批2 (2026-06-14) 普攻命中减 CD：attack_logic 命中后 Attack_OnHostHitHook → 本函数。
-- 该单位所有主动技 timer 的 next_fire_time -= skill_haste_per_hit（GameConfig，默认 0.5），clamp ≥ now。
-- 实现「普攻命中加速主动技」节奏感（CD 制 + 普攻减 CD）。
function SkillActive_OnHostHit(handle)
    if handle == nil then return end
    local timers = SkillActive_State.timers[handle]
    if timers == nil then return end
    local now = (Battle_GetGameTime and Battle_GetGameTime()) or 0
    local haste = SkillActive_HastePerHit()
    if haste <= 0 then return end
    for _, t in ipairs(timers) do
        local nt = t.next_fire_time - haste
        if nt < now then nt = now end
        t.next_fire_time = nt
    end
end

-- 普攻命中减 CD 秒数（GameConfig.skill_haste_per_hit，缺省 0.5），缓存避免每次命中查表。
function SkillActive_HastePerHit()
    if SkillActive_State._haste ~= nil then return SkillActive_State._haste end
    local v = 0.5
    local Bridge = CS and CS.HeroDefense and CS.HeroDefense.Config and CS.HeroDefense.Config.ConfigBridge
    if Bridge ~= nil and Row_GetFloat ~= nil then
        local row = Bridge.GetTableInfo("GameConfig", "key", "skill_haste_per_hit")
        if row ~= nil then v = Row_GetFloat(row, "value", 0.5) end
    end
    SkillActive_State._haste = v
    return v
end

-- ============ 暂停 / 清空 ============

function SkillActive_SetPaused(paused)
    SkillActive_State._paused = paused == true
end

function SkillActive_Clear()
    SkillActive_State.timers = {}
    SkillActive_State._paused = false
    SkillActive_State._haste = nil   -- 局间清 GameConfig 缓存（热更/改表后重读）
end

if SkillActive_State._initialized ~= true then
    SkillActive_State._initialized = true
    print('[skill_active_scheduler] loaded')
end

