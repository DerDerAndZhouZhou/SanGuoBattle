-- 局前镶卡：周池 9 + 行囊手动补至多 2、预镶推荐、点击式调整与超时填充。
Socket_State = Socket_State or { countdown_id = "prematch_socket" }

local SOCKET_POOL_RETRY_PER_CARD = 64
local SOCKET_HERO_COUNT = 3
local SOCKET_EDITABLE_SLOTS = 2
local SOCKET_WEEKLY_CARD_COUNT = 9
local SOCKET_INVENTORY_ADD_MAX = 2

function Socket_GetSession()
    local session = PreMatch_State and PreMatch_State.session or nil
    return session and session.socket or nil
end

function Socket_GetInventoryAddMax()
    return SOCKET_INVENTORY_ADD_MAX
end

local function Socket_CopyList(source)
    local out = {}
    for i, value in ipairs(source or {}) do out[i] = value end
    return out
end

local function Socket_CopySet(source)
    local out = {}
    for key, value in pairs(source or {}) do out[key] = value end
    return out
end

local function Socket_ListContains(source, expected)
    for _, value in ipairs(source or {}) do
        if value == expected then return true end
    end
    return false
end

local function Socket_CollectPoolSkillIds(pool_id, excluded)
    local out, seen = {}, {}
    local rows = Pool_GetEntries ~= nil and Pool_GetEntries(pool_id) or {}
    for _, row in ipairs(rows or {}) do
        local fixed = Row_GetInt ~= nil and Row_GetInt(row, "gen_id", 0) or 0
        if fixed > 0 and not excluded[fixed] and not seen[fixed] then
            seen[fixed] = true
            out[#out + 1] = fixed
        end
        local ids = Row_GetIntArray ~= nil and Row_GetIntArray(row, "gen_id_set") or {}
        for _, skill_id in ipairs(ids or {}) do
            if skill_id > 0 and not excluded[skill_id] and not seen[skill_id] then
                seen[skill_id] = true
                out[#out + 1] = skill_id
            end
        end
    end
    return out
end

function Socket_DrawUniqueSkillIds(pool_id, count, excluded)
    local result = {}
    local used = Socket_CopySet(excluded)
    count = math.max(0, tonumber(count) or 0)

    if Pool_Generate ~= nil then
        local attempts = 0
        while #result < count and attempts < count * SOCKET_POOL_RETRY_PER_CARD do
            attempts = attempts + 1
            local product = Pool_Generate(pool_id, { prematch = true })
            local skill_id = product and tonumber(product.skill_card_id) or nil
            if skill_id ~= nil and skill_id > 0 and not used[skill_id] then
                used[skill_id] = true
                result[#result + 1] = skill_id
            end
        end
    end

    if #result < count then
        local candidates = Socket_CollectPoolSkillIds(pool_id, used)
        while #result < count and #candidates > 0 do
            local pick = math.random(1, #candidates)
            local skill_id = table.remove(candidates, pick)
            used[skill_id] = true
            result[#result + 1] = skill_id
        end
    end
    return result
end

local function Socket_GetSkillRow(skill_id)
    local bridge = CS and CS.HeroDefense and CS.HeroDefense.Config and CS.HeroDefense.Config.ConfigBridge
    if bridge == nil then return nil end
    return bridge.GetTableInfo("skill", "id", tostring(skill_id))
end

function Socket_GetSkillName(skill_id)
    local row = Socket_GetSkillRow(skill_id)
    return row ~= nil and Row_GetString(row, "name", "技能" .. tostring(skill_id)) or ("技能" .. tostring(skill_id))
end

function Socket_GetSkillRarity(skill_id)
    local row = Socket_GetSkillRow(skill_id)
    return row ~= nil and Row_GetInt(row, "rarity", 0) or 0
end

function Socket_GetInnateSkill(npc_id)
    local bridge = CS and CS.HeroDefense and CS.HeroDefense.Config and CS.HeroDefense.Config.ConfigBridge
    if bridge == nil then return nil end
    local row = bridge.GetTableInfo("npc", "id", tostring(npc_id))
    local ids = row ~= nil and Row_GetIntArray(row, "skill_ids") or {}
    return ids and ids[1] or nil
end

local function Socket_SortByRecommendation(ids)
    table.sort(ids, function(a, b)
        local rarity_a, rarity_b = Socket_GetSkillRarity(a), Socket_GetSkillRarity(b)
        if rarity_a ~= rarity_b then return rarity_a > rarity_b end
        return a < b
    end)
end

local function Socket_NotifyUi()
    if WndSocket_Refresh ~= nil then WndSocket_Refresh() end
end

local function Socket_OnTick(left, total)
    if WndSocket_OnCountdown ~= nil then WndSocket_OnCountdown(left, total) end
end

function Socket_CancelTimer()
    if Countdown_Cancel ~= nil then Countdown_Cancel(Socket_State.countdown_id) end
end

local function Socket_RemoveHandSkill(socket, skill_id)
    for index, value in ipairs(socket.hand) do
        if value == skill_id then
            table.remove(socket.hand, index)
            return true
        end
    end
    return false
end

function Socket_CanAddInventorySkill(skill_id)
    local socket = Socket_GetSession()
    skill_id = tonumber(skill_id)
    if socket == nil or skill_id == nil
        or (socket.inventory_added_count or 0) >= SOCKET_INVENTORY_ADD_MAX then return false end
    if not Socket_ListContains(socket.inventory_skill_ids, skill_id) then return false end
    if Socket_ListContains(socket.catalog, skill_id) then return false end
    return true
end

function Socket_AddInventorySkill(skill_id)
    local socket = Socket_GetSession()
    skill_id = tonumber(skill_id)
    if socket == nil or not Socket_CanAddInventorySkill(skill_id) then return false end

    socket.hand[#socket.hand + 1] = skill_id
    socket.catalog[#socket.catalog + 1] = skill_id
    socket.inventory_added[skill_id] = true
    socket.inventory_added_count = (socket.inventory_added_count or 0) + 1
    Socket_NotifyUi()
    return true
end

local function Socket_SelectionIs(selection, kind, a, b)
    return selection ~= nil and selection.kind == kind and selection.a == a and selection.b == b
end

function Socket_SelectHand(skill_id)
    local socket = Socket_GetSession()
    skill_id = tonumber(skill_id)
    if socket == nil or skill_id == nil then return false end
    local found = false
    for _, value in ipairs(socket.hand) do if value == skill_id then found = true; break end end
    if not found then return false end

    if Socket_SelectionIs(socket.selection, "hand", skill_id, nil) then
        socket.selection = nil
    else
        socket.selection = { kind = "hand", a = skill_id }
    end
    Socket_NotifyUi()
    return true
end

function Socket_SelectSlot(hero_index, slot_index)
    local socket = Socket_GetSession()
    hero_index, slot_index = tonumber(hero_index), tonumber(slot_index)
    if socket == nil or hero_index == nil or slot_index == nil or socket.slots[hero_index] == nil
        or slot_index < 1 or slot_index > SOCKET_EDITABLE_SLOTS then return false end
    local current = socket.slots[hero_index][slot_index]
    local selected = socket.selection

    if selected ~= nil and selected.kind == "hand" then
        if current ~= nil then return false end -- v1.1：手牌只能点空槽；占用槽须先卸下。
        if not Socket_RemoveHandSkill(socket, selected.a) then return false end
        socket.slots[hero_index][slot_index] = selected.a
        socket.selection = nil
        Socket_NotifyUi()
        return true
    end

    if selected ~= nil and selected.kind == "slot" then
        if Socket_SelectionIs(selected, "slot", hero_index, slot_index) then
            socket.selection = nil
        else
            local source = socket.slots[selected.a] and socket.slots[selected.a][selected.b] or nil
            if source == nil then socket.selection = nil; Socket_NotifyUi(); return false end
            socket.slots[selected.a][selected.b] = current
            socket.slots[hero_index][slot_index] = source
            socket.selection = nil
        end
        Socket_NotifyUi()
        return true
    end

    if current == nil then return false end
    socket.selection = { kind = "slot", a = hero_index, b = slot_index }
    Socket_NotifyUi()
    return true
end

function Socket_ReturnSelectedToHand()
    local socket = Socket_GetSession()
    if socket == nil or socket.selection == nil then return false end
    if socket.selection.kind == "hand" then
        socket.selection = nil
        Socket_NotifyUi()
        return true
    end
    if socket.selection.kind ~= "slot" then return false end
    local hero_index, slot_index = socket.selection.a, socket.selection.b
    local skill_id = socket.slots[hero_index] and socket.slots[hero_index][slot_index] or nil
    if skill_id == nil then return false end
    socket.slots[hero_index][slot_index] = nil
    socket.hand[#socket.hand + 1] = skill_id
    Socket_SortByRecommendation(socket.hand)
    socket.selection = nil
    Socket_NotifyUi()
    return true
end

function Socket_FillEmptyRecommended()
    local socket = Socket_GetSession()
    if socket == nil then return false end
    Socket_SortByRecommendation(socket.hand)
    for hero_index = 1, SOCKET_HERO_COUNT do
        for slot_index = 1, SOCKET_EDITABLE_SLOTS do
            if socket.slots[hero_index][slot_index] == nil then
                if #socket.hand == 0 then return false end
                socket.slots[hero_index][slot_index] = table.remove(socket.hand, 1)
            end
        end
    end
    socket.selection = nil
    Socket_NotifyUi()
    return true
end

function Socket_FillEmptyRandom()
    local socket = Socket_GetSession()
    if socket == nil then return false end
    for hero_index = 1, SOCKET_HERO_COUNT do
        for slot_index = 1, SOCKET_EDITABLE_SLOTS do
            if socket.slots[hero_index][slot_index] == nil then
                if #socket.hand == 0 then return false end
                local pick = math.random(1, #socket.hand)
                socket.slots[hero_index][slot_index] = table.remove(socket.hand, pick)
            end
        end
    end
    socket.selection = nil
    Socket_NotifyUi()
    return true
end

function Socket_BuildLoadout()
    local socket = Socket_GetSession()
    if socket == nil then return nil end
    local loadout = {}
    for hero_index, npc_id in ipairs(socket.heroes) do
        loadout[npc_id] = {
            socket.slots[hero_index][1],
            socket.slots[hero_index][2],
        }
    end
    return loadout
end

function Socket_Complete()
    local socket = Socket_GetSession()
    if socket == nil then return false end
    -- 手动提前完成或倒计时到期时，按规格随机补齐仍为空的槽位。
    if not Socket_FillEmptyRandom() then
        PreMatch_Abort("socket_cards_insufficient")
        return false
    end
    local loadout = Socket_BuildLoadout()
    if loadout == nil then return false end
    Socket_CancelTimer()
    return PreMatch_Complete(loadout)
end

function Socket_Start(heroes)
    local session = PreMatch_State and PreMatch_State.session or nil
    if session == nil or #heroes ~= SOCKET_HERO_COUNT then return false end
    local profile = PreMatch_GetProfile()
    local inventory = Socket_CopyList(profile and profile.inventory_skill_ids or {})
    local excluded = {}
    for _, skill_id in ipairs(inventory) do excluded[skill_id] = true end
    local pool_id = PreMatch_GetConfigInt("prematch_socket_pool_id", 0)
    local weekly = Socket_DrawUniqueSkillIds(pool_id, SOCKET_WEEKLY_CARD_COUNT, excluded)
    if #weekly < SOCKET_WEEKLY_CARD_COUNT then
        PreMatch_Abort("socket_pool_exhausted")
        return false
    end

    Socket_SortByRecommendation(weekly)

    local socket = {
        heroes = Socket_CopyList(heroes),
        hand = Socket_CopyList(weekly),
        catalog = Socket_CopyList(weekly),
        inventory_skill_ids = inventory,
        inventory_added = {},
        inventory_added_count = 0,
        slots = { {}, {}, {} },
        selection = nil,
        dealt_count = SOCKET_WEEKLY_CARD_COUNT,
    }
    session.socket = socket
    if not Socket_FillEmptyRecommended() then
        PreMatch_Abort("socket_prefill_failed")
        return false
    end

    PreMatch_SetStage("SocketSkill")
    local seconds = PreMatch_GetConfigFloat("prematch_socket_seconds", 20)
    if Countdown_Start == nil or not Countdown_Start(Socket_State.countdown_id, seconds, Socket_OnTick, Socket_Complete) then
        PreMatch_Abort("socket_countdown_unavailable")
        return false
    end
    Socket_NotifyUi()
    return true
end

function Socket_GenerateBotLoadout(bot_heroes)
    if bot_heroes == nil or #bot_heroes ~= SOCKET_HERO_COUNT then return nil end
    local pool_id = PreMatch_GetConfigInt("prematch_socket_pool_id", 0)
    local cards = Socket_DrawUniqueSkillIds(pool_id, SOCKET_HERO_COUNT * SOCKET_EDITABLE_SLOTS, {})
    if #cards < SOCKET_HERO_COUNT * SOCKET_EDITABLE_SLOTS then return nil end
    local loadout, cursor = {}, 1
    for _, npc_id in ipairs(bot_heroes) do
        loadout[npc_id] = { cards[cursor], cards[cursor + 1] }
        cursor = cursor + 2
    end
    return loadout
end

print("[socket_manager] loaded")
