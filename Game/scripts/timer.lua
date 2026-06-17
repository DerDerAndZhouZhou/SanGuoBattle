-- ============================================================
-- timer.lua - Lua 定时器工具（全局 function 风格）
-- 替代 C# 的 Coroutine，用于 buff 持续时间、延迟执行等
-- ============================================================

Timer_State = Timer_State or {
    timers = {},
    idCounter = 0,
}

--- 创建延迟执行定时器
---@param delay number 延迟秒数
---@param callback function 回调
---@param loop boolean 是否循环（可选）
---@param interval number 循环间隔（可选，默认=delay）
---@return number timerId
function Timer_After(delay, callback, loop, interval)
    Timer_State.idCounter = Timer_State.idCounter + 1
    local id = Timer_State.idCounter
    Timer_State.timers[id] = {
        id = id,
        delay = delay,
        interval = interval or delay,
        callback = callback,
        loop = loop or false,
        elapsed = 0,
        isRunning = true,
        triggered = false,
    }
    return id
end

--- 创建循环定时器
---@param interval number 间隔秒数
---@param callback function 回调
---@return number timerId
function Timer_Every(interval, callback)
    return Timer_After(interval, callback, true, interval)
end

--- 取消定时器
function Timer_Cancel(timerId)
    if Timer_State.timers[timerId] then
        Timer_State.timers[timerId].isRunning = false
        Timer_State.timers[timerId] = nil
    end
end

--- 取消所有定时器
function Timer_CancelAll()
    Timer_State.timers = {}
end

--- 每帧更新（由 LuaManager 的 Update 驱动）
---@param dt number deltaTime
function Timer_Update(dt)
    -- 先快照所有 id；回调里可能调 Timer_Cancel / Timer_After，
    -- 直接 pairs 迭代会被结构改动打断（"invalid key to next"）。
    local ids = {}
    for id in pairs(Timer_State.timers) do ids[#ids + 1] = id end

    local toRemove = nil
    for _, id in ipairs(ids) do
        local t = Timer_State.timers[id]
        if t and t.isRunning then
            t.elapsed = t.elapsed + dt
            if not t.triggered and t.elapsed >= t.delay then
                t.triggered = true
                local ok, err = pcall(t.callback)
                if not ok then
                    print("[Timer] 回调异常 id=" .. id .. ": " .. tostring(err))
                end

                if t.loop then
                    -- 回调可能已删它；判断后再续
                    if Timer_State.timers[id] then
                        Timer_State.timers[id].elapsed = 0
                        Timer_State.timers[id].triggered = false
                    end
                else
                    toRemove = toRemove or {}
                    toRemove[#toRemove + 1] = id
                end
            end
        end
    end

    if toRemove then
        for _, id in ipairs(toRemove) do
            Timer_State.timers[id] = nil
        end
    end
end

--- 获取活跃定时器数量
function Timer_GetActiveCount()
    local count = 0
    for _ in pairs(Timer_State.timers) do
        count = count + 1
    end
    return count
end
