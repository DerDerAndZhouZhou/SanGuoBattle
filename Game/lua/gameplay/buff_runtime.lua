-- Game/lua/gameplay/buff_runtime.lua
-- P1.5 新建（2026-05-26）— 单位级运行时 Buff 容器
-- 按 Docs/skill-system-architecture.md §6
--
-- 职责:
--   - 接收子技能 handler 调用，记录 buff 到内存
--   - 每帧（battle_manager Tick）跑 Buff_Update(dt)：
--     * tick 型 buff（DOT/HOT）按 tick_interval 周期结算
--     * 到期 buff 调 rollback_fn 还原 + 删除记录
--   - 单位死亡时清空该单位 buff
--   - 业务暂停（BattlePaused=true）→ buff tick 暂停
--
-- 与 buff.tab 关系:
--   buff.tab = 局内奖励 3 选 1（rogue_manager 管理）
--   Buff_State = 单位级运行时 buff（本文件管理）
--   两套独立，不互通
--
-- 命名约定 CLAUDE.md §6: 全局函数 + State 表幂等

Buff_State = Buff_State or {
    by_handle = {},   -- [handle] = list of buff records
    next_id   = 1,
    _paused   = false,
}

-- ============ 记录结构 ============
--   {
--     id            = int (自增 unique)
--     handle        = long (受体单位 handle)
--     effect_type   = int (Enum_SKILL_EFFECT，13 之一)
--     value         = float
--     end_time      = float (Battle_GetGameTime() + duration)
--     tick_interval = float (DOT/HOT 用，0=非 tick 型，结算一次性 effect 不挂记录)
--     _next_tick    = float (下次 tick 触发时间)
--     rollback_fn   = function() ... end (到期回滚)
--     source        = string (诊断用：技能名 / 'rogue_buff_X')
--   }

-- ============ 挂 buff ============

-- 通用挂 buff API（子技能 handler 调用）
-- @param handle      long 受体
-- @param effect_type int Enum_SKILL_EFFECT
-- @param value       float 数值
-- @param duration    float 持续秒（>0 才挂）
-- @param rollback_fn function|nil 到期回滚（可为 nil — 仅 tick 用）
-- @param tick_interval float (>0 表示周期 tick；0 表示纯 duration 类)
-- @param source string 诊断标签
-- @return int 新 buff id；duration<=0 时返回 0（未挂）
function Buff_Add(handle, effect_type, value, duration, rollback_fn, tick_interval, source)
    if handle == nil or handle == 0 then return 0 end
    if duration == nil or duration <= 0 then return 0 end

    local now = (Battle_GetGameTime and Battle_GetGameTime()) or 0
    local id = Buff_State.next_id
    Buff_State.next_id = id + 1

    local rec = {
        id            = id,
        handle        = handle,
        effect_type   = effect_type,
        value         = value or 0,
        end_time      = now + duration,
        tick_interval = tick_interval or 0,
        _next_tick    = now + (tick_interval or 0),
        rollback_fn   = rollback_fn,
        source        = source or '?',
    }

    local list = Buff_State.by_handle[handle]
    if list == nil then
        list = {}
        Buff_State.by_handle[handle] = list
    end
    table.insert(list, rec)
    return id
end

-- ============ 每帧 tick / 到期处理 ============

-- 由 battle_manager 每帧调用
function Buff_Update(dt)
    if Buff_State._paused then return end
    if Battle_GetGameTime == nil then return end
    local now = Battle_GetGameTime()

    for handle, list in pairs(Buff_State.by_handle) do
        local i = 1
        while i <= #list do
            local rec = list[i]
            -- 到期处理（优先于 tick — 避免最后一帧 tick 又被 rollback）
            if rec.end_time <= now then
                if rec.rollback_fn ~= nil then
                    local ok, err = pcall(rec.rollback_fn)
                    if not ok then
                        print(string.format('[buff] rollback err id=%d src=%s err=%s', rec.id, rec.source, tostring(err)))
                    end
                end
                table.remove(list, i)
            else
                -- tick 型 DOT/HOT
                if rec.tick_interval > 0 and rec._next_tick <= now then
                    Buff_OnTick(rec)
                    rec._next_tick = now + rec.tick_interval
                end
                i = i + 1
            end
        end
        if #list == 0 then
            Buff_State.by_handle[handle] = nil
        end
    end
