MatchView_State = MatchView_State or {
    active = false,
    projection_enabled = true,
    viewer_side = "own",
    handles = {},
    handle_keys = {},
    last_event_seq = 0,
    warning_count = 0,
    projectile_hits = 0,
    sprite_keys = {},
    squad_visual_reflow_ms = 0,
    squad_visual_refill_fade_ms = 0,
    squad_visual_death_hold_ms = 0,
}

local MATCH_VIEW_SIDES = { "enemy", "own" }
local MATCH_VIEW_TEAM = {
    own = 0,
    enemy = 1,
}

local MATCH_VIEW_FORMAL_STATE = {
    idle_down = "idle_down",
    combat_idle = "combat_idle",
    combat_idle_left = "combat_idle_left",
    walk = "walk",
    walk_left = "walk_left",
    walk_up = "walk_up",
    walk_down = "walk_down",
    attack = "attack",
    attack_left = "attack_left",
    die = "die",
    die_left = "die_left",
}

local function match_view_warn(code, detail)
    MatchView_State.warning_count =
        MatchView_State.warning_count + 1
    print(
        "[match_view] warning:"
            .. tostring(code)
            .. ":"
            .. tostring(detail or ""))
end

local function match_view_key(kind, side_id, entity_id)
    return tostring(kind)
        .. ":"
        .. tostring(side_id)
        .. ":"
        .. tostring(entity_id)
end

local function match_view_unit_entity_id(
        side_id, slot_index)
    return (side_id == "own" and 1000 or 2000)
        + slot_index
end

local function match_view_unit_key(
        side_id, entity_id)
    return match_view_key(
        "unit", side_id, entity_id)
end

local function match_view_building_key(
        side_id, building_id)
    return match_view_key(
        "building", side_id, building_id)
end

local function match_view_find_snapshot_hero(
        side, hero_id)
    if type(side) ~= "table"
            or type(side.heroes) ~= "table" then
        return nil
    end
    for index = 1, #side.heroes do
        local hero = side.heroes[index]
        if hero.hero_id == hero_id then
            return hero
        end
    end
    return nil
end

local function match_view_find_live_slot(
        match, side_id, slot_index)
    if type(match) ~= "table"
            or type(match.sides) ~= "table"
            or type(match.sides[side_id]) ~= "table"
            or type(match.sides[side_id].slots)
                ~= "table" then
        return nil
    end
    return match.sides[side_id]
        .slots[slot_index]
end

local function match_view_find_live_hero(
        match, side_id, slot_index)
    local slot = match_view_find_live_slot(
        match, side_id, slot_index)
    if slot == nil or slot.hero_id == 0 then
        return nil, slot
    end
    return match.sides[side_id]
        .hero_by_id[slot.hero_id],
        slot
end

local function match_view_sprite_key(npc_id)
    local cached =
        MatchView_State.sprite_keys[npc_id]
    if cached ~= nil then
        return cached
    end
    local bridge = CS
        and CS.HeroDefense
        and CS.HeroDefense.Config
        and CS.HeroDefense.Config.ConfigBridge
        or nil
    local row = bridge ~= nil
        and bridge.GetTableInfo(
            "npc", "id", tostring(npc_id))
        or nil
    local key = Row_GetString ~= nil
        and Row_GetString(row, "sprite_key", "")
        or ""
    MatchView_State.sprite_keys[npc_id] = key
    return key
end

local function match_view_register(key, record)
    MatchView_State.handles[key] = record
    MatchView_State.handle_keys[
        tostring(record.handle)] = key
end

local function match_view_forget(key, destroy)
    local record = MatchView_State.handles[key]
    if record == nil then
        return
    end
    MatchView_State.handles[key] = nil
    MatchView_State.handle_keys[
        tostring(record.handle)] = nil
    if destroy and Battle_DestroyUnit ~= nil then
        Battle_DestroyUnit(record.handle)
    end
end

local function match_view_set_position(
        record, row, col)
    if record == nil
            or type(row) ~= "number"
            or type(col) ~= "number" then
        return
    end
    record.row = row
    record.col = col
    if Battle_CellToWorldX == nil
            or Battle_CellToWorldY == nil
            or Battle_SetWorldPosition == nil then
        return
    end
    Battle_SetWorldPosition(
        record.handle,
        Battle_CellToWorldX(row, col),
        Battle_CellToWorldY(row, col))
end

local function match_view_set_facing(
        record, face_right, update_horizontal)
    if record == nil then
        return
    end
    if update_horizontal ~= false then
        record.last_horizontal =
            face_right and "right" or "left"
    end
    if Battle_SetUnitFacing ~= nil then
        Battle_SetUnitFacing(
            record.handle, face_right)
    end
