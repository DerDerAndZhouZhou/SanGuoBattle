local VALID_COMMAND_KINDS = {
    normal_damage = true,
    direct_hero_damage = true,
    camp_damage = true,
    fortification_damage = true,
    grant_squad_shield = true,
    grant_hero_shield = true,
    heal_hero = true,
    modify_output_bp = true,
    modify_attack_interval_bp = true,
    modify_move_speed_bp = true,
    modify_mitigation_bp = true,
    taunt_score = true,
    control = true,
    damage_over_time = true,
    heal_over_time = true,
    damage_amplify_bp = true,
}

local SLOT_COMMAND_KINDS = {
    normal_damage = true,
    direct_hero_damage = true,
    grant_squad_shield = true,
    grant_hero_shield = true,
    heal_hero = true,
    modify_output_bp = true,
    modify_attack_interval_bp = true,
    modify_move_speed_bp = true,
    modify_mitigation_bp = true,
    taunt_score = true,
    control = true,
    damage_over_time = true,
    heal_over_time = true,
    damage_amplify_bp = true,
}

local VALID_CONTROLS = {
    knockback = true,
    stun = true,
    disarm = true,
    root = true,
    silence = true,
}

local function is_integer(value)
    return type(value) == "number" and value == math.floor(value)
end

local function valid_side_id(side_id)
    return side_id == "own" or side_id == "enemy"
end

local function reset_all_troop_pulses(match)
    if Match_ResetTroopPulseInPlace == nil
            or type(match) ~= "table"
            or type(match.sides) ~= "table"
            or type(match.config) ~= "table"
            or type(match.config.rules) ~= "table" then
        return
    end
    local side_order = { "own", "enemy" }
    for side_index = 1, #side_order do
        local side = match.sides[side_order[side_index]]
        if type(side) == "table"
                and type(side.slots) == "table" then
            for slot_index = 1,
                    match.config.rules.active_slot_count do
                Match_ResetTroopPulseInPlace(
                    side.slots[slot_index])
            end
        end
    end
end

local function reset_troop_pulses_targeting_entity(
        match, entity_id)
    if Match_ResetTroopPulseInPlace == nil
            or not is_integer(entity_id)
            or entity_id <= 0
            or type(match) ~= "table"
            or type(match.sides) ~= "table"
            or type(match.config) ~= "table"
            or type(match.config.rules) ~= "table" then
        return
    end
    local side_order = { "own", "enemy" }
    for side_index = 1, #side_order do
        local side = match.sides[side_order[side_index]]
        if type(side) == "table"
                and type(side.slots) == "table" then
            for slot_index = 1,
                    match.config.rules.active_slot_count do
                local slot = side.slots[slot_index]
                if type(slot) == "table"
                        and slot.troop_target_entity_id
                            == entity_id then
                    Match_ResetTroopPulseInPlace(slot)
                end
            end
        end
    end
end

local function record_event(
        match, batch_id, kind, side_id, slot_index, payload)
    match.event_seq = match.event_seq + 1
    match.events[#match.events + 1] = {
        seq = match.event_seq,
        batch_id = batch_id or match.last_batch_id,
        round = match.round_index,
        phase = match.phase,
        global_ms = match.global_elapsed_ms,
        round_ms = match.round_elapsed_ms,
        kind = kind,
        side = side_id or "",
        slot = slot_index or 0,
        payload = Match_DeepCopy(payload or {}),
    }
end

function Match_RecordEvent(
        match, batch_id, kind, side_id, slot_index, payload)
    record_event(
        match, batch_id, kind, side_id, slot_index, payload)
end

local function commit_working(match, working)
    local valid, invariant_error = Match_AssertInvariants(working)
    if not valid then
        return false, invariant_error
    end
    Match_ReplaceTableContents(match, working)
    return true, nil
end

local function finish_match_in_place(
        match, result, batch_id, event_kind)
    reset_all_troop_pulses(match)
    result.round_index = match.round_index
    result.global_elapsed_ms = match.global_elapsed_ms
    match.result = result
    match.phase = "match_end"
    match.pending_retreat = {
        own = nil,
        enemy = nil,
    }
    match.siege = nil
    record_event(
        match,
        batch_id,
        event_kind or "match_end",
        result.winner,
        0,
        result)
