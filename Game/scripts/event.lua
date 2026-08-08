-- ============================================================
-- event.lua - Lua 侧事件系统（全局 function 风格）
-- 对 C# EventManager / LuaEventBridge 的封装
-- Lua 模块之间的通信优先走此事件系统
-- ============================================================

-- 本地事件监听表（纯 Lua 内部事件，不经过 C#）
Event_listeners = Event_listeners or {}

--- 注册事件监听（纯 Lua 侧）
---@param eventName string 事件名
---@param callback function 回调函数
---@param target table 回调所属对象（可选，用于自动清理）
function Event_On(eventName, callback, target)
    if not Event_listeners[eventName] then
        Event_listeners[eventName] = {}
    end
    table.insert(Event_listeners[eventName], { callback = callback, target = target })
end

--- 注销事件监听
function Event_Off(eventName, callback)
    local list = Event_listeners[eventName]
    if not list then return end
    for i = #list, 1, -1 do
        if list[i].callback == callback then
            table.remove(list, i)
        end
    end
end

--- 触发事件（纯 Lua 侧）
function Event_Emit(eventName, ...)
    local list = Event_listeners[eventName]
    if not list then return end
    local snapshot = {}
    for i, v in ipairs(list) do
        snapshot[i] = v
    end
    for _, entry in ipairs(snapshot) do
        local ok, err = pcall(entry.callback, ...)
        if not ok then
            print("[Event] 事件回调异常: " .. eventName .. " -> " .. tostring(err))
        end
    end
end

--- 清除指定事件的所有监听
function Event_Clear(eventName)
    Event_listeners[eventName] = nil
end

--- 清除所有事件
function Event_ClearAll()
    Event_listeners = {}
end

--- 注册 C# 事件桥接监听（启用 C# 桥接后改为经 LuaEventBridge）
function Event_OnCSEvent(eventName, callback)
    -- local bridge = CS.HeroDefense.Lua.LuaEventBridge.Instance
    -- if bridge then bridge:RegisterLuaCallback(eventName, callback) end
    Event_On(eventName, callback)
end

--- 触发 C# 事件（启用 C# 桥接后改为经 LuaEventBridge）
function Event_FireCSEvent(eventName, ...)
    -- local bridge = CS.HeroDefense.Lua.LuaEventBridge.Instance
    -- if bridge then bridge:FireEvent(eventName, ...) end
    Event_Emit(eventName, ...)
end

-- 动画帧事件仅分发表现通知。权威伤害、投射物到达和兵力变化均由 Match 固定步长结算，
-- 此入口不得直接调用任何 Match API，也不能反向改变战斗状态。
function Anim_OnFrameEvent(handle, state, name)
    Event_Emit("anim_frame_event", handle, state, name)
end