end

-- DOT/HOT 周期回调（默认实现：按 effect_type 调标准接口；可被业务覆盖）
function Buff_OnTick(rec)
    if rec.effect_type == nil then return end
    -- etDamage DOT
    if rec.effect_type == 1 then  -- etDamage
        if Enemy_TakeDamage ~= nil then
            Enemy_TakeDamage(rec.handle, math.floor(rec.value), false)
        end
    elseif rec.effect_type == 2 then  -- etHeal
        if Unit_Heal ~= nil then
            Unit_Heal(rec.handle, math.floor(rec.value))
        end
    end
end

-- ============ 单位死亡 / 移除清理 ============

-- enemy_manager / unit_logic 在单位被销毁时调用
-- 不跑 rollback_fn（单位已不存在）
function Buff_ClearByHandle(handle)
    if handle == nil then return end
    Buff_State.by_handle[handle] = nil
end

-- ============ 查询 ============

function Buff_GetAll(handle)
    return Buff_State.by_handle[handle] or {}
end

-- 是否带某个 effect_type 的 buff（用于硬控判定：stun/silence/disarm/root）
function Buff_Has(handle, effect_type)
    local list = Buff_State.by_handle[handle]
    if list == nil then return false end
    for _, rec in ipairs(list) do
        if rec.effect_type == effect_type then return true end
    end
    return false
end

-- P1 (2026-06-01)：单位当前 etDamageAmp(14) 总和。>0 易伤(受伤↑) / <0 减伤(受伤↓)。多个叠加取和。
-- 由 Enemy_TakeDamage / Unit_TakeDamage 在伤害结算时调用。
function Buff_GetDamageAmp(handle)
    local list = Buff_State.by_handle[handle]
    if list == nil then return 0 end
    local sum = 0
    for _, rec in ipairs(list) do
        if rec.effect_type == 14 then sum = sum + (rec.value or 0) end
    end
    return sum
end

-- F5 (2026-06-01)：单位攻速 buff 乘子。etBuffAtkSpd(9) 累加 +value / etDebuffAtkSpd(11) 累加 -value（value 是分数 0.3=30%）。
-- 返回 (1 + 净和) clamp 下限 0.1。由 attack_logic Attack_Tick 读时聚合算攻击冷却（buff 到期 Buff_Update 删记录后自然回 1.0，无需 rollback）。
function Buff_GetAtkSpdMul(handle)
    local list = Buff_State.by_handle[handle]
    if list == nil then return 1.0 end
    local sum = 0
    for _, rec in ipairs(list) do
        if rec.effect_type == 9 then sum = sum + (rec.value or 0)
        elseif rec.effect_type == 11 then sum = sum - (rec.value or 0) end
    end
    local mul = 1.0 + sum
    if mul < 0.1 then mul = 0.1 end
    if mul > 2.5 then mul = 2.5 end   -- Phase6-F 攻速净和上限阀(+150%)：防多源 etBuffAtkSpd 叠乘失控(吕布无双+刘备全体光环+辅助)
    return mul
end

-- ============ 暂停 / 恢复 ============

function Buff_SetPaused(paused)
    Buff_State._paused = paused == true
end

-- ============ 启动期清空（场景 reload 兜底）============

function Buff_Clear()
    Buff_State.by_handle = {}
    Buff_State.next_id = 1
    Buff_State._paused = false
end

-- 启动期由 main.lua 调一次 Buff_Clear 重置状态（防 domain reload 残留）
if Buff_State._initialized ~= true then
    Buff_State._initialized = true
    print('[buff_runtime] loaded')
end
