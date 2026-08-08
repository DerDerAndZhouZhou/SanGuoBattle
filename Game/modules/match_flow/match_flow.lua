MatchFlow_State = MatchFlow_State or {
    active = false,
    current = nil,
    pending_token = 0,
    viewer_side = "own",
    prepared_round = 0,
    result_published = false,
    last_result = nil,
    last_error = "",
    retreat_feedback = nil,
}

local MATCH_FLOW_TICK_US = 50000

local function match_flow_close_hud()
    if BattleHud_Close ~= nil then
        pcall(BattleHud_Close)
    end
end

local function match_flow_fail(error_code)
    local stable =
        tostring(error_code or "match_flow_failed")
    MatchFlow_State.last_error = stable
    MatchFlow_State.active = false
    MatchFlow_State.current = nil
    MatchFlow_State.prepared_round = 0
    MatchFlow_State.result_published = false
    if MatchInput_Reset ~= nil then
        MatchInput_Reset()
    end
    if MatchView_Destroy ~= nil then
        MatchView_Destroy()
    end
    if Metric_ResetMatch ~= nil then
        Metric_ResetMatch()
    end
    match_flow_close_hud()
    print("[match_flow] failed=" .. stable)
    return false, stable
end

local function match_flow_snapshot()
    if type(MatchFlow_State.current)
            ~= "table" then
        return nil, "match_flow_missing"
    end
    return Match_GetSnapshot(
        MatchFlow_State.current,
        MatchFlow_State.viewer_side)
end

local function match_flow_prepare_bot()
    local match = MatchFlow_State.current
    if type(match) ~= "table"
            or match.phase ~= "round_prep"
            or MatchFlow_State.prepared_round
                == match.round_index then
        return true
    end
    local prepared, prepare_result =
        Match_BotPrepareRound(
            match, "enemy")
    if not prepared then
        return false, prepare_result
    end
    MatchFlow_State.prepared_round =
        match.round_index
    return true
end

local function match_flow_refresh_view(tick_us)
    local match = MatchFlow_State.current
    local events, event_error =
        Match_GetEventTrace(
            match,
            MatchView_State ~= nil
                and MatchView_State
                    .last_event_seq
                or 0)
    if events == nil then
        return false, event_error
    end
    local consumed, consume_error =
        MatchView_ConsumeEvents(
            match, events)
    if not consumed then
        return false, consume_error
    end
    local snapshot, snapshot_error =
        match_flow_snapshot()
    if snapshot == nil then
        return false, snapshot_error
    end
    local projected, project_error =
        MatchView_Project(
            match, snapshot)
    if not projected then
        return false, project_error
    end
    MatchView_OnFrame(
        tick_us,
        snapshot.round_elapsed_ms)
    if BattleHud_OnMatchFrame ~= nil then
        BattleHud_OnMatchFrame(snapshot)
    end
    return true, snapshot
end

local function match_flow_publish_result()
    local match = MatchFlow_State.current
    if match == nil
            or match.phase ~= "match_end"
            or MatchFlow_State
                .result_published then
        return
    end
    MatchFlow_State.result_published = true
    MatchFlow_State.last_result =
        Match_DeepCopy(match.result)
    MatchInput_Reset()
    if Metric_OnMatchSettle ~= nil then
        Metric_OnMatchSettle(match)
    end
    if BattleResult_OpenMatch ~= nil then
        local events =
            Match_GetEventTrace(match)
        local final_snapshot =
            Match_GetSnapshot(
                match,
                MatchFlow_State.viewer_side)
        BattleResult_OpenMatch(
            MatchFlow_State.last_result,
            events,
            final_snapshot)
    end
end

function MatchFlow_IsActive()
    return MatchFlow_State.active == true
end

function MatchFlow_GetCurrent()
    return MatchFlow_State.current
end

function MatchFlow_GetSnapshot()
    return match_flow_snapshot()
end

function MatchFlow_GetEvents()
    local match = MatchFlow_State.current
    if type(match) ~= "table" then
        return nil, "match_flow_missing"
    end
    return Match_GetEventTrace(match)
end

function MatchFlow_GetLastError()
    return MatchFlow_State.last_error
end

function MatchFlow_OnRetreatInput(
        submitted, held_ms, error_code)
    MatchFlow_State.retreat_feedback = {
        submitted = submitted == true,
        held_ms = held_ms or 0,
        error = error_code or "",
    }
    if BattleHud_OnRetreatFeedback ~= nil then
        BattleHud_OnRetreatFeedback(
            MatchFlow_State.retreat_feedback)
    end
end

function MatchFlow_RequestReady()
    local match = MatchFlow_State.current
    if type(match) ~= "table" then
        return false, "match_flow_missing"
    end
    local ready, ready_result =
        Match_RequestReady(match, "own")
    if not ready then
        return false, ready_result
    end
    local snapshot, snapshot_error =
        match_flow_snapshot()
    if snapshot == nil then
        return false, snapshot_error
    end
    return true, ready_result, snapshot
