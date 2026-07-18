-- Game/lua/module/battle/enemy_manager.lua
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
    -- R6：网格移动模式（每局重读配置，热更/回退开关生效）+ 怪占格表
    Enemy_State.move_mode = nil
    Enemy_State.spawn_mode = nil       -- P2a：通关怪生成方式（每局重读 GameConfig）
    Enemy_State.spawn_right_cols = nil
    Enemy_State.cell_reserved = {}   -- [r*1000+c] = handle（仅 grid/bot 占格不可叠；lane/swarm 不写=可重叠）
    Enemy_State.stack = {}             -- P2c-rev：同格叠加计数 [cellKey]=count
    Enemy_State.cell_max_stack = nil   -- 每局重读 GameConfig.cell_max_stack
    Enemy_State.speed_scale = nil    -- 怪/bot 移速全局缩放（2026-06-12 用户调慢显行走）
    -- 监听 buff 全场减速 / 冻结
    Event_On("FreezeAllEnemies", Enemy_OnFreezeAll)
    Event_On("SlowAllEnemies", Enemy_OnSlowAll)
    Event_On("BurnAllEnemies", Enemy_OnBurnAll)
    Enemy_State.ready = true
    print("[enemy] init done (move_mode=" .. Enemy_MoveMode() .. " spawn_mode=" .. Enemy_SpawnMode() .. ")")
end

-- 怪/bot 移动速度全局缩放（GameConfig.enemy_speed_scale；2026-06-12 用户：所有单位慢下来，每格可见行走）
function Enemy_SpeedScale()
    if Enemy_State.speed_scale ~= nil then return Enemy_State.speed_scale end
    local scale = 1.0
    if CS ~= nil and CS.HeroDefense ~= nil and CS.HeroDefense.Config ~= nil then
        local row = CS.HeroDefense.Config.ConfigBridge.GetTableInfo("GameConfig", "key", "enemy_speed_scale")
        if row ~= nil and Row_GetFloat ~= nil then
            local v = Row_GetFloat(row, "value", 1.0)
            if v > 0 then scale = v end
        end
    end
    Enemy_State.speed_scale = scale
    return scale
end

-- 怪移动模式全局开关（GameConfig.enemy_move_mode）。玩法重构 P2a（2026-06-28）改语义：
--   auto（默认）= 按敌人类型分流：通关怪 → lane（连续推进·可重叠·halt 挡线·swarm）/ bot 单位 → grid（网格步进·占格不可叠）
--   grid / lane = 强制全体走该套（调试 / 回退用）
-- 单敌实际用哪套由 Enemy_IsGridMove(e) 判（读 e.move_kind，spawn 时定）。
function Enemy_MoveMode()
    if Enemy_State.move_mode ~= nil then return Enemy_State.move_mode end
    local mode = "auto"
    if CS ~= nil and CS.HeroDefense ~= nil and CS.HeroDefense.Config ~= nil then
        local row = CS.HeroDefense.Config.ConfigBridge.GetTableInfo("GameConfig", "key", "enemy_move_mode")
        if row ~= nil and Row_GetString ~= nil then
            local v = Row_GetString(row, "value", "auto")
            if v == "grid" or v == "lane" or v == "auto" then mode = v end
        end
    end
    Enemy_State.move_mode = mode
    return mode
end

-- 单敌是否走 grid 网格步进（true=grid 占格不可叠 / false=lane 连续可叠 swarm）。
-- 全局 grid/lane 强制全体；auto 时按 e.move_kind（Enemy_Spawn 通关怪="lane" / Enemy_SpawnFromNpc bot="grid"）。
function Enemy_IsGridMove(e)
    local g = Enemy_MoveMode()
    if g == "grid" then return true end
    if g == "lane" then return false end
    return (e ~= nil and e.move_kind == "grid")
end

function Enemy_NormalizeSpawnMode(mode)
    local v = tostring(mode or ""):lower()
    if v == "fixed_cell" or v == "fixed" or v == "cell" then return "fixed_cell" end
    if v == "enemy_random" or v == "enemy_zone_random" or v == "random_enemy_zone" or v == "enemy" then return "enemy_random" end
    -- 旧配置兼容：旧版 outside/last_col/right_random 不再作为主模式，统一落到敌方区域随机。
    if v == "" or v == "outside" or v == "last_col" or v == "right_random" then return "enemy_random" end
    return "enemy_random"
end

-- 通关怪生成方式（GameConfig.enemy_spawn_mode）：
--   enemy_random = 从 Scene2D/GridMap 标记的 enemy 区域随机格生成（默认）
--   fixed_cell   = 使用波次/GM 传入的 row + col 固定格生成；缺坐标时回退 enemy_random
-- 只影响 Enemy_Spawn（通关怪）；bot 单位部署列由 bot_manager 决定，不走此。
function Enemy_SpawnMode()
    if Enemy_State.spawn_mode ~= nil then return Enemy_State.spawn_mode end
    local mode = "enemy_random"
    if CS ~= nil and CS.HeroDefense ~= nil and CS.HeroDefense.Config ~= nil then
        local row = CS.HeroDefense.Config.ConfigBridge.GetTableInfo("GameConfig", "key", "enemy_spawn_mode")
        if row ~= nil and Row_GetString ~= nil then
            mode = Enemy_NormalizeSpawnMode(Row_GetString(row, "value", "enemy_random"))
        end
    end
    Enemy_State.spawn_mode = mode
    return mode
end

