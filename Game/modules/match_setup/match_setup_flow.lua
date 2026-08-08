MatchSetup_State = MatchSetup_State or {
    current = nil,
    pending = nil,
    next_token = 0,
    last_error = "",
    scene_requested = false,
    metric_passives_shown = false,
}

local MATCH_SETUP_TICK_US = 50000

local function match_player_all_heroes()
    local result = {}
    for hero_id = 1, 15 do
        result[#result + 1] = hero_id
    end
    return result
end

local function match_player_all_passives()
    local result = {}
    for passive_id = 101, 116 do
        result[#result + 1] = passive_id
    end
    return result
end

local function match_player_filter_ids(
        values, minimum, maximum)
    local result = {}
    local seen = {}
    for index = 1, #(values or {}) do
        local value = values[index]
        if type(value) == "number"
                and value == math.floor(value)
                and value >= minimum
                and value <= maximum
                and not seen[value] then
            seen[value] = true
            result[#result + 1] = value
        end
    end
    return result
end

function MatchPlayer_DefaultProfile()
    return {
        local_id = "hero-defense-local",
        match_sequence = 0,
        unlocked_hero_ids = match_player_all_heroes(),
        unlocked_passive_ids = match_player_all_passives(),
        favorite_passive_ids = {},
        settings = {},
    }
end

function MatchPlayer_NormalizeProfile(profile)
    local result = type(profile) == "table"
        and profile
        or MatchPlayer_DefaultProfile()
    if type(result.local_id) ~= "string"
            or result.local_id == "" then
        result.local_id = "hero-defense-local"
    end
    if type(result.match_sequence) ~= "number"
            or result.match_sequence
                ~= math.floor(result.match_sequence)
            or result.match_sequence < 0 then
        result.match_sequence = 0
    end
    result.unlocked_hero_ids = match_player_filter_ids(
        result.unlocked_hero_ids, 1, 15)
    if #result.unlocked_hero_ids < 6 then
        result.unlocked_hero_ids =
            match_player_all_heroes()
    end
    result.unlocked_passive_ids = match_player_filter_ids(
        result.unlocked_passive_ids, 101, 116)
    if #result.unlocked_passive_ids == 0 then
        result.unlocked_passive_ids =
            match_player_all_passives()
    end

    local unlocked_passives = {}
    for index = 1, #result.unlocked_passive_ids do
        unlocked_passives[
            result.unlocked_passive_ids[index]] = true
    end
    local favorites = match_player_filter_ids(
        result.favorite_passive_ids, 101, 116)
    result.favorite_passive_ids = {}
    for index = 1, #favorites do
        if #result.favorite_passive_ids >= 2 then
            break
        end
        if unlocked_passives[favorites[index]] then
            result.favorite_passive_ids[
                #result.favorite_passive_ids + 1] =
                favorites[index]
        end
    end
    if type(result.settings) ~= "table" then
        result.settings = {}
    end
    return result
end

if Profile_RegisterSaved ~= nil then
    Profile_RegisterSaved("match_player", {
        version = 1,
        default = MatchPlayer_DefaultProfile,
        migrate = function(old)
            return MatchPlayer_NormalizeProfile(old)
        end,
    })
end

local function match_setup_close_panel()
    if WndMatchSetup_Close ~= nil then
        WndMatchSetup_Close()
    end
end

local function match_setup_fail(error_code)
    MatchSetup_State.last_error =
        tostring(error_code or "match_setup_failed")
    MatchSetup_State.current = nil
    MatchSetup_State.pending = nil
    MatchSetup_State.scene_requested = false
    MatchSetup_State.metric_passives_shown =
        false
    match_setup_close_panel()
    print("[match_setup_flow] error="
        .. MatchSetup_State.last_error)
    if MainMenu_ShowError ~= nil then
        MainMenu_ShowError(MatchSetup_State.last_error)
    end
    if MainMenu_Open ~= nil then
        MainMenu_Open()
    end
    return false, MatchSetup_State.last_error
end

local function match_setup_phase_total_ms(match)
    if match == nil or match.config == nil then
        return 0
    end
    if match.phase == "setup_roster" then
        return match.config.rules.roster_setup_ms
    end
    if match.phase == "setup_passive" then
        return match.config.rules.passive_setup_ms
    end
    return 0
end

local function match_setup_note_passive_candidates(
        match)
    if not MatchSetup_State
            .metric_passives_shown then
        local candidate_ids =
            match.setup.passive.own
                .candidate_ids or {}
        for index = 1, #candidate_ids do
            if Metric_OnCardShown ~= nil then
                Metric_OnCardShown(
                    candidate_ids[index])
            end
        end
        MatchSetup_State
            .metric_passives_shown = true
    end
end

local function match_setup_ensure_passive_candidates()
    local match = MatchSetup_State.current
    if match == nil
            or match.phase ~= "setup_passive" then
        return true
    end
    if match.setup.passive_candidates_built then
        match_setup_note_passive_candidates(match)
        return true
    end
    local profile = MatchSetup_GetProfile()
    local built, build_error =
        Match_SetupBuildPassiveCandidates(
            match,
            profile.favorite_passive_ids)
    if not built then
        return false, build_error
    end
    match_setup_note_passive_candidates(match)
    return true
end

function MatchSetup_GetLastError()
    return MatchSetup_State.last_error
end

function MatchSetup_GetCurrent()
    return MatchSetup_State.current
end

function MatchSetup_IsActive()
    return MatchSetup_State.current ~= nil
end

function MatchSetup_GetProfile()
    local profile = Profile_Get ~= nil
        and Profile_Get("match_player")
        or MatchPlayer_DefaultProfile()
    return MatchPlayer_NormalizeProfile(profile)
end

function MatchSetup_GetSnapshot()
    local match = MatchSetup_State.current
    if match == nil then
        return nil, "match_setup_missing"
    end
    local snapshot, snapshot_error =
        Match_GetSnapshot(match, "own")
    if snapshot == nil then
        return nil, snapshot_error
    end
    local phase_total_ms =
        match_setup_phase_total_ms(match)
    local phase_elapsed_ms = math.max(
        0,
        match.global_elapsed_ms
            - match.phase_started_global_ms)
    snapshot.phase_total_ms = phase_total_ms
    snapshot.phase_elapsed_ms =
        phase_elapsed_ms
    snapshot.phase_remaining_ms = math.max(
        0, phase_total_ms - phase_elapsed_ms)
    snapshot.scene_requested =
        MatchSetup_State.scene_requested
    return snapshot, nil
end

function MatchSetup_CreateFromProfile(
        profile, persist_callback)
    profile = MatchPlayer_NormalizeProfile(profile)
    profile.match_sequence = profile.match_sequence + 1
    if persist_callback ~= nil then
        local persisted, persist_error = pcall(
            persist_callback, profile)
        if not persisted then
            return nil,
                "match_sequence_save_failed:"
                    .. tostring(persist_error)
        end
    end

    local seed, seed_error = Match_SeedFromProfile(
        profile.local_id, profile.match_sequence)
    if seed == nil then
        return nil, seed_error
    end
    local match, create_error = Match_Create(
        seed, profile.unlocked_hero_ids)
    if match == nil then
        return nil, create_error
    end
    local draw_ok, draw_error =
        Match_SetupDrawRosters(match)
    if not draw_ok then
        return nil, draw_error
    end
    return match, nil
end

function MatchSetup_Begin()
    if MatchSetup_State.current ~= nil
            or MatchSetup_State.pending ~= nil then
        return false, "match_setup_already_active"
    end
    local profile = MatchSetup_GetProfile()
    local match, create_error =
        MatchSetup_CreateFromProfile(
            profile,
            function()
                if Profile_SaveKey ~= nil then
                    Profile_SaveKey("match_player")
                end
            end)
    if match == nil then
        return match_setup_fail(create_error)
    end
    local bot_ok, bot_error =
        Match_BotPrepareRoster(match)
    if not bot_ok then
        return match_setup_fail(bot_error)
    end
    MatchSetup_State.current = match
    MatchSetup_State.last_error = ""
    MatchSetup_State.scene_requested = false
    MatchSetup_State.metric_passives_shown =
        false
    return true, MatchSetup_GetSnapshot()
end

function MatchSetup_GetReplacementCandidates(
        slot_index)
    local match = MatchSetup_State.current
    if match == nil then
        return nil, "match_setup_missing"
    end
    return Match_GetReplacementCandidates(
        match, "own", slot_index)
end

function MatchSetup_ReplaceHero(
        slot_index, incoming_hero_id)
    local match = MatchSetup_State.current
    if match == nil then
        return false, "match_setup_missing"
    end
    local replaced, replace_payload =
        Match_SetupReplaceHero(
            match,
            slot_index,
            incoming_hero_id)
    if not replaced then
        return false, replace_payload
    end
    local ensured, ensure_error =
        match_setup_ensure_passive_candidates()
    if not ensured then
        return false, ensure_error
    end
    return true, replace_payload
end

function MatchSetup_ConfirmRoster()
    local match = MatchSetup_State.current
    if match == nil then
        return false, "match_setup_missing"
    end
    local confirmed, confirm_payload =
        Match_SetupConfirmRoster(match)
    if not confirmed then
        return false, confirm_payload
    end
    local ensured, ensure_error =
        match_setup_ensure_passive_candidates()
    if not ensured then
        return false, ensure_error
    end
    return true, confirm_payload
end

function MatchSetup_BuildPassiveCandidates(
        favorite_passive_ids)
    local match = MatchSetup_State.current
    if match == nil then
        return false, "match_setup_missing"
    end
    if match.setup.passive_candidates_built then
        return true, Match_DeepCopy(
            match.setup.passive.own)
    end
    local favorites = favorite_passive_ids
    if favorites == nil then
        favorites =
            MatchSetup_GetProfile()
                .favorite_passive_ids
    end
    local built, build_result =
        Match_SetupBuildPassiveCandidates(
            match, favorites)
    if not built then
        return false, build_result
    end
    match_setup_ensure_passive_candidates()
    return true, build_result
end

function MatchSetup_GetPassiveCandidates(hero_id)
    local match = MatchSetup_State.current
    if match == nil then
        return nil, "match_setup_missing"
    end
    if match.phase ~= "setup_passive"
            or not match.setup
                .passive_candidates_built then
        return nil,
            "passive_candidates_not_built"
    end
    local roster =
        match.setup.rosters.own
    local passive_state =
        match.setup.passive.own
    local rows = {}
    for index = 1,
            #passive_state.candidate_ids do
        local passive_id =
            passive_state.candidate_ids[index]
        local passive =
            match.config.passive_by_id[
                passive_id]
        local score =
            Match_GetPassiveScore(
                match,
                roster,
                hero_id,
                passive_id)
        if score ~= nil and passive ~= nil then
            rows[#rows + 1] = {
                id = passive_id,
                passive_id = passive_id,
                name = passive.name,
                description =
                    passive.description,
                score = score,
                favorite = false,
                recommended = false,
                assigned_hero_id = 0,
            }
        end
    end
    local favorite_set = {}
    for index = 1,
            #passive_state.favorite_ids do
        favorite_set[
            passive_state.favorite_ids[index]] =
            true
    end
    for assigned_hero_id, passive_id
            in pairs(
                passive_state.assignments) do
        for index = 1, #rows do
            if rows[index].passive_id
                    == passive_id then
                rows[index]
                    .assigned_hero_id =
                    assigned_hero_id
            end
        end
    end
    table.sort(
        rows,
        function(left, right)
            if left.score ~= right.score then
                return left.score
                    > right.score
            end
            return left.passive_id
                < right.passive_id
        end)
    for index = 1, #rows do
        rows[index].favorite =
            favorite_set[
                rows[index].passive_id]
                == true
        rows[index].recommended =
            index <= 3
    end
    return rows, nil
end

function MatchSetup_AssignPassive(
        hero_id, passive_id)
    local match = MatchSetup_State.current
    if match == nil then
        return false, "match_setup_missing"
    end
    local assigned, assign_result =
        Match_SetupAssignPassive(
            match, hero_id, passive_id)
    if assigned
            and Metric_OnCardPicked ~= nil then
        Metric_OnCardPicked(passive_id)
    end
    return assigned, assign_result
end

function MatchSetup_AutoAssignPassives()
    local match = MatchSetup_State.current
    if match == nil then
        return false, "match_setup_missing"
    end
    local ensured, ensure_error =
        match_setup_ensure_passive_candidates()
    if not ensured then
        return false, ensure_error
    end
    local before = {}
    for _, passive_id in pairs(
            match.setup.passive.own
                .assignments or {}) do
        before[passive_id] = true
    end
    local assigned, assign_result =
        Match_SetupAutoAssignPassives(
            match, "own")
    if assigned
            and Metric_OnCardPicked ~= nil then
        for _, passive_id in pairs(
                match.setup.passive.own
                    .assignments or {}) do
            if not before[passive_id] then
                Metric_OnCardPicked(
                    passive_id)
            end
        end
    end
    return assigned, assign_result
end

function MatchSetup_PublishPending(match)
    if type(match) ~= "table"
            or match ~= MatchSetup_State.current then
        return false, "pending_match_invalid"
    end
    if match.phase ~= "scene_loading"
            or not match.setup.passive_confirmed then
        return false, "pending_match_not_ready"
    end
    if MatchSetup_State.pending ~= nil then
        return false, "pending_already_exists"
    end
    MatchSetup_State.next_token =
        MatchSetup_State.next_token + 1
    local snapshot, snapshot_error =
        Match_GetSnapshot(match, "own")
    if snapshot == nil then
        return false, snapshot_error
    end
    local pending = {
        token = MatchSetup_State.next_token,
        match = match,
        snapshot = snapshot,
    }
    MatchSetup_State.pending = pending
    return true, {
        token = pending.token,
        snapshot = Match_DeepCopy(
            pending.snapshot),
    }
end

function MatchSetup_ConfirmPassives()
    local match = MatchSetup_State.current
    if match == nil then
        return false, "match_setup_missing"
    end
    local confirmed, confirm_error =
        Match_SetupConfirmPassives(match)
    if not confirmed then
        return false, confirm_error
    end
    return MatchSetup_PublishPending(match)
end

function MatchSetup_RequestScene()
    local match = MatchSetup_State.current
    if match == nil then
        return false, "match_setup_missing"
    end
    if match.phase ~= "scene_loading" then
        return false, "scene_not_ready"
    end
    if MatchSetup_State.pending == nil then
        local published, publish_error =
            MatchSetup_PublishPending(match)
        if not published then
            return false, publish_error
        end
    end
    if MatchSetup_State.scene_requested then
        return true, {
            token =
                MatchSetup_State.pending.token,
        }
    end
    local bridge = CS
        and CS.HeroDefense
        and CS.HeroDefense.Lua
        and CS.HeroDefense.Lua.LuaBridge
        or nil
    if bridge == nil then
        return match_setup_fail(
            "scene_bridge_missing")
    end
    MatchSetup_State.scene_requested = true
    if MainMenu_Close ~= nil then
        MainMenu_Close()
    end
    match_setup_close_panel()
    local loaded, load_error = pcall(
        bridge.LoadContentScene,
        "GameScene")
    if not loaded then
        return match_setup_fail(
            "scene_load_failed:"
                .. tostring(load_error))
    end
    return true, {
        token = MatchSetup_State.pending.token,
    }
end

function MatchSetup_ConsumePending(token)
    local pending = MatchSetup_State.pending
    if type(pending) ~= "table" then
        return false, "pending_missing"
    end
    if type(token) ~= "number"
            or token ~= math.floor(token)
            or token ~= pending.token then
        return false, "pending_token_invalid"
    end
    MatchSetup_State.pending = nil
    MatchSetup_State.current = nil
    MatchSetup_State.scene_requested = false
    MatchSetup_State.metric_passives_shown =
        false
    return true, pending
end

function MatchSetup_OnFrame(tick_us)
    local match = MatchSetup_State.current
    if match == nil then
        return true
    end
    if tick_us ~= MATCH_SETUP_TICK_US then
        return match_setup_fail(
            "logic_tick_mismatch")
    end
    local stepped, step_error =
        Match_Step(
            match,
            MATCH_SETUP_TICK_US / 1000)
    if not stepped then
        return match_setup_fail(step_error)
    end
    local ensured, ensure_error =
        match_setup_ensure_passive_candidates()
    if not ensured then
        return match_setup_fail(ensure_error)
    end
    local snapshot, snapshot_error =
        MatchSetup_GetSnapshot()
    if snapshot == nil then
        return match_setup_fail(snapshot_error)
    end
    if WndMatchSetup_OnFrame ~= nil then
        WndMatchSetup_OnFrame(snapshot)
    end
    if match.phase == "scene_loading"
            and not MatchSetup_State
                .scene_requested then
        local requested, request_error =
            MatchSetup_RequestScene()
        if not requested then
            return match_setup_fail(
                request_error)
        end
    end
    return true
end

function MatchSetup_Abort(error_code)
    return match_setup_fail(
        error_code or "aborted")
end

print("[match_setup_flow] profile, setup UI, and scene handoff loaded")