end

function Match_FinalizeRoundInPlace(
        match, round_result, batch_id)
    if match.phase ~= "round_combat"
            and match.phase ~= "round_siege"
            and match.phase ~= "round_withdraw" then
        return false, "phase_cannot_finalize_round"
    end
    if type(round_result) ~= "table" then
        return false, "round_result_invalid"
    end

    reset_all_troop_pulses(match)
    Match_NormalizeSurvivingTroops(match)
    match.phase = "round_resolve"
    match.phase_started_global_ms =
        match.global_elapsed_ms
    match.pending_round_watchdog = false
    match.pending_retreat = {
        own = nil,
        enemy = nil,
    }
    match.siege = nil
    match.last_round_result =
        Match_DeepCopy(round_result)
    record_event(
        match,
        batch_id,
        "round_resolved",
        round_result.winner,
        0,
        round_result)

    if match.round_index >= match.config.rules.max_rounds then
        local final_result = Match_DetermineLossResult(
            match, "round_limit")
        finish_match_in_place(
            match, final_result, batch_id, "match_end")
        return true, final_result
    end
    return true, round_result
end

local function resolve_round_in_place(match, reason, batch_id)
    if match.phase ~= "round_combat" then
        return false, "phase_not_round_combat"
    end

    local immediate = Match_DetermineImmediateResult(match, nil)
    if immediate ~= nil then
        finish_match_in_place(match, immediate, batch_id, "match_end")
        return true, immediate
    end

    local round_result = Match_DetermineRoundResult(
        match, reason)
    return Match_FinalizeRoundInPlace(
        match, round_result, batch_id)
end

function Match_BeginRound(match)
    if type(match) ~= "table" then
        return false, "match_invalid"
    end
    if match.phase ~= "scene_loading"
            and match.phase ~= "round_resolve" then
        return false, "phase_cannot_begin_round"
    end
    if match.round_index >= match.config.rules.max_rounds then
        return false, "round_limit_reached"
    end

    local working = Match_CloneForMutation(match)
    working.round_index = working.round_index + 1
    working.round_elapsed_ms = 0
    working.pending_round_watchdog = false
    working.phase = "round_prep"
    working.phase_started_global_ms =
        working.global_elapsed_ms
    working.last_round_result = nil
    working.pending_retreat = {
        own = nil,
        enemy = nil,
    }
    working.siege = nil
    working.sides.own.ready = false
    working.sides.enemy.ready = false
    if working.setup ~= nil
            and working.setup.passive_confirmed
            and Match_PrepareRoundInPlace ~= nil then
        local prepared, prepare_error =
            Match_PrepareRoundInPlace(working)
        if not prepared then
            return false, prepare_error
        end
    end
    record_event(
        working,
        working.last_batch_id,
        "round_began",
        "",
        0,
        { round = working.round_index })
    local committed, commit_error = commit_working(match, working)
    if not committed then
        return false, commit_error
    end
    return true, {
        round = match.round_index,
        phase = match.phase,
    }
end

local function deployment_error(match, side_id)
    local side = match.sides[side_id]
    local alive = Match_CountAliveHeroes(side)
    local required = math.min(
        alive, match.config.rules.active_slot_count)
    local occupied = Match_CountActiveSlots(side)
    if occupied ~= required then
        return "deployment_incomplete:" .. side_id
    end
    return nil
end

function Match_LockRound(match)
    if type(match) ~= "table" then
        return false, "match_invalid"
    end
    if match.phase ~= "round_prep" then
        return false, "phase_not_round_prep"
    end
    local own_error = deployment_error(match, "own")
    if own_error ~= nil then
        return false, own_error
    end
    local enemy_error = deployment_error(match, "enemy")
    if enemy_error ~= nil then
        return false, enemy_error
    end
    local valid, invariant_error = Match_AssertInvariants(match)
    if not valid then
        return false, invariant_error
    end

    local working = Match_CloneForMutation(match)
    working.phase = "round_combat"
    working.phase_started_global_ms =
        working.global_elapsed_ms
    if Match_InitializeRoundCombatInPlace ~= nil then
        local initialized, initialize_error =
            Match_InitializeRoundCombatInPlace(working)
        if not initialized then
            return false, initialize_error
        end
    end
    record_event(
        working,
        working.last_batch_id,
        "round_locked",
        "",
        0,
        { round = working.round_index })
    local committed, commit_error = commit_working(match, working)
    if not committed then
        return false, commit_error
    end
    return true, {
        round = match.round_index,
        phase = match.phase,
    }
