-- 局前阶段共用倒计时。基于 Timer_Every 封装，可刷新到初始时长。
Countdown_State = Countdown_State or { items = {} }

local COUNTDOWN_TICK_SECONDS = 0.1

local function Countdown_SafeCall(fn, ...)
    if fn == nil then return end
    local ok, err = pcall(fn, ...)
    if not ok then print("[countdown] callback error: " .. tostring(err)) end
end

function Countdown_Cancel(id)
    local item = Countdown_State.items[id]
    if item == nil then return end
    if item.timer_id ~= nil and Timer_Cancel ~= nil then Timer_Cancel(item.timer_id) end
    Countdown_State.items[id] = nil
end

function Countdown_Start(id, seconds, on_tick, on_timeout)
    if id == nil or id == "" then return false end
    Countdown_Cancel(id)

    local duration = math.max(0, tonumber(seconds) or 0)
    local item = {
        duration = duration,
        remaining = duration,
        on_tick = on_tick,
        on_timeout = on_timeout,
        timer_id = nil,
    }
    Countdown_State.items[id] = item
    Countdown_SafeCall(on_tick, duration, duration)

    if Timer_Every == nil then
        print("[countdown] Timer_Every unavailable id=" .. tostring(id))
        return false
    end

    item.timer_id = Timer_Every(COUNTDOWN_TICK_SECONDS, function()
        local current = Countdown_State.items[id]
        if current == nil then return end
        current.remaining = math.max(0, current.remaining - COUNTDOWN_TICK_SECONDS)
        Countdown_SafeCall(current.on_tick, current.remaining, current.duration)
        if current.remaining <= 0 then
            local timeout = current.on_timeout
            Countdown_Cancel(id)
            Countdown_SafeCall(timeout)
        end
    end)
    return true
end

function Countdown_Refresh(id)
    local item = Countdown_State.items[id]
    if item == nil then return false end
    item.remaining = item.duration
    Countdown_SafeCall(item.on_tick, item.remaining, item.duration)
    return true
end

function Countdown_GetRemaining(id)
    local item = Countdown_State.items[id]
    return item and item.remaining or 0
end

function Countdown_GetDuration(id)
    local item = Countdown_State.items[id]
    return item and item.duration or 0
end

function Countdown_CancelAll()
    local ids = {}
    for id in pairs(Countdown_State.items) do ids[#ids + 1] = id end
    for _, id in ipairs(ids) do Countdown_Cancel(id) end
end

print("[countdown] loaded")
