local MATCH_MOVE_CELL_FP = 1000000

local function navigation_valid_side(side_id)
    return side_id == "own" or side_id == "enemy"
end

local function navigation_other_side(side_id)
    return side_id == "own" and "enemy" or "own"
end

local function navigation_distance(left, right)
    return math.abs(left.row - right.row)
        + math.abs(left.col - right.col)
end

local function navigation_position_key(row, col)
    return tostring(row) .. ":" .. tostring(col)
end

function Match_GetEntity(match, entity_id)
    if type(match) ~= "table"
            or type(match.sides) ~= "table"
            or type(entity_id) ~= "number" then
        return nil, nil
    end
    local side_order = { "own", "enemy" }
    for side_index = 1, #side_order do
        local side_id = side_order[side_index]
        local side = match.sides[side_id]
        if type(side) == "table" then
            for slot_index = 1, #side.slots do
                local slot = side.slots[slot_index]
                if slot.entity_id == entity_id
                        and slot.hero_id ~= 0 then
                    return slot, side_id
                end
            end
        end
    end
    return nil, nil
end

local function navigation_entity_alive(
        match, slot, side_id)
    if slot == nil
            or slot.hero_id == 0
            or slot.row <= 0
            or slot.col <= 0 then
        return false
    end
    local side = match.sides[side_id]
    local hero = side
        and side.hero_by_id[slot.hero_id] or nil
    return hero ~= nil and hero.alive and hero.hp_fp > 0
end

local function navigation_current_positions(match)
    local result = {}
    local side_order = { "own", "enemy" }
    for side_index = 1, #side_order do
        local side_id = side_order[side_index]
        local side = match.sides[side_id]
        for slot_index = 1, #side.slots do
            local slot = side.slots[slot_index]
            if navigation_entity_alive(
                    match, slot, side_id) then
                result[navigation_position_key(
                    slot.row, slot.col)] =
                    slot.entity_id
            end
        end
    end
    return result
end

local function navigation_route_distance(
        match, source, target)
    local occupied = navigation_current_positions(match)
    local path = Path_Find(
        match.config.grid.rows,
        match.config.grid.cols,
        source.row,
        source.col,
        target.row,
        target.col,
        function(row, col)
            local entity_id = occupied[
                navigation_position_key(row, col)]
            return entity_id ~= nil
                and entity_id ~= source.entity_id
                and entity_id ~= target.entity_id
        end)
    if path == nil then
        return nil
    end
    return #path - 1
end

function Match_IsInAttackRange(match, source, target)
    if type(match) ~= "table"
            or type(source) ~= "table"
            or type(target) ~= "table"
            or source.hero_id == 0
            or target.hero_id == 0 then
        return false
    end
    local troop =
        match.config.troop_by_type[source.troop_type]
    if troop == nil then
        return false
    end
    return navigation_distance(source, target)
        <= troop.attack_range
end

local function navigation_target_screened(
        match, source, target, target_side_id)
    if source.troop_type ~= 3
            or source.col ~= target.col then
        return false
    end
    local direction = target.row > source.row and 1 or -1
    local target_distance =
        math.abs(target.row - source.row)
    local target_side = match.sides[target_side_id]
    for slot_index = 1, #target_side.slots do
        local other = target_side.slots[slot_index]
        if other.entity_id ~= target.entity_id
                and navigation_entity_alive(
                    match, other, target_side_id)
                and other.col == target.col then
            local delta = other.row - source.row
            if delta * direction > 0
                    and math.abs(delta) < target_distance then
                return true
            end
        end
    end
    return false
end

local function navigation_locked_target_valid(
        match, side_id, source)
    if source.target_entity_id == 0 then
        return false
    end
    local target, target_side_id = Match_GetEntity(
        match, source.target_entity_id)
    return target ~= nil
        and target_side_id == navigation_other_side(side_id)
        and navigation_entity_alive(
            match, target, target_side_id)
end

local function navigation_is_support(match, target)
    local hero = match.config.hero_by_id[target.hero_id]
    return hero ~= nil
        and hero.role:find("辅助", 1, true) ~= nil
