local function valid_side(match, side_id)
    return type(match) == "table"
        and type(match.sides) == "table"
        and (side_id == "own" or side_id == "enemy")
        and match.sides[side_id] ~= nil
end

local function slot_for(match, side_id, slot_index)
    if not valid_side(match, side_id) then
        return nil, nil, "side_invalid"
    end
    if type(slot_index) ~= "number"
            or slot_index ~= math.floor(slot_index)
            or slot_index < 1
            or slot_index > match.config.rules.active_slot_count then
        return nil, nil, "slot_invalid"
    end
    local side = match.sides[side_id]
    return side, side.slots[slot_index], nil
end

local function consume_shield(current, incoming)
    local absorbed = math.min(current, incoming)
    return current - absorbed, incoming - absorbed, absorbed
end

local function consume_slot_shield(
        slot, scope, incoming)
    if Match_EffectConsumeShieldInPlace ~= nil then
        return Match_EffectConsumeShieldInPlace(
            slot, scope, incoming)
    end
    local field = scope == "squad"
        and "squad_shield_fp"
        or "hero_shield_fp"
    local next_value
    local remaining
    local absorbed
    next_value, remaining, absorbed =
        consume_shield(slot[field], incoming)
    slot[field] = next_value
    return remaining, absorbed
end

local function apply_damage_taken_bp(
        match, side_id, slot, branch, value)
    local modifier = 0
    if Match_GetDamageTakenBp ~= nil then
        modifier = Match_GetDamageTakenBp(
            match, side_id, slot, branch)
    end
    local adjusted = value
        + Match_FloorMulBp(value, modifier)
    return math.max(0, adjusted), modifier
end

local function mitigate(incoming, mitigation_bp)
    local clamped = Match_Clamp(mitigation_bp or 0, 0, 10000)
    return incoming - Match_FloorMulBp(incoming, clamped)
end

function Match_GetOutputBonusBp(match)
    local rules = match.config.rules
    local elapsed = match.round_elapsed_ms
    if elapsed <= rules.overtime_start_ms then
        return 0
    end
    local bonus = math.floor(
        (elapsed - rules.overtime_start_ms)
            * rules.overtime_output_step_bp_per_sec
            / 1000)
    return Match_Clamp(bonus, 0, rules.overtime_output_cap_bp)
end

function Match_GetSupportFactorBp(match)
    local rules = match.config.rules
    local elapsed = match.round_elapsed_ms
    if elapsed <= rules.overtime_start_ms then
        return 10000
    end
    local drop = math.floor(
        (elapsed - rules.overtime_start_ms)
            * rules.overtime_support_drop_step_bp_per_sec
            / 1000)
    drop = Match_Clamp(drop, 0, rules.overtime_support_drop_cap_bp)
    return 10000 - drop
end

function Match_NormalDpsFp(match, side_id, slot_index)
    local side, slot = slot_for(match, side_id, slot_index)
    if side == nil or slot.hero_id == 0 then
        return 0
    end
    local hero = side.hero_by_id[slot.hero_id]
    if hero == nil or not hero.alive then
        return 0
    end
    local hero_def = match.config.hero_by_id[hero.hero_id]
    local troop_def = match.config.troop_by_type[slot.troop_type]
    local scale = match.config.rules.fixed_point_scale
    return hero_def.hero_dps * scale
        + math.floor(
            troop_def.troop_dps_full
                * scale
                * slot.troop_count
                / match.config.rules.slot_troop_cap)
end

local function update_troop_casualties(match, side, slot)
    local prior_count = slot.troop_count
    local troop_def = match.config.troop_by_type[slot.troop_type]
    local full_hp_fp = troop_def.full_capacity_hp
        * match.config.rules.fixed_point_scale
    local new_count = Match_CeilDiv(
        slot.troop_hp_fp * match.config.rules.slot_troop_cap,
        full_hp_fp)
    new_count = Match_Clamp(new_count, 0, slot.troop_count)
    local dead = slot.troop_count - new_count
    slot.troop_count = new_count
    side.permanent_troop_loss = side.permanent_troop_loss + dead
    local passive_trigger
    if Match_OnTroopsChangedInPlace ~= nil then
        passive_trigger =
            Match_OnTroopsChangedInPlace(
                match,
                side.side_id,
                slot,
                prior_count)
    end
    return dead, passive_trigger
end

local function clear_combat_slot(slot)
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
    slot.path = {}
    slot.path_index = 1
    slot.move_progress_fp = 0
    slot.target_entity_id = 0
    slot.reservation = {}
    slot.blocked_ms = 0
    slot.target_refresh_elapsed_ms = 0
    slot.in_attack_range = false
    Match_ResetSlotCombatState(slot)
end

