-- modules/battle/battle_v2.lua
-- MVP0 演武战场：配置驱动的双营帐、双方各三将、延迟开战、破营/超时结算。
-- 己方复用 Unit/Attack/GridMover，敌方复用 Enemy_SpawnFromNpc/Enemy_GridStep。

BattleV2_State = BattleV2_State or {
    active = false,
    config = nil,
    time_left = 0,
    prep_time_left = 0,
    prep_timer_id = 0,
    delay_timer_id = 0,
    battle_timer_id = 0,
    move_timer_id = 0,
    elimination_timer_id = 0,
    own_camp_handle = 0,
    enemy_camp_handle = 0,
    own_hero_handles = {},
    own_squad_handles = {},
    enemy_hero_handles = {},
    unit_killed_hook = nil,
    enemy_killed_hook = nil,
    fast_forwarding = false,
    prematch = nil,             -- 已消费的局前快照；PreMatch_State.pending 在捕获后立即清空
}

function BattleV2_GetConfigValue(key)
    if CS == nil or CS.HeroDefense == nil or CS.HeroDefense.Config == nil then return nil end
    local row = CS.HeroDefense.Config.ConfigBridge.GetTableInfo("GameConfig", "key", key)
    if row == nil or Row_GetString == nil then return nil end
    local value = Row_GetString(row, "value", "")
    if value == nil or value == "" then return nil end
    return value
end

function BattleV2_GetConfigNumber(key)
    local value = BattleV2_GetConfigValue(key)
    if value == nil then return nil end
    return tonumber(value)
end