end

function MatchFlow_AssignOrReplaceHero(
        slot_index, hero_id)
    local match = MatchFlow_State.current
    if type(match) ~= "table" then
        return false, "match_flow_missing"
    end
    if match.phase ~= "round_prep" then
        return false, "phase_not_round_prep"
    end
    local slot =
        match.sides.own
            .slots[slot_index]
    if slot == nil then
        return false, "slot_invalid"
    end
    local changed
    local change_result
    if slot.hero_id == 0 then
        changed, change_result =
            Match_AssignHero(
                match,
                "own",
                slot_index,
                hero_id,
                0)
        if changed then
            local filled, fill_error =
                Match_AdjustTroops(
                    match,
                    "own",
                    0,
                    "all_max")
            if not filled then
                return false, fill_error
            end
        end
    else
        changed, change_result =
            Match_ReplaceHero(
                match,
                "own",
                slot_index,
                hero_id)
    end
    if not changed then
        return false, change_result
    end
    local snapshot, snapshot_error =
        match_flow_snapshot()
    if snapshot == nil then
        return false, snapshot_error
    end
    return true, change_result, snapshot
end

function MatchFlow_AdjustTroops(
        slot_index, action)
    local match = MatchFlow_State.current
    if type(match) ~= "table" then
        return false, "match_flow_missing"
    end
    local adjusted, adjust_result =
        Match_AdjustTroops(
            match,
            "own",
            slot_index or 0,
            action)
    if not adjusted then
        return false, adjust_result
    end
    local snapshot, snapshot_error =
        match_flow_snapshot()
    if snapshot == nil then
        return false, snapshot_error
    end
    return true, adjust_result, snapshot
end

function MatchFlow_SetFormation(formation_id)
    local match = MatchFlow_State.current
    if type(match) ~= "table" then
        return false, "match_flow_missing"
    end
    local formed, formation_result =
        Match_SetFormation(
            match,
            "own",
            formation_id)
    if not formed then
        return false, formation_result
    end
    local snapshot, snapshot_error =
        match_flow_snapshot()
    if snapshot == nil then
        return false, snapshot_error
    end
    return true, formation_result, snapshot
end

function MatchFlow_ForceReady()
    local match = MatchFlow_State.current
    if type(match) ~= "table" then
        return false, "match_flow_missing"
    end
    if match.phase ~= "round_prep" then
        return false, "phase_not_round_prep"
    end
    return MatchFlow_RequestReady()
end

function MatchFlow_AdvanceTicks(tick_count)
    if type(tick_count) ~= "number"
            or tick_count ~= math.floor(tick_count)
            or tick_count < 1
            or tick_count > 2000 then
        return false, "tick_count_invalid"
    end
    for _ = 1, tick_count do
        local match =
            MatchFlow_State.current
        if not MatchFlow_IsActive()
                or type(match) ~= "table" then
            return false, "match_flow_missing"
        end
        if match.phase == "match_end" then
            break
        end
        MatchInput_OnFrame(
            MATCH_FLOW_TICK_US)
        local bot_ready, bot_error =
            match_flow_prepare_bot()
        if not bot_ready then
            return false, bot_error
        end
        if match.phase == "round_combat"
                and Match_BotCombatTick
                    ~= nil then
            local bot_ok, bot_tick_error =
                Match_BotCombatTick(match)
            if not bot_ok then
                return false, bot_tick_error
            end
        end
        local stepped, step_error =
            Match_Step(
                match,
                MATCH_FLOW_TICK_US / 1000)
        if not stepped then
            return false, step_error
        end
        bot_ready, bot_error =
            match_flow_prepare_bot()
        if not bot_ready then
            return false, bot_error
        end
    end
    local snapshot, snapshot_error =
        match_flow_snapshot()
    if snapshot == nil then
        return false, snapshot_error
    end
    if MatchView_Synchronize ~= nil then
        local synchronized, sync_error =
            MatchView_Synchronize(
                MatchFlow_State.current,
                snapshot)
        if not synchronized then
            return false, sync_error
        end
    end
    if BattleHud_OnMatchFrame ~= nil then
        BattleHud_OnMatchFrame(snapshot)
    end
    match_flow_publish_result()
    return true, snapshot
end

function MatchFlow_RequestRetreatNow()
    local match = MatchFlow_State.current
    if type(match) ~= "table" then
        return false, "match_flow_missing"
    end
    return Match_RequestRetreat(
        match,
        "own",
        match.config.rules.retreat_hold_ms)
end

function MatchFlow_ReturnToMenu()
    if BattleResult_Close ~= nil then
        BattleResult_Close()
    end
    if BattleHud_ClosePopup ~= nil then
        BattleHud_ClosePopup()
    end
    match_flow_close_hud()
    local loader = CS
        and CS.HeroDefense
        and CS.HeroDefense.Core
        and CS.HeroDefense.Core.SceneLoader
        and CS.HeroDefense.Core.SceneLoader.Instance
        or nil
    if loader == nil then
        return false, "scene_loader_missing"
    end
    loader:LoadContentScene("MainScene")
    return true
