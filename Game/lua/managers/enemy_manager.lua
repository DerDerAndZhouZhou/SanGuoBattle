-- Game/lua/managers/enemy_manager.lua
-- Agent D / Step 6-8 — 怪 5 MVP + AI 类型 + element 克制
--
-- 5 怪 MVP（章 1）：
--   - mon_001 黄巾兵 grunt：HP 80-120 直走 lane（ai 1）
--   - mon_002 山贼斥候 fast：HP 50-80 不停顿（ai 2）
--   - mon_003 攻城重盾 tank：HP 250-300 法术克制 phys_reduce=0.5（ai 1）
--   - mon_004 黄巾力士 elite：HP 800-1000 优先打武将 atk_target=atHeroFirst（ai 1）
--   - mon_005 张角 boss：HP 3000，召唤黄巾兵 / 招唤后退（ai 8）
--
-- 命名约定：CLAUDE.md §6
--   - Enemy_* 全局函数
--   - Enemy_State 幂等

Enemy_State = Enemy_State or {
    ready          = false,
    enemy_by_handle= {},     -- handle → enemy table
    monster_cache  = {},     -- monster_id → monster.txt row
    npc_cache      = {},     -- npc_id → npc.txt row（T237 怪物复用武将/兵种美术）
    lane_cache     = {},     -- (level_id, lane_id) → waypoints
    spawn_extra_cache = {},  -- (level_id, lane_id) → { x_offset, y_jitter }（T198 spawn 位置随机化）
    -- 全局减速 / 冻结状态（buff 触发）
    global_speed_mul     = 1.0,
    global_freeze_until  = 0,  -- 绝对时间戳（0 = 不冻结）
    -- DOT（毒附加 5% HP / 5s，由 attack_logic / buff 调用）
    dot_state            = {},   -- handle → { dps, end_time }
}

-- enemy 结构：
-- enemy = {
--   handle    = ...,         -- BattleBridge.Battle_SpawnEnemy 返回
--   monster_id= "mon_001",
--   row       = 4, col = 11,  -- 当前 cell
--   hp = 100, max_hp = 100,
--   atk = 5, atk_range=0, atk_interval=1.5, atk_target="atNearest",
--   speed = 1.0,
--   ai_id = 1,
--   monster_type = "mtGrunt",
--   phys_reduce = 0, magic_reduce = 0,
--   element = "elEarth", element_immune="elNone", element_weak="elNone",
--   summon_monster_ids = {},
--   boss_skill_ids     = {},
--   lane_id   = 1,
--   waypoints = { {row=4, col=14}, ... },
--   wp_index  = 1,
--   summon_cd = 0,
--   state     = "walk",      -- walk / attack / die / retreat
-- }

-- ============ 初始化 ============

function Enemy_Init()
    Enemy_State.enemy_by_handle = {}
    Enemy_State.monster_cache   = {}
    Enemy_State.npc_cache       = {}
    Enemy_State.lane_cache      = {}
    Enemy_State.spawn_extra_cache = {}
    Enemy_State.dot_state       = {}
    Enemy_State.global_speed_mul = 1.0
    Enemy_State.global_freeze_until = 0
    -- 监听 buff 全场减速 / 冻结
    Event_On("FreezeAllEnemies", Enemy_OnFreezeAll)
    Event_On("SlowAllEnemies", Enemy_OnSlowAll)
    Event_On("BurnAllEnemies", Enemy_OnBurnAll)
    Enemy_State.ready = true
    print("[enemy] init done")
end

-- ============ 配置访问 ============

function Enemy_RowGet(r, k, dv)
    local v = Row_GetRaw(r, k)
    if v == nil then return dv end
    return v
end
function Enemy_RowGetInt(r, k, dv)
    local v = Enemy_RowGet(r, k, nil)
    if v == nil then return dv end
    return math.floor(tonumber(tostring(v)) or dv)
end
function Enemy_RowGetFloat(r, k, dv)
    local v = Enemy_RowGet(r, k, nil)
    if v == nil then return dv end
    return tonumber(tostring(v)) or dv
end
function Enemy_RowGetString(r, k, dv)
    local v = Enemy_RowGet(r, k, nil)
    if v == nil then return dv end
    return tostring(v)
end