-- 敌方区域未就绪时的回退列数 N（GameConfig.enemy_spawn_right_cols，默认 3）
function Enemy_SpawnRightCols()
    if Enemy_State.spawn_right_cols ~= nil then return Enemy_State.spawn_right_cols end
    local n = 3
    if CS ~= nil and CS.HeroDefense ~= nil and CS.HeroDefense.Config ~= nil then
        local row = CS.HeroDefense.Config.ConfigBridge.GetTableInfo("GameConfig", "key", "enemy_spawn_right_cols")
        if row ~= nil and Row_GetFloat ~= nil then
            local v = math.floor(Row_GetFloat(row, "value", 3))
            if v > 0 then n = v end
        end
    end
    Enemy_State.spawn_right_cols = n
    return n
end

function Enemy_GetGridSize()
    local rows, cols = 8, 10
    if GridState_State ~= nil then
        local r = tonumber(GridState_State.rows)
        local c = tonumber(GridState_State.cols)
        if r ~= nil and r > 0 then rows = math.floor(r) end
        if c ~= nil and c > 0 then cols = math.floor(c) end
    end
    return rows, cols
end

function Enemy_FallbackEnemyRandomCell()
    local rows, cols = Enemy_GetGridSize()
    local n = math.min(cols, math.max(1, Enemy_SpawnRightCols()))
    local min_col = math.max(1, cols - n + 1)
    return math.random(1, rows), math.random(min_col, cols), false
end

