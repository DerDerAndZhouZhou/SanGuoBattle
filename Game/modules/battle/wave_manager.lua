-- Game/lua/module/battle/wave_manager.lua
-- Agent D / Step 6-8 — 波次调度 + 大军压境横幅 + 段落 Boss 节奏
--
-- v3 关 1 波次结构（design.md §1.6 + Agent B wave.txt 已填）：
--   wave 1 普通 — 20s 备战 - "大军压境"红横幅 - sfx 11
--   wave 2 普通 — 20s 备战 - 红
--   wave 3 精英 — 30s 备战 - "敌将出阵"黄横幅 - sfx 12
--   wave 4 加速 - 20s 备战 - 红
--   wave 5 段末 Boss — 30s 备战 - "X 将军引兵杀至"暗红 - sfx 13 + 屏震
--
-- 横幅触发流程（design.md §3.4）：
--   wtElite / wtSegmentBoss / wtFinalBoss：
--     1. 触发 UIBattle_ShowBanner(text, color)
--     2. 播 sfx (pre_wave_sfx_id)
--     3. 若 pre_wave_camera_shake → Feedback_ScreenShakeGlobal
--     4. 2s 后开始备战倒计时
--   wtNormal：直接进入备战倒计时
--
-- 命名约定：CLAUDE.md §6
--   Wave_* 全局 / Wave_State 幂等

Wave_State = Wave_State or {
    ready          = false,
    current_wave   = 0,
    total_waves    = 5,
    -- 当前波次配置（cache wave.txt row）
    current_wave_row = nil,
    -- 倒计时
    prep_remaining = 0,
    prep_timer_id  = 0,
    -- spawn 调度（用 Timer 队列）
    spawn_timer_ids= {},
    -- 清怪检测 timer（Wave_CheckClear 链；Wave_ResetAll 须能取消，否则复活后残留误推进波次）
    clear_timer_id = 0,
    -- 当前波次的 spawn 计数（用于"全部 spawn 完毕"检测）
    spawn_total    = 0,
    spawn_done     = 0,
    -- 批3 经济：无伤波次奖励
    own_base_hit_this_wave = false,  -- 本波己方基地是否掉血（每波起始清；GridState_DamageBase("own") emit OwnBaseDamaged 置位）
    nodmg_streak           = 0,      -- 连续无伤波数（每关起始/重置清；掉血断连）
    _gc_cache              = nil,    -- GameConfig 缓存（局间 Wave_ResetAll 清）
}

-- ============ 初始化 ============

function Wave_Init()
    -- 先 ResetAll：取消可能残留的旧波 timer（战中重入 Battle_LoadLevel 时 Lua timer 跨场景存活）
    Wave_ResetAll()
    Wave_State.total_waves  = 5
    Wave_State.prep_remaining = 0
    Wave_State.ready = true
    -- 批3 无伤奖励：订阅己方基地掉血事件（grid_state.GridState_DamageBase("own") emit），置本波掉血标志。
    -- 防重复订阅：用幂等 flag（Wave_Init 战中可能重入）。
    if Event_On ~= nil and Wave_State._own_dmg_subscribed ~= true then
        Wave_State._own_dmg_subscribed = true
        Event_On("OwnBaseDamaged", function()
            Wave_State.own_base_hit_this_wave = true
        end)
    end
    print("[wave] init done")
end

-- ============ 配置访问 ============

function Wave_RowGet(r, k, dv)
    local v = Row_GetRaw(r, k)
    if v == nil then return dv end
    return v
end
function Wave_RowGetInt(r, k, dv)
    local v = Wave_RowGet(r, k, nil)
    if v == nil then return dv end
    return math.floor(tonumber(tostring(v)) or dv)
end
function Wave_RowGetFloat(r, k, dv)
    local v = Wave_RowGet(r, k, nil)
    if v == nil then return dv end
    return tonumber(tostring(v)) or dv
