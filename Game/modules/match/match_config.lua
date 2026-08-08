Match_ConfigState = Match_ConfigState or { cached = nil }

local REQUIRED_RULES = {
    "fixed_point_scale", "logic_tick_ms", "grid_id", "roster_size",
    "hero_pool_size", "active_slot_count", "initial_total_troops",
    "slot_troop_cap", "troop_adjust_step", "max_rounds",
    "roster_setup_ms", "max_roster_replacements", "passive_setup_ms",
    "passive_draw_count", "passive_favorite_slots",
    "passive_fallback_attempts", "passive_base_score",
    "passive_primary_tag_score", "passive_secondary_tag_score",
    "passive_synergy_score", "passive_anti_tag_score",
    "round_prep_ms", "round_resolve_ms",
    "normal_troop_share_bp", "normal_hero_share_bp",
    "direct_hero_cap_bp", "hero_death_troop_loss_bp",
    "effective_power_troop_bp", "effective_power_hero_bp",
    "troop_counter_bonus_bp", "same_troop_two_bonus_bp",
    "same_troop_three_bonus_bp", "target_refresh_ms",
    "reservation_distance", "blocked_repath_ms", "blocked_side_step_cols",
    "locked_target_score", "same_col_score", "adjacent_col_score",
    "far_col_score", "path_cell_score", "formation_assist_score",
    "shield_intercept_score", "spear_cavalry_score",
    "cavalry_exposed_score", "shield_intercept_max_detour",
    "cavalry_exposed_max_detour", "changshe_slot2_side_step_ms",
    "changshe_slot3_side_step_ms",
    "overtime_start_ms", "overtime_output_step_bp_per_sec",
    "overtime_output_cap_bp", "overtime_support_drop_step_bp_per_sec",
    "overtime_support_drop_cap_bp", "round_watchdog_ms",
    "global_watchdog_ms", "retreat_hold_ms", "retreat_visual_speed_milli",
    "retreat_troop_loss_bp",
    "retreat_zero_troop_hero_loss_bp", "bot_retreat_check_ms",
    "bot_retreat_after_ms", "bot_retreat_threshold_bp",
    "bot_retreat_samples", "bot_lethal_guard_ms", "tower_damage",
    "tower_windup_ms", "tower_interval_ms", "tower_zone_rows",
    "siege_base_bp", "siege_power_bp", "siege_beat_count",
    "siege_beat_interval_ms", "siege_camp_damage_cap",
    "hero_full_loss_score_fp",
    "soldier_loss_score_fp",
    "anim_attack_duration_fallback_ms",
    "anim_attack_hit_fallback_bp",
    "hero_projectile_speed_milli",
    "squad_visual_units_per_model",
    "squad_visual_max_models",
    "troop_visual_max_lead_ms",
}

local function config_bridge()
    return CS and CS.HeroDefense and CS.HeroDefense.Config
        and CS.HeroDefense.Config.ConfigBridge or nil
end

local function config_rows(table_name)
    local bridge = config_bridge()
    if bridge == nil then
        return nil, "config_bridge_missing"
    end
    local rows = Row_ListToArray(bridge.GetTableList(table_name))
    if rows == nil or #rows == 0 then
        return nil, "config_table_missing:" .. table_name
    end
    return rows, nil
end

local function parse_rule(row)
    local key = Row_GetString(row, "key", "")
    local value_type = Row_GetString(row, "value_type", "")
    local raw = Row_GetString(row, "value", "")
    if key == "" then
        return nil, "rule_key_empty"
    end
    if value_type ~= "int" then
        return nil, "rule_type_unsupported:" .. key
    end
    local value = tonumber(raw)
    if value == nil or value ~= math.floor(value) then
        return nil, "rule_value_invalid:" .. key
    end
    return { key = key, value = value }, nil
end

local function same_ints(actual, expected)
    if #actual ~= #expected then
        return false
    end
    for i = 1, #expected do
        if actual[i] ~= expected[i] then
            return false
        end
    end
    return true
end

