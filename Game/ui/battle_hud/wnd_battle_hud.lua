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
    }
    UI_SetActive(panel, false)
end

local function ensure_panel()
    if WndHud_State.panel == nil then
        WndHud_State.panel = UI_LoadPanel("ui/battle_hud/wnd_battle_hud.xml")
    end
    return WndHud_State.panel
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
    WndHud_State.shown = false
    if WndHud_State.panel ~= nil then UI_SetActive(WndHud_State.panel, false) end
    Event_Emit("BattleHudShown", false)
end

-- 注册轮询（幂等·热重载安全：全局函数引用跨重载稳定）
if WndHud_State.timer ~= nil then Timer_Cancel(WndHud_State.timer) end
WndHud_State.timer = Timer_Every(0.2, BattleHud_Poll)
