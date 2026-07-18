-- 局前点击式镶卡面板。所有操作通过 Socket manager，UI 不保存业务副本。
WndSocket_State = WndSocket_State or {
    panel = nil,
    refs = nil,
    slot_map = {},
    hand_map = {},
    bag_map = {},
}

local SOCKET_CARD_COLOR = "#FFFFFFFF"
local SOCKET_SLOT_COLOR = "gold"
local SOCKET_EMPTY_COLOR = "paper"

local RARITY_NAME = { [1] = "白", [2] = "蓝", [3] = "紫", [4] = "橙", [5] = "红" }

local function WndSocket_InventoryAddMax()
    return Socket_GetInventoryAddMax ~= nil and Socket_GetInventoryAddMax() or 2
end

local function WndSocket_HeroInfo(npc_id)
    local bridge = CS and CS.HeroDefense and CS.HeroDefense.Config and CS.HeroDefense.Config.ConfigBridge
    local row = bridge ~= nil and bridge.GetTableInfo("npc", "id", tostring(npc_id)) or nil
    local card_row = bridge ~= nil and bridge.GetTableInfo("npc_card_sprite", "npc_id", tostring(npc_id)) or nil
    return {
        name = row ~= nil and Row_GetString(row, "name", tostring(npc_id)) or tostring(npc_id),
        sprite = card_row ~= nil and Row_GetString(card_row, "card_sprite_key", "") or "",
    }
end

function WndSocket_OnLoad(panel)
    WndSocket_State.panel = panel
    local refs = {
        timer_text = UI_Find(panel, "timer_text"),
        timer_fill = UI_Find(panel, "timer_fill"),
        catalog_row_1 = UI_Find(panel, "catalog_row_1"),
        catalog_row_2 = UI_Find(panel, "catalog_row_2"),
        hint_default = UI_Find(panel, "hint_default"),
        hint_hand = UI_Find(panel, "hint_hand"),
        hint_slot = UI_Find(panel, "hint_slot"),
        hand_return_area = UI_Find(panel, "hand_return_area"),
        bag_overlay = UI_Find(panel, "bag_overlay"),
        bag_list = UI_Find(panel, "bag_list"),
        bag_empty = UI_Find(panel, "bag_empty"),
        heroes = {},
    }
    WndSocket_State.slot_map = {}
    for hero_index = 1, 3 do
        local root = UI_Find(panel, "hero_" .. hero_index)
        local hero_refs = {
            root = root,
            portrait = UI_Find(root, "portrait"),
            hero_name = UI_Find(root, "hero_name"),
            innate = UI_Find(root, "innate"),
            slots = {},
        }
        for slot_index = 1, 2 do
            local slot = UI_Find(root, "slot_" .. slot_index)
            hero_refs.slots[slot_index] = slot
            WndSocket_State.slot_map[slot] = { hero = hero_index, slot = slot_index }
        end
        refs.heroes[hero_index] = hero_refs
    end
    WndSocket_State.refs = refs
    UI_SetActive(panel, false)
    UI_SetActive(refs.bag_overlay, false)
end

local function WndSocket_EnsurePanel()
    if WndSocket_State.panel == nil then WndSocket_State.panel = UI_LoadPanel("ui/skill_socket/wnd_skill_socket.xml") end
    return WndSocket_State.panel
end

local function WndSocket_SetSlot(slot, skill_id, selected)
    local label = UI_Find(slot, "slot_name")
    local empty = UI_Find(slot, "slot_empty")
    if skill_id == nil then
        UI_SetActive(label, false)
        UI_SetActive(empty, true)
        UI_SetColor(slot, SOCKET_EMPTY_COLOR)
        return
    end
    UI_SetActive(label, true)
    UI_SetActive(empty, false)
    UI_SetText(label, Socket_GetSkillName(skill_id))
    UI_SetColor(slot, selected and SOCKET_SELECTED_COLOR or SOCKET_SLOT_COLOR)
    UI_SetColor(label, selected and "paper" or "ink")
end

local function WndSocket_CollectSet(source)
    local out = {}
    for _, value in ipairs(source or {}) do out[value] = true end
    return out
end

local function WndSocket_CollectEquipped(socket)
    local out = {}
    for _, hero_slots in ipairs(socket.slots or {}) do
        for slot_index = 1, 2 do
            local skill_id = hero_slots and hero_slots[slot_index] or nil
            if skill_id ~= nil then out[skill_id] = true end
        end
    end
    return out
