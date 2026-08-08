function Match_FloorMulBp(value, bp)
    return math.floor(value * bp / 10000)
end

function Match_CeilDiv(value, divisor)
    if value <= 0 then
        return 0
    end
    return math.floor((value + divisor - 1) / divisor)
end

function Match_Clamp(value, minimum, maximum)
    if value < minimum then
        return minimum
    end
    if value > maximum then
        return maximum
    end
    return value
end

local function is_integer(value)
    return type(value) == "number" and value == math.floor(value)
end

function Match_DeepCopy(value, seen)
    if type(value) ~= "table" then
        return value
    end
    local copies = seen or {}
    if copies[value] ~= nil then
        return copies[value]
    end
    local result = {}
    copies[value] = result
    for key, item in pairs(value) do
        result[Match_DeepCopy(key, copies)] = Match_DeepCopy(item, copies)
    end
    return result
end

-- Mutation clones keep only events produced by the current transaction.
-- Existing event records are immutable and remain on the source match until
-- Match_ReplaceTableContents commits the validated working state.
local MATCH_MUTATION_EVENT_BASE =
    setmetatable({}, { __mode = "k" })

function Match_CloneForMutation(match)
    if type(match) ~= "table" then
        return Match_DeepCopy(match)
    end
    local result = {}
    local copies = {
        [match] = result,
    }
    for key, item in pairs(match) do
        local copied_key =
            Match_DeepCopy(key, copies)
        if key == "config" then
            result[copied_key] = item
        elseif key == "events" then
            result[copied_key] = {}
            MATCH_MUTATION_EVENT_BASE[result] =
                item
        else
            result[copied_key] =
                Match_DeepCopy(item, copies)
        end
    end
    return result
end