end

function Match_RequestReady(match, side_id)
    if type(match) ~= "table" then
        return false, "match_invalid"
    end
    if side_id ~= "own" and side_id ~= "enemy" then
        return false, "side_invalid"
    end
    if match.phase ~= "round_prep" then
        return false, "phase_not_round_prep"
    end
    if match.sides[side_id].ready then
        return true, {
            side = side_id,
            ready = true,
            duplicate = true,
            phase = match.phase,
        }
    end

    local working = Match_CloneForMutation(match)
    working.sides[side_id].ready = true
    record_event(
        working,
        working.last_batch_id,
        "round_ready",
        side_id,
        0,
        { round = working.round_index })
    if working.sides.own.ready
            and working.sides.enemy.ready then
        local locked, lock_error =
            Match_LockRound(working)
        if not locked then
            return false, lock_error
        end
    end
    local committed, commit_error =
        commit_working(match, working)
    if not committed then
        return false, commit_error
    end
    return true, {
        side = side_id,
        ready = true,
        phase = match.phase,
    }
end

function Match_ResolveRound(match, reason)
    if type(match) ~= "table" then
        return false, "match_invalid"
    end
    if match.phase ~= "round_combat" then
        return false, "phase_not_round_combat"
    end
    local working = Match_CloneForMutation(match)
    local ok, result = resolve_round_in_place(
        working, reason or "manual", working.last_batch_id)
    if not ok then
        return false, result
    end
    local committed, commit_error = commit_working(match, working)
    if not committed then
        return false, commit_error
    end
    return true, Match_DeepCopy(match.result or match.last_round_result)
end

local function validate_slot_target(match, side_id, slot_index)
    if not valid_side_id(side_id) then
        return false, "side_invalid"
    end
    if not is_integer(slot_index)
            or slot_index < 1
            or slot_index > match.config.rules.active_slot_count then
        return false, "slot_invalid"
    end
    local side = match.sides[side_id]
    local slot = side.slots[slot_index]
    if slot.hero_id == 0 then
        return false, "target_slot_empty"
    end
    local hero = side.hero_by_id[slot.hero_id]
    if hero == nil or not hero.alive then
        return false, "target_hero_dead"
    end
    return true, nil
end

local function projectile_command_matches(
        pending_command, command)
    for key, value in pairs(pending_command) do
        if key ~= "seq" and command[key] ~= value then
            return false
        end
    end
    for key, value in pairs(command) do
        if key ~= "seq" and pending_command[key] ~= value then
            return false
        end
    end
    return true
end

local function validate_projectile_source(match, command)
    if command.kind ~= "normal_damage"
            or not is_integer(command.projectile_id)
            or command.projectile_id <= 0
            or not is_integer(command.source_entity_id)
            or command.source_entity_id <= 0
            or not is_integer(command.source_slot)
            or command.source_slot < 1
            or not is_integer(command.target_slot)
            or command.target_slot < 1 then
        return false, "projectile_source_invalid"
    end
    for projectile_index = 1, #match.projectiles do
        local projectile = match.projectiles[projectile_index]
        if projectile.projectile_id == command.projectile_id
                and projectile.resolving
                and projectile.source_side == command.source_side
                and projectile.source_slot == command.source_slot
                and projectile.source_entity_id
                    == command.source_entity_id
                and projectile.target_side == command.target_side
                and projectile.target_slot == command.target_slot then
            for pending_index = 1,
                    #projectile.pending_commands do
                if projectile_command_matches(
                        projectile.pending_commands[pending_index],
                        command) then
                    return true, nil
                end
            end
        end
    end
    return false, "projectile_source_unresolved"
end

