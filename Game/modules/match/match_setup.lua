local function setup_is_integer(value)
    return type(value) == "number" and value == math.floor(value)
end

local function setup_list_has(values, expected)
    for index = 1, #(values or {}) do
        if values[index] == expected then
            return true
        end
    end
    return false
end

local function setup_list_copy(values)
    local result = {}
    for index = 1, #(values or {}) do
        result[index] = values[index]
    end
    return result
end

local function setup_roster_has(roster, hero_id)
    for index = 1, #(roster or {}) do
        if roster[index] == hero_id then
            return true
        end
    end
    return false
end

local function setup_record_event(match, kind, payload)
    match.event_seq = match.event_seq + 1
    match.events[#match.events + 1] = {
        seq = match.event_seq,
        batch_id = match.last_batch_id,
        round = match.round_index,
        phase = match.phase,
        global_ms = match.global_elapsed_ms,
        round_ms = match.round_elapsed_ms,
        kind = kind,
        side = "",
        slot = 0,
        payload = Match_DeepCopy(payload or {}),
    }
end

local function setup_commit(match, working)
    local valid, invariant_error =
        Match_AssertInvariants(working)
    if not valid then
        return false, invariant_error
    end
    Match_ReplaceTableContents(match, working)
    return true, nil
end

local function setup_validate_phase(match, expected)
    if type(match) ~= "table"
            or type(match.config) ~= "table"
            or type(match.setup) ~= "table" then
        return false, "match_invalid"
    end
    if match.phase ~= expected then
        return false, "phase_not_" .. expected
    end
    return true, nil
end

local function setup_config_hero_ids(config)
    local result = {}
    for index = 1, #config.heroes do
        result[index] = config.heroes[index].id
    end
    return result
end

local function setup_draw_rosters_in_place(match)
    if match.setup.rosters_drawn then
        return false, "rosters_already_drawn"
    end
    local roster_size = match.config.rules.roster_size
    local own, own_error = Match_RngSample(
        match.rng.own_roster,
        match.setup.own_unlocked_hero_ids,
        roster_size)
    if own == nil then
        return false, own_error
    end
    local enemy, enemy_error = Match_RngSample(
        match.rng.enemy_roster,
        setup_config_hero_ids(match.config),
        roster_size)
    if enemy == nil then
        return false, enemy_error
    end
    match.setup.rosters.own = own
    match.setup.rosters.enemy = enemy
    match.setup.rosters_drawn = true
    setup_record_event(match, "setup.rosters_drawn", {
        own = own,
        enemy = enemy,
    })
    return true, {
        own = setup_list_copy(own),
        enemy = setup_list_copy(enemy),
    }
end

function Match_SetupDrawRosters(match)
    local phase_ok, phase_error =
        setup_validate_phase(match, "setup_roster")
    if not phase_ok then
        return false, phase_error
    end
    local working = Match_CloneForMutation(match)
    local draw_ok, draw_payload =
        setup_draw_rosters_in_place(working)
    if not draw_ok then
        return false, draw_payload
    end
    local committed, commit_error =
        setup_commit(match, working)
    if not committed then
        return false, commit_error
    end
    return true, draw_payload
end

local function setup_confirm_roster_in_place(match)
    if not match.setup.rosters_drawn then
        return false, "rosters_not_drawn"
    end
    if match.setup.roster_confirmed then
        return false, "roster_already_confirmed"
    end
    local own_ok, own_error = Match_ValidateConfirmedRoster(
        match.config, match.setup.rosters.own)
    if not own_ok then
        return false, "own_" .. tostring(own_error)
    end
    local enemy_ok, enemy_error = Match_ValidateConfirmedRoster(
        match.config, match.setup.rosters.enemy)
    if not enemy_ok then
        return false, "enemy_" .. tostring(enemy_error)
    end

    match.sides = {
        own = Match_CreateConfirmedSide(
            match.config, "own", match.setup.rosters.own),
        enemy = Match_CreateConfirmedSide(
            match.config, "enemy", match.setup.rosters.enemy),
    }
    match.setup.roster_confirmed = true
    match.phase = "setup_passive"
    match.phase_started_global_ms = match.global_elapsed_ms
    setup_record_event(match, "setup.roster_confirmed", {
        replacements_used = match.setup.replacements_used,
        enemy_replacements_used =
            match.setup.enemy_replacements_used,
        own = match.setup.rosters.own,
        enemy = match.setup.rosters.enemy,
    })
    return true, {
        phase = match.phase,
        own = setup_list_copy(match.setup.rosters.own),
        enemy = setup_list_copy(match.setup.rosters.enemy),
    }