end

local function WndSocket_SetCatalogCard(card, skill_id, selected, equipped)
    UI_SetText(UI_Find(card, "skill_name"), Socket_GetSkillName(skill_id))
    UI_SetText(UI_Find(card, "skill_badge"), RARITY_NAME[Socket_GetSkillRarity(skill_id)] or tostring(Socket_GetSkillRarity(skill_id)))
    UI_SetText(UI_Find(card, "skill_id"), tostring(skill_id))
    UI_SetActive(UI_Find(card, "equipped_badge"), equipped)
    UI_SetColor(card, SOCKET_CARD_COLOR)
    UI_SetColor(UI_Find(card, "skill_name"), selected and "seal" or "ink")
end

local function WndSocket_RebuildCatalog(socket)
    local refs = WndSocket_State.refs
    UI_DestroyChildren(refs.catalog_row_1)
    UI_DestroyChildren(refs.catalog_row_2)
    WndSocket_State.hand_map = {}
    local hand_set = WndSocket_CollectSet(socket.hand)
    local equipped_set = WndSocket_CollectEquipped(socket)
    for index, skill_id in ipairs(socket.catalog or {}) do
        local parent = index <= 5 and refs.catalog_row_1 or refs.catalog_row_2
        local card = UI_CreateFromTemplate(parent, "prematch_skill_card",
            "socket_catalog_" .. tostring(index) .. "_" .. tostring(skill_id))
        if card ~= nil then
            if hand_set[skill_id] and not equipped_set[skill_id] then
                WndSocket_State.hand_map[card] = skill_id
            end
            local selected = socket.selection ~= nil and socket.selection.kind == "hand" and socket.selection.a == skill_id
            WndSocket_SetCatalogCard(card, skill_id, selected, equipped_set[skill_id] == true)
        end
    end
    local inventory_max = WndSocket_InventoryAddMax()
    if (socket.inventory_added_count or 0) < inventory_max then
        local plus = UI_CreateFromTemplate(refs.catalog_row_2, "prematch_bag_plus_card", "socket_bag_plus")
        if plus ~= nil then
            UI_SetText(UI_Find(plus, "bag_count"),
                tostring(socket.inventory_added_count or 0) .. "/" .. tostring(inventory_max))
        end
    end
end

local function WndSocket_RebuildBag(socket)
    local refs = WndSocket_State.refs
    UI_DestroyChildren(refs.bag_list)
    WndSocket_State.bag_map = {}
    local available_count = 0
    for index, skill_id in ipairs(socket.inventory_skill_ids or {}) do
        local card = UI_CreateFromTemplate(refs.bag_list, "prematch_bag_skill_card",
            "socket_bag_" .. tostring(index) .. "_" .. tostring(skill_id))
        if card ~= nil then
            local can_add = Socket_CanAddInventorySkill ~= nil and Socket_CanAddInventorySkill(skill_id)
            if can_add then
                available_count = available_count + 1
                WndSocket_State.bag_map[card] = skill_id
            end
            UI_SetText(UI_Find(card, "skill_name"), Socket_GetSkillName(skill_id))
            UI_SetText(UI_Find(card, "skill_badge"), RARITY_NAME[Socket_GetSkillRarity(skill_id)] or tostring(Socket_GetSkillRarity(skill_id)))
            UI_SetText(UI_Find(card, "skill_id"), tostring(skill_id))
            UI_SetActive(UI_Find(card, "available_badge"), can_add)
            UI_SetActive(UI_Find(card, "used_badge"), not can_add)
            UI_SetColor(card, SOCKET_CARD_COLOR)
            UI_SetColor(UI_Find(card, "skill_name"), can_add and "ink" or "#7A6A58FF")
        end
    end
    UI_SetActive(refs.bag_empty, available_count == 0)
end

function WndSocket_OnCountdown(left, total)
    local refs = WndSocket_State.refs
    if refs == nil then return end
    UI_SetText(refs.timer_text, tostring(math.ceil(math.max(0, left or 0))))
    UI_SetFill(refs.timer_fill, total and total > 0 and math.max(0, left or 0) / total or 0)
end