local function split_pipe(value)
    local result = {}
    local seen = {}
    for item in string.gmatch(value or "", "[^|]+") do
        if item ~= "" and not seen[item] then
            result[#result + 1] = item
            seen[item] = true
        end
    end
    return result
end

local function list_has(values, expected)
    for i = 1, #values do
        if values[i] == expected then
            return true
        end
    end
    return false
end

local function parse_skill_effect(row, prefix)
    return {
        type = Row_GetString(row, prefix .. "_type", "none"),
        target = Row_GetString(row, prefix .. "_target", "none"),
        value = Row_GetInt(row, prefix .. "_value", 0),
        value_bp = Row_GetInt(row, prefix .. "_value_bp", 0),
        cap = Row_GetInt(row, prefix .. "_cap", 0),
        duration_ms = Row_GetInt(row, prefix .. "_duration_ms", 0),
        tick_count = Row_GetInt(row, prefix .. "_tick_count", 0),
        interval_ms = Row_GetInt(row, prefix .. "_interval_ms", 0),
        radius = Row_GetInt(row, prefix .. "_radius", 0),
        condition = Row_GetString(row, prefix .. "_condition", "none"),
        condition_value = Row_GetInt(row, prefix .. "_condition_value", 0),
    }
end

local function parse_passive_effect(row, prefix)
    return {
        trigger = Row_GetString(row, prefix .. "_trigger", "none"),
        type = Row_GetString(row, prefix .. "_type", "none"),
        value = Row_GetInt(row, prefix .. "_value", 0),
        value_bp = Row_GetInt(row, prefix .. "_value_bp", 0),
        duration_ms = Row_GetInt(row, prefix .. "_duration_ms", 0),
        limit = Row_GetInt(row, prefix .. "_limit", 0),
        condition = Row_GetString(row, prefix .. "_condition", "none"),
        condition_value =
            Row_GetString(row, prefix .. "_condition_value", ""),
    }
end

local function formation_positions(formation, side)
    local result = {}
    local key = side == "own" and "own_slots" or "enemy_slots"
    for i = 1, #formation[key] do
        result[i] = formation[key][i]
    end
    return result
end

local function validate_unique_positions(positions, row_a, row_b)
    local seen = {}
    for i = 1, #positions do
        local pos = positions[i]
        if pos.row ~= row_a and pos.row ~= row_b then
            return false
        end
        if pos.col < 2 or pos.col > 4 then
            return false
        end
        local key = tostring(pos.row) .. ":" .. tostring(pos.col)
        if seen[key] then
            return false
        end
        seen[key] = true
    end
    return #positions == 3
end

local function validate_tick_multiple(value, tick_ms)
    return value == 0 or (value > 0 and value % tick_ms == 0)
end

local function is_positive_integer(value)
    return type(value) == "number"
        and value == math.floor(value)
        and value > 0
end

local function is_integer(value)
    return type(value) == "number"
        and value == math.floor(value)
end

local function attack_timing_value(
        base_key, state_name, rules)
    local duration_ms =
        rules.anim_attack_duration_fallback_ms
    local hit_ratio_bp =
        rules.anim_attack_hit_fallback_bp
    if Battle_GetAnimStateDurationMs ~= nil then
        local ok, candidate = pcall(
            Battle_GetAnimStateDurationMs,
            base_key,
            state_name,
            duration_ms)
        if ok and is_positive_integer(candidate) then
            duration_ms = candidate
        end
    end
    if Battle_GetAnimEventRatioBp ~= nil then
        local ok, candidate = pcall(
            Battle_GetAnimEventRatioBp,
            base_key,
            state_name,
            "hit",
            hit_ratio_bp)
        if ok and is_positive_integer(candidate)
                and candidate < 10000 then
            hit_ratio_bp = candidate
        end
    end
    return {
        duration_ms = duration_ms,
        hit_ratio_bp = hit_ratio_bp,
    }
end

local function valid_attack_timing(timing)
    return type(timing) == "table"
        and is_positive_integer(timing.duration_ms)
        and is_positive_integer(timing.hit_ratio_bp)
        and timing.hit_ratio_bp < 10000
end

function Match_ConfigReset()
    Match_ConfigState.cached = nil
end

function Match_ConfigValidate(config)
    if #config.rule_order ~= #REQUIRED_RULES then
        return false, "config_row_count:match_rule"
    end
    if #config.heroes ~= 15
            or config.rules.hero_pool_size ~= 15
            or config.rules.roster_size ~= 6 then
        return false, "config_row_count:hero_combat"
    end
    if #config.innate_skills ~= 15 then
        return false, "config_row_count:hero_innate_skill"
    end
    if #config.passives ~= 16 then
        return false, "config_row_count:prematch_passive"
    end
    if #config.formations ~= 3 then
        return false, "config_row_count:formation"
    end
    if config.bot_policy == nil or #config.bot_policies ~= 1 then
        return false, "config_row_count:bot_policy"
    end
    if #config.troops ~= 4 then
        return false, "config_row_count:troop"
    end
    if #config.fortifications ~= 4 then
        return false, "config_row_count:fortification"
    end
    for i = 1, #REQUIRED_RULES do
        local key = REQUIRED_RULES[i]
        if config.rules[key] == nil then
            return false, "config_rule_missing:" .. key
        end
    end
    if not is_positive_integer(
            config.rules.anim_attack_duration_fallback_ms)
            or not is_positive_integer(
                config.rules.anim_attack_hit_fallback_bp)
            or config.rules.anim_attack_hit_fallback_bp >= 10000
            or not is_positive_integer(
                config.rules.hero_projectile_speed_milli)
            or not is_positive_integer(
                config.rules.retreat_visual_speed_milli)
            or not is_positive_integer(
                config.rules.squad_visual_units_per_model)
            or not is_positive_integer(
                config.rules.squad_visual_max_models)
            or not is_positive_integer(
                config.rules.troop_visual_max_lead_ms)
            or config.rules.squad_visual_units_per_model
                * config.rules.squad_visual_max_models
                ~= config.rules.slot_troop_cap then
        return false, "config_rule_squad_visual"
    end
    if config.rules.normal_troop_share_bp
            + config.rules.normal_hero_share_bp ~= 10000 then
        return false, "config_rule_sum:normal_damage"
    end
    if config.rules.effective_power_troop_bp
            + config.rules.effective_power_hero_bp ~= 10000 then
        return false, "config_rule_sum:effective_power"
    end
    if config.rules.overtime_start_ms >= config.rules.round_watchdog_ms
            or config.rules.round_watchdog_ms >= config.rules.global_watchdog_ms then
        return false, "config_rule_time_order"
    end
    local tick_ms = config.rules.logic_tick_ms
    if tick_ms <= 0 then
        return false, "config_rule_tick"
    end
    for i = 1, #config.rule_order do
        local key = config.rule_order[i]
        local value = config.rules[key]
        if string.sub(key, -3) == "_ms"
                and not validate_tick_multiple(value, tick_ms) then
            return false, "config_rule_tick_multiple:" .. key
        end
    end
    if config.grid.id ~= config.rules.grid_id
            or config.grid.rows ~= 14 or config.grid.cols ~= 5 then
        return false, "config_grid_shape"
    end
    if config.mode == nil or config.mode.id ~= 1
            or config.level == nil or config.level.id ~= 1
            or config.level.gameplay_mode_id ~= 1
            or config.level.grid_id ~= config.grid.id then
        return false, "config_single_route"
    end
    for i = 1, #config.heroes do
        local hero = config.heroes[i]
        local timing = config.attack_timing_by_npc[hero.npc_id]
        if hero.id ~= i then
            return false, "config_hero_id_order:" .. tostring(hero.id)
        end
        if config.troop_by_type[hero.troop_type] == nil then
            return false, "config_hero_troop_missing:" .. tostring(hero.id)
        end
        local skill = config.skill_by_id[hero.innate_skill_id]
        if skill == nil or skill.hero_id ~= hero.id then
            return false, "config_hero_skill_missing:" .. tostring(hero.id)
        end
        if config.npc_by_id[hero.npc_id] == nil
                or type(timing) ~= "table"
                or not valid_attack_timing(timing.attack)
                or not valid_attack_timing(timing.attack_left) then
            return false, "config_hero_npc_missing:" .. tostring(hero.id)
        end
        if hero.faction ~= "shu" and hero.faction ~= "wei"
                and hero.faction ~= "wu" then
            return false, "config_hero_faction:" .. tostring(hero.id)
        end
    end
    for i = 1, #config.troops do
        local troop = config.troops[i]
        local timing = config.attack_timing_by_npc[troop.npc_id]
        if troop.id ~= i
                or config.npc_by_id[troop.npc_id] == nil
                or type(timing) ~= "table"
                or not valid_attack_timing(timing.attack)
                or not valid_attack_timing(timing.attack_left) then
            return false, "config_troop_npc_missing:" .. tostring(troop.id)
        end
        if troop.counter_bonus_bp ~= config.rules.troop_counter_bonus_bp then
            return false, "config_troop_counter_mismatch:" .. tostring(troop.id)
        end
    end
    for i = 1, #config.innate_skills do
        local skill = config.innate_skills[i]
        if skill.id ~= 1000 + i or skill.hero_id ~= i then
            return false, "config_innate_id_order:" .. tostring(skill.id)
        end
        if skill.effect1.type == "none"
                or not validate_tick_multiple(skill.first_cast_ms, tick_ms)
                or not validate_tick_multiple(skill.cooldown_ms, tick_ms) then
            return false, "config_innate_timing:" .. tostring(skill.id)
        end
        local effects = { skill.effect1, skill.effect2 }
        for effect_index = 1, #effects do
            local effect = effects[effect_index]
            if not validate_tick_multiple(effect.duration_ms, tick_ms)
                    or not validate_tick_multiple(effect.interval_ms, tick_ms) then
                return false, "config_innate_effect_timing:"
                    .. tostring(skill.id) .. ":" .. tostring(effect_index)
            end
        end
    end
    local fallback_count = 0
    local fallback_offense = 0
    local fallback_defense = 0
    local fallback_utility = 0
    for i = 1, #config.passives do
        local passive = config.passives[i]
        if passive.id ~= 100 + i then
            return false, "config_passive_id_order:" .. tostring(passive.id)
        end
        if passive.effect1.type == "none" then
            return false, "config_passive_effect_missing:" .. tostring(passive.id)
        end
        local effects = { passive.effect1, passive.effect2 }
        for effect_index = 1, #effects do
            local effect = effects[effect_index]
            if not validate_tick_multiple(effect.duration_ms, tick_ms) then
                return false, "config_passive_effect_timing:"
                    .. tostring(passive.id) .. ":" .. tostring(effect_index)
            end
            if effect.type == "cooldown_delta_ms"
                    and math.abs(effect.value) % tick_ms ~= 0 then
                return false, "config_passive_cooldown_tick:"
                    .. tostring(passive.id)
            end
        end
        if passive.fallback then
            fallback_count = fallback_count + 1
            if not passive.universal then
                return false, "config_passive_fallback_not_universal:"
                    .. tostring(passive.id)
            end
            if list_has(passive.categories, "offense") then
                fallback_offense = fallback_offense + 1
            end
            if list_has(passive.categories, "defense") then
                fallback_defense = fallback_defense + 1
            end
            if list_has(passive.categories, "utility") then
                fallback_utility = fallback_utility + 1
            end
        end
    end
    if fallback_count ~= config.rules.passive_draw_count
            or fallback_offense < 2 or fallback_offense > 4
            or fallback_defense < 2 or fallback_defense > 4
            or fallback_utility < 1 then
        return false, "config_passive_fallback_pool"
    end
    for i = 1, #config.formations do
        local formation = config.formations[i]
        if formation.id ~= i
                or not validate_unique_positions(
                    formation_positions(formation, "own"), 11, 12)
                or not validate_unique_positions(
                    formation_positions(formation, "enemy"), 3, 4) then
            return false, "config_formation_positions:" .. tostring(formation.id)
        end
    end
    if config.bot_policy.max_replacements
            ~= config.rules.max_roster_replacements
            or config.bot_policy.retreat_check_ms
                ~= config.rules.bot_retreat_check_ms
            or config.bot_policy.retreat_after_ms
                ~= config.rules.bot_retreat_after_ms
            or config.bot_policy.retreat_threshold_bp
                ~= config.rules.bot_retreat_threshold_bp
            or config.bot_policy.retreat_required_samples
                ~= config.rules.bot_retreat_samples
            or config.bot_policy.lethal_guard_ms
                ~= config.rules.bot_lethal_guard_ms then
        return false, "config_bot_policy_rule_mismatch"
    end
    local bot_weight_sum = config.bot_policy.hp_score_weight
        + config.bot_policy.output_score_weight
        + config.bot_policy.role_score_weight
        + config.bot_policy.troop_score_weight
        + config.bot_policy.passive_score_weight
        + config.bot_policy.same_troop_score_weight
    if bot_weight_sum ~= 100
            or config.formation_by_id[
                config.bot_policy.default_formation_id] == nil then
        return false, "config_bot_policy_weights"
    end
    local camp = config.fort_by_kind.camp
    if camp == nil or camp.max_hp ~= 1000 or camp.enemy_row ~= 1
            or camp.own_row ~= 14 or camp.instance_count ~= 1
            or not camp.shared_hp
            or not same_ints(camp.cols, { 2, 3, 4 }) then
        return false, "config_camp_footprint"
    end
    local barricade = config.fort_by_kind.barricade
    if barricade == nil or barricade.enemy_row ~= 2
            or barricade.own_row ~= 13 or barricade.instance_count ~= 3
            or barricade.shared_hp
            or not barricade.blocks_column
            or not same_ints(barricade.cols, { 2, 3, 4 }) then
        return false, "config_barricade_footprint"
    end
    local left = config.fort_by_kind.tower_left
    local right = config.fort_by_kind.tower_right
    if left == nil or right == nil
            or not same_ints(left.cols, { 1 })
            or not same_ints(right.cols, { 5 }) then
        return false, "config_tower_footprint"
    end
    for i = 1, #config.fortifications do
        if config.npc_by_id[
                config.fortifications[i].npc_id] == nil then
            return false, "config_fortification_npc_missing:"
                .. tostring(config.fortifications[i].id)
        end
    end
    if #config.squad_visual ~= 15 then
        return false, "config_row_count:squad_visual"
    end
    for visual_count = 1,
            config.rules.squad_visual_max_models do
        local rows = config.squad_visual_by_count[visual_count]
        if type(rows) ~= "table"
                or #rows ~= visual_count then
            return false, "config_squad_visual_count:"
                .. tostring(visual_count)
        end
        for slot_index = 1, visual_count do
            local item = rows[slot_index]
            if type(item) ~= "table"
                    or item.visual_count ~= visual_count
                    or item.slot_index ~= slot_index
                    or not is_integer(item.forward_offset_milli)
                    or not is_integer(item.lateral_offset_milli)
                    or not is_integer(item.sorting_bias)
                    or item.forward_offset_milli >= 0 then
                return false, "config_squad_visual_slot:"
                    .. tostring(visual_count)
                    .. ":" .. tostring(slot_index)
            end
        end
    end
    return true, nil
end

function Match_ConfigLoad()
    if Match_ConfigState.cached ~= nil then
        return Match_ConfigState.cached, nil
    end

    local config = {
        rules = {},
        rule_order = {},
        heroes = {},
        hero_by_id = {},
        innate_skills = {},
        skill_by_id = {},
        passives = {},
        passive_by_id = {},
        formations = {},
        formation_by_id = {},
        bot_policies = {},
        bot_policy = nil,
        troops = {},
        troop_by_type = {},
        fortifications = {},
        fort_by_kind = {},
        npc_ids = {},
        npc_by_id = {},
        attack_timing_by_npc = {},
        squad_visual = {},
        squad_visual_by_count = {},
        mode = nil,
        level = nil,
        grid = nil,
    }

    local rule_rows, err = config_rows("match_rule")
    if rule_rows == nil then
        return nil, err
    end
    for i = 1, #rule_rows do
        local parsed, parse_err = parse_rule(rule_rows[i])
        if parsed == nil then
            return nil, parse_err
        end
        if config.rules[parsed.key] ~= nil then
            return nil, "config_duplicate_id:match_rule:" .. parsed.key
        end
        config.rules[parsed.key] = parsed.value
        config.rule_order[i] = parsed.key
    end

    local hero_rows
    hero_rows, err = config_rows("hero_combat")
    if hero_rows == nil then
        return nil, err
    end
    for i = 1, #hero_rows do
        local row = hero_rows[i]
        local item = {
            id = Row_GetInt(row, "id", 0),
            npc_id = Row_GetInt(row, "npc_id", 0),
            name = Row_GetString(row, "name", ""),
            faction = Row_GetString(row, "faction", ""),
            troop_type = Row_GetInt(row, "troop_type", 0),
            role = Row_GetString(row, "role", ""),
            tags = split_pipe(Row_GetString(row, "tags", "")),
            max_hp = Row_GetInt(row, "max_hp", 0),
            hero_dps = Row_GetInt(row, "hero_dps", 0),
            attack_interval_ms = Row_GetInt(row, "attack_interval_ms", 0),
            attack_range = Row_GetInt(row, "attack_range", 0),
            innate_skill_id = Row_GetInt(row, "innate_skill_id", 0),
        }
        if config.hero_by_id[item.id] ~= nil then
            return nil, "config_duplicate_id:hero_combat:" .. tostring(item.id)
        end
        config.heroes[i] = item
        config.hero_by_id[item.id] = item
    end

    local skill_rows
    skill_rows, err = config_rows("hero_innate_skill")
    if skill_rows == nil then
        return nil, err
    end
    for i = 1, #skill_rows do
        local row = skill_rows[i]
        local item = {
            id = Row_GetInt(row, "id", 0),
            hero_id = Row_GetInt(row, "hero_id", 0),
            name = Row_GetString(row, "name", ""),
            tags = split_pipe(Row_GetString(row, "tags", "")),
            first_cast_ms = Row_GetInt(row, "first_cast_ms", 0),
            cooldown_ms = Row_GetInt(row, "cooldown_ms", 0),
            ready_target = Row_GetString(row, "ready_target", ""),
            effect1 = parse_skill_effect(row, "effect1"),
            effect2 = parse_skill_effect(row, "effect2"),
            vfx_key = Row_GetString(row, "vfx_key", ""),
        }
        if config.skill_by_id[item.id] ~= nil then
            return nil, "config_duplicate_id:hero_innate_skill:"
                .. tostring(item.id)
        end
        config.innate_skills[i] = item
        config.skill_by_id[item.id] = item
    end

    local passive_rows
    passive_rows, err = config_rows("prematch_passive")
    if passive_rows == nil then
        return nil, err
    end
    for i = 1, #passive_rows do
        local row = passive_rows[i]
        local item = {
            id = Row_GetInt(row, "id", 0),
            name = Row_GetString(row, "name", ""),
            description = Row_GetString(row, "description", ""),
            eligibility_type =
                Row_GetString(row, "eligibility_type", "any"),
            eligibility_value =
                Row_GetString(row, "eligibility_value", ""),
            universal = Row_GetBool(row, "universal", false),
            hard_qualification =
                Row_GetBool(row, "hard_qualification", false),
            categories =
                split_pipe(Row_GetString(row, "categories", "")),
            tags = split_pipe(Row_GetString(row, "tags", "")),
            primary_tags =
                split_pipe(Row_GetString(row, "primary_tags", "")),
            secondary_tags =
                split_pipe(Row_GetString(row, "secondary_tags", "")),
            anti_tags =
                split_pipe(Row_GetString(row, "anti_tags", "")),
            fallback = Row_GetBool(row, "fallback", false),
            effect1 = parse_passive_effect(row, "effect1"),
            effect2 = parse_passive_effect(row, "effect2"),
        }
        if config.passive_by_id[item.id] ~= nil then
            return nil, "config_duplicate_id:prematch_passive:"
                .. tostring(item.id)
        end
        config.passives[i] = item
        config.passive_by_id[item.id] = item
    end

    local formation_rows
    formation_rows, err = config_rows("formation")
    if formation_rows == nil then
        return nil, err
    end
    for i = 1, #formation_rows do
        local row = formation_rows[i]
        local item = {
            id = Row_GetInt(row, "id", 0),
            name = Row_GetString(row, "name", ""),
            own_slots = {
                {
                    row = Row_GetInt(row, "own_slot1_row", 0),
                    col = Row_GetInt(row, "own_slot1_col", 0),
                },
                {
                    row = Row_GetInt(row, "own_slot2_row", 0),
                    col = Row_GetInt(row, "own_slot2_col", 0),
                },
                {
                    row = Row_GetInt(row, "own_slot3_row", 0),
                    col = Row_GetInt(row, "own_slot3_col", 0),
                },
            },
            enemy_slots = {
                {
                    row = Row_GetInt(row, "enemy_slot1_row", 0),
                    col = Row_GetInt(row, "enemy_slot1_col", 0),
                },
                {
                    row = Row_GetInt(row, "enemy_slot2_row", 0),
                    col = Row_GetInt(row, "enemy_slot2_col", 0),
                },
                {
                    row = Row_GetInt(row, "enemy_slot3_row", 0),
                    col = Row_GetInt(row, "enemy_slot3_col", 0),
                },
            },
            assist_slot = Row_GetInt(row, "assist_slot", 0),
            reservation_order =
                Row_GetIntArray(row, "reservation_order"),
            ai_hint = Row_GetString(row, "ai_hint", ""),
        }
        if config.formation_by_id[item.id] ~= nil then
            return nil, "config_duplicate_id:formation:" .. tostring(item.id)
        end
        config.formations[i] = item
        config.formation_by_id[item.id] = item
    end

    local bot_rows
    bot_rows, err = config_rows("bot_policy")
    if bot_rows == nil then
        return nil, err
    end
    for i = 1, #bot_rows do
        local row = bot_rows[i]
        local item = {
            id = Row_GetInt(row, "id", 0),
            name = Row_GetString(row, "name", ""),
            max_replacements = Row_GetInt(row, "max_replacements", 0),
            default_formation_id =
                Row_GetInt(row, "default_formation_id", 0),
            hp_score_weight = Row_GetInt(row, "hp_score_weight", 0),
            output_score_weight =
                Row_GetInt(row, "output_score_weight", 0),
            role_score_weight = Row_GetInt(row, "role_score_weight", 0),
            troop_score_weight =
                Row_GetInt(row, "troop_score_weight", 0),
            passive_score_weight =
                Row_GetInt(row, "passive_score_weight", 0),
            same_troop_score_weight =
                Row_GetInt(row, "same_troop_score_weight", 0),
            retreat_check_ms = Row_GetInt(row, "retreat_check_ms", 0),
            retreat_after_ms = Row_GetInt(row, "retreat_after_ms", 0),
            retreat_threshold_bp =
                Row_GetInt(row, "retreat_threshold_bp", 0),
            retreat_required_samples =
                Row_GetInt(row, "retreat_required_samples", 0),
            lethal_guard_ms = Row_GetInt(row, "lethal_guard_ms", 0),
            stable_tiebreak =
                Row_GetString(row, "stable_tiebreak", "hero_id"),
        }
        if config.bot_policies[item.id] ~= nil then
            return nil, "config_duplicate_id:bot_policy:" .. tostring(item.id)
        end
        config.bot_policies[i] = item
        if item.id == 1 then
            config.bot_policy = item
        end
    end

    local troop_rows
    troop_rows, err = config_rows("troop")
    if troop_rows == nil then
        return nil, err
    end
    for i = 1, #troop_rows do
        local row = troop_rows[i]
        local item = {
            id = Row_GetInt(row, "id", 0),
            npc_id = Row_GetInt(row, "npc_id", 0),
            troop_type = Row_GetInt(row, "troop_type", 0),
            name = Row_GetString(row, "name", ""),
            full_capacity_hp = Row_GetInt(row, "full_capacity_hp", 0),
            troop_dps_full = Row_GetInt(row, "troop_dps_full", 0),
            attack_interval_ms = Row_GetInt(row, "attack_interval_ms", 0),
            move_speed_milli = Row_GetInt(row, "move_speed_milli", 0),
            attack_range = Row_GetInt(row, "attack_range", 0),
            counters_type = Row_GetInt(row, "counters_type", 0),
            counter_bonus_bp = Row_GetInt(row, "counter_bonus_bp", 0),
            bow_melee_output_bp = Row_GetInt(row, "bow_melee_output_bp", 0),
        }
        if config.troop_by_type[item.troop_type] ~= nil then
            return nil, "config_duplicate_id:troop:" .. tostring(item.id)
        end
        config.troops[i] = item
        config.troop_by_type[item.troop_type] = item
    end

    local fort_rows
    fort_rows, err = config_rows("fortification")
    if fort_rows == nil then
        return nil, err
    end
    for i = 1, #fort_rows do
        local row = fort_rows[i]
        local item = {
            id = Row_GetInt(row, "id", 0),
            kind = Row_GetString(row, "kind", ""),
            name = Row_GetString(row, "name", ""),
            npc_id = Row_GetInt(row, "npc_id", 0),
            instance_count = Row_GetInt(row, "instance_count", 0),
            max_hp = Row_GetInt(row, "max_hp", 0),
            enemy_row = Row_GetInt(row, "enemy_row", 0),
            own_row = Row_GetInt(row, "own_row", 0),
            cols = Row_GetIntArray(row, "cols"),
            shared_hp = Row_GetBool(row, "shared_hp", false),
            blocks_column = Row_GetBool(row, "blocks_column", false),
            full_loss_score_fp = Row_GetInt(row, "full_loss_score_fp", 0),
        }
        if config.fort_by_kind[item.kind] ~= nil then
            return nil, "config_duplicate_id:fortification:" .. item.kind
        end
        config.fortifications[i] = item
        config.fort_by_kind[item.kind] = item
    end

    local npc_rows
    npc_rows, err = config_rows("npc")
    if npc_rows == nil then
        return nil, err
    end
    for i = 1, #npc_rows do
        local row = npc_rows[i]
        local item = {
            id = Row_GetInt(row, "id", 0),
            sprite_key = Row_GetString(row, "sprite_key", ""),
            anim_type = Row_GetString(row, "anim_type", ""),
        }
        if config.npc_ids[item.id] then
            return nil, "config_duplicate_id:npc:" .. tostring(item.id)
        end
        if item.sprite_key == "" or item.anim_type == "" then
            return nil, "config_npc_visual_missing:"
                .. tostring(item.id)
        end
        config.npc_ids[item.id] = true
        config.npc_by_id[item.id] = item
    end

    local squad_visual_rows
    squad_visual_rows, err = config_rows("squad_visual")
    if squad_visual_rows == nil then
        return nil, err
    end
    for i = 1, #squad_visual_rows do
        local row = squad_visual_rows[i]
        local item = {
            visual_count = Row_GetInt(row, "visual_count", 0),
            slot_index = Row_GetInt(row, "slot_index", 0),
            forward_offset_milli =
                Row_GetInt(row, "forward_offset_milli", 0),
            lateral_offset_milli =
                Row_GetInt(row, "lateral_offset_milli", 0),
            sorting_bias = Row_GetInt(row, "sorting_bias", 0),
        }
        local group = config.squad_visual_by_count[item.visual_count]
        if group == nil then
            group = {}
            config.squad_visual_by_count[item.visual_count] = group
        end
        if group[item.slot_index] ~= nil then
            return nil, "config_duplicate_id:squad_visual:"
                .. tostring(item.visual_count)
                .. ":" .. tostring(item.slot_index)
        end
        config.squad_visual[i] = item
        group[item.slot_index] = item
    end

    local function cache_attack_timing(npc_id)
        if config.attack_timing_by_npc[npc_id] ~= nil then
            return true, nil
        end
        local npc = config.npc_by_id[npc_id]
        if npc == nil then
            return false, "config_attack_timing_npc_missing:"
                .. tostring(npc_id)
        end
        config.attack_timing_by_npc[npc_id] = {
            attack = attack_timing_value(
                npc.sprite_key,
                "attack",
                config.rules),
            attack_left = attack_timing_value(
                npc.sprite_key,
                "attack_left",
                config.rules),
        }
        return true, nil
    end
    for i = 1, #config.heroes do
        local ok, timing_error = cache_attack_timing(
            config.heroes[i].npc_id)
        if not ok then
            return nil, timing_error
        end
    end
    for i = 1, #config.troops do
        local ok, timing_error = cache_attack_timing(
            config.troops[i].npc_id)
        if not ok then
            return nil, timing_error
        end
    end

    local mode_rows
    mode_rows, err = config_rows("gameplay_mode")
    if mode_rows == nil or #mode_rows ~= 1 then
        return nil, err or "config_row_count:gameplay_mode"
    end
    config.mode = {
        id = Row_GetInt(mode_rows[1], "id", 0),
        name = Row_GetString(mode_rows[1], "name", ""),
    }

    local level_rows
    level_rows, err = config_rows("level")
    if level_rows == nil or #level_rows ~= 1 then
        return nil, err or "config_row_count:level"
    end
    config.level = {
        id = Row_GetInt(level_rows[1], "id", 0),
        gameplay_mode_id =
            Row_GetInt(level_rows[1], "gameplay_mode_id", 0),
        grid_id = Row_GetInt(level_rows[1], "grid_id", 0),
    }

    local bridge = config_bridge()
    local grid_row = bridge and bridge.GetTableInfo(
        "grid", "id", tostring(config.rules.grid_id)) or nil
    if grid_row == nil then
        return nil, "config_table_missing:grid"
    end
    config.grid = {
        id = Row_GetInt(grid_row, "id", 0),
        rows = Row_GetInt(grid_row, "rows", 0),
        cols = Row_GetInt(grid_row, "cols", 0),
    }

    local ok
    ok, err = Match_ConfigValidate(config)
    if not ok then
        return nil, err
    end
    Match_ConfigState.cached = config
    return config, nil
end