end

local function match_view_is_horizontal_state(state)
    return state == "combat_idle"
        or state == "combat_idle_left"
        or state == "walk"
        or state == "walk_left"
        or state == "attack"
        or state == "attack_left"
        or state == "die"
        or state == "die_left"
end

local function match_view_face_right_for_state(state)
    return state == "combat_idle"
        or state == "walk"
        or state == "attack"
        or state == "die"
end

local function match_view_state_facing(state, fallback)
    if state == "idle_down"
            or state == "walk_down" then
        return "down"
    end
    if state == "walk_up" then
        return "up"
    end
    if match_view_is_horizontal_state(state) then
        return match_view_face_right_for_state(state)
            and "right" or "left"
    end
    return fallback or "down"
end

local function match_view_combat_state(record)
    return record.last_horizontal == "left"
        and "combat_idle_left" or "combat_idle"
end

local function match_view_troop_death_state(record)
    return record.last_horizontal == "left"
        and "die_left" or "die"
end

local function match_view_play_state(
        record, state, speed_mult, include_squad)
    if record == nil
            or MATCH_VIEW_FORMAL_STATE[state] == nil then
        match_view_warn("state_invalid", tostring(state))
        return false
    end
    local speed = type(speed_mult) == "number"
            and speed_mult > 0
        and speed_mult or 1
    if match_view_is_horizontal_state(state) then
        match_view_set_facing(
            record,
            match_view_face_right_for_state(state),
            true)
    end
    if Battle_PlayAnim ~= nil then
        Battle_PlayAnim(record.handle, state, speed)
    end
    if include_squad ~= false
            and record.squad_bound
            and Battle_SquadPlayState ~= nil then
        local played = Battle_SquadPlayState(
            record.handle, state, speed)
        if not played then
            record.squad_bound = false
            match_view_warn("squad_state_failed", record.key)
        end
    end
    record.semantic = state
    record.visual_facing = match_view_state_facing(
        state, record.visual_facing)
    return true
end

local function match_view_visual_count(match, troop_count)
    if Match_TroopVisualCount == nil then
        return nil, "troop_visual_api_missing"
    end
    return Match_TroopVisualCount(match.config, troop_count)
end

local function match_view_set_formation(
        record, visual_count, facing, reflow_ms)
    if record == nil then
        return false
    end
    record.visual_count = visual_count
    record.visual_facing = facing
    if not record.squad_bound
            or Battle_SquadSetFormation == nil then
        return true
    end
    local formed = Battle_SquadSetFormation(
        record.handle,
        visual_count,
        facing,
        reflow_ms)
    if not formed then
        record.squad_bound = false
        match_view_warn("squad_formation_failed", record.key)
    end
    return formed
end

local function match_view_apply_troop_count(
        record, troop_count, visual_count,
        source_direction, death_state, is_prep)
    if record == nil then
        return false
    end
    if type(troop_count) ~= "number"
            or troop_count < 0
            or type(visual_count) ~= "number"
            or visual_count < 0 then
        match_view_warn(
            "troop_count_payload_invalid",
            tostring(record.key))
        return false
    end
    troop_count = math.floor(troop_count)
    visual_count = math.floor(visual_count)
    local old_visual_count = record.visual_count or 0
    if visual_count < old_visual_count then
        if is_prep then
            match_view_set_formation(
                record,
                visual_count,
                "down",
                MatchView_State.squad_visual_reflow_ms)
        elseif record.squad_bound
                and Battle_SquadApplyCasualties ~= nil then
            local applied = Battle_SquadApplyCasualties(
                record.handle,
                visual_count,
                old_visual_count - visual_count,
                source_direction or "none",
                death_state or match_view_troop_death_state(record),
                MatchView_State.squad_visual_reflow_ms,
                MatchView_State.squad_visual_death_hold_ms)
            if not applied then
                record.squad_bound = false
                match_view_warn("squad_casualty_failed", record.key)
            end
            record.visual_count = visual_count
        else
            record.visual_count = visual_count
        end
    elseif visual_count > old_visual_count then
        if record.squad_bound
                and Battle_SquadRefill ~= nil then
            local refill_state = is_prep
                and "idle_down"
                or match_view_combat_state(record)
            local refilled = Battle_SquadRefill(
                record.handle,
                visual_count,
                MatchView_State.squad_visual_refill_fade_ms,
                refill_state)
            if not refilled then
                record.squad_bound = false
                match_view_warn("squad_refill_failed", record.key)
            end
        end
        record.visual_count = visual_count
    else
        record.visual_count = visual_count
    end
    record.troop_count = troop_count
    return true