function Enemy_IListToArray(ilist)
    local result = {}
    if ilist == nil then return result end
    if ilist.Count ~= nil then
        for i = 0, ilist.Count - 1 do result[#result+1] = ilist[i] end
    else
        for _, v in ipairs(ilist) do result[#result+1] = v end
    end
    return result
end

function Enemy_GetMonsterRow(monster_id)
    if Enemy_State.monster_cache[monster_id] then
        return Enemy_State.monster_cache[monster_id]
    end
    if CS == nil or CS.HeroDefense == nil or CS.HeroDefense.Config == nil then return nil end
    local cfg = CS.HeroDefense.Config.ConfigBridge
    local row = cfg.GetTableInfo("monster", "id", tostring(monster_id))
    Enemy_State.monster_cache[monster_id] = row
    return row
end

-- T237：怪物 = 武将/兵种黑暗变体。读 npc.txt 拿 dark_source_npc_id 对应单位的行。
function Enemy_GetNpcRow(npc_id)
    if npc_id == nil or npc_id == 0 then return nil end
    if Enemy_State.npc_cache[npc_id] then
        return Enemy_State.npc_cache[npc_id]
    end
    if CS == nil or CS.HeroDefense == nil or CS.HeroDefense.Config == nil then return nil end
    local cfg = CS.HeroDefense.Config.ConfigBridge
    local row = cfg.GetTableInfo("npc", "id", tostring(npc_id))
    Enemy_State.npc_cache[npc_id] = row
    return row
end

-- T237：解析 dark_color_shift 字段。
-- 格式 'shift_hue:60,saturation:0.7,brightness:0.4' → { hue=60, sat=0.7, bright=1 }
-- 缺省项 fallback：hue=0 / sat=1 / bright=1（即无偏移）。
function Enemy_ParseDarkShift(raw)
    local r = { hue = 0, sat = 1, bright = 1 }
    if raw == nil or raw == "" then return r end
    raw = tostring(raw)
    for key, val in string.gmatch(raw, "([%a_]+)%s*:%s*(%-?[%d%.]+)") do
        local n = tonumber(val)
        if n ~= nil then
            if key == "shift_hue" then r.hue = n
            elseif key == "saturation" then r.sat = n
            elseif key == "brightness" then r.bright = n
            end
        end
    end
    return r
end

-- T237：决定怪物用哪个 sprite_key + 是否需要 HSV 暗化。
-- dark_source_npc_id > 0 → 复用 npc.txt 对应单位的 sprite_key + 解析 dark_color_shift；
-- dark_source_npc_id = 0（或 npc 查不到）→ 回退 monster.txt 自带 sprite_key，不暗化。
-- 返回 sprite_key（string）, dark_shift（table 或 nil）
function Enemy_ResolveDarkVariant(mrow)
    local own_key = Enemy_RowGetString(mrow, "sprite_key", "")
    local dark_id = Enemy_RowGetInt(mrow, "dark_source_npc_id", 0)
    if dark_id <= 0 then
        return own_key, nil
    end
    local nrow = Enemy_GetNpcRow(dark_id)
    if nrow == nil then
        print(string.format("[enemy] dark_source_npc_id=%d 在 npc.txt 查不到，回退 monster 美术", dark_id))
        return own_key, nil
    end
    -- npc.txt sprite_key 列名同 monster.txt（"sprite_key"）
    local npc_key = Enemy_RowGetString(nrow, "sprite_key", "")
    if npc_key == "" then
        return own_key, nil
    end
    local shift = Enemy_ParseDarkShift(Enemy_RowGetString(mrow, "dark_color_shift", ""))
    return npc_key, shift
end

-- 读 lane.txt waypoints（level_id, lane_id）
-- 同步填 Enemy_State.spawn_extra_cache[key] = { x_offset, y_jitter }（T198）
function Enemy_GetLaneWaypoints(level_id, lane_id)
    local key = tostring(level_id) .. "_" .. tostring(lane_id)
    if Enemy_State.lane_cache[key] then
        return Enemy_State.lane_cache[key]
    end
    if CS == nil or CS.HeroDefense == nil or CS.HeroDefense.Config == nil then
        local fb = { {row = 4, col = 1} }
        Enemy_State.lane_cache[key] = fb
        Enemy_State.spawn_extra_cache[key] = { x_offset = 0, y_jitter = 0 }
        return fb
    end
    local cfg = CS.HeroDefense.Config.ConfigBridge
    local ilist = cfg.GetTableInfoList("lane", "level_id", tostring(level_id))
    local arr = Enemy_IListToArray(ilist)
    local found = nil
    for _, r in ipairs(arr) do
        if Enemy_RowGetInt(r, "lane_id", -1) == lane_id then found = r; break end
    end
    if found == nil then
        -- 兜底：中路 (14→1) row=4
        local fb = { {row = 4, col = 11}, {row = 4, col = 1} }
        Enemy_State.lane_cache[key] = fb
        Enemy_State.spawn_extra_cache[key] = { x_offset = 0, y_jitter = 0 }
        return fb
    end
    -- waypoints_json 格式：[[col,row],[col,row],...] — col 先 row 后
    local raw = Enemy_RowGetString(found, "waypoints_json", "[]")
    local pts = {}
    for col_s, row_s in string.gmatch(raw, '%[(%-?%d+)%s*,%s*(%-?%d+)%]') do
        pts[#pts + 1] = { row = tonumber(row_s), col = tonumber(col_s) }
    end
    if #pts == 0 then
        pts = { {row = 4, col = 11}, {row = 4, col = 1} }
    end
    Enemy_State.lane_cache[key] = pts
    -- T198 同步读 spawn_x_offset / spawn_y_jitter（lane.txt 已有字段）
    local x_off  = (Enemy_RowGetFloat and Enemy_RowGetFloat(found, "spawn_x_offset", 0)) or 0
    local y_jit  = (Enemy_RowGetFloat and Enemy_RowGetFloat(found, "spawn_y_jitter", 0)) or 0
    Enemy_State.spawn_extra_cache[key] = { x_offset = x_off, y_jitter = y_jit }
    return pts
end

-- T198 spawn 偏移配置 getter（保证 lane_cache 已 warm）
function Enemy_GetLaneSpawnExtra(level_id, lane_id)
    local key = tostring(level_id) .. "_" .. tostring(lane_id)
    if Enemy_State.spawn_extra_cache[key] == nil then
        Enemy_GetLaneWaypoints(level_id, lane_id)  -- warm 同一份 cache
    end
    return Enemy_State.spawn_extra_cache[key] or { x_offset = 0, y_jitter = 0 }
end

-- ATK_TARGET 是 Enum 列，ConfigBridge 取出为 int → 转规范枚举名（与 Enum.txt 同步）
local _ATK_TARGET_NAMES = {
    [0] = "atNearest",
    [1] = "atHeroFirst",
    [2] = "atBuildingFirst",
    [3] = "atNoAttack",
}
function Enemy_AtkTargetName(raw)
    if raw == nil then return "atNearest" end
    local n = tonumber(tostring(raw))
    if n ~= nil then return _ATK_TARGET_NAMES[math.floor(n)] or "atNearest" end
    return tostring(raw)
end

-- ============ 怪 spawn ============

function Enemy_Spawn(monster_id, lane_id, level_id, modifier)
    local mrow = Enemy_GetMonsterRow(monster_id)
    if mrow == nil then
        print(string.format("[enemy] monster_id=%s not found", tostring(monster_id)))
        return nil
    end
    level_id = level_id or (Battle_State and Battle_State.level_id) or 1001
    local waypoints = Enemy_GetLaneWaypoints(level_id, lane_id or 1)
    if #waypoints == 0 then return nil end

    -- T205：spawn row 在 grid 全 rows 随机（每只怪从右边 8 行任选一行入场）
    -- waypoints[1] 仍为 lane 第一个路径点（C# EnemyMover 会先把怪走到这个 row 再沿 lane 横走），
    -- spawnRow 只决定怪的入场 row 视觉位置；start.col 保留作为出生 X（网格外右第 1 cell）。
    local start = waypoints[1]
    local spawn_row = start.row
    if GridState_State and GridState_State.rows and GridState_State.rows > 0 then
        spawn_row = math.random(1, GridState_State.rows)
    end
    -- 起始位置 = (spawn_row, waypoints[1].col) + lane.spawn_x_offset 固定外推 + Y jitter 子格抖（T198）
    local spawnX, spawnY = 0, 0
    if Battle_CellToWorldX ~= nil and Battle_CellToWorldY ~= nil then
        spawnX = Battle_CellToWorldX(spawn_row, start.col)
        spawnY = Battle_CellToWorldY(spawn_row, start.col)
        local extra = Enemy_GetLaneSpawnExtra(level_id, lane_id or 1)
        spawnX = spawnX + (extra.x_offset or 0)
        local jit = extra.y_jitter or 0
        if jit > 0 then
            spawnY = spawnY + (math.random() * 2 - 1) * jit
        end
    end

    if Battle_SpawnEnemy == nil then
        print("[enemy] Battle_SpawnEnemy not injected")
        return nil
    end
    -- T212:用 AtRow 版本传 spawn_row,C# 把 lane waypoints 平移到该行,怪沿入场行水平推进
    local handle
    if Battle_SpawnEnemyAtRow ~= nil then
        handle = Battle_SpawnEnemyAtRow(monster_id, lane_id or 1, spawnX, spawnY, spawn_row)
    else
        handle = Battle_SpawnEnemy(monster_id, lane_id or 1, spawnX, spawnY)
    end
    if handle == nil or handle == 0 then return nil end

    -- 数值 + modifier（wave_modifier_json）
    -- 防御：modifier 可能为 nil / table / 非法值；只接受 table，其余走 1.0 默认
    if type(modifier) ~= "table" then modifier = nil end
    local hp_mul    = (modifier and modifier.hp_mul) or 1.0
    local atk_mul   = (modifier and modifier.atk_mul) or 1.0
    local speed_mul = (modifier and modifier.speed_mul) or 1.0
    local base_hp  = Enemy_RowGetInt(mrow, "hp", 100)
    local base_atk = Enemy_RowGetInt(mrow, "atk", 10)
    local base_spd = Enemy_RowGetFloat(mrow, "speed", 1.0)

    local enemy = {
        handle       = handle,
        monster_id   = monster_id,
        row          = spawn_row,    -- T205：用 spawn_row 替代 start.row 保持 Lua 与实际位置一致
        col          = start.col,
        hp           = math.floor(base_hp * hp_mul),
        max_hp       = math.floor(base_hp * hp_mul),
        atk          = math.floor(base_atk * atk_mul),
        atk_range    = Enemy_RowGetFloat(mrow, "atk_range", 0),
        atk_interval = Enemy_RowGetFloat(mrow, "atk_interval", 1.5),
        atk_target   = Enemy_AtkTargetName(Enemy_RowGet(mrow, "atk_target", nil)),
        atk_cd       = 0,           -- 攻击冷却（Enemy_CombatStep 跑）
        _halted      = false,       -- 是否已通知 C# 停止位移（去重用）
        speed        = base_spd * speed_mul,
        ai_id        = Enemy_RowGetInt(mrow, "ai_id", 1),
        monster_type = Enemy_RowGetString(mrow, "monster_type", "mtGrunt"),
        phys_reduce  = Enemy_RowGetFloat(mrow, "phys_reduce", 0),
        magic_reduce = Enemy_RowGetFloat(mrow, "magic_reduce", 0),
        element      = Enemy_RowGetString(mrow, "element", "elNone"),
        element_immune = Enemy_RowGetString(mrow, "element_immune", "elNone"),
        element_weak   = Enemy_RowGetString(mrow, "element_weak", "elNone"),
        is_three_kingdom_named = false,
        boss_skill_ids = {},
        summon_monster_ids = {},
        lane_id      = lane_id or 1,
        level_id     = level_id,
        waypoints    = waypoints,
        wp_index     = 2,           -- 第一 waypoint 就是起始点，下一个目标是 [2]
        summon_cd    = 5.0,         -- boss 首次召唤 5s 后
        state        = "walk",
    }

    -- 解析 summon_monster_ids（逗号串 / json）
    local summon_raw = Enemy_RowGetString(mrow, "summon_monster_ids", "")
    if summon_raw ~= "" then
        for sid in string.gmatch(summon_raw, "[^,]+") do
            local trimmed = string.gsub(sid, "%s+", "")
            if trimmed ~= "" then
                enemy.summon_monster_ids[#enemy.summon_monster_ids + 1] = trimmed
            end
        end
    end

    -- 同步 sprite + speed
    -- T237：怪物 = 武将/兵种黑暗变体。dark_source_npc_id>0 时复用对应单位美术 + HSV 暗化。
    local sprite_key, dark_shift = Enemy_ResolveDarkVariant(mrow)
    if Battle_SetSprite ~= nil then
        Battle_SetSprite(handle, sprite_key)
    end
    -- HSV 暗化：必须在 SetSprite 后调（SetSprite 不动 material，仅换 sprite；
    -- SetEnemyHsv 给 SpriteRenderer 套 HSV material 并设参数）。
    if dark_shift ~= nil and Battle_SetEnemyHsv ~= nil then
        Battle_SetEnemyHsv(handle, dark_shift.hue, dark_shift.sat, dark_shift.bright)
    end
    if Battle_SetEnemySpeed ~= nil then
        Battle_SetEnemySpeed(handle, enemy.speed)
    end
    if Battle_PlayAnim ~= nil then
        Battle_PlayAnim(handle, "walk")
    end
    if Battle_SetUnitFacing ~= nil then
        Battle_SetUnitFacing(handle, false)  -- 怪默认朝左（美术原图朝右，flipX 翻转）
    end

    Enemy_State.enemy_by_handle[handle] = enemy
    Event_Emit(Events.ENEMY_SPAWNED, handle, monster_id)

    -- Boss 入场表现：屏震 + sfx
    if enemy.monster_type == "mtBoss" or enemy.monster_type == "mtMegaBoss" then
        if Feedback_ScreenShakeGlobal ~= nil then
            Feedback_ScreenShakeGlobal()
        end
    end

    return enemy
end

-- ============ 受伤 ============

function Enemy_TakeDamage(handle, dmg, is_crit)
    local e = Enemy_State.enemy_by_handle[handle]
    if e == nil then return end
    if e.hp <= 0 then return end
    dmg = math.max(1, math.floor(dmg))
    -- P1 (2026-06-01)：etDamageAmp 易伤/减伤（value>0 易伤=红将debuff使敌受伤↑；<0 减伤）
    if Buff_GetDamageAmp ~= nil then
        local amp = Buff_GetDamageAmp(handle)
        if amp ~= 0 then dmg = math.max(1, math.floor(dmg * (1 + amp))) end
    end
    e.hp = math.max(0, e.hp - dmg)
    -- 同步 hp 条
    if Battle_SetEnemyHpBar ~= nil then
        Battle_SetEnemyHpBar(handle, e.hp / math.max(1, e.max_hp))
    end
    -- 打击表现
    if Feedback_Hit ~= nil then
        Feedback_Hit(handle, is_crit or false, e.hp <= 0)
    end
    -- 被击方自身飘红字（测试观察用）
    if Battle_CellToWorldX ~= nil and Feedback_DamageTaken ~= nil then
        local wx = Battle_CellToWorldX(e.row, e.col)
        local wy = Battle_CellToWorldY(e.row, e.col)
        Feedback_DamageTaken(wx, wy, dmg)
    end
    if e.hp <= 0 then
        e.state = "die"
        if Battle_PlayAnim ~= nil then Battle_PlayAnim(handle, "die") end
        Event_Emit(Events.ENEMY_KILLED, handle, e.monster_id)
        -- 击杀奖励
        if Economy_OnEnemyKill ~= nil then
            local mrow = Enemy_GetMonsterRow(e.monster_id)
            Economy_OnEnemyKill(mrow)
        end
        -- 0.6s 后销毁
        Timer_After(0.6, function() Enemy_Despawn(handle) end)
    end
end

function Enemy_Despawn(handle)
    local e = Enemy_State.enemy_by_handle[handle]
    if e == nil then return end
    Enemy_State.enemy_by_handle[handle] = nil
    Enemy_State.dot_state[handle] = nil
    if Battle_DestroyUnit ~= nil then
        Battle_DestroyUnit(handle)
    end
end

-- ============ 到达营地（C# EnemyMover 末点回调）============

-- C# EnemyMover.Update 到达 lane 终点调 Lua 全局 Battle_OnEnemyReachCamp(handle, atk_raw)
function Battle_OnEnemyReachCamp(handle, atk)
    local e = Enemy_State.enemy_by_handle[handle]
    if e == nil then return end
    if e.hp <= 0 then return end
    -- 怪触营地：用 e.atk（已含波次 modifier）而非 C# 端 atk
    local damage = e.atk or atk or 5
    if Camp_TakeDamage ~= nil then
        Camp_TakeDamage(damage)
    end
    -- 怪到达后销毁（自爆 / 入营）
    Enemy_Despawn(handle)
end

-- ============ AI tick（独立 0.2s tick）============

Enemy_State.ai_tick_interval = 0.2
Enemy_State.ai_tick_timer_id = 0

function Enemy_StartAITick()
    if Enemy_State.ai_tick_timer_id ~= 0 then
        Timer_Cancel(Enemy_State.ai_tick_timer_id)
    end
    Enemy_State.ai_tick_timer_id = Timer_Every(Enemy_State.ai_tick_interval, Enemy_AITick)
end

function Enemy_StopAITick()
    if Enemy_State.ai_tick_timer_id ~= 0 then
        Timer_Cancel(Enemy_State.ai_tick_timer_id)
        Enemy_State.ai_tick_timer_id = 0
    end
end

function Enemy_AITick()
    if Battle_State == nil or Battle_State.phase ~= "WaveActive" then return end
    -- 冻结时间到
    local frozen = false
    if Enemy_State.global_freeze_until > 0 then
        -- 用 Time.time 替代（Tuanjie 时差最小用 timer 累计）
        -- 简化：用全局 Battle_GetTime（如果有）；否则累计
        if Battle_GetGameTime == nil then
            frozen = false
        else
            frozen = Battle_GetGameTime() < Enemy_State.global_freeze_until
        end
    end

    for handle, e in pairs(Enemy_State.enemy_by_handle) do
        if e and e.state ~= "die" and e.hp > 0 then
            -- 每 tick 同步 cell（索敌 / 营帐距离判定都依赖 e.row/col）
            Enemy_UpdateCell(e)
            -- AI：召唤（boss）
            if e.ai_id == 8 and #e.summon_monster_ids > 0 then
                e.summon_cd = (e.summon_cd or 0) - Enemy_State.ai_tick_interval
                if e.summon_cd <= 0 then
                    Enemy_AI_BossSummon(e)
                    e.summon_cd = 8.0  -- 每 8s 召唤
                end
            end
            -- 战斗 AI（攻击单位 / 营帐；冻结时不攻击不推进）
            if not frozen then
                Enemy_CombatStep(e)
            end
        end
        -- DOT 处理
        local dot = Enemy_State.dot_state[handle]
        if dot and e and e.hp > 0 then
            if Battle_GetGameTime == nil or Battle_GetGameTime() < dot.end_time then
                local d = dot.dps * Enemy_State.ai_tick_interval
                Enemy_TakeDamage(handle, d, false)
            else
                Enemy_State.dot_state[handle] = nil
            end
        end
    end
end

-- cell 更新：按怪物 GameObject 的真实 world 坐标反查 cell。
-- 怪物在 C# EnemyMover 里沿 lane 移动，Lua 侧 e.row/e.col 必须每 tick 跟随刷新，
-- 否则 attack_logic.Attack_PickTarget 永远按出生点算距离 → 单位索敌失败 → 战斗不发生。
function Enemy_UpdateCell(e)
    if e == nil or e.handle == nil then return end
    if Battle_GetEnemyRow == nil or Battle_GetEnemyCol == nil then return end
    local r = Battle_GetEnemyRow(e.handle)
    local c = Battle_GetEnemyCol(e.handle)
    -- C# 未找到 / 已销毁 → 返回 -1，保留旧值不覆盖
    if r ~= nil and r >= 0 then e.row = r end
    if c ~= nil and c >= 0 then e.col = c end
end

-- ============ 怪物战斗 AI（攻击单位 / 营帐 + 攻击时停顿）============
--
-- 规则（用户 2026-05-19 拍板）：
--   - 怪与卡片单位「碰撞」：攻击范围内有单位 → 停下攻击
--   - 近战怪（atk_range≤0）：优先攻击范围内最近单位；无单位但贴营帐 → 攻击营帐
--   - 远程怪（atk_range>0）：营帐在射程内 → 优先攻击营帐；否则攻击范围内最近单位
--   - atNoAttack 怪（如山贼斥候）：永不攻击，直冲营帐
--   - 进攻击态 → Battle_SetEnemyHalted(true) 暂停位移；目标消失 → 恢复行走

-- 营帐占格（GridMap：CampRectRow0=4,Col0=1,W=2,H=2 → 行 4-5 列 1-2）
local CAMP_R0, CAMP_R1 = 4, 5
local CAMP_C0, CAMP_C1 = 1, 2

-- cell 欧氏距离（与 attack_logic.Attack_CellDistance 一致）
function Enemy_CellDist(r1, c1, r2, c2)
    local dr = (r1 or 0) - (r2 or 0)
    local dc = (c1 or 0) - (c2 or 0)
    return math.sqrt(dr * dr + dc * dc)
end

-- cell 到营帐矩形的 Chebyshev 距离（0 = 已贴/进营帐）
function Enemy_DistToCamp(row, col)
    row = row or 0
    col = col or 0
    local dr = 0
    if row < CAMP_R0 then dr = CAMP_R0 - row
    elseif row > CAMP_R1 then dr = row - CAMP_R1 end
    local dc = 0
    if col < CAMP_C0 then dc = CAMP_C0 - col
    elseif col > CAMP_C1 then dc = col - CAMP_C1 end
    return math.max(dr, dc)
end

-- 通知 C# 停 / 恢复位移（去重，避免每 tick 重复调用）
function Enemy_SetHalted(e, halted)
    if e._halted == halted then return end
    e._halted = halted
    if Battle_SetEnemyHalted ~= nil then
        Battle_SetEnemyHalted(e.handle, halted)
    end
end

-- 选目标：返回 {kind="unit",unit=u} / {kind="camp"} / nil
function Enemy_PickTarget(e)
    local is_melee = (e.atk_range or 0) <= 0
    local reach = is_melee and 1.5 or ((e.atk_range or 1) + 0.5)
    -- 营帐是否在攻击范围内
    local camp_alive = (Camp_IsAlive == nil) or Camp_IsAlive()
    local camp_in_range = camp_alive and (Enemy_DistToCamp(e.row, e.col) <= reach)
    -- 范围内最近存活单位
    local best_u, best_d = nil, math.huge
    if Unit_GetAllOnField ~= nil then
        for _, u in ipairs(Unit_GetAllOnField()) do
            if u and u.hp and u.hp > 0 then
                local d = Enemy_CellDist(e.row, e.col, u.row, u.col)
                if d <= reach and d < best_d then
                    best_d = d
                    best_u = u
                end
            end
        end
    end
    if is_melee then
        -- 近战：优先最近单位；无单位但贴营帐 → 打营帐
        if best_u ~= nil then return { kind = "unit", unit = best_u } end
        if camp_in_range then return { kind = "camp" } end
    else
        -- 远程：营帐在射程内优先打营帐；否则打最近单位
        if camp_in_range then return { kind = "camp" } end
        if best_u ~= nil then return { kind = "unit", unit = best_u } end
    end
    -- T194：unit/camp 都没目标 → 兜底查 attackable=true 格子（reach 范围内最近一个）
    local cell_target = Enemy_FindAttackableCell(e, reach)
    if cell_target ~= nil then return cell_target end
    return nil
end

-- T194：在 reach 范围内查 attackable=true 且 hp>0 的最近 cell（grid.txt attackable 默认 false → 永远返回 nil 兼容旧行为）
function Enemy_FindAttackableCell(e, reach)
    if GridState_State == nil or GridState_State.cells == nil then return nil end
    if not GridState_State.attackable_cfg then return nil end   -- 短路：grid 整盘 attackable=false 直接跳过遍历
    if GridState_IsAttackable == nil then return nil end
    local best_r, best_c, best_d = nil, nil, math.huge
    -- 仅扫 reach 半径内 cell（向上取整）
    local rr = math.ceil(reach)
    for dr = -rr, rr do
        for dc = -rr, rr do
            local r = e.row + dr
            local c = e.col + dc
            if GridState_IsAttackable(r, c) then
                local d = Enemy_CellDist(e.row, e.col, r, c)
                if d <= reach and d < best_d then
                    best_d = d; best_r = r; best_c = c
                end
            end
        end
    end
    if best_r == nil then return nil end
    return { kind = "cell", row = best_r, col = best_c }
end

function Enemy_DoAttack(e, target)
    if Battle_PlayAnim ~= nil then Battle_PlayAnim(e.handle, "attack") end
    local dmg = math.max(1, math.floor(e.atk or 1))
    if target.kind == "camp" then
        if Camp_TakeDamage ~= nil then Camp_TakeDamage(dmg) end
    elseif target.kind == "unit" and target.unit ~= nil then
        if Unit_TakeDamage ~= nil then
            Unit_TakeDamage(target.unit.handle, dmg, false, e.handle)
        end
    elseif target.kind == "cell" and target.row ~= nil and target.col ~= nil then
        -- T194：怪打格子（attackable=true 且 hp>0 时生效）
        if GridState_TakeDamage ~= nil then
            GridState_TakeDamage(target.row, target.col, dmg)
        end
    end
end

-- 单怪战斗步（Enemy_AITick 每 0.2s 调）
function Enemy_CombatStep(e)
    -- atNoAttack 怪：永不攻击，保持行走直冲营帐
    if e.atk_target == "atNoAttack" then
        if e.state ~= "walk" then
            e.state = "walk"
            Enemy_SetHalted(e, false)
            if Battle_PlayAnim ~= nil then Battle_PlayAnim(e.handle, "walk") end
        end
        return
    end

    local target = Enemy_PickTarget(e)
    if target == nil then
        -- 无目标 → 行走
        if e.state ~= "walk" then
            e.state = "walk"
            Enemy_SetHalted(e, false)
            if Battle_PlayAnim ~= nil then Battle_PlayAnim(e.handle, "walk") end
        end
        return
    end

    -- 有目标 → 停下攻击
    if e.state ~= "attack" then
        e.state = "attack"
        Enemy_SetHalted(e, true)
        e.atk_cd = 0   -- 进入攻击态立即出第一击
    end
    e.atk_cd = (e.atk_cd or 0) - Enemy_State.ai_tick_interval
    if e.atk_cd <= 0 then
        Enemy_DoAttack(e, target)
        e.atk_cd = math.max(0.2, e.atk_interval or 1.5)
    end
end

-- ============ Boss 召唤 AI ============

function Enemy_AI_BossSummon(boss)
    if #boss.summon_monster_ids == 0 then return end
    -- 召唤 2 个黄巾兵 / 1 个西凉骑兵（按 summon_monster_ids）
    for _, sid in ipairs(boss.summon_monster_ids) do
        Enemy_Spawn(sid, boss.lane_id, boss.level_id, nil)
    end
    print(string.format("[enemy] boss %s summoned %d minions", boss.monster_id, #boss.summon_monster_ids))
    -- vfx + sfx
    if Feedback_VFX ~= nil and Battle_CellToWorldX ~= nil then
        local wx = Battle_CellToWorldX(boss.row, boss.col)
        local wy = Battle_CellToWorldY(boss.row, boss.col)
        Feedback_VFX("synth_uplight", wx, wy, 0)
    end
end

-- ============ 全场 buff 应答 ============

function Enemy_OnFreezeAll(sec)
    sec = sec or 3
    if Battle_GetGameTime == nil then
        -- 无全局时间 → 用 Timer 替代：sec 后清旧 speed
        Enemy_State.global_speed_mul = 0
        for handle, e in pairs(Enemy_State.enemy_by_handle) do
            if Battle_SetEnemySpeed ~= nil then
                Battle_SetEnemySpeed(handle, 0)
            end
        end
        Timer_After(sec, function()
            Enemy_State.global_speed_mul = 1.0
            for handle, e in pairs(Enemy_State.enemy_by_handle) do
                if Battle_SetEnemySpeed ~= nil and e then
                    Battle_SetEnemySpeed(handle, e.speed)
                end
            end
        end)
    end
    print(string.format("[enemy] freeze all enemies for %.1fs", sec))
end

function Enemy_OnSlowAll(slow_mul, duration)
    slow_mul = slow_mul or 0.5
    duration = duration or 8
    for handle, e in pairs(Enemy_State.enemy_by_handle) do
        if Battle_SetEnemySpeed ~= nil and e then
            Battle_SetEnemySpeed(handle, e.speed * slow_mul)
        end
    end
    Timer_After(duration, function()
        for handle, e in pairs(Enemy_State.enemy_by_handle) do
            if Battle_SetEnemySpeed ~= nil and e then
                Battle_SetEnemySpeed(handle, e.speed)
            end
        end
    end)
    print(string.format("[enemy] slow all enemies ×%.2f for %.1fs", slow_mul, duration))
end

function Enemy_OnBurnAll(dps, duration)
    dps = dps or 80
    duration = duration or 5
    for handle, e in pairs(Enemy_State.enemy_by_handle) do
        if e and e.hp > 0 then
            -- 简化：直接每 1s 扣 dps（共 duration 次）
            for i = 1, math.floor(duration) do
                Timer_After(i, function()
                    if Enemy_State.enemy_by_handle[handle] then
                        Enemy_TakeDamage(handle, dps, false)
                    end
                end)
            end
        end
    end
    print(string.format("[enemy] burn all enemies dps=%.1f dur=%.1fs", dps, duration))
end

-- ============ 查询接口（attack_logic 用）============

function Enemy_GetAllAlive()
    local list = {}
    for _, e in pairs(Enemy_State.enemy_by_handle) do
        if e and e.hp > 0 and e.state ~= "die" then
            list[#list + 1] = e
        end
    end
    return list
end

function Enemy_GetByHandle(handle)
    return Enemy_State.enemy_by_handle[handle]
end

function Enemy_Count()
    local c = 0
    for _, e in pairs(Enemy_State.enemy_by_handle) do
        if e and e.hp > 0 then c = c + 1 end
    end
    return c
end

-- 重置（场景退出 / 关卡失败时）
function Enemy_ResetAll()
    for handle, _ in pairs(Enemy_State.enemy_by_handle) do
        if Battle_DestroyUnit ~= nil then
            Battle_DestroyUnit(handle)
        end
    end
    Enemy_State.enemy_by_handle = {}
    Enemy_State.dot_state = {}
    Enemy_State.global_speed_mul = 1.0
    Enemy_State.global_freeze_until = 0
    Enemy_StopAITick()
end
