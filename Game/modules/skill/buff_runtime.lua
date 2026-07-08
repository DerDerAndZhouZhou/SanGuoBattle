-- Game/lua/module/skill/buff_runtime.lua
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
-- 命名约定 AGENTS.md §6: 全局函数 + State 表幂等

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
-- @param source_handle long|nil 施加者 handle（批3 C.2：on_deploy 永续光环按此清除；普通技能不传=nil）
-- @return int 新 buff id；duration==0/nil 时返回 0（未挂）；同名归并命中时返回被刷新的旧 id
-- 批3 C.1：duration<0 = 永续（end_time=math.huge，永不到期，由 Buff_ClearByHandle/BySourceHandle 显式清）。

-- 硬控类 effect_type（控期内重复施加免叠，防控制链无限叠）：etStun(5)/etDisarm(6)/etRoot(7)/etSilence(8)
function Buff_IsHardCC(effect_type)
    return effect_type == 5 or effect_type == 6 or effect_type == 7 or effect_type == 8
end

function Buff_Add(handle, effect_type, value, duration, rollback_fn, tick_interval, source, source_handle)
    if handle == nil or handle == 0 then return 0 end
    -- 批3 C.1：允许 duration<0（永续）；仍拒 nil / 0（无意义的 0 时长 buff）
    if duration == nil or duration == 0 then return 0 end

    local now = (Battle_GetGameTime and Battle_GetGameTime()) or 0

    local list = Buff_State.by_handle[handle]
    if list == nil then
        list = {}
        Buff_State.by_handle[handle] = list
    end

    -- 批3 B 规则2：同名归并（仅「临时数值/DOT/HOT buff」）。命中=刷新旧记录、不新增。
    --   排除 etShield(12)：u.shield 是「加算池 + 每次独立 rollback 减 hp」，归并会丢掉新记录的 rollback → 残盾泄漏 → 必须各自并存。
    --   排除 etDamageAmp(14)：多源取和(Buff_GetDamageAmp)，不归并。
    --   排除永续(end_time=huge)：on_deploy 多源光环各自并存（黄盖+刘备攻速光环应叠加），临时 buff 也绝不并入永续记录（否则被吸成永续）。
    --   硬控类(5/6/7/8)：控期内免叠 → 直接复用旧 id 不延时（防控制链）。
    --   其余数值/DOT/HOT 同名：取高 value + 刷新时长 + 重置 _next_tick。
    if duration > 0 and effect_type ~= 12 and effect_type ~= 14 then
        for _, old in ipairs(list) do
            if old.effect_type == effect_type and old.end_time ~= math.huge then
                if Buff_IsHardCC(effect_type) then
                    return old.id   -- 硬控免叠（不延长）
                end
                if (value or 0) > (old.value or 0) then old.value = value or 0 end
                local new_end = now + duration
                if new_end > old.end_time then old.end_time = new_end end
                if (tick_interval or 0) > 0 then
                    old.tick_interval = tick_interval
                    old._next_tick = now + tick_interval
                end
                return old.id   -- 同名刷新，不新增记录
            end
        end
    end

    local id = Buff_State.next_id
    Buff_State.next_id = id + 1

    local rec = {
        id            = id,
        handle        = handle,
        effect_type   = effect_type,
        value         = value or 0,
        end_time      = (duration < 0) and math.huge or (now + duration),
        tick_interval = tick_interval or 0,
        _next_tick    = now + (tick_interval or 0),
        rollback_fn   = rollback_fn,
        source        = source or '?',
        source_handle = source_handle,   -- 批3 C.2
    }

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

-- 批3 C.3：on_deploy 永续光环清除——施加者阵亡/被收回时，清掉它施加给「所有别人」的 buff。
-- 与 Buff_ClearByHandle 互补：后者清「该 handle 身上」的 buff；本函数清「该 handle 施加给别人」的 buff（按 source_handle 匹配）。
-- 聚合读取式 buff（etBuffAtkSpd/etDamageAmp 无 rollback）：table.remove 后下次 Buff_Get* 自然少一条 = 光环立即消失。
function Buff_ClearBySourceHandle(src_handle)
    if src_handle == nil then return end
    for handle, list in pairs(Buff_State.by_handle) do
        local i = 1
        while i <= #list do
            local rec = list[i]
            -- 激活批3：只清「永续光环」(end_time==math.huge) 的 source 匹配记录；
            --   临时 debuff/buff（有限 end_time）应走完自己时长，不随施法者离场提前清。
            if rec.source_handle == src_handle and rec.end_time == math.huge then
                if rec.rollback_fn ~= nil then pcall(rec.rollback_fn) end  -- 永续聚合读取式多无 rollback，有则跑
                table.remove(list, i)
            else
                i = i + 1
            end
        end
        if #list == 0 then Buff_State.by_handle[handle] = nil end
    end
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

-- 批3 B 规则1：etDamageAmp 多源取和后的帽（GameConfig.damage_amp_cap，缺省 0.5 = 最多 ±50% 易伤/减伤）。缓存避免每次伤害结算查表。
function Buff_DamageAmpCap()
    if Buff_State._dmg_amp_cap ~= nil then return Buff_State._dmg_amp_cap end
    local cap = 0.5
    local Bridge = CS and CS.HeroDefense and CS.HeroDefense.Config and CS.HeroDefense.Config.ConfigBridge
    if Bridge ~= nil and Row_GetFloat ~= nil then
        local row = Bridge.GetTableInfo("GameConfig", "key", "damage_amp_cap")
        if row ~= nil then cap = Row_GetFloat(row, "value", 0.5) end
    end
    Buff_State._dmg_amp_cap = cap
    return cap
end

-- P1 (2026-06-01)：单位当前 etDamageAmp(14) 总和。>0 易伤(受伤↑) / <0 减伤(受伤↓)。多个叠加取和。
-- 批3 B 规则1：取和后 clamp ±damage_amp_cap。由 Enemy_TakeDamage / Unit_TakeDamage 在伤害结算时调用。
function Buff_GetDamageAmp(handle)
    local list = Buff_State.by_handle[handle]
    if list == nil then return 0 end
    local sum = 0
    for _, rec in ipairs(list) do
        if rec.effect_type == 14 then sum = sum + (rec.value or 0) end
    end
    local cap = Buff_DamageAmpCap()
    if sum > cap then sum = cap elseif sum < -cap then sum = -cap end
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
    Buff_State._dmg_amp_cap = nil   -- 批3：清缓存，下局/reload 重读 GameConfig
end

-- 启动期由 main.lua 调一次 Buff_Clear 重置状态（防 domain reload 残留）
if Buff_State._initialized ~= true then
    Buff_State._initialized = true
    print('[buff_runtime] loaded')
end