function Match_ReplaceTableContents(target, source)
    local source_event_base =
        MATCH_MUTATION_EVENT_BASE[source]
    local target_event_base =
        MATCH_MUTATION_EVENT_BASE[target]
    if source_event_base ~= nil then
        local pending_events =
            source.events or {}
        for index = 1, #pending_events do
            source_event_base[
                #source_event_base + 1] =
                pending_events[index]
        end
        source.events = source_event_base
    end
    for key in pairs(target) do
        target[key] = nil
    end
    for key, value in pairs(source) do
        target[key] = value
    end
    MATCH_MUTATION_EVENT_BASE[source] = nil
    MATCH_MUTATION_EVENT_BASE[target] =
        target_event_base
end

local function escape_string(value)
    return '"' .. string.gsub(value, '[%z\1-\31\\"]', function(character)
        local replacements = {
            ['"'] = '\\"',
            ['\\'] = '\\\\',
            ['\b'] = '\\b',
            ['\f'] = '\\f',
            ['\n'] = '\\n',
            ['\r'] = '\\r',
            ['\t'] = '\\t',
        }
        return replacements[character]
            or string.format("\\u%04x", string.byte(character))
    end) .. '"'
end

local function is_array(value)
    local count = 0
    local maximum = 0
    for key in pairs(value) do
        if not is_integer(key) or key < 1 then
            return false, 0
        end
        count = count + 1
        if key > maximum then
            maximum = key
        end
    end
    return count == maximum, maximum
end

local function canonical_key_less(left, right)
    local left_type = type(left)
    local right_type = type(right)
    if left_type ~= right_type then
        return left_type < right_type
    end
    if left_type == "number" or left_type == "string" then
        return left < right
    end
    return tostring(left) < tostring(right)
end

function Match_CanonicalSerialize(value)
    local value_type = type(value)
    if value_type == "nil" then
        return "null"
    end
    if value_type == "boolean" or value_type == "number" then
        return tostring(value)
    end
    if value_type == "string" then
        return escape_string(value)
    end
    if value_type ~= "table" then
        error("canonical_type_unsupported:" .. value_type)
    end

    local array, length = is_array(value)
    local parts = {}
    if array then
        for index = 1, length do
            parts[index] = Match_CanonicalSerialize(value[index])
        end
        return "[" .. table.concat(parts, ",") .. "]"
    end

    local keys = {}
    for key in pairs(value) do
        keys[#keys + 1] = key
    end
    table.sort(keys, canonical_key_less)
    for index = 1, #keys do
        local key = keys[index]
        parts[index] = escape_string(tostring(key))
            .. ":" .. Match_CanonicalSerialize(value[key])
    end
    return "{" .. table.concat(parts, ",") .. "}"
end

local function troop_hp_for_count(config, troop_type, troop_count)
    if troop_count <= 0 then
        return 0
    end
    local troop = config.troop_by_type[troop_type]
    if troop == nil then
        return 0
    end
    local full_hp_fp = troop.full_capacity_hp
        * config.rules.fixed_point_scale
    return math.floor(
        full_hp_fp * troop_count / config.rules.slot_troop_cap)
end

function Match_TroopHpForCount(config, troop_type, troop_count)
    return troop_hp_for_count(config, troop_type, troop_count)
end

function Match_TroopVisualCount(config, troop_count)
    if type(config) ~= "table"
            or type(config.rules) ~= "table" then
        return nil, "troop_visual_config_invalid"
    end
    local units_per_model =
        config.rules.squad_visual_units_per_model
    local max_models = config.rules.squad_visual_max_models
    local troop_cap = config.rules.slot_troop_cap
    if not is_integer(units_per_model)
            or units_per_model <= 0
            or not is_integer(max_models)
            or max_models <= 0
            or not is_integer(troop_cap)
            or troop_cap ~= units_per_model * max_models then
        return nil, "troop_visual_config_invalid"
    end
    if not is_integer(troop_count) then
        return nil, "troop_visual_count_invalid"
    end
    if troop_count < 0 or troop_count > troop_cap then
        return nil, "troop_visual_count_range"
    end
    if troop_count == 0 then
        return 0, nil
    end
    local visual_count = math.floor(
        troop_count / units_per_model)
    if visual_count < 1 then
        visual_count = 1
    end
    if visual_count > max_models then
        visual_count = max_models
    end
    return visual_count, nil
end

local function create_hero(config, hero_id)
    local template = config.hero_by_id[hero_id]
    if template == nil then
        return nil
    end
    local scale = config.rules.fixed_point_scale
    return {
        hero_id = template.id,
        npc_id = template.npc_id,
        name = template.name,
        faction = template.faction,
        troop_type = template.troop_type,
        role = template.role,
        tags = Match_DeepCopy(template.tags),
        innate_skill_id = template.innate_skill_id,
        passive_id = 0,
        max_hp_fp = template.max_hp * scale,
        hp_fp = template.max_hp * scale,
        hero_dps_fp = template.hero_dps * scale,
        attack_interval_ms = template.attack_interval_ms,
        attack_range = template.attack_range,
        alive = true,
        active_slot = 0,
    }
end

local function create_slot(index, side_id)
    local own_side = side_id == "own"
    return {
        index = index,
        entity_id = (own_side and 1000 or 2000) + index,
        hero_id = 0,
        troop_type = 0,
        troop_count = 0,
        troop_hp_fp = 0,
        squad_shield_fp = 0,
        hero_shield_fp = 0,
        general_mitigation_bp = 0,
        troop_mitigation_bp = 0,
        hero_mitigation_bp = 0,
        row = 0,
        col = 0,
        path = {},
        path_index = 1,
        move_progress_fp = 0,
        target_entity_id = 0,
        reservation = {},
        blocked_ms = 0,
        target_refresh_elapsed_ms = 0,
        facing_semantic = "idle_down",
        last_horizontal_facing = own_side
            and "right" or "left",
        in_attack_range = false,
        effects = {},
        hero_attack = nil,
        hero_next_ready_time_ms = 0,
        troop_target_entity_id = 0,
        troop_pulse_id = 0,
        troop_due_time_ms = 0,
        troop_visual_announced = false,
        skill_elapsed_ms = 0,
        skill_cast_count = 0,
        normal_attack_count = 0,
        opening_troops = 0,
        first_contact_triggered = false,
        troops_zero_triggered = false,
        hero_low_hp_triggered = false,
        passive_counters = {},
    }
end

function Match_ResetSlotCombatState(slot)
    if type(slot) ~= "table" then
        return false
    end
    slot.effects = {}
    slot.hero_attack = nil
    slot.hero_next_ready_time_ms = 0
    Match_ResetTroopPulseInPlace(slot)
    slot.skill_elapsed_ms = 0
    slot.skill_cast_count = 0
    slot.normal_attack_count = 0
    slot.opening_troops = slot.troop_count or 0
    slot.first_contact_triggered = false
    slot.troops_zero_triggered = false
    slot.hero_low_hp_triggered = false
    slot.passive_counters = {}
    return true
end

function Match_ResetTroopPulseInPlace(slot)
    if type(slot) ~= "table" then
        return false
    end
    slot.troop_target_entity_id = 0
    slot.troop_pulse_id = 0
    slot.troop_due_time_ms = 0
    slot.troop_visual_announced = false
    return true
end

local function create_side(config, side_id, hero_ids)
    local side = {
        side_id = side_id,
        initial_troops = config.rules.initial_total_troops,
        reserve_troops = config.rules.initial_total_troops,
        permanent_troop_loss = 0,
        heroes = {},
        hero_by_id = {},
        slots = {},
        formation_id = 0,
        ready = false,
        fortifications = {},
        round_loss = {},
        match_loss = {},
    }

    for index = 1, #hero_ids do
        local hero = create_hero(config, hero_ids[index])
        side.heroes[index] = hero
        side.hero_by_id[hero.hero_id] = hero
    end
    for index = 1, config.rules.active_slot_count do
        side.slots[index] = create_slot(index, side_id)
    end

    local building_base =
        side_id == "own" and 3000 or 4000
    local building_offsets = {
        camp = 1,
        barricade = 100,
        tower_left = 201,
        tower_right = 205,
    }
    local function create_building(
            template, instance_col)
        local col = instance_col
            or template.cols[1]
            or 0
        local offset =
            building_offsets[template.kind]
                or 500
        if template.kind == "barricade" then
            offset = offset + col
        end
        return {
            building_id = building_base + offset,
            template_id = template.id,
            kind = template.kind,
            name = template.name,
            npc_id = template.npc_id,
            max_hp_fp = template.max_hp
                * config.rules.fixed_point_scale,
            hp_fp = template.max_hp
                * config.rules.fixed_point_scale,
            row = side_id == "own"
                and template.own_row
                or template.enemy_row,
            col = col,
            cols = template.shared_hp
                and Match_DeepCopy(template.cols)
                or { col },
            shared_hp = template.shared_hp,
            blocks_column = template.blocks_column,
            full_loss_score_fp =
                template.full_loss_score_fp,
            target_entity_id = 0,
            attack_elapsed_ms = 0,
            has_fired = false,
        }
    end

    local forts = side.fortifications
    forts.ordered = {}
    forts.building_by_id = {}
    local function register(building)
        forts.ordered[#forts.ordered + 1] =
            building
        forts.building_by_id[
            building.building_id] = building
        return building
    end

    local camp_template =
        config.fort_by_kind.camp
    local camp = register(
        create_building(camp_template, 3))
    forts.camp = camp
    forts.camp_cells = {
        [2] = camp,
        [3] = camp,
        [4] = camp,
    }

    forts.barricades = {}
    local barricade_template =
        config.fort_by_kind.barricade
    for index = 1,
            #barricade_template.cols do
        local col =
            barricade_template.cols[index]
        forts.barricades[col] =
            register(
                create_building(
                    barricade_template,
                    col))
    end

    forts.towers = {}
    local left = register(
        create_building(
            config.fort_by_kind.tower_left))
    local right = register(
        create_building(
            config.fort_by_kind.tower_right))
    forts.towers.left = left
    forts.towers.right = right
    return side
end

function Match_CreateConfirmedSide(config, side_id, hero_ids)
    return create_side(config, side_id, hero_ids)
end

function Match_GetFortification(
        match, side_id, kind_or_id, col)
    if type(match) ~= "table"
            or type(match.sides) ~= "table"
            or (side_id ~= "own"
                and side_id ~= "enemy")
            or type(match.sides[side_id])
                ~= "table" then
        return nil, "side_invalid"
    end
    local forts =
        match.sides[side_id].fortifications
    if is_integer(kind_or_id) then
        local building =
            forts.building_by_id[kind_or_id]
        return building,
            building ~= nil
                and nil
                or "building_missing"
    end
    if kind_or_id == "camp" then
        return forts.camp, nil
    end
    if kind_or_id == "barricade" then
        local building =
            forts.barricades[col]
        return building,
            building ~= nil
                and nil
                or "building_missing"
    end
    if kind_or_id == "tower_left" then
        return forts.towers.left, nil
    end
    if kind_or_id == "tower_right" then
        return forts.towers.right, nil
    end
    return nil, "building_kind_invalid"
end

local function validate_roster(config, hero_ids)
    if type(hero_ids) ~= "table"
            or #hero_ids ~= config.rules.roster_size then
        return false, "roster_size"
    end
    local seen = {}
    for index = 1, #hero_ids do
        local hero_id = hero_ids[index]
        if not is_integer(hero_id)
                or config.hero_by_id[hero_id] == nil then
            return false, "roster_hero_invalid:" .. tostring(hero_id)
        end
        if seen[hero_id] then
            return false, "roster_hero_duplicate:" .. tostring(hero_id)
        end
        seen[hero_id] = true
    end
    return true, nil
end

function Match_ValidateConfirmedRoster(config, hero_ids)
    return validate_roster(config, hero_ids)
end

local function validate_unlocked_heroes(config, hero_ids)
    if type(hero_ids) ~= "table"
            or #hero_ids < config.rules.roster_size
            or #hero_ids > #config.heroes then
        return false, "unlocked_hero_count"
    end
    local seen = {}
    for index = 1, #hero_ids do
        local hero_id = hero_ids[index]
        if not is_integer(hero_id)
                or config.hero_by_id[hero_id] == nil then
            return false,
                "unlocked_hero_invalid:" .. tostring(hero_id)
        end
        if seen[hero_id] then
            return false,
                "unlocked_hero_duplicate:" .. tostring(hero_id)
        end
        seen[hero_id] = true
    end
    return true, nil
end

local function create_rng_stream(seed, stream_name)
    local derived, derive_error =
        Match_RngDerive(seed, stream_name)
    if derived == nil then
        return nil, derive_error
    end
    return Match_RngCreate(derived)
end

function Match_Create(seed, own_unlocked_hero_ids)
    if not is_integer(seed)
            or seed < 0
            or seed > 4294967295 then
        return nil, "seed_invalid"
    end
    local config, config_error = Match_ConfigLoad()
    if config == nil then
        return nil, config_error
    end
    local own_valid, own_error = validate_unlocked_heroes(
        config, own_unlocked_hero_ids)
    if not own_valid then
        return nil, "own_" .. own_error
    end

    local rng = {}
    local stream_names = {
        "own_roster",
        "enemy_roster",
        "own_passive",
        "enemy_passive",
        "bot",
        "combat",
    }
    for index = 1, #stream_names do
        local stream_name = stream_names[index]
        local stream, stream_error =
            create_rng_stream(seed, stream_name)
        if stream == nil then
            return nil, stream_error
        end
        rng[stream_name] = stream
    end

    local match = {
        seed = seed,
        config = config,
        phase = "setup_roster",
        phase_started_global_ms = 0,
        round_index = 0,
        round_elapsed_ms = 0,
        global_elapsed_ms = 0,
        event_seq = 0,
        effect_seq = 0,
        attack_seq = 0,
        projectile_seq = 0,
        pulse_seq = 0,
        projectiles = {},
        last_batch_id = 0,
        pending_round_watchdog = false,
        pending_global_timeout = false,
        pending_retreat = {
            own = nil,
            enemy = nil,
        },
        siege = nil,
        bot = {
            side = "enemy",
            next_retreat_check_ms =
                config.rules.bot_retreat_after_ms,
            low_power_samples = 0,
            decision_seq = 0,
            last_decision = "",
        },
        rng = rng,
        setup = {
            own_unlocked_hero_ids =
                Match_DeepCopy(own_unlocked_hero_ids),
            rosters = {
                own = {},
                enemy = {},
            },
            rosters_drawn = false,
            roster_confirmed = false,
            replacements_used = 0,
            locked_slots = {},
            locked_incoming_hero_ids = {},
            locked_outgoing_hero_ids = {},
            enemy_replacements_used = 0,
            enemy_locked_slots = {},
            enemy_locked_incoming_hero_ids = {},
            enemy_locked_outgoing_hero_ids = {},
            passive_attempt_limit =
                config.rules.passive_fallback_attempts,
            passive = {
                own = {
                    system_ids = {},
                    favorite_ids = {},
                    candidate_ids = {},
                    assignments = {},
                    used_fallback = false,
                },
                enemy = {
                    system_ids = {},
                    favorite_ids = {},
                    candidate_ids = {},
                    assignments = {},
                    used_fallback = false,
                },
            },
            passive_candidates_built = false,
            passive_confirmed = false,
        },
        sides = {},
        result = nil,
        events = {},
    }

    local valid, invariant_error = Match_AssertInvariants(match)
    if not valid then
        return nil, invariant_error
    end
    return match, nil
end

local function side_and_slot(match, side_id, slot_index)
    if type(match) ~= "table" or type(match.sides) ~= "table" then
        return nil, nil, "match_invalid"
    end
    if side_id ~= "own" and side_id ~= "enemy" then
        return nil, nil, "side_invalid"
    end
    local side = match.sides[side_id]
    if type(side) ~= "table" then
        return nil, nil, "side_uninitialized"
    end
    if not is_integer(slot_index)
            or slot_index < 1
            or slot_index > match.config.rules.active_slot_count then
        return nil, nil, "slot_invalid"
    end
    return side, side.slots[slot_index], nil
end

local function validate_prep(match)
    if type(match) ~= "table" then
        return false, "match_invalid"
    end
    if match.phase ~= "round_prep" then
        return false, "phase_not_round_prep"
    end
    return true, nil
end

local function validate_troop_count(match, troop_count)
    if not is_integer(troop_count) or troop_count < 0 then
        return false, "troop_count_invalid"
    end
    if troop_count > match.config.rules.slot_troop_cap then
        return false, "troop_cap_exceeded"
    end
    return true, nil
end

local function clear_slot(slot)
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

local function commit_side_mutation(match, side_id, backup)
    local valid, invariant_error = Match_AssertInvariants(match)
    if not valid then
        match.sides[side_id] = backup
        return false, invariant_error
    end
    return true, nil
end

function Match_AssignHero(match, side_id, slot_index, hero_id, troop_count)
    local prep_ok, prep_error = validate_prep(match)
    if not prep_ok then
        return false, prep_error
    end
    local count_ok, count_error = validate_troop_count(match, troop_count)
    if not count_ok then
        return false, count_error
    end
    local side, slot, lookup_error = side_and_slot(
        match, side_id, slot_index)
    if side == nil then
        return false, lookup_error
    end
    if slot.hero_id ~= 0 then
        return false, "slot_occupied"
    end
    if not is_integer(hero_id) or side.hero_by_id[hero_id] == nil then
        return false, "hero_invalid"
    end
    local hero = side.hero_by_id[hero_id]
    if not hero.alive or hero.hp_fp <= 0 then
        return false, "hero_dead"
    end
    if hero.active_slot ~= 0 then
        return false, "hero_already_active"
    end
    if troop_count > side.reserve_troops then
        return false, "troop_reserve_insufficient"
    end

    local backup = Match_DeepCopy(side)
    side.reserve_troops = side.reserve_troops - troop_count
    hero.active_slot = slot_index
    slot.hero_id = hero_id
    slot.troop_type = hero.troop_type
    slot.troop_count = troop_count
    slot.troop_hp_fp = troop_hp_for_count(
        match.config, slot.troop_type, troop_count)
    if Match_ApplyFormationPositionsInPlace ~= nil then
        Match_ApplyFormationPositionsInPlace(match, side_id)
    end

    local committed, invariant_error = commit_side_mutation(
        match, side_id, backup)
    if not committed then
        return false, invariant_error
    end
    return true, {
        side = side_id,
        slot = slot_index,
        hero_id = hero_id,
        troop_count = troop_count,
    }
end

function Match_UnassignHero(match, side_id, slot_index)
    local prep_ok, prep_error = validate_prep(match)
    if not prep_ok then
        return false, prep_error
    end
    local side, slot, lookup_error = side_and_slot(
        match, side_id, slot_index)
    if side == nil then
        return false, lookup_error
    end
    if slot.hero_id == 0 then
        return false, "slot_empty"
    end

    local backup = Match_DeepCopy(side)
    local hero_id = slot.hero_id
    local troop_count = slot.troop_count
    side.reserve_troops = side.reserve_troops + troop_count
    side.hero_by_id[hero_id].active_slot = 0
    clear_slot(slot)
    if Match_ApplyFormationPositionsInPlace ~= nil then
        Match_ApplyFormationPositionsInPlace(match, side_id)
    end

    local committed, invariant_error = commit_side_mutation(
        match, side_id, backup)
    if not committed then
        return false, invariant_error
    end
    return true, {
        side = side_id,
        slot = slot_index,
        hero_id = hero_id,
        returned_troops = troop_count,
    }
end

function Match_ReplaceHero(match, side_id, slot_index, hero_id)
    local prep_ok, prep_error = validate_prep(match)
    if not prep_ok then
        return false, prep_error
    end
    local side, slot, lookup_error = side_and_slot(
        match, side_id, slot_index)
    if side == nil then
        return false, lookup_error
    end
    if slot.hero_id == 0 then
        return false, "slot_empty"
    end
    if not is_integer(hero_id) or side.hero_by_id[hero_id] == nil then
        return false, "hero_invalid"
    end
    if slot.hero_id == hero_id then
        return false, "hero_already_active"
    end
    local replacement = side.hero_by_id[hero_id]
    if not replacement.alive or replacement.hp_fp <= 0 then
        return false, "hero_dead"
    end
    if replacement.active_slot ~= 0 then
        return false, "hero_already_active"
    end

    local backup = Match_DeepCopy(side)
    local prior_hero_id = slot.hero_id
    side.hero_by_id[prior_hero_id].active_slot = 0
    replacement.active_slot = slot_index
    slot.hero_id = hero_id
    slot.troop_type = replacement.troop_type
    slot.troop_hp_fp = troop_hp_for_count(
        match.config, slot.troop_type, slot.troop_count)

    local committed, invariant_error = commit_side_mutation(
        match, side_id, backup)
    if not committed then
        return false, invariant_error
    end
    return true, {
        side = side_id,
        slot = slot_index,
        prior_hero_id = prior_hero_id,
        hero_id = hero_id,
        troop_count = slot.troop_count,
    }
end

function Match_SetSlotTroops(match, side_id, slot_index, troop_count)
    local prep_ok, prep_error = validate_prep(match)
    if not prep_ok then
        return false, prep_error
    end
    local count_ok, count_error = validate_troop_count(match, troop_count)
    if not count_ok then
        return false, count_error
    end
    local side, slot, lookup_error = side_and_slot(
        match, side_id, slot_index)
    if side == nil then
        return false, lookup_error
    end
    if slot.hero_id == 0 then
        return false, "slot_empty"
    end
    local delta = troop_count - slot.troop_count
    if delta > side.reserve_troops then
        return false, "troop_reserve_insufficient"
    end

    local backup = Match_DeepCopy(side)
    side.reserve_troops = side.reserve_troops - delta
    slot.troop_count = troop_count
    slot.troop_hp_fp = troop_hp_for_count(
        match.config, slot.troop_type, troop_count)

    local committed, invariant_error = commit_side_mutation(
        match, side_id, backup)
    if not committed then
        return false, invariant_error
    end
    return true, {
        side = side_id,
        slot = slot_index,
        troop_count = troop_count,
        delta = delta,
    }
end

local function invariant_error(name, side_id)
    return false, "invariant_" .. name .. ":" .. side_id
end

local function valid_hero_attack(match, attack)
    if type(attack) ~= "table"
            or not is_integer(attack.attack_id)
            or attack.attack_id <= 0
            or attack.attack_id > match.attack_seq
            or not is_integer(attack.target_entity_id)
            or attack.target_entity_id <= 0
            or (attack.semantic ~= "attack"
                and attack.semantic ~= "attack_left")
            or not is_integer(attack.start_time_ms)
            or not is_integer(attack.hit_due_time_ms)
            or not is_integer(attack.finish_due_time_ms)
            or not is_integer(attack.next_ready_time_ms)
            or attack.start_time_ms < 0
            or attack.start_time_ms > attack.hit_due_time_ms
            or attack.hit_due_time_ms > attack.finish_due_time_ms
            or attack.next_ready_time_ms < attack.start_time_ms
            or type(attack.hit_resolved) ~= "boolean"
            or not is_integer(attack.projectile_id)
            or attack.projectile_id < 0
            or attack.projectile_id > match.projectile_seq
            or not is_integer(attack.speed_bp)
            or attack.speed_bp <= 0 then
        return false
    end
    return true
end

local function valid_projectile(match, projectile, previous_id)
    local pending_array = type(projectile) == "table"
        and is_array(projectile.pending_commands or {})
    if type(projectile) ~= "table"
            or not is_integer(projectile.projectile_id)
            or projectile.projectile_id <= previous_id
            or projectile.projectile_id > match.projectile_seq
            or not is_integer(projectile.attack_id)
            or projectile.attack_id <= 0
            or projectile.attack_id > match.attack_seq
            or (projectile.source_side ~= "own"
                and projectile.source_side ~= "enemy")
            or not is_integer(projectile.source_slot)
            or projectile.source_slot < 1
            or not is_integer(projectile.source_entity_id)
            or projectile.source_entity_id <= 0
            or (projectile.target_side ~= "own"
                and projectile.target_side ~= "enemy")
            or not is_integer(projectile.target_slot)
            or projectile.target_slot < 1
            or not is_integer(projectile.target_entity_id)
            or projectile.target_entity_id <= 0
            or not is_integer(projectile.launch_time_ms)
            or not is_integer(projectile.arrival_time_ms)
            or projectile.launch_time_ms < 0
            or projectile.arrival_time_ms < projectile.launch_time_ms
            or type(projectile.projectile_key) ~= "string"
            or not pending_array
            or type(projectile.resolving) ~= "boolean" then
        return false
    end
    return true
end

function Match_AssertInvariants(match)
    if type(match) ~= "table"
            or type(match.config) ~= "table"
            or type(match.sides) ~= "table" then
        return false, "invariant_match"
    end
    if not is_integer(match.global_elapsed_ms)
            or match.global_elapsed_ms < 0
            or not is_integer(match.round_elapsed_ms)
            or match.round_elapsed_ms < 0
            or not is_integer(match.last_batch_id)
            or match.last_batch_id < 0
            or not is_integer(match.effect_seq)
            or match.effect_seq < 0
            or not is_integer(match.attack_seq)
            or match.attack_seq < 0
            or not is_integer(match.projectile_seq)
            or match.projectile_seq < 0
            or not is_integer(match.pulse_seq)
            or match.pulse_seq < 0
            or type(match.projectiles) ~= "table" then
        return false, "invariant_clock"
    end
    local projectiles_are_array, projectile_count =
        is_array(match.projectiles)
    if not projectiles_are_array then
        return false, "invariant_projectiles_array"
    end
    local previous_projectile_id = 0
    for projectile_index = 1, projectile_count do
        local projectile = match.projectiles[projectile_index]
        if not valid_projectile(
                match, projectile, previous_projectile_id) then
            return false, "invariant_projectile:"
                .. tostring(projectile_index)
        end
        previous_projectile_id = projectile.projectile_id
    end
    if type(match.setup) ~= "table"
            or type(match.setup.own_unlocked_hero_ids) ~= "table"
            or type(match.setup.rosters) ~= "table"
            or type(match.setup.passive) ~= "table"
            or not is_integer(
                match.setup.replacements_used)
            or match.setup.replacements_used < 0
            or match.setup.replacements_used
                > match.config.rules
                    .max_roster_replacements
            or type(match.setup.locked_slots)
                ~= "table"
            or type(match.setup
                .locked_incoming_hero_ids)
                ~= "table"
            or type(match.setup
                .locked_outgoing_hero_ids)
                ~= "table"
            or not is_integer(
                match.setup
                    .enemy_replacements_used)
            or match.setup
                .enemy_replacements_used < 0
            or match.setup
                .enemy_replacements_used
                > match.config.rules
                    .max_roster_replacements
            or type(match.setup
                .enemy_locked_slots)
                ~= "table"
            or type(match.setup
                .enemy_locked_incoming_hero_ids)
                ~= "table"
            or type(match.setup
                .enemy_locked_outgoing_hero_ids)
                ~= "table" then
        return false, "invariant_setup"
    end
    if type(match.bot) ~= "table"
            or match.bot.side ~= "enemy"
            or not is_integer(
                match.bot.next_retreat_check_ms)
            or match.bot.next_retreat_check_ms < 0
            or not is_integer(
                match.bot.low_power_samples)
            or match.bot.low_power_samples < 0
            or not is_integer(match.bot.decision_seq)
            or match.bot.decision_seq < 0
            or type(match.bot.last_decision)
                ~= "string" then
        return false, "invariant_bot"
    end
    if type(match.pending_retreat) ~= "table" then
        return false, "invariant_pending_retreat"
    end
    if not is_integer(match.phase_started_global_ms)
            or match.phase_started_global_ms < 0
            or match.phase_started_global_ms
                > match.global_elapsed_ms then
        return false, "invariant_phase_clock"
    end
    local pending_side_order = { "own", "enemy" }
    for pending_index = 1, #pending_side_order do
        local pending_side =
            pending_side_order[pending_index]
        local request =
            match.pending_retreat[pending_side]
        if request ~= nil
                and (type(request) ~= "table"
                    or request.side ~= pending_side
                    or not is_integer(request.held_ms)
                    or request.held_ms
                        < match.config.rules
                            .retreat_hold_ms
                    or not is_integer(
                        request.requested_batch_id)
                    or request.requested_batch_id < 0
                    or request.requested_batch_id
                        > match.last_batch_id) then
            return false,
                "invariant_pending_retreat:"
                    .. pending_side
        end
    end
    if match.phase == "round_siege" then
        local siege = match.siege
        if type(siege) ~= "table"
                or (siege.attacker_side ~= "own"
                    and siege.attacker_side ~= "enemy")
                or (siege.defender_side ~= "own"
                    and siege.defender_side ~= "enemy")
                or siege.attacker_side
                    == siege.defender_side
                or not is_integer(siege.total_pool_fp)
                or siege.total_pool_fp < 0
                or not is_integer(siege.team_power_bp)
                or siege.team_power_bp < 0
                or type(siege.beat_amounts)
                    ~= "table"
                or #siege.beat_amounts
                    ~= match.config.rules
                        .siege_beat_count
                or not is_integer(siege.next_beat)
                or siege.next_beat < 1
                or siege.next_beat
                    > #siege.beat_amounts + 1
                or not is_integer(siege.elapsed_ms)
                or siege.elapsed_ms < 0
                or siege.elapsed_ms
                    >= match.config.rules
                        .siege_beat_interval_ms
                or not is_integer(
                    siege.camp_damage_applied_fp)
                or siege.camp_damage_applied_fp < 0
                or not is_integer(
                    siege.building_damage_applied_fp)
                or siege.building_damage_applied_fp
                    < 0 then
            return false, "invariant_siege"
        end
        local beat_total = 0
        for beat_index = 1,
                #siege.beat_amounts do
            local beat_amount =
                siege.beat_amounts[beat_index]
            if not is_integer(beat_amount)
                    or beat_amount < 0 then
                return false,
                    "invariant_siege_beats"
            end
            beat_total = beat_total + beat_amount
        end
        if beat_total ~= siege.total_pool_fp then
            return false, "invariant_siege_pool"
        end
    elseif match.siege ~= nil then
        return false, "invariant_siege_phase"
    end
    local unlocked_ok = validate_unlocked_heroes(
        match.config, match.setup.own_unlocked_hero_ids)
    if not unlocked_ok then
        return false, "invariant_setup_unlocked"
    end
    if match.sides.own == nil and match.sides.enemy == nil then
        if match.setup.roster_confirmed then
            return false, "invariant_setup_sides_missing"
        end
        if match.phase ~= "setup_roster"
                and match.phase ~= "match_end" then
            return false, "invariant_setup_phase"
        end
        return true, nil
    end
    if match.sides.own == nil or match.sides.enemy == nil then
        return false, "invariant_sides_partial"
    end

    local side_order = { "own", "enemy" }
    for side_index = 1, #side_order do
        local side_id = side_order[side_index]
        local side = match.sides[side_id]
        if type(side) ~= "table" then
            return invariant_error("side_missing", side_id)
        end
        if #side.heroes ~= match.config.rules.roster_size then
            return invariant_error("roster_size", side_id)
        end
        if not is_integer(side.formation_id)
                or side.formation_id < 0
                or (side.formation_id > 0
                    and match.config.formation_by_id[
                        side.formation_id] == nil) then
            return invariant_error("formation", side_id)
        end
        if not is_integer(side.initial_troops)
                or not is_integer(side.reserve_troops)
                or not is_integer(side.permanent_troop_loss)
                or side.reserve_troops < 0
                or side.permanent_troop_loss < 0 then
            return invariant_error("troop_account_type", side_id)
        end

        local troop_total = side.reserve_troops
            + side.permanent_troop_loss
        local active_heroes = {}
        local occupied_positions = {}
        for slot_index = 1, match.config.rules.active_slot_count do
            local slot = side.slots[slot_index]
            if type(slot) ~= "table" or slot.index ~= slot_index then
                return invariant_error("slot_shape", side_id)
            end
            local expected_entity_id =
                (side_id == "own" and 1000 or 2000)
                    + slot_index
            if slot.entity_id ~= expected_entity_id
                    or not is_integer(slot.row)
                    or not is_integer(slot.col)
                    or not is_integer(slot.move_progress_fp)
                    or slot.move_progress_fp < 0
                    or not is_integer(slot.target_entity_id)
                    or slot.target_entity_id < 0
                    or not is_integer(slot.blocked_ms)
                    or slot.blocked_ms < 0
                    or not is_integer(
                        slot.target_refresh_elapsed_ms)
                    or slot.target_refresh_elapsed_ms < 0
                    or type(slot.path) ~= "table"
                    or type(slot.reservation) ~= "table"
                    or type(slot.effects) ~= "table"
                    or type(slot.passive_counters) ~= "table"
                    or not is_integer(
                        slot.hero_next_ready_time_ms)
                    or slot.hero_next_ready_time_ms < 0
                    or not is_integer(
                        slot.troop_target_entity_id)
                    or slot.troop_target_entity_id < 0
                    or not is_integer(slot.troop_pulse_id)
                    or slot.troop_pulse_id < 0
                    or slot.troop_pulse_id > match.pulse_seq
                    or not is_integer(slot.troop_due_time_ms)
                    or slot.troop_due_time_ms < 0
                    or type(slot.troop_visual_announced)
                        ~= "boolean"
                    or type(slot.facing_semantic) ~= "string"
                    or (slot.last_horizontal_facing ~= "left"
                        and slot.last_horizontal_facing ~= "right")
                    or not is_integer(slot.skill_elapsed_ms)
                    or slot.skill_elapsed_ms < 0
                    or not is_integer(slot.skill_cast_count)
                    or slot.skill_cast_count < 0
                    or not is_integer(slot.normal_attack_count)
                    or slot.normal_attack_count < 0
                    or not is_integer(slot.opening_troops)
                    or slot.opening_troops < 0
                    or slot.opening_troops
                        > match.config.rules.slot_troop_cap
                    or type(slot.first_contact_triggered)
                        ~= "boolean"
                    or type(slot.troops_zero_triggered)
                        ~= "boolean"
                    or type(slot.hero_low_hp_triggered)
                        ~= "boolean" then
                return invariant_error("slot_navigation", side_id)
            end
            if not is_integer(slot.troop_count)
                    or slot.troop_count < 0
                    or slot.troop_count
                        > match.config.rules.slot_troop_cap then
                return invariant_error("slot_troops", side_id)
            end
            if not is_integer(slot.troop_hp_fp)
                    or not is_integer(slot.squad_shield_fp)
                    or not is_integer(slot.hero_shield_fp)
                    or slot.troop_hp_fp < 0
                    or slot.squad_shield_fp < 0
                    or slot.hero_shield_fp < 0 then
                return invariant_error("slot_health", side_id)
            end
            troop_total = troop_total + slot.troop_count

            if slot.hero_id == 0 then
                if slot.troop_type ~= 0
                        or slot.troop_count ~= 0
                        or slot.troop_hp_fp ~= 0
                        or slot.squad_shield_fp ~= 0
                        or slot.hero_shield_fp ~= 0
                        or slot.hero_attack ~= nil
                        or slot.hero_next_ready_time_ms ~= 0
                        or slot.troop_target_entity_id ~= 0
                        or slot.troop_pulse_id ~= 0
                        or slot.troop_due_time_ms ~= 0
                        or slot.troop_visual_announced then
                    return invariant_error("empty_slot", side_id)
                end
                if slot.row ~= 0 or slot.col ~= 0 then
                    return invariant_error(
                        "empty_slot_position", side_id)
                end
            else
                local hero = side.hero_by_id[slot.hero_id]
                if hero == nil then
                    return invariant_error("slot_hero_missing", side_id)
                end
                if active_heroes[slot.hero_id] then
                    return invariant_error("hero_duplicate", side_id)
                end
                active_heroes[slot.hero_id] = true
                if not hero.alive or hero.hp_fp <= 0 then
                    return invariant_error("dead_hero_active", side_id)
                end
                if hero.active_slot ~= slot_index then
                    return invariant_error("hero_slot_link", side_id)
                end
                if slot.troop_type ~= hero.troop_type then
                    return invariant_error("troop_type", side_id)
                end
                if slot.hero_attack ~= nil
                        and not valid_hero_attack(
                            match, slot.hero_attack) then
                    return invariant_error("hero_attack", side_id)
                end
                if slot.troop_target_entity_id == 0 then
                    if slot.troop_pulse_id ~= 0
                            or slot.troop_due_time_ms ~= 0
                            or slot.troop_visual_announced then
                        return invariant_error(
                            "troop_pulse_reset", side_id)
                    end
                elseif slot.troop_pulse_id <= 0
                        or slot.troop_due_time_ms <= 0 then
                    return invariant_error(
                        "troop_pulse", side_id)
                end
                if slot.row < 1
                        or slot.row > match.config.grid.rows
                        or slot.col < 1
                        or slot.col > match.config.grid.cols then
                    return invariant_error(
                        "slot_position", side_id)
                end
                local position_key =
                    tostring(slot.row) .. ":" .. tostring(slot.col)
                if occupied_positions[position_key] then
                    return invariant_error(
                        "slot_position_duplicate", side_id)
                end
                occupied_positions[position_key] = true
            end
        end
        if troop_total ~= side.initial_troops then
            return invariant_error("troop_total", side_id)
        end

        for hero_index = 1, #side.heroes do
            local hero = side.heroes[hero_index]
            if side.hero_by_id[hero.hero_id] ~= hero then
                return invariant_error("hero_index", side_id)
            end
            if not is_integer(hero.hp_fp)
                    or not is_integer(hero.max_hp_fp)
                    or hero.hp_fp < 0
                    or hero.hp_fp > hero.max_hp_fp then
                return invariant_error("hero_health", side_id)
            end
            if hero.alive ~= (hero.hp_fp > 0) then
                return invariant_error("hero_alive", side_id)
            end
            if not is_integer(hero.active_slot)
                    or hero.active_slot < 0
                    or hero.active_slot
                        > match.config.rules.active_slot_count then
                return invariant_error("hero_active_slot", side_id)
            end
            if hero.active_slot == 0 then
                if active_heroes[hero.hero_id] then
                    return invariant_error("hero_slot_link", side_id)
                end
            elseif not active_heroes[hero.hero_id] then
                return invariant_error("hero_slot_link", side_id)
            end
        end

        local forts = side.fortifications
        local camp = forts and forts.camp or nil
        local cells = forts and forts.camp_cells or nil
        local barricades =
            forts and forts.barricades or nil
        local towers =
            forts and forts.towers or nil
        local ordered =
            forts and forts.ordered or nil
        local building_by_id =
            forts and forts.building_by_id or nil
        if camp == nil or cells == nil
                or cells[2] ~= camp
                or cells[3] ~= camp
                or cells[4] ~= camp
                or type(barricades) ~= "table"
                or type(towers) ~= "table"
                or type(ordered) ~= "table"
                or #ordered ~= 6
                or type(building_by_id) ~= "table" then
            return invariant_error("camp_shared", side_id)
        end
        if barricades[2] == nil
                or barricades[3] == nil
                or barricades[4] == nil
                or towers.left == nil
                or towers.right == nil then
            return invariant_error(
                "fortification_shape", side_id)
        end
        local seen_buildings = {}
        for building_index = 1, #ordered do
            local building =
                ordered[building_index]
            if type(building) ~= "table"
                    or not is_integer(
                        building.building_id)
                    or seen_buildings[
                        building.building_id]
                    or building_by_id[
                        building.building_id]
                        ~= building
                    or not is_integer(
                        building.hp_fp)
                    or not is_integer(
                        building.max_hp_fp)
                    or building.hp_fp < 0
                    or building.hp_fp
                        > building.max_hp_fp
                    or not is_integer(building.row)
                    or not is_integer(building.col)
                    or building.row < 1
                    or building.row
                        > match.config.grid.rows
                    or building.col < 1
                    or building.col
                        > match.config.grid.cols
                    or type(building.cols)
                        ~= "table"
                    or not is_integer(
                        building.target_entity_id)
                    or building.target_entity_id < 0
                    or not is_integer(
                        building.attack_elapsed_ms)
                    or building.attack_elapsed_ms < 0
                    or type(building.has_fired)
                        ~= "boolean" then
                return invariant_error(
                    "fortification_health",
                    side_id)
            end
            seen_buildings[
                building.building_id] = true
        end
    end
    return true, nil
end

local SNAPSHOT_SKIP_KEYS = {
    config = true,
    events = true,
    hero_by_id = true,
    camp_cells = true,
    building_by_id = true,
    pending_commands = true,
}

local function snapshot_copy(value, seen)
    local value_type = type(value)
    if value_type == "function" or value_type == "userdata"
            or value_type == "thread" then
        return nil
    end
    if value_type ~= "table" then
        return value
    end
    local copies = seen or {}
    if copies[value] ~= nil then
        return copies[value]
    end
    local result = {}
    copies[value] = result
    for key, item in pairs(value) do
        if not SNAPSHOT_SKIP_KEYS[key] then
            local copied = snapshot_copy(item, copies)
            if copied ~= nil then
                result[key] = copied
            end
        end
    end
    return result
end

local function snapshot_presentation(config)
    return {
        rules = {
            fixed_point_scale =
                config.rules.fixed_point_scale,
            initial_total_troops =
                config.rules.initial_total_troops,
            slot_troop_cap =
                config.rules.slot_troop_cap,
            troop_adjust_step =
                config.rules.troop_adjust_step,
            max_rounds =
                config.rules.max_rounds,
            round_prep_ms =
                config.rules.round_prep_ms,
            round_resolve_ms =
                config.rules.round_resolve_ms,
            round_watchdog_ms =
                config.rules.round_watchdog_ms,
            global_watchdog_ms =
                config.rules.global_watchdog_ms,
            retreat_hold_ms =
                config.rules.retreat_hold_ms,
            retreat_troop_loss_bp =
                config.rules.retreat_troop_loss_bp,
            retreat_zero_troop_hero_loss_bp =
                config.rules
                    .retreat_zero_troop_hero_loss_bp,
            siege_beat_count =
                config.rules.siege_beat_count,
            siege_beat_interval_ms =
                config.rules.siege_beat_interval_ms,
            siege_camp_damage_cap =
                config.rules.siege_camp_damage_cap,
            tower_damage =
                config.rules.tower_damage,
            tower_windup_ms =
                config.rules.tower_windup_ms,
            tower_interval_ms =
                config.rules.tower_interval_ms,
            tower_zone_rows =
                config.rules.tower_zone_rows,
        },
        formations =
            snapshot_copy(config.formations),
        troops =
            snapshot_copy(config.troops),
        passives =
            snapshot_copy(config.passives),
        innate_skills =
            snapshot_copy(config.innate_skills),
    }
end

function Match_GetSnapshot(match, viewer_side)
    if type(match) ~= "table" then
        return nil, "match_invalid"
    end
    if viewer_side ~= nil
            and viewer_side ~= "own"
            and viewer_side ~= "enemy" then
        return nil, "viewer_side_invalid"
    end
    local snapshot = snapshot_copy(match)
    snapshot.presentation =
        snapshot_presentation(match.config)
    if type(match.sides) == "table" then
        local summary_sides = { "own", "enemy" }
        for side_index = 1, #summary_sides do
            local side_id =
                summary_sides[side_index]
            local source_side =
                match.sides[side_id]
            local snapshot_side =
                snapshot.sides[side_id]
            if type(source_side) == "table"
                    and type(snapshot_side)
                        == "table" then
                snapshot_side.alive_hero_count =
                    Match_CountAliveHeroes(
                        source_side)
                snapshot_side.remaining_troops =
                    Match_RemainingTroops(
                        source_side)
            end
        end
    end
    if viewer_side == nil
            or match.phase ~= "round_prep" then
        return snapshot, nil
    end

    local hidden_side =
        viewer_side == "own" and "enemy" or "own"
    local source_side = match.sides[hidden_side]
    local hidden = snapshot.sides[hidden_side]
    hidden.hidden = true
    hidden.alive_hero_count =
        Match_CountAliveHeroes(source_side)
    hidden.remaining_troops =
        Match_RemainingTroops(source_side)
    hidden.formation_id = 0
    hidden.heroes = {}
    for slot_index = 1, #hidden.slots do
        local slot = hidden.slots[slot_index]
        slot.hero_id = 0
        slot.troop_type = 0
        slot.troop_count = 0
        slot.troop_hp_fp = 0
        slot.squad_shield_fp = 0
        slot.hero_shield_fp = 0
        slot.row = 0
        slot.col = 0
        slot.path = {}
        slot.target_entity_id = 0
        slot.reservation = {}
    end
    if snapshot.setup ~= nil then
        if snapshot.setup.rosters ~= nil then
            snapshot.setup.rosters[hidden_side] = {}
        end
        if snapshot.setup.passive ~= nil
                and snapshot.setup.passive[
                    hidden_side] ~= nil then
            snapshot.setup.passive[
                hidden_side] = {
                hidden = true,
                system_ids = {},
                favorite_ids = {},
                candidate_ids = {},
                assignments = {},
                used_fallback = false,
            }
        end
    end
    snapshot.viewer_side = viewer_side
    snapshot.hidden_side = hidden_side
    return snapshot, nil
end