end

local function match_view_game_config_positive(key)
    local bridge = CS
        and CS.HeroDefense
        and CS.HeroDefense.Config
        and CS.HeroDefense.Config.ConfigBridge
        or nil
    if bridge == nil or Row_GetInt == nil then
        return nil
    end
    local row = bridge.GetTableInfo("GameConfig", "key", key)
    local value = Row_GetInt(row, "value", 0)
    return type(value) == "number" and value > 0
        and value or nil
end

local function match_view_load_presentation_config()
    local reflow_ms = match_view_game_config_positive(
        "squad_visual_reflow_ms")
    local refill_fade_ms = match_view_game_config_positive(
        "squad_visual_refill_fade_ms")
    local death_hold_ms = match_view_game_config_positive(
        "squad_visual_death_hold_ms")
    if reflow_ms == nil
            or refill_fade_ms == nil
            or death_hold_ms == nil then
        return false, "view_presentation_config_invalid"
    end
    MatchView_State.squad_visual_reflow_ms = reflow_ms
    MatchView_State.squad_visual_refill_fade_ms = refill_fade_ms
    MatchView_State.squad_visual_death_hold_ms = death_hold_ms
    return true
end

local function match_view_spawn_building(
        side_id, building)
    local key = match_view_building_key(
        side_id, building.building_id)
    local existing =
        MatchView_State.handles[key]
    if existing ~= nil then
        return existing
    end
    if Battle_SpawnUnitForTeam == nil then
        match_view_warn(
            "spawn_bridge_missing", key)
        return nil
    end
    local handle = Battle_SpawnUnitForTeam(
        building.npc_id,
        building.row,
        building.col,
        MATCH_VIEW_TEAM[side_id])
    if handle == nil or handle == 0 then
        match_view_warn("spawn_failed", key)
        return nil
    end
    local record = {
        key = key,
        kind = "building",
        side = side_id,
        entity_id = building.building_id,
        npc_id = building.npc_id,
        handle = handle,
        row = building.row,
        col = building.col,
        destroyed = false,
    }
    match_view_register(key, record)
    local sprite_key =
        match_view_sprite_key(building.npc_id)
    if Battle_SetSprite ~= nil
            and sprite_key ~= "" then
        Battle_SetSprite(handle, sprite_key)
    end
    if Battle_SetUnitStatusBarMode ~= nil then
        Battle_SetUnitStatusBarMode(
            handle, "single")
    end
    if Battle_SetUnitStatusBars ~= nil then
        local pct = building.max_hp_fp > 0
            and building.hp_fp
                / building.max_hp_fp
            or 0
        Battle_SetUnitStatusBars(
            handle, pct, 0)
    end
    match_view_set_facing(
        record,
        side_id == "own",
        true)
    if Battle_PlayAnim ~= nil then
        Battle_PlayAnim(handle, "idle", 1)
    end
    return record
end

local function match_view_spawn_unit(
        match, side_id, side, slot)
    local key = match_view_unit_key(
        side_id, slot.entity_id)
    local hero = match_view_find_snapshot_hero(
        side, slot.hero_id)
    if hero == nil then
        match_view_warn(
            "snapshot_hero_missing", key)
        return nil
    end
    local existing =
        MatchView_State.handles[key]
    if existing ~= nil
            and existing.hero_id ~= hero.hero_id then
        match_view_forget(key, true)
        existing = nil
    end
    if existing ~= nil then
        return existing
    end
    if Battle_SpawnUnitForTeam == nil then
        match_view_warn(
            "spawn_bridge_missing", key)
        return nil
    end
    local handle = Battle_SpawnUnitForTeam(
        hero.npc_id,
        slot.row,
        slot.col,
        MATCH_VIEW_TEAM[side_id])
    if handle == nil or handle == 0 then
        match_view_warn("spawn_failed", key)
        return nil
    end
    local troop = match.config.troop_by_type[
        slot.troop_type]
    local visual_count, visual_error =
        match_view_visual_count(match, slot.troop_count)
    if visual_count == nil then
        match_view_warn(
            "squad_visual_count_invalid",
            key .. ":" .. tostring(visual_error))
        visual_count = 0
    end
    local record = {
        key = key,
        kind = "unit",
        side = side_id,
        entity_id = slot.entity_id,
        slot = slot.index,
        hero_id = hero.hero_id,
        npc_id = hero.npc_id,
        handle = handle,
        row = slot.row,
        col = slot.col,
        troop_npc_id = troop ~= nil and troop.npc_id or 0,
        troop_count = slot.troop_count,
        visual_count = visual_count,
        last_horizontal =
            side_id == "own"
                and "right" or "left",
        visual_facing = "down",
        moving = false,
        hero_attack_finish_ms = nil,
        retreating_after_hero_death = false,
        retreating = false,
        retreat_arrived = false,
        squad_bound = false,
    }
    match_view_register(key, record)
    local sprite_key =
        match_view_sprite_key(hero.npc_id)
    if Battle_SetSprite ~= nil
            and sprite_key ~= "" then
        Battle_SetSprite(handle, sprite_key)
    end
    if Battle_SetUnitStatusBarMode ~= nil then
        Battle_SetUnitStatusBarMode(
            handle, "dual")
    end
    if troop == nil then
        match_view_warn("troop_config_missing", key)
    elseif Battle_SquadBind == nil then
        match_view_warn("squad_bind_bridge_missing", key)
    else
        record.squad_bound = Battle_SquadBind(
            handle,
            troop.npc_id,
            MATCH_VIEW_TEAM[side_id]) == true
        if not record.squad_bound then
            match_view_warn("squad_bind_failed", key)
        end
    end
    match_view_set_formation(record, visual_count, "down", 0)
    match_view_play_state(record, "idle_down", 1, true)
    return record