end

local function navigation_target_exposed(
        match, source, target, target_side_id)
    local target_side = match.sides[target_side_id]
    if source.col ~= target.col then
        return true
    end
    local direction = target.row > source.row and 1 or -1
    local target_distance = math.abs(target.row - source.row)
    for slot_index = 1, #target_side.slots do
        local blocker = target_side.slots[slot_index]
        if blocker.entity_id ~= target.entity_id
                and blocker.troop_type ~= 3
                and navigation_entity_alive(
                    match, blocker, target_side_id)
                and blocker.col == target.col then
            local delta = blocker.row - source.row
            if delta * direction > 0
                    and math.abs(delta) < target_distance then
                return false
            end
        end
    end
    return true
end

local function navigation_shield_intercept_bonus(
        match, side_id, source, target,
        target_side_id, route_distance, nearest_distance)
    if source.troop_type ~= 1
            or target.troop_type == 3
            or route_distance == nil
            or nearest_distance == nil
            or route_distance - nearest_distance
                > match.config.rules.shield_intercept_max_detour then
        return 0
    end
    local side = match.sides[side_id]
    local target_troop =
        match.config.troop_by_type[target.troop_type]
    if target_troop == nil then
        return 0
    end
    for slot_index = 1, #side.slots do
        local ally = side.slots[slot_index]
        if ally.troop_type == 3
                and navigation_entity_alive(
                    match, ally, side_id)
                and navigation_distance(ally, target)
                    <= target_troop.attack_range then
            return match.config.rules.shield_intercept_score
        end
    end
    return 0
end

local function navigation_formation_assist(
        match, side_id, source, target)
    local side = match.sides[side_id]
    local formation = match.config.formation_by_id[
        side.formation_id]
    if formation == nil
            or formation.assist_slot <= 0
            or source.index == formation.assist_slot then
        return 0
    end
    local assisted = side.slots[formation.assist_slot]
    if assisted ~= nil
            and assisted.target_entity_id == target.entity_id then
        return match.config.rules.formation_assist_score
    end
    return 0
end

local function navigation_troop_preference(
        match, source, target, target_side_id,
        route_distance, nearest_distance)
    if source.troop_type == 2
            and target.troop_type == 4
            and route_distance ~= nil then
        return match.config.rules.spear_cavalry_score
    end
    if source.troop_type == 4
            and (target.troop_type == 3
                or navigation_is_support(match, target))
            and navigation_target_exposed(
                match, source, target, target_side_id)
            and route_distance ~= nil
            and nearest_distance ~= nil
            and route_distance - nearest_distance
                <= match.config.rules
                    .cavalry_exposed_max_detour then
        return match.config.rules
            .cavalry_exposed_score
    end
    return 0
end

local function navigation_target_score(
        match, side_id, source, target,
        target_side_id, route_distance, nearest_distance)
    local col_distance =
        math.abs(source.col - target.col)
    local score
    if col_distance == 0 then
        score = match.config.rules.same_col_score
    elseif col_distance == 1 then
        score = match.config.rules.adjacent_col_score
    else
        score = match.config.rules.far_col_score
    end
    score = score
        + (route_distance
                or navigation_distance(source, target))
            * match.config.rules.path_cell_score
        + navigation_formation_assist(
            match, side_id, source, target)
        + navigation_troop_preference(
            match,
            source,
            target,
            target_side_id,
            route_distance,
            nearest_distance)
        + navigation_shield_intercept_bonus(
            match,
            side_id,
            source,
            target,
            target_side_id,
            route_distance,
            nearest_distance)
        + (Match_GetTargetScoreDelta ~= nil
            and Match_GetTargetScoreDelta(
                source, target) or 0)
    if source.target_entity_id == target.entity_id
            and source.troop_type ~= 3
            and Match_IsInAttackRange(
                match, source, target) then
        score = score
            + match.config.rules.locked_target_score
    end
    return score
end

