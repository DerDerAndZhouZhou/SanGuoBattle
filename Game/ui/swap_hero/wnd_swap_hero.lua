-- 独立点将面板：三将展示、一次换将浮层与提前确认。
WndSwap_State = WndSwap_State or {
    panel = nil,
    refs = nil,
    owned_map = {},
}

local function WndSwap_HeroInfo(npc_id)
    local bridge = CS and CS.HeroDefense and CS.HeroDefense.Config and CS.HeroDefense.Config.ConfigBridge
    local row = bridge ~= nil and bridge.GetTableInfo("npc", "id", tostring(npc_id)) or nil
    local card_row = bridge ~= nil and bridge.GetTableInfo("npc_card_sprite", "npc_id", tostring(npc_id)) or nil
    return {
        name = row ~= nil and Row_GetString(row, "name", tostring(npc_id)) or tostring(npc_id),
        sprite = card_row ~= nil and Row_GetString(card_row, "card_sprite_key", "") or "",
    }
end

local function WndSwap_FindCard(panel, index)
    local card = UI_Find(panel, "hero_card_" .. tostring(index))
    return {
        root = card,
        portrait = UI_Find(card, "portrait"),
        name = UI_Find(card, "hero_name"),
        replace = UI_Find(card, "btn_replace"),
    }
end

function WndSwap_OnLoad(panel)
    WndSwap_State.panel = panel
    WndSwap_State.refs = {
        timer_text = UI_Find(panel, "timer_text"),
        timer_fill = UI_Find(panel, "timer_fill"),
        available_hint = UI_Find(panel, "available_hint"),
        used_hint = UI_Find(panel, "used_hint"),
        owned_overlay = UI_Find(panel, "owned_overlay"),
        owned_list = UI_Find(panel, "owned_list"),
        owned_empty = UI_Find(panel, "owned_empty"),
        cards = {
            WndSwap_FindCard(panel, 1),
            WndSwap_FindCard(panel, 2),
            WndSwap_FindCard(panel, 3),
        },
    }
    UI_SetActive(panel, false)
    UI_SetActive(WndSwap_State.refs.owned_overlay, false)
end

local function WndSwap_EnsurePanel()
    if WndSwap_State.panel == nil then
        WndSwap_State.panel = UI_LoadPanel("ui/swap_hero/wnd_swap_hero.xml")
    end
    return WndSwap_State.panel
end

local function WndSwap_SetCard(card, npc_id, can_replace)
    local info = WndSwap_HeroInfo(npc_id)
    if card.portrait ~= nil then
        UI_SetActive(card.portrait, info.sprite ~= "")
        if info.sprite ~= "" then UI_SetImage(card.portrait, info.sprite) end
    end
    if card.name ~= nil then UI_SetText(card.name, info.name) end
    if card.replace ~= nil then UI_SetActive(card.replace, can_replace) end
end

local function WndSwap_RebuildOwnedPool()
    local refs = WndSwap_State.refs
    local draft = Draft_GetSession ~= nil and Draft_GetSession() or nil
    if refs == nil or draft == nil then return end
    UI_DestroyChildren(refs.owned_list)
    WndSwap_State.owned_map = {}
    local count = 0
    for index, npc_id in ipairs(draft.owned_heroes or {}) do
        if Draft_IsOwnedHeroEligible ~= nil and Draft_IsOwnedHeroEligible(index) then
            local card = UI_CreateFromTemplate(refs.owned_list, "prematch_swap_hero_card", "swap_owned_" .. tostring(index))
            if card ~= nil then
                count = count + 1
                WndSwap_State.owned_map[card] = index
                local info = WndSwap_HeroInfo(npc_id)
                local portrait = UI_Find(card, "portrait")
                if portrait ~= nil then
                    UI_SetActive(portrait, info.sprite ~= "")
                    if info.sprite ~= "" then UI_SetImage(portrait, info.sprite) end
                end
                local name = UI_Find(card, "card_name")
                if name ~= nil then UI_SetText(name, info.name) end
                UI_SetColor(card, "#FFFFFFFF")
            end
        end
    end
    if refs.owned_empty ~= nil then UI_SetActive(refs.owned_empty, count == 0) end
end

function WndSwap_OnCountdown(left, total)
    local refs = WndSwap_State.refs
    if refs == nil then return end
    if refs.timer_text ~= nil then UI_SetText(refs.timer_text, tostring(math.ceil(math.max(0, left or 0)))) end
    if refs.timer_fill ~= nil then
        UI_SetFill(refs.timer_fill, total and total > 0 and math.max(0, left or 0) / total or 0)
    end
end

function WndSwap_Refresh()
    local refs = WndSwap_State.refs
    local draft = Draft_GetSession ~= nil and Draft_GetSession() or nil
    if refs == nil or draft == nil then return end
    local can_replace = draft.swap_used ~= true
    for index, card in ipairs(refs.cards) do
        WndSwap_SetCard(card, draft.heroes[index] or 0, can_replace)
    end
    if refs.available_hint ~= nil then UI_SetActive(refs.available_hint, can_replace) end
    if refs.used_hint ~= nil then UI_SetActive(refs.used_hint, not can_replace) end
    if not can_replace and refs.owned_overlay ~= nil then UI_SetActive(refs.owned_overlay, false) end
    WndSwap_OnCountdown(
        Countdown_GetRemaining ~= nil and Countdown_GetRemaining(Draft_State.countdown_id) or 0,
        Countdown_GetDuration ~= nil and Countdown_GetDuration(Draft_State.countdown_id) or 0)
end

local function WndSwap_OpenOwnedPool(target_index)
    if Draft_SelectSwapTarget == nil or not Draft_SelectSwapTarget(target_index) then return end
    WndSwap_RebuildOwnedPool()
    UI_SetActive(WndSwap_State.refs.owned_overlay, true)
end

function WndSwap_OnReplace1(sender) WndSwap_OpenOwnedPool(1) end
function WndSwap_OnReplace2(sender) WndSwap_OpenOwnedPool(2) end
function WndSwap_OnReplace3(sender) WndSwap_OpenOwnedPool(3) end

function WndSwap_OnOwnedHero(sender)
    local index = WndSwap_State.owned_map[sender]
    if index == nil or Draft_SelectOwnedHero == nil then return end
    if Draft_SelectOwnedHero(index) and WndSwap_State.refs ~= nil then
        UI_SetActive(WndSwap_State.refs.owned_overlay, false)
    end
end

function WndSwap_OnDismissPool(sender)
    local refs = WndSwap_State.refs
    if refs ~= nil and refs.owned_overlay ~= nil then UI_SetActive(refs.owned_overlay, false) end
end

function WndSwap_OnConfirm(sender)
    if Draft_SkipSwap ~= nil then Draft_SkipSwap() end
end

function WndSwap_Open()
    if WndSwap_EnsurePanel() == nil then return end
    UI_SetActive(WndSwap_State.panel, true)
    if UI_BringToFront ~= nil then UI_BringToFront(WndSwap_State.panel) end
    WndSwap_Refresh()
end

function WndSwap_Close()
    WndSwap_State.owned_map = {}
    if WndSwap_State.refs ~= nil and WndSwap_State.refs.owned_overlay ~= nil then
        UI_SetActive(WndSwap_State.refs.owned_overlay, false)
    end
    if WndSwap_State.panel ~= nil then UI_SetActive(WndSwap_State.panel, false) end
end

print("[wnd_swap_hero] loaded")
