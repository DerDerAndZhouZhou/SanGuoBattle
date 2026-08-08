Metric_State = Metric_State or {
    pick_rate = {},
    win_rate = {},
    current_deck_signature = "",
    current_match_started = false,
    current_match_settled = false,
    initialized = false,
}

local function metric_get_int(key, default_value)
    if Save_GetInt == nil then
        return default_value or 0
    end
    return Save_GetInt(key, default_value or 0)
end

local function metric_set_int(key, value)
    if Save_SetInt ~= nil then
        Save_SetInt(key, math.floor(value or 0))
    end
end

local function metric_get_string(key, default_value)
    if Save_GetString == nil then
        return default_value or ""
    end
    return Save_GetString(key, default_value or "")
end

local function metric_set_string(key, value)
    if Save_SetString ~= nil then
        Save_SetString(key, tostring(value or ""))
    end
end

local function metric_today()
    if os == nil or os.date == nil then
        return ""
    end
    return os.date("%Y-%m-%d")
end

local function metric_day_number(value)
    if os == nil or os.time == nil then
        return nil
    end
    local year, month, day =
        string.match(
            tostring(value or ""),
            "^(%d%d%d%d)%-(%d%d)%-(%d%d)$")
    if year == nil then
        return nil
    end
    local timestamp = os.time({
        year = tonumber(year),
        month = tonumber(month),
        day = tonumber(day),
        hour = 12,
    })
    if timestamp == nil then
        return nil
    end
    return math.floor(timestamp / 86400)
end

local function metric_pick_record(card_id)
    local key = tostring(card_id)
    local record = Metric_State.pick_rate[key]
    if record == nil then
        record = {
            shown = metric_get_int(
                "metric.pick." .. key .. ".shown", 0),
            picked = metric_get_int(
                "metric.pick." .. key .. ".picked", 0),
        }
        Metric_State.pick_rate[key] = record
    end
    return record, key
end

local function metric_win_record(signature)
    local key = tostring(signature or "empty")
    local record = Metric_State.win_rate[key]
    if record == nil then
        record = {
            runs = metric_get_int(
                "metric.win." .. key .. ".runs", 0),
            wins = metric_get_int(
                "metric.win." .. key .. ".wins", 0),
        }
        Metric_State.win_rate[key] = record
    end
    return record, key
end

local function metric_deck_signature(match)
    local ids = {}
    local heroes = match
        and match.sides
        and match.sides.own
        and match.sides.own.heroes
        or {}
    for index = 1, #heroes do
        local hero_id = tonumber(heroes[index].id) or 0
        if hero_id > 0 then
            ids[#ids + 1] = hero_id
        end
    end
    table.sort(ids)
    if #ids == 0 then
        return "empty"
    end
    return table.concat(ids, "-")
end

function Metric_OnCardShown(card_id)
    if card_id == nil then
        return
    end
    local record, key =
        metric_pick_record(card_id)
    record.shown = record.shown + 1
    metric_set_int(
        "metric.pick." .. key .. ".shown",
        record.shown)
end

function Metric_OnCardPicked(card_id)
    if card_id == nil then
        return
    end
    local record, key =
        metric_pick_record(card_id)
    record.picked = record.picked + 1
    metric_set_int(
        "metric.pick." .. key .. ".picked",
        record.picked)
end

function Metric_GetPickRate(card_id)
    local record = metric_pick_record(card_id)
    if record.shown <= 0 then
        return 0
    end
    return record.picked / record.shown
end

function Metric_OnMatchStart(match)
    if Metric_State.current_match_started then
        return false
    end
    local signature =
        metric_deck_signature(match)
    local record, key =
        metric_win_record(signature)
    record.runs = record.runs + 1
    metric_set_int(
        "metric.win." .. key .. ".runs",
        record.runs)
    Metric_State.current_deck_signature =
        signature
    Metric_State.current_match_started = true
    Metric_State.current_match_settled = false
    return true
end

function Metric_OnMatchSettle(match)
    if Metric_State.current_match_settled then
        return false
    end
    if not Metric_State.current_match_started then
        Metric_OnMatchStart(match)
    end
    local signature =
        Metric_State.current_deck_signature
    local record, key =
        metric_win_record(signature)
    if match
            and match.result
            and match.result.winner == "own" then
        record.wins = record.wins + 1
        metric_set_int(
            "metric.win." .. key .. ".wins",
            record.wins)
    end
    Metric_State.current_match_settled = true
    return true
end

function Metric_ResetMatch()
    Metric_State.current_deck_signature = ""
    Metric_State.current_match_started = false
    Metric_State.current_match_settled = false
end

function Metric_GetWinRate(signature)
    local record =
        metric_win_record(signature)
    if record.runs <= 0 then
        return 0
    end
    return record.wins / record.runs
end

function Metric_OnSessionStart()
    local today = metric_today()
    if today == "" then
        return
    end
    local previous =
        metric_get_string(
            "metric.last_play_date", "")
    if previous ~= today then
        local previous_day =
            metric_day_number(previous)
        local current_day =
            metric_day_number(today)
        if previous_day ~= nil
                and current_day ~= nil
                and current_day - previous_day == 1 then
            metric_set_int(
                "metric.retention_d1_count",
                metric_get_int(
                    "metric.retention_d1_count",
                    0) + 1)
        end
        metric_set_string(
            "metric.last_play_date", today)
    end
end

function Metric_Init()
    if Metric_State.initialized then
        return true
    end
    Metric_State.initialized = true
    Metric_ResetMatch()
    Metric_OnSessionStart()
    print(
        "[metric] pick_rate, win_rate and retention_d1 ready")
    return true
end

Metric_Init()