function Match_ResolveDeathSemantic(
        last_horizontal_facing)
    return last_horizontal_facing == "left"
        and "die_left" or "die"
end

local function handle_hero_death(match, side, slot, hero)
    if hero.hp_fp > 0 then
        return nil
    end
    hero.hp_fp = 0
    hero.alive = false
    hero.active_slot = 0

    local remaining = slot.troop_count
    local lost = Match_CeilDiv(
        remaining * match.config.rules.hero_death_troop_loss_bp,
        10000)
    local returned = remaining - lost
    side.permanent_troop_loss = side.permanent_troop_loss + lost
    side.reserve_troops = side.reserve_troops + returned
    local slot_index = slot.index
    local entity_id = slot.entity_id
    local death_facing =
        Match_ResolveDeathSemantic(
            slot.last_horizontal_facing)
    if Match_EffectClearForEntityInPlace ~= nil then
        Match_EffectClearForEntityInPlace(
            match, slot.entity_id)
    end
    clear_combat_slot(slot)
    return {
        hero_id = hero.hero_id,
        slot = slot_index,
        entity_id = entity_id,
        troop_before_hero_death = remaining,
        troop_lost = lost,
        troop_returned = returned,
        facing_semantic = death_facing,
    }
end

function Match_ApplyRawHeroLossInPlace(
        match, side_id, slot_index, amount_fp)
    local side, slot, lookup_error = slot_for(
        match, side_id, slot_index)
    if side == nil then
        return false, lookup_error
    end
    if type(amount_fp) ~= "number"
            or amount_fp ~= math.floor(amount_fp)
            or amount_fp < 0 then
        return false, "hero_loss_invalid"
    end
    if slot.hero_id == 0 then
        return true, {
            applied_fp = 0,
            skipped = "target_inactive",
        }
    end
    local hero = side.hero_by_id[slot.hero_id]
    if hero == nil or not hero.alive then
        return true, {
            applied_fp = 0,
            skipped = "target_dead",
        }
    end

    local prior_hp = hero.hp_fp
    local applied = math.min(amount_fp, prior_hp)
    hero.hp_fp = prior_hp - applied
    local passive_trigger
    if Match_OnHeroHpChangedInPlace ~= nil then
        passive_trigger =
            Match_OnHeroHpChangedInPlace(
                match,
                side_id,
                slot,
                hero,
                prior_hp)
    end
    local death = handle_hero_death(
        match, side, slot, hero)
    return true, {
        applied_fp = applied,
        remaining_fp = hero.hp_fp,
        hero_passive_trigger = passive_trigger,
        death = death,
    }
end

function Match_NormalizeSlotTroops(match, side_id, slot_index)
    local side, slot, lookup_error = slot_for(
        match, side_id, slot_index)
    if side == nil then
        return false, lookup_error
    end
    if slot.hero_id == 0 then
        return true, nil
    end
    slot.troop_hp_fp = Match_TroopHpForCount(
        match.config, slot.troop_type, slot.troop_count)
    return true, nil
end

function Match_NormalizeSurvivingTroops(match)
    local side_order = { "own", "enemy" }
    for side_index = 1, #side_order do
        local side_id = side_order[side_index]
        for slot_index = 1, match.config.rules.active_slot_count do
            Match_NormalizeSlotTroops(match, side_id, slot_index)
        end
    end
end

local function apply_support(match, command)
    local side, slot, lookup_error = slot_for(
        match, command.target_side, command.target_slot)
    if side == nil then
        return false, lookup_error
    end
    if slot.hero_id == 0 then
        return true, {
            kind = command.kind,
            applied_fp = 0,
            skipped = "target_inactive",
        }
    end
    local hero = side.hero_by_id[slot.hero_id]
    if hero == nil or not hero.alive then
        return true, {
            kind = command.kind,
            applied_fp = 0,
            skipped = "target_dead",
        }
    end

    local amount = Match_FloorMulBp(
        command.amount_fp, Match_GetSupportFactorBp(match))
    local applied = amount
    if command.kind == "grant_squad_shield" then
        if (command.duration_ms or 0) > 0
                and Match_EffectAddTimedShieldInPlace
                    ~= nil then
            local record, add_error =
                Match_EffectAddTimedShieldInPlace(
                    match,
                    command.target_side,
                    command.target_slot,
                    "squad",
                    amount,
                    command.duration_ms,
                    command)
            if record == nil then
                return false, add_error
            end
        else
            slot.squad_shield_fp =
                slot.squad_shield_fp + amount
        end
    elseif command.kind == "grant_hero_shield" then
        if (command.duration_ms or 0) > 0
                and Match_EffectAddTimedShieldInPlace
                    ~= nil then
            local record, add_error =
                Match_EffectAddTimedShieldInPlace(
                    match,
                    command.target_side,
                    command.target_slot,
                    "hero",
                    amount,
                    command.duration_ms,
                    command)
            if record == nil then
                return false, add_error
            end
        else
            slot.hero_shield_fp =
                slot.hero_shield_fp + amount
        end
    elseif command.kind == "heal_hero" then
        if Match_AdjustHealAmountFp ~= nil then
            amount = Match_AdjustHealAmountFp(
                match, command, amount)
        end
        local prior = hero.hp_fp
        hero.hp_fp = math.min(hero.max_hp_fp, hero.hp_fp + amount)
        applied = hero.hp_fp - prior
    else
        return false, "command_kind_invalid:" .. tostring(command.kind)
    end
    return true, {
        kind = command.kind,
        applied_fp = applied,
        support_factor_bp = Match_GetSupportFactorBp(match),
    }