function Match_SelectTarget(match, side_id, slot_index)
    if type(match) ~= "table"
            or not navigation_valid_side(side_id)
            or type(slot_index) ~= "number"
            or slot_index ~= math.floor(slot_index)
            or slot_index < 1
            or slot_index
                > match.config.rules.active_slot_count then
        return 0, "target_source_invalid"
    end
    local source = match.sides[side_id].slots[slot_index]
    if not navigation_entity_alive(
            match, source, side_id) then
        return 0, "target_source_inactive"
    end
    local target_side_id = navigation_other_side(side_id)
    local target_side = match.sides[target_side_id]
    local candidates = {}
    local nearest_distance = nil
    for target_index = 1, #target_side.slots do
        local target = target_side.slots[target_index]
        if navigation_entity_alive(
                match, target, target_side_id)
                and not navigation_target_screened(
                    match,
                    source,
                    target,
                    target_side_id) then
            local route_distance =
                navigation_route_distance(
                    match, source, target)
            candidates[#candidates + 1] = {
                target = target,
                route_distance = route_distance,
            }
            if route_distance ~= nil
                    and (nearest_distance == nil
                        or route_distance
                            < nearest_distance) then
                nearest_distance = route_distance
            end
        end
    end
    local best = nil
    local best_score = nil
    for candidate_index = 1, #candidates do
        local candidate = candidates[candidate_index]
        local target = candidate.target
        local score = navigation_target_score(
            match,
            side_id,
            source,
            target,
            target_side_id,
            candidate.route_distance,
            nearest_distance)
        if best == nil
                or score < best_score
                or (score == best_score
                    and target.entity_id
                        < best.entity_id) then
            best = target
            best_score = score
        end
    end
    if best == nil then
        return 0, "target_missing"
    end
    return best.entity_id, best_score
end

local function navigation_build_path(
        match, side_id, source, target)
    if Path_Find == nil then
        return nil, "path_api_missing"
    end
    local occupied = navigation_current_positions(match)
    local path = Path_Find(
        match.config.grid.rows,
        match.config.grid.cols,
        source.row,
        source.col,
        target.row,
        target.col,
        function(row, col)
            local entity_id = occupied[
                navigation_position_key(row, col)]
            return entity_id ~= nil
                and entity_id ~= source.entity_id
                and entity_id ~= target.entity_id
        end)
    if path == nil then
        return nil, "path_unavailable"
    end
    return path, nil
end

local function navigation_hero_attack_locked(slot, now_ms)
    return type(slot.hero_attack) == "table"
        and now_ms < slot.hero_attack.finish_due_time_ms
end

local function navigation_ensure_target_and_path(
        match, side_id, slot, tick_ms, now_ms)
    slot.target_refresh_elapsed_ms =
        slot.target_refresh_elapsed_ms + tick_ms
    local target_changed = false
    if not navigation_locked_target_valid(
            match, side_id, slot)
            or slot.target_refresh_elapsed_ms
                >= match.config.rules.target_refresh_ms then
        local previous = slot.target_entity_id
        local target_id = Match_SelectTarget(
            match, side_id, slot.index)
        slot.target_entity_id = target_id or 0
        slot.target_refresh_elapsed_ms = 0
        target_changed =
            previous ~= slot.target_entity_id
    end
    local target, target_side_id =
        Match_GetEntity(match, slot.target_entity_id)
    if target == nil then
        slot.path = {
            { r = slot.row, c = slot.col },
        }
        slot.path_index = 1
        slot.reservation = {}
        slot.in_attack_range = false
        return nil, nil, target_changed
    end

    slot.in_attack_range =
        Match_IsInAttackRange(match, slot, target)
    if slot.in_attack_range then
        slot.reservation = {}
        slot.blocked_ms = 0
        if not navigation_hero_attack_locked(slot, now_ms) then
            local _, horizontal =
                Match_ResolveAttackSemantic(slot, target)
            slot.last_horizontal_facing = horizontal
            slot.facing_semantic = horizontal == "left"
                and "combat_idle_left" or "combat_idle"
        end
        return target, target_side_id, target_changed
    end

    local current_path_cell =
        slot.path[slot.path_index]
    local path_invalid = target_changed
        or #slot.path == 0
        or current_path_cell == nil
        or current_path_cell.r ~= slot.row
        or current_path_cell.c ~= slot.col
    if path_invalid then
        local path = navigation_build_path(
            match, side_id, slot, target)
        if path ~= nil then
            slot.path = path
            slot.path_index = 1
        else
            slot.path = {
                { r = slot.row, c = slot.col },
            }
            slot.path_index = 1
        end
    end
    return target, target_side_id, target_changed
