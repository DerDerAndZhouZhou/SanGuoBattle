print("[main] 加载 PVE 单一路由")
LoadModuleListFromFile("modules/modulelist.xml")
LoadModuleListFromFile("ui/modulelist.xml")
LoadAllModule()

if Feedback_Init ~= nil then Feedback_Init() end
if Metric_Init ~= nil then Metric_Init() end

Game_FrameState = Game_FrameState or {
    remainder_us = 0,
}

local GAME_LOGIC_TICK_US = 50000

local function Game_HasActiveRoute()
    if MatchFlow_IsActive ~= nil
            and MatchFlow_IsActive() then
        return true
    end
    return MatchSetup_IsActive ~= nil
        and MatchSetup_IsActive()
end

local function Game_DispatchTick()
    if MatchFlow_IsActive ~= nil
            and MatchFlow_IsActive()
            and MatchFlow_OnFrame ~= nil then
        return MatchFlow_OnFrame(
            GAME_LOGIC_TICK_US)
    end
    if MatchSetup_IsActive ~= nil
            and MatchSetup_IsActive()
            and MatchSetup_OnFrame ~= nil then
        return MatchSetup_OnFrame(
            GAME_LOGIC_TICK_US)
    end
    return true
end

function Game_OnFrame(unscaled_delta_seconds)
    if type(unscaled_delta_seconds) ~= "number"
            or unscaled_delta_seconds <= 0
            or not Game_HasActiveRoute() then
        return
    end
    local delta_us = math.max(
        0,
        math.floor(
            unscaled_delta_seconds
                * 1000000 + 0.5))
    Game_FrameState.remainder_us =
        Game_FrameState.remainder_us + delta_us
    while Game_FrameState.remainder_us
            >= GAME_LOGIC_TICK_US
            and Game_HasActiveRoute() do
        Game_FrameState.remainder_us =
            Game_FrameState.remainder_us
                - GAME_LOGIC_TICK_US
        local ok, error_code =
            Game_DispatchTick()
        if ok == false then
            print(
                "[main] frame dispatch failed="
                    .. tostring(error_code))
            break
        end
    end
end

print("[main] PVE 业务启动完成")
