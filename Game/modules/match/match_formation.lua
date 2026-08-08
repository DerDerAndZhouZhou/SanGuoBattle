local function formation_is_integer(value)
    return type(value) == "number" and value == math.floor(value)
end

local function formation_valid_side(side_id)
    return side_id == "own" or side_id == "enemy"
end

local function formation_reset_navigation(slot)
    slot.path = {}
    slot.path_index = 1
    slot.move_progress_fp = 0
    slot.target_entity_id = 0
    slot.reservation = {}
    slot.blocked_ms = 0
    slot.target_refresh_elapsed_ms = 0
    slot.in_attack_range = false
end

local function formation_empty_slot(slot)
    slot.hero_id = 0
    slot.troop_type = 0
    slot.troop_count = 0
    slot.troop_hp_fp = 0
    slot.squad_shield_fp = 0
    slot.hero_shield_fp = 0
    slot.general_mitigation_bp = 0
    slot.troop_mitigation_bp = 0
    slot.hero_mitigation_bp = 0
    slot.row = 0
    slot.col = 0
    formation_reset_navigation(slot)
    Match_ResetSlotCombatState(slot)
end

function Match_ApplyFormationPositionsInPlace(match, side_id)
    if type(match) ~= "table"
            or type(match.config) ~= "table"
            or not formation_valid_side(side_id)
            or type(match.sides) ~= "table"
            or type(match.sides[side_id]) ~= "table" then
        return false, "formation_match_invalid"
    end
    local side = match.sides[side_id]
    if match.config.formation_by_id[
            side.formation_id] == nil then
        side.formation_id =
            match.config.bot_policy.default_formation_id
    end
    local formation =
        match.config.formation_by_id[side.formation_id]
    local positions = side_id == "own"
        and formation.own_slots
        or formation.enemy_slots
    for slot_index = 1, match.config.rules.active_slot_count do
        local slot = side.slots[slot_index]
        if slot.hero_id == 0 then
            slot.row = 0
            slot.col = 0
            formation_reset_navigation(slot)
        else
            slot.row = positions[slot_index].row
            slot.col = positions[slot_index].col
            slot.path = {
                { r = slot.row, c = slot.col },
            }
            slot.path_index = 1
            slot.move_progress_fp = 0
            slot.target_entity_id = 0
            slot.reservation = {}
            slot.blocked_ms = 0
            slot.target_refresh_elapsed_ms =
                match.config.rules.target_refresh_ms
            slot.in_attack_range = false
            slot.facing_semantic = "idle_down"
            slot.last_horizontal_facing = side_id == "own"
                and "right" or "left"
            Match_ResetSlotCombatState(slot)
        end
    end
    return true, nil
end

