local function combat_is_integer(value)
    return type(value) == "number"
        and value == math.floor(value)
end

local function combat_valid_side(side_id)
    return side_id == "own" or side_id == "enemy"
end

local function combat_other_side(side_id)
    return side_id == "own" and "enemy" or "own"
end

local function combat_side_slot(
        match, side_id, slot_index)
    if type(match) ~= "table"
            or not combat_valid_side(side_id)
            or not combat_is_integer(slot_index)
            or slot_index < 1
            or slot_index
                > match.config.rules.active_slot_count then
        return nil, nil, nil
    end
    local side = match.sides[side_id]
    if type(side) ~= "table" then
        return nil, nil, nil
    end
    local slot = side.slots[slot_index]
    local hero = slot.hero_id ~= 0
        and side.hero_by_id[slot.hero_id]
        or nil
    return side, slot, hero
end

local function combat_slot_active(
        match, side_id, slot_index)
    local _, slot, hero = combat_side_slot(
        match, side_id, slot_index)
    return slot ~= nil
        and slot.hero_id ~= 0
        and hero ~= nil
        and hero.alive
        and hero.hp_fp > 0
end

local function combat_passive(
        match, side_id, slot)
    if slot == nil or slot.hero_id == 0 then
        return nil
    end
    local hero =
        match.sides[side_id].hero_by_id[
            slot.hero_id]
    return hero ~= nil
        and match.config.passive_by_id[
            hero.passive_id]
        or nil
end

local function combat_passive_effects(passive)
    if passive == nil then
        return {}
    end
    return {
        passive.effect1,
        passive.effect2,
    }
end

local function combat_find_passive_effect(
        match, side_id, slot, effect_type, trigger)
    local passive =
        combat_passive(match, side_id, slot)
    local effects = combat_passive_effects(passive)
    for index = 1, #effects do
        local effect = effects[index]
        if effect.type == effect_type
                and (trigger == nil
                    or effect.trigger == trigger) then
            return effect, index, passive
        end
    end
    return nil, 0, passive
end

local function combat_apply_bp(value, bp)
    return math.max(
        0, value + Match_FloorMulBp(value, bp))
end

local function combat_scale_signed(value, bp)
    if value >= 0 then
        return value + Match_FloorMulBp(value, bp)
    end
    return value
        - Match_FloorMulBp(-value, bp)
end

local TROOP_TYPE_BY_NAME = {
    ttShield = 1,
    ttSpear = 2,
    ttBow = 3,
    ttCavalry = 4,
}

local function combat_target_from_entity(
        match, entity_id)
    local slot, side_id =
        Match_GetEntity(match, entity_id)
    if slot == nil then
        return nil, nil, nil
    end
    return side_id, slot.index, slot
end

local function combat_distance(left, right)
    return math.abs(left.row - right.row)
        + math.abs(left.col - right.col)
end

local function combat_target_list(
        match, context, effect)
    local source_side = context.source_side
    local source_slot_index = context.source_slot
    local source_side_state, source_slot =
        combat_side_slot(
            match, source_side, source_slot_index)
    if source_slot == nil
            or source_slot.hero_id == 0 then
        return nil, "effect_source_inactive"
    end
    local result = {}
    local mode = effect.target
    local enemy_side_id =
        combat_other_side(source_side)
    local current_side_id, current_slot_index,
        current_slot = combat_target_from_entity(
            match, source_slot.target_entity_id)

    local function add(side_id, slot_index)
        if combat_slot_active(
                match, side_id, slot_index) then
            result[#result + 1] = {
                side_id = side_id,
                slot_index = slot_index,
                slot = match.sides[side_id]
                    .slots[slot_index],
            }
        end
    end

    if mode == "self" then
        add(source_side, source_slot_index)
    elseif mode == "current_enemy" then
        if current_side_id == enemy_side_id then
            add(current_side_id, current_slot_index)
        end
    elseif mode == "all_active_allies" then
        for slot_index = 1,
                match.config.rules.active_slot_count do
            add(source_side, slot_index)
        end
    elseif mode == "lowest_hp_ally"
            or mode == "second_lowest_hp_ally" then
        local candidates = {}
        for slot_index = 1,
                match.config.rules.active_slot_count do
            local side, slot, hero =
                combat_side_slot(
                    match, source_side, slot_index)
            if side ~= nil and hero ~= nil
                    and hero.alive
                    and hero.hp_fp < hero.max_hp_fp then
                candidates[#candidates + 1] = {
                    side_id = source_side,
                    slot_index = slot_index,
                    slot = slot,
                    hp_fp = hero.hp_fp,
                    max_hp_fp = hero.max_hp_fp,
                }
            end
        end
        table.sort(candidates, function(left, right)
            local left_scaled =
                left.hp_fp * right.max_hp_fp
            local right_scaled =
                right.hp_fp * left.max_hp_fp
            if left_scaled ~= right_scaled then
                return left_scaled < right_scaled
            end
            return left.slot.entity_id
                < right.slot.entity_id
        end)
        local wanted = mode == "lowest_hp_ally"
            and 1 or 2
        if candidates[wanted] ~= nil then
            result[1] = candidates[wanted]
        end
    elseif mode == "nearest_other_enemy"
            or mode == "adjacent_other_enemy" then
        local candidates = {}
        local origin = current_slot or source_slot
        for slot_index = 1,
                match.config.rules.active_slot_count do
            local slot =
                match.sides[enemy_side_id]
                    .slots[slot_index]
            if combat_slot_active(
                    match, enemy_side_id, slot_index)
                    and (current_slot == nil
                        or slot.entity_id
                            ~= current_slot.entity_id) then
                local distance =
                    combat_distance(origin, slot)
                if mode == "nearest_other_enemy"
                        or distance
                            <= math.max(
                                1, effect.radius or 0) then
                    candidates[#candidates + 1] = {
                        side_id = enemy_side_id,
                        slot_index = slot_index,
                        slot = slot,
                        distance = distance,
                    }
                end
            end
        end
        table.sort(candidates, function(left, right)
            if left.distance ~= right.distance then
                return left.distance < right.distance
            end
            return left.slot.entity_id
                < right.slot.entity_id
        end)
        if candidates[1] ~= nil then
            result[1] = candidates[1]
        end
    elseif mode ~= "none" then
        return nil, "effect_target_mode_invalid:"
            .. tostring(mode)
    end
    return result, nil
end

local function combat_effect_condition(
        effect, target)
    if effect.condition == "none" then
        return true
    end
    if effect.condition == "target_troops_lte" then
        return target.slot.troop_count
            <= effect.condition_value
    end
    return false
end

local function combat_command_base(
        context, target, source_key)
    return {
        seq = 0,
        source_side = context.source_side,
        source_slot = context.source_slot,
        source_kind = "unit",
        target_side = target.side_id,
        target_slot = target.slot_index,
        amount_fp = 0,
        value_bp = 0,
        duration_ms = 0,
        interval_ms = 0,
        tick_count = 0,
        source_key = source_key,
        effect_sequence =
            context.effect_sequence or 0,
        stat = "",
        scope = "",
    }