end

function Battle_OnSceneReady(level_id)
    if MatchFlow_State.active then
        return false, "match_flow_already_active"
    end
    if level_id ~= 1 then
        return match_flow_fail(
            "level_id_invalid")
    end
    local pending = MatchSetup_State
        and MatchSetup_State.pending
        or nil
    if type(pending) ~= "table" then
        return match_flow_fail(
            "pending_missing")
    end
    local consumed, pending_result =
        MatchSetup_ConsumePending(
            pending.token)
    if not consumed then
        return match_flow_fail(
            pending_result)
    end
    local match = pending_result.match
    if type(match) ~= "table"
            or type(match.config) ~= "table"
            or type(match.config.grid)
                ~= "table" then
        return match_flow_fail(
            "pending_match_invalid")
    end
    if match.config.level.id ~= 1 then
        return match_flow_fail(
            "match_level_invalid")
    end
    if match.config.grid.id ~= 3 then
        return match_flow_fail(
            "match_grid_invalid")
    end
    if match.phase ~= "scene_loading" then
        return match_flow_fail(
            "match_phase_invalid")
    end

    MatchFlow_State.active = true
    MatchFlow_State.current = match
    MatchFlow_State.pending_token =
        pending_result.token
    MatchFlow_State.viewer_side = "own"
    MatchFlow_State.prepared_round = 0
    MatchFlow_State.result_published = false
    MatchFlow_State.last_result = nil
    MatchFlow_State.last_error = ""
    MatchFlow_State.retreat_feedback = nil
    MatchInput_Reset()

    local event_cursor = match.event_seq
    local began, begin_result =
        Match_BeginRound(match)
    if not began then
        return match_flow_fail(begin_result)
    end
    local bot_ready, bot_error =
        match_flow_prepare_bot()
    if not bot_ready then
        return match_flow_fail(bot_error)
    end
    local view_created, view_error =
        MatchView_Create(
            match,
            MatchFlow_State.viewer_side,
            event_cursor)
    if not view_created then
        return match_flow_fail(view_error)
    end
    local refreshed, refresh_result =
        match_flow_refresh_view(0)
    if not refreshed then
        return match_flow_fail(refresh_result)
    end
    if BattleHud_Open ~= nil then
        BattleHud_Open()
    end
    if BattleHud_OnMatchFrame ~= nil then
        BattleHud_OnMatchFrame(
            refresh_result)
    end
    if Metric_OnMatchStart ~= nil then
        Metric_OnMatchStart(match)
    end
    print(
        "[match_flow] scene ready round="
            .. tostring(match.round_index)
            .. " phase="
            .. tostring(match.phase))
    return true, refresh_result
end

function Battle_OnSceneExit()
    local match = MatchFlow_State.current
    if type(match) == "table"
            and match.result ~= nil then
        MatchFlow_State.last_result =
            Match_DeepCopy(match.result)
    end
    MatchFlow_State.active = false
    MatchFlow_State.current = nil
    MatchFlow_State.prepared_round = 0
    MatchFlow_State.result_published = false
    MatchInput_Reset()
    MatchView_Destroy()
    match_flow_close_hud()
    if Metric_ResetMatch ~= nil then
        Metric_ResetMatch()
    end
    return true
end

function MatchFlow_OnFrame(tick_us)
    if not MatchFlow_IsActive() then
        return true
    end
    if tick_us ~= MATCH_FLOW_TICK_US then
        return match_flow_fail(
            "logic_tick_mismatch")
    end
    local match = MatchFlow_State.current
    if type(match) ~= "table" then
        return match_flow_fail(
            "match_flow_missing")
    end
    MatchInput_OnFrame(tick_us)
    if match.phase == "match_end" then
        local refreshed, refresh_error =
            match_flow_refresh_view(tick_us)
        if not refreshed then
            return match_flow_fail(refresh_error)
        end
        match_flow_publish_result()
        return true
    end

    local bot_ready, bot_error =
        match_flow_prepare_bot()
    if not bot_ready then
        return match_flow_fail(bot_error)
    end
    if match.phase == "round_combat"
            and Match_BotCombatTick ~= nil then
        local bot_ok, bot_tick_error =
            Match_BotCombatTick(match)
        if not bot_ok then
            return match_flow_fail(
                bot_tick_error)
        end
    end
    local stepped, step_error =
        Match_Step(
            match,
            MATCH_FLOW_TICK_US / 1000)
    if not stepped then
        return match_flow_fail(step_error)
    end
    bot_ready, bot_error =
        match_flow_prepare_bot()
    if not bot_ready then
        return match_flow_fail(bot_error)
    end
    local refreshed, refresh_error =
        match_flow_refresh_view(tick_us)
    if not refreshed then
        return match_flow_fail(refresh_error)
    end
    match_flow_publish_result()
    return true
end

print("[match_flow] authoritative scene route loaded")