function WndSocket_Refresh()
    local refs = WndSocket_State.refs
    local socket = Socket_GetSession ~= nil and Socket_GetSession() or nil
    if refs == nil or socket == nil then return end
    for hero_index, npc_id in ipairs(socket.heroes or {}) do
        local hero_refs = refs.heroes[hero_index]
        local info = WndSocket_HeroInfo(npc_id)
        UI_SetText(hero_refs.hero_name, info.name)
        if hero_refs.portrait ~= nil and info.sprite ~= "" then UI_SetImage(hero_refs.portrait, info.sprite) end
        local innate = Socket_GetInnateSkill(npc_id)
        UI_SetText(UI_Find(hero_refs.innate, "skill_name"), innate and Socket_GetSkillName(innate) or "")
        for slot_index = 1, 2 do
            local selected = socket.selection ~= nil and socket.selection.kind == "slot"
                and socket.selection.a == hero_index and socket.selection.b == slot_index
            WndSocket_SetSlot(hero_refs.slots[slot_index], socket.slots[hero_index][slot_index], selected)
        end
    end
    WndSocket_RebuildCatalog(socket)
    WndSocket_RebuildBag(socket)
    local selection_kind = socket.selection and socket.selection.kind or nil
    UI_SetActive(refs.hint_default, selection_kind == nil)
    UI_SetActive(refs.hint_hand, selection_kind == "hand")
    UI_SetActive(refs.hint_slot, selection_kind == "slot")
    UI_SetColor(refs.hand_return_area, selection_kind == "slot" and "gold" or "paper")
    if (socket.inventory_added_count or 0) >= WndSocket_InventoryAddMax() then
        UI_SetActive(refs.bag_overlay, false)
    end
    WndSocket_OnCountdown(
        Countdown_GetRemaining ~= nil and Countdown_GetRemaining(Socket_State.countdown_id) or 0,
        Countdown_GetDuration ~= nil and Countdown_GetDuration(Socket_State.countdown_id) or 0)
end

function WndSocket_Open()
    if WndSocket_EnsurePanel() == nil then return end
    UI_SetActive(WndSocket_State.panel, true)
    if UI_BringToFront ~= nil then UI_BringToFront(WndSocket_State.panel) end
    WndSocket_Refresh()
end

function WndSocket_Close()
    WndSocket_State.hand_map = {}
    WndSocket_State.bag_map = {}
    if WndSocket_State.refs ~= nil and WndSocket_State.refs.bag_overlay ~= nil then
        UI_SetActive(WndSocket_State.refs.bag_overlay, false)
    end
    if WndSocket_State.panel ~= nil then UI_SetActive(WndSocket_State.panel, false) end
end

function WndSocket_OnHandClick(sender)
    local skill_id = WndSocket_State.hand_map[sender]
    if skill_id ~= nil and Socket_SelectHand ~= nil then Socket_SelectHand(skill_id) end
end

function WndSocket_OnSlotClick(sender)
    local item = WndSocket_State.slot_map[sender]
    if item ~= nil and Socket_SelectSlot ~= nil then Socket_SelectSlot(item.hero, item.slot) end
end

function WndSocket_OnReturnToHand(sender)
    if Socket_ReturnSelectedToHand ~= nil then Socket_ReturnSelectedToHand() end
end

function WndSocket_OnBagOpen(sender)
    local refs = WndSocket_State.refs
    local socket = Socket_GetSession ~= nil and Socket_GetSession() or nil
    if refs == nil or socket == nil
        or (socket.inventory_added_count or 0) >= WndSocket_InventoryAddMax() then return end
    WndSocket_RebuildBag(socket)
    UI_SetActive(refs.bag_overlay, true)
    if UI_BringToFront ~= nil then UI_BringToFront(refs.bag_overlay) end
end

function WndSocket_OnBagClose(sender)
    local refs = WndSocket_State.refs
    if refs ~= nil and refs.bag_overlay ~= nil then UI_SetActive(refs.bag_overlay, false) end
end

function WndSocket_OnBagSkillClick(sender)
    local skill_id = WndSocket_State.bag_map[sender]
    if skill_id == nil or Socket_AddInventorySkill == nil then return end
    if Socket_AddInventorySkill(skill_id) then
        local socket = Socket_GetSession ~= nil and Socket_GetSession() or nil
        if socket ~= nil and (socket.inventory_added_count or 0) >= WndSocket_InventoryAddMax() then
            WndSocket_OnBagClose(sender)
        end
    end
end

function WndSocket_OnFinish(sender)
    if Socket_Complete ~= nil then Socket_Complete() end
end

print("[wnd_skill_socket] loaded")
