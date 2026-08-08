local function siege_is_integer(value)
    return type(value) == "number"
        and value == math.floor(value)
end

local function siege_valid_side(side_id)
    return side_id == "own" or side_id == "enemy"
end

local function siege_other_side(side_id)
    return side_id == "own" and "enemy" or "own"
end

local function siege_largest_remainder(total, weights)
    local result = {}
    local remainder_rows = {}
    local weight_total = 0
    for index = 1, #weights do
        local weight = math.max(0, weights[index] or 0)
        weight_total = weight_total + weight
        result[index] = 0
    end
    if total <= 0 or weight_total <= 0 then
        return result
    end

    local assigned = 0
    for index = 1, #weights do
        local numerator =
            total * math.max(0, weights[index] or 0)
        local base = math.floor(numerator / weight_total)
        result[index] = base
        assigned = assigned + base
        remainder_rows[index] = {
            index = index,
            remainder = numerator - base * weight_total,
        }
    end
    table.sort(remainder_rows, function(left, right)
        if left.remainder ~= right.remainder then
            return left.remainder > right.remainder
        end
        return left.index < right.index
    end)
    local remaining = total - assigned
    for index = 1, remaining do
        local row = remainder_rows[index]
        result[row.index] = result[row.index] + 1
    end
    return result
end

local function siege_clear_slot_effects(slot)
    if Match_EffectClearSlotInPlace ~= nil then
        Match_EffectClearSlotInPlace(slot)
    end
    slot.squad_shield_fp = 0
    slot.hero_shield_fp = 0
    slot.general_mitigation_bp = 0
    slot.troop_mitigation_bp = 0
    slot.hero_mitigation_bp = 0
end

local function siege_active_slot_power_fp(
        match, side_id, slot_index)
    local side = match.sides[side_id]
    local slot = side.slots[slot_index]
    if slot.hero_id == 0 then
        return 0
    end
    local hero = side.hero_by_id[slot.hero_id]
    if hero == nil or not hero.alive then
        return 0
    end
    local rules = match.config.rules
    local troop_part = math.floor(
        rules.effective_power_troop_bp
            * slot.troop_count
            / rules.slot_troop_cap)
    local hero_part = math.floor(
        rules.effective_power_hero_bp
            * hero.hp_fp
            / hero.max_hp_fp)
    return troop_part + hero_part
end

function Match_PreviewRetreatLoss(match, side_id)
    if type(match) ~= "table"
            or type(match.config) ~= "table"
            or not siege_valid_side(side_id)
            or type(match.sides) ~= "table"
            or type(match.sides[side_id]) ~= "table" then
        return nil, "side_invalid"
    end
    local side = match.sides[side_id]
    local weights = {}
    local total_troops = 0
    for slot_index = 1,
            match.config.rules.active_slot_count do
        local slot = side.slots[slot_index]
        local count = slot.hero_id ~= 0
            and slot.troop_count or 0
        weights[slot_index] = count
        total_troops = total_troops + count
    end
    local total_loss = Match_CeilDiv(
        total_troops
            * match.config.rules.retreat_troop_loss_bp,
        10000)
    local allocations =
        siege_largest_remainder(total_loss, weights)
    local slots = {}
    for slot_index = 1,
            match.config.rules.active_slot_count do
        local slot = side.slots[slot_index]
        local hero = slot.hero_id ~= 0
            and side.hero_by_id[slot.hero_id]
            or nil
        local pre_zero =
            hero ~= nil and slot.troop_count == 0
        slots[slot_index] = {
            slot = slot_index,
            hero_id = slot.hero_id,
            troop_count = slot.troop_count,
            troop_loss = allocations[slot_index] or 0,
            pre_zero_troops = pre_zero,
            hero_loss_fp = pre_zero
                and Match_FloorMulBp(
                    hero.max_hp_fp,
                    match.config.rules
                        .retreat_zero_troop_hero_loss_bp)
                or 0,
        }
    end
    return {
        side = side_id,
        total_troops = total_troops,
        total_loss = total_loss,
        slots = slots,
    }, nil
end

