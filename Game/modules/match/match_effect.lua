local MATCH_LEGACY_EFFECT_KIND = {
    [1] = "normal_damage",
    [2] = "heal_hero",
    [3] = "control",
    [4] = "modify_move_speed_bp",
    [5] = "control",
    [6] = "control",
    [7] = "control",
    [8] = "control",
    [9] = "modify_attack_interval_bp",
    [10] = "modify_output_bp",
    [11] = "modify_attack_interval_bp",
    [12] = "grant_hero_shield",
    [13] = "modify_output_bp",
    [14] = "damage_amplify_bp",
}

local MATCH_LEGACY_CONTROL = {
    [3] = "knockback",
    [5] = "stun",
    [6] = "disarm",
    [7] = "root",
    [8] = "silence",
}

local function effect_is_integer(value)
    return type(value) == "number"
        and value == math.floor(value)
end

local function effect_valid_side(side_id)
    return side_id == "own" or side_id == "enemy"
end

local function effect_side_slot(
        match, side_id, slot_index)
    if type(match) ~= "table"
            or type(match.sides) ~= "table"
            or not effect_valid_side(side_id)
            or not effect_is_integer(slot_index)
            or slot_index < 1
            or slot_index
                > match.config.rules.active_slot_count then
        return nil, nil
    end
    local side = match.sides[side_id]
    if type(side) ~= "table" then
        return nil, nil
    end
    return side, side.slots[slot_index]
end

local function effect_target_active(
        match, side_id, slot_index)
    local side, slot = effect_side_slot(
        match, side_id, slot_index)
    if side == nil or slot.hero_id == 0 then
        return false
    end
    local hero = side.hero_by_id[slot.hero_id]
    return hero ~= nil and hero.alive and hero.hp_fp > 0
end

local function effect_copy_common(context)
    return {
        seq = context.seq or 0,
        source_side = context.source_side,
        source_slot = context.source_slot or 0,
        source_kind = context.source_kind or "effect",
        target_side = context.target_side,
        target_slot = context.target_slot,
        amount_fp = context.value_fp or 0,
        value_bp = context.value_bp or 0,
        duration_ms = context.duration_ms or 0,
        interval_ms = context.interval_ms or 0,
        tick_count = context.tick_count or 0,
        source_key = context.source_key or "",
        effect_sequence = context.effect_sequence or 0,
        scope = context.scope or "",
        stat = context.stat or "",
    }
end

function Match_EffectBuildLegacyCommand(
        effect_type, context)
    if not effect_is_integer(effect_type)
            or MATCH_LEGACY_EFFECT_KIND[
                effect_type] == nil then
        return nil, "legacy_effect_type_invalid"
    end
    if type(context) ~= "table"
            or not effect_valid_side(
                context.source_side)
            or not effect_valid_side(
                context.target_side)
            or not effect_is_integer(
                context.target_slot)
            or context.target_slot < 1 then
        return nil, "effect_target_invalid"
    end
    local command = effect_copy_common(context)
    command.kind =
        MATCH_LEGACY_EFFECT_KIND[effect_type]
    if effect_type == 1 or effect_type == 2 then
        command.duration_ms = 0
        command.interval_ms = 0
        command.tick_count = 0
    elseif effect_type == 3 then
        command.control = "knockback"
        command.distance = math.max(
            0, math.floor(context.distance or 0))
    elseif effect_type == 4 then
        command.value_bp = -math.abs(
            context.value_bp or 0)
        command.stat = "move_speed_bp"
    elseif MATCH_LEGACY_CONTROL[
            effect_type] ~= nil then
        command.control =
            MATCH_LEGACY_CONTROL[effect_type]
    elseif effect_type == 9 then
        command.value_bp = -math.abs(
            context.value_bp or 0)
        command.stat = "attack_interval_bp"
    elseif effect_type == 10 then
        command.value_bp = -math.abs(
            context.value_bp or 0)
        command.stat = "normal_output_bp"
    elseif effect_type == 11 then
        command.value_bp = math.abs(
            context.value_bp or 0)
        command.stat = "attack_interval_bp"
    elseif effect_type == 13 then
        command.stat = "trigger_bonus_bp"
    elseif effect_type == 14 then
        command.stat = "damage_amplify_bp"
    end
    return { command }, nil
