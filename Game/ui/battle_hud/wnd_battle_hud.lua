-- 核心对局 HUD：占格比分、倒计时、快速结算与 GM 入口；退出仅由结算页提供。
-- BattleHud_Open/Close 由 C# BattleSceneController.ToggleMainMenuUI 在进/出对局时调（旧 BattleHud GO 始终抑制）。
-- Open 时主动广播 BattleHudShown=false，防止库存/商场/GM 等旧面板在对局里显示。
WndHud_State = WndHud_State or {
    panel = nil, refs = nil, timer = nil, shown = false,
    selected_hero_handle = 0, toast_ticks = 0,
}
if WndHud_State.selected_hero_handle == nil then WndHud_State.selected_hero_handle = 0 end
if WndHud_State.toast_ticks == nil then WndHud_State.toast_ticks = 0 end

local function BattleHud_FindChild(parent, name)
    if parent == nil then return nil end
    return UI_Find(parent, name)
end

function BattleHud_OnLoad(panel)
    WndHud_State.panel = panel
    WndHud_State.refs = {
        status = UI_Find(panel, "status_panel"),
        score = UI_Find(panel, "occupy_score"),
        timer = UI_Find(panel, "battle_timer"),
        fast = UI_Find(panel, "btn_fast_forward"),
        fast_label = UI_Find(panel, "fast_label"),
        early = UI_Find(panel, "btn_early_start"),
        cards_panel = UI_Find(panel, "player_card_tray"),
        cards = UI_Find(panel, "player_cards"),
        hero_cards = UI_Find(panel, "hero_cards_panel"),
        hero_slots = UI_Find(panel, "hero_card_slots"),
        hero_buttons = {
            UI_Find(panel, "hero_card_1"), UI_Find(panel, "hero_card_2"), UI_Find(panel, "hero_card_3"),
        },
        hero_labels = {
            BattleHud_FindChild(UI_Find(panel, "hero_card_1"), "lbl"),
            BattleHud_FindChild(UI_Find(panel, "hero_card_2"), "lbl"),
            BattleHud_FindChild(UI_Find(panel, "hero_card_3"), "lbl"),
        },
        enemy_cards = UI_Find(panel, "enemy_cards_panel"),
        enemy_labels = {
            BattleHud_FindChild(UI_Find(panel, "enemy_card_1"), "lbl"),
            BattleHud_FindChild(UI_Find(panel, "enemy_card_2"), "lbl"),
            BattleHud_FindChild(UI_Find(panel, "enemy_card_3"), "lbl"),
        },
        order_panel = UI_Find(panel, "order_panel"),
        order_title = UI_Find(panel, "order_title"),
        order_hint = UI_Find(panel, "order_hint"),
        stance_attack = UI_Find(panel, "btn_stance_attack"),
        stance_defend = UI_Find(panel, "btn_stance_defend"),
        stance_attack_label = BattleHud_FindChild(UI_Find(panel, "btn_stance_attack"), "lbl"),
        stance_defend_label = BattleHud_FindChild(UI_Find(panel, "btn_stance_defend"), "lbl"),
        follow_buttons = {
            UI_Find(panel, "btn_follow_1"), UI_Find(panel, "btn_follow_2"), UI_Find(panel, "btn_follow_3"),
        },
        follow_labels = {
            BattleHud_FindChild(UI_Find(panel, "btn_follow_1"), "lbl"),
            BattleHud_FindChild(UI_Find(panel, "btn_follow_2"), "lbl"),
            BattleHud_FindChild(UI_Find(panel, "btn_follow_3"), "lbl"),
        },
        prep_controls = UI_Find(panel, "prep_controls"),
        toast = UI_Find(panel, "order_toast"),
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
        hide_go(WndShop_State.core_band)
        hide_go(WndShop_State.toast)
        hide_go(WndShop_State.core_toast)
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
    WndHud_State.selected_hero_handle = 0
    if Event_Emit ~= nil then Event_Emit("BattleHudShown", false) end
    close_battle_panels()
end

local function BattleHud_HeroHandle(index)
    return BattleV2_State and BattleV2_State.own_hero_handles and BattleV2_State.own_hero_handles[index] or 0
end

local function BattleHud_EnemyHandle(index)
    return BattleV2_State and BattleV2_State.enemy_hero_handles and BattleV2_State.enemy_hero_handles[index] or 0
end

local function BattleHud_HeroName(handle)
    local unit = Unit_GetByHandle ~= nil and Unit_GetByHandle(handle) or nil
    if unit == nil then return "武将" end
    local row = Unit_GetNpcRow ~= nil and Unit_GetNpcRow(unit.npc_id) or nil
    return row ~= nil and Row_GetString ~= nil and Row_GetString(row, "name", "武将") or "武将"
end

local function BattleHud_FollowLabel(unit)
    local target = unit and unit.follow_target or nil
    if target == nil or target == 0 then return "不跟随" end
    for index = 1, 3 do
        if BattleHud_HeroHandle(index) == target then return "跟随" .. BattleHud_HeroName(target) end
    end
    return "不跟随"
end

function BattleHud_ShowOrderToast(message)
    local toast = WndHud_State.refs and WndHud_State.refs.toast or nil
    if toast == nil then return end
    UI_SetText(toast, tostring(message or ""))
    UI_SetActive(toast, true)
    WndHud_State.toast_ticks = 10
end

function BattleHud_RegisterCoreHeroDropZone()
    local refs = WndHud_State.refs
    if refs ~= nil and refs.hero_cards ~= nil and refs.hero_slots ~= nil
        and Battle_SetInventoryRefs ~= nil then
        Battle_SetInventoryRefs(refs.hero_cards, refs.hero_slots)
    end
end

local function BattleHud_SyncHeroCards()
    local refs = WndHud_State.refs
    if refs == nil then return end
    for index = 1, 3 do
        local handle = BattleHud_HeroHandle(index)
        local unit = Unit_GetByHandle ~= nil and Unit_GetByHandle(handle) or nil
        local text = "武将位 " .. tostring(index)
        if unit ~= nil then
            local stance = unit.stance == "defend" and "防" or "攻"
            local summary = Order_GetHeroSummary ~= nil and Order_GetHeroSummary(handle) or nil
            text = string.format("%s  [%s]\n%s · 队伍 %d/%d", BattleHud_HeroName(handle), stance,
                BattleHud_FollowLabel(unit), #(unit.squads or {}), summary and summary.max_squads or 0)
        end
        if refs.hero_labels[index] ~= nil then UI_SetText(refs.hero_labels[index], text) end
    end
end

local function BattleHud_SyncEnemyCards()
    local refs = WndHud_State.refs
    if refs == nil then return end
    for index = 1, 3 do
        local handle = BattleHud_EnemyHandle(index)
        local unit = Unit_GetByHandle ~= nil and Unit_GetByHandle(handle) or nil
        local text = "敌将位 " .. tostring(index)
        if unit ~= nil then
            local stance = unit.stance == "defend" and "防" or "攻"
            text = string.format("%s  [%s]\n队伍 %d", BattleHud_HeroName(handle), stance, #(unit.squads or {}))
        elseif handle ~= 0 and Order_State ~= nil and Order_State.enemy_hero_meta ~= nil then
            local meta = Order_State.enemy_hero_meta[handle]
            if meta ~= nil then text = tostring(meta.name or "敌将") .. "\n已退阵" end
        end
        if refs.enemy_labels[index] ~= nil then UI_SetText(refs.enemy_labels[index], text) end
    end
end

local function BattleHud_SyncOrderPanel()
    local refs = WndHud_State.refs
    if refs == nil or refs.order_panel == nil or WndHud_State.selected_hero_handle == 0 then return end
    local unit = Unit_GetByHandle ~= nil and Unit_GetByHandle(WndHud_State.selected_hero_handle) or nil
    if unit == nil then UI_SetActive(refs.order_panel, false); return end
    if refs.order_title ~= nil then UI_SetText(refs.order_title, BattleHud_HeroName(unit.handle) .. " · 预设行为") end
    local read_only = Battle_State == nil or Battle_State.phase ~= "Preparation"
    if refs.order_hint ~= nil then
        UI_SetText(refs.order_hint, read_only and "战斗中只读" or (BattleHud_FollowLabel(unit) .. " · 队伍 " .. #(unit.squads or {})))
    end
    local attack_selected = unit.stance == "attack"
    local defend_selected = unit.stance == "defend"
    if refs.stance_attack ~= nil then UI_SetColor(refs.stance_attack, attack_selected and "seal" or "paper") end
    if refs.stance_defend ~= nil then UI_SetColor(refs.stance_defend, defend_selected and "seal" or "paper") end
    if refs.stance_attack_label ~= nil then UI_SetColor(refs.stance_attack_label, attack_selected and "paper" or "ink") end
    if refs.stance_defend_label ~= nil then UI_SetColor(refs.stance_defend_label, defend_selected and "paper" or "ink") end
    for index = 1, 3 do
        local handle = BattleHud_HeroHandle(index)
        if refs.follow_buttons[index] ~= nil then UI_SetActive(refs.follow_buttons[index], handle ~= unit.handle) end
        if refs.follow_labels[index] ~= nil then UI_SetText(refs.follow_labels[index], "跟随 " .. BattleHud_HeroName(handle)) end
    end
end

local function BattleHud_OrderErrorToast()
    local err = Order_State and Order_State.last_error or ""
    if err == "follow_cycle" then BattleHud_ShowOrderToast("不能跟随自己或形成循环")
    elseif err == "gold" then BattleHud_ShowOrderToast("基金不足")
    elseif err == "squad_limit" then BattleHud_ShowOrderToast("该武将队伍已满")
    elseif err == "interaction_locked" then BattleHud_ShowOrderToast("战斗已开始，预设只读")
    else BattleHud_ShowOrderToast("当前操作不可用") end
end

function BattleHud_OnHeroCard(sender)
    local refs = WndHud_State.refs
    if refs == nil then return end
    local handle = 0
    for index = 1, 3 do if refs.hero_buttons[index] == sender then handle = BattleHud_HeroHandle(index); break end end
    if handle == 0 then return end
    if Battle_State ~= nil and Battle_State.phase == "Preparation"
        and Order_HasPendingSquad ~= nil and Order_HasPendingSquad() then
        if Order_AttachPendingToHero ~= nil and Order_AttachPendingToHero(handle) then
            BattleHud_ShowOrderToast("队伍已挂载")
            if Shop_SyncNow ~= nil then Shop_SyncNow() end
        else
            BattleHud_OrderErrorToast()
        end
        BattleHud_SyncHeroCards()
        return
    end
    WndHud_State.selected_hero_handle = handle
    if refs.order_panel ~= nil then UI_SetActive(refs.order_panel, true) end
    BattleHud_SyncOrderPanel()
end

function BattleHud_OnStanceAttack(sender)
    if Order_SetStance ~= nil and Order_SetStance(WndHud_State.selected_hero_handle, "attack") then
        BattleHud_ShowOrderToast("已预设：攻击")
    else BattleHud_OrderErrorToast() end
    BattleHud_SyncHeroCards(); BattleHud_SyncOrderPanel()
end

function BattleHud_OnStanceDefend(sender)
    if Order_SetStance ~= nil and Order_SetStance(WndHud_State.selected_hero_handle, "defend") then
        BattleHud_ShowOrderToast("已预设：防守")
    else BattleHud_OrderErrorToast() end
    BattleHud_SyncHeroCards(); BattleHud_SyncOrderPanel()
end

function BattleHud_OnFollowNone(sender)
    if Order_SetFollowTarget ~= nil and Order_SetFollowTarget(WndHud_State.selected_hero_handle, nil) then
        BattleHud_ShowOrderToast("已取消跟随")
    else BattleHud_OrderErrorToast() end
    BattleHud_SyncHeroCards(); BattleHud_SyncOrderPanel()
end

local function BattleHud_SetFollowIndex(index)
    local target = BattleHud_HeroHandle(index)
    if Order_SetFollowTarget ~= nil and Order_SetFollowTarget(WndHud_State.selected_hero_handle, target) then
        BattleHud_ShowOrderToast("已设置跟随")
    else BattleHud_OrderErrorToast() end
    BattleHud_SyncHeroCards(); BattleHud_SyncOrderPanel()
end

function BattleHud_OnFollow1(sender) BattleHud_SetFollowIndex(1) end
function BattleHud_OnFollow2(sender) BattleHud_SetFollowIndex(2) end
function BattleHud_OnFollow3(sender) BattleHud_SetFollowIndex(3) end
function BattleHud_OnOrderClose(sender)
    WndHud_State.selected_hero_handle = 0
    if WndHud_State.refs and WndHud_State.refs.order_panel then UI_SetActive(WndHud_State.refs.order_panel, false) end
end

function BattleHud_OnEarlyStart(sender)
    if BattleV2_StartEarly ~= nil and not BattleV2_StartEarly() then BattleHud_ShowOrderToast("当前不能开战") end
end

function BattleHud_OnRecommend(sender)
    local ok, count = false, 0
    if Order_AutoRecommend ~= nil then ok, count = Order_AutoRecommend() end
    if ok then BattleHud_ShowOrderToast("推荐布阵已挂载 " .. tostring(count) .. " 队")
    else BattleHud_OrderErrorToast() end
    BattleHud_SyncHeroCards()
    if Shop_SyncNow ~= nil then Shop_SyncNow() end
end

function BattleHud_OnShop(sender)
    if Shop_Toggle ~= nil then Shop_Toggle(sender) end
end

function BattleHud_Poll()
    local refs = WndHud_State.refs
    if refs == nil then return end
    local is_v2 = BattleV2_IsMode ~= nil and BattleV2_IsMode()
    local is_core = BattleV2_IsCoreMode ~= nil and BattleV2_IsCoreMode()
    local is_prep = is_core and Battle_State ~= nil and Battle_State.phase == "Preparation"
    if refs.status ~= nil then UI_SetActive(refs.status, is_v2) end
    if refs.fast ~= nil then
        UI_SetActive(refs.fast, is_v2 and (not is_core
            or (Battle_State ~= nil and Battle_State.phase == "WaveActive")))
    end
    if refs.early ~= nil then UI_SetActive(refs.early, is_prep) end
    if refs.cards_panel ~= nil then UI_SetActive(refs.cards_panel, is_v2) end
    if refs.hero_cards ~= nil then UI_SetActive(refs.hero_cards, is_core) end
    if refs.enemy_cards ~= nil then UI_SetActive(refs.enemy_cards, is_core) end
    if refs.prep_controls ~= nil then UI_SetActive(refs.prep_controls, is_prep) end
    if refs.order_panel ~= nil and not is_core then UI_SetActive(refs.order_panel, false) end
    if not is_v2 then return end
    if is_prep then BattleHud_RegisterCoreHeroDropZone() end

    local own, enemy = 0, 0
    if Occupy_GetScore ~= nil then own, enemy = Occupy_GetScore() end
    if refs.score ~= nil then UI_SetText(refs.score, string.format("占格  %d : %d", own, enemy)) end

    local time_left = is_prep and BattleV2_GetPrepTimeLeft ~= nil and BattleV2_GetPrepTimeLeft()
        or (BattleV2_GetTimeLeft ~= nil and BattleV2_GetTimeLeft() or 0)
    local seconds = math.max(0, math.ceil(time_left))
    if refs.timer ~= nil then
        local prefix = is_prep and "备战 " or ""
        UI_SetText(refs.timer, prefix .. string.format("%02d:%02d", math.floor(seconds / 60), seconds % 60))
    end

    local fast_started = BattleV2_IsFastForwarding ~= nil and BattleV2_IsFastForwarding()
    local can_fast = BattleV2_CanFastForward ~= nil and BattleV2_CanFastForward()
    if refs.fast_label ~= nil then UI_SetText(refs.fast_label, fast_started and "快进中" or "快速结算") end
    if refs.fast ~= nil then
        UI_SetColor(refs.fast, fast_started and "#FFFFFFE6" or (can_fast and "#FFFFFFFF" or "#FFFFFF66"))
    end

    if refs.cards ~= nil then
        local labels = {}
        local cards = SkillCard_GetAll ~= nil and SkillCard_GetAll() or {}
        for _, card in ipairs(cards or {}) do
            local label = card.name or tostring(card.skill_id)
            if (card.count or 0) > 1 then label = label .. "×" .. tostring(card.count) end
            labels[#labels + 1] = label
        end
        UI_SetText(refs.cards, #labels > 0 and table.concat(labels, "\n") or "—")
    end
    if is_core then
        BattleHud_SyncHeroCards()
        BattleHud_SyncEnemyCards()
        BattleHud_SyncOrderPanel()
    end
    if WndHud_State.toast_ticks > 0 then
        WndHud_State.toast_ticks = WndHud_State.toast_ticks - 1
        if WndHud_State.toast_ticks <= 0 and refs.toast ~= nil then UI_SetActive(refs.toast, false) end
    end
end

function BattleHud_OnFastForward(sender)
    if BattleV2_StartFastForward ~= nil then BattleV2_StartFastForward() end
    BattleHud_Poll()
end

function BattleHud_OnGM(sender)
    if GM_Toggle ~= nil then GM_Toggle(sender) end
end

-- 进对局：显示对局 HUD；旧库存/商场/GM/统计等面板先保持关闭，再按模式开启所需入口。
function BattleHud_Open()
    if ensure_panel() == nil then return end
    close_battle_panels()
    WndHud_State.shown = true
    UI_SetActive(WndHud_State.panel, true)
    BattleHud_Poll()
    if Event_Emit ~= nil then Event_Emit("BattleHudShown", false) end
    if BattleV2_IsCoreMode ~= nil and BattleV2_IsCoreMode()
        and Battle_State ~= nil and Battle_State.phase == "Preparation"
        and Shop_CoreSetVisible ~= nil then
        BattleHud_RegisterCoreHeroDropZone()
        Shop_CoreSetVisible(true)
    end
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
    WndHud_State.selected_hero_handle = 0
    if BattleV2_IsCoreMode ~= nil and BattleV2_IsCoreMode() and Battle_SetInventoryRefs ~= nil then
        Battle_SetInventoryRefs(nil, nil)
    end
    Event_Emit("BattleHudShown", false)
    close_battle_panels()
end

-- 注册轮询（幂等·热重载安全：全局函数引用跨重载稳定）
if WndHud_State.timer ~= nil then Timer_Cancel(WndHud_State.timer) end
WndHud_State.timer = Timer_Every(0.2, BattleHud_Poll)