local function validate_source(match, command)
    if not valid_side_id(command.source_side) then
        return false, "source_side_invalid"
    end
    if command.source_kind == "unit" then
        if not is_integer(command.source_slot)
                or command.source_slot < 1
                or command.source_slot
                    > match.config.rules.active_slot_count then
            return false, "source_slot_invalid"
        end
        local side = match.sides[command.source_side]
        local slot = side.slots[command.source_slot]
        if slot.hero_id == 0 then
            return false, "source_slot_empty"
        end
        local hero = side.hero_by_id[slot.hero_id]
        if hero == nil or not hero.alive then
            return false, "source_hero_dead"
        end
    elseif command.source_kind == "tower" then
        if not is_integer(
                command.source_building_id) then
            return false, "source_building_invalid"
        end
        local building =
            Match_GetFortification(
                match,
                command.source_side,
                command.source_building_id)
        if building == nil
                or (building.kind ~= "tower_left"
                    and building.kind
                        ~= "tower_right") then
            return false, "source_tower_invalid"
        end
        if building.hp_fp <= 0 then
            return false, "source_tower_destroyed"
        end
        if command.source_slot ~= nil
                and command.source_slot ~= 0 then
            return false, "source_slot_invalid"
        end
    elseif command.source_kind == "projectile" then
        return validate_projectile_source(match, command)
    elseif command.source_kind == "effect" then
        if command.source_slot ~= nil
                and (not is_integer(command.source_slot)
                    or command.source_slot < 0
                    or command.source_slot
                        > match.config.rules.active_slot_count) then
            return false, "source_slot_invalid"
        end
    elseif command.source_slot ~= nil
            and (not is_integer(command.source_slot)
                or command.source_slot < 0
                or command.source_slot
                    > match.config.rules.active_slot_count) then
        return false, "source_slot_invalid"
    else
        return false, "source_kind_invalid"
    end
    return true, nil
end

local function validate_command(match, command, expected_seq)
    if type(command) ~= "table" then
        return false, "command_invalid:" .. tostring(expected_seq)
    end
    if command.seq ~= expected_seq then
        return false, "command_seq_invalid:" .. tostring(expected_seq)
    end
    if not VALID_COMMAND_KINDS[command.kind] then
        return false, "command_kind_invalid:" .. tostring(command.kind)
    end
    if not is_integer(command.amount_fp) or command.amount_fp < 0 then
        return false, "command_amount_invalid:" .. tostring(expected_seq)
    end
    if command.execute ~= nil and type(command.execute) ~= "boolean" then
        return false, "command_execute_invalid:" .. tostring(expected_seq)
    end
    if command.value_bp ~= nil
            and (not is_integer(command.value_bp)) then
        return false, "command_value_bp_invalid:"
            .. tostring(expected_seq)
    end
    if command.duration_ms ~= nil
            and (not is_integer(command.duration_ms)
                or command.duration_ms < 0) then
        return false, "command_duration_invalid:"
            .. tostring(expected_seq)
    end
    if command.interval_ms ~= nil
            and (not is_integer(command.interval_ms)
                or command.interval_ms < 0) then
        return false, "command_interval_invalid:"
            .. tostring(expected_seq)
    end
    if command.tick_count ~= nil
            and (not is_integer(command.tick_count)
                or command.tick_count < 0) then
        return false, "command_tick_count_invalid:"
            .. tostring(expected_seq)
    end
    if command.attack_branch ~= nil
            and command.attack_branch ~= "hero"
            and command.attack_branch ~= "troop" then
        return false, "command_attack_branch_invalid:"
            .. tostring(expected_seq)
    end
    if command.attack_branch == "troop"
            and (not is_integer(command.pulse_id)
                or command.pulse_id <= 0
                or not is_integer(
                    command.troop_count_at_hit)
                or command.troop_count_at_hit <= 0) then
        return false, "command_troop_pulse_invalid:"
            .. tostring(expected_seq)
    end
    if command.kind == "control" then
        if not VALID_CONTROLS[
                command.control or ""] then
            return false, "command_control_invalid:"
                .. tostring(expected_seq)
        end
        if command.control == "knockback"
                and (not is_integer(
                        command.distance)
                    or command.distance < 0) then
            return false,
                "command_distance_invalid:"
                    .. tostring(expected_seq)
        end
    end
    local source_ok, source_error = validate_source(match, command)
    if not source_ok then
        return false, source_error .. ":" .. tostring(expected_seq)
    end
    if not valid_side_id(command.target_side) then
        return false, "target_side_invalid:" .. tostring(expected_seq)
    end
    if SLOT_COMMAND_KINDS[command.kind] then
        local target_ok, target_error = validate_slot_target(
            match, command.target_side, command.target_slot)
        if not target_ok then
            return false, target_error .. ":" .. tostring(expected_seq)
        end
    elseif command.kind == "camp_damage"
            or command.kind == "fortification_damage" then
        if command.source_side == command.target_side then
            return false, "building_friendly_fire:"
                .. tostring(expected_seq)
        end
        if command.kind == "fortification_damage" then
            if not is_integer(
                    command.target_building_id) then
                return false, "target_building_invalid:"
                    .. tostring(expected_seq)
            end
            local building =
                Match_GetFortification(
                    match,
                    command.target_side,
                    command.target_building_id)
            if building == nil
                    or building.kind == "camp" then
                return false, "target_building_invalid:"
                    .. tostring(expected_seq)
            end
        end
    end
    return true, nil