function Match_AutoAverageTroopsInPlace(match, side_id)
    if not formation_valid_side(side_id)
            or type(match) ~= "table"
            or type(match.sides) ~= "table"
            or type(match.sides[side_id]) ~= "table" then
        return false, "side_invalid"
    end
    local side = match.sides[side_id]
    local occupied = {}
    local available = side.reserve_troops
    for slot_index = 1, match.config.rules.active_slot_count do
        local slot = side.slots[slot_index]
        if slot.hero_id ~= 0 then
            occupied[#occupied + 1] = slot
            available = available + slot.troop_count
        end
    end
    if #occupied == 0 then
        side.reserve_troops = available
        return true, {
            occupied = 0,
            distributed = 0,
            reserve = side.reserve_troops,
        }
    end

    local target_total = math.min(
        available,
        #occupied * match.config.rules.slot_troop_cap)
    local base = math.floor(target_total / #occupied)
    local remainder = target_total - base * #occupied
    for index = 1, #occupied do
        local slot = occupied[index]
        slot.troop_count = base
            + (index <= remainder and 1 or 0)
        slot.troop_hp_fp = Match_TroopHpForCount(
            match.config,
            slot.troop_type,
            slot.troop_count)
    end
    side.reserve_troops = available - target_total
    return true, {
        occupied = #occupied,
        distributed = target_total,
        reserve = side.reserve_troops,
    }
end

local function formation_alive_inactive_heroes(side)
    local result = {}
    for index = 1, #side.heroes do
        local hero = side.heroes[index]
        if hero.alive
                and hero.hp_fp > 0
                and hero.active_slot == 0 then
            result[#result + 1] = hero
        end
    end
    table.sort(result, function(left, right)
        return left.hero_id < right.hero_id
    end)
    return result
end

local function formation_prepare_side(match, side_id)
    local side = match.sides[side_id]
    side.ready = false
    if match.config.formation_by_id[
            side.formation_id] == nil then
        side.formation_id =
            match.config.bot_policy.default_formation_id
    end

    for slot_index = 1, match.config.rules.active_slot_count do
        local slot = side.slots[slot_index]
        if slot.hero_id ~= 0 then
            local hero = side.hero_by_id[slot.hero_id]
            if hero == nil or not hero.alive or hero.hp_fp <= 0 then
                if hero ~= nil then
                    hero.active_slot = 0
                end
                side.reserve_troops =
                    side.reserve_troops + slot.troop_count
                formation_empty_slot(slot)
            end
        end
    end

    local candidates =
        formation_alive_inactive_heroes(side)
    local candidate_index = 1
    for slot_index = 1, match.config.rules.active_slot_count do
        local slot = side.slots[slot_index]
        if slot.hero_id == 0
                and candidate_index <= #candidates then
            local hero = candidates[candidate_index]
            candidate_index = candidate_index + 1
            hero.active_slot = slot_index
            slot.hero_id = hero.hero_id
            slot.troop_type = hero.troop_type
            slot.troop_count = 0
            slot.troop_hp_fp = 0
        end
    end
    local positioned, position_error =
        Match_ApplyFormationPositionsInPlace(
            match, side_id)
    if not positioned then
        return false, position_error
    end
    return Match_AutoAverageTroopsInPlace(
        match, side_id)
end

function Match_PrepareRoundInPlace(match)
    if type(match) ~= "table"
            or match.phase ~= "round_prep" then
        return false, "phase_not_round_prep"
    end
    local own_ok, own_error =
        formation_prepare_side(match, "own")
    if not own_ok then
        return false, own_error
    end
    local enemy_ok, enemy_error =
        formation_prepare_side(match, "enemy")
    if not enemy_ok then
        return false, enemy_error
    end
    return true, {
        own_active = Match_CountActiveSlots(
            match.sides.own),
        enemy_active = Match_CountActiveSlots(
            match.sides.enemy),
    }
end

function Match_PrepareRound(match)
    if type(match) ~= "table"
            or match.phase ~= "round_prep" then
        return false, "phase_not_round_prep"
    end
    local working = Match_CloneForMutation(match)
    local prepared, prepare_payload =
        Match_PrepareRoundInPlace(working)
    if not prepared then
        return false, prepare_payload
    end
    local valid, invariant_error =
        Match_AssertInvariants(working)
    if not valid then
        return false, invariant_error
    end
    Match_ReplaceTableContents(match, working)
    return true, prepare_payload
end

function Match_SetFormation(match, side_id, formation_id)
    if type(match) ~= "table"
            or match.phase ~= "round_prep" then
        return false, "phase_not_round_prep"
    end
    if not formation_valid_side(side_id) then
        return false, "side_invalid"
    end
    if not formation_is_integer(formation_id)
            or match.config.formation_by_id[
                formation_id] == nil then
        return false, "formation_invalid"
    end
    local working = Match_CloneForMutation(match)
    working.sides[side_id].formation_id = formation_id
    local positioned, position_error =
        Match_ApplyFormationPositionsInPlace(
            working, side_id)
    if not positioned then
        return false, position_error
    end
    local valid, invariant_error =
        Match_AssertInvariants(working)
    if not valid then
        return false, invariant_error
    end
    Match_ReplaceTableContents(match, working)
    return true, {
        side = side_id,
        formation_id = formation_id,
    }
end

local function formation_adjust_target(
        match, side, slot, action)
    local current = slot.troop_count
    local cap = match.config.rules.slot_troop_cap
    local step = match.config.rules.troop_adjust_step
    if action == "plus" then
        return math.min(
            cap,
            (math.floor(current / step) + 1) * step)
    end
    if action == "minus" then
        if current <= 0 then
            return 0
        end
        return math.max(
            0,
            math.floor((current - 1) / step) * step)
    end
    if action == "max" then
        return math.min(cap, current + side.reserve_troops)
    end
    return nil
end

function Match_AdjustTroops(
        match, side_id, slot_index, action)
    if type(match) ~= "table"
            or match.phase ~= "round_prep" then
        return false, "phase_not_round_prep"
    end
    if not formation_valid_side(side_id) then
        return false, "side_invalid"
    end
    if action == "all_max" then
        local working = Match_CloneForMutation(match)
        local adjusted, adjust_payload =
            Match_AutoAverageTroopsInPlace(
                working, side_id)
        if not adjusted then
            return false, adjust_payload
        end
        local valid, invariant_error =
            Match_AssertInvariants(working)
        if not valid then
            return false, invariant_error
        end
        Match_ReplaceTableContents(match, working)
        return true, adjust_payload
    end
    if not formation_is_integer(slot_index)
            or slot_index < 1
            or slot_index
                > match.config.rules.active_slot_count then
        return false, "slot_invalid"
    end
    local side = match.sides[side_id]
    local slot = side.slots[slot_index]
    if slot.hero_id == 0 then
        return false, "slot_empty"
    end
    local target = formation_adjust_target(
        match, side, slot, action)
    if target == nil then
        return false, "troop_adjust_action_invalid"
    end
    local adjusted, adjust_payload =
        Match_SetSlotTroops(
            match, side_id, slot_index, target)
    if not adjusted then
        return false, adjust_payload
    end
    return true, {
        side = side_id,
        slot = slot_index,
        action = action,
        troop_count =
            match.sides[side_id].slots[
                slot_index].troop_count,
    }
end

print("[match_formation] formations and troop planning loaded")