function Match_ApplyRetreatLossInPlace(
        match, side_id, reason, batch_id)
    local preview, preview_error =
        Match_PreviewRetreatLoss(match, side_id)
    if preview == nil then
        return false, preview_error
    end
    local side = match.sides[side_id]
    local hero_losses = {}
    for slot_index = 1,
            match.config.rules.active_slot_count do
        local slot = side.slots[slot_index]
        local slot_preview = preview.slots[slot_index]
        if slot.hero_id ~= 0 then
            local old_troop_count = slot.troop_count
            local old_visual_count, old_visual_error =
                Match_TroopVisualCount(
                    match.config, old_troop_count)
            if old_visual_count == nil then
                return false, old_visual_error
            end
            siege_clear_slot_effects(slot)
            local troop_loss = math.min(
                slot_preview.troop_loss,
                slot.troop_count)
            slot.troop_count =
                slot.troop_count - troop_loss
            side.permanent_troop_loss =
                side.permanent_troop_loss + troop_loss
            slot.troop_hp_fp = Match_TroopHpForCount(
                match.config,
                slot.troop_type,
                slot.troop_count)
            local new_visual_count, new_visual_error =
                Match_TroopVisualCount(
                    match.config, slot.troop_count)
            if new_visual_count == nil then
                return false, new_visual_error
            end
            slot_preview.old_troop_count = old_troop_count
            slot_preview.new_troop_count = slot.troop_count
            slot_preview.old_visual_count = old_visual_count
            slot_preview.new_visual_count = new_visual_count
            if Match_ResetTroopPulseInPlace ~= nil then
                Match_ResetTroopPulseInPlace(slot)
            end
            if slot_preview.hero_loss_fp > 0 then
                local loss_ok, loss_payload =
                    Match_ApplyRawHeroLossInPlace(
                        match,
                        side_id,
                        slot_index,
                        slot_preview.hero_loss_fp)
                if not loss_ok then
                    return false, loss_payload
                end
                hero_losses[slot_index] = loss_payload
            end
        end
    end
    if Match_RecordEvent ~= nil then
        Match_RecordEvent(
            match,
            batch_id,
            "retreat.applied",
            side_id,
            0,
            {
                reason = reason or "retreat",
                total_troops = preview.total_troops,
                total_loss = preview.total_loss,
                slots = preview.slots,
                hero_losses = hero_losses,
            })
    end
    return true, preview
end

function Match_RequestRetreat(match, side_id, held_ms)
    if type(match) ~= "table" then
        return false, "match_invalid"
    end
    if match.phase ~= "round_combat" then
        return false, "phase_not_round_combat"
    end
    if not siege_valid_side(side_id) then
        return false, "side_invalid"
    end
    if not siege_is_integer(held_ms)
            or held_ms
                < match.config.rules.retreat_hold_ms then
        return false, "retreat_hold_incomplete"
    end
    if match.pending_retreat[side_id] ~= nil then
        return true, Match_DeepCopy(
            match.pending_retreat[side_id])
    end
    local working = Match_CloneForMutation(match)
    working.pending_retreat[side_id] = {
        side = side_id,
        held_ms = held_ms,
        requested_batch_id = working.last_batch_id,
    }
    local valid, invariant_error =
        Match_AssertInvariants(working)
    if not valid then
        return false, invariant_error
    end
    Match_ReplaceTableContents(match, working)
    return true, Match_DeepCopy(
        match.pending_retreat[side_id])
end