end

local function validate_commands(match, commands)
    if type(commands) ~= "table" then
        return false, "commands_invalid"
    end
    local length = #commands
    local key_count = 0
    for key in pairs(commands) do
        if not is_integer(key) or key < 1 or key > length then
            return false, "commands_shape_invalid"
        end
        key_count = key_count + 1
    end
    if key_count ~= length then
        return false, "commands_shape_invalid"
    end
    for index = 1, length do
        local valid, command_error = validate_command(
            match, commands[index], index)
        if not valid then
            return false, command_error
        end
    end
    return true, nil
end

local function advance_working_clocks(working, delta_ms)
    working.global_elapsed_ms =
        working.global_elapsed_ms + delta_ms
    if working.phase == "round_combat" then
        working.round_elapsed_ms =
            working.round_elapsed_ms + delta_ms
        if working.round_elapsed_ms
                >= working.config.rules.round_watchdog_ms then
            working.pending_round_watchdog = true
        end
    end
    if working.global_elapsed_ms
            >= working.config.rules.global_watchdog_ms then
        working.pending_global_timeout = true
    end
end

local function capture_troop_target(match, command)
    if not SLOT_COMMAND_KINDS[command.kind]
            or not valid_side_id(command.target_side)
            or not is_integer(command.target_slot)
            or command.target_slot < 1
            or command.target_slot
                > match.config.rules.active_slot_count then
        return nil
    end
    local side = match.sides[command.target_side]
    local slot = side ~= nil
        and side.slots[command.target_slot]
        or nil
    if type(slot) ~= "table" then
        return nil
    end
    return {
        slot = slot,
        entity_id = slot.entity_id,
        troop_count = slot.troop_count,
        row = slot.row,
        col = slot.col,
    }
end

local function capture_source_position(match, command)
    local source_entity_id = command.source_entity_id or 0
    local row = nil
    local col = nil
    local troop_type = 0
    if command.source_kind == "tower" then
        local building = Match_GetFortification(
            match,
            command.source_side,
            command.source_building_id)
        if building ~= nil then
            row = building.row
            col = building.col
        end
    elseif valid_side_id(command.source_side)
            and is_integer(command.source_slot)
            and command.source_slot >= 1
            and command.source_slot
                <= match.config.rules.active_slot_count then
        local side = match.sides[command.source_side]
        local slot = side ~= nil
            and side.slots[command.source_slot]
            or nil
        if type(slot) == "table" then
            if source_entity_id == 0 then
                source_entity_id = slot.entity_id
            end
            row = slot.row
            col = slot.col
            troop_type = slot.troop_type or 0
        end
    end
    return {
        entity_id = source_entity_id,
        row = row,
        col = col,
        troop_type = troop_type,
    }
end

local function source_direction_for_target(
        source, target)
    if type(source) ~= "table"
            or type(target) ~= "table"
            or not is_integer(source.row)
            or not is_integer(source.col)
            or source.row < 1
            or source.col < 1
            or not is_integer(target.row)
            or not is_integer(target.col)
            or target.row < 1
            or target.col < 1 then
        return "none"
    end
    if source.col < target.col then
        return "left"
    end
    if source.col > target.col then
        return "right"
    end
    if source.row < target.row then
        return "up"
    end
    if source.row > target.row then
        return "down"
    end
    return "none"
end