end

local function navigation_collect_active(match)
    local result = {}
    local side_order = { "own", "enemy" }
    for side_index = 1, #side_order do
        local side_id = side_order[side_index]
        local side = match.sides[side_id]
        for slot_index = 1, #side.slots do
            local slot = side.slots[slot_index]
            if navigation_entity_alive(
                    match, slot, side_id) then
                result[#result + 1] = {
                    side_id = side_id,
                    slot_index = slot_index,
                    entity_id = slot.entity_id,
                }
            end
        end
    end
    table.sort(result, function(left, right)
        return left.entity_id < right.entity_id
    end)
    return result
end

local function navigation_build_reservations(
        match, active, occupied, now_ms)
    local reserved = {}
    for active_index = 1, #active do
        local item = active[active_index]
        local slot =
            match.sides[item.side_id].slots[
                item.slot_index]
        slot.reservation = {}
        local movement_controlled =
            Match_HasControl ~= nil
            and (Match_HasControl(slot, "stun")
                or Match_HasControl(slot, "root"))
        if not slot.in_attack_range
                and not navigation_hero_attack_locked(
                    slot, now_ms)
                and not movement_controlled then
            local max_index = math.min(
                #slot.path,
                slot.path_index
                    + match.config.rules.reservation_distance)
            for path_index = slot.path_index + 1, max_index do
                local cell = slot.path[path_index]
                local key = navigation_position_key(
                    cell.r, cell.c)
                local occupant = occupied[key]
                if (occupant ~= nil
                        and occupant ~= slot.entity_id)
                        or reserved[key] ~= nil then
                    break
                end
                reserved[key] = slot.entity_id
                slot.reservation[
                    #slot.reservation + 1] = {
                    r = cell.r,
                    c = cell.c,
                }
            end
        end
    end
    return reserved
end

function Match_ResolveMoveSemantic(
        from_row, from_col, to_row, to_col)
    if to_col > from_col then
        return "walk", "right"
    end
    if to_col < from_col then
        return "walk_left", "left"
    end
    if to_row < from_row then
        return "walk_up", nil
    end
    if to_row > from_row then
        return "walk_down", nil
    end
    return nil, nil
end

local function navigation_apply_facing(
        slot, from_row, from_col)
    local semantic, horizontal =
        Match_ResolveMoveSemantic(
            from_row,
            from_col,
            slot.row,
            slot.col)
    if semantic ~= nil then
        slot.facing_semantic = semantic
    end
    if horizontal ~= nil then
        slot.last_horizontal_facing =
            horizontal
    end
end

