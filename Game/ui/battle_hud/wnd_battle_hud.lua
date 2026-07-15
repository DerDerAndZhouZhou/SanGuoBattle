-- 极简对局 HUD：当前战斗 UI 全部移除，仅保留返回按钮。
-- BattleHud_Open/Close 由 C# BattleSceneController.ToggleMainMenuUI 在进/出对局时调（旧 BattleHud GO 始终抑制）。
-- Open 时主动广播 BattleHudShown=false，防止库存/商场/GM 等旧面板在对局里显示。
WndHud_State = WndHud_State or { panel = nil, refs = nil, timer = nil, shown = false }

function BattleHud_OnLoad(panel)
    WndHud_State.panel = panel
    WndHud_State.refs = {}
    UI_SetActive(panel, false)
end

local function ensure_panel()
    if WndHud_State.panel == nil then
        WndHud_State.panel = UI_LoadPanel("ui/battle_hud/wnd_battle_hud.xml")
    end
    return WndHud_State.panel
end

function BattleUI_ShouldSuppressBattlePanels()
    if Battle_State == nil then return true end
    if Battle_State.returning_to_menu == true then return true end
    return Battle_State.ready ~= true
end

local function hide_go(go)
    if go ~= nil then UI_SetActive(go, false) end
end

local function hide_battle_hud_only()
    WndHud_State.shown = false
    hide_go(WndHud_State.panel)
end

local function close_battle_panels()
    if Battle_HideUIGhost ~= nil then Battle_HideUIGhost() end

    if WndInv_State ~= nil then
        WndInv_State.shown = false
        WndInv_State.last_hash = ""
        hide_go(WndInv_State.panel)
    end

    if WndShop_State ~= nil then
        WndShop_State.shown = false
        WndShop_State.open = false
        WndShop_State.last_hash = ""
        WndShop_State.toast_ticks = 0
        hide_go(WndShop_State.band)
        hide_go(WndShop_State.toast)
        hide_go(WndShop_State.panel)
    end

    if WndPause_State ~= nil then
        hide_go(WndPause_State.panel)
    end

    if WndUnitDetail_State ~= nil then
        hide_go(WndUnitDetail_State.panel)
    end

    if WndDmgStats_State ~= nil then
        WndDmgStats_State.visible = false
        WndDmgStats_State.last_sig = ""
        if WndDmgStats_State.timer ~= nil then Timer_Cancel(WndDmgStats_State.timer); WndDmgStats_State.timer = nil end
        hide_go(WndDmgStats_State.panel)
    end

    if WndSkillCard_State ~= nil then
        WndSkillCard_State.visible = false
        WndSkillCard_State.last_sig = ""
        if WndSkillCard_State.timer ~= nil then Timer_Cancel(WndSkillCard_State.timer); WndSkillCard_State.timer = nil end
        hide_go(WndSkillCard_State.panel)
    end

    if WndResult_State ~= nil then
        WndResult_State.shown_sig = ""
        WndResult_State.task_map = {}
        if WndResult_State.refs ~= nil then
            hide_go(WndResult_State.refs.result)
            hide_go(WndResult_State.refs.revive)
        end
        hide_go(WndResult_State.panel)
    end

    if WndCamp_State ~= nil then
        hide_go(WndCamp_State.panel)
    end

    if WndReward_State ~= nil then
        WndReward_State.shown = false
        WndReward_State.last_hash = ""
        hide_go(WndReward_State.panel)
    end

    if GM_State ~= nil then
        GM_State.mode = ""
        GM_State.open = false
        hide_go(GM_State.panel)
    end
end

function BattleUI_CloseAllForMainMenu()
    if Battle_State ~= nil then
        Battle_State.returning_to_menu = true
        Battle_State.paused = false
        Battle_State.result_payload = nil
        Battle_State.last_result_kind = ""
    end
    hide_battle_hud_only()
    if Event_Emit ~= nil then Event_Emit("BattleHudShown", false) end
    close_battle_panels()
end

function BattleHud_Poll()
    -- No-op: only the return button remains.
end

-- 进对局：只显示返回按钮；旧库存/商场/GM/统计等对局 UI 全部保持关闭。
function BattleHud_Open()
    if ensure_panel() == nil then return end
    close_battle_panels()
    WndHud_State.shown = true
    UI_SetActive(WndHud_State.panel, true)
    if Event_Emit ~= nil then Event_Emit("BattleHudShown", false) end
end

-- 退对局：隐 HUD + 通知库存/商场隐藏
function BattleHud_Close()
    if Battle_State ~= nil then
        Battle_State.returning_to_menu = true
        Battle_State.paused = false
        Battle_State.result_payload = nil
        Battle_State.last_result_kind = ""
    end
    hide_battle_hud_only()
    Event_Emit("BattleHudShown", false)
    close_battle_panels()
end

-- 注册轮询（幂等·热重载安全：全局函数引用跨重载稳定）
if WndHud_State.timer ~= nil then Timer_Cancel(WndHud_State.timer) end
WndHud_State.timer = Timer_Every(0.2, BattleHud_Poll)
