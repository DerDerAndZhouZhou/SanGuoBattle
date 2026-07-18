-- 局前主动抽将面板。业务状态权威在 Draft manager，UI 仅渲染和转发点击。
WndDraft_State = WndDraft_State or { panel = nil, refs = nil }

local function WndDraft_HeroInfo(npc_id)
    local bridge = CS and CS.HeroDefense and CS.HeroDefense.Config and CS.HeroDefense.Config.ConfigBridge
    local row = bridge ~= nil and bridge.GetTableInfo("npc", "id", tostring(npc_id)) or nil
    local card_row = bridge ~= nil and bridge.GetTableInfo("npc_card_sprite", "npc_id", tostring(npc_id)) or nil
    return {
        name = row ~= nil and Row_GetString(row, "name", tostring(npc_id)) or tostring(npc_id),
        sprite = card_row ~= nil and Row_GetString(card_row, "card_sprite_key", "") or "",
    }
end

function WndDraft_OnLoad(panel)
    WndDraft_State.panel = panel
    local slot_1 = UI_Find(panel, "selected_slot_1")
    local slot_2 = UI_Find(panel, "selected_slot_2")
    local slot_3 = UI_Find(panel, "selected_slot_3")
    WndDraft_State.refs = {
        round_nodes = {
            UI_Find(panel, "round_1"),
            UI_Find(panel, "round_2"),
            UI_Find(panel, "round_3"),
        },
        timer_text = UI_Find(panel, "timer_text"),
        timer_fill = UI_Find(panel, "timer_fill"),
        card_back = UI_Find(panel, "card_back"),
        current_card = UI_Find(panel, "current_card"),
        portrait = UI_Find(panel, "hero_portrait"),
        hero_name = UI_Find(panel, "hero_name"),
        draw_action = UI_Find(panel, "draw_action"),
        drawn_actions = UI_Find(panel, "drawn_actions"),
        btn_reroll = UI_Find(panel, "btn_reroll"),
        free_count = UI_Find(panel, "free_count"),
        token_count = UI_Find(panel, "token_count"),
        paid_count = UI_Find(panel, "paid_count"),
        selected_slots = {
            { root = slot_1, empty = UI_Find(slot_1, "empty_label"), portrait = UI_Find(slot_1, "portrait"), name = UI_Find(slot_1, "hero_name") },
            { root = slot_2, empty = UI_Find(slot_2, "empty_label"), portrait = UI_Find(slot_2, "portrait"), name = UI_Find(slot_2, "hero_name") },
            { root = slot_3, empty = UI_Find(slot_3, "empty_label"), portrait = UI_Find(slot_3, "portrait"), name = UI_Find(slot_3, "hero_name") },
        },
    }
    UI_SetActive(panel, false)
end

local function WndDraft_EnsurePanel()
    if WndDraft_State.panel == nil then WndDraft_State.panel = UI_LoadPanel("ui/draft_hero/wnd_draft_hero.xml") end
    return WndDraft_State.panel
end

local function WndDraft_SetSelectedSlot(slot, npc_id)
    local has_hero = npc_id ~= nil and npc_id > 0
    local info = has_hero and WndDraft_HeroInfo(npc_id) or nil
    if slot.empty ~= nil then UI_SetActive(slot.empty, not has_hero) end
    if slot.portrait ~= nil then
        UI_SetActive(slot.portrait, has_hero and info.sprite ~= "")
        if has_hero and info.sprite ~= "" then UI_SetImage(slot.portrait, info.sprite) end
    end
    if slot.name ~= nil then UI_SetText(slot.name, has_hero and info.name or "") end
end

function WndDraft_OnCountdown(left, total)
    local refs = WndDraft_State.refs
    if refs == nil then return end
    if refs.timer_text ~= nil then UI_SetText(refs.timer_text, tostring(math.ceil(math.max(0, left or 0)))) end
    if refs.timer_fill ~= nil then UI_SetFill(refs.timer_fill, total and total > 0 and math.max(0, left or 0) / total or 0) end
end

function WndDraft_Refresh()
    local refs = WndDraft_State.refs
    local session = PreMatch_State and PreMatch_State.session or nil
    local draft = Draft_GetSession ~= nil and Draft_GetSession() or nil
    if refs == nil or session == nil or draft == nil then return end
    for index, node in ipairs(refs.round_nodes) do
        if node ~= nil then UI_SetActive(node, index == (draft.round or 1)) end
    end

    local has_current = draft.current_hero ~= nil
    UI_SetActive(refs.card_back, not has_current)
    UI_SetActive(refs.current_card, has_current)
    UI_SetActive(refs.draw_action, not has_current)
    UI_SetActive(refs.drawn_actions, has_current)
    if has_current then
        local info = WndDraft_HeroInfo(draft.current_hero)
        if refs.portrait ~= nil then
            UI_SetActive(refs.portrait, info.sprite ~= "")
            if info.sprite ~= "" then UI_SetImage(refs.portrait, info.sprite) end
        end
        if refs.hero_name ~= nil then UI_SetText(refs.hero_name, info.name) end
    end
    for index, slot in ipairs(refs.selected_slots) do
        WndDraft_SetSelectedSlot(slot, draft.heroes[index])
    end

    local profile = PreMatch_GetProfile ~= nil and PreMatch_GetProfile() or { reroll_tokens = 0 }
    local free_left = draft.free_left or 0
    local max_paid = PreMatch_GetConfigInt("prematch_paid_reroll_max_per_round", 2)
    local paid_left = math.max(0, max_paid - (draft.paid_used or 0))
    if refs.free_count ~= nil then UI_SetText(refs.free_count, tostring(free_left)) end
    if refs.token_count ~= nil then UI_SetText(refs.token_count, tostring(profile.reroll_tokens or 0)) end
    if refs.paid_count ~= nil then UI_SetText(refs.paid_count, tostring(paid_left)) end
    local can_reroll = free_left > 0 or ((profile.reroll_tokens or 0) > 0 and paid_left > 0)
    if refs.btn_reroll ~= nil then UI_SetColor(refs.btn_reroll, can_reroll and "#FFFFFFFF" or "#FFFFFF99") end
    WndDraft_OnCountdown(Countdown_GetRemaining(Draft_State.countdown_id), Countdown_GetDuration(Draft_State.countdown_id))
end

function WndDraft_Open()
    if WndDraft_EnsurePanel() == nil then return end
    UI_SetActive(WndDraft_State.panel, true)
    if UI_BringToFront ~= nil then UI_BringToFront(WndDraft_State.panel) end
    WndDraft_Refresh()
end

function WndDraft_Close()
    if WndDraft_State.panel ~= nil then UI_SetActive(WndDraft_State.panel, false) end
end

function WndDraft_OnDraw(sender) if Draft_DrawCurrent ~= nil then Draft_DrawCurrent() end end
function WndDraft_OnReroll(sender) if Draft_Reroll ~= nil then Draft_Reroll() end end
function WndDraft_OnConfirm(sender) if Draft_ConfirmCurrent ~= nil then Draft_ConfirmCurrent() end end

print("[wnd_draft_hero] loaded")
