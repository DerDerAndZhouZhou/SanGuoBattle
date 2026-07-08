-- 对局 HUD 横条逻辑（热更 UI · 迁移自 C# BattleHudController 横条 + poll 部分）。布局 ui/battle_hud/wnd_battle_hud.xml。
-- BattleHud_Open/Close 由 C# BattleSceneController.ToggleMainMenuUI 在进/出对局时调（旧 BattleHud GO 始终抑制）。
-- 显示期 Timer_Every(0.2) 复刻原 poll：波次 / 倍速 / 暂停 / 经验（状态全是 Lua 全局表，直读）。
-- Open/Close 同时 Event_Emit("BattleHudShown", bool) → 库存(wnd_inventory)+商场(wnd_shop) 监听自管显隐（解耦）。
WndHud_State = WndHud_State or { panel = nil, refs = nil, timer = nil, shown = false }

function BattleHud_OnLoad(panel)
    WndHud_State.panel = panel
    WndHud_State.refs = {
        wave     = UI_Find(panel, "wave_text"),
        exp_fill = UI_Find(panel, "exp_fill"),
        exp_text = UI_Find(panel, "exp_text"),
        speed    = UI_Find(panel, "speed_lbl"),
        pause    = UI_Find(panel, "pause_lbl"),
        pop      = UI_Find(panel, "pop_text"),
        challenge= UI_Find(panel, "challenge_text"),
    }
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

-- 轮询（全局·便于测试直接调；仅显示期更新）
function BattleHud_Poll()
    if not WndHud_State.shown then return end
    local r = WndHud_State.refs
    if r == nil then return end

    -- 波次（prep_remaining>0 显倒计时）
    local cw   = (Wave_State and Wave_State.current_wave) or 0
    local tw   = (Wave_State and Wave_State.total_waves) or 0
    if tw == 0 then tw = 5 end
    local prep = (Wave_State and Wave_State.prep_remaining) or 0
    if r.wave ~= nil then
        if prep > 0 then
            UI_SetText(r.wave, "波次 " .. cw .. "/" .. tw .. "   下一波 " .. math.ceil(prep) .. "s")
        else
            UI_SetText(r.wave, "波次 " .. cw .. "/" .. tw)
        end
    end

    -- 倍速
    local ts = (Battle_State and Battle_State.time_scale) or 1
    if ts < 0.5 then ts = 1 end
    if r.speed ~= nil then UI_SetText(r.speed, string.format("%.0fx", ts)) end

    -- 暂停
    local paused = (Battle_State and Battle_State.paused) == true
    if r.pause ~= nil then UI_SetText(r.pause, paused and "继续" or "暂停") end

    -- 经验
    local lv  = (Battle_State and Battle_State.level_in_battle) or 0
    local exp = (Battle_State and Battle_State.level_exp) or 0
    local expmax = (lv <= 0) and 100 or (lv * 100)
    local pct = (expmax > 0) and (exp / expmax) or 0
    if pct < 0 then pct = 0 elseif pct > 1 then pct = 1 end
    if r.exp_fill ~= nil then UI_SetFill(r.exp_fill, pct) end
    if r.exp_text ~= nil then UI_SetText(r.exp_text, "Lv." .. lv .. "   " .. exp .. "/" .. expmax .. " EXP") end

    -- 人口计数（2026-06-27 玩法重构 P1c）：场上武将人口/上限
    if r.pop ~= nil and Pop_GetUsedCap ~= nil then
        local used, cap = Pop_GetUsedCap()
        UI_SetText(r.pop, "人口 " .. used .. "/" .. cap)
    end

    -- 挑战模式计分计时（2026-06-28 玩法重构 P2c）：仅挑战模式显示，通关隐藏
    if r.challenge ~= nil then
        if Challenge_IsActive ~= nil and Challenge_IsActive() then
            local tl = (Challenge_GetTimeLeft and Challenge_GetTimeLeft()) or 0
            local so = (Challenge_GetScoreOwn and Challenge_GetScoreOwn()) or 0
            local se = (Challenge_GetScoreEnemy and Challenge_GetScoreEnemy()) or 0
            UI_SetText(r.challenge, string.format("%02d:%02d   我方 %d : %d 敌方", math.floor(tl / 60), tl % 60, so, se))
            UI_SetActive(r.challenge, true)
        else
            UI_SetActive(r.challenge, false)
        end
    end
end

-- 进对局：显示 HUD + 起轮询 + 通知库存/商场显示
function BattleHud_Open()
    if ensure_panel() == nil then return end
    WndHud_State.shown = true
    UI_SetActive(WndHud_State.panel, true)
    BattleHud_Poll()
    Event_Emit("BattleHudShown", true)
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