end

local function apply_normal_damage(match, command)
    local side, slot, lookup_error = slot_for(
        match, command.target_side, command.target_slot)
    if side == nil then
        return false, lookup_error
    end
    if slot.hero_id == 0 then
        return true, {
            kind = command.kind,
            applied_fp = 0,
            skipped = "target_inactive",
        }
    end
    local hero = side.hero_by_id[slot.hero_id]
    if hero == nil or not hero.alive then
        return true, {
            kind = command.kind,
            applied_fp = 0,
            skipped = "target_dead",
        }
    end

    local prior_troop_count = slot.troop_count
    local input = command.amount_fp
    local output_bonus_bp = 0
    if command.source_kind == "unit" then
        output_bonus_bp = Match_GetOutputBonusBp(match)
        input = input + Match_FloorMulBp(input, output_bonus_bp)
    end
    local after_general = mitigate(input, slot.general_mitigation_bp)
    after_general = apply_damage_taken_bp(
        match,
        command.target_side,
        slot,
        "general",
        after_general)
    local remaining
    local squad_absorbed
    remaining, squad_absorbed =
        consume_slot_shield(
            slot, "squad", after_general)

    local soldier_branch = 0
    local hero_branch = remaining
    if slot.troop_count > 0 and slot.troop_hp_fp > 0 then
        soldier_branch = Match_FloorMulBp(
            remaining, match.config.rules.normal_troop_share_bp)
        hero_branch = remaining - soldier_branch
    end

    local soldier_after_mitigation = mitigate(
        soldier_branch, slot.troop_mitigation_bp)
    soldier_after_mitigation =
        apply_damage_taken_bp(
            match,
            command.target_side,
            slot,
            "troop",
            soldier_after_mitigation)
    local soldier_applied = math.min(
        soldier_after_mitigation, slot.troop_hp_fp)
    local soldier_overflow = soldier_after_mitigation - soldier_applied
    slot.troop_hp_fp = slot.troop_hp_fp - soldier_applied
    local troop_dead
    local troop_passive_trigger
    troop_dead, troop_passive_trigger =
        update_troop_casualties(
            match, side, slot)
    local troop_count_after_damage = slot.troop_count

    hero_branch = hero_branch + soldier_overflow
    local hero_after_shield
    local hero_shield_absorbed
    hero_after_shield, hero_shield_absorbed =
        consume_slot_shield(
            slot, "hero", hero_branch)
    hero_after_shield =
        apply_damage_taken_bp(
            match,
            command.target_side,
            slot,
            "hero",
            hero_after_shield)
    local hero_applied = math.min(
        mitigate(hero_after_shield, slot.hero_mitigation_bp),
        hero.hp_fp)
    local prior_hero_hp = hero.hp_fp
    hero.hp_fp = hero.hp_fp - hero_applied
    local hero_passive_trigger
    if Match_OnHeroHpChangedInPlace ~= nil then
        hero_passive_trigger =
            Match_OnHeroHpChangedInPlace(
                match,
                command.target_side,
                slot,
                hero,
                prior_hero_hp)
    end
    local death = handle_hero_death(match, side, slot, hero)

    return true, {
        kind = command.kind,
        input_fp = command.amount_fp,
        output_bonus_bp = output_bonus_bp,
        squad_absorbed_fp = squad_absorbed,
        soldier_branch_fp = soldier_branch,
        soldier_applied_fp = soldier_applied,
        soldier_overflow_fp = soldier_overflow,
        prior_troop_count = prior_troop_count,
        troop_count_after_damage =
            troop_count_after_damage,
        troop_dead = troop_dead,
        troop_passive_trigger =
            troop_passive_trigger,
        hero_branch_fp = hero_branch,
        hero_shield_absorbed_fp = hero_shield_absorbed,
        hero_applied_fp = hero_applied,
        hero_passive_trigger =
            hero_passive_trigger,
        death = death,
    }
end