end

local function match_view_update_building(
        record, building)
    local pct = building.max_hp_fp > 0
        and building.hp_fp / building.max_hp_fp
        or 0
    if Battle_SetUnitStatusBars ~= nil then
        Battle_SetUnitStatusBars(
            record.handle, pct, 0)
    end
    local destroyed = building.hp_fp <= 0
    if destroyed ~= record.destroyed then
        record.destroyed = destroyed
        if Battle_SetAlpha ~= nil then
            Battle_SetAlpha(
                record.handle,
                destroyed and 0.42 or 1)
        end
    end
end

local function match_view_update_unit(
        match, snapshot, record, side, slot)
    local hero = match_view_find_snapshot_hero(
        side, slot.hero_id)
    if hero == nil then
        return
    end
    local hero_pct = hero.max_hp_fp > 0
        and hero.hp_fp / hero.max_hp_fp
        or 0
    local troop_cap =
        match.config.rules.slot_troop_cap
    local troop_pct = troop_cap > 0
        and slot.troop_count / troop_cap
        or 0
    if Battle_SetUnitStatusBars ~= nil then
        Battle_SetUnitStatusBars(
            record.handle,
            hero_pct,
            troop_pct)
    end
    local visual_count, visual_error =
        match_view_visual_count(match, slot.troop_count)
    if visual_count == nil then
        match_view_warn(
            "squad_visual_count_invalid",
            record.key .. ":" .. tostring(visual_error))
        return
    end
    if snapshot.phase == "round_prep" then
        if record.row ~= slot.row or record.col ~= slot.col then
            match_view_set_position(record, slot.row, slot.col)
        end
        if record.troop_count ~= slot.troop_count then
            match_view_apply_troop_count(
                record,
                slot.troop_count,
                visual_count,
                "none",
                match_view_troop_death_state(record),
                true)
        elseif record.visual_facing ~= "down" then
            match_view_set_formation(
                record,
                visual_count,
                "down",
                MatchView_State.squad_visual_reflow_ms)
        end
        record.moving = false
        record.hero_attack_finish_ms = nil
        if record.semantic ~= "idle_down" then
            match_view_play_state(record, "idle_down", 1, true)
        end
        return
    end
    if record.troop_count ~= slot.troop_count then
        match_view_apply_troop_count(
            record,
            slot.troop_count,
            visual_count,
            "none",
            match_view_troop_death_state(record),
            false)
    end
    if not record.moving
            and not record.retreating
            and record.hero_attack_finish_ms == nil
            and MATCH_VIEW_FORMAL_STATE[
                slot.facing_semantic] ~= nil
            and record.semantic ~= slot.facing_semantic then
        match_view_play_state(
            record, slot.facing_semantic, 1, true)
    end
end

function MatchView_Create(
        match, viewer_side, start_event_seq)
    MatchView_Destroy()
    local configured, config_error =
        match_view_load_presentation_config()
    if not configured then
        return false, config_error
    end
    MatchView_State.active = true
    MatchView_State.projection_enabled = true
    MatchView_State.viewer_side =
        viewer_side or "own"
    MatchView_State.last_event_seq =
        start_event_seq or 0
    MatchView_State.warning_count = 0
    MatchView_State.projectile_hits = 0
    MatchView_State.sprite_keys = {}
    return true
end