local function troop_change_payload(
        match, command, target_before,
        source_before, apply_result)
    if target_before == nil
            or type(apply_result) ~= "table"
            or not is_integer(
                apply_result.prior_troop_count)
            or not is_integer(
                apply_result.troop_count_after_damage)
            or apply_result.prior_troop_count
                == apply_result.troop_count_after_damage then
        return nil
    end
    local old_visual_count = Match_TroopVisualCount(
        match.config,
        apply_result.prior_troop_count)
    local new_visual_count = Match_TroopVisualCount(
        match.config,
        apply_result.troop_count_after_damage)
    if old_visual_count == nil or new_visual_count == nil then
        return nil
    end
    return {
        entity_id = target_before.entity_id,
        old_troop_count = apply_result.prior_troop_count,
        new_troop_count =
            apply_result.troop_count_after_damage,
        old_visual_count = old_visual_count,
        new_visual_count = new_visual_count,
        source_entity_id = source_before.entity_id,
        source_direction = source_direction_for_target(
            source_before, target_before),
    }
end

local function evaluate_batch_end(
        working, batch_id, batch_context)
    if working.phase == "setup_roster"
            or working.phase == "setup_passive" then
        if working.pending_global_timeout then
            finish_match_in_place(
                working,
                {
                    winner = "draw",
                    reason = "global_timeout",
                    details = { setup_phase = working.phase },
                },
                batch_id,
                "match_global_timeout")
            return true, nil
        end
        local phase_elapsed = working.global_elapsed_ms
            - working.phase_started_global_ms
        if working.phase == "setup_roster"
                and phase_elapsed
                    >= working.config.rules.roster_setup_ms then
            if not working.setup.rosters_drawn then
                local draw_ok, draw_error =
                    Match_SetupDrawRosters(working)
                if not draw_ok then
                    return false, draw_error
                end
            end
            local confirm_ok, confirm_error =
                Match_SetupConfirmRoster(working)
            if not confirm_ok then
                return false, confirm_error
            end
        elseif working.phase == "setup_passive"
                and phase_elapsed
                    >= working.config.rules.passive_setup_ms then
            if not working.setup.passive_candidates_built then
                local build_ok, build_error =
                    Match_SetupBuildPassiveCandidates(
                        working, {})
                if not build_ok then
                    return false, build_error
                end
            end
            local confirm_ok, confirm_error =
                Match_SetupConfirmPassives(working)
            if not confirm_ok then
                return false, confirm_error
            end
        end
        return true, nil
    end

    if working.phase == "round_prep" then
        if working.pending_global_timeout then
            local timeout_result = Match_DetermineLossResult(
                working, "global_timeout")
            finish_match_in_place(
                working,
                timeout_result,
                batch_id,
                "match_global_timeout")
            return true, nil
        end
        local prep_elapsed =
            working.global_elapsed_ms
                - working.phase_started_global_ms
        if prep_elapsed
                >= working.config.rules.round_prep_ms then
            working.sides.own.ready = true
            working.sides.enemy.ready = true
            local locked, lock_error =
                Match_LockRound(working)
            if not locked then
                return false, lock_error
            end
        end
        return true, nil
    end

    if working.phase == "round_resolve" then
        if working.pending_global_timeout then
            local timeout_result = Match_DetermineLossResult(
                working, "global_timeout")
            finish_match_in_place(
                working,
                timeout_result,
                batch_id,
                "match_global_timeout")
            return true, nil
        end
        local resolve_elapsed =
            working.global_elapsed_ms
                - working.phase_started_global_ms
        if resolve_elapsed
                >= working.config.rules.round_resolve_ms then
            local began, begin_error =
                Match_BeginRound(working)
            if not began then
                return false, begin_error
            end
        end
        return true, nil
    end

    local immediate = Match_DetermineImmediateResult(
        working, batch_context)
    if immediate ~= nil then
        finish_match_in_place(
            working, immediate, batch_id, "match_end")
        return true, nil
    end

    if working.pending_global_timeout
            and not (working.phase == "round_siege"
                and not batch_context.siege_beat) then
        local timeout_result = Match_DetermineLossResult(
            working, "global_timeout")
        finish_match_in_place(
            working,
            timeout_result,
            batch_id,
            "match_global_timeout")
        return true, nil
    end

    if working.phase == "round_combat" then
        local own_active = Match_CountActiveSlots(working.sides.own)
        local enemy_active = Match_CountActiveSlots(working.sides.enemy)
        if own_active == 0 or enemy_active == 0 then
            local round_result =
                Match_DetermineRoundResult(
                    working,
                    "active_elimination")
            if round_result.siege_eligible
                    and Match_StartSiegeInPlace ~= nil then
                local started, start_error =
                    Match_StartSiegeInPlace(
                        working,
                        round_result.winner,
                        round_result.reason,
                        batch_id)
                if not started then
                    return false, start_error
                end
            else
                local resolved, resolve_error =
                    Match_FinalizeRoundInPlace(
                        working,
                        round_result,
                        batch_id)
                if not resolved then
                    return false, resolve_error
                end
            end
            return true, nil
        end
        if working.pending_round_watchdog then
            local round_result =
                Match_DetermineRoundResult(
                    working,
                    "round_watchdog")
            if round_result.winner == "draw" then
                local resolved, resolve_error =
                    Match_FinalizeRoundInPlace(
                        working,
                        round_result,
                        batch_id)
                if not resolved then
                    return false, resolve_error
                end
            else
                local loser = round_result.winner
                    == "own" and "enemy" or "own"
                if Match_ApplyRetreatLossInPlace
                        ~= nil then
                    local loss_ok, loss_error =
                        Match_ApplyRetreatLossInPlace(
                            working,
                            loser,
                            "round_watchdog",
                            batch_id)
                    if not loss_ok then
                        return false, loss_error
                    end
                end
                if Match_StartSiegeInPlace == nil then
                    return false,
                        "siege_start_api_missing"
                end
                local started, start_error =
                    Match_StartSiegeInPlace(
                        working,
                        round_result.winner,
                        round_result.reason,
                        batch_id)
                if not started then
                    return false, start_error
                end
            end
        end
    end
    return true, nil
