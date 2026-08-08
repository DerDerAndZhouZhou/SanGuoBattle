MatchInput_State = MatchInput_State or {
    retreat_pressed = false,
    retreat_elapsed_us = 0,
    last_held_ms = 0,
    last_error = "",
}

local MATCH_INPUT_RETREAT_HOLD_MS = 600

function MatchInput_Reset()
    MatchInput_State.retreat_pressed = false
    MatchInput_State.retreat_elapsed_us = 0
    MatchInput_State.last_held_ms = 0
    MatchInput_State.last_error = ""
end

function MatchInput_OnFrame(tick_us)
    if MatchInput_State.retreat_pressed then
        MatchInput_State.retreat_elapsed_us =
            MatchInput_State.retreat_elapsed_us
                + tick_us
    end
    return true
end

function MatchInput_RetreatDown(sender)
    local match = MatchFlow_GetCurrent ~= nil
        and MatchFlow_GetCurrent()
        or nil
    if type(match) ~= "table"
            or match.phase ~= "round_combat" then
        MatchInput_State.last_error =
            "phase_not_round_combat"
        return false,
            MatchInput_State.last_error
    end
    MatchInput_State.retreat_pressed = true
    MatchInput_State.retreat_elapsed_us = 0
    MatchInput_State.last_held_ms = 0
    MatchInput_State.last_error = ""
    return true
end

local function match_input_finish(
        submit, error_code)
    local held_ms = math.floor(
        MatchInput_State.retreat_elapsed_us
            / 1000)
    MatchInput_State.retreat_pressed = false
    MatchInput_State.retreat_elapsed_us = 0
    MatchInput_State.last_held_ms = held_ms
    MatchInput_State.last_error =
        error_code or ""
    if MatchFlow_OnRetreatInput ~= nil then
        MatchFlow_OnRetreatInput(
            submit, held_ms, error_code)
    end
    return held_ms
end

function MatchInput_RetreatUp(sender)
    if not MatchInput_State.retreat_pressed then
        return false, "retreat_not_pressed"
    end
    local held_ms = math.floor(
        MatchInput_State.retreat_elapsed_us
            / 1000)
    if held_ms < MATCH_INPUT_RETREAT_HOLD_MS then
        match_input_finish(
            false, "retreat_hold_incomplete")
        return false, "retreat_hold_incomplete"
    end
    local match = MatchFlow_GetCurrent ~= nil
        and MatchFlow_GetCurrent()
        or nil
    if type(match) ~= "table" then
        match_input_finish(
            false, "match_flow_missing")
        return false, "match_flow_missing"
    end
    local requested, request_result =
        Match_RequestRetreat(
            match, "own", held_ms)
    if not requested then
        match_input_finish(
            false, request_result)
        return false, request_result
    end
    match_input_finish(true, nil)
    return true, request_result
end

function MatchInput_RetreatCancel(sender)
    if not MatchInput_State.retreat_pressed then
        return true
    end
    match_input_finish(
        false, "retreat_cancelled")
    return true
end

function MatchInput_GetRetreatProgress()
    return math.min(
        1,
        MatchInput_State.retreat_elapsed_us
            / (MATCH_INPUT_RETREAT_HOLD_MS
                * 1000))
end

print("[match_input] unscaled press bridge receiver loaded")
