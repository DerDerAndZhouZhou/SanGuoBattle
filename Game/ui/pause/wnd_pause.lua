-- 暂停面板逻辑（热更 UI · 迁移自 C# PauseController）。布局 ui/pause/wnd_pause.xml。
-- 设计：模块加载即监听 "BattlePaused" 事件 → 暂停时懒加载面板并显示、恢复时隐藏。
--   按钮 onClick(XML) → 本文件全局函数。无需 C# 控制器、无需对局侧主动调用（纯事件驱动）。
WndPause_State = WndPause_State or { panel = nil }

-- XML <Scripts> OnLoad 钩子（arg = 面板根 GameObject）：存引用 + 初始隐藏。
function WndPause_OnLoad(panel)
    WndPause_State.panel = panel
    UI_SetActive(panel, false)
end

-- 暂停态变化（Battle_TogglePause → Event_Emit("BattlePaused", paused)）→ 显隐面板。
function WndPause_OnPausedChanged(paused)
    if paused and WndPause_State.panel == nil then
        -- 首次暂停才加载（此时对局 UI Canvas 必已就位）；OnLoad 会回填 panel 引用并隐藏
        WndPause_State.panel = UI_LoadPanel("ui/pause/wnd_pause.xml")
    end
    local p = WndPause_State.panel
    if p == nil then return end
    if paused and UI_BringToFront ~= nil then UI_BringToFront(p) end  -- 置顶盖住其它面板（模态）
    UI_SetActive(p, paused and true or false)
end

-- 「继续」→ 切回对局（toggle 暂停 → BattlePaused=false 事件 → 本面板自动隐藏）
function WndPause_OnResume(sender)
    if Battle_OnPauseClicked ~= nil then Battle_OnPauseClicked() end
end

-- 「返回主菜单」→ 卸载对局回主菜单（Battle_ReturnToMenu 恢复 timeScale + 切 MainScene）
function WndPause_OnReturnMenu(sender)
    if Battle_ReturnToMenu ~= nil then Battle_ReturnToMenu() end
end

-- 注册暂停事件监听（幂等·热重载安全：先 Off 再 On，避免重复执行 .lua 叠加监听）
Event_Off("BattlePaused", WndPause_OnPausedChanged)
Event_On("BattlePaused", WndPause_OnPausedChanged)