end

function Match_SetupConfirmRoster(match)
    local phase_ok, phase_error =
        setup_validate_phase(match, "setup_roster")
    if not phase_ok then
        return false, phase_error
    end
    local working = Match_CloneForMutation(match)
    local confirm_ok, confirm_payload =
        setup_confirm_roster_in_place(working)
    if not confirm_ok then
        return false, confirm_payload
    end
    local committed, commit_error =
        setup_commit(match, working)
    if not committed then
        return false, commit_error
    end
    return true, confirm_payload
end

function Match_GetReplacementCandidates(
        match, side_or_slot, maybe_slot_index)
    local phase_ok, phase_error =
        setup_validate_phase(
            match, "setup_roster")
    if not phase_ok then
        return nil, phase_error
    end
    if not match.setup.rosters_drawn then
        return nil, "rosters_not_drawn"
    end
    local side_id = "own"
    local slot_index = side_or_slot
    if type(side_or_slot) == "string" then
        side_id = side_or_slot
        slot_index = maybe_slot_index
    end
    if side_id ~= "own"
            and side_id ~= "enemy" then
        return nil,
            "replacement_side_invalid"
    end
    if not setup_is_integer(slot_index)
            or slot_index < 1
            or slot_index
                > match.config.rules
                    .roster_size then
        return nil,
            "replacement_slot_invalid"
    end
    local setup = match.setup
    local locked_slots =
        side_id == "own"
        and setup.locked_slots
        or setup.enemy_locked_slots
    if locked_slots[slot_index] then
        return nil,
            "replacement_slot_locked"
    end
    local replacements_used =
        side_id == "own"
        and setup.replacements_used
        or setup.enemy_replacements_used
    if replacements_used
            >= match.config.rules
                .max_roster_replacements then
        return nil,
            "replacement_limit_reached"
    end
    local allowed =
        side_id == "own"
        and setup.own_unlocked_hero_ids
        or setup_config_hero_ids(
            match.config)
    local locked_incoming =
        side_id == "own"
        and setup
            .locked_incoming_hero_ids
        or setup
            .enemy_locked_incoming_hero_ids
    local locked_outgoing =
        side_id == "own"
        and setup
            .locked_outgoing_hero_ids
        or setup
            .enemy_locked_outgoing_hero_ids
    local roster =
        setup.rosters[side_id]
    local result = {}
    for index = 1, #allowed do
        local hero_id = allowed[index]
        if not setup_roster_has(
                roster, hero_id)
                and not locked_incoming[
                    hero_id]
                and not locked_outgoing[
                    hero_id] then
            result[#result + 1] =
                hero_id
        end
    end
    table.sort(result)
    return result, nil
end

function Match_SetupReplaceHero(
        match, side_or_slot, slot_or_hero,
        maybe_incoming_hero_id)
    local phase_ok, phase_error =
        setup_validate_phase(match, "setup_roster")
    if not phase_ok then
        return false, phase_error
    end
    if not match.setup.rosters_drawn then
        return false, "rosters_not_drawn"
    end
    local side_id = "own"
    local slot_index = side_or_slot
    local incoming_hero_id = slot_or_hero
    if type(side_or_slot) == "string" then
        side_id = side_or_slot
        slot_index = slot_or_hero
        incoming_hero_id =
            maybe_incoming_hero_id
    end
    if side_id ~= "own"
            and side_id ~= "enemy" then
        return false, "replacement_side_invalid"
    end
    local replacements_used =
        side_id == "own"
        and match.setup.replacements_used
        or match.setup.enemy_replacements_used
    local locked_slots =
        side_id == "own"
        and match.setup.locked_slots
        or match.setup.enemy_locked_slots
    local locked_incoming =
        side_id == "own"
        and match.setup.locked_incoming_hero_ids
        or match.setup
            .enemy_locked_incoming_hero_ids
    local locked_outgoing =
        side_id == "own"
        and match.setup.locked_outgoing_hero_ids
        or match.setup
            .enemy_locked_outgoing_hero_ids
    if not setup_is_integer(slot_index)
            or slot_index < 1
            or slot_index > match.config.rules.roster_size then
        return false, "replacement_slot_invalid"
    end
    if locked_slots[slot_index] then
        return false, "replacement_slot_locked"
    end
    if replacements_used
            >= match.config.rules.max_roster_replacements then
        return false, "replacement_limit_reached"
    end
    local allowed_heroes =
        side_id == "own"
        and match.setup.own_unlocked_hero_ids
        or setup_config_hero_ids(match.config)
    if not setup_is_integer(incoming_hero_id)
            or match.config.hero_by_id[incoming_hero_id] == nil
            or not setup_roster_has(
                allowed_heroes,
                incoming_hero_id) then
        return false, "replacement_hero_invalid"
    end
    if locked_incoming[incoming_hero_id]
            or locked_outgoing[incoming_hero_id] then
        return false, "replacement_hero_locked"
    end
    if setup_roster_has(
            match.setup.rosters[side_id],
            incoming_hero_id) then
        return false, "replacement_hero_current"
    end

    local working = Match_CloneForMutation(match)
    local outgoing_hero_id =
        working.setup.rosters[
            side_id][slot_index]
    working.setup.rosters[
        side_id][slot_index] =
        incoming_hero_id
    if side_id == "own" then
        working.setup.replacements_used =
            working.setup.replacements_used + 1
        working.setup.locked_slots[slot_index] =
            true
        working.setup.locked_incoming_hero_ids[
            incoming_hero_id] = true
        working.setup.locked_outgoing_hero_ids[
            outgoing_hero_id] = true
    else
        working.setup.enemy_replacements_used =
            working.setup.enemy_replacements_used
                + 1
        working.setup.enemy_locked_slots[
            slot_index] = true
        working.setup
            .enemy_locked_incoming_hero_ids[
                incoming_hero_id] = true
        working.setup
            .enemy_locked_outgoing_hero_ids[
                outgoing_hero_id] = true
    end
    local updated_count =
        side_id == "own"
        and working.setup.replacements_used
        or working.setup.enemy_replacements_used
    setup_record_event(working, "setup.hero_replaced", {
        side = side_id,
        slot = slot_index,
        outgoing_hero_id = outgoing_hero_id,
        incoming_hero_id = incoming_hero_id,
        replacements_used = updated_count,
    })

    local advanced = false
    if side_id == "own"
            and working.setup.replacements_used
            >= working.config.rules.max_roster_replacements then
        local confirm_ok, confirm_error =
            setup_confirm_roster_in_place(working)
        if not confirm_ok then
            return false, confirm_error
        end
        advanced = true
    end
    local committed, commit_error =
        setup_commit(match, working)
    if not committed then
        return false, commit_error
    end
    return true, {
        side = side_id,
        slot = slot_index,
        outgoing_hero_id = outgoing_hero_id,
        incoming_hero_id = incoming_hero_id,
        replacements_used =
            side_id == "own"
            and match.setup.replacements_used
            or match.setup
                .enemy_replacements_used,
        advanced = advanced,
    }
end

local function setup_hero_has_tag(hero, tag)
    return setup_list_has(hero and hero.tags or {}, tag)
end

local function setup_troop_type_value(name)
    local enum = rawget(_G, "TROOP_TYPE")
    if type(enum) == "table" and enum[name] ~= nil then
        return enum[name]
    end
    local fallback = {
        ttShield = 1,
        ttSpear = 2,
        ttBow = 3,
        ttCavalry = 4,
    }
    return fallback[name]
end

function Match_IsPassiveEligible(hero, passive)
    if type(hero) ~= "table" or type(passive) ~= "table" then
        return false
    end
    local eligibility_type = passive.eligibility_type
    if eligibility_type == "any" then
        return true
    end
    if eligibility_type == "melee" then
        return setup_hero_has_tag(hero, "melee")
    end
    if eligibility_type == "tag" then
        return setup_hero_has_tag(
            hero, passive.eligibility_value)
    end
    if eligibility_type == "troop_type" then
        return hero.troop_type
            == setup_troop_type_value(
                passive.eligibility_value)
    end
    return false
end

local function setup_matching_tag_count(hero, tags)
    local count = 0
    for index = 1, #(tags or {}) do
        if setup_hero_has_tag(hero, tags[index]) then
            count = count + 1
        end
    end
    return count
end

local function setup_has_roster_synergy(
        config, roster, hero_id, passive)
    if setup_list_has(passive.tags, "formation") then
        return true
    end
    if setup_list_has(passive.tags, "same_troop") then
        local hero = config.hero_by_id[hero_id]
        for index = 1, #roster do
            local other_id = roster[index]
            if other_id ~= hero_id
                    and config.hero_by_id[other_id].troop_type
                        == hero.troop_type then
                return true
            end
        end
    end
    if setup_list_has(passive.tags, "support") then
        return #roster > 1
    end
    return false
end

function Match_GetPassiveScore(
        match, roster, hero_id, passive_id)
    if type(match) ~= "table"
            or type(match.config) ~= "table"
            or type(roster) ~= "table" then
        return nil, "match_invalid"
    end
    local hero = match.config.hero_by_id[hero_id]
    local passive = match.config.passive_by_id[passive_id]
    if hero == nil then
        return nil, "hero_invalid"
    end
    if passive == nil then
        return nil, "passive_invalid"
    end
    if not Match_IsPassiveEligible(hero, passive) then
        return nil, "passive_ineligible"
    end
    local rules = match.config.rules
    local score = rules.passive_base_score
    score = score
        + setup_matching_tag_count(
            hero, passive.primary_tags)
            * rules.passive_primary_tag_score
    score = score
        + setup_matching_tag_count(
            hero, passive.secondary_tags)
            * rules.passive_secondary_tag_score
    score = score
        + setup_matching_tag_count(
            hero, passive.anti_tags)
            * rules.passive_anti_tag_score
    if setup_has_roster_synergy(
            match.config, roster, hero_id, passive) then
        score = score + rules.passive_synergy_score
    end
    return score, nil
end

local function setup_vector_less(left, right)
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

local function setup_best_assignment(
        match, roster, candidate_ids, fixed_assignments)
    local candidates = setup_list_copy(candidate_ids)
    table.sort(candidates)

    local used_passive_ids = {}
    local result = {}
    for hero_id, passive_id in pairs(
            fixed_assignments or {}) do
        if not setup_roster_has(roster, hero_id) then
            return nil, "assigned_hero_invalid"
        end
        if used_passive_ids[passive_id] then
            return nil, "assigned_passive_duplicate"
        end
        local candidate_found = false
        for index = 1, #candidates do
            if candidates[index] == passive_id then
                candidate_found = true
                break
            end
        end
        if not candidate_found then
            return nil, "assigned_passive_not_candidate"
        end
        local score = Match_GetPassiveScore(
            match, roster, hero_id, passive_id)
        if score == nil then
            return nil, "assigned_passive_ineligible"
        end
        used_passive_ids[passive_id] = true
        result[hero_id] = passive_id
    end

    local empty_heroes = {}
    for slot_index = 1, #roster do
        local hero_id = roster[slot_index]
        if result[hero_id] == nil then
            empty_heroes[#empty_heroes + 1] = hero_id
        end
    end
    if #candidates - (function()
            local count = 0
            for _ in pairs(used_passive_ids) do
                count = count + 1
            end
            return count
        end)() < #empty_heroes then
        return nil, "passive_candidates_insufficient"
    end

    local initially_used_mask = 0
    for candidate_index = 1, #candidates do
        if used_passive_ids[candidates[candidate_index]] then
            initially_used_mask = initially_used_mask
                | (1 << (candidate_index - 1))
        end
    end
    local memo = {}
    local function solve(hero_index, used_mask)
        if hero_index > #empty_heroes then
            return 0, {}
        end
        local memo_key =
            tostring(hero_index) .. ":" .. tostring(used_mask)
        local cached = memo[memo_key]
        if cached ~= nil then
            if cached.impossible then
                return nil, nil
            end
            return cached.score, setup_list_copy(cached.vector)
        end

        local hero_id = empty_heroes[hero_index]
        local best_score = nil
        local best_vector = nil
        for candidate_index = 1, #candidates do
            local bit = 1 << (candidate_index - 1)
            if (used_mask & bit) == 0 then
                local passive_id = candidates[candidate_index]
                local score = Match_GetPassiveScore(
                    match, roster, hero_id, passive_id)
                if score ~= nil then
                    local suffix_score, suffix_vector = solve(
                        hero_index + 1, used_mask | bit)
                    if suffix_score ~= nil then
                        local total_score = score + suffix_score
                        local vector = { passive_id }
                        for suffix_index = 1, #suffix_vector do
                            vector[#vector + 1] =
                                suffix_vector[suffix_index]
                        end
                        if best_score == nil
                                or total_score > best_score
                                or (total_score == best_score
                                    and setup_vector_less(
                                        vector, best_vector)) then
                            best_score = total_score
                            best_vector = vector
                        end
                    end
                end
            end
        end
        if best_score == nil then
            memo[memo_key] = { impossible = true }
            return nil, nil
        end
        memo[memo_key] = {
            score = best_score,
            vector = setup_list_copy(best_vector),
        }
        return best_score, best_vector
    end

    local best_score, best_vector =
        solve(1, initially_used_mask)
    if best_score == nil then
        return nil, "passive_complete_matching_missing"
    end
    for index = 1, #empty_heroes do
        result[empty_heroes[index]] = best_vector[index]
    end
    return result, best_score
end

local function setup_candidate_has_category(passive, category)
    return setup_list_has(passive.categories, category)
end

function Match_ValidatePassiveCandidateIds(
        match, roster, passive_ids)
    if type(match) ~= "table"
            or type(match.config) ~= "table"
            or type(roster) ~= "table"
            or type(passive_ids) ~= "table" then
        return false, "passive_candidate_invalid"
    end
    if #passive_ids ~= match.config.rules.passive_draw_count then
        return false, "passive_candidate_count"
    end
    local seen = {}
    local universal_count = 0
    local offense_count = 0
    local defense_count = 0
    local utility_count = 0
    local hard_count = 0
    for index = 1, #passive_ids do
        local passive_id = passive_ids[index]
        local passive = match.config.passive_by_id[passive_id]
        if passive == nil then
            return false, "passive_candidate_unknown"
        end
        if seen[passive_id] then
            return false, "passive_candidate_duplicate"
        end
        seen[passive_id] = true
        if passive.universal then
            universal_count = universal_count + 1
        end
        if setup_candidate_has_category(passive, "offense") then
            offense_count = offense_count + 1
        end
        if setup_candidate_has_category(passive, "defense") then
            defense_count = defense_count + 1
        end
        if setup_candidate_has_category(passive, "utility")
                or setup_list_has(passive.tags, "skill")
                or setup_list_has(passive.tags, "lone") then
            utility_count = utility_count + 1
        end
        if passive.hard_qualification then
            hard_count = hard_count + 1
        end
    end
    if universal_count < 4 then
        return false, "passive_candidate_universal"
    end
    if offense_count < 2 or offense_count > 4 then
        return false, "passive_candidate_offense"
    end
    if defense_count < 2 or defense_count > 4 then
        return false, "passive_candidate_defense"
    end
    if utility_count < 1 then
        return false, "passive_candidate_utility"
    end
    if hard_count > 4 then
        return false, "passive_candidate_hard_limit"
    end
    local assignment, assignment_error =
        setup_best_assignment(match, roster, passive_ids, {})
    if assignment == nil then
        return false, assignment_error
    end
    return true, nil
end

local function setup_normalize_favorites(match, favorite_ids)
    if favorite_ids == nil then
        return {}, nil
    end
    if type(favorite_ids) ~= "table" then
        return nil, "favorite_passive_invalid"
    end
    if #favorite_ids
            > match.config.rules.passive_favorite_slots then
        return nil, "favorite_passive_limit"
    end
    local result = {}
    local seen = {}
    for index = 1, #favorite_ids do
        local passive_id = favorite_ids[index]
        if not setup_is_integer(passive_id)
                or match.config.passive_by_id[passive_id] == nil then
            return nil, "favorite_passive_invalid"
        end
        if not seen[passive_id] then
            seen[passive_id] = true
            result[#result + 1] = passive_id
        end
    end
    return result, nil
end

local function setup_available_passive_ids(config, excluded_ids)
    local result = {}
    for index = 1, #config.passives do
        local passive_id = config.passives[index].id
        if not excluded_ids[passive_id] then
            result[#result + 1] = passive_id
        end
    end
    return result
end

local function setup_find_fallback_ids(
        match, roster, excluded_ids)
    local preferred = {}
    local other = {}
    for index = 1, #match.config.passives do
        local passive = match.config.passives[index]
        if not excluded_ids[passive.id] then
            if passive.fallback then
                preferred[#preferred + 1] = passive.id
            else
                other[#other + 1] = passive.id
            end
        end
    end
    table.sort(preferred)
    table.sort(other)
    for index = 1, #other do
        preferred[#preferred + 1] = other[index]
    end

    local draw_count = match.config.rules.passive_draw_count
    local chosen = {}
    local function search(source_index)
        if #chosen == draw_count then
            local valid = Match_ValidatePassiveCandidateIds(
                match, roster, chosen)
            if valid then
                return setup_list_copy(chosen)
            end
            return nil
        end
        local remaining_needed = draw_count - #chosen
        if #preferred - source_index + 1 < remaining_needed then
            return nil
        end
        for index = source_index, #preferred do
            chosen[#chosen + 1] = preferred[index]
            local result = search(index + 1)
            if result ~= nil then
                return result
            end
            chosen[#chosen] = nil
        end
        return nil
    end
    return search(1)
end

local function setup_generate_system_passives(
        match, side_id, favorite_ids)
    local favorite_set = {}
    for index = 1, #favorite_ids do
        favorite_set[favorite_ids[index]] = true
    end
    local available = setup_available_passive_ids(
        match.config, favorite_set)
    local roster = match.setup.rosters[side_id]
    local rng = side_id == "own"
        and match.rng.own_passive
        or match.rng.enemy_passive
    local attempt_limit = match.setup.passive_attempt_limit
    if not setup_is_integer(attempt_limit)
            or attempt_limit < 0 then
        attempt_limit =
            match.config.rules.passive_fallback_attempts
    end

    for _ = 1, attempt_limit do
        local sampled, sample_error = Match_RngSample(
            rng,
            available,
            match.config.rules.passive_draw_count)
        if sampled == nil then
            return nil, false, sample_error
        end
        local valid = Match_ValidatePassiveCandidateIds(
            match, roster, sampled)
        if valid then
            return sampled, false, nil
        end
    end

    local fallback = setup_find_fallback_ids(
        match, roster, favorite_set)
    if fallback == nil then
        return nil, true, "passive_fallback_unavailable"
    end
    return fallback, true, nil
end

local function setup_build_passives_in_place(
        match, favorite_ids)
    if match.setup.passive_candidates_built then
        return false, "passive_candidates_already_built"
    end
    local own_ids, own_fallback, own_error =
        setup_generate_system_passives(
            match, "own", favorite_ids)
    if own_ids == nil then
        return false, own_error
    end
    local enemy_ids, enemy_fallback, enemy_error =
        setup_generate_system_passives(
            match, "enemy", {})
    if enemy_ids == nil then
        return false, enemy_error
    end

    local own = match.setup.passive.own
    own.system_ids = own_ids
    own.favorite_ids = setup_list_copy(favorite_ids)
    own.candidate_ids = setup_list_copy(own_ids)
    for index = 1, #favorite_ids do
        own.candidate_ids[#own.candidate_ids + 1] =
            favorite_ids[index]
    end
    own.assignments = {}
    own.used_fallback = own_fallback

    local enemy = match.setup.passive.enemy
    enemy.system_ids = enemy_ids
    enemy.favorite_ids = {}
    enemy.candidate_ids = setup_list_copy(enemy_ids)
    enemy.assignments = {}
    enemy.used_fallback = enemy_fallback

    match.setup.passive_candidates_built = true
    setup_record_event(match, "setup.passive_candidates_built", {
        own_system_ids = own_ids,
        own_favorite_ids = favorite_ids,
        own_used_fallback = own_fallback,
        enemy_system_ids = enemy_ids,
        enemy_used_fallback = enemy_fallback,
    })
    return true, {
        own = Match_DeepCopy(own),
        enemy = Match_DeepCopy(enemy),
    }
end

function Match_SetupBuildPassiveCandidates(
        match, favorite_passive_ids)
    local phase_ok, phase_error =
        setup_validate_phase(match, "setup_passive")
    if not phase_ok then
        return false, phase_error
    end
    local favorites, favorite_error =
        setup_normalize_favorites(
            match, favorite_passive_ids)
    if favorites == nil then
        return false, favorite_error
    end
    if match.setup.passive_candidates_built then
        return false, "passive_candidates_already_built"
    end
    local working = Match_CloneForMutation(match)
    local build_ok, build_payload =
        setup_build_passives_in_place(working, favorites)
    if not build_ok then
        return false, build_payload
    end
    local committed, commit_error =
        setup_commit(match, working)
    if not committed then
        return false, commit_error
    end
    return true, build_payload
end

local function setup_candidate_contains(
        passive_state, passive_id)
    for index = 1, #passive_state.candidate_ids do
        if passive_state.candidate_ids[index] == passive_id then
            return true
        end
    end
    return false
end

function Match_SetupAssignPassive(
        match, hero_id, passive_id)
    local phase_ok, phase_error =
        setup_validate_phase(match, "setup_passive")
    if not phase_ok then
        return false, phase_error
    end
    if not match.setup.passive_candidates_built then
        return false, "passive_candidates_not_built"
    end
    if not setup_roster_has(
            match.setup.rosters.own, hero_id) then
        return false, "passive_hero_invalid"
    end
    local passive_state = match.setup.passive.own
    if not setup_candidate_contains(
            passive_state, passive_id) then
        return false, "passive_not_candidate"
    end
    local score = Match_GetPassiveScore(
        match,
        match.setup.rosters.own,
        hero_id,
        passive_id)
    if score == nil then
        return false, "passive_ineligible"
    end
    for assigned_hero_id, assigned_passive_id
            in pairs(passive_state.assignments) do
        if assigned_hero_id ~= hero_id
                and assigned_passive_id == passive_id then
            return false, "passive_already_assigned"
        end
    end

    local working = Match_CloneForMutation(match)
    working.setup.passive.own.assignments[hero_id] =
        passive_id
    setup_record_event(working, "setup.passive_assigned", {
        hero_id = hero_id,
        passive_id = passive_id,
        score = score,
    })
    local committed, commit_error =
        setup_commit(match, working)
    if not committed then
        return false, commit_error
    end
    return true, {
        hero_id = hero_id,
        passive_id = passive_id,
        score = score,
    }
end

local function setup_auto_assign_side_in_place(
        match, side_id)
    local passive_state = match.setup.passive[side_id]
    local assignments, assignment_score =
        setup_best_assignment(
            match,
            match.setup.rosters[side_id],
            passive_state.candidate_ids,
            passive_state.assignments)
    if assignments == nil then
        return false, assignment_score
    end
    passive_state.assignments = assignments
    return true, assignment_score
end

function Match_SetupAutoAssignPassives(match, side_id)
    local phase_ok, phase_error =
        setup_validate_phase(match, "setup_passive")
    if not phase_ok then
        return false, phase_error
    end
    if not match.setup.passive_candidates_built then
        return false, "passive_candidates_not_built"
    end
    local target_side = side_id or "own"
    if target_side ~= "own"
            and target_side ~= "enemy" then
        return false, "side_invalid"
    end
    local working = Match_CloneForMutation(match)
    local auto_ok, assignment_score =
        setup_auto_assign_side_in_place(
            working, target_side)
    if not auto_ok then
        return false, assignment_score
    end
    setup_record_event(working, "setup.passives_auto_assigned", {
        side = target_side,
        score = assignment_score,
        assignments =
            working.setup.passive[
                target_side].assignments,
    })
    local committed, commit_error =
        setup_commit(match, working)
    if not committed then
        return false, commit_error
    end
    return true, {
        score = assignment_score,
        assignments = Match_DeepCopy(
            match.setup.passive[
                target_side].assignments),
    }
end

local function setup_bind_passives_to_side(
        match, side_id)
    local side = match.sides[side_id]
    local assignments =
        match.setup.passive[side_id].assignments
    local assigned_count = 0
    for index = 1, #side.heroes do
        local hero = side.heroes[index]
        local passive_id = assignments[hero.hero_id]
        if passive_id == nil then
            return false,
                "passive_assignment_missing:" .. side_id
                    .. ":" .. tostring(hero.hero_id)
        end
        hero.passive_id = passive_id
        assigned_count = assigned_count + 1
    end
    return assigned_count
        == match.config.rules.roster_size, nil
end

function Match_SetupConfirmPassives(match)
    local phase_ok, phase_error =
        setup_validate_phase(match, "setup_passive")
    if not phase_ok then
        return false, phase_error
    end
    local working = Match_CloneForMutation(match)
    if not working.setup.passive_candidates_built then
        local build_ok, build_error =
            setup_build_passives_in_place(working, {})
        if not build_ok then
            return false, build_error
        end
    end
    local own_ok, own_score =
        setup_auto_assign_side_in_place(working, "own")
    if not own_ok then
        return false, own_score
    end
    local enemy_ok, enemy_score =
        setup_auto_assign_side_in_place(working, "enemy")
    if not enemy_ok then
        return false, enemy_score
    end
    local own_bound, own_bind_error =
        setup_bind_passives_to_side(working, "own")
    if not own_bound then
        return false, own_bind_error
    end
    local enemy_bound, enemy_bind_error =
        setup_bind_passives_to_side(working, "enemy")
    if not enemy_bound then
        return false, enemy_bind_error
    end
    working.setup.passive_confirmed = true
    working.phase = "scene_loading"
    working.phase_started_global_ms =
        working.global_elapsed_ms
    setup_record_event(working, "setup.passives_confirmed", {
        own_score = own_score,
        enemy_score = enemy_score,
        own_assignments =
            working.setup.passive.own.assignments,
        enemy_assignments =
            working.setup.passive.enemy.assignments,
    })
    local committed, commit_error =
        setup_commit(match, working)
    if not committed then
        return false, commit_error
    end
    return true, {
        phase = match.phase,
        own_assignments = Match_DeepCopy(
            match.setup.passive.own.assignments),
        enemy_assignments = Match_DeepCopy(
            match.setup.passive.enemy.assignments),
    }
end

print("[match_setup] deterministic roster and passive setup loaded")