end

function Match_ApplyEventBatch(match, batch_id, delta_ms, commands)
    if type(match) ~= "table" then
        return false, "match_invalid"
    end
    if match.phase == "match_end" then
        return false, "phase_match_ended"
    end
    if match.phase ~= "setup_roster"
            and match.phase ~= "setup_passive"
            and match.phase ~= "scene_loading"
            and match.phase ~= "round_prep"
            and match.phase ~= "round_combat"
            and match.phase ~= "round_siege"
            and match.phase ~= "round_withdraw"
            and match.phase ~= "round_resolve" then
        return false, "phase_invalid"
    end
    if not is_integer(batch_id)
            or batch_id <= match.last_batch_id then
        return false, "batch_id_not_increasing"
    end
    if not is_integer(delta_ms) or delta_ms < 0 then
        return false, "delta_ms_invalid"
    end
    if type(commands) == "table"
            and match.phase ~= "round_combat"
            and match.phase ~= "round_siege"
            and #commands > 0 then
        return false, "phase_not_command_phase"
    end
    local commands_valid, commands_error = validate_commands(
        match, commands)
    if not commands_valid then
        return false, commands_error
    end

    local working = Match_CloneForMutation(match)
    local batch_context = {
        camp_damage_sources = { own = false, enemy = false },
        camp_destroyed = { own = false, enemy = false },
        buildings_destroyed = {},
        all_heroes_dead = { own = false, enemy = false },
        siege_beat = false,
    }
    advance_working_clocks(working, delta_ms)
    record_event(
        working,
        batch_id,
        "batch_advanced",
        "",
        0,
        {
            delta_ms = delta_ms,
            command_count = #commands,
        })

    for index = 1, #commands do
        local command = commands[index]
        if command.siege_beat then
            batch_context.siege_beat = true
        end
        local target_before = capture_troop_target(
            working, command)
        local source_before = capture_source_position(
            working, command)
        local applied, apply_result =
            Match_ApplyCommandToWorkingState(
                working, command, batch_context)
        if not applied then
            return false, "command_apply_failed:"
                .. tostring(index) .. ":" .. tostring(apply_result)
        end
        local troop_change = troop_change_payload(
            working,
            command,
            target_before,
            source_before,
            apply_result)
        if troop_change ~= nil then
            record_event(
                working,
                batch_id,
                "squad.troop.changed",
                command.target_side,
                command.target_slot or 0,
                troop_change)
            if troop_change.new_troop_count == 0
                    and target_before ~= nil
                    and Match_ResetTroopPulseInPlace ~= nil then
                Match_ResetTroopPulseInPlace(
                    target_before.slot)
            end
        end
        if type(apply_result) == "table"
                and type(apply_result.death) == "table" then
            reset_troop_pulses_targeting_entity(
                working,
                apply_result.death.entity_id)
        end
        record_event(
            working,
            batch_id,
            "command." .. command.kind,
            command.target_side,
            command.target_slot or 0,
            {
                command = command,
                result = apply_result,
            })
        if command.kind == "normal_damage"
                and command.attack_branch == "troop"
                and is_integer(command.pulse_id)
                and command.pulse_id > 0 then
            record_event(
                working,
                batch_id,
                "troop.damage.applied",
                command.source_side,
                command.source_slot or 0,
                {
                    pulse_id = command.pulse_id,
                    entity_id = source_before.entity_id,
                    target_entity_id = target_before ~= nil
                        and target_before.entity_id or 0,
                    troop_type = is_integer(
                        command.troop_type_at_hit)
                        and command.troop_type_at_hit
                        or source_before.troop_type,
                    troop_count_at_hit =
                        command.troop_count_at_hit,
                    amount_fp = command.amount_fp,
                })
        end
        if type(apply_result) == "table"
                and type(apply_result.death) == "table" then
            record_event(
                working,
                batch_id,
                "hero.died",
                command.target_side,
                apply_result.death.slot or 0,
                {
                    entity_id = apply_result.death.entity_id,
                    semantic =
                        apply_result.death
                            .facing_semantic,
                    hero_id =
                        apply_result.death.hero_id,
                    troop_before_hero_death =
                        apply_result.death
                            .troop_before_hero_death,
                    troop_lost = apply_result.death.troop_lost,
                    troop_returned =
                        apply_result.death.troop_returned,
                    source = "hero_death",
                })
        end
    end

    if working.sides.own ~= nil
            and working.sides.enemy ~= nil then
        batch_context.all_heroes_dead.own =
            Match_CountAliveHeroes(working.sides.own) == 0
        batch_context.all_heroes_dead.enemy =
            Match_CountAliveHeroes(working.sides.enemy) == 0
    end
    working.last_batch_id = batch_id
    local evaluated, evaluate_error =
        evaluate_batch_end(working, batch_id, batch_context)
    if not evaluated then
        return false, evaluate_error
    end

    local committed, commit_error = commit_working(match, working)
    if not committed then
        return false, commit_error
    end
    return true, {
        batch_id = batch_id,
        phase = match.phase,
        round = match.round_index,
        result = Match_DeepCopy(match.result),
        round_result = Match_DeepCopy(match.last_round_result),
    }
