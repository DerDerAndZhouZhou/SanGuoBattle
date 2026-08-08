local function bot_has_value(values, expected)
    for index = 1, #(values or {}) do
        if values[index] == expected then
            return true
        end
    end
    return false
end

local function bot_roster_has(roster, hero_id)
    return bot_has_value(roster, hero_id)
end

local function bot_copy(values)
    local result = {}
    for index = 1, #(values or {}) do
        result[index] = values[index]
    end
    return result
end

local function bot_metric_bounds(config, field)
    local minimum
    local maximum
    for index = 1, #config.heroes do
        local value = config.heroes[index][field]
        if minimum == nil or value < minimum then
            minimum = value
        end
        if maximum == nil or value > maximum then
            maximum = value
        end
    end
    return minimum or 0, maximum or 0
end

local function bot_normalize(value, minimum, maximum)
    if maximum <= minimum then
        return 10000
    end
    return Match_Clamp(
        math.floor(
            (value - minimum) * 10000
                / (maximum - minimum)),
        0,
        10000)
end

local function bot_roster_score(match, roster)
    local config = match.config
    local policy = config.bot_policy
    local hp_min, hp_max =
        bot_metric_bounds(config, "max_hp")
    local dps_min, dps_max =
        bot_metric_bounds(config, "hero_dps")
    local hp_total = 0
    local dps_total = 0
    local front_count = 0
    local back_count = 0
    local support_count = 0
    local troop_counts = {}
    for index = 1, #roster do
        local hero =
            config.hero_by_id[roster[index]]
        hp_total = hp_total
            + bot_normalize(
                hero.max_hp, hp_min, hp_max)
        dps_total = dps_total
            + bot_normalize(
                hero.hero_dps, dps_min, dps_max)
        if bot_has_value(hero.tags, "front")
                or bot_has_value(hero.tags, "tank") then
            front_count = front_count + 1
        end
        if bot_has_value(hero.tags, "ranged")
                or bot_has_value(hero.tags, "strategy") then
            back_count = back_count + 1
        end
        if bot_has_value(hero.tags, "support")
                or bot_has_value(hero.tags, "healing") then
            support_count = support_count + 1
        end
        troop_counts[hero.troop_type] =
            (troop_counts[hero.troop_type] or 0)
                + 1
    end
    local count = math.max(1, #roster)
    local hp_score = math.floor(hp_total / count)
    local output_score =
        math.floor(dps_total / count)
    local role_parts = 0
    if front_count > 0 then
        role_parts = role_parts + 1
    end
    if back_count > 0 then
        role_parts = role_parts + 1
    end
    if support_count > 0 then
        role_parts = role_parts + 1
    end
    local role_score =
        math.floor(role_parts * 10000 / 3)
    local troop_types = 0
    local same_troop_pairs = 0
    for troop_type = 1, #config.troops do
        local troop_count =
            troop_counts[troop_type] or 0
        if troop_count > 0 then
            troop_types = troop_types + 1
        end
        same_troop_pairs =
            same_troop_pairs
            + math.floor(
                troop_count
                    * math.max(0, troop_count - 1)
                    / 2)
    end
    local troop_score =
        math.floor(troop_types * 10000 / 4)
    local synergy_score =
        Match_Clamp(
            same_troop_pairs * 2500,
            0,
            10000)
    local passive_proxy =
        support_count > 0
            and back_count > 0
            and 10000
            or (support_count > 0
                or back_count > 0)
                and 5000
                or 0
    return math.floor(
        hp_score * policy.hp_score_weight
            + output_score
                * policy.output_score_weight
            + role_score
                * policy.role_score_weight
            + troop_score
                * policy.troop_score_weight
            + passive_proxy
                * policy.passive_score_weight
            + synergy_score
                * policy.same_troop_score_weight)
        / 100
end

local function bot_replacement_less(left, right)
    if right == nil then
        return true
    end
    if left.score ~= right.score then
        return left.score > right.score
    end
    if left.slot ~= right.slot then
        return left.slot < right.slot
    end
    return left.hero_id < right.hero_id
end

function Match_BotPrepareRoster(match)
    if type(match) ~= "table"
            or match.phase ~= "setup_roster" then
        return false, "phase_not_setup_roster"
    end
    if not match.setup.rosters_drawn then
        return false, "rosters_not_drawn"
    end
    local replacements = {}
    while match.setup.enemy_replacements_used
            < match.config.bot_policy
                .max_replacements do
        local roster =
            match.setup.rosters.enemy
        local current_score =
            bot_roster_score(match, roster)
        local best
        for slot_index = 1, #roster do
            if not match.setup.enemy_locked_slots[
                    slot_index] then
                for hero_index = 1,
                        #match.config.heroes do
                    local hero_id =
                        match.config.heroes[
                            hero_index].id
                    if not bot_roster_has(
                            roster, hero_id)
                            and not match.setup
                                .enemy_locked_incoming_hero_ids[
                                    hero_id]
                            and not match.setup
                                .enemy_locked_outgoing_hero_ids[
                                    hero_id] then
                        local candidate =
                            bot_copy(roster)
                        candidate[slot_index] =
                            hero_id
                        local score =
                            bot_roster_score(
                                match, candidate)
                        local row = {
                            score = score,
                            slot = slot_index,
                            hero_id = hero_id,
                        }
                        if score > current_score
                                and bot_replacement_less(
                                    row, best) then
                            best = row
                        end
                    end
                end
            end
        end
        if best == nil then
            break
        end
        local replaced, replace_payload =
            Match_SetupReplaceHero(
                match,
                "enemy",
                best.slot,
                best.hero_id)
        if not replaced then
            return false, replace_payload
        end
        replacements[#replacements + 1] =
            replace_payload
    end
    match.bot.decision_seq =
        match.bot.decision_seq + 1
    match.bot.last_decision = "setup_roster"
    if Match_RecordEvent ~= nil then
        Match_RecordEvent(
            match,
            match.last_batch_id,
            "bot.roster",
            "enemy",
            0,
            {
                replacements =
                    Match_DeepCopy(replacements),
                score = bot_roster_score(
                    match,
                    match.setup.rosters.enemy),
            })
    end
    return true, {
        replacements = replacements,
        roster = bot_copy(
            match.setup.rosters.enemy),
    }
end

local function bot_active_hero_score(
        match, side_id, hero)
    local config_hero =
        match.config.hero_by_id[hero.hero_id]
    local policy = match.config.bot_policy
    local hp_score =
        math.floor(
            hero.hp_fp * 10000
                / hero.max_hp_fp)
    local dps_min, dps_max =
        bot_metric_bounds(
            match.config, "hero_dps")
    local output_score =
        bot_normalize(
            config_hero.hero_dps,
            dps_min,
            dps_max)
    local role_score =
        (bot_has_value(
            config_hero.tags, "front")
            or bot_has_value(
                config_hero.tags, "support"))
        and 10000 or 5000
    local passive_score = 0
    if hero.passive_id ~= 0 then
        local score = Match_GetPassiveScore(
            match,
            match.setup.rosters[side_id],
            hero.hero_id,
            hero.passive_id)
        passive_score =
            Match_Clamp((score or 0) * 100, 0, 10000)
    end
    return math.floor(
        hp_score * policy.hp_score_weight
            + output_score
                * policy.output_score_weight
            + role_score
                * policy.role_score_weight
            + passive_score
                * policy.passive_score_weight)
        / math.max(
            1,
            policy.hp_score_weight
                + policy.output_score_weight
                + policy.role_score_weight
                + policy.passive_score_weight)
end

local function bot_vector_less(left, right)
    if right == nil then
        return true
    end
    for index = 1, #left do
        if left[index] ~= right[index] then
            return left[index] < right[index]
        end
    end
    return false
end

local function bot_lineup_score(
        match, side_id, hero_ids)
    local side = match.sides[side_id]
    local score = 0
    local troop_counts = {}
    local front = 0
    local ranged = 0
    for index = 1, #hero_ids do
        local hero =
            side.hero_by_id[hero_ids[index]]
        score = score
            + bot_active_hero_score(
                match, side_id, hero)
        local definition =
            match.config.hero_by_id[
                hero.hero_id]
        troop_counts[hero.troop_type] =
            (troop_counts[hero.troop_type] or 0)
                + 1
        if bot_has_value(
                definition.tags, "front") then
            front = front + 1
        end
        if bot_has_value(
                definition.tags, "ranged") then
            ranged = ranged + 1
        end
    end
    local unique_troops = 0
    local max_same = 0
    for troop_type = 1,
            #match.config.troops do
        local count =
            troop_counts[troop_type] or 0
        if count > 0 then
            unique_troops = unique_troops + 1
        end
        max_same = math.max(max_same, count)
    end
    score = score
        + unique_troops
            * match.config.bot_policy
                .troop_score_weight
            * 100
    if max_same >= 2 then
        score = score
            + match.config.bot_policy
                .same_troop_score_weight
                * 1000
    end
    if front > 0 and ranged > 0 then
        score = score
            + match.config.bot_policy
                .role_score_weight
                * 1000
    end
    return score
end

local function bot_choose_lineup(
        match, side_id)
    local alive = {}
    local side = match.sides[side_id]
    for index = 1, #side.heroes do
        local hero = side.heroes[index]
        if hero.alive and hero.hp_fp > 0 then
            alive[#alive + 1] = hero.hero_id
        end
    end
    table.sort(alive)
    local required = math.min(
        #alive,
        match.config.rules.active_slot_count)
    if required == 0 then
        return {}
    end
    local best
    local best_score
    local chosen = {}
    local function search(source_index)
        if #chosen == required then
            local candidate =
                bot_copy(chosen)
            local score =
                bot_lineup_score(
                    match,
                    side_id,
                    candidate)
            if best_score == nil
                    or score > best_score
                    or (score == best_score
                        and bot_vector_less(
                            candidate, best)) then
                best_score = score
                best = candidate
            end
            return
        end
        local remaining =
            required - #chosen
        for index = source_index,
                #alive - remaining + 1 do
            chosen[#chosen + 1] =
                alive[index]
            search(index + 1)
            chosen[#chosen] = nil
        end
    end
    search(1)
    return best or {}
end

local function bot_choose_formation(
        match, hero_ids)
    local ranged = 0
    local same_counts = {}
    local melee = 0
    for index = 1, #hero_ids do
        local hero =
            match.config.hero_by_id[
                hero_ids[index]]
        if bot_has_value(hero.tags, "ranged") then
            ranged = ranged + 1
        else
            melee = melee + 1
        end
        same_counts[hero.troop_type] =
            (same_counts[hero.troop_type] or 0)
                + 1
    end
    if ranged >= 2 then
        return 2
    end
    if melee >= 3 then
        return 3
    end
    for troop_type = 1,
            #match.config.troops do
        local count =
            same_counts[troop_type] or 0
        if count >= 3 then
            return 3
        end
    end
    return match.config.bot_policy
        .default_formation_id
end

function Match_BotPrepareRound(match, side_id)
    local target_side = side_id or "enemy"
    if type(match) ~= "table"
            or match.phase ~= "round_prep" then
        return false, "phase_not_round_prep"
    end
    if target_side ~= "own"
            and target_side ~= "enemy" then
        return false, "side_invalid"
    end
    local chosen =
        bot_choose_lineup(match, target_side)
    for slot_index = 1,
            match.config.rules.active_slot_count do
        if match.sides[target_side]
                .slots[slot_index].hero_id ~= 0 then
            local removed, remove_error =
                Match_UnassignHero(
                    match,
                    target_side,
                    slot_index)
            if not removed then
                return false, remove_error
            end
        end
    end
    for slot_index = 1, #chosen do
        local assigned, assign_error =
            Match_AssignHero(
                match,
                target_side,
                slot_index,
                chosen[slot_index],
                0)
        if not assigned then
            return false, assign_error
        end
    end
    local formation_id =
        bot_choose_formation(match, chosen)
    local formed, formation_error =
        Match_SetFormation(
            match,
            target_side,
            formation_id)
    if not formed then
        return false, formation_error
    end
    local filled, fill_error =
        Match_AdjustTroops(
            match,
            target_side,
            1,
            "all_max")
    if not filled then
        return false, fill_error
    end
    local ready, ready_error =
        Match_RequestReady(
            match, target_side)
    if not ready then
        return false, ready_error
    end
    match.bot.decision_seq =
        match.bot.decision_seq + 1
    match.bot.last_decision =
        "round_prep:" .. target_side
    if Match_RecordEvent ~= nil then
        Match_RecordEvent(
            match,
            match.last_batch_id,
            "bot.round_prep",
            target_side,
            0,
            {
                heroes = bot_copy(chosen),
                formation_id = formation_id,
            })
    end
    return true, {
        side = target_side,
        heroes = chosen,
        formation_id = formation_id,
        phase = match.phase,
    }
end

local function bot_active_survival_fp(
        match, side_id)
    local side = match.sides[side_id]
    local total = 0
    for slot_index = 1, #side.slots do
        local slot = side.slots[slot_index]
        if slot.hero_id ~= 0 then
            local hero =
                side.hero_by_id[slot.hero_id]
            total = total
                + slot.troop_hp_fp
                + hero.hp_fp
        end
    end
    return total
end

local function bot_active_dps_fp(
        match, side_id)
    local total = 0
    local side = match.sides[side_id]
    for slot_index = 1, #side.slots do
        if side.slots[slot_index]
                .hero_id ~= 0 then
            total = total
                + Match_NormalDpsFp(
                    match,
                    side_id,
                    slot_index)
        end
    end
    return total
end

local function bot_projected_camp_damage_fp(
        match, attacker_side)
    local defender_side =
        attacker_side == "own"
            and "enemy" or "own"
    local team_power =
        Match_EffectivePowerBp(
            match, attacker_side)
    local rules = match.config.rules
    local camp =
        match.sides[defender_side]
            .fortifications.camp
    local pool_bp = rules.siege_base_bp
        + math.floor(
            rules.siege_power_bp
                * team_power
                / 10000)
    local pool =
        math.floor(camp.max_hp_fp
            * pool_bp / 10000)
    local defense_hp = 0
    local forts =
        match.sides[defender_side]
            .fortifications
    for col = 2, 4 do
        defense_hp = defense_hp
            + forts.barricades[col].hp_fp
    end
    defense_hp = defense_hp
        + forts.towers.left.hp_fp
        + forts.towers.right.hp_fp
    return math.min(
        math.max(0, pool - defense_hp),
        rules.siege_camp_damage_cap
            * rules.fixed_point_scale)
end

local function bot_lethal_guard(
        match, side_id)
    local opponent =
        side_id == "own" and "enemy" or "own"
    local active_survival =
        bot_active_survival_fp(
            match, opponent)
    local projected_damage =
        math.floor(
            bot_active_dps_fp(match, side_id)
                * match.config.bot_policy
                    .lethal_guard_ms
                / 1000)
    local all_living_are_active =
        Match_CountAliveHeroes(
            match.sides[opponent])
        == Match_CountActiveSlots(
            match.sides[opponent])
    if all_living_are_active
            and projected_damage
                >= active_survival then
        return true, "hero_lethal"
    end
    local projected_camp =
        bot_projected_camp_damage_fp(
            match, side_id)
    if projected_damage >= active_survival
            and projected_camp
                >= match.sides[opponent]
                    .fortifications.camp.hp_fp then
        return true, "camp_lethal"
    end
    return false, ""
end

function Match_BotShouldRetreat(match, side_id)
    local target_side = side_id or "enemy"
    if type(match) ~= "table"
            or match.phase ~= "round_combat" then
        return false, {
            reason = "phase_not_round_combat",
        }
    end
    if target_side ~= "own"
            and target_side ~= "enemy" then
        return false, {
            reason = "side_invalid",
        }
    end
    if match.round_elapsed_ms
            < match.config.bot_policy
                .retreat_after_ms then
        return false, {
            reason = "too_early",
        }
    end
    local opponent =
        target_side == "own"
            and "enemy" or "own"
    local own_power =
        Match_EffectivePowerBp(
            match, target_side)
    local opponent_power =
        Match_EffectivePowerBp(
            match, opponent)
    local guarded, guard_reason =
        bot_lethal_guard(match, target_side)
    if guarded then
        return false, {
            reason = guard_reason,
            own_power_bp = own_power,
            opponent_power_bp =
                opponent_power,
        }
    end
    local below = opponent_power > 0
        and own_power * 10000
            < opponent_power
                * match.config.bot_policy
                    .retreat_threshold_bp
    return below, {
        reason = below
            and "power_below_threshold"
            or "power_acceptable",
        own_power_bp = own_power,
        opponent_power_bp = opponent_power,
    }
end

function Match_BotCombatTick(match)
    if type(match) ~= "table"
            or match.phase ~= "round_combat" then
        return false, "phase_not_round_combat"
    end
    local state = match.bot
    if match.round_elapsed_ms
            < state.next_retreat_check_ms then
        return true, {
            sampled = false,
            requested = false,
        }
    end
    state.next_retreat_check_ms =
        state.next_retreat_check_ms
            + match.config.bot_policy
                .retreat_check_ms
    local should_retreat, details =
        Match_BotShouldRetreat(
            match, state.side)
    if should_retreat then
        state.low_power_samples =
            state.low_power_samples + 1
    else
        state.low_power_samples = 0
    end
    state.decision_seq =
        state.decision_seq + 1
    state.last_decision = details.reason
    local requested = false
    if state.low_power_samples
            >= match.config.bot_policy
                .retreat_required_samples then
        local request_ok, request_error =
            Match_RequestRetreat(
                match,
                state.side,
                match.config.rules
                    .retreat_hold_ms)
        if not request_ok then
            return false, request_error
        end
        requested = true
        state = match.bot
        state.low_power_samples = 0
        state.last_decision = "retreat_requested"
    end
    if Match_RecordEvent ~= nil then
        Match_RecordEvent(
            match,
            match.last_batch_id,
            "bot.combat_sample",
            state.side,
            0,
            {
                requested = requested,
                details = details,
                low_power_samples =
                    state.low_power_samples,
            })
    end
    return true, {
        sampled = true,
        requested = requested,
        details = details,
    }
end

print("[match_bot] public-command PVE bot loaded")