function Match_StartSiegeInPlace(
        match, attacker_side, reason, batch_id)
    if type(match) ~= "table"
            or match.phase ~= "round_combat" then
        return false, "phase_cannot_start_siege"
    end
    if not siege_valid_side(attacker_side) then
        return false, "side_invalid"
    end
    if Match_CountActiveSlots(
            match.sides[attacker_side]) == 0 then
        return false, "siege_source_empty"
    end
    local defender_side =
        siege_other_side(attacker_side)
    local power_bp =
        Match_EffectivePowerBp(
            match, attacker_side)
    local rules = match.config.rules
    local pool_bp = rules.siege_base_bp
        + math.floor(
            rules.siege_power_bp
                * power_bp
                / 10000)
    local camp =
        match.sides[defender_side]
            .fortifications.camp
    local total_pool_fp = math.floor(
        camp.max_hp_fp * pool_bp / 10000)
    local beat_weights = {}
    for index = 1, rules.siege_beat_count do
        beat_weights[index] = 1
    end
    local beat_amounts =
        siege_largest_remainder(
            total_pool_fp, beat_weights)

    local side_order = { "own", "enemy" }
    for side_index = 1, #side_order do
        local side = match.sides[
            side_order[side_index]]
        for slot_index = 1, #side.slots do
            siege_clear_slot_effects(
                side.slots[slot_index])
        end
    end
    match.phase = "round_siege"
    match.phase_started_global_ms =
        match.global_elapsed_ms
    match.pending_round_watchdog = false
    match.pending_retreat = {
        own = nil,
        enemy = nil,
    }
    match.siege = {
        attacker_side = attacker_side,
        defender_side = defender_side,
        reason = reason or "round_win",
        total_pool_fp = total_pool_fp,
        team_power_bp = power_bp,
        beat_amounts = beat_amounts,
        next_beat = 1,
        elapsed_ms = 0,
        camp_damage_applied_fp = 0,
        building_damage_applied_fp = 0,
    }
    if Match_RecordEvent ~= nil then
        Match_RecordEvent(
            match,
            batch_id,
            "siege.started",
            attacker_side,
            0,
            Match_DeepCopy(match.siege))
    end
    return true, Match_DeepCopy(match.siege)
end

function Match_ProcessPendingRetreatInPlace(
        match, batch_id)
    if type(match) ~= "table"
            or match.phase ~= "round_combat" then
        return false, "phase_not_round_combat"
    end
    local own_request =
        match.pending_retreat.own
    local enemy_request =
        match.pending_retreat.enemy
    local own_due = own_request ~= nil
        and batch_id
            > own_request.requested_batch_id
    local enemy_due = enemy_request ~= nil
        and batch_id
            > enemy_request.requested_batch_id
    if not own_due and not enemy_due then
        return true, {
            accepted = false,
            phase = match.phase,
        }
    end

    if own_due and enemy_due then
        local own_ok, own_error =
            Match_ApplyRetreatLossInPlace(
                match, "own", "mutual_retreat", batch_id)
        if not own_ok then
            return false, own_error
        end
        local enemy_ok, enemy_error =
            Match_ApplyRetreatLossInPlace(
                match, "enemy", "mutual_retreat", batch_id)
        if not enemy_ok then
            return false, enemy_error
        end
        local result = {
            winner = "draw",
            reason = "mutual_retreat",
            siege_eligible = false,
        }
        local resolved, resolve_error =
            Match_FinalizeRoundInPlace(
                match, result, batch_id)
        if not resolved then
            return false, resolve_error
        end
        return true, {
            accepted = true,
            sides = { "own", "enemy" },
            phase = match.phase,
        }
    end

    local retreating_side =
        own_due and "own" or "enemy"
    local winner =
        siege_other_side(retreating_side)
    local loss_ok, loss_error =
        Match_ApplyRetreatLossInPlace(
            match,
            retreating_side,
            "active_retreat",
            batch_id)
    if not loss_ok then
        return false, loss_error
    end
    local started, start_error =
        Match_StartSiegeInPlace(
            match,
            winner,
            "active_retreat",
            batch_id)
    if not started then
        return false, start_error
    end
    return true, {
        accepted = true,
        side = retreating_side,
        winner = winner,
        phase = match.phase,
    }
end

local function siege_slot_for_entity(
        match, side_id, entity_id)
    local side = match.sides[side_id]
    for slot_index = 1, #side.slots do
        local slot = side.slots[slot_index]
        if slot.entity_id == entity_id
                and slot.hero_id ~= 0 then
            return slot
        end
    end
    return nil
end

local function siege_in_tower_zone(
        match, defender_side, slot)
    local zone_rows =
        match.config.rules.tower_zone_rows
    if defender_side == "own" then
        return slot.row
            >= match.config.grid.rows
                - zone_rows + 1
    end
    return slot.row <= zone_rows
end