end

local function combat_effect_amount_fp(
        match, context, effect, target)
    local scale =
        match.config.rules.fixed_point_scale
    local amount
    if effect.value ~= 0 then
        amount = effect.value * scale
    else
        local side =
            match.sides[target.side_id]
        local hero = side.hero_by_id[
            target.slot.hero_id]
        amount = Match_FloorMulBp(
            hero.max_hp_fp, effect.value_bp)
        if effect.cap > 0 then
            amount = math.min(
                amount, effect.cap * scale)
        end
    end
    return combat_apply_bp(
        amount, context.effect_bonus_bp or 0)
end

function Match_BuildConfiguredEffectCommands(
        match, context, effect)
    if type(match) ~= "table"
            or type(context) ~= "table"
            or type(effect) ~= "table"
            or not combat_valid_side(
                context.source_side)
            or not combat_is_integer(
                context.source_slot) then
        return nil, "configured_effect_invalid"
    end
    if effect.type == "none" then
        return {}, nil
    end
    local targets, target_error =
        combat_target_list(match, context, effect)
    if targets == nil then
        return nil, target_error
    end
    local commands = {}
    local source_key = context.source_key or ""
    for target_index = 1, #targets do
        local target = targets[target_index]
        if combat_effect_condition(
                effect, target) then
            local command = combat_command_base(
                context, target, source_key)
            local effect_type = effect.type
            if effect_type == "normal_damage" then
                command.kind = "normal_damage"
                command.amount_fp =
                    combat_effect_amount_fp(
                        match,
                        context,
                        effect,
                        target)
            elseif effect_type
                    == "direct_hero_damage" then
                command.kind =
                    "direct_hero_damage"
                command.amount_fp =
                    combat_effect_amount_fp(
                        match,
                        context,
                        effect,
                        target)
            elseif effect_type == "hero_heal" then
                command.kind = "heal_hero"
                command.amount_fp =
                    combat_effect_amount_fp(
                        match,
                        context,
                        effect,
                        target)
            elseif effect_type == "troop_shield"
                    or effect_type == "hero_shield" then
                command.kind =
                    effect_type == "troop_shield"
                    and "grant_squad_shield"
                    or "grant_hero_shield"
                command.amount_fp =
                    combat_effect_amount_fp(
                        match,
                        context,
                        effect,
                        target)
                command.duration_ms =
                    effect.duration_ms
            elseif effect_type
                    == "normal_output_bp" then
                command.kind = "modify_output_bp"
                command.stat = "normal_output_bp"
                command.value_bp = combat_scale_signed(
                    effect.value_bp,
                    context.effect_bonus_bp or 0)
                command.duration_ms =
                    effect.duration_ms
            elseif effect_type
                    == "troop_output_bp" then
                command.kind = "modify_output_bp"
                command.stat = "troop_output_bp"
                command.scope = "troop"
                command.value_bp = combat_scale_signed(
                    effect.value_bp,
                    context.effect_bonus_bp or 0)
                command.duration_ms =
                    effect.duration_ms
            elseif effect_type
                    == "move_speed_bp" then
                command.kind =
                    "modify_move_speed_bp"
                command.stat = "move_speed_bp"
                command.value_bp = combat_scale_signed(
                    effect.value_bp,
                    context.effect_bonus_bp or 0)
                command.duration_ms =
                    effect.duration_ms
            elseif effect_type
                    == "target_score_delta" then
                command.kind = "taunt_score"
                command.stat =
                    "target_score_delta"
                command.value_bp = effect.value
                command.radius = effect.radius
                command.duration_ms =
                    effect.duration_ms
            elseif effect_type
                    == "normal_damage_over_time" then
                command.kind = "damage_over_time"
                command.amount_fp =
                    combat_effect_amount_fp(
                        match,
                        context,
                        effect,
                        target)
                command.duration_ms =
                    effect.duration_ms
                command.interval_ms =
                    effect.interval_ms
                command.tick_count =
                    effect.tick_count
            else
                return nil,
                    "configured_effect_type_invalid:"
                        .. tostring(effect_type)
            end
            commands[#commands + 1] = command
        end
    end
    return commands, nil
end

function Match_GetSkillEffectBonusBp(
        match, side_id, slot)
    local effect = combat_find_passive_effect(
        match,
        side_id,
        slot,
        "skill_effect_bp",
        "skill_effect_calc")
    return effect ~= nil and effect.value_bp or 0
end

function Match_GetSkillCooldownMs(
        match, side_id, slot, skill)
    local cooldown = skill.cooldown_ms
    local passive =
        combat_passive(match, side_id, slot)
    local effects = combat_passive_effects(passive)
    for index = 1, #effects do
        local effect = effects[index]
        if effect.type == "cooldown_delta_ms"
                and effect.trigger
                    == "skill_cooldown_calc"
                and (effect.condition
                        ~= "first_skill_of_round"
                    or slot.skill_cast_count == 1) then
            cooldown = cooldown + effect.value
        end
    end
    return math.max(
        match.config.rules.logic_tick_ms,
        cooldown)
end

local function combat_skill_target_ready(
        match, side_id, slot, skill)
    if skill.ready_target == "self" then
        return true
    end
    if skill.ready_target == "any_active_ally" then
        return Match_CountActiveSlots(
            match.sides[side_id]) > 0
    end
    if skill.ready_target
            == "lowest_injured_ally" then
        local side = match.sides[side_id]
        for slot_index = 1, #side.slots do
            local ally = side.slots[slot_index]
            if ally.hero_id ~= 0 then
                local hero =
                    side.hero_by_id[ally.hero_id]
                if hero.alive
                        and hero.hp_fp
                            < hero.max_hp_fp then
                    return true
                end
            end
        end
        return false
    end
    if skill.ready_target == "current_enemy" then
        local target, target_side =
            Match_GetEntity(
                match, slot.target_entity_id)
        return target ~= nil
            and target_side
                == combat_other_side(side_id)
            and Match_IsInAttackRange(
                match, slot, target)
    end
    return false
end

function Match_BuildSkillCommands(
        match, side_id, slot_index)
    local _, slot, hero = combat_side_slot(
        match, side_id, slot_index)
    if hero == nil or not hero.alive then
        return nil, "skill_source_inactive"
    end
    local skill =
        match.config.skill_by_id[
            hero.innate_skill_id]
    if skill == nil then
        return nil, "skill_missing"
    end
    if not combat_skill_target_ready(
            match, side_id, slot, skill) then
        return nil, "skill_target_not_ready"
    end
    local commands = {}
    local effect_bonus_bp =
        Match_GetSkillEffectBonusBp(
            match, side_id, slot)
    local effects = {
        skill.effect1,
        skill.effect2,
    }
    for effect_index = 1, #effects do
        local effect = effects[effect_index]
        local built, build_error =
            Match_BuildConfiguredEffectCommands(
                match,
                {
                    source_side = side_id,
                    source_slot = slot_index,
                    source_key = "skill:"
                        .. tostring(skill.id)
                        .. ":" .. tostring(effect_index),
                    effect_sequence = effect_index,
                    effect_bonus_bp = effect_bonus_bp,
                },
                effect)
        if built == nil then
            return nil, build_error
        end
        for index = 1, #built do
            commands[#commands + 1] =
                built[index]
        end
    end
    if #commands == 0 then
        return nil, "skill_no_legal_effect"
    end
    return commands, nil
end

local function combat_same_troop_count(
        match, side_id, troop_type)
    local count = 0
    local side = match.sides[side_id]
    for slot_index = 1, #side.slots do
        local slot = side.slots[slot_index]
        if slot.hero_id ~= 0
                and slot.troop_type == troop_type
                and slot.troop_count > 0 then
            count = count + 1
        end
    end
    return count
end

function Match_GetSameTroopBonusBp(
        match, side_id, slot)
    local count = combat_same_troop_count(
        match, side_id, slot.troop_type)
    local bonus = 0
    if count >= 3 then
        bonus =
            match.config.rules
                .same_troop_three_bonus_bp
    elseif count >= 2 then
        bonus =
            match.config.rules
                .same_troop_two_bonus_bp
    end
    if count >= 2 then
        local effect = combat_find_passive_effect(
            match,
            side_id,
            slot,
            "synergy_bonus_bp",
            "same_troop_snapshot")
        if effect ~= nil then
            bonus = bonus + effect.value_bp
        end
    end
    return bonus
end

function Match_GetMoveSpeedBp(
        match, side_id, slot)
    local result = Match_GetModifierBp(
        slot, "move_speed_bp")
    local effect = combat_find_passive_effect(
        match,
        side_id,
        slot,
        "move_speed_bp",
        "passive")
    if effect ~= nil then
        result = result + effect.value_bp
    end
    return Match_Clamp(result, -9000, 30000)
end

function Match_GetDamageTakenBp(
        match, side_id, slot, branch)
    local result = 0
    if branch == "general" then
        result =
            Match_GetModifierBp(
                slot, "general_damage_taken_bp")
            + Match_GetModifierBp(
                slot, "damage_amplify_bp")
    end
    if branch == "troop" then
        result = result + Match_GetModifierBp(
            slot, "troop_damage_taken_bp")
        local effect = combat_find_passive_effect(
            match,
            side_id,
            slot,
            "troop_damage_taken_bp",
            "before_normal_damage")
        if effect ~= nil
                and (effect.condition ~= "troops_gte"
                    or slot.troop_count
                        >= tonumber(
                            effect.condition_value)) then
            result = result + effect.value_bp
        end
        result = result
            - Match_GetSameTroopBonusBp(
                match, side_id, slot)
    elseif branch == "hero" then
        result = result + Match_GetModifierBp(
            slot, "hero_damage_taken_bp")
        local effect = combat_find_passive_effect(
            match,
            side_id,
            slot,
            "hero_damage_taken_bp",
            "before_hero_damage")
        if effect ~= nil
                and (effect.condition ~= "troops_eq"
                    or slot.troop_count
                        == tonumber(
                            effect.condition_value)) then
            result = result + effect.value_bp
        end
    end
    return Match_Clamp(result, -9000, 30000)
end

function Match_AdjustHealAmountFp(
        match, command, amount_fp)
    local bonus_bp = 0
    local _, source_slot = combat_side_slot(
        match,
        command.source_side,
        command.source_slot or 0)
    if source_slot ~= nil then
        local effect = combat_find_passive_effect(
            match,
            command.source_side,
            source_slot,
            "outgoing_hero_heal_bp",
            "heal_calc")
        if effect ~= nil then
            bonus_bp = bonus_bp + effect.value_bp
        end
    end
    local _, target_slot = combat_side_slot(
        match,
        command.target_side,
        command.target_slot)
    if target_slot ~= nil then
        local effect = combat_find_passive_effect(
            match,
            command.target_side,
            target_slot,
            "incoming_hero_heal_bp",
            "incoming_heal_calc")
        if effect ~= nil then
            bonus_bp = bonus_bp + effect.value_bp
        end
    end
    return combat_apply_bp(amount_fp, bonus_bp)
end

local function combat_apply_passive_commands(
        match, commands, event_name, side_id,
        slot_index, payload)
    local applied_ids = {}
    for index = 1, #commands do
        local command = commands[index]
        local applied, apply_result =
            Match_ApplyCommandToWorkingState(
                match, command, nil)
        if not applied then
            return false, apply_result
        end
        applied_ids[#applied_ids + 1] =
            apply_result.effect_id or 0
    end
    if #commands > 0 and Match_RecordEvent ~= nil then
        local event_payload =
            Match_DeepCopy(payload or {})
        event_payload.effect_ids = applied_ids
        Match_RecordEvent(
            match,
            match.last_batch_id,
            event_name,
            side_id,
            slot_index,
            event_payload)
    end
    return true, applied_ids
end

local function combat_passive_trigger_commands(
        match, side_id, slot, trigger)
    local passive =
        combat_passive(match, side_id, slot)
    local effects = combat_passive_effects(passive)
    local commands = {}
    for effect_index = 1, #effects do
        local effect = effects[effect_index]
        if effect.trigger == trigger
                and effect.type ~= "none" then
            local value_bp = effect.value_bp
            if effect.condition
                    == "scale_opening_troops" then
                value_bp = math.floor(
                    value_bp
                        * slot.opening_troops
                        / match.config.rules
                            .slot_troop_cap)
            end
            local command = {
                seq = 0,
                source_side = side_id,
                source_slot = slot.index,
                source_kind = "unit",
                target_side = side_id,
                target_slot = slot.index,
                amount_fp = 0,
                value_bp = value_bp,
                duration_ms =
                    effect.duration_ms,
                interval_ms = 0,
                tick_count = 0,
                source_key = "passive:"
                    .. tostring(passive.id)
                    .. ":" .. tostring(effect_index),
                effect_sequence = effect_index,
                stat = "",
                scope = "",
            }
            if effect.type == "hero_shield" then
                command.kind =
                    "grant_hero_shield"
                if effect.value ~= 0 then
                    command.amount_fp =
                        effect.value
                            * match.config.rules
                                .fixed_point_scale
                else
                    local hero =
                        match.sides[side_id]
                            .hero_by_id[
                                slot.hero_id]
                    command.amount_fp =
                        Match_FloorMulBp(
                            hero.max_hp_fp,
                            effect.value_bp)
                end
            elseif effect.type
                    == "troop_output_bp" then
                command.kind = "modify_output_bp"
                command.stat = "troop_output_bp"
                command.scope = "troop"
            elseif effect.type
                    == "hero_output_bp" then
                command.kind = "modify_output_bp"
                command.stat = "hero_output_bp"
                command.scope = "hero"
            elseif effect.type
                    == "hero_damage_taken_bp" then
                command.kind =
                    "modify_mitigation_bp"
                command.stat =
                    "hero_damage_taken_bp"
            else
                command = nil
            end
            if command ~= nil then
                commands[#commands + 1] = command
            end
        end
    end
    return commands
end

function Match_OnTroopsChangedInPlace(
        match, side_id, slot, prior_count)
    if slot.troop_count ~= 0
            or prior_count <= 0
            or slot.troops_zero_triggered then
        return nil
    end
    slot.troops_zero_triggered = true
    local commands =
        combat_passive_trigger_commands(
            match,
            side_id,
            slot,
            "troops_first_zero")
    local ok, payload =
        combat_apply_passive_commands(
            match,
            commands,
            "passive.troops_first_zero",
            side_id,
            slot.index,
            {
                prior_troops = prior_count,
                opening_troops =
                    slot.opening_troops,
            })
    return ok and payload or nil
end

function Match_OnHeroHpChangedInPlace(
        match, side_id, slot, hero, prior_hp)
    if hero.hp_fp <= 0
            or slot.hero_low_hp_triggered then
        return nil
    end
    local effect = combat_find_passive_effect(
        match,
        side_id,
        slot,
        "hero_shield",
        "hero_hp_first_below")
    if effect == nil then
        return nil
    end
    local threshold =
        tonumber(effect.condition_value) or 0
    local prior_bp = math.floor(
        prior_hp * 10000 / hero.max_hp_fp)
    local current_bp = math.floor(
        hero.hp_fp * 10000 / hero.max_hp_fp)
    if prior_bp > threshold
            and current_bp <= threshold then
        slot.hero_low_hp_triggered = true
        local command = {
            seq = 0,
            kind = "grant_hero_shield",
            source_side = side_id,
            source_slot = slot.index,
            source_kind = "unit",
            target_side = side_id,
            target_slot = slot.index,
            amount_fp = Match_FloorMulBp(
                hero.max_hp_fp, effect.value_bp),
            value_bp = 0,
            duration_ms = effect.duration_ms,
            interval_ms = 0,
            tick_count = 0,
            source_key = "passive:"
                .. tostring(
                    combat_passive(
                        match, side_id, slot).id),
            effect_sequence = 1,
            stat = "",
            scope = "",
        }
        local ok, payload =
            combat_apply_passive_commands(
                match,
                { command },
                "passive.hero_hp_first_below",
                side_id,
                slot.index,
                {
                    prior_hp_fp = prior_hp,
                    hp_fp = hero.hp_fp,
                })
        return ok and payload or nil
    end
    return nil
end

function Match_InitializeRoundCombatInPlace(match)
    if type(match) ~= "table"
            or match.phase ~= "round_combat" then
        return false, "phase_not_round_combat"
    end
    local side_order = { "own", "enemy" }
    match.pending_retreat = {
        own = nil,
        enemy = nil,
    }
    match.bot.next_retreat_check_ms =
        match.config.bot_policy
            .retreat_after_ms
    match.bot.low_power_samples = 0
    match.bot.last_decision =
        "round_started"
    for side_index = 1, #side_order do
        local side_id = side_order[side_index]
        local side = match.sides[side_id]
        side.ready = true
        local towers = {
            side.fortifications.towers.left,
            side.fortifications.towers.right,
        }
        for tower_index = 1, #towers do
            towers[tower_index].target_entity_id = 0
            towers[tower_index].attack_elapsed_ms = 0
            towers[tower_index].has_fired = false
        end
        for slot_index = 1, #side.slots do
            local slot = side.slots[slot_index]
            Match_EffectClearSlotInPlace(slot)
            Match_ResetSlotCombatState(slot)
            if slot.hero_id ~= 0 then
                slot.opening_troops =
                    slot.troop_count
                slot.facing_semantic =
                    side_id == "own"
                    and "combat_idle"
                    or "combat_idle_left"
                local commands =
                    combat_passive_trigger_commands(
                        match,
                        side_id,
                        slot,
                        "round_start")
                local ok, apply_error =
                    combat_apply_passive_commands(
                        match,
                        commands,
                        "passive.round_start",
                        side_id,
                        slot_index,
                        {
                            round = match.round_index,
                        })
                if not ok then
                    return false, apply_error
                end
            end
        end
    end
    return true, nil
end

function Match_GetNormalOutputBonusBp(
        match, side_id, slot, target, branch)
    local result = Match_GetModifierBp(
        slot, "normal_output_bp")
    if branch == "troop" then
        result = result
            + Match_GetModifierBp(
                slot, "troop_output_bp")
            + Match_GetSameTroopBonusBp(
                match, side_id, slot)
        local passive_effect =
            combat_find_passive_effect(
                match,
                side_id,
                slot,
                "troop_output_bp",
                "before_normal_attack")
        if passive_effect ~= nil
                and passive_effect.duration_ms == 0
                and (passive_effect.condition
                        ~= "not_melee_engaged"
                    or combat_distance(slot, target) > 1) then
            result = result
                + passive_effect.value_bp
        end
        local counter_effect =
            combat_find_passive_effect(
                match,
                side_id,
                slot,
                "counter_bonus_bp",
                "before_normal_attack")
        if counter_effect ~= nil
                and counter_effect.condition
                    == "target_troop_type"
                and target.troop_type
                    == (tonumber(
                        counter_effect.condition_value)
                        or TROOP_TYPE_BY_NAME[
                            counter_effect
                                .condition_value]) then
            result = result
                + counter_effect.value_bp
        end
    else
        result = result
            + Match_GetModifierBp(
                slot, "hero_output_bp")
        local eagle =
            combat_find_passive_effect(
                match,
                side_id,
                slot,
                "hero_output_bp",
                "before_normal_attack")
        if eagle ~= nil
                and (eagle.limit == 0
                    or (slot.passive_counters
                            .hero_normal_attacks or 0)
                        < eagle.limit)
                and (eagle.condition ~= "target_troops_eq"
                    or target.troop_count
                        == tonumber(
                            eagle.condition_value)) then
            result = result + eagle.value_bp
        end
    end
    return result
end

function Match_ResolveAttackSemantic(source, target)
    if source.col > target.col then
        return "attack_left", "left"
    end
    if source.col < target.col then
        return "attack", "right"
    end
    if source.row < target.row then
        return "attack_left", "left"
    end
    if source.row > target.row then
        return "attack", "right"
    end
    local horizontal =
        source.last_horizontal_facing or "right"
    return horizontal == "left"
            and "attack_left"
            or "attack",
        horizontal
end

local function combat_round_div(value, divisor)
    return math.floor((value + math.floor(divisor / 2)) / divisor)
end

local function combat_idle_semantic(horizontal)
    return horizontal == "left"
        and "combat_idle_left" or "combat_idle"
end

local function combat_target_active(
        match, side_id, target_entity_id)
    local target_side_id, target_slot_index, target =
        combat_target_from_entity(match, target_entity_id)
    if target == nil
            or target_side_id ~= combat_other_side(side_id)
            or not combat_slot_active(
                match, target_side_id, target_slot_index) then
        return nil, nil, nil
    end
    return target_side_id, target_slot_index, target
end

local function combat_attack_timing(
        match, side_id, slot, semantic)
    local side, _, hero = combat_side_slot(
        match, side_id, slot.index)
    if side == nil or hero == nil then
        return nil, "hero_attack_source_invalid"
    end
    local timing_by_npc = match.config.attack_timing_by_npc[
        hero.npc_id]
    local raw_timing = timing_by_npc ~= nil
        and timing_by_npc[semantic]
        or nil
    if type(raw_timing) ~= "table" then
        return nil, "hero_attack_timing_missing"
    end
    local interval_factor_bp = math.max(
        1,
        10000 + Match_GetModifierBp(
            slot, "attack_interval_bp"))
    local minimum_ms = match.config.rules.logic_tick_ms
    local effective_interval_ms = math.max(
        minimum_ms,
        math.floor(
            hero.attack_interval_ms * interval_factor_bp / 10000))
    local effective_duration_ms = math.max(
        minimum_ms,
        math.floor(
            raw_timing.duration_ms * interval_factor_bp / 10000))
    local hit_offset_ms = Match_Clamp(
        combat_round_div(
            effective_duration_ms * raw_timing.hit_ratio_bp,
            10000),
        1,
        effective_duration_ms - 1)
    return {
        effective_interval_ms = effective_interval_ms,
        effective_duration_ms = effective_duration_ms,
        hit_offset_ms = hit_offset_ms,
        speed_bp = math.max(
            1,
            math.floor(
                raw_timing.duration_ms * 10000
                    / effective_duration_ms)),
    }, nil
end

local function combat_reset_troop_pulse(slot)
    if Match_ResetTroopPulseInPlace ~= nil then
        return Match_ResetTroopPulseInPlace(slot)
    end
    slot.troop_target_entity_id = 0
    slot.troop_pulse_id = 0
    slot.troop_due_time_ms = 0
    slot.troop_visual_announced = false
    return true
end

local function combat_troop_pulse_timing(
        match, slot, semantic)
    local troop = match.config.troop_by_type[
        slot.troop_type]
    if troop == nil then
        return nil, "troop_pulse_troop_missing"
    end
    local timing_by_npc = match.config.attack_timing_by_npc[
        troop.npc_id]
    local raw_timing = timing_by_npc ~= nil
        and timing_by_npc[semantic]
        or nil
    if type(raw_timing) ~= "table" then
        return nil, "troop_pulse_timing_missing"
    end
    local interval_factor_bp = math.max(
        1,
        10000 + Match_GetModifierBp(
            slot, "attack_interval_bp"))
    local effective_interval_ms = math.max(
        match.config.rules.logic_tick_ms,
        math.floor(
            troop.attack_interval_ms * interval_factor_bp
                / 10000))
    local raw_lead_ms = math.max(
        1,
        combat_round_div(
            raw_timing.duration_ms
                * raw_timing.hit_ratio_bp,
            10000))
    local effective_hit_offset_ms = math.max(
        1,
        combat_round_div(
            raw_lead_ms * interval_factor_bp,
            10000))
    local visual_lead_ms = math.min(
        effective_hit_offset_ms,
        match.config.rules.troop_visual_max_lead_ms,
        effective_interval_ms)
    if visual_lead_ms <= 0 then
        return nil, "troop_pulse_visual_lead_invalid"
    end
    return {
        troop = troop,
        interval_factor_bp = interval_factor_bp,
        effective_interval_ms = effective_interval_ms,
        raw_lead_ms = raw_lead_ms,
        visual_lead_ms = visual_lead_ms,
        speed_bp = math.max(
            1,
            combat_round_div(
                raw_lead_ms * 10000,
                visual_lead_ms)),
    }, nil
end

local function combat_troop_projectile_key(match, troop)
    if troop.attack_range <= 1 then
        return ""
    end
    local npc = match.config.npc_by_id[troop.npc_id]
    return npc ~= nil
        and npc.sprite_key .. "/projectile"
        or ""
end

local function combat_record_troop_pulse_scheduled(
        match, batch_id, side_id, slot,
        target, semantic, timing)
    if Match_RecordEvent == nil then
        return
    end
    Match_RecordEvent(
        match,
        batch_id,
        "troop.damage.scheduled",
        side_id,
        slot.index,
        {
            pulse_id = slot.troop_pulse_id,
            entity_id = slot.entity_id,
            target_entity_id = target.entity_id,
            troop_type = slot.troop_type,
            due_time_ms = slot.troop_due_time_ms,
            semantic = semantic,
            visual_lead_ms = timing.visual_lead_ms,
        })
end

local function combat_normal_command(
        side_id, slot, target_side_id,
        target, amount_fp, branch)
    return {
        seq = 0,
        kind = "normal_damage",
        source_side = side_id,
        source_slot = slot.index,
        source_kind = "unit",
        target_side = target_side_id,
        target_slot = target.index,
        amount_fp = amount_fp,
        attack_branch = branch,
        source_key = "normal:" .. branch,
        effect_sequence = branch == "hero"
            and 1 or 2,
    }
end

local function combat_build_normal_attack_commands_for_target(
        match, side_id, slot, target_side_id,
        target, branch)
    local hero =
        match.sides[side_id].hero_by_id[
            slot.hero_id]
    if hero == nil then
        return {}
    end
    local amount_fp
    if branch == "hero" then
        amount_fp = math.floor(
            hero.hero_dps_fp
                * hero.attack_interval_ms
                / 1000)
    else
        local troop =
            match.config.troop_by_type[
                slot.troop_type]
        amount_fp = math.floor(
            troop.troop_dps_full
                * match.config.rules
                    .fixed_point_scale
                * slot.troop_count
                * troop.attack_interval_ms
                / match.config.rules
                    .slot_troop_cap
                / 1000)
        if troop.counters_type
                == target.troop_type then
            amount_fp = combat_apply_bp(
                amount_fp,
                troop.counter_bonus_bp)
        end
        if slot.troop_type == 3
                and combat_distance(
                    slot, target) <= 1 then
            amount_fp = Match_FloorMulBp(
                amount_fp,
                troop.bow_melee_output_bp)
        end
    end
    amount_fp = combat_apply_bp(
        amount_fp,
        Match_GetNormalOutputBonusBp(
            match,
            side_id,
            slot,
            target,
            branch))
    local commands = {}
    if amount_fp > 0 then
        commands[1] = combat_normal_command(
            side_id,
            slot,
            target_side_id,
            target,
            amount_fp,
            branch)
    end

    if branch == "hero" and slot.normal_attack_count == 0 then
        local first_effect =
            combat_find_passive_effect(
                match,
                side_id,
                slot,
                "normal_damage",
                "first_normal_attack")
        if first_effect ~= nil then
            commands[#commands + 1] = {
                seq = 0,
                kind = "normal_damage",
                source_side = side_id,
                source_slot = slot.index,
                source_kind = "unit",
                target_side = target_side_id,
                target_slot = target.index,
                amount_fp = first_effect.value
                    * match.config.rules
                        .fixed_point_scale,
                source_key = "passive:first_normal_attack",
                effect_sequence = 2,
            }
        end
    end
    if branch == "hero" then
        slot.normal_attack_count =
            slot.normal_attack_count + 1
        slot.passive_counters.hero_normal_attacks =
            (slot.passive_counters
                .hero_normal_attacks or 0) + 1
    end
    return commands
end

function Match_BuildNormalAttackCommands(
        match, side_id, slot, branch)
    local target_side_id, _, target =
        combat_target_active(
            match, side_id, slot.target_entity_id)
    if target == nil
            or not Match_IsInAttackRange(
                match, slot, target) then
        return {}
    end
    return combat_build_normal_attack_commands_for_target(
        match,
        side_id,
        slot,
        target_side_id,
        target,
        branch)
end

function Match_TroopPulseAdvanceInPlace(
        match, side_id, slot, now_ms, batch_id, commands)
    if type(match) ~= "table"
            or not combat_valid_side(side_id)
            or type(slot) ~= "table"
            or not combat_is_integer(now_ms)
            or now_ms < 0
            or type(commands) ~= "table" then
        return false, "troop_pulse_advance_invalid"
    end
    if match.phase ~= "round_combat" then
        combat_reset_troop_pulse(slot)
        return true, nil
    end
    if not combat_slot_active(match, side_id, slot.index)
            or slot.troop_count <= 0
            or Match_HasControl(slot, "stun")
            or Match_HasControl(slot, "disarm") then
        combat_reset_troop_pulse(slot)
        return true, nil
    end

    local target_side_id, _, target =
        combat_target_active(
            match, side_id, slot.target_entity_id)
    if target == nil
            or not Match_IsInAttackRange(
                match, slot, target) then
        combat_reset_troop_pulse(slot)
        return true, nil
    end
    if slot.troop_target_entity_id ~= 0
            and slot.troop_target_entity_id
                ~= target.entity_id then
        combat_reset_troop_pulse(slot)
    end

    local semantic, horizontal =
        Match_ResolveAttackSemantic(slot, target)
    local timing, timing_error =
        combat_troop_pulse_timing(
            match, slot, semantic)
    if timing == nil then
        return false, timing_error
    end
    if slot.troop_target_entity_id == 0 then
        match.pulse_seq = match.pulse_seq + 1
        slot.troop_target_entity_id = target.entity_id
        slot.troop_pulse_id = match.pulse_seq
        slot.troop_due_time_ms = now_ms
            + timing.effective_interval_ms
        slot.troop_visual_announced = false
        slot.last_horizontal_facing = horizontal
        combat_record_troop_pulse_scheduled(
            match,
            batch_id,
            side_id,
            slot,
            target,
            semantic,
            timing)
    end

    local visual_start_ms = slot.troop_due_time_ms
        - timing.visual_lead_ms
    if not slot.troop_visual_announced
            and now_ms >= visual_start_ms then
        slot.troop_visual_announced = true
        if Match_RecordEvent ~= nil then
            Match_RecordEvent(
                match,
                batch_id,
                "troop.attack.visual",
                side_id,
                slot.index,
                {
                    pulse_id = slot.troop_pulse_id,
                    entity_id = slot.entity_id,
                    target_entity_id = target.entity_id,
                    semantic = semantic,
                    start_time_ms = visual_start_ms,
                    expected_contact_time_ms =
                        slot.troop_due_time_ms,
                    speed_bp = timing.speed_bp,
                    projectile_key = combat_troop_projectile_key(
                        match, timing.troop),
                })
        end
    end

    if now_ms < slot.troop_due_time_ms then
        return true, nil
    end

    local pulse_id = slot.troop_pulse_id
    local troop_count_at_hit = slot.troop_count
    local damage_commands =
        combat_build_normal_attack_commands_for_target(
            match,
            side_id,
            slot,
            target_side_id,
            target,
            "troop")
    if #damage_commands ~= 1
            or damage_commands[1].kind ~= "normal_damage" then
        return false, "troop_pulse_damage_invalid"
    end
    damage_commands[1].pulse_id = pulse_id
    damage_commands[1].troop_count_at_hit =
        troop_count_at_hit
    damage_commands[1].troop_type_at_hit =
        slot.troop_type
    commands[#commands + 1] = damage_commands[1]

    local previous_due_time_ms = slot.troop_due_time_ms
    match.pulse_seq = match.pulse_seq + 1
    slot.troop_target_entity_id = target.entity_id
    slot.troop_pulse_id = match.pulse_seq
    slot.troop_due_time_ms = previous_due_time_ms
        + timing.effective_interval_ms
    slot.troop_visual_announced = false
    combat_record_troop_pulse_scheduled(
        match,
        batch_id,
        side_id,
        slot,
        target,
        semantic,
        timing)
    return true, {
        pulse_id = pulse_id,
        troop_count_at_hit = troop_count_at_hit,
    }
end

function Match_HeroAttackStartInPlace(
        match, side_id, slot, target, now_ms, batch_id)
    if type(match) ~= "table"
            or not combat_valid_side(side_id)
            or type(slot) ~= "table"
            or not combat_is_integer(now_ms)
            or now_ms < 0 then
        return false, "hero_attack_input_invalid"
    end
    if slot.hero_attack ~= nil
            or now_ms < slot.hero_next_ready_time_ms
            or Match_HasControl(slot, "stun")
            or Match_HasControl(slot, "disarm") then
        return true, nil
    end
    local source_side, source_slot, source_hero =
        combat_side_slot(match, side_id, slot.index)
    if source_side == nil
            or source_slot ~= slot
            or source_hero == nil
            or not source_hero.alive
            or source_hero.hp_fp <= 0 then
        return true, nil
    end
    if type(target) ~= "table" then
        return true, nil
    end
    local target_side_id, _, resolved_target =
        combat_target_active(
            match, side_id, target.entity_id)
    if target_side_id == nil
            or resolved_target ~= target
            or not Match_IsInAttackRange(
                match, slot, target) then
        return true, nil
    end
    local semantic, horizontal =
        Match_ResolveAttackSemantic(slot, target)
    local timing, timing_error = combat_attack_timing(
        match, side_id, slot, semantic)
    if timing == nil then
        return false, timing_error
    end
    match.attack_seq = match.attack_seq + 1
    local attack = {
        attack_id = match.attack_seq,
        target_entity_id = target.entity_id,
        semantic = semantic,
        start_time_ms = now_ms,
        hit_due_time_ms = now_ms + timing.hit_offset_ms,
        finish_due_time_ms = now_ms
            + timing.effective_duration_ms,
        next_ready_time_ms = now_ms
            + timing.effective_interval_ms,
        hit_resolved = false,
        projectile_id = 0,
        speed_bp = timing.speed_bp,
    }
    slot.hero_attack = attack
    slot.hero_next_ready_time_ms =
        attack.next_ready_time_ms
    slot.last_horizontal_facing = horizontal
    slot.facing_semantic = semantic
    if Match_RecordEvent ~= nil then
        Match_RecordEvent(
            match,
            batch_id,
            "hero.attack.started",
            side_id,
            slot.index,
            {
                attack_id = attack.attack_id,
                entity_id = slot.entity_id,
                target_entity_id = attack.target_entity_id,
                semantic = attack.semantic,
                start_time_ms = attack.start_time_ms,
                hit_due_time_ms = attack.hit_due_time_ms,
                finish_due_time_ms = attack.finish_due_time_ms,
                speed_bp = attack.speed_bp,
            })
    end
    return true, Match_DeepCopy(attack)
end

local function combat_append_projectile_commands(
        commands, projectile)
    for command_index = 1, #projectile.pending_commands do
        commands[#commands + 1] = Match_DeepCopy(
            projectile.pending_commands[command_index])
    end
end

local function combat_launch_hero_projectile(
        match, batch_id, side_id, slot, attack,
        target_side_id, target, commands)
    local frozen = combat_build_normal_attack_commands_for_target(
        match,
        side_id,
        slot,
        target_side_id,
        target,
        "hero")
    match.projectile_seq = match.projectile_seq + 1
    local projectile_id = match.projectile_seq
    for command_index = 1, #frozen do
        local command = frozen[command_index]
        command.source_kind = "projectile"
        command.projectile_id = projectile_id
        command.source_entity_id = slot.entity_id
    end
    local distance_cells = combat_distance(slot, target)
    local travel_ms = Match_CeilDiv(
        distance_cells * 1000000,
        match.config.rules.hero_projectile_speed_milli)
    local projectile = {
        projectile_id = projectile_id,
        attack_id = attack.attack_id,
        source_side = side_id,
        source_slot = slot.index,
        source_entity_id = slot.entity_id,
        target_side = target_side_id,
        target_slot = target.index,
        target_entity_id = target.entity_id,
        launch_time_ms = attack.hit_due_time_ms,
        arrival_time_ms = attack.hit_due_time_ms
            + math.max(
                match.config.rules.logic_tick_ms,
                travel_ms),
        projectile_key = "",
        pending_commands = frozen,
        resolving = false,
    }
    match.projectiles[#match.projectiles + 1] = projectile
    attack.projectile_id = projectile_id
    if Match_RecordEvent ~= nil then
        Match_RecordEvent(
            match,
            batch_id,
            "hero.projectile.launched",
            side_id,
            slot.index,
            {
                projectile_id = projectile.projectile_id,
                attack_id = projectile.attack_id,
                entity_id = slot.entity_id,
                target_entity_id = projectile.target_entity_id,
                launch_time_ms = projectile.launch_time_ms,
                arrival_time_ms = projectile.arrival_time_ms,
                projectile_key = projectile.projectile_key,
            })
    end
    return projectile
end

function Match_HeroAttackAdvanceInPlace(
        match, side_id, slot, now_ms, batch_id, commands)
    if type(match) ~= "table"
            or not combat_valid_side(side_id)
            or type(slot) ~= "table"
            or not combat_is_integer(now_ms)
            or now_ms < 0
            or type(commands) ~= "table" then
        return false, "hero_attack_advance_invalid"
    end
    local attack = slot.hero_attack
    if attack == nil then
        return true, nil
    end
    if not combat_slot_active(match, side_id, slot.index) then
        slot.hero_attack = nil
        return true, nil
    end
    if now_ms >= attack.hit_due_time_ms
            and not attack.hit_resolved then
        local target_side_id, _, target =
            combat_target_active(
                match, side_id, attack.target_entity_id)
        if target == nil
                or not Match_IsInAttackRange(
                    match, slot, target) then
            attack.hit_resolved = true
            if Match_RecordEvent ~= nil then
                Match_RecordEvent(
                    match,
                    batch_id,
                    "hero.attack.whiff",
                    side_id,
                    slot.index,
                    {
                        attack_id = attack.attack_id,
                        entity_id = slot.entity_id,
                        target_entity_id = attack.target_entity_id,
                    })
            end
        else
            local hero = match.sides[side_id].hero_by_id[
                slot.hero_id]
            if hero.attack_range > 1 then
                combat_launch_hero_projectile(
                    match,
                    batch_id,
                    side_id,
                    slot,
                    attack,
                    target_side_id,
                    target,
                    commands)
            else
                local hero_commands =
                    combat_build_normal_attack_commands_for_target(
                        match,
                        side_id,
                        slot,
                        target_side_id,
                        target,
                        "hero")
                for command_index = 1, #hero_commands do
                    commands[#commands + 1] =
                        hero_commands[command_index]
                end
            end
            attack.hit_resolved = true
        end
    end
    if now_ms >= attack.finish_due_time_ms then
        slot.hero_attack = nil
        slot.facing_semantic = combat_idle_semantic(
            slot.last_horizontal_facing)
    end
    return true, nil
end

function Match_ProjectileAdvanceInPlace(
        match, now_ms, batch_id, commands)
    if type(match) ~= "table"
            or not combat_is_integer(now_ms)
            or now_ms < 0
            or type(commands) ~= "table" then
        return false, "projectile_advance_invalid"
    end
    for projectile_index = 1, #match.projectiles do
        local projectile = match.projectiles[projectile_index]
        if not projectile.resolving
                and now_ms >= projectile.arrival_time_ms then
            local target_side_id, target_slot_index, target =
                combat_target_active(
                    match,
                    projectile.source_side,
                    projectile.target_entity_id)
            projectile.resolving = true
            if target ~= nil
                    and target_side_id == projectile.target_side
                    and target_slot_index == projectile.target_slot then
                combat_append_projectile_commands(
                    commands, projectile)
                if Match_RecordEvent ~= nil then
                    Match_RecordEvent(
                        match,
                        batch_id,
                        "hero.projectile.arrived",
                        projectile.source_side,
                        projectile.source_slot,
                        {
                            projectile_id = projectile.projectile_id,
                            attack_id = projectile.attack_id,
                            entity_id = projectile.source_entity_id,
                            target_entity_id = projectile.target_entity_id,
                        })
                end
            elseif Match_RecordEvent ~= nil then
                Match_RecordEvent(
                    match,
                    batch_id,
                    "hero.projectile.expired",
                    projectile.source_side,
                    projectile.source_slot,
                    {
                        projectile_id = projectile.projectile_id,
                        attack_id = projectile.attack_id,
                        entity_id = projectile.source_entity_id,
                        target_entity_id = projectile.target_entity_id,
                    })
            end
        end
    end
    return true, nil
end

local function combat_cleanup_resolved_projectiles(match)
    local remaining = {}
    for projectile_index = 1, #match.projectiles do
        local projectile = match.projectiles[projectile_index]
        if not projectile.resolving then
            remaining[#remaining + 1] = projectile
        end
    end
    match.projectiles = remaining
end

local function combat_append(
        destination, source)
    for index = 1, #source do
        destination[#destination + 1] =
            source[index]
    end
end

function Match_TriggerFirstContactInPlace(
        match, side_id, slot)
    if slot.first_contact_triggered
            or not slot.in_attack_range then
        return {}
    end
    slot.first_contact_triggered = true
    return combat_passive_trigger_commands(
        match, side_id, slot, "first_contact")
end

local function combat_build_tick_commands(
        match, tick_ms, now_ms, batch_id)
    local commands = {}
    local side_order = { "own", "enemy" }
    for side_index = 1, #side_order do
        local side_id = side_order[side_index]
        local side = match.sides[side_id]
        for slot_index = 1, #side.slots do
            local slot = side.slots[slot_index]
            if slot.hero_id ~= 0 then
                combat_append(
                    commands,
                    Match_TriggerFirstContactInPlace(
                        match, side_id, slot))
                local stunned =
                    Match_HasControl(slot, "stun")
                local disarmed =
                    Match_HasControl(slot, "disarm")
                local silenced =
                    Match_HasControl(slot, "silence")
                local hero =
                    side.hero_by_id[slot.hero_id]
                slot.skill_elapsed_ms =
                    slot.skill_elapsed_ms + tick_ms

                local hero_advanced, hero_advance_error =
                    Match_HeroAttackAdvanceInPlace(
                        match,
                        side_id,
                        slot,
                        now_ms,
                        batch_id,
                        commands)
                if not hero_advanced then
                    return nil, hero_advance_error
                end
                if slot.in_attack_range
                        and not stunned
                        and not disarmed then
                    local _, _, target =
                        combat_target_active(
                            match,
                            side_id,
                            slot.target_entity_id)
                    local hero_started, hero_start_error =
                        Match_HeroAttackStartInPlace(
                            match,
                            side_id,
                            slot,
                            target,
                            now_ms,
                            batch_id)
                    if not hero_started then
                        return nil, hero_start_error
                    end
                end

                local pulse_advanced, pulse_error =
                    Match_TroopPulseAdvanceInPlace(
                        match,
                        side_id,
                        slot,
                        now_ms,
                        batch_id,
                        commands)
                if not pulse_advanced then
                    return nil, pulse_error
                end

                local skill =
                    match.config.skill_by_id[
                        hero.innate_skill_id]
                local skill_due = skill ~= nil
                    and (slot.skill_cast_count == 0
                        and slot.skill_elapsed_ms
                            >= skill.first_cast_ms
                        or slot.skill_cast_count > 0
                            and slot.skill_elapsed_ms
                                >= Match_GetSkillCooldownMs(
                                    match,
                                    side_id,
                                    slot,
                                    skill))
                if skill_due
                        and not stunned
                        and not silenced then
                    local skill_commands =
                        Match_BuildSkillCommands(
                            match,
                            side_id,
                            slot_index)
                    if skill_commands ~= nil then
                        combat_append(
                            commands,
                            skill_commands)
                        slot.skill_cast_count =
                            slot.skill_cast_count + 1
                        slot.skill_elapsed_ms = 0
                        if Match_RecordEvent ~= nil then
                            Match_RecordEvent(
                                match,
                                batch_id,
                                "skill.cast",
                                side_id,
                                slot_index,
                                {
                                    skill_id = skill.id,
                                    cast_count =
                                        slot.skill_cast_count,
                                    vfx_key =
                                        skill.vfx_key,
                                })
                        end
                    end
                end
            end
        end
    end
    return commands, nil
end

function Match_CombatStep(match)
    if type(match) ~= "table" then
        return false, "match_invalid"
    end
    if match.phase ~= "round_combat" then
        return false, "phase_not_round_combat"
    end
    local working = Match_CloneForMutation(match)
    local tick_ms =
        working.config.rules.logic_tick_ms
    local batch_id = working.last_batch_id + 1
    if Match_ProcessPendingRetreatInPlace ~= nil then
        local processed, process_payload =
            Match_ProcessPendingRetreatInPlace(
                working, batch_id)
        if not processed then
            return false, process_payload
        end
        if working.phase ~= "round_combat" then
            local advanced, advance_payload =
                Match_ApplyEventBatch(
                    working,
                    batch_id,
                    tick_ms,
                    {})
            if not advanced then
                return false, advance_payload
            end
            local valid, invariant_error =
                Match_AssertInvariants(working)
            if not valid then
                return false, invariant_error
            end
            Match_ReplaceTableContents(
                match, working)
            return true, {
                batch_id = batch_id,
                phase = match.phase,
                round = match.round_index,
                command_count = 0,
                retreat = process_payload,
            }
        end
    end
    if Match_BotCombatTick ~= nil then
        local bot_ok, bot_error =
            Match_BotCombatTick(working)
        if not bot_ok then
            return false, bot_error
        end
    end
    local commands =
        Match_EffectAdvanceInPlace(
            working,
            working.round_elapsed_ms + tick_ms,
            batch_id)
    local now_ms = working.round_elapsed_ms + tick_ms
    local moved, move_error =
        Match_NavigationMutateInPlace(
            working, tick_ms, batch_id)
    if not moved then
        return false, move_error
    end
    local projectiles_advanced, projectile_error =
        Match_ProjectileAdvanceInPlace(
            working, now_ms, batch_id, commands)
    if not projectiles_advanced then
        return false, projectile_error
    end
    local tick_commands, tick_error =
        combat_build_tick_commands(
            working, tick_ms, now_ms, batch_id)
    if tick_commands == nil then
        return false, tick_error
    end
    combat_append(commands, tick_commands)
    if Match_BuildTowerCommands ~= nil then
        local side_order = { "own", "enemy" }
        for side_index = 1, #side_order do
            local tower_commands, tower_error =
                Match_BuildTowerCommands(
                    working,
                    side_order[side_index],
                    tick_ms,
                    false)
            if tower_commands == nil then
                return false, tower_error
            end
            combat_append(
                commands, tower_commands)
        end
    end
    for index = 1, #commands do
        commands[index].seq = index
        commands[index].amount_fp =
            commands[index].amount_fp or 0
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
    combat_cleanup_resolved_projectiles(working)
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
        command_count = #commands,
    }
end

print("[match_combat] deterministic attacks, skills, and passives loaded")