end

function Match_AdvanceClock(match, delta_ms)
    if type(match) ~= "table" then
        return false, "match_invalid"
    end
    return Match_ApplyEventBatch(
        match, match.last_batch_id + 1, delta_ms, {})
end

function Match_Step(match, delta_ms)
    if type(match) ~= "table"
            or type(match.config) ~= "table" then
        return false, "match_invalid"
    end
    local tick_ms = match.config.rules.logic_tick_ms
    if delta_ms ~= nil and delta_ms ~= tick_ms then
        return false, "logic_tick_mismatch"
    end
    if match.phase == "round_combat"
            and Match_CombatStep ~= nil then
        return Match_CombatStep(match)
    end
    if match.phase == "round_siege"
            and Match_SiegeStep ~= nil then
        return Match_SiegeStep(match)
    end
    return Match_AdvanceClock(match, tick_ms)
end

function Match_GetEventTrace(match, after_seq)
    if type(match) ~= "table" then
        return nil, "match_invalid"
    end
    if after_seq == nil then
        return Match_DeepCopy(match.events), nil
    end
    if not is_integer(after_seq)
            or after_seq < 0 then
        return nil, "event_cursor_invalid"
    end
    local result = {}
    for index = 1, #match.events do
        local event = match.events[index]
        if event.seq > after_seq then
            result[#result + 1] =
                Match_DeepCopy(event)
        end
    end
    return result, nil
end