local function siege_select_tower_target(
        match, defender_side, tower, immediate)
    local target_side =
        siege_other_side(defender_side)
    local side = match.sides[target_side]
    local best
    local best_distance
    for slot_index = 1, #side.slots do
        local slot = side.slots[slot_index]
        if slot.hero_id ~= 0
                and (immediate
                    or siege_in_tower_zone(
                        match,
                        defender_side,
                        slot)) then
            local distance =
                math.abs(tower.row - slot.row)
                + math.abs(tower.col - slot.col)
            if best == nil
                    or distance < best_distance
                    or (distance == best_distance
                        and slot.entity_id
                            < best.entity_id) then
                best = slot
                best_distance = distance
            end
        end
    end
    return best
end

function Match_BuildTowerCommands(
        match, defender_side, tick_ms, immediate)
    if type(match) ~= "table"
            or not siege_valid_side(defender_side)
            or not siege_is_integer(tick_ms)
            or tick_ms < 0 then
        return nil, "tower_input_invalid"
    end
    local commands = {}
    local target_side =
        siege_other_side(defender_side)
    local towers = {
        match.sides[defender_side]
            .fortifications.towers.left,
        match.sides[defender_side]
            .fortifications.towers.right,
    }
    for tower_index = 1, #towers do
        local tower = towers[tower_index]
        if tower.hp_fp <= 0 then
            tower.target_entity_id = 0
            tower.attack_elapsed_ms = 0
            tower.has_fired = false
        else
            local target
            if tower.target_entity_id ~= 0 then
                target = siege_slot_for_entity(
                    match,
                    target_side,
                    tower.target_entity_id)
                if target ~= nil
                        and not immediate
                        and not siege_in_tower_zone(
                            match,
                            defender_side,
                            target) then
                    target = nil
                end
            end
            if target == nil then
                tower.target_entity_id = 0
                tower.attack_elapsed_ms = 0
                tower.has_fired = false
                target = siege_select_tower_target(
                    match,
                    defender_side,
                    tower,
                    immediate == true)
                if target ~= nil then
                    tower.target_entity_id =
                        target.entity_id
                end
            end
            if target ~= nil then
                local should_fire = immediate == true
                if not should_fire then
                    tower.attack_elapsed_ms =
                        tower.attack_elapsed_ms + tick_ms
                    local threshold =
                        tower.has_fired
                        and match.config.rules
                            .tower_interval_ms
                        or match.config.rules
                            .tower_windup_ms
                    should_fire =
                        tower.attack_elapsed_ms >= threshold
                end
                if should_fire then
                    commands[#commands + 1] = {
                        seq = 0,
                        kind = "normal_damage",
                        source_side = defender_side,
                        source_slot = 0,
                        source_kind = "tower",
                        source_building_id =
                            tower.building_id,
                        target_side = target_side,
                        target_slot = target.index,
                        amount_fp =
                            match.config.rules
                                .tower_damage
                            * match.config.rules
                                .fixed_point_scale,
                        source_key = immediate
                            and "tower:siege"
                            or "tower:realtime",
                        effect_sequence = tower_index,
                        siege_beat = immediate == true,
                    }
                    tower.attack_elapsed_ms = 0
                    tower.has_fired = true
                end
            end
        end
    end
    return commands, nil
end