local function navigation_mutate_tick(match, tick_ms, batch_id)
    local now_ms = match.round_elapsed_ms + tick_ms
    local active = navigation_collect_active(match)
    for active_index = 1, #active do
        local item = active[active_index]
        local slot =
            match.sides[item.side_id].slots[
                item.slot_index]
        local previous_target =
            slot.target_entity_id
        navigation_ensure_target_and_path(
            match, item.side_id, slot, tick_ms, now_ms)
        if previous_target ~= slot.target_entity_id
                and Match_RecordEvent ~= nil then
            Match_RecordEvent(
                match,
                batch_id,
                "navigation.target",
                item.side_id,
                slot.index,
                {
                    entity_id = slot.entity_id,
                    target_entity_id =
                        slot.target_entity_id,
                })
        end
        local movement_controlled =
            Match_HasControl ~= nil
            and (Match_HasControl(slot, "stun")
                or Match_HasControl(slot, "root"))
        if not slot.in_attack_range
                and not navigation_hero_attack_locked(
                    slot, now_ms)
                and not movement_controlled then
            local troop =
                match.config.troop_by_type[
                    slot.troop_type]
            local move_speed_bp = 0
            if Match_GetMoveSpeedBp ~= nil then
                move_speed_bp = Match_GetMoveSpeedBp(
                    match, item.side_id, slot)
            elseif Match_GetModifierBp ~= nil then
                move_speed_bp = Match_GetModifierBp(
                    slot, "move_speed_bp")
            end
            local move_speed_milli = math.max(
                100,
                troop.move_speed_milli
                    + Match_FloorMulBp(
                        troop.move_speed_milli,
                        move_speed_bp))
            slot.move_progress_fp =
                slot.move_progress_fp
                + move_speed_milli * tick_ms
        end
    end

    local occupied = navigation_current_positions(match)
    local reserved = navigation_build_reservations(
        match, active, occupied, now_ms)
    for active_index = 1, #active do
        local item = active[active_index]
        local slot =
            match.sides[item.side_id].slots[
                item.slot_index]
        local movement_controlled =
            Match_HasControl ~= nil
            and (Match_HasControl(slot, "stun")
                or Match_HasControl(slot, "root"))
        if not slot.in_attack_range
                and not navigation_hero_attack_locked(
                    slot, now_ms)
                and not movement_controlled
                and slot.move_progress_fp
                    >= MATCH_MOVE_CELL_FP then
            local desired = slot.reservation[1]
            if desired == nil
                    or reserved[navigation_position_key(
                        desired.r, desired.c)]
                        ~= slot.entity_id then
                slot.blocked_ms =
                    slot.blocked_ms + tick_ms
            else
                local from_row = slot.row
                local from_col = slot.col
                slot.row = desired.r
                slot.col = desired.c
                slot.path_index = slot.path_index + 1
                slot.move_progress_fp =
                    slot.move_progress_fp
                    - MATCH_MOVE_CELL_FP
                slot.blocked_ms = 0
                navigation_apply_facing(
                    slot, from_row, from_col)
                if Match_RecordEvent ~= nil then
                    Match_RecordEvent(
                        match,
                        batch_id,
                        "navigation.moved",
                        item.side_id,
                        slot.index,
                        {
                            entity_id = slot.entity_id,
                            from_row = from_row,
                            from_col = from_col,
                            row = slot.row,
                            col = slot.col,
                            facing = slot.facing_semantic,
                        })
                end
            end
            if slot.blocked_ms
                    >= match.config.rules.blocked_repath_ms then
                slot.path = {
                    { r = slot.row, c = slot.col },
                }
                slot.path_index = 1
                slot.reservation = {}
                slot.target_refresh_elapsed_ms =
                    match.config.rules.target_refresh_ms
                slot.blocked_ms = 0
            end
        end
    end
    return true, nil
end

function Match_NavigationMutateInPlace(
        match, tick_ms, batch_id)
    return navigation_mutate_tick(
        match, tick_ms, batch_id)
end

function Match_NavigationStep(match)
    if type(match) ~= "table" then
        return false, "match_invalid"
    end
    if match.phase ~= "round_combat" then
        return false, "phase_not_round_combat"
    end
    local working = Match_CloneForMutation(match)
    local tick_ms = working.config.rules.logic_tick_ms
    local batch_id = working.last_batch_id + 1
    local moved, move_error =
        Match_NavigationMutateInPlace(
            working, tick_ms, batch_id)
    if not moved then
        return false, move_error
    end
    local advanced, advance_payload =
        Match_ApplyEventBatch(
            working, batch_id, tick_ms, {})
    if not advanced then
        return false, advance_payload
    end
    local valid, invariant_error =
        Match_AssertInvariants(working)
    if not valid then
        return false, invariant_error
    end
    Match_ReplaceTableContents(match, working)
    return true, {
        batch_id = batch_id,
        phase = match.phase,
        round = match.round_index,
    }
end

print("[match_navigation] authoritative targeting and movement loaded")