end
function Wave_RowGetString(r, k, dv)
    local v = Wave_RowGet(r, k, nil)
    if v == nil then return dv end
    return tostring(v)
end
function Wave_RowGetBool(r, k, dv)
    local v = Wave_RowGet(r, k, nil)
    if v == nil then return dv end
    local s = tostring(v):lower()
    if s == "true" or s == "1" then return true end
    if s == "false" or s == "0" then return false end
    return dv
end

-- 批3 经济：GameConfig 缓存读（模式同 attack_logic.Attack_GameConfigFloat:45）。
-- int 也用 GetFloat 读再 floor。缓存挂 Wave_State._gc_cache，局间 Wave_ResetAll 清。
function Wave_GameConfigInt(key, default_val)
    Wave_State._gc_cache = Wave_State._gc_cache or {}
    local c = Wave_State._gc_cache[key]
    if c ~= nil then return c end
    local v = default_val
    local Bridge = CS and CS.HeroDefense and CS.HeroDefense.Config and CS.HeroDefense.Config.ConfigBridge
    if Bridge ~= nil and Row_GetFloat ~= nil then
        local row = Bridge.GetTableInfo("GameConfig", "key", key)
        if row ~= nil then v = math.floor(Row_GetFloat(row, "value", default_val)) end
    end
    Wave_State._gc_cache[key] = v
    return v
end

-- 批3 无伤波次奖励：解析 nodmg_wave_bonus json（{"1":3,"2":4,"3":5}），
-- streak 截到表内最大键（streak >= 3 → 用 "3" 的值）。项目无 JSON 库，用 gmatch（模式同 economy_manager:85）。
function Wave_NoDmgBonus(streak)
    if streak == nil or streak <= 0 then return 0 end
    Wave_State._gc_cache = Wave_State._gc_cache or {}
    local tbl = Wave_State._gc_cache["__nodmg_bonus_tbl"]
    if tbl == nil then
        tbl = {}
        local raw = nil
        local Bridge = CS and CS.HeroDefense and CS.HeroDefense.Config and CS.HeroDefense.Config.ConfigBridge
        if Bridge ~= nil and Row_GetString ~= nil then
            local row = Bridge.GetTableInfo("GameConfig", "key", "nodmg_wave_bonus")
            if row ~= nil then raw = Row_GetString(row, "value", "{}") end
        end
        if raw ~= nil then
            for k, vv in string.gmatch(raw, '"([^"]+)"%s*:%s*([%-%d%.]+)') do
                local kn = tonumber(k)
                if kn ~= nil then tbl[kn] = tonumber(vv) or 0 end
            end
        end
        Wave_State._gc_cache["__nodmg_bonus_tbl"] = tbl
    end
    -- 求表内最大键，streak 截到它
    local max_key = 0
    for kn, _ in pairs(tbl) do if kn > max_key then max_key = kn end end
    if max_key == 0 then return 0 end
    local idx = streak
    if idx > max_key then idx = max_key end
    return tbl[idx] or 0
end