end

function Match_GetLegacyEffectParity()
    local result = {}
    for effect_type = 1, 14 do
        result[effect_type] = {
            kind = MATCH_LEGACY_EFFECT_KIND[
                effect_type],
            control = MATCH_LEGACY_CONTROL[
                effect_type] or "",
        }
    end
    return result
end

local function effect_remove_at(slot, index)
    local record = slot.effects[index]
    if record ~= nil
            and record.kind == "timed_shield"
            and (record.remaining_fp or 0) > 0 then
        if record.scope == "squad" then
            slot.squad_shield_fp = math.max(
                0,
                slot.squad_shield_fp
                    - record.remaining_fp)
        else
            slot.hero_shield_fp = math.max(
                0,
                slot.hero_shield_fp
                    - record.remaining_fp)
        end
    end
    table.remove(slot.effects, index)
end

local function effect_identity(record)
    return table.concat({
        tostring(record.kind or ""),
        tostring(record.stat or ""),
        tostring(record.control or ""),
        tostring(record.source_entity_id or 0),
        tostring(record.source_key or ""),
        tostring(record.scope or ""),
    }, "|")
end

local function effect_add_record(
        match, side_id, slot_index, values)
    local _, slot = effect_side_slot(
        match, side_id, slot_index)
    if slot == nil or slot.hero_id == 0 then
        return nil, "effect_target_inactive"
    end
    local duration_ms = values.duration_ms or 0
    if not effect_is_integer(duration_ms)
            or duration_ms <= 0 then
        return nil, "effect_duration_invalid"
    end
    local source_entity_id = 0
    if effect_valid_side(values.source_side)
            and effect_is_integer(values.source_slot)
            and values.source_slot >= 1 then
        local _, source_slot = effect_side_slot(
            match,
            values.source_side,
            values.source_slot)
        if source_slot ~= nil then
            source_entity_id =
                source_slot.entity_id
        end
    end
    local record = {
        id = 0,
        kind = values.kind or "modifier",
        stat = values.stat or "",
        scope = values.scope or "",
        radius = values.radius or 0,
        control = values.control or "",
        value_fp = values.value_fp or 0,
        value_bp = values.value_bp or 0,
        remaining_fp = values.remaining_fp or 0,
        source_side = values.source_side or "",
        source_slot = values.source_slot or 0,
        source_entity_id = source_entity_id,
        source_key = values.source_key or "",
        effect_sequence =
            values.effect_sequence or 0,
        started_ms = match.round_elapsed_ms,
        end_ms = match.round_elapsed_ms
            + duration_ms,
        interval_ms = values.interval_ms or 0,
        next_tick_ms = match.round_elapsed_ms
            + (values.interval_ms or 0),
        ticks_remaining = values.tick_count or 0,
    }

    if record.kind ~= "timed_shield" then
        local identity = effect_identity(record)
        for index = 1, #slot.effects do
            local old = slot.effects[index]
            if effect_identity(old) == identity then
                old.value_fp = record.value_fp
                old.value_bp = record.value_bp
                old.end_ms = record.end_ms
                old.interval_ms = record.interval_ms
                old.next_tick_ms =
                    record.next_tick_ms
                old.ticks_remaining =
                    record.ticks_remaining
                old.effect_sequence =
                    record.effect_sequence
                return old, nil
            end
        end
    end

    match.effect_seq = match.effect_seq + 1
    record.id = match.effect_seq
    slot.effects[#slot.effects + 1] = record
    return record, nil
end

function Match_GetModifierBp(slot, stat)
    if type(slot) ~= "table"
            or type(slot.effects) ~= "table"
            or type(stat) ~= "string" then
        return 0
    end
    local result = 0
    for index = 1, #slot.effects do
        local record = slot.effects[index]
        if record.stat == stat then
            result = result
                + (record.value_bp or 0)
        end
    end
    return result
end

function Match_GetTargetScoreDelta(
        source_slot, target_slot)
    if type(source_slot) ~= "table"
            or type(target_slot) ~= "table"
            or type(target_slot.effects) ~= "table" then
        return 0
    end
    local distance = math.abs(
        source_slot.row - target_slot.row)
        + math.abs(
            source_slot.col - target_slot.col)
    local result = 0
    for index = 1, #target_slot.effects do
        local record = target_slot.effects[index]
        if record.stat == "target_score_delta"
                and ((record.radius or 0) <= 0
                    or distance
                        <= record.radius) then
            result = result
                + (record.value_bp or 0)
                + (record.value_fp or 0)
        end
    end
    return result
end

function Match_HasControl(slot, control)
    if type(slot) ~= "table"
            or type(slot.effects) ~= "table" then
        return false
    end
    for index = 1, #slot.effects do
        local record = slot.effects[index]
        if record.kind == "control"
                and record.control == control then
            return true
        end
    end
    return false
end

function Match_EffectConsumeShieldInPlace(
        slot, scope, incoming_fp)
    if type(slot) ~= "table"
            or incoming_fp <= 0 then
        return incoming_fp, 0
    end
    local field = scope == "squad"
        and "squad_shield_fp"
        or "hero_shield_fp"
    local remaining = incoming_fp
    local absorbed = 0
    for index = 1, #slot.effects do
        local record = slot.effects[index]
        if remaining > 0
                and record.kind == "timed_shield"
                and record.scope == scope
                and record.remaining_fp > 0 then
            local consumed = math.min(
                record.remaining_fp, remaining)
            record.remaining_fp =
                record.remaining_fp - consumed
            slot[field] = math.max(
                0, slot[field] - consumed)
            remaining = remaining - consumed
            absorbed = absorbed + consumed
        end
    end
    if remaining > 0 then
        local consumed = math.min(
            slot[field], remaining)
        slot[field] = slot[field] - consumed
        remaining = remaining - consumed
        absorbed = absorbed + consumed
    end
    return remaining, absorbed
end

function Match_EffectAddTimedShieldInPlace(
        match, side_id, slot_index, scope,
        amount_fp, duration_ms, command)
    if amount_fp <= 0 then
        return nil, "effect_amount_invalid"
    end
    local _, slot = effect_side_slot(
        match, side_id, slot_index)
    if slot == nil or slot.hero_id == 0 then
        return nil, "effect_target_inactive"
    end
    local record, add_error = effect_add_record(
        match,
        side_id,
        slot_index,
        {
            kind = "timed_shield",
            stat = scope == "squad"
                and "squad_shield_fp"
                or "hero_shield_fp",
            scope = scope,
            remaining_fp = amount_fp,
            duration_ms = duration_ms,
            source_side = command.source_side,
            source_slot = command.source_slot,
            source_key = command.source_key,
            effect_sequence =
                command.effect_sequence,
        })
    if record == nil then
        return nil, add_error
    end
    if scope == "squad" then
        slot.squad_shield_fp =
            slot.squad_shield_fp + amount_fp
    else
        slot.hero_shield_fp =
            slot.hero_shield_fp + amount_fp
    end
    return record, nil
end

function Match_EffectClearSlotInPlace(slot)
    if type(slot) ~= "table"
            or type(slot.effects) ~= "table" then
        return
    end
    for index = #slot.effects, 1, -1 do
        effect_remove_at(slot, index)
    end
end

function Match_EffectClearForEntityInPlace(
        match, entity_id)
    if type(match) ~= "table"
            or not effect_is_integer(entity_id) then
        return
    end
    local side_order = { "own", "enemy" }
    for side_index = 1, #side_order do
        local side = match.sides[
            side_order[side_index]]
        for slot_index = 1, #side.slots do
            local slot = side.slots[slot_index]
            if slot.entity_id == entity_id then
                Match_EffectClearSlotInPlace(slot)
            else
                for effect_index =
                        #slot.effects, 1, -1 do
                    if slot.effects[effect_index]
                            .source_entity_id
                            == entity_id then
                        effect_remove_at(
                            slot, effect_index)
                    end
                end
            end
        end
    end
end

local function effect_add_modifier(
        match, command, kind, stat)
    local record, add_error = effect_add_record(
        match,
        command.target_side,
        command.target_slot,
        {
            kind = kind,
            stat = command.stat ~= nil
                    and command.stat ~= ""
                    and command.stat
                or stat,
            scope = command.scope,
            radius = command.radius,
            control = command.control,
            value_fp = command.amount_fp,
            value_bp = command.value_bp,
            duration_ms = command.duration_ms,
            interval_ms = command.interval_ms,
            tick_count = command.tick_count,
            source_side = command.source_side,
            source_slot = command.source_slot,
            source_key = command.source_key,
            effect_sequence =
                command.effect_sequence,
        })
    if record == nil then
        return false, add_error
    end
    return true, {
        effect_id = record.id,
        kind = command.kind,
        stat = record.stat,
        duration_ms = command.duration_ms,
    }
end

local function effect_cell_occupied(
        match, row, col, ignored_entity_id)
    local side_order = { "own", "enemy" }
    for side_index = 1, #side_order do
        local side = match.sides[
            side_order[side_index]]
        for slot_index = 1, #side.slots do
            local slot = side.slots[slot_index]
            if slot.hero_id ~= 0
                    and slot.entity_id
                        ~= ignored_entity_id
                    and slot.row == row
                    and slot.col == col then
                return true
            end
        end
    end
    return false
end

local function effect_apply_knockback(
        match, command)
    local _, target = effect_side_slot(
        match,
        command.target_side,
        command.target_slot)
    local _, source = effect_side_slot(
        match,
        command.source_side,
        command.source_slot)
    if target == nil or source == nil then
        return false, "effect_knockback_source_invalid"
    end
    local distance = math.max(
        0, math.floor(command.distance or 0))
    local row_delta = target.row - source.row
    local col_delta = target.col - source.col
    local row_step = 0
    local col_step = 0
    if math.abs(col_delta) >= math.abs(row_delta)
            and col_delta ~= 0 then
        col_step = col_delta > 0 and 1 or -1
    elseif row_delta ~= 0 then
        row_step = row_delta > 0 and 1 or -1
    else
        row_step =
            command.target_side == "own"
            and 1 or -1
    end
    local moved = 0
    for _ = 1, distance do
        local next_row = target.row + row_step
        local next_col = target.col + col_step
        if next_row < 1
                or next_row > match.config.grid.rows
                or next_col < 1
                or next_col > match.config.grid.cols
                or effect_cell_occupied(
                    match,
                    next_row,
                    next_col,
                    target.entity_id) then
            break
        end
        target.row = next_row
        target.col = next_col
        moved = moved + 1
    end
    target.path = {
        { r = target.row, c = target.col },
    }
    target.path_index = 1
    target.move_progress_fp = 0
    target.reservation = {}
    target.blocked_ms = 0
    target.target_refresh_elapsed_ms =
        match.config.rules.target_refresh_ms
    target.in_attack_range = false
    return true, {
        kind = command.kind,
        control = "knockback",
        moved_cells = moved,
        row = target.row,
        col = target.col,
    }
end

function Match_ApplyEffectCommandInPlace(
        match, command)
    if not effect_target_active(
            match,
            command.target_side,
            command.target_slot) then
        return true, {
            kind = command.kind,
            skipped = "target_inactive",
        }
    end
    if command.kind == "modify_output_bp" then
        return effect_add_modifier(
            match,
            command,
            "modifier",
            "normal_output_bp")
    end
    if command.kind
            == "modify_attack_interval_bp" then
        return effect_add_modifier(
            match,
            command,
            "modifier",
            "attack_interval_bp")
    end
    if command.kind == "modify_move_speed_bp" then
        return effect_add_modifier(
            match,
            command,
            "modifier",
            "move_speed_bp")
    end
    if command.kind == "modify_mitigation_bp" then
        return effect_add_modifier(
            match,
            command,
            "modifier",
            "general_damage_taken_bp")
    end
    if command.kind == "taunt_score" then
        return effect_add_modifier(
            match,
            command,
            "modifier",
            "target_score_delta")
    end
    if command.kind == "damage_amplify_bp" then
        return effect_add_modifier(
            match,
            command,
            "modifier",
            "damage_amplify_bp")
    end
    if command.kind == "control" then
        if command.control == "knockback" then
            return effect_apply_knockback(
                match, command)
        end
        return effect_add_modifier(
            match,
            command,
            "control",
            "control")
    end
    if command.kind == "damage_over_time" then
        return effect_add_modifier(
            match,
            command,
            "damage_over_time",
            "damage_over_time")
    end
    if command.kind == "heal_over_time" then
        return effect_add_modifier(
            match,
            command,
            "heal_over_time",
            "heal_over_time")
    end
    return false, "effect_command_kind_invalid"
end

local function effect_tick_command(
        match, side_id, slot_index, record)
    local kind = record.kind
            == "damage_over_time"
        and "normal_damage"
        or "heal_hero"
    return {
        seq = 0,
        kind = kind,
        source_side = record.source_side,
        source_slot = record.source_slot,
        source_kind = "effect",
        target_side = side_id,
        target_slot = slot_index,
        amount_fp = record.value_fp,
        source_key = record.source_key,
        effect_sequence =
            record.effect_sequence,
    }
end

function Match_EffectAdvanceInPlace(
        match, now_ms, batch_id)
    local commands = {}
    local side_order = { "own", "enemy" }
    for side_index = 1, #side_order do
        local side_id = side_order[side_index]
        local side = match.sides[side_id]
        for slot_index = 1, #side.slots do
            local slot = side.slots[slot_index]
            local effect_index = 1
            while effect_index <= #slot.effects do
                local record =
                    slot.effects[effect_index]
                if (record.kind
                        == "damage_over_time"
                        or record.kind
                            == "heal_over_time")
                        and record.interval_ms > 0 then
                    while record.ticks_remaining > 0
                            and record.next_tick_ms
                                <= now_ms
                            and record.next_tick_ms
                                <= record.end_ms do
                        commands[#commands + 1] =
                            effect_tick_command(
                                match,
                                side_id,
                                slot_index,
                                record)
                        record.ticks_remaining =
                            record.ticks_remaining - 1
                        record.next_tick_ms =
                            record.next_tick_ms
                                + record.interval_ms
                    end
                end
                local periodic_done =
                    (record.kind
                        == "damage_over_time"
                        or record.kind
                            == "heal_over_time")
                    and record.ticks_remaining <= 0
                if record.end_ms <= now_ms
                        or periodic_done then
                    if Match_RecordEvent ~= nil then
                        Match_RecordEvent(
                            match,
                            batch_id,
                            "effect.expired",
                            side_id,
                            slot_index,
                            {
                                effect_id = record.id,
                                kind = record.kind,
                                stat = record.stat,
                            })
                    end
                    effect_remove_at(
                        slot, effect_index)
                else
                    effect_index =
                        effect_index + 1
                end
            end
        end
    end
    return commands
end

print("[match_effect] pure effect commands and timed state loaded")