function BattleV2_ParseIdList(raw)
    local result = {}
    for value in string.gmatch(tostring(raw or ""), "(%d+)") do
        result[#result + 1] = tonumber(value)
    end
    return result
end

function BattleV2_ParseCells(raw)
    local result = {}
    for row, col in string.gmatch(tostring(raw or ""), "(%d+)%s*,%s*(%d+)") do
        result[#result + 1] = { row = tonumber(row), col = tonumber(col) }
    end
    return result
end

function BattleV2_LoadConfig()
    local cfg = {
        mode_id = BattleV2_GetConfigNumber("v2_gameplay_mode_id"),
        core_mode_id = BattleV2_GetConfigNumber("core_gameplay_mode_id"),
        battle_time = BattleV2_GetConfigNumber("v2_battle_time"),
        prestart_delay = BattleV2_GetConfigNumber("v2_prestart_delay"),
        prep_time = BattleV2_GetConfigNumber("v2_prep_time"),
        timer_tick = BattleV2_GetConfigNumber("v2_timer_tick"),
        move_interval = BattleV2_GetConfigNumber("v2_move_interval"),
        unit_level = BattleV2_GetConfigNumber("v2_unit_level"),
        enemy_difficulty = BattleV2_GetConfigNumber("v2_enemy_difficulty"),
        unit_count = BattleV2_GetConfigNumber("v2_unit_count"),
        camp_npc_id = BattleV2_GetConfigNumber("v2_camp_npc_id"),
        own_hero_npc_ids = BattleV2_ParseIdList(BattleV2_GetConfigValue("v2_hero_npc_ids")),
        enemy_hero_npc_ids = BattleV2_ParseIdList(BattleV2_GetConfigValue("v2_enemy_hero_npc_ids")),
        own_camp_cells = BattleV2_ParseCells(BattleV2_GetConfigValue("v2_own_camp_cell")),
        enemy_camp_cells = BattleV2_ParseCells(BattleV2_GetConfigValue("v2_enemy_camp_cell")),
        own_spawn_cells = BattleV2_ParseCells(BattleV2_GetConfigValue("v2_own_spawn_cells")),
        enemy_spawn_cells = BattleV2_ParseCells(BattleV2_GetConfigValue("v2_enemy_spawn_cells")),
        fast_forward_unlock_seconds = BattleV2_GetConfigNumber("fast_forward_unlock_seconds"),
        fast_forward_scale = BattleV2_GetConfigNumber("fast_forward_scale"),
    }

    local positive = {
        cfg.mode_id, cfg.core_mode_id, cfg.battle_time, cfg.timer_tick, cfg.move_interval,
        cfg.unit_level, cfg.enemy_difficulty, cfg.unit_count, cfg.fast_forward_scale,
    }
    for _, value in ipairs(positive) do
        if value == nil or value <= 0 then
            print("[battle_v2] GameConfig 缺失或非正数，停止启动")
            return nil
        end
    end
    if cfg.prestart_delay == nil or cfg.prestart_delay < 0 then
        print("[battle_v2] v2_prestart_delay 缺失或非法，停止启动")
        return nil
    end
    if cfg.fast_forward_unlock_seconds == nil or cfg.fast_forward_unlock_seconds < 0 then
        print("[battle_v2] fast_forward_unlock_seconds 缺失或非法，停止启动")
        return nil
    end

    cfg.mode_id = math.floor(cfg.mode_id)
    cfg.core_mode_id = math.floor(cfg.core_mode_id)
    cfg.unit_level = math.floor(cfg.unit_level)
    cfg.unit_count = math.floor(cfg.unit_count)
    if #cfg.own_hero_npc_ids ~= cfg.unit_count
        or #cfg.enemy_hero_npc_ids ~= cfg.unit_count
        or #cfg.own_spawn_cells ~= cfg.unit_count
        or #cfg.enemy_spawn_cells ~= cfg.unit_count then
        print("[battle_v2] 武将ID/出生格数量与 v2_unit_count 不一致，停止启动")
        return nil
    end
    local current_mode = Mode_State and Mode_State.current_id or 0
    if current_mode == cfg.mode_id then
        if cfg.camp_npc_id == nil or cfg.camp_npc_id <= 0
            or #cfg.own_camp_cells ~= 1 or #cfg.enemy_camp_cells ~= 1 then
            print("[battle_v2] 挑战模式营帐配置缺失或非法，停止启动")
            return nil
        end
        cfg.camp_npc_id = math.floor(cfg.camp_npc_id)
        cfg.own_camp_cell = cfg.own_camp_cells[1]
        cfg.enemy_camp_cell = cfg.enemy_camp_cells[1]
    elseif current_mode ~= cfg.core_mode_id then
        print("[battle_v2] 当前玩法模式不属于 battle_v2，停止启动")
        return nil
    end
    if current_mode == cfg.core_mode_id and (cfg.prep_time == nil or cfg.prep_time <= 0) then
        print("[battle_v2] v2_prep_time 缺失或非正数，停止启动")
        return nil
    end
    return cfg
end

function BattleV2_IsChallengeMode()
    local mode_id = BattleV2_GetConfigNumber("v2_gameplay_mode_id")
    return mode_id ~= nil and Mode_State ~= nil and Mode_State.current_id == math.floor(mode_id)
end

function BattleV2_IsCoreMode()
    local mode_id = BattleV2_GetConfigNumber("core_gameplay_mode_id")
    return mode_id ~= nil and Mode_State ~= nil and Mode_State.current_id == math.floor(mode_id)
end

function BattleV2_IsMode()
    return BattleV2_IsChallengeMode() or BattleV2_IsCoreMode()
end

function BattleV2_CancelTimer(timer_id)
    if timer_id ~= nil and timer_id ~= 0 and Timer_Cancel ~= nil then Timer_Cancel(timer_id) end
end

function BattleV2_Stop()
    BattleV2_CancelTimer(BattleV2_State.prep_timer_id)
    BattleV2_CancelTimer(BattleV2_State.delay_timer_id)
    BattleV2_CancelTimer(BattleV2_State.battle_timer_id)
    BattleV2_CancelTimer(BattleV2_State.move_timer_id)
    BattleV2_CancelTimer(BattleV2_State.elimination_timer_id)
    BattleV2_State.prep_timer_id = 0
    BattleV2_State.delay_timer_id = 0
    BattleV2_State.battle_timer_id = 0
    BattleV2_State.move_timer_id = 0
    BattleV2_State.elimination_timer_id = 0
    BattleV2_State.active = false
    if BattleV2_IsCoreMode() then
        if Order_ResetAll ~= nil then Order_ResetAll() end
        if Shop_CoreSetVisible ~= nil then Shop_CoreSetVisible(false) end
    end
end

function BattleV2_Reset()
    BattleV2_Stop()
    BattleV2_State.config = nil
    BattleV2_State.time_left = 0
    BattleV2_State.prep_time_left = 0
    BattleV2_State.own_camp_handle = 0
    BattleV2_State.enemy_camp_handle = 0
    BattleV2_State.own_hero_handles = {}
    BattleV2_State.own_squad_handles = {}
    BattleV2_State.enemy_hero_handles = {}
    BattleV2_State.fast_forwarding = false
    BattleV2_State.prematch = nil
    if BattleV2_IsCoreMode() then
        if Order_ResetAll ~= nil then Order_ResetAll() end
        if Shop_CoreSetVisible ~= nil then Shop_CoreSetVisible(false) end
    end
    if Occupy_Reset ~= nil then Occupy_Reset() end
end

function BattleV2_IsTrackedHeroHandle(handles, handle)
    for _, tracked in ipairs(handles or {}) do
        if tracked == handle then return true end
    end
    return false
end

function BattleV2_RegisterHooks()
    if BattleV2_State.unit_killed_hook == nil then
        BattleV2_State.unit_killed_hook = function(handle)
            if BattleV2_State.active and BattleV2_IsCoreMode() and Order_OnTrackedUnitKilled ~= nil then
                Order_OnTrackedUnitKilled(handle)
            end
            if BattleV2_State.active and handle == BattleV2_State.own_camp_handle then
                BattleV2_OnCampDestroyed("own")
            elseif BattleV2_State.active and BattleV2_IsCoreMode()
                and BattleV2_IsTrackedHeroHandle(BattleV2_State.own_hero_handles, handle) then
                BattleV2_ScheduleEliminationCheck()
            end
        end
    end
    if BattleV2_State.enemy_killed_hook == nil then
        BattleV2_State.enemy_killed_hook = function(handle)
            if BattleV2_State.active and BattleV2_IsCoreMode() and Order_OnTrackedUnitKilled ~= nil then
                Order_OnTrackedUnitKilled(handle)
            end
            if BattleV2_State.active and handle == BattleV2_State.enemy_camp_handle then
                BattleV2_OnCampDestroyed("enemy")
            elseif BattleV2_State.active and BattleV2_IsCoreMode()
                and BattleV2_IsTrackedHeroHandle(BattleV2_State.enemy_hero_handles, handle) then
                BattleV2_ScheduleEliminationCheck()
            end
        end
    end
    if Event_Off ~= nil then
        Event_Off("UnitKilled", BattleV2_State.unit_killed_hook)
        Event_Off(Events.ENEMY_KILLED, BattleV2_State.enemy_killed_hook)
    end
    Event_On("UnitKilled", BattleV2_State.unit_killed_hook)
    Event_On(Events.ENEMY_KILLED, BattleV2_State.enemy_killed_hook)
end

function BattleV2_ApplyEnemyMoveSpeed(enemy, npc_id)
    if enemy == nil or Enemy_GetNpcRow == nil then return false end
    local row = Enemy_GetNpcRow(npc_id)
    if row == nil or Row_GetFloat == nil then return false end
    local speed = Row_GetFloat(row, "move_speed", 0)
    if speed <= 0 then return false end
    enemy.speed = speed * ((Enemy_SpeedScale ~= nil and Enemy_SpeedScale()) or 1)
    if Battle_SetEnemySpeed ~= nil then Battle_SetEnemySpeed(enemy.handle, enemy.speed) end
    return true
end

function BattleV2_MakeEnemyCampStatic(enemy)
    if enemy == nil then return end
    enemy.atk = 0
    enemy.atk_target = "atNoAttack"
    enemy.speed = 0
    enemy.is_building = true
    enemy._stepping = true
    enemy.state = "idle"
    if Battle_SetEnemySpeed ~= nil then Battle_SetEnemySpeed(enemy.handle, 0) end
    if Battle_PlayAnim ~= nil then Battle_PlayAnim(enemy.handle, "idle") end
end

function BattleV2_ReadHeroId(entry)
    if type(entry) == "number" then return math.floor(entry) end
    if type(entry) ~= "table" then return nil end
    local value = entry.npc_id or entry.id
    value = tonumber(value)
    return value ~= nil and math.floor(value) or nil
end

function BattleV2_ReadHeroList(source, expected_count)
    if type(source) ~= "table" then return nil end
    local result = {}
    for index = 1, expected_count do
        local npc_id = BattleV2_ReadHeroId(source[index])
        if npc_id == nil or npc_id <= 0 then return nil end
        result[index] = npc_id
    end
    return result
end

function BattleV2_ConsumePreMatch()
    local state = PreMatch_State
    local current_mode = Mode_State and Mode_State.current_id or 0
    local current_level = Battle_State and Battle_State.level_id or 0
    local payload = type(state) == "table" and state.pending or nil
    if type(payload) ~= "table" then return nil end
    if tonumber(payload.level_id) ~= current_level then
        print(string.format("[battle_v2] ignore prematch: level mismatch pending=%s current=%s",
            tostring(payload.level_id), tostring(current_level)))
        return nil
    end
    if tonumber(payload.mode_id) ~= current_mode then
        print(string.format("[battle_v2] ignore prematch: mode mismatch pending=%s current=%s",
            tostring(payload.mode_id), tostring(current_mode)))
        return nil
    end
    state.pending = nil -- v1.1 契约：校验通过即消费，避免重试/GM 直进复用旧阵容。
    print(string.format("[battle_v2] consumed prematch level=%d mode=%d", current_level, current_mode))
    return payload
end

function BattleV2_ResolveHeroNpcIds(cfg)
    local payload = BattleV2_State.prematch
    if type(payload) == "table" then
        local bot = type(payload.bot) == "table" and payload.bot or {}
        local own = BattleV2_ReadHeroList(payload.heroes or payload.own_heroes, cfg.unit_count)
        local enemy = BattleV2_ReadHeroList(bot.heroes or payload.enemy_heroes, cfg.unit_count)
        if own ~= nil and enemy ~= nil then
            print("[battle_v2] 使用 PreMatch_State 双方阵容")
            return own, enemy
        end
    end
    return cfg.own_hero_npc_ids, cfg.enemy_hero_npc_ids
end

function BattleV2_InjectPreMatchCards(payload)
    if type(payload) ~= "table" then return 0 end
    local count = 0
    for _, skill_id in ipairs(payload.player_cards or {}) do
        if SkillCard_Add ~= nil and SkillCard_Add(skill_id, 1) == true then count = count + 1 end
    end
    print("[battle_v2] prematch player cards injected=" .. tostring(count))
    return count
end

local function BattleV2_GetSocketSkills(payload, npc_id)
    local loadout = type(payload) == "table" and payload.skill_loadout or nil
    if type(loadout) ~= "table" then return nil end
    return loadout[npc_id] or loadout[tostring(npc_id)]
end

function BattleV2_ApplyOwnSkillLoadout(unit, npc_id)
    local payload = BattleV2_State.prematch
    if type(payload) ~= "table" then return true end
    local socket_skills = BattleV2_GetSocketSkills(payload, npc_id)
    if type(socket_skills) ~= "table" or #socket_skills ~= 2 then
        print("[battle_v2] invalid socket loadout npc=" .. tostring(npc_id))
        return false
    end

    local combined, seen = {}, {}
    for _, skill_id in ipairs(unit.skill_ids or {}) do
        if skill_id ~= nil and skill_id > 0 and not seen[skill_id] then
            seen[skill_id] = true
            combined[#combined + 1] = skill_id
        end
    end
    for _, skill_id in ipairs(socket_skills) do
        skill_id = tonumber(skill_id)
        if skill_id ~= nil and skill_id > 0 and not seen[skill_id] then
            seen[skill_id] = true
            combined[#combined + 1] = skill_id
        end
    end
    if #combined ~= 3 then
        print(string.format("[battle_v2] skill loadout count mismatch npc=%d count=%d", npc_id, #combined))
        return false
    end

    if SkillActive_UnregisterUnit ~= nil then SkillActive_UnregisterUnit(unit.handle) end
    unit.skill_ids = combined
    if SkillActive_RegisterUnit ~= nil then SkillActive_RegisterUnit(unit.handle, unit.skill_ids) end
    local timers = SkillActive_State and SkillActive_State.timers and SkillActive_State.timers[unit.handle] or {}
    print(string.format("[battle_v2] scheduler loadout npc=%d registered=%d active_timers=%d",
        npc_id, #unit.skill_ids, #(timers or {})))
    return #(timers or {}) == #unit.skill_ids
end

function BattleV2_Abort(reason)
    print("[battle_v2] 启动失败: " .. tostring(reason))
    BattleV2_Stop()
    if Occupy_Reset ~= nil then Occupy_Reset() end
    if Battle_OnFailed ~= nil then Battle_OnFailed(reason) end
    return false
end

function BattleV2_Start()
    BattleV2_Reset()
    BattleV2_State.prematch = BattleV2_ConsumePreMatch()
    local cfg = BattleV2_LoadConfig()
    if cfg == nil then return false end
    BattleV2_State.config = cfg
    BattleV2_State.active = true
    BattleV2_State.time_left = cfg.battle_time
    BattleV2_RegisterHooks()
    BattleV2_InjectPreMatchCards(BattleV2_State.prematch)

    if Occupy_Init == nil or not Occupy_Init() then
        return BattleV2_Abort("v2_occupy_init_failed")
    end

    if BattleV2_IsChallengeMode() then
        local own_camp = Unit_Spawn(cfg.camp_npc_id, cfg.own_camp_cell.row, cfg.own_camp_cell.col, cfg.unit_level)
        local enemy_camp = Enemy_SpawnFromNpc(cfg.camp_npc_id, cfg.unit_level,
            cfg.enemy_camp_cell.row, cfg.enemy_camp_cell.col, cfg.enemy_difficulty)
        if own_camp == nil or enemy_camp == nil then return BattleV2_Abort("v2_camp_spawn_failed") end
        BattleV2_State.own_camp_handle = own_camp.handle
        BattleV2_State.enemy_camp_handle = enemy_camp.handle
        BattleV2_MakeEnemyCampStatic(enemy_camp)
    end

    local own_hero_npc_ids, enemy_hero_npc_ids = BattleV2_ResolveHeroNpcIds(cfg)
    for index = 1, cfg.unit_count do
        local own_npc_id = own_hero_npc_ids[index]
        local enemy_npc_id = enemy_hero_npc_ids[index]
        local own_cell = cfg.own_spawn_cells[index]
        local enemy_cell = cfg.enemy_spawn_cells[index]
        local own_unit = Unit_Spawn(own_npc_id, own_cell.row, own_cell.col, cfg.unit_level)
        local enemy_unit = Enemy_SpawnFromNpc(enemy_npc_id, cfg.unit_level,
            enemy_cell.row, enemy_cell.col, cfg.enemy_difficulty)
        if own_unit == nil or enemy_unit == nil then return BattleV2_Abort("v2_hero_spawn_failed") end
        if not BattleV2_ApplyOwnSkillLoadout(own_unit, own_npc_id) then
            return BattleV2_Abort("v2_skill_loadout_failed")
        end
        if not BattleV2_ApplyEnemyMoveSpeed(enemy_unit, enemy_npc_id) then
            return BattleV2_Abort("v2_enemy_speed_config_failed")
        end
        BattleV2_State.own_hero_handles[#BattleV2_State.own_hero_handles + 1] = own_unit.handle
        BattleV2_State.enemy_hero_handles[#BattleV2_State.enemy_hero_handles + 1] = enemy_unit.handle
        if BattleV2_IsCoreMode() then
            if Order_InitOwnHero == nil or not Order_InitOwnHero(own_unit, index)
                or Order_InitEnemyHero == nil or not Order_InitEnemyHero(enemy_unit, index) then
                return BattleV2_Abort("v2_order_init_failed")
            end
        end
    end

    -- 挑战模式保留 MVP0 的营帐目标；核心模式没有营帐，不改基地目标。
    if BattleV2_IsChallengeMode() and GridState_State ~= nil then
        GridState_State.base_rows = { cfg.own_camp_cell.row }
        GridState_State.own_base_col = cfg.own_camp_cell.col
    end
    Battle_ShowRightBase = false
    Battle_State.phase = "Preparation"
    Event_Emit("BattleStateChanged", "Preparation")
    Event_Emit("BattleV2Started", Battle_State.level_id)
    local mode_name = BattleV2_IsCoreMode() and "core" or "challenge"
    if BattleV2_IsCoreMode() then
        BattleV2_State.prep_time_left = cfg.prep_time
        BattleV2_State.prep_timer_id = Timer_Every(cfg.timer_tick, BattleV2_PrepTick)
        if Shop_CoreSetVisible ~= nil then Shop_CoreSetVisible(true) end
        print(string.format("[battle_v2] spawned mode=%s units=%d per side; prep %.1fs",
            mode_name, cfg.unit_count, cfg.prep_time))
    else
        -- mode 5 保留原 3s 预启动，不进入核心备战分支。
        BattleV2_State.delay_timer_id = Timer_After(cfg.prestart_delay, BattleV2_BeginCombat)
        print(string.format("[battle_v2] spawned mode=%s units=%d per side camps=%s; combat in %.1fs",
            mode_name, cfg.unit_count, tostring(BattleV2_IsChallengeMode()), cfg.prestart_delay))
    end
    return true
end

function BattleV2_PrepTick()
    if not BattleV2_State.active or not BattleV2_IsCoreMode()
        or Battle_State == nil or Battle_State.phase ~= "Preparation" then return end
    local cfg = BattleV2_State.config
    BattleV2_State.prep_time_left = math.max(0, BattleV2_State.prep_time_left - cfg.timer_tick)
    Event_Emit("BattleV2PrepTick", BattleV2_State.prep_time_left)
    if BattleV2_State.prep_time_left <= 0 then BattleV2_StartEarly() end
end

function BattleV2_StartEarly()
    if not BattleV2_State.active or not BattleV2_IsCoreMode()
        or Battle_State == nil or Battle_State.phase ~= "Preparation" then return false end
    BattleV2_CancelTimer(BattleV2_State.prep_timer_id)
    BattleV2_State.prep_timer_id = 0
    BattleV2_State.prep_time_left = 0
    BattleV2_BeginCombat()
    return Battle_State ~= nil and Battle_State.phase == "WaveActive"
end

function BattleV2_BeginCombat()
    if not BattleV2_State.active or Battle_State == nil or Battle_State.phase ~= "Preparation" then return end
    local cfg = BattleV2_State.config
    if cfg == nil then return end
    if BattleV2_IsCoreMode() then
        BattleV2_CancelTimer(BattleV2_State.prep_timer_id)
        BattleV2_State.prep_timer_id = 0
        BattleV2_State.prep_time_left = 0
        if Shop_CoreSetVisible ~= nil then Shop_CoreSetVisible(false) end
        if Drag_ResetAll ~= nil then Drag_ResetAll() end
        local ok, handles = false, {}
        if Order_SpawnAttachedSquads ~= nil then ok, handles = Order_SpawnAttachedSquads() end
        if not ok then return BattleV2_Abort("v2_squad_spawn_failed") end
        BattleV2_State.own_squad_handles = handles or {}
    end
    BattleV2_State.delay_timer_id = 0
    BattleV2_State.time_left = cfg.battle_time
    Battle_State.phase = "WaveActive"
    Event_Emit("BattleStateChanged", "WaveActive")
    Event_Emit("BattleV2CombatStarted", cfg.battle_time)
    BattleV2_State.battle_timer_id = Timer_Every(cfg.timer_tick, BattleV2_Tick)
    BattleV2_State.move_timer_id = Timer_Every(cfg.move_interval, BattleV2_AdvanceOwnUnits)
    BattleV2_AdvanceOwnUnits()
    print(string.format("[battle_v2] combat started time=%.1fs", cfg.battle_time))
end

function BattleV2_DistanceSq(row_a, col_a, row_b, col_b)
    local dr = row_a - row_b
    local dc = col_a - col_b
    return dr * dr + dc * dc
end

function BattleV2_FindNearestEnemy(unit)
    if unit == nil or Enemy_GetAllAlive == nil then return nil, nil, nil end
    local unit_row, unit_col = unit.row, unit.col
    if Unit_GetCurrentCell ~= nil then
        local current_row, current_col = Unit_GetCurrentCell(unit.handle)
        if current_row ~= nil then unit_row, unit_col = current_row, current_col end
    end
    local best, best_row, best_col, best_dist = nil, nil, nil, nil
    for _, enemy in ipairs(Enemy_GetAllAlive()) do
        local enemy_row, enemy_col = enemy.row, enemy.col
        if Enemy_CurrentCell ~= nil then enemy_row, enemy_col = Enemy_CurrentCell(enemy) end
        local dist = BattleV2_DistanceSq(unit_row, unit_col, enemy_row, enemy_col)
        if best_dist == nil or dist < best_dist then
            best, best_row, best_col, best_dist = enemy, enemy_row, enemy_col, dist
        end
    end
    return best, best_row, best_col
end

function BattleV2_UnitCanAttack(unit, enemy)
    return Attack_TargetInRange ~= nil and Attack_TargetInRange(unit, enemy)
end

function BattleV2_TryOwnUnitStep(unit, target_row, target_col)
    local row, col = unit.row, unit.col
    local candidates = {}
    if target_row ~= row then
        candidates[#candidates + 1] = { row = row + ((target_row > row) and 1 or -1), col = col }
    end
    if target_col ~= col then
        candidates[#candidates + 1] = { row = row, col = col + ((target_col > col) and 1 or -1) }
    end
    if target_col == col then
        candidates[#candidates + 1] = { row = row, col = col - 1 }
        candidates[#candidates + 1] = { row = row, col = col + 1 }
    end

    local rows = GridState_State and GridState_State.rows or 0
    local cols = GridState_State and GridState_State.cols or 0
    for _, cell in ipairs(candidates) do
        local in_bounds = cell.row >= 1 and cell.row <= rows and cell.col >= 1 and cell.col <= cols
        if in_bounds and Unit_IsAreaFree ~= nil and Unit_IsAreaFree(cell.row, cell.col, unit.width, unit.height) then
            return Unit_WalkTo(unit.handle, cell.row, cell.col)
        end
    end
    return false
end

function BattleV2_AdvanceOwnUnits()
    if not BattleV2_State.active or Battle_State == nil or Battle_State.phase ~= "WaveActive" then return end
    local handles = BattleV2_State.own_hero_handles
    if BattleV2_IsCoreMode() then
        handles = {}
        for _, handle in ipairs(BattleV2_State.own_hero_handles or {}) do handles[#handles + 1] = handle end
        for _, handle in ipairs(BattleV2_State.own_squad_handles or {}) do handles[#handles + 1] = handle end
    end
    for _, handle in ipairs(handles) do
        local unit = Unit_GetByHandle ~= nil and Unit_GetByHandle(handle) or nil
        if unit ~= nil and unit.hp > 0 and unit.state ~= "die" and not unit.moving then
            if BattleV2_IsCoreMode() then
                local target_row, target_col = nil, nil
                if Order_GetMoveGoal ~= nil then target_row, target_col = Order_GetMoveGoal(unit) end
                if target_row ~= nil and target_col ~= nil then
                    BattleV2_TryOwnUnitStep(unit, target_row, target_col)
                end
            else
                -- mode 5 原推进路径保持原样。
                local enemy, target_row, target_col = BattleV2_FindNearestEnemy(unit)
                if enemy ~= nil and not BattleV2_UnitCanAttack(unit, enemy) then
                    BattleV2_TryOwnUnitStep(unit, target_row, target_col)
                end
            end
        end
    end
end

function BattleV2_CountAliveHeroes(side)
    local handles = side == "own" and BattleV2_State.own_hero_handles or BattleV2_State.enemy_hero_handles
    local count = 0
    for _, handle in ipairs(handles or {}) do
        local unit
        if side == "own" then
            unit = Unit_GetByHandle ~= nil and Unit_GetByHandle(handle) or nil
        else
            unit = Enemy_GetByHandle ~= nil and Enemy_GetByHandle(handle) or nil
        end
        if unit ~= nil and unit.is_hero == true and (unit.hp or 0) > 0 and unit.state ~= "die" then
            count = count + 1
        end
    end
    return count
end

function BattleV2_GetSurvivingHpTotal(side)
    local total = 0
    local units = side == "own"
        and (Unit_State and Unit_State.unit_by_handle or {})
        or (Enemy_State and Enemy_State.enemy_by_handle or {})
    for _, unit in pairs(units) do
        if unit ~= nil and (unit.hp or 0) > 0 and unit.state ~= "die" then
            total = total + (unit.hp or 0)
        end
    end
    return total
end

function BattleV2_ResolveCoreOutcome(reason)
    local own_score, enemy_score = 0, 0
    if Occupy_GetScore ~= nil then own_score, enemy_score = Occupy_GetScore() end
    local own_heroes = BattleV2_CountAliveHeroes("own")
    local enemy_heroes = BattleV2_CountAliveHeroes("enemy")
    local own_value = BattleV2_GetSurvivingHpTotal("own")
    local enemy_value = BattleV2_GetSurvivingHpTotal("enemy")
    local outcome = "draw"
    local decided_by = "draw"

    if own_score ~= enemy_score then
        outcome = own_score > enemy_score and "own" or "enemy"
        decided_by = "occupy"
    elseif own_heroes ~= enemy_heroes then
        outcome = own_heroes > enemy_heroes and "own" or "enemy"
        decided_by = "alive_heroes"
    elseif math.abs(own_value - enemy_value) > 0.001 then
        outcome = own_value > enemy_value and "own" or "enemy"
        decided_by = "surviving_hp"
    end

    print(string.format(
        "[battle_v2] core resolve reason=%s outcome=%s by=%s occupy=%d:%d heroes=%d:%d hp=%.1f:%.1f",
        tostring(reason), outcome, decided_by, own_score, enemy_score,
        own_heroes, enemy_heroes, own_value, enemy_value))
    return outcome
end

function BattleV2_RestoreSpeedBeforeSettle()
    if Battle_State ~= nil then Battle_State.paused = false end
    if Battle_SetSpeed ~= nil then
        Battle_SetSpeed(1)
    elseif Battle_SetTimeScale ~= nil then
        Battle_SetTimeScale(1)
    end
end

function BattleV2_Settle(outcome, reason)
    if not BattleV2_State.active then return end
    BattleV2_RestoreSpeedBeforeSettle()
    BattleV2_Stop()
    if outcome == "own" then
        if Battle_OnVictory ~= nil then Battle_OnVictory() end
    elseif outcome == "enemy" then
        if Battle_OnFailed ~= nil then Battle_OnFailed(reason or "v2_core_lose") end
    else
        if Battle_OnDraw ~= nil then
            Battle_OnDraw(reason or "v2_core_draw")
        elseif Battle_OnFailed ~= nil then
            Battle_OnFailed(reason or "v2_core_draw_unsupported")
        end
    end
end

function BattleV2_EvaluateElimination()
    BattleV2_State.elimination_timer_id = 0
    if not BattleV2_State.active or not BattleV2_IsCoreMode() then return end
    local own_alive = BattleV2_CountAliveHeroes("own")
    local enemy_alive = BattleV2_CountAliveHeroes("enemy")
    if own_alive > 0 and enemy_alive > 0 then
        if BattleV2_GetTimeLeft() <= 0 then BattleV2_OnTimeUp() end
        return
    end
    if own_alive == 0 and enemy_alive == 0 then
        BattleV2_Settle(BattleV2_ResolveCoreOutcome("simultaneous_elimination"), "v2_core_simultaneous_elimination")
    elseif enemy_alive == 0 then
        BattleV2_Settle("own", "v2_core_enemy_eliminated")
    else
        BattleV2_Settle("enemy", "v2_core_own_eliminated")
    end
end

function BattleV2_ScheduleEliminationCheck()
    if not BattleV2_State.active or not BattleV2_IsCoreMode() then return end
    if BattleV2_State.elimination_timer_id ~= nil and BattleV2_State.elimination_timer_id ~= 0 then return end
    if Timer_After ~= nil then
        BattleV2_State.elimination_timer_id = Timer_After(0, function()
            if not BattleV2_State.active then
                BattleV2_State.elimination_timer_id = 0
                return
            end
            BattleV2_State.elimination_timer_id = Timer_After(0, BattleV2_EvaluateElimination)
        end)
    else
        BattleV2_EvaluateElimination()
    end
end

function BattleV2_Tick()
    if not BattleV2_State.active or Battle_State == nil or Battle_State.phase ~= "WaveActive" then return end
    local cfg = BattleV2_State.config
    BattleV2_State.time_left = math.max(0, BattleV2_State.time_left - cfg.timer_tick)
    Event_Emit("BattleV2Tick", BattleV2_State.time_left)
    if BattleV2_State.time_left <= 0 then
        local elimination_pending = BattleV2_IsCoreMode()
            and BattleV2_State.elimination_timer_id ~= nil
            and BattleV2_State.elimination_timer_id ~= 0
        if not elimination_pending then BattleV2_OnTimeUp() end
    end
end

function BattleV2_GetCampHpPct(side)
    local hp, max_hp = 0, 0
    if side == "own" then
        local camp = Unit_GetByHandle ~= nil and Unit_GetByHandle(BattleV2_State.own_camp_handle) or nil
        if camp ~= nil then hp, max_hp = camp.hp or 0, camp.max_hp or 0 end
    else
        local camp = Enemy_GetByHandle ~= nil and Enemy_GetByHandle(BattleV2_State.enemy_camp_handle) or nil
        if camp ~= nil then hp, max_hp = camp.hp or 0, camp.max_hp or 0 end
    end
    if max_hp <= 0 then return 0 end
    return hp / max_hp
end

-- 营帐死亡动画依赖 Timer_After 延迟销毁；结算会立即冻结 Lua timer。
-- 在进入胜负结算前直接销毁视觉 handle，避免死亡营帐停在最后一帧。
function BattleV2_HideCampVisual(side)
    local handle = side == "enemy"
        and BattleV2_State.enemy_camp_handle
        or BattleV2_State.own_camp_handle
    if handle ~= nil and handle ~= 0 and Battle_DestroyUnit ~= nil then
        Battle_DestroyUnit(handle)
    end
end

function BattleV2_OnCampDestroyed(side)
    if not BattleV2_State.active or not BattleV2_IsChallengeMode() then return end
    BattleV2_HideCampVisual(side)
    print("[battle_v2] camp destroyed side=" .. tostring(side))
    if side == "enemy" then
        BattleV2_Settle("own", "v2_enemy_camp_destroyed")
    else
        BattleV2_Settle("enemy", "v2_own_camp_destroyed")
    end
end

function BattleV2_OnTimeUp()
    if not BattleV2_State.active then return end
    if BattleV2_IsCoreMode() then
        BattleV2_Settle(BattleV2_ResolveCoreOutcome("time_up"), "v2_core_time_up")
        return
    end
    local own_pct = BattleV2_GetCampHpPct("own")
    local enemy_pct = BattleV2_GetCampHpPct("enemy")
    -- 同百分比沿用 challenge_manager 先例，玩家侧胜，保证结算有唯一出口。
    local player_win = own_pct >= enemy_pct
    print(string.format("[battle_v2] time up own=%.3f enemy=%.3f player_win=%s",
        own_pct, enemy_pct, tostring(player_win)))
    if player_win then
        BattleV2_Settle("own", "v2_time_up_hp_win")
    else
        BattleV2_Settle("enemy", "v2_time_up_hp_lose")
    end
end

function BattleV2_GetTimeLeft()
    return math.max(0, BattleV2_State.time_left or 0)
end

function BattleV2_GetPrepTimeLeft()
    return math.max(0, BattleV2_State.prep_time_left or 0)
end

function BattleV2_IsCorePreparation()
    return BattleV2_State.active == true and BattleV2_IsCoreMode()
        and Battle_State ~= nil and Battle_State.phase == "Preparation"
end

function BattleV2_GetElapsedTime()
    local cfg = BattleV2_State.config
    if cfg == nil then return 0 end
    return math.max(0, (cfg.battle_time or 0) - BattleV2_GetTimeLeft())
end

function BattleV2_CanFastForward()
    local cfg = BattleV2_State.config
    if not BattleV2_State.active or cfg == nil or BattleV2_State.fast_forwarding then return false end
    if Battle_State == nil or Battle_State.phase ~= "WaveActive" then return false end
    return BattleV2_GetElapsedTime() >= (cfg.fast_forward_unlock_seconds or 0)
end

function BattleV2_StartFastForward()
    if not BattleV2_CanFastForward() then return false end
    BattleV2_State.fast_forwarding = true
    local scale = BattleV2_State.config.fast_forward_scale
    if Battle_SetSpeed ~= nil then
        Battle_SetSpeed(scale)
    elseif Battle_SetTimeScale ~= nil then
        Battle_SetTimeScale(scale)
    end
    Event_Emit("BattleV2FastForwardStarted", scale)
    print(string.format("[battle_v2] fast forward scale=%.1f", scale))
    return true
end

function BattleV2_IsFastForwarding()
    return BattleV2_State.fast_forwarding == true
end