local function siege_append_command(
        commands, kind, siege_state,
        source_slot, target_building, amount_fp,
        source_allocations)
    if amount_fp <= 0 then
        return
    end
    local command = {
        seq = 0,
        kind = kind,
        source_side = siege_state.attacker_side,
        source_slot = source_slot,
        source_kind = "unit",
        target_side = siege_state.defender_side,
        amount_fp = amount_fp,
        source_key = "siege:beat",
        effect_sequence = #commands + 1,
        siege_beat = true,
        source_allocations =
            Match_DeepCopy(source_allocations or {}),
    }
    if kind == "fortification_damage" then
        command.target_building_id =
            target_building.building_id
    end
    commands[#commands + 1] = command
end

local function siege_split_tower_layer(
        total, left, right)
    local left_capacity =
        left.hp_fp > 0 and left.hp_fp or 0
    local right_capacity =
        right.hp_fp > 0 and right.hp_fp or 0
    local left_amount = 0
    local right_amount = 0
    if left_capacity > 0 and right_capacity > 0 then
        left_amount = math.min(
            left_capacity,
            Match_CeilDiv(total, 2))
        right_amount = math.min(
            right_capacity,
            math.floor(total / 2))
        local remaining =
            total - left_amount - right_amount
        local left_room =
            left_capacity - left_amount
        local extra_left =
            math.min(remaining, left_room)
        left_amount = left_amount + extra_left
        remaining = remaining - extra_left
        local right_room =
            right_capacity - right_amount
        local extra_right =
            math.min(remaining, right_room)
        right_amount = right_amount + extra_right
    elseif left_capacity > 0 then
        left_amount =
            math.min(total, left_capacity)
    elseif right_capacity > 0 then
        right_amount =
            math.min(total, right_capacity)
    end
    return left_amount, right_amount,
        total - left_amount - right_amount
end

local function siege_build_beat_commands(
        match, beat_amount_fp)
    local state = match.siege
    local attacker =
        match.sides[state.attacker_side]
    local defender =
        match.sides[state.defender_side]
    local powers = {}
    local primary_slot = 0
    for slot_index = 1,
            match.config.rules.active_slot_count do
        powers[slot_index] =
            siege_active_slot_power_fp(
                match,
                state.attacker_side,
                slot_index)
        if primary_slot == 0
                and powers[slot_index] > 0 then
            primary_slot = slot_index
        end
    end
    if primary_slot == 0 then
        return {}, {
            source_empty = true,
            beat_amount_fp = beat_amount_fp,
        }
    end
    local allocations =
        siege_largest_remainder(
            beat_amount_fp, powers)
    local commands = {}
    local projected_barricade_hp = {}
    local tower_inputs = {}
    for col = 2, 4 do
        projected_barricade_hp[col] =
            defender.fortifications
                .barricades[col].hp_fp
    end

    for slot_index = 1, #allocations do
        local amount = allocations[slot_index]
        local slot = attacker.slots[slot_index]
        if amount > 0 and slot.hero_id ~= 0 then
            local barricade =
                defender.fortifications
                    .barricades[slot.col]
            if barricade ~= nil
                    and projected_barricade_hp[
                        slot.col] > 0 then
                local applied = math.min(
                    amount,
                    projected_barricade_hp[
                        slot.col])
                siege_append_command(
                    commands,
                    "fortification_damage",
                    state,
                    slot_index,
                    barricade,
                    applied,
                    {
                        {
                            slot = slot_index,
                            amount_fp = applied,
                        },
                    })
                projected_barricade_hp[
                    slot.col] =
                    projected_barricade_hp[
                        slot.col] - applied
                amount = amount - applied
            end
            tower_inputs[slot_index] = amount
        else
            tower_inputs[slot_index] = 0
        end
    end

    local tower_total = 0
    local source_allocations = {}
    for slot_index = 1, #tower_inputs do
        tower_total =
            tower_total + tower_inputs[slot_index]
        if tower_inputs[slot_index] > 0 then
            source_allocations[
                #source_allocations + 1] = {
                slot = slot_index,
                amount_fp =
                    tower_inputs[slot_index],
            }
        end
    end
    local left =
        defender.fortifications.towers.left
    local right =
        defender.fortifications.towers.right
    local left_amount
    local right_amount
    local camp_input
    left_amount, right_amount, camp_input =
        siege_split_tower_layer(
            tower_total, left, right)
    siege_append_command(
        commands,
        "fortification_damage",
        state,
        primary_slot,
        left,
        left_amount,
        source_allocations)
    siege_append_command(
        commands,
        "fortification_damage",
        state,
        primary_slot,
        right,
        right_amount,
        source_allocations)

    local camp_cap_fp =
        match.config.rules.siege_camp_damage_cap
            * match.config.rules.fixed_point_scale
    local camp_remaining_cap = math.max(
        0,
        camp_cap_fp
            - state.camp_damage_applied_fp)
    local camp_amount = math.min(
        camp_input,
        camp_remaining_cap,
        defender.fortifications.camp.hp_fp)
    siege_append_command(
        commands,
        "camp_damage",
        state,
        primary_slot,
        defender.fortifications.camp,
        camp_amount,
        source_allocations)

    local tower_commands, tower_error =
        Match_BuildTowerCommands(
            match,
            state.defender_side,
            0,
            true)
    if tower_commands == nil then
        return nil, tower_error
    end
    for index = 1, #tower_commands do
        commands[#commands + 1] =
            tower_commands[index]
    end
    for index = 1, #commands do
        commands[index].seq = index
        commands[index].amount_fp =
            commands[index].amount_fp or 0
    end
    return commands, {
        source_empty = false,
        beat_amount_fp = beat_amount_fp,
        source_allocations = allocations,
        barricade_damage_fp =
            beat_amount_fp
                - tower_total,
        tower_damage_fp =
            left_amount + right_amount,
        camp_damage_fp = camp_amount,
        discarded_fp =
            camp_input - camp_amount,
        tower_shots = #tower_commands,
    }
end

function Match_SiegeStep(match)
    if type(match) ~= "table" then
        return false, "match_invalid"
    end
    if match.phase ~= "round_siege"
            or type(match.siege) ~= "table" then
        return false, "phase_not_round_siege"
    end
    local working = Match_CloneForMutation(match)
    local tick_ms =
        working.config.rules.logic_tick_ms
    local batch_id = working.last_batch_id + 1
    local state = working.siege
    state.elapsed_ms =
        state.elapsed_ms + tick_ms
    local beat_due =
        state.elapsed_ms
            >= working.config.rules
                .siege_beat_interval_ms

    local commands = {}
    local beat_payload
    if beat_due then
        state.elapsed_ms =
            state.elapsed_ms
                - working.config.rules
                    .siege_beat_interval_ms
        local beat_amount =
            state.beat_amounts[
                state.next_beat] or 0
        commands, beat_payload =
            siege_build_beat_commands(
                working, beat_amount)
        if commands == nil then
            return false, beat_payload
        end
        if beat_payload.source_empty then
            local resolved, resolve_error =
                Match_FinalizeRoundInPlace(
                    working,
                    {
                        winner =
                            state.attacker_side,
                        reason = state.reason,
                        siege_eligible = true,
                        siege = {
                            total_pool_fp =
                                state.total_pool_fp,
                            completed_beats =
                                state.next_beat - 1,
                            source_empty = true,
                        },
                    },
                    batch_id)
            if not resolved then
                return false, resolve_error
            end
        end
    end

    local applied, apply_payload =
        Match_ApplyEventBatch(
            working,
            batch_id,
            tick_ms,
            commands)
    if not applied then
        return false, apply_payload
    end

    if beat_due
            and working.phase == "round_siege"
            and not beat_payload.source_empty then
        local active_state = working.siege
        active_state.camp_damage_applied_fp =
            active_state.camp_damage_applied_fp
                + beat_payload.camp_damage_fp
        active_state.building_damage_applied_fp =
            active_state.building_damage_applied_fp
                + beat_payload.barricade_damage_fp
                + beat_payload.tower_damage_fp
        local completed_beat =
            active_state.next_beat
        active_state.next_beat =
            active_state.next_beat + 1
        if Match_RecordEvent ~= nil then
            Match_RecordEvent(
                working,
                batch_id,
                "siege.beat",
                active_state.attacker_side,
                completed_beat,
                beat_payload)
        end
        local source_empty =
            Match_CountActiveSlots(
                working.sides[
                    active_state.attacker_side])
                == 0
        local finished =
            active_state.next_beat
                > #active_state.beat_amounts
        if source_empty or finished then
            local round_result = {
                winner =
                    active_state.attacker_side,
                reason = active_state.reason,
                siege_eligible = true,
                siege = {
                    total_pool_fp =
                        active_state.total_pool_fp,
                    camp_damage_fp =
                        active_state
                            .camp_damage_applied_fp,
                    building_damage_fp =
                        active_state
                            .building_damage_applied_fp,
                    completed_beats =
                        completed_beat,
                    source_empty =
                        source_empty,
                },
            }
            local resolved, resolve_error =
                Match_FinalizeRoundInPlace(
                    working,
                    round_result,
                    batch_id)
            if not resolved then
                return false, resolve_error
            end
        end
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
        beat = beat_due
            and Match_DeepCopy(beat_payload)
            or nil,
        result = Match_DeepCopy(match.result),
        round_result =
            Match_DeepCopy(match.last_round_result),
    }
end

print("[match_siege] retreat, towers, and three-beat siege loaded")