function Wave_IListToArray(ilist)
    local result = {}
    if ilist == nil then return result end
    if ilist.Count ~= nil then
        for i = 0, ilist.Count - 1 do result[#result+1] = ilist[i] end
    else
        for _, v in ipairs(ilist) do result[#result+1] = v end
    end
    return result
end

-- 获取 wave.txt 中 (level_id, wave_index) 行
function Wave_GetRow(level_id, wave_index)
    if CS == nil or CS.HeroDefense == nil or CS.HeroDefense.Config == nil then return nil end
    local cfg = CS.HeroDefense.Config.ConfigBridge
    local ilist = cfg.GetTableInfoList("wave", "level_id", tostring(level_id))
    local arr = Wave_IListToArray(ilist)
    for _, r in ipairs(arr) do
        if Wave_RowGetInt(r, "wave_index", -1) == wave_index then return r end
    end
    return nil
end

-- ============ 启动整关波次 ============

function Wave_StartLevel(level_id)
    Wave_State.current_wave = 0
    -- 批3 无伤奖励：每关起始清连续无伤计数（每关重置口径）
    Wave_State.nodmg_streak = 0
    -- 查 level.txt wave_count
    if CS ~= nil and CS.HeroDefense ~= nil then
        local cfg = CS.HeroDefense.Config.ConfigBridge
        local lvl = cfg.GetTableInfo("level", "id", tostring(level_id))
        if lvl then
            Wave_State.total_waves = Wave_RowGetInt(lvl, "wave_count", 5)
        end
    end
    print(string.format("[wave] level=%d total_waves=%d", level_id, Wave_State.total_waves))
    Wave_Start(1)
end

-- ============ 启动单波 ============

function Wave_Start(wave_index)
    Wave_State.current_wave = wave_index
    -- 批3 无伤奖励：每波起始清掉血标志（本波重新计无伤）
    Wave_State.own_base_hit_this_wave = false
    if Battle_State == nil then return end
    local level_id = Battle_State.level_id or 1001

    -- Phase 2.10 每波开始 → 重置伤害统计（wave_start_ts 同步刷新）
    if DamageStats_Init ~= nil then DamageStats_Init() end

    -- Task 2.7 技能卡：仅首波清零（持卡跨波保留，避免玩家攒卡白丢）
    if wave_index == 1 and SkillCard_Init ~= nil then SkillCard_Init() end

    -- Task 2.5 解锁卡：每波重置"看广告抽 1 张"上限
    if Stash_OnWaveStart ~= nil then Stash_OnWaveStart() end

    local wave_row = Wave_GetRow(level_id, wave_index)
    Wave_State.current_wave_row = wave_row
    if wave_row == nil then
        print(string.format("[wave] level=%d wave=%d no config row", level_id, wave_index))
        return
    end

    local wave_type = Wave_RowGetString(wave_row, "wave_type", "wtNormal")
    local prep_time = Wave_RowGetFloat(wave_row, "prep_time", 20.0)
    local is_seg_boss = Wave_RowGetBool(wave_row, "is_segment_boss", false)
    local banner_text = Wave_RowGetString(wave_row, "pre_wave_banner_text", "大军压境")
    local banner_color = Wave_RowGetString(wave_row, "pre_wave_banner_color", "bcRed")
    local sfx_id = Wave_RowGetInt(wave_row, "pre_wave_sfx_id", 11)
    local camera_shake = Wave_RowGetBool(wave_row, "pre_wave_camera_shake", false)

    -- 横幅 + sfx + 屏震（精英 / Boss / 段末）
    local needs_banner = is_seg_boss or (wave_type ~= "wtNormal")

    if needs_banner then
        Event_Emit("WaveBanner", banner_text, banner_color, sfx_id)
        -- sfx 播放（如果 Audio 模块就位）
        if CS ~= nil and CS.HeroDefense ~= nil and CS.HeroDefense.Lua ~= nil and CS.HeroDefense.Lua.LuaBridge ~= nil then
            -- LuaBridge.PlaySFX(int sfx_id) — 接口存在则调
            -- 简化：让 ui_countdown.lua 监听 WaveBanner 事件后调
        end
        if camera_shake and Feedback_ScreenShakeGlobal ~= nil then
            Feedback_ScreenShakeGlobal()
        end
        -- 2s 后开始备战倒计时
        Timer_After(2.0, function()
            Wave_StartCountdown(prep_time)
        end)
    else
        -- 普通波次：仍需 banner（红色"大军压境"）但不延后
        Event_Emit("WaveBanner", banner_text, banner_color, sfx_id)
        Wave_StartCountdown(prep_time)
    end

    -- battle_manager 切阶段
    if Battle_State then
        Battle_State.phase = "Preparation"
    end
    Event_Emit(Events.WAVE_STARTED, wave_index)
    print(string.format("[wave] start wave=%d type=%s prep_time=%.1f banner='%s' color=%s",
        wave_index, wave_type, prep_time, banner_text, banner_color))
end

-- ============ 备战倒计时 ============

function Wave_StartCountdown(prep_time)
    Wave_State.prep_remaining = prep_time
    if Wave_State.prep_timer_id ~= 0 then
        Timer_Cancel(Wave_State.prep_timer_id)
    end
    Event_Emit("WavePrepCountdownStart", prep_time)
    -- 1s 间隔 tick → UI 倒计时
    Wave_State.prep_timer_id = Timer_Every(1.0, Wave_PrepTick)
end

function Wave_PrepTick()
    Wave_State.prep_remaining = Wave_State.prep_remaining - 1
    Event_Emit("WavePrepCountdownTick", Wave_State.prep_remaining)
    if Wave_State.prep_remaining <= 0 then
        Timer_Cancel(Wave_State.prep_timer_id)
        Wave_State.prep_timer_id = 0
        Wave_BeginSpawn()
    end
end

-- 玩家点 "Start" 跳过备战
function Wave_SkipPrep()
    if Wave_State.prep_timer_id ~= 0 then
        Timer_Cancel(Wave_State.prep_timer_id)
        Wave_State.prep_timer_id = 0
    end
    Wave_State.prep_remaining = 0
    Wave_BeginSpawn()
end

-- ============ 开始 spawn ============

function Wave_BeginSpawn()
    if Battle_State then Battle_State.phase = "WaveActive" end
    Wave_State.spawn_total = 0
    Wave_State.spawn_done = 0
    Wave_State.spawn_timer_ids = {}

    local row = Wave_State.current_wave_row
    if row == nil then
        Wave_OnAllSpawnsDone()
        return
    end
    local spawn_list_raw = Wave_RowGetString(row, "monster_spawn_list", "[]")
    local modifier_raw   = Wave_RowGetString(row, "wave_modifier_json", "{}")
    local modifier = Wave_ParseModifier(modifier_raw)
    local groups = Wave_ParseSpawnList(spawn_list_raw)

    -- T195：合并玩法模式乘子（mode × wave 双重作用，wave 单波修饰仍生效）
    local mode_hp    = (Mode_GetMonsterHpMul    and Mode_GetMonsterHpMul())    or 1.0
    local mode_spd   = (Mode_GetMonsterSpeedMul and Mode_GetMonsterSpeedMul()) or 1.0
    local mode_count = (Mode_GetMonsterCountMul and Mode_GetMonsterCountMul()) or 1.0
    modifier.hp_mul    = (modifier.hp_mul    or 1.0) * mode_hp
    modifier.speed_mul = (modifier.speed_mul or 1.0) * mode_spd

    if Battle_State then Battle_State.gold_bonus = nil end

    -- 调度每组（T195 grp.count 乘 mode_count，math.max 1 保底）
    for _, grp in ipairs(groups) do
        local scaled = math.max(1, math.floor(grp.count * mode_count + 0.5))
        grp.count = scaled
        Wave_State.spawn_total = Wave_State.spawn_total + grp.count
        Wave_ScheduleSpawnGroup(grp, modifier)
    end

    Event_Emit("WaveSpawnBegin", Wave_State.current_wave)
    print(string.format("[wave] begin spawn wave=%d total=%d groups=%d (mode hp_mul=%.2f spd_mul=%.2f count_mul=%.2f)",
        Wave_State.current_wave, Wave_State.spawn_total, #groups, mode_hp, mode_spd, mode_count))
end

-- 解析 monster_spawn_list:
-- [{"monster_id":"mon_001","count":3,"interval":1.5,"lane":1,"delay":0,"spawn_mode":"enemy_random"}, ...]
-- 固定格可选: "spawn_mode":"fixed_cell","row":4,"col":9（spawn_row/spawn_col 同义）
function Wave_ParseSpawnList(raw)
    local groups = {}
    -- 极简 json 解析：手动找 { ... }
    -- raw 形如 [{"monster_id":"mon_001","count":3,"interval":1.5,"lane":1,"delay":0},{...}]
    for obj in string.gmatch(raw, "{[^}]+}") do
        local m_id = string.match(obj, '"monster_id"%s*:%s*"([^"]+)"')
        local count = tonumber(string.match(obj, '"count"%s*:%s*(%-?%d+)') or "1")
        local interval = tonumber(string.match(obj, '"interval"%s*:%s*([%d%.]+)') or "1.0")
        local lane = tonumber(string.match(obj, '"lane"%s*:%s*(%-?%d+)') or "1")
        local delay = tonumber(string.match(obj, '"delay"%s*:%s*([%d%.]+)') or "0")
        local spawn_mode = string.match(obj, '"spawn_mode"%s*:%s*"([^"]+)"') or string.match(obj, '"mode"%s*:%s*"([^"]+)"')
        local row = tonumber(string.match(obj, '"row"%s*:%s*(%-?%d+)') or string.match(obj, '"spawn_row"%s*:%s*(%-?%d+)') or "")
        local col = tonumber(string.match(obj, '"col"%s*:%s*(%-?%d+)') or string.match(obj, '"spawn_col"%s*:%s*(%-?%d+)') or "")
        if m_id then
            groups[#groups + 1] = {
                monster_id = m_id,
                count      = count,
                interval   = interval,
                lane       = lane,
                delay      = delay,
                spawn_mode = spawn_mode,
                row        = row,
                col        = col,
            }
        end
    end
    return groups
end

-- wave_modifier_json: {"hp_mul":1.2,"speed_mul":1.0,"atk_mul":1.0}
function Wave_ParseModifier(raw)
    return {
        hp_mul    = tonumber(string.match(raw or "", '"hp_mul"%s*:%s*([%d%.]+)') or "1.0"),
        speed_mul = tonumber(string.match(raw or "", '"speed_mul"%s*:%s*([%d%.]+)') or "1.0"),
        atk_mul   = tonumber(string.match(raw or "", '"atk_mul"%s*:%s*([%d%.]+)') or "1.0"),
    }
end

-- 调度一组：delay 后开始，每 interval 一只
function Wave_ScheduleSpawnGroup(group, modifier)
    local mid = group.monster_id
    local cnt = group.count
    local intv = group.interval
    local lane = group.lane
    local delay = group.delay

    for i = 1, cnt do
        local t = delay + (i - 1) * intv
        local tid = Timer_After(t, function()
            if Enemy_Spawn ~= nil then
                Enemy_Spawn(mid, lane, Battle_State and Battle_State.level_id or 1001, modifier, group)
            end
            Wave_State.spawn_done = Wave_State.spawn_done + 1
            if Wave_State.spawn_done >= Wave_State.spawn_total then
                Wave_OnAllSpawnsDone()
            end
        end)
        Wave_State.spawn_timer_ids[#Wave_State.spawn_timer_ids + 1] = tid
    end
end

-- ============ 全部 spawn 完毕（等怪打完） ============

function Wave_OnAllSpawnsDone()
    Event_Emit("WaveAllSpawned", Wave_State.current_wave)
    -- 0.5s 一次检测怪是否清零（timer 须跟踪，Wave_ResetAll 能取消 → 复活/重入不残留）
    Wave_State.clear_timer_id = Timer_After(0.5, Wave_CheckClear)
end

function Wave_CheckClear()
    Wave_State.clear_timer_id = 0  -- 本次回调对应的 timer 已 fire
    if Enemy_Count == nil then return end
    local alive = Enemy_Count()
    if alive > 0 then
        -- 还有怪 → 0.5s 后再检
        Wave_State.clear_timer_id = Timer_After(0.5, Wave_CheckClear)
        return
    end
    -- 清完 → 本波结束
    Wave_OnWaveComplete()
end

function Wave_OnWaveComplete()
    -- 批3 经济·利息（§E）：按波结束瞬间存量计息，先于波奖励 gold_bonus 入账（TFT 口径）。
    -- interest = min(cap, floor(gold/10)*per10)；每关 Economy_Init 重置 → 利息天然每关清。
    if Economy_GetGold ~= nil and Economy_AddGold ~= nil then
        local cur = Economy_GetGold() or 0
        local per10 = Wave_GameConfigInt("interest_per_10", 1)
        local cap   = Wave_GameConfigInt("interest_cap", 3)
        local interest = math.min(cap, math.floor(cur / 10) * per10)
        if interest > 0 then
            Economy_AddGold(interest, "interest_w" .. Wave_State.current_wave)
        end
    end

    -- 批3 经济·无伤波次奖励（§F）：本波基地未掉血 → 连胜 +1，按 nodmg_wave_bonus 表给金；掉血断连。
    local no_dmg = (Wave_State.own_base_hit_this_wave ~= true)
    if Metric_OnWaveSettle ~= nil then Metric_OnWaveSettle(no_dmg) end  -- F.4 metric 真数据源（批2 stub 现传真值）
    if no_dmg then
        Wave_State.nodmg_streak = (Wave_State.nodmg_streak or 0) + 1
        local bonus = Wave_NoDmgBonus(Wave_State.nodmg_streak)
        if bonus > 0 and Economy_AddGold ~= nil then
            Economy_AddGold(bonus, "nodmg_w" .. Wave_State.current_wave)
        end
    else
        Wave_State.nodmg_streak = 0  -- 掉血断连
    end

    -- 奖励（gold_bonus 等 reward_modifier_json）
    local row = Wave_State.current_wave_row
    if row then
        local raw = Wave_RowGetString(row, "reward_modifier_json", "{}")
        local gold_bonus = tonumber(string.match(raw, '"gold_bonus"%s*:%s*(%-?%d+)') or "0") or 0
        if gold_bonus > 0 and Economy_AddGold ~= nil then
            Economy_AddGold(gold_bonus, "wave_clear_" .. Wave_State.current_wave)
        end
    end

    Event_Emit(Events.WAVE_COMPLETED, Wave_State.current_wave)
    print(string.format("[wave] wave %d complete (clear)", Wave_State.current_wave))

    -- 下一波 or 关卡胜利（核心循环 P0-1：清波后自动推进，波间 = 纯备战间隙）
    if Wave_State.current_wave >= Wave_State.total_waves then
        -- phase 由 Battle_OnVictory 内部设；此处勿提前置 "Result"，否则触发其自身守卫直接 return
        if Battle_OnVictory ~= nil then Battle_OnVictory() end
    else
        -- 直接起下一波；Wave_Start 内部已含备战 banner + prep_time 倒计时
        if Battle_State then Battle_State.phase = "Preparation" end
        Wave_Start(Wave_State.current_wave + 1)
    end
end

-- ============ 重置 ============

function Wave_ResetAll()
    for _, tid in ipairs(Wave_State.spawn_timer_ids) do
        Timer_Cancel(tid)
    end
    Wave_State.spawn_timer_ids = {}
    if Wave_State.prep_timer_id ~= 0 then
        Timer_Cancel(Wave_State.prep_timer_id)
        Wave_State.prep_timer_id = 0
    end
    if Wave_State.clear_timer_id ~= 0 then
        Timer_Cancel(Wave_State.clear_timer_id)
        Wave_State.clear_timer_id = 0
    end
    Wave_State.current_wave = 0
    Wave_State.current_wave_row = nil
    Wave_State.spawn_total = 0
    Wave_State.spawn_done = 0
    -- 批3 经济：每关重置无伤连击 + 掉血标志 + GameConfig 缓存（局间清）
    Wave_State.nodmg_streak = 0
    Wave_State.own_base_hit_this_wave = false
    Wave_State._gc_cache = nil
end