function Enemy_RandomEnemyZoneCell()
    local rows, cols = Enemy_GetGridSize()
    local cells = {}
    if Battle_IsCellInEnemyZone ~= nil then
        for r = 1, rows do
            for c = 1, cols do
                if Battle_IsCellInEnemyZone(r, c) then
                    cells[#cells + 1] = { row = r, col = c }
                end
            end
        end
    end
    if #cells > 0 then
        local pick = cells[math.random(1, #cells)]
        return pick.row, pick.col, true
    end
    return Enemy_FallbackEnemyRandomCell()
end

function Enemy_SpawnCellInt(spawn_cfg, key1, key2)
    if type(spawn_cfg) ~= "table" then return nil end
    local v = spawn_cfg[key1]
    if v == nil and key2 ~= nil then v = spawn_cfg[key2] end
    local n = tonumber(tostring(v or ""))
    if n == nil then return nil end
    return math.floor(n)
end

function Enemy_ResolveSpawnCell(spawn_cfg)
    local rows, cols = Enemy_GetGridSize()
    local cfg_mode = nil
    if type(spawn_cfg) == "table" then cfg_mode = spawn_cfg.spawn_mode or spawn_cfg.mode end
    local mode = Enemy_NormalizeSpawnMode(cfg_mode or Enemy_SpawnMode())

    if mode == "fixed_cell" then
        local row = Enemy_SpawnCellInt(spawn_cfg, "row", "spawn_row")
        local col = Enemy_SpawnCellInt(spawn_cfg, "col", "spawn_col")
        if row ~= nil and col ~= nil and row >= 1 and row <= rows and col >= 1 and col <= cols then
            return row, col, "fixed_cell"
        end
        print(string.format("[enemy] fixed_cell spawn invalid row=%s col=%s, fallback enemy_random", tostring(row), tostring(col)))
    end

    local row, col = Enemy_RandomEnemyZoneCell()
    return row, col, "enemy_random"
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
    [4] = "atRoleFirst",
    [5] = "atMageFirst",
}
function Enemy_AtkTargetName(raw)
    if raw == nil then return "atNearest" end
    local n = tonumber(tostring(raw))
    if n ~= nil then return _ATK_TARGET_NAMES[math.floor(n)] or "atNearest" end
    return tostring(raw)
end

-- ============ 怪 spawn ============

function Enemy_Spawn(monster_id, lane_id, level_id, modifier, spawn_cfg)
    local mrow = Enemy_GetMonsterRow(monster_id)
    if mrow == nil then
        print(string.format("[enemy] monster_id=%s not found", tostring(monster_id)))
        return nil
    end
    level_id = level_id or (Battle_State and Battle_State.level_id) or 1001
    local waypoints = Enemy_GetLaneWaypoints(level_id, lane_id or 1)
    if #waypoints == 0 then return nil end

    -- 生成位置：固定格（wave/GM 显式传 row+col）或地图 enemy 区随机。
    local spawn_row, spawn_col, spawn_mode = Enemy_ResolveSpawnCell(spawn_cfg)
    local spawnX, spawnY = 0, 0
    if Battle_CellToWorldX ~= nil and Battle_CellToWorldY ~= nil then
        spawnX = Battle_CellToWorldX(spawn_row, spawn_col)
        spawnY = Battle_CellToWorldY(spawn_row, spawn_col)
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
        row          = spawn_row,
        col          = spawn_col,
        spawn_mode   = spawn_mode,
        move_kind    = "lane",       -- P2a：通关怪走 lane(连续推进·可重叠·halt 挡线·swarm)
        hp           = math.floor(base_hp * hp_mul),
        max_hp       = math.floor(base_hp * hp_mul),
        atk          = math.floor(base_atk * atk_mul),
        atk_range    = Enemy_RowGetFloat(mrow, "atk_range", 0),
        atk_interval = Enemy_RowGetFloat(mrow, "atk_interval", 1.5),
        atk_target   = Enemy_AtkTargetName(Enemy_RowGet(mrow, "atk_target", nil)),
        target_role  = Enemy_RowGetString(mrow, "target_role", ""),
        atk_cd       = 0,           -- 攻击冷却（Enemy_CombatStep 跑）
        _halted      = false,       -- 是否已通知 C# 停止位移（去重用）
        speed        = base_spd * speed_mul * Enemy_SpeedScale(),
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

    -- P2a：grid 敌人（全局强制 grid，或 e.move_kind=grid）→ 清 lane waypoints 切步进；
    --   权威坐标=Lua 整数 cell，由固定格/enemy 区随机生成决定。
    if Enemy_IsGridMove(enemy) and Battle_EnemyGridMode ~= nil then
        Battle_EnemyGridMode(handle)
    end

    Enemy_State.enemy_by_handle[handle] = enemy
    Event_Emit(Events.ENEMY_SPAWNED, handle, monster_id)

    -- Boss 入场表现：屏震 + sfx
    -- 修bug(2026-06-14)：monster_type 是 Enum int 字符串("4"/"12")，旧 ==\"mtBoss\" 永不命中=Boss 从不屏震。改 tonumber。
    local _mt = tonumber(enemy.monster_type)
    if _mt == 4 or _mt == 12 then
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
        -- 批1c 军规6：延迟销毁用 die 动画实播秒数；GetAnimLen 返 0/缺桥 → 回落 0.6s
        local die_delay = 0.6
        if Battle_GetAnimLen ~= nil then
            local d = Battle_GetAnimLen(handle, "die", 1) or 0
            if d > 0 then die_delay = d end
        end
        Timer_After(die_delay, function() Enemy_Despawn(handle) end)
    end
end

function Enemy_Despawn(handle)
    local e = Enemy_State.enemy_by_handle[handle]
    if e == nil then return end
    Enemy_State.enemy_by_handle[handle] = nil
    Enemy_State.dot_state[handle] = nil
    Enemy_ReleaseCells(handle)   -- R6：释放占格（死亡让位）
    Enemy_StackRelease(e)        -- P2c-rev：释放同格叠加计数（让后排怪补位）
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

    -- R6：bot 战法挂同一 0.2s 节拍（tech-research「不各起 timer」）
    if Bot_Tick ~= nil then Bot_Tick(Enemy_State.ai_tick_interval) end

    for handle, e in pairs(Enemy_State.enemy_by_handle) do
        if e and e.state ~= "die" and e.hp > 0 then
            -- P2a：移动模式逐敌判（通关怪=lane 连续 / bot=grid 步进）
            -- lane：每 tick 从 C# transform 反查 cell（移动权威在 C#）
            -- grid：权威坐标在 Lua（Enemy_OnStepDone 落格更新），反查会把 mid-step 的怪拍中间格 → 跳过
            if not Enemy_IsGridMove(e) then Enemy_UpdateCell(e) end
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

-- 营帐占格（旧 camp 矩形，grid_state 未就位时兜底）
local CAMP_R0, CAMP_R1 = 4, 5
local CAMP_C0, CAMP_C1 = 1, 2

-- cell 欧氏距离（与 attack_logic.Attack_CellDistance 一致）
function Enemy_CellDist(r1, c1, r2, c2)
    local dr = (r1 or 0) - (r2 or 0)
    local dc = (c1 or 0) - (c2 or 0)
    return math.sqrt(dr * dr + dc * dc)
end

-- R6：己方基地目标格（R1e 真相源 = grid_state 网格外左列；未就位回落旧 camp 矩形）
-- 返回 r_min, r_max, col
function Enemy_BaseRect()
    if GridState_State ~= nil and GridState_State.base_rows ~= nil
       and #GridState_State.base_rows > 0 and GridState_State.own_base_col ~= nil then
        local rmin, rmax = math.huge, -math.huge
        for _, r in ipairs(GridState_State.base_rows) do
            if r < rmin then rmin = r end
            if r > rmax then rmax = r end
        end
        return rmin, rmax, GridState_State.own_base_col
    end
    return CAMP_R0, CAMP_R1, CAMP_C0
end

-- cell 到基地格的 Chebyshev 距离（0 = 已贴；R6 改读 grid_state 基地格，R1e 后基地在网格外左 col0）
function Enemy_DistToCamp(row, col)
    row = row or 0
    col = col or 0
    local r0, r1, bc = Enemy_BaseRect()
    local dr = 0
    if row < r0 then dr = r0 - row
    elseif row > r1 then dr = row - r1 end
    local dc = math.abs(col - bc)
    return math.max(dr, dc)
end

-- ============ R6 (2026-06-11)：greedy 网格步进（块3.2/3.3 + B1）============
--
-- 规则：朝己方基地推进；每步候选 {朝基地(左) / 上 / 下} 选离基地目标格最近的可走格；
--   玩家单位 = 绝对墙（B1，撞停打由战斗 AI 天然处理：邻格单位进 reach → 停下攻击）；
--   同阵营(怪)占格 → 退次近格；全部不可走 → 停 1 tick 等让。
-- 权威坐标 = Lua 整数 e.row/e.col（落格时更新）；C# 只做单格 MoveTowards。

-- 候选格状态（B1 区分两种不可走）：
--   "free"    可走
--   "wall"    玩家单位占（绝对墙 → 撞到即停下攻击，不绕路）
--   "blocked" 越界 / 其他怪占（同阵营互挤 → 退次近格）
function Enemy_CellState(r, c, rows, cols, self_handle)
    if r < 1 or r > rows or c < 1 or c > cols then return "blocked" end
    if Unit_State ~= nil and Unit_State.cells_occupied ~= nil and Unit_Cell_Key ~= nil then
        if Unit_State.cells_occupied[Unit_Cell_Key(r, c)] ~= nil then return "wall" end
    end
    local owner = Enemy_State.cell_reserved[r * 1000 + c]
    if owner ~= nil and owner ~= self_handle then return "blocked" end
    return "free"
end

-- 可走判定（bot 部署等用）
function Enemy_CellFree(r, c, rows, cols, self_handle)
    return Enemy_CellState(r, c, rows, cols, self_handle) == "free"
end

-- 释放某怪的全部占格（死亡/despawn/重置）
function Enemy_ReleaseCells(handle)
    for k, h in pairs(Enemy_State.cell_reserved) do
        if h == handle then Enemy_State.cell_reserved[k] = nil end
    end
end

function Enemy_MoveGoal(e)
    if BattleV2_IsCoreMode ~= nil and BattleV2_IsCoreMode() then
        local core_target = Enemy_FindBestUnitTarget(e, math.huge, false)
        if core_target ~= nil then
            local ur, uc = Enemy_UnitCurrentCell(core_target)
            return ur, uc, "unit"
        end
        return e.row or 1, e.col or 1, "unit"
    end
    if e ~= nil and e.atk_target ~= "atNoAttack" then
        local chase = Enemy_FindBestUnitTarget(e, Enemy_AggroRange(), true)
        if chase == nil and e.atk_target == "atNearest" then
            chase = Enemy_FindBestUnitTarget(e, Enemy_AggroRange(), false)
        end
        if chase ~= nil then
            local ur, uc = Enemy_UnitCurrentCell(chase)
            return ur, uc, "unit"
        end
    end
    local r0, r1, bc = Enemy_BaseRect()
    local tr = (e.row or 1)
    if tr < r0 then tr = r0 elseif tr > r1 then tr = r1 end
    return tr, bc, "base"
end

-- 单步 greedy 决策（每 AI tick 调一次；步进中跳过）
function Enemy_GridStep(e)
    if e._stepping then return end
    local rows = (GridState_State and GridState_State.rows) or 8
    local cols = (GridState_State and GridState_State.cols) or 10
    local goal_r, goal_c, goal_kind = Enemy_MoveGoal(e)
    -- 候选 {朝基地(左)、上、下}（块3.2），按到基地目标格平方距离升序；
    -- 只保留比当前格严格更近的候选（无"原地"选项时等距格会 A↔B 振荡，2026-06-12 兜底寻路伴生修复）
    local cur_d2 = ((e.row or 0) - goal_r) * ((e.row or 0) - goal_r) + ((e.col or 0) - goal_c) * ((e.col or 0) - goal_c)
    local raw = {
        { r = e.row,     c = e.col - 1 },
        { r = e.row - 1, c = e.col     },
        { r = e.row + 1, c = e.col     },
    }
    if goal_kind == "unit" then raw[#raw + 1] = { r = e.row, c = e.col + 1 } end
    local cands = {}
    for _, cand in ipairs(raw) do
        local d2 = (cand.r - goal_r) * (cand.r - goal_r) + (cand.c - goal_c) * (cand.c - goal_c)
        if d2 < cur_d2 then
            cand.d2 = d2
            cands[#cands + 1] = cand
        end
    end
    table.sort(cands, function(a, b) return a.d2 < b.d2 end)
    for _, cand in ipairs(cands) do
        local st
        if (e.col or 0) > cols then
            -- 入场列（网格外右）：只允许同行左移进网格
            st = (cand.c == cols and cand.r == e.row)
                and Enemy_CellState(cand.r, cand.c, rows, cols, e.handle) or "blocked"
        else
            st = Enemy_CellState(cand.r, cand.c, rows, cols, e.handle)
        end
        -- B1：玩家单位 = 绝对墙 → 撞到即停（不绕路；攻击由战斗 AI 接管——邻格单位已进 reach）
        if st == "wall" then
            e._block_ticks = 0
            return
        end
        if st == "free" then
            e._block_ticks = 0
            Enemy_DoStep(e, cand.r, cand.c)
            return
        end
    end
    -- 全候选不可走（怪/越界）→ 停 1 tick 等让（B1）；
    -- 连堵 ≥3 tick = 基地周围被同阵营挤满 → 兜底寻路到离基地最近的可达格（2026-06-12 用户）
    e._block_ticks = (e._block_ticks or 0) + 1
    if e._block_ticks >= 3 and (e.col or 0) <= cols then
        if Enemy_FallbackStep(e, rows, cols) then
            e._block_ticks = 0
        end
    end
end

-- 步进执行（greedy / 兜底寻路共用）：占目标格 + 释旧格 + 方向动画 + 通知 C#
function Enemy_DoStep(e, r, c)
    local old_k = (e.row or 0) * 1000 + (e.col or 0)
    if Enemy_State.cell_reserved[old_k] == e.handle then Enemy_State.cell_reserved[old_k] = nil end
    Enemy_State.cell_reserved[r * 1000 + c] = e.handle
    e._stepping = true
    e._step_r, e._step_c = r, c
    -- 方向动画（左/右=walk / 上=walk_up / 下=walk_down；缺帧引擎自动回退侧面帧）
    local anim = "walk"
    if r < (e.row or 0) then anim = "walk_up"
    elseif r > (e.row or 0) then anim = "walk_down" end
    if Battle_PlayAnim ~= nil then Battle_PlayAnim(e.handle, anim) end
    Battle_EnemyStepToCell(e.handle, r, c)
end

-- 兜底寻路（2026-06-12 用户）：基地不可直达（周围被占满）→ BFS 全图找"离基地最近的可达格"，
-- 朝它走一步（之后回 greedy，再堵再兜底）。已在最近可达格 → 原地等位。
-- BFS 4 向（含右/回退）——挤包重排需要全自由度；玩家单位仍是墙（B1 不可穿）。
function Enemy_FallbackStep(e, rows, cols)
    local start_k = (e.row or 0) * 1000 + (e.col or 0)
    local prev, depth = {}, { [start_k] = 0 }
    local queue, qi = { { r = e.row, c = e.col } }, 1
    local best_k, best_d = start_k, Enemy_DistToCamp(e.row, e.col)
    local DIRS = { { 0, -1 }, { -1, 0 }, { 1, 0 }, { 0, 1 } }   -- 左/上/下/右
    while qi <= #queue do
        local cur = queue[qi]; qi = qi + 1
        local ck = cur.r * 1000 + cur.c
        for _, d in ipairs(DIRS) do
            local nr, nc = cur.r + d[1], cur.c + d[2]
            local nk = nr * 1000 + nc
            if depth[nk] == nil and Enemy_CellState(nr, nc, rows, cols, e.handle) == "free" then
                depth[nk] = depth[ck] + 1
                prev[nk] = ck
                queue[#queue + 1] = { r = nr, c = nc }
                local dist = Enemy_DistToCamp(nr, nc)
                if dist < best_d then
                    best_d = dist
                    best_k = nk
                end
            end
        end
    end
    if best_k == start_k then return false end   -- 已是离基地最近的可达位置 → 原地等
    -- 回溯出第一步
    local k = best_k
    while prev[k] ~= nil and prev[k] ~= start_k do k = prev[k] end
    Enemy_DoStep(e, math.floor(k / 1000), k % 1000)
    return true
end

-- C# EnemyMover 步进到格回调：落格更新权威坐标（下个 AI tick 再决策）
function Enemy_OnStepDone(handle)
    local e = Enemy_State.enemy_by_handle[handle]
    if e == nil then return end
    e._stepping = false
    if e._step_r ~= nil then
        e.row = e._step_r
        e.col = e._step_c
        e._step_r, e._step_c = nil, nil
        if e.state ~= "die" and (e.hp or 0) > 0 and Occupy_OnEnemyUnitStep ~= nil then
            Occupy_OnEnemyUnitStep(handle, e.row, e.col)
        end
    end
end

-- 通知 C# 停 / 恢复位移（去重，避免每 tick 重复调用）
function Enemy_SetHalted(e, halted)
    if e._halted == halted then return end
    e._halted = halted
    if Battle_SetEnemyHalted ~= nil then
        Battle_SetEnemyHalted(e.handle, halted)
    end
end

function Enemy_CurrentCell(e)
    if e == nil then return 0, 0 end
    if e._stepping and Battle_GetEnemyRow ~= nil and Battle_GetEnemyCol ~= nil then
        local r = Battle_GetEnemyRow(e.handle)
        local c = Battle_GetEnemyCol(e.handle)
        if r ~= nil and r >= 1 and c ~= nil and c >= 1 then return r, c end
    end
    return e.row or 0, e.col or 0
end

function Enemy_UnitCurrentCell(u)
    if u == nil then return 0, 0 end
    if u.moving and u.cur_row ~= nil then return u.cur_row, u.cur_col end
    return u.row or 0, u.col or 0
end

function Enemy_UnitIsBuildingLike(u)
    if u == nil then return false end
    if u.is_building or u.is_equipment then return true end
    if Unit_GetKind ~= nil and u.npc_id ~= nil then return Unit_GetKind(u.npc_id) >= 2 end
    return false
end

function Enemy_TargetPriority(e, u)
    if e == nil or u == nil then return 1 end
    local role = tostring(e.target_role or "")
    if role ~= "" and tostring(u.role or "") == role then return 0 end
    if e.atk_target == "atMageFirst" and tostring(u.role or "") == "法师" then return 0 end
    if e.atk_target == "atBuildingFirst" and Enemy_UnitIsBuildingLike(u) then return 0 end
    if e.atk_target == "atHeroFirst" and u.is_hero then return 0 end
    if e.atk_target == "atNearest" then return 0 end
    return 1
end

function Enemy_FindBestUnitTarget(e, max_dist, preferred_only)
    if e == nil or Unit_GetAllOnField == nil then return nil, nil end
    local er, ec = Enemy_CurrentCell(e)
    local best_u, best_d, best_p = nil, math.huge, math.huge
    for _, u in ipairs(Unit_GetAllOnField()) do
        if u and u.hp and u.hp > 0 then
            local ur, uc = Enemy_UnitCurrentCell(u)
            local d = Enemy_CellDist(er, ec, ur, uc)
            if d <= max_dist then
                local p = Enemy_TargetPriority(e, u)
                if (not preferred_only or p == 0) and (p < best_p or (p == best_p and d < best_d)) then
                    best_u, best_d, best_p = u, d, p
                end
            end
        end
    end
    return best_u, best_d
end

function Enemy_AggroRange()
    local v = 4
    if CS ~= nil and CS.HeroDefense ~= nil and CS.HeroDefense.Config ~= nil and Row_GetFloat ~= nil then
        local row = CS.HeroDefense.Config.ConfigBridge.GetTableInfo("GameConfig", "key", "enemy_aggro_range")
        if row ~= nil then
            local n = Row_GetFloat(row, "value", v)
            if n > 0 then v = n end
        end
    end
    return v
end

function Enemy_StopGridStepAtCurrentCell(e)
    if e == nil or not e._stepping or Battle_GetEnemyCellAndStop == nil then return false end
    local cid = Battle_GetEnemyCellAndStop(e.handle)
    if cid == nil or cid < 0 then return false end
    local cols = (GridState_State and GridState_State.cols) or 10
    local r = math.floor(cid / cols) + 1
    local c = (cid % cols) + 1
    local old_k = (e.row or 0) * 1000 + (e.col or 0)
    if Enemy_State.cell_reserved[old_k] == e.handle then Enemy_State.cell_reserved[old_k] = nil end
    e.row, e.col = r, c
    e._stepping = false
    e._step_r, e._step_c = nil, nil
    if Enemy_CellState(r, c, (GridState_State and GridState_State.rows) or 8, cols, e.handle) == "free" then
        Enemy_State.cell_reserved[r * 1000 + c] = e.handle
    end
    return true
end

-- 选攻击目标：返回 {kind="unit",unit=u} / {kind="camp"} / {kind="cell",...} / nil
function Enemy_PickTarget(e)
    if e == nil or e.atk_target == "atNoAttack" then return nil end
    local is_melee = (e.atk_range or 0) <= 0
    local reach = is_melee and 1.5 or ((e.atk_range or 1) + 0.5)
    local best_u = Enemy_FindBestUnitTarget(e, reach, false)
    if best_u ~= nil then return { kind = "unit", unit = best_u } end

    local core_mode = BattleV2_IsCoreMode ~= nil and BattleV2_IsCoreMode()
    local camp_alive = not core_mode and ((Camp_IsAlive == nil) or Camp_IsAlive())
    local er, ec = Enemy_CurrentCell(e)
    local camp_in_range = camp_alive and (Enemy_DistToCamp(er, ec) <= reach)
    if camp_in_range then return { kind = "camp" } end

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
    local er, ec = Enemy_CurrentCell(e)
    local best_r, best_c, best_d = nil, nil, math.huge
    -- 仅扫 reach 半径内 cell（向上取整）
    local rr = math.ceil(reach)
    for dr = -rr, rr do
        for dc = -rr, rr do
            local r = er + dr
            local c = ec + dc
            if GridState_IsAttackable(r, c) then
                local d = Enemy_CellDist(er, ec, r, c)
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
        if Attack_GetTroopCounterMul ~= nil then
            local troop_mul = Attack_GetTroopCounterMul(e.troop_type or 0, target.unit.troop_type or 0)
            dmg = math.max(1, math.floor(dmg * troop_mul + (troop_mul > 1 and 0.0001 or 0)))
        end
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

-- ============ P2c-rev (2026-06-28)：同行挡线 + 同格叠加 + 超额上下绕行（用户改 P2b 围攻为此）============
-- 用户模型：①卡片只挡「同行」怪；②被挡的同行怪叠在该单位前一格(同格重叠)攻击；
--   ③每格最大叠加数 cell_max_stack 可配(如5)；④满了之后到达的怪往上/往下绕到邻行继续推进(绕过该单位)；
--   ⑤不再做环位围攻。引擎：Battle_EnemyStepToXY 连续移到格子世界点（首调自动清 lane 路点转手动控制；
--   未 engage 的怪仍走 P2a lane 路点滑行，零回归）。

-- 每格最大叠加数（GameConfig.cell_max_stack，默认 5）
function Enemy_CellMaxStack()
    if Enemy_State.cell_max_stack ~= nil then return Enemy_State.cell_max_stack end
    local v = 5
    if CS ~= nil and CS.HeroDefense ~= nil and CS.HeroDefense.Config ~= nil and Row_GetFloat ~= nil then
        local row = CS.HeroDefense.Config.ConfigBridge.GetTableInfo("GameConfig", "key", "cell_max_stack")
        if row ~= nil then local n = math.floor(Row_GetFloat(row, "value", 5)); if n >= 1 then v = n end end
    end
    Enemy_State.cell_max_stack = v
    return v
end

-- 当前格叠加数
function Enemy_StackCount(key)
    Enemy_State.stack = Enemy_State.stack or {}
    return Enemy_State.stack[key] or 0
end

-- 释放某怪占的叠加格计数
function Enemy_StackRelease(e)
    if e._stack_key == nil then return end
    Enemy_State.stack = Enemy_State.stack or {}
    local c = Enemy_State.stack[e._stack_key]
    if c ~= nil and c > 0 then Enemy_State.stack[e._stack_key] = c - 1 end
    e._stack_key = nil
end

-- 找「同行」挡线单位：怪所在行、位于怪前方(左/同列)的最靠右(最先遇到)的存活单位；无则 nil（实现「只挡同行」）
function Enemy_FindBlockingUnit(e)
    if Unit_GetAllOnField == nil then return nil end
    local best, best_col = nil, -math.huge
    for _, u in ipairs(Unit_GetAllOnField()) do
        if u and u.hp and u.hp > 0 then
            local ur, uc = u.row, u.col
            if u.moving and u.cur_row ~= nil then ur, uc = u.cur_row, u.cur_col end
            if ur == e.row and uc <= (e.col or 0) + 0.001 and uc > best_col then
                best_col = uc; best = u
            end
        end
    end
    return best
end

-- 沿当前行向己方基地推进（engaged 怪靠 StepToXY；路点已被清）
function Enemy_SwarmAdvanceToBase(e)
    if Battle_EnemyStepToXY == nil or Battle_CellToWorldX == nil then return end
    Battle_EnemyStepToXY(e.handle, Battle_CellToWorldX(e.row, 1), Battle_CellToWorldY(e.row, 1))
end

-- 超额绕行：选邻行(上/下,取叠加少者·越界排除)，侧移到该行的挡格列，下一 tick 在新行推进=绕过单位
function Enemy_SwarmDetour(e, bc_r, bc_c)
    local rows = (GridState_State and GridState_State.rows) or 8
    local cand = {}
    if bc_r - 1 >= 1 then cand[#cand + 1] = bc_r - 1 end
    if bc_r + 1 <= rows then cand[#cand + 1] = bc_r + 1 end
    if #cand == 0 then Enemy_SetHalted(e, true); return end   -- 无处可绕(单行)→停
    local best, bestc = cand[1], math.huge
    for _, r in ipairs(cand) do
        local c = Enemy_StackCount(r * 1000 + bc_c)
        if c < bestc then bestc = c; best = r end
    end
    Enemy_SetHalted(e, false)
    e._engaged = true
    if Battle_EnemyStepToXY ~= nil and Battle_CellToWorldX ~= nil then
        Battle_EnemyStepToXY(e.handle, Battle_CellToWorldX(best, bc_c), Battle_CellToWorldY(best, bc_c))
    end
    if e.state ~= "walk" then e.state = "walk" end
end

-- 攻击挡格里的目标单位（到 reach 才出手）
local function _swarm_attack_unit(e, u, ur, uc, tick)
    local reach = ((e.atk_range or 0) <= 0) and 1.5 or ((e.atk_range or 1) + 0.5)
    if Enemy_CellDist(e.row, e.col, ur, uc) <= reach then
        e.state = "attack"
        e.atk_cd = (e.atk_cd or 0) - tick
        if e.atk_cd <= 0 then
            Enemy_DoAttack(e, { kind = "unit", unit = u })
            e.atk_cd = math.max(0.2, e.atk_interval or 1.5)
        end
    else
        e.state = "walk"
    end
end

-- swarm 单怪步（Enemy_AITick 0.2s 调，仅通关怪 lane/swarm 走此）
function Enemy_SwarmStep(e)
    local tick = Enemy_State.ai_tick_interval

    -- atNoAttack 怪（斥候）：永不攻击直冲基地
    if e.atk_target == "atNoAttack" then
        Enemy_StackRelease(e)
        Enemy_SetHalted(e, false)
        if e._engaged then Enemy_SwarmAdvanceToBase(e) end
        if e.state ~= "walk" then e.state = "walk"; if Battle_PlayAnim ~= nil then Battle_PlayAnim(e.handle, "walk") end end
        return
    end

    -- ① 同行挡线单位（strict 同行）
    local u = Enemy_FindBlockingUnit(e)
    if u ~= nil then
        local ur, uc = u.row, u.col
        if u.moving and u.cur_row ~= nil then ur, uc = u.cur_row, u.cur_col end
        local adjacent = ((e.col or 0) - uc) <= 1.6   -- 走到该单位跟前(进入挡/打范围)
        local bc_r, bc_c = ur, math.floor(uc + 0.5) + 1   -- 挡格 = 单位前一格(右侧,怪来向)
        local key = bc_r * 1000 + bc_c
        if e._stack_key ~= nil and e._stack_key ~= key then Enemy_StackRelease(e) end

        if adjacent then
            if e._stack_key ~= key then
                if Enemy_StackCount(key) >= Enemy_CellMaxStack() then
                    Enemy_SwarmDetour(e, bc_r, bc_c)   -- 满 → 往上/下绕行
                    return
                end
                Enemy_State.stack = Enemy_State.stack or {}
                Enemy_State.stack[key] = Enemy_StackCount(key) + 1   -- 加入叠加
                e._stack_key = key
                e._engaged = true
            end
            -- 已在叠加格 → 移到挡格(同格重叠) + 进 reach 攻击
            Enemy_SetHalted(e, false)
            if Battle_EnemyStepToXY ~= nil and Battle_CellToWorldX ~= nil then
                Battle_EnemyStepToXY(e.handle, Battle_CellToWorldX(bc_r, bc_c), Battle_CellToWorldY(bc_r, bc_c))
            end
            _swarm_attack_unit(e, u, ur, uc, tick)
            return
        end
        -- 未到跟前 → 释放任何旧叠加，继续朝基地推进（走向该单位）
        Enemy_StackRelease(e)
        Enemy_SetHalted(e, false)
        Enemy_SwarmAdvanceToBase(e)
        if e.state ~= "walk" then e.state = "walk" end
        return
    end

    -- ② 同行无单位 → 基地在 reach 即攻城墙（不限叠加）
    local camp_alive = (Camp_IsAlive == nil) or Camp_IsAlive()
    local reach = ((e.atk_range or 0) <= 0) and 1.5 or ((e.atk_range or 1) + 0.5)
    if camp_alive and Enemy_DistToCamp(e.row, e.col) <= reach then
        Enemy_StackRelease(e)
        Enemy_SetHalted(e, true)
        if e.state ~= "attack" then e.state = "attack"; e.atk_cd = 0 end
        e.atk_cd = (e.atk_cd or 0) - tick
        if e.atk_cd <= 0 then Enemy_DoAttack(e, { kind = "camp" }); e.atk_cd = math.max(0.2, e.atk_interval or 1.5) end
        return
    end

    -- ③ 无阻挡 → 推进
    Enemy_StackRelease(e)
    Enemy_SetHalted(e, false)
    if e._engaged then Enemy_SwarmAdvanceToBase(e) end
    if e.state ~= "walk" then e.state = "walk"; if Battle_PlayAnim ~= nil then Battle_PlayAnim(e.handle, "walk") end end
end

-- 单怪战斗步（Enemy_AITick 每 0.2s 调）
-- R6：grid 模式行走 = Enemy_GridStep 逐格步进（halted 机制只在 lane 模式用；
--   grid 模式攻击 = 不再步进即"停"，步进中不打断、落格后才接战）
function Enemy_CombatStep(e)
    local grid = Enemy_IsGridMove(e)
    -- P2b：通关怪(swarm/lane) 走围攻站位逻辑（环位分散 + 挡线 + 推进）；以下为 grid(bot/强制)逻辑。
    if not grid then return Enemy_SwarmStep(e) end
    -- atNoAttack 怪：永不攻击，保持行走直冲营帐
    if e.atk_target == "atNoAttack" then
        if e.state ~= "walk" then
            e.state = "walk"
            if not grid then
                Enemy_SetHalted(e, false)
                if Battle_PlayAnim ~= nil then Battle_PlayAnim(e.handle, "walk") end
            end
        end
        if grid then Enemy_GridStep(e) end
        return
    end

    -- 2026-07-06：grid 步进途中也允许撞停接战；命中时停在当前视觉格后进入攻击态。
    local target = Enemy_PickTarget(e)
    if target == nil then
        -- 无目标 → 行走
        if e.state ~= "walk" then
            e.state = "walk"
            if not grid then
                Enemy_SetHalted(e, false)
                if Battle_PlayAnim ~= nil then Battle_PlayAnim(e.handle, "walk") end
            end
        end
        if grid then Enemy_GridStep(e) end
        return
    end

    -- 有目标 → 停下攻击
    if grid and e._stepping then Enemy_StopGridStepAtCurrentCell(e) end
    if e.state ~= "attack" then
        e.state = "attack"
        if not grid then Enemy_SetHalted(e, true) end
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
    Enemy_State.cell_reserved = {}   -- R6：清怪占格表
    Enemy_State.stack = {}           -- P2c-rev：清同格叠加计数
    Enemy_State.global_speed_mul = 1.0
    Enemy_State.global_freeze_until = 0
    Enemy_StopAITick()
end

-- ============ R6 (2026-06-11)：bot 单位镜像生成（块3.1 怪=卡片）============

-- 从 npc 卡生成敌方(bot)单位：数值 = npc 基础 × lv 倍率 × 难度系数，走怪管线
-- （enemy handle 体系 → 玩家攻击链/技能/反馈天然可打，D3 顺势闭环）。
-- 部署在网格内格子（与通关怪入场列不同），移动/战斗复用 L1 greedy + L2 战斗 AI。
function Enemy_SpawnFromNpc(npc_id, lv, row, col, difficulty)
    local npc = Enemy_GetNpcRow(npc_id)
    if npc == nil then
        print("[enemy] SpawnFromNpc: npc " .. tostring(npc_id) .. " 不存在")
        return nil
    end
    lv = lv or 1
    difficulty = difficulty or 1.0
    local wx = (Battle_CellToWorldX ~= nil) and Battle_CellToWorldX(row, col) or 0
    local wy = (Battle_CellToWorldY ~= nil) and Battle_CellToWorldY(row, col) or 0
    if Battle_SpawnEnemyAtRow == nil then return nil end
    local handle = Battle_SpawnEnemyAtRow("bot_" .. tostring(npc_id), 1, wx, wy, row)
    if handle == nil or handle == 0 then return nil end
    if Battle_EnemyGridMode ~= nil then Battle_EnemyGridMode(handle) end

    local max_lv = (Row_GetInt and Row_GetInt(npc, "max_lv", 3)) or 3
    local hp_mul  = (Unit_GetHpMul ~= nil) and Unit_GetHpMul(lv, max_lv) or 1.0
    local atk_mul = (Unit_GetAtkMul ~= nil) and Unit_GetAtkMul(lv, max_lv) or 1.0
    local base_hp  = (Row_GetInt and Row_GetInt(npc, "hp", 100)) or 100
    local base_atk = (Row_GetInt and Row_GetInt(npc, "atk", 10)) or 10
    local atk_speed = (Row_GetFloat and Row_GetFloat(npc, "atk_speed", 1.0)) or 1.0
    if atk_speed <= 0 then atk_speed = 1.0 end
    -- 近战卡（amMelee=0）映射 enemy 语义 atk_range=0（≤0 = 近战相邻）；远程沿用 npc 射程
    local atk_mode = (Row_GetInt and Row_GetInt(npc, "atk_mode", 0)) or 0
    local atk_range = (atk_mode == 0) and 0 or ((Row_GetInt and Row_GetInt(npc, "atk_range", 4)) or 4)
    local unit_type = (Row_GetInt and Row_GetInt(npc, "type", -1)) or -1
    local hero_type = (_G.UNIT_TYPE and _G.UNIT_TYPE.utHero) or 1

    local enemy = {
        handle       = handle,
        monster_id   = "bot_" .. tostring(npc_id),
        npc_id       = npc_id,
        is_bot       = true,
        is_hero      = unit_type == hero_type,
        troop_type   = (Row_GetInt and Row_GetInt(npc, "troop_type", 0)) or 0,
        move_kind    = "grid",       -- P2a：bot 单位走 grid 网格步进(占格不可叠)
        lv           = lv,
        row          = row,
        col          = col,
        hp           = math.max(1, math.floor(base_hp * hp_mul * difficulty)),
        max_hp       = math.max(1, math.floor(base_hp * hp_mul * difficulty)),
        atk          = math.max(1, math.floor(base_atk * atk_mul * difficulty)),
        atk_range    = atk_range,
        atk_interval = 1.0 / atk_speed,
        atk_target   = "atNearest",
        atk_cd       = 0,
        _halted      = false,
        speed        = 1.0 * Enemy_SpeedScale(),   -- bot 单位基准 × 全局缩放（数值 R7）
        ai_id        = 1,
        monster_type = "mtGrunt",
        phys_reduce  = 0,
        magic_reduce = 0,
        element      = "elNone",
        element_immune = "elNone",
        element_weak   = "elNone",
        is_three_kingdom_named = false,
        boss_skill_ids = {},
        summon_monster_ids = {},
        lane_id      = 1,
        level_id     = (Battle_State and Battle_State.level_id) or 1001,
        waypoints    = {},
        wp_index     = 2,
        summon_cd    = 9999,
        state        = "walk",
    }

    -- 美术：直接用 npc 立绘（bot = 对手的卡，不暗化；后续可加阵营描边）
    local sprite_key = (Row_GetString and Row_GetString(npc, "sprite_key", "")) or ""
    if Battle_SetSprite ~= nil and sprite_key ~= "" then
        Battle_SetSprite(handle, sprite_key)
    end
    if Battle_SetEnemySpeed ~= nil then Battle_SetEnemySpeed(handle, enemy.speed) end
    if Battle_PlayAnim ~= nil then Battle_PlayAnim(handle, "idle") end
    if Battle_SetUnitFacing ~= nil then Battle_SetUnitFacing(handle, false) end   -- 朝左推进

    -- 部署即占格（在网格内，与通关怪入场列不同）
    Enemy_State.cell_reserved[row * 1000 + col] = handle

    Enemy_State.enemy_by_handle[handle] = enemy
    Event_Emit(Events.ENEMY_SPAWNED, handle, enemy.monster_id)
    return enemy
end