function MatchView_Destroy()
    local keys = {}
    for key, _ in pairs(
            MatchView_State.handles) do
        keys[#keys + 1] = key
    end
    table.sort(keys)
    for index = 1, #keys do
        match_view_forget(keys[index], true)
    end
    MatchView_State.active = false
    MatchView_State.handles = {}
    MatchView_State.handle_keys = {}
end

function MatchView_SetProjectionEnabled(enabled)
    MatchView_State.projection_enabled =
        enabled ~= false
end

function MatchView_Synchronize(match, snapshot)
    if type(match) ~= "table"
            or type(snapshot) ~= "table" then
        return false, "view_snapshot_invalid"
    end
    MatchView_State.last_event_seq =
        match.event_seq or 0
    return MatchView_Project(match, snapshot)
end

function MatchView_Project(match, snapshot)
    if not MatchView_State.active
            or not MatchView_State
                .projection_enabled then
        return true
    end
    if type(match) ~= "table"
            or type(snapshot) ~= "table"
            or type(snapshot.sides) ~= "table" then
        return false, "view_snapshot_invalid"
    end
    local wanted = {}
    for side_index = 1, #MATCH_VIEW_SIDES do
        local side_id =
            MATCH_VIEW_SIDES[side_index]
        local side = snapshot.sides[side_id]
        if type(side) == "table" then
            local fortifications =
                side.fortifications
            local ordered = fortifications
                and fortifications.ordered
                or {}
            for index = 1, #ordered do
                local building = ordered[index]
                local key =
                    match_view_building_key(
                        side_id,
                        building.building_id)
                local record =
                    match_view_spawn_building(
                        side_id, building)
                if record ~= nil then
                    wanted[key] = true
                    match_view_update_building(
                        record, building)
                end
            end

            local slots = side.slots or {}
            for index = 1, #slots do
                local slot = slots[index]
                if slot.hero_id ~= nil
                        and slot.hero_id ~= 0
                        and slot.row > 0
                        and slot.col > 0 then
                    local key =
                        match_view_unit_key(
                            side_id,
                            slot.entity_id)
                    local record =
                        match_view_spawn_unit(
                            match,
                            side_id,
                            side,
                            slot)
                    if record ~= nil then
                        wanted[key] = true
                        match_view_update_unit(
                            match,
                            snapshot,
                            record,
                            side,
                            slot)
                    end
                end
            end
        end
    end

    local remove = {}
    for key, record in pairs(
            MatchView_State.handles) do
        if not wanted[key]
                and not record.retreating then
            remove[#remove + 1] = key
        end
    end
    table.sort(remove)
    for index = 1, #remove do
        match_view_forget(remove[index], true)
    end
    return true
end

local function match_view_event_record(event)
    if event.side ~= "own"
            and event.side ~= "enemy" then
        return nil
    end
    local entity_id =
        event.payload
        and event.payload.entity_id
        or match_view_unit_entity_id(
            event.side, event.slot or 0)
    return MatchView_State.handles[
        match_view_unit_key(
            event.side, entity_id)]
end

local function match_view_move_event(
        match, event)
    local record =
        match_view_event_record(event)
    local payload = event.payload or {}
    if record == nil then
        match_view_warn(
            "move_view_missing",
            event.side .. ":" .. tostring(
                event.slot))
        return
    end
    local slot = match_view_find_live_slot(
        match, event.side, event.slot)
    local speed = 1
    if slot ~= nil then
        local troop =
            match.config.troop_by_type[
                slot.troop_type]
        if troop ~= nil then
            speed = math.max(
                0.1,
                troop.move_speed_milli / 1000)
        end
    end
    if Battle_UnitWalkPath ~= nil then
        Battle_UnitWalkPath(
            record.handle,
            tostring(payload.row)
                .. ","
                .. tostring(payload.col),
            speed)
    end
    record.row = payload.row
    record.col = payload.col
    record.moving = true
    match_view_play_state(record, payload.facing, 1, true)
end

local function match_view_damage_amount(
        result)
    if type(result) ~= "table" then
        return 0
    end
    return (result.soldier_applied_fp or 0)
        + (result.hero_applied_fp or 0)
        + (result.applied_fp or 0)
end

local function match_view_command_event(
        match, event)
    local payload = event.payload or {}
    local command = payload.command or {}
    local result = payload.result or {}
    local target_record =
        match_view_event_record(event)
    if target_record ~= nil then
        local damage_fp =
            match_view_damage_amount(result)
        if damage_fp > 0
                and DamageNum_Spawn ~= nil
                and Battle_CellToWorldX ~= nil
                and Battle_CellToWorldY ~= nil then
            local scale =
                match.config.rules
                    .fixed_point_scale
            DamageNum_Spawn(
                Battle_CellToWorldX(
                    target_record.row,
                    target_record.col),
                Battle_CellToWorldY(
                    target_record.row,
                    target_record.col),
                math.max(
                    1,
                    math.floor(
                        damage_fp / scale)),
                0)
        end
    end

end

local function match_view_record_by_entity(
        side_id, entity_id)
    return MatchView_State.handles[
        match_view_unit_key(side_id, entity_id)]
end

local function match_view_opponent_side(side_id)
    return side_id == "own" and "enemy" or "own"
end

local function match_view_home_row(match, side_id)
    local barricade = match.config
        and match.config.fort_by_kind
        and match.config.fort_by_kind.barricade
        or nil
    if barricade ~= nil then
        local configured = side_id == "own"
            and barricade.own_row or barricade.enemy_row
        if type(configured) == "number" and configured > 0 then
            return configured
        end
    end
    local rows = match.config
        and match.config.grid
        and match.config.grid.rows
        or 14
    return side_id == "own"
        and math.max(1, rows - 1) or 2
end

local function match_view_retreat_speed(match)
    local speed_milli = match.config
        and match.config.rules
        and match.config.rules.retreat_visual_speed_milli
        or 0
    return type(speed_milli) == "number"
            and speed_milli > 0
        and speed_milli / 1000 or 1
end

local function match_view_begin_retreat(match, record)
    if record == nil then
        return false
    end
    if record.retreating then
        return true
    end
    record.retreating = true
    record.hero_attack_finish_ms = nil
    local home_row = match_view_home_row(match, record.side)
    if (record.visual_count or 0) <= 0 then
        record.retreat_arrived = true
        return true
    end
    local state = home_row < record.row
        and "walk_up" or "walk_down"
    record.moving = true
    record.retreat_arrived = false
    match_view_play_state(record, state, 1, true)
    if Battle_UnitWalkPath ~= nil then
        Battle_UnitWalkPath(
            record.handle,
            tostring(home_row) .. "," .. tostring(record.col),
            match_view_retreat_speed(match))
    else
        record.row = home_row
        record.moving = false
        record.retreat_arrived = true
    end
    return true
end

local function match_view_hero_attack_event(
        match, event)
    local record = match_view_event_record(event)
    local payload = event.payload or {}
    if record == nil then
        match_view_warn("hero_attack_view_missing", tostring(event.slot))
        return
    end
    local speed = type(payload.speed_bp) == "number"
        and math.max(1, payload.speed_bp) / 10000 or 1
    match_view_play_state(
        record, match_view_combat_state(record), speed, true)
    if not match_view_play_state(
            record, payload.semantic, speed, false) then
        return
    end
    record.hero_attack_finish_ms = payload.finish_due_time_ms
end

local function match_view_hero_projectile_event(
        match, event)
    local source = match_view_event_record(event)
    local payload = event.payload or {}
    local target = match_view_record_by_entity(
        match_view_opponent_side(event.side),
        payload.target_entity_id)
    if source == nil or target == nil then
        match_view_warn(
            "hero_projectile_target_missing",
            tostring(payload.target_entity_id))
        return
    end
    if Battle_SpawnProjectileTracking == nil then
        return
    end
    local speed_milli = match.config.rules
        .hero_projectile_speed_milli
    Battle_SpawnProjectileTracking(
        source.handle,
        target.handle,
        payload.projectile_key or "",
        speed_milli / 1000)
end

local function match_view_troop_attack_event(event)
    local source = match_view_event_record(event)
    local payload = event.payload or {}
    local target = match_view_record_by_entity(
        match_view_opponent_side(event.side),
        payload.target_entity_id)
    if source == nil or target == nil then
        match_view_warn(
            "troop_attack_target_missing",
            tostring(payload.target_entity_id))
        return
    end
    if not source.squad_bound
            or Battle_SquadPlayAttack == nil then
        return
    end
    local speed = type(payload.speed_bp) == "number"
        and math.max(1, payload.speed_bp) / 10000 or 1
    local played = Battle_SquadPlayAttack(
        source.handle,
        payload.semantic,
        speed,
        target.handle,
        payload.projectile_key or "",
        payload.pulse_id or 0)
    if not played then
        source.squad_bound = false
        match_view_warn("troop_attack_visual_failed", source.key)
    end
end

local function match_view_troop_changed_event(
        event)
    local record = match_view_event_record(event)
    local payload = event.payload or {}
    if record == nil then
        match_view_warn("troop_change_view_missing", tostring(event.slot))
        return
    end
    match_view_apply_troop_count(
        record,
        payload.new_troop_count,
        payload.new_visual_count,
        payload.source_direction,
        match_view_troop_death_state(record),
        false)
end

local function match_view_hero_died_event(
        match, event)
    local record = match_view_event_record(event)
    local payload = event.payload or {}
    if record == nil then
        match_view_warn("hero_death_view_missing", tostring(event.slot))
        return
    end
    local returned = math.max(0, math.floor(
        payload.troop_returned or 0))
    local visual_count, visual_error =
        match_view_visual_count(match, returned)
    if visual_count == nil then
        match_view_warn(
            "hero_death_visual_count_invalid",
            tostring(visual_error))
        visual_count = 0
    end
    match_view_apply_troop_count(
        record,
        returned,
        visual_count,
        "none",
        payload.semantic or match_view_troop_death_state(record),
        false)
    record.hero_attack_finish_ms = nil
    record.retreating_after_hero_death = true
    if record.squad_bound
            and Battle_SquadDetachHeroAndRetreat ~= nil then
        local detached = Battle_SquadDetachHeroAndRetreat(
            record.handle,
            payload.semantic or match_view_troop_death_state(record),
            MatchView_State.squad_visual_death_hold_ms)
        if not detached then
            record.squad_bound = false
            match_view_warn("hero_death_detach_failed", record.key)
        end
    else
        match_view_play_state(
            record,
            payload.semantic or match_view_troop_death_state(record),
            1,
            false)
    end
    match_view_begin_retreat(match, record)
end

local function match_view_retreat_event(match, event)
    local payload = event.payload or {}
    local slots = payload.slots or {}
    local hero_losses = payload.hero_losses or {}
    for slot_index = 1, #slots do
        local slot_payload = slots[slot_index]
        local actual_slot = type(slot_payload) == "table"
                and slot_payload.slot or slot_index
        local record = match_view_record_by_entity(
            event.side,
            match_view_unit_entity_id(event.side, actual_slot))
        if record ~= nil
                and type(slot_payload) == "table"
                and slot_payload.hero_id ~= 0 then
            match_view_apply_troop_count(
                record,
                slot_payload.new_troop_count
                    or record.troop_count,
                slot_payload.new_visual_count
                    or record.visual_count,
                "none",
                match_view_troop_death_state(record),
                false)
            local hero_loss = hero_losses[actual_slot]
            if type(hero_loss) == "table"
                    and type(hero_loss.death) == "table" then
                match_view_hero_died_event(
                    match,
                    {
                        side = event.side,
                        slot = actual_slot,
                        payload = hero_loss.death,
                    })
            else
                match_view_begin_retreat(match, record)
            end
        end
    end
end

local function match_view_skill_event(event)
    local payload = event.payload or {}
    local record =
        match_view_event_record(event)
    if record ~= nil
            and payload.vfx_key ~= nil
            and payload.vfx_key ~= ""
            and VFX_PlayOnUnit ~= nil then
        VFX_PlayOnUnit(
            record.handle,
            payload.vfx_key,
            0)
    end
end

function MatchView_ConsumeEvents(match, events)
    if not MatchView_State.active
            or type(events) ~= "table" then
        return true
    end
    for index = 1, #events do
        local event = events[index]
        if type(event) == "table"
                and type(event.seq) == "number"
                and event.seq
                    > MatchView_State
                        .last_event_seq then
            if event.kind
                    == "navigation.moved" then
                match_view_move_event(
                    match, event)
            elseif event.kind == "hero.attack.started" then
                match_view_hero_attack_event(match, event)
            elseif event.kind == "hero.projectile.launched" then
                match_view_hero_projectile_event(match, event)
            elseif event.kind == "troop.attack.visual" then
                match_view_troop_attack_event(event)
            elseif event.kind == "troop.damage.applied" then
                local record = match_view_event_record(event)
                if record ~= nil then
                    record.last_troop_damage_pulse =
                        event.payload and event.payload.pulse_id or 0
                end
            elseif event.kind == "squad.troop.changed" then
                match_view_troop_changed_event(event)
            elseif event.kind == "hero.died" then
                match_view_hero_died_event(match, event)
            elseif string.sub(
                    tostring(event.kind),
                    1,
                    8) == "command." then
                match_view_command_event(
                    match, event)
            elseif event.kind == "skill.cast" then
                match_view_skill_event(event)
            elseif event.kind
                    == "retreat.applied" then
                match_view_retreat_event(match, event)
            end
            MatchView_State.last_event_seq =
                event.seq
        end
    end
    return true
end

function MatchView_OnFrame(tick_us, round_elapsed_ms)
    if not MatchView_State.active then
        return true
    end
    local remove = {}
    for key, record in pairs(
            MatchView_State.handles) do
        if record.hero_attack_finish_ms ~= nil
                and type(round_elapsed_ms) == "number"
                and round_elapsed_ms
                    >= record.hero_attack_finish_ms
                and not record.moving
                and not record.retreating then
            record.hero_attack_finish_ms = nil
            match_view_play_state(
                record,
                match_view_combat_state(record),
                1,
                true)
        end
        if record.retreat_arrived then
            local ghost_count = 0
            if record.squad_bound
                    and Battle_SquadGetGhostCount ~= nil then
                ghost_count = Battle_SquadGetGhostCount(
                    record.handle)
            end
            if ghost_count <= 0 then
                remove[#remove + 1] = key
            end
        end
    end
    table.sort(remove)
    for index = 1, #remove do
        match_view_forget(remove[index], true)
    end
    return true
end

function MatchView_DebugDestroyOne()
    local keys = {}
    for key, record in pairs(
            MatchView_State.handles) do
        if record.kind == "unit"
                and not record.retreating then
            keys[#keys + 1] = key
        end
    end
    table.sort(keys)
    local key = keys[1]
    if key == nil then
        return false, "view_unit_missing"
    end
    local record =
        MatchView_State.handles[key]
    if Battle_DestroyUnit ~= nil then
        Battle_DestroyUnit(record.handle)
    end
    return true, record.handle
end

function MatchView_GetStats()
    local count = 0
    for _, _ in pairs(
            MatchView_State.handles) do
        count = count + 1
    end
    return {
        active = MatchView_State.active,
        projection_enabled =
            MatchView_State.projection_enabled,
        handle_count = count,
        last_event_seq =
            MatchView_State.last_event_seq,
        warning_count =
            MatchView_State.warning_count,
        projectile_hits =
            MatchView_State.projectile_hits,
    }
end

function MatchView_GetRecordByHandle(handle)
    local key =
        MatchView_State.handle_keys[
            tostring(handle)]
    if key == nil then
        return nil
    end
    return MatchView_State.handles[key]
end

function Unit_OnWalkStep(handle, row, col)
    local record =
        MatchView_GetRecordByHandle(handle)
    if record == nil then
        return false
    end
    record.row = row
    record.col = col
    return true
end

function Unit_OnWalkSegment(handle, dir)
    local record =
        MatchView_GetRecordByHandle(handle)
    if record == nil
            or record.retreat_arrived then
        return false
    end
    local state_by_dir = {
        [0] = "walk",
        [1] = "walk_left",
        [2] = "walk_up",
        [3] = "walk_down",
    }
    local state = state_by_dir[dir]
    if state == nil then
        return false
    end
    record.moving = true
    return match_view_play_state(record, state, 1, true)
end

function Unit_OnWalkArrived(handle)
    local record =
        MatchView_GetRecordByHandle(handle)
    if record == nil
            or record.retreat_arrived then
        return false
    end
    record.moving = false
    if record.retreating then
        record.retreat_arrived = true
    end
    return true
end

function Battle_OnTap(
        src_id_str, src_kind, sx, sy)
    if src_kind ~= "unit_field" then
        if BattleHud_ClosePopup ~= nil then
            BattleHud_ClosePopup()
        end
        return false, "view_tap_not_unit"
    end
    local record =
        MatchView_GetRecordByHandle(
            src_id_str)
    if record == nil then
        if BattleHud_ClosePopup ~= nil then
            BattleHud_ClosePopup()
        end
        return false, "view_handle_missing"
    end
    local snapshot =
        MatchFlow_GetSnapshot ~= nil
            and MatchFlow_GetSnapshot()
            or nil
    if type(snapshot) ~= "table" then
        return false, "view_snapshot_missing"
    end
    if record.kind == "building" then
        if BuildingDetail_Open == nil then
            return false,
                "building_detail_missing"
        end
        BuildingDetail_Open(
            snapshot,
            record.side,
            record.entity_id)
        return true
    end
    if record.kind == "unit" then
        if HeroDetail_Open == nil then
            return false, "hero_detail_missing"
        end
        HeroDetail_Open(
            snapshot,
            record.side,
            record.hero_id,
            record.slot)
        return true
    end
    return false, "view_kind_invalid"
end

function Battle_OnDoubleTap(
        src_id_str, src_kind, sx, sy)
    return Battle_OnTap(
        src_id_str, src_kind, sx, sy)
end

-- 投射物只用于表现；领域伤害已在生成投射物之前由 Match 结算。
function Battle_OnProjectileHit(
        projectile_handle, target_handle)
    MatchView_State.projectile_hits =
        MatchView_State.projectile_hits + 1
    return true
end

print("[match_view] presentation projection loaded")