local function apply_direct_hero_damage(match, command)
    local side, slot, lookup_error = slot_for(
        match, command.target_side, command.target_slot)
    if side == nil then
        return false, lookup_error
    end
    if slot.hero_id == 0 then
        return true, {
            kind = command.kind,
            applied_fp = 0,
            skipped = "target_inactive",
        }
    end
    local hero = side.hero_by_id[slot.hero_id]
    if hero == nil or not hero.alive then
        return true, {
            kind = command.kind,
            applied_fp = 0,
            skipped = "target_dead",
        }
    end

    local prior_troop_count = slot.troop_count
    local cap = Match_FloorMulBp(
        hero.max_hp_fp, match.config.rules.direct_hero_cap_bp)
    local capped_input = command.amount_fp
    if command.execute ~= true then
        capped_input = math.min(capped_input, cap)
    end
    local after_shield
    local shield_absorbed
    after_shield, shield_absorbed =
        consume_slot_shield(
            slot, "hero", capped_input)
    after_shield = apply_damage_taken_bp(
        match,
        command.target_side,
        slot,
        "hero",
        after_shield)
    local applied = math.min(
        mitigate(after_shield, slot.hero_mitigation_bp),
        hero.hp_fp)
    local prior_hero_hp = hero.hp_fp
    hero.hp_fp = hero.hp_fp - applied
    local hero_passive_trigger
    if Match_OnHeroHpChangedInPlace ~= nil then
        hero_passive_trigger =
            Match_OnHeroHpChangedInPlace(
                match,
                command.target_side,
                slot,
                hero,
                prior_hero_hp)
    end
    local death = handle_hero_death(match, side, slot, hero)
    return true, {
        kind = command.kind,
        input_fp = command.amount_fp,
        capped_input_fp = capped_input,
        cap_fp = cap,
        hero_shield_absorbed_fp = shield_absorbed,
        hero_applied_fp = applied,
        hero_passive_trigger =
            hero_passive_trigger,
        prior_troop_count = prior_troop_count,
        troop_count_after_damage = prior_troop_count,
        death = death,
    }
end

local function apply_fortification_damage(
        match, command, batch_context)
    if not valid_side(match, command.target_side) then
        return false, "side_invalid"
    end
    local building
    local building_error
    if command.kind == "camp_damage" then
        building, building_error = Match_GetFortification(
            match, command.target_side, "camp")
    else
        building, building_error = Match_GetFortification(
            match,
            command.target_side,
            command.target_building_id)
    end
    if building == nil then
        return false, building_error
            or "building_missing"
    end
    local applied = math.min(
        command.amount_fp, building.hp_fp)
    building.hp_fp = building.hp_fp - applied
    if batch_context ~= nil then
        batch_context.buildings_destroyed =
            batch_context.buildings_destroyed or {}
        if building.hp_fp == 0 then
            batch_context.buildings_destroyed[
                building.building_id] = true
        end
        batch_context.camp_damage_sources =
            batch_context.camp_damage_sources or {
                own = false,
                enemy = false,
            }
        batch_context.camp_destroyed =
            batch_context.camp_destroyed or {
                own = false,
                enemy = false,
            }
        if building.kind == "camp" then
            if command.source_side == "own"
                    or command.source_side == "enemy" then
                batch_context.camp_damage_sources[
                    command.source_side] = true
            end
            if building.hp_fp == 0 then
                batch_context.camp_destroyed[
                    command.target_side] = true
            end
        end
    end
    return true, {
        kind = command.kind,
        building_id = building.building_id,
        building_kind = building.kind,
        applied_fp = applied,
        remaining_fp = building.hp_fp,
    }
end

function Match_ApplyCommandToWorkingState(match, command, batch_context)
    if type(command) ~= "table" then
        return false, "command_invalid"
    end
    if type(command.amount_fp) ~= "number"
            or command.amount_fp ~= math.floor(command.amount_fp)
            or command.amount_fp < 0 then
        return false, "command_amount_invalid"
    end
    if command.kind == "normal_damage" then
        return apply_normal_damage(match, command)
    end
    if command.kind == "direct_hero_damage" then
        return apply_direct_hero_damage(match, command)
    end
    if command.kind == "camp_damage"
            or command.kind == "fortification_damage" then
        return apply_fortification_damage(
            match, command, batch_context)
    end
    if command.kind == "grant_squad_shield"
            or command.kind == "grant_hero_shield"
            or command.kind == "heal_hero" then
        return apply_support(match, command)
    end
    if Match_ApplyEffectCommandInPlace ~= nil then
        local effect_kinds = {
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
        if effect_kinds[command.kind] then
            return Match_ApplyEffectCommandInPlace(
                match, command)
        end
    end
    return false, "command_kind_invalid:" .. tostring(command.kind)
end
