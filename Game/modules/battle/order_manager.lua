-- modules/battle/order_manager.lua
-- MVP-C2 core battle orders: stance/follow presets, troop squad purchase/attach,
-- and transactional squad spawning. Business state stays in Lua; no C# bridge is added.

Order_State = Order_State or {
    own_hero_order = {},
    own_hero_meta = {},
    enemy_hero_order = {},
    enemy_hero_meta = {},
    squad_handles = {},
    spawned_squad_handles = {},
    pending_squad = nil,
    squad_skus = nil,
    squads_spawned = false,
    last_error = nil,
}

-- Keep hot-reload idempotent when an older in-memory Order_State predates fields
-- introduced by this module version.
Order_State.own_hero_order = Order_State.own_hero_order or {}
Order_State.own_hero_meta = Order_State.own_hero_meta or {}
Order_State.enemy_hero_order = Order_State.enemy_hero_order or {}
Order_State.enemy_hero_meta = Order_State.enemy_hero_meta or {}
Order_State.squad_handles = Order_State.squad_handles or {}
Order_State.spawned_squad_handles = Order_State.spawned_squad_handles or {}
if Order_State.squads_spawned == nil then Order_State.squads_spawned = false end

local function Order_ConfigRow(key)
    if CS == nil or CS.HeroDefense == nil or CS.HeroDefense.Config == nil then return nil end
    return CS.HeroDefense.Config.ConfigBridge.GetTableInfo("GameConfig", "key", key)
end

local function Order_ConfigString(key, default_value)
    local row = Order_ConfigRow(key)
    if row == nil or Row_GetString == nil then return default_value end
    local value = Row_GetString(row, "value", default_value or "")
    if value == nil or value == "" then return default_value end
    return value
end

local function Order_ConfigInt(key, default_value)
    local row = Order_ConfigRow(key)
    if row == nil or Row_GetInt == nil then return default_value end
    return Row_GetInt(row, "value", default_value or 0)
end

local function Order_ConfigFloat(key, default_value)
    local row = Order_ConfigRow(key)
    if row == nil or Row_GetFloat == nil then return default_value end
    return Row_GetFloat(row, "value", default_value or 0)
end

local function Order_ConfigBool(key, default_value)
    local raw = tostring(Order_ConfigString(key, default_value and "true" or "false")):lower()
    if raw == "true" or raw == "1" then return true end
    if raw == "false" or raw == "0" then return false end
    return default_value == true
end

local function Order_ParseNumberList(raw)
    local result = {}
    for token in tostring(raw or ""):gmatch("[^,%s;]+") do
        local value = tonumber(token)
        if value ~= nil then result[#result + 1] = math.floor(value) end
    end
    return result
end

local function Order_CopyArray(source)
    local result = {}
    for index, value in ipairs(source or {}) do result[index] = value end
    return result
end

local function Order_Notify(reason, handle)
    if Event_Emit ~= nil then Event_Emit("OrderChanged", reason or "changed", handle or 0) end
end

local function Order_Fail(code)
    Order_State.last_error = code
    Order_Notify("error_" .. tostring(code or "unknown"), 0)
    return false
end

local function Order_IsCoreMode()
    if BattleV2_IsCoreMode ~= nil then return BattleV2_IsCoreMode() == true end
    local mode_id = Order_ConfigInt("core_gameplay_mode_id", 6)
    return Mode_State ~= nil and Mode_State.current_id == mode_id
end

local function Order_GetOwnUnit(handle)
    handle = tonumber(handle)
    if handle == nil or Order_State.own_hero_meta[handle] == nil then return nil end
    return Unit_GetByHandle ~= nil and Unit_GetByHandle(handle) or nil
end

local function Order_IsAlive(unit)
    return unit ~= nil and (unit.hp or 0) > 0 and unit.state ~= "die"
end

local function Order_GetUnitCell(unit)
    if unit == nil then return nil, nil end
    if Unit_GetCurrentCell ~= nil and unit.handle ~= nil then
        local row, col = Unit_GetCurrentCell(unit.handle)
        if row ~= nil then return row, col end
    end
    return unit.row, unit.col
end

local function Order_GetEnemyCell(enemy)
    if enemy == nil then return nil, nil end
    if Enemy_CurrentCell ~= nil then
        local row, col = Enemy_CurrentCell(enemy)
        if row ~= nil then return row, col end
    end
    return enemy.row, enemy.col
end

local function Order_GetNpcName(npc_id)
    local bridge = CS and CS.HeroDefense and CS.HeroDefense.Config and CS.HeroDefense.Config.ConfigBridge
    if bridge == nil then return "npc_" .. tostring(npc_id or 0) end
    local row = bridge.GetTableInfo("npc", "id", tostring(npc_id or 0))
    if row == nil or Row_GetString == nil then return "npc_" .. tostring(npc_id or 0) end
    return Row_GetString(row, "name", "npc_" .. tostring(npc_id or 0))
end

local function Order_FindSku(npc_id)
    npc_id = tonumber(npc_id)
    if npc_id == nil then return nil end
    for _, sku in ipairs(Order_GetSquadSkus()) do
        if sku.npc_id == npc_id then return sku end
    end
    return nil
end

local function Order_SyncHeroMeta(unit)
    if unit == nil or unit.handle == nil then return end
    local meta = Order_State.own_hero_meta[unit.handle]
    if meta == nil then return end
    meta.stance = unit.stance or "attack"
    meta.follow_target = unit.follow_target
    meta.squad_count = #(unit.squads or {})
end

local function Order_WouldCreateFollowCycle(handle, target_handle)
    if handle == target_handle then return true end
    local seen = {}
    local cursor = target_handle
    while cursor ~= nil and cursor ~= 0 do
        if cursor == handle or seen[cursor] then return true end
        seen[cursor] = true
        local unit = Order_GetOwnUnit(cursor)
        if not Order_IsAlive(unit) then return false end
        cursor = unit.follow_target
    end
    return false
end

function Order_ResetAll()
    if Unit_State ~= nil and Unit_State.unit_by_handle ~= nil then
        for _, unit in pairs(Unit_State.unit_by_handle) do
            if unit ~= nil and unit.order_managed == true then
                unit.stance = nil
                unit.follow_target = nil
                unit.squads = nil
                unit.squad_owner_handle = nil
                unit.order_managed = nil
                unit.order_index = nil
                unit.is_squad = nil
            end
        end
    end
    if Enemy_State ~= nil and Enemy_State.enemy_by_handle ~= nil then
        for _, enemy in pairs(Enemy_State.enemy_by_handle) do
            if enemy ~= nil and enemy.order_managed == true then
                enemy.stance = nil
                enemy.follow_target = nil
                enemy.squads = nil
                enemy.order_managed = nil
                enemy.order_index = nil
            end
        end
    end
    Order_State.own_hero_order = {}
    Order_State.own_hero_meta = {}
    Order_State.enemy_hero_order = {}
    Order_State.enemy_hero_meta = {}
    Order_State.squad_handles = {}
    Order_State.spawned_squad_handles = {}
    Order_State.pending_squad = nil
    Order_State.squad_skus = nil
    Order_State.squads_spawned = false
    Order_State.last_error = nil
end

function Order_InitOwnHero(unit, index)
    if unit == nil or unit.handle == nil then return Order_Fail("invalid_hero") end
    index = math.max(1, math.floor(tonumber(index) or 1))
    unit.stance = "attack"
    unit.follow_target = nil
    unit.squads = {}
    unit.order_managed = true
    unit.order_index = index
    unit.is_squad = false
    Order_State.own_hero_order[index] = unit.handle
    Order_State.own_hero_meta[unit.handle] = {
        handle = unit.handle,
        index = index,
        npc_id = unit.npc_id,
        name = Order_GetNpcName(unit.npc_id),
        stance = "attack",
        follow_target = nil,
        squad_count = 0,
        dead = false,
    }
    Order_State.last_error = nil
    Order_Notify("own_hero_initialized", unit.handle)
    return true
end

function Order_InitEnemyHero(enemy, index)
    if enemy == nil or enemy.handle == nil then return Order_Fail("invalid_enemy_hero") end
    index = math.max(1, math.floor(tonumber(index) or 1))
    local bot_orders = Order_ConfigBool("v2_bot_orders_enabled", true)
    enemy.stance = (bot_orders and index % 2 == 0) and "defend" or "attack"
    enemy.follow_target = nil
    enemy.squads = {}
    enemy.order_managed = true
    enemy.order_index = index
    Order_State.enemy_hero_order[index] = enemy.handle
    Order_State.enemy_hero_meta[enemy.handle] = {
        handle = enemy.handle,
        index = index,
        npc_id = enemy.npc_id,
        name = Order_GetNpcName(enemy.npc_id),
        stance = enemy.stance,
        dead = false,
    }
    Order_State.last_error = nil
    return true
end

function Order_IsCorePreparation()
    return Order_IsCoreMode()
        and BattleV2_State ~= nil
        and BattleV2_State.active == true
        and Battle_State ~= nil
        and Battle_State.phase == "Preparation"
end

function Order_IsInteractionLocked()
    if not Order_IsCoreMode() then return false end
    return not Order_IsCorePreparation()
end

function Order_GetSquadSkus()
    if Order_State.squad_skus ~= nil then return Order_State.squad_skus end
    local ids = Order_ParseNumberList(Order_ConfigString("v2_squad_npc_ids", ""))
    local definitions = {
        { key = "shield", label = "盾", price_key = "v2_squad_price_shield" },
        { key = "bow", label = "弓", price_key = "v2_squad_price_bow" },
        { key = "spear", label = "枪", price_key = "v2_squad_price_spear" },
        { key = "cavalry", label = "骑", price_key = "v2_squad_price_cavalry" },
    }
    local result = {}
    for index, definition in ipairs(definitions) do
        local npc_id = ids[index]
        local price = Order_ConfigInt(definition.price_key, 0)
        if npc_id == nil or npc_id <= 0 or price <= 0 then
            Order_State.last_error = "squad_config"
            Order_State.squad_skus = {}
            return Order_State.squad_skus
        end
        result[index] = {
            index = index,
            key = definition.key,
            label = definition.label,
            npc_id = npc_id,
            name = Order_GetNpcName(npc_id),
            price = price,
        }
    end
    Order_State.squad_skus = result
    return result
end

function Order_SelectSquadByNpcId(npc_id)
    if not Order_IsCorePreparation() then return Order_Fail("interaction_locked") end
    local sku = Order_FindSku(npc_id)
    if sku == nil then return Order_Fail("invalid_squad_sku") end
    Order_State.pending_squad = {
        index = sku.index,
        key = sku.key,
        label = sku.label,
        npc_id = sku.npc_id,
        name = sku.name,
        price = sku.price,
    }
    Order_State.last_error = nil
    Order_Notify("squad_selected", sku.npc_id)
    return true
end

function Order_HasPendingSquad()
    return Order_State.pending_squad ~= nil
end

function Order_GetPendingSquad()
    local pending = Order_State.pending_squad
    if pending == nil then return nil end
    return {
        index = pending.index,
        key = pending.key,
        label = pending.label,
        npc_id = pending.npc_id,
        name = pending.name,
        price = pending.price,
    }
end

function Order_AttachPendingToHero(handle)
    if not Order_IsCorePreparation() then return Order_Fail("interaction_locked") end
    local pending = Order_State.pending_squad
    if pending == nil then return Order_Fail("no_pending_squad") end
    local unit = Order_GetOwnUnit(handle)
    if not Order_IsAlive(unit) or unit.is_hero ~= true then return Order_Fail("invalid_hero") end
    unit.squads = unit.squads or {}
    local max_squads = math.max(1, Order_ConfigInt("v2_squad_max_per_hero", 2))
    if #unit.squads >= max_squads then return Order_Fail("squad_limit") end
    if Economy_GetGold == nil or Economy_SpendGold == nil
        or Economy_GetGold() < pending.price then
        return Order_Fail("gold")
    end
    if Economy_SpendGold(pending.price, "v2_squad_attach") ~= true then
        return Order_Fail("gold")
    end
    unit.squads[#unit.squads + 1] = pending.npc_id
    Order_State.pending_squad = nil
    Order_State.last_error = nil
    Order_SyncHeroMeta(unit)
    Order_Notify("squad_attached", unit.handle)
    return true
end

function Order_AttachPendingAtCell(row, col)
    if not Order_IsCorePreparation() then return Order_Fail("interaction_locked") end
    local unit = Unit_GetByCell ~= nil and Unit_GetByCell(tonumber(row), tonumber(col)) or nil
    if unit == nil then return Order_Fail("invalid_hero") end
    return Order_AttachPendingToHero(unit.handle)
end

function Order_SetStance(handle, stance)
    if not Order_IsCorePreparation() then return Order_Fail("interaction_locked") end
    if stance ~= "attack" and stance ~= "defend" then return Order_Fail("invalid_stance") end
    local unit = Order_GetOwnUnit(handle)
    if not Order_IsAlive(unit) or unit.is_hero ~= true then return Order_Fail("invalid_hero") end
    unit.stance = stance
    Order_State.last_error = nil
    Order_SyncHeroMeta(unit)
    Order_Notify("stance_changed", unit.handle)
    return true
end

function Order_SetFollowTarget(handle, target_handle)
    if not Order_IsCorePreparation() then return Order_Fail("interaction_locked") end
    local unit = Order_GetOwnUnit(handle)
    if not Order_IsAlive(unit) or unit.is_hero ~= true then return Order_Fail("invalid_hero") end
    target_handle = tonumber(target_handle)
    if target_handle == nil or target_handle == 0 then
        unit.follow_target = nil
        Order_State.last_error = nil
        Order_SyncHeroMeta(unit)
        Order_Notify("follow_changed", unit.handle)
        return true
    end
    local target = Order_GetOwnUnit(target_handle)
    if not Order_IsAlive(target) or target.is_hero ~= true then return Order_Fail("invalid_follow_target") end
    if Order_WouldCreateFollowCycle(unit.handle, target.handle) then
        return Order_Fail("follow_cycle")
    end
    unit.follow_target = target.handle
    Order_State.last_error = nil
    Order_SyncHeroMeta(unit)
    Order_Notify("follow_changed", unit.handle)
    return true
end

function Order_AutoRecommend()
    if not Order_IsCorePreparation() then return false, 0 end
    local skus = Order_GetSquadSkus()
    if #skus == 0 then return false, 0 end
    Order_State.pending_squad = nil
    local heroes = {}
    for index = 1, #Order_State.own_hero_order do
        local unit = Order_GetOwnUnit(Order_State.own_hero_order[index])
        if Order_IsAlive(unit) then heroes[#heroes + 1] = unit end
    end
    if #heroes == 0 then return Order_Fail("invalid_hero"), 0 end

    local max_squads = math.max(1, Order_ConfigInt("v2_squad_max_per_hero", 2))
    local slots = {}
    for round = 1, max_squads do
        for _, hero in ipairs(heroes) do
            if #(hero.squads or {}) + round <= max_squads then slots[#slots + 1] = hero end
        end
    end
    if #slots == 0 then return Order_Fail("squad_limit"), 0 end
    local desired = Order_ConfigInt("v2_recommend_squad_count", 3)
    desired = math.min(#slots, math.max(2, math.min(3, desired)))
    local attached = 0
    for attempt = 1, desired do
        local hero = slots[attempt]
        local selected = nil
        local gold = Economy_GetGold ~= nil and Economy_GetGold() or 0
        for offset = 0, #skus - 1 do
            local sku = skus[((attempt - 1 + offset) % #skus) + 1]
            if sku.price <= gold then selected = sku; break end
        end
        if selected == nil then Order_State.last_error = "gold"; break end
        Order_State.pending_squad = {
            index = selected.index,
            key = selected.key,
            label = selected.label,
            npc_id = selected.npc_id,
            name = selected.name,
            price = selected.price,
        }
        if Order_AttachPendingToHero(hero.handle) then
            attached = attached + 1
        elseif Order_State.last_error == "gold" then
            break
        end
    end
    Order_State.pending_squad = nil
    if attached > 0 then
        Order_State.last_error = nil
        Order_Notify("auto_recommend", attached)
    end
    return attached > 0, attached
end

local function Order_FindNearestEnemyGoal(unit)
    if BattleV2_FindNearestEnemy ~= nil then
        local enemy, row, col = BattleV2_FindNearestEnemy(unit)
        if enemy ~= nil then
            if BattleV2_UnitCanAttack ~= nil and BattleV2_UnitCanAttack(unit, enemy) then return nil end
            return row, col
        end
    end
    if Enemy_GetAllAlive == nil then return nil end
    local unit_row, unit_col = Order_GetUnitCell(unit)
    local best, best_row, best_col, best_dist = nil, nil, nil, nil
    for _, enemy in ipairs(Enemy_GetAllAlive()) do
        if enemy ~= nil and (enemy.hp or 0) > 0 and enemy.state ~= "die" then
            local row, col = Order_GetEnemyCell(enemy)
            if row ~= nil and unit_row ~= nil then
                local dr, dc = row - unit_row, col - unit_col
                local dist = dr * dr + dc * dc
                if best_dist == nil or dist < best_dist then
                    best, best_row, best_col, best_dist = enemy, row, col, dist
                end
            end
        end
    end
    if best ~= nil and BattleV2_UnitCanAttack ~= nil and BattleV2_UnitCanAttack(unit, best) then return nil end
    return best_row, best_col
end

local function Order_FindFollowNeighbor(unit, target)
    local unit_row, unit_col = Order_GetUnitCell(unit)
    local target_row, target_col = Order_GetUnitCell(target)
    if unit_row == nil or target_row == nil then return nil end
    if math.abs(unit_row - target_row) + math.abs(unit_col - target_col) == 1 then return nil end
    local candidates = {
        { row = target_row - 1, col = target_col },
        { row = target_row + 1, col = target_col },
        { row = target_row, col = target_col - 1 },
        { row = target_row, col = target_col + 1 },
    }
    local rows = GridState_State ~= nil and GridState_State.rows or 0
    local cols = GridState_State ~= nil and GridState_State.cols or 0
    local best, best_dist = nil, nil
    for _, cell in ipairs(candidates) do
        local in_bounds = cell.row >= 1 and cell.col >= 1 and cell.row <= rows and cell.col <= cols
        local free = in_bounds and Unit_IsAreaFree ~= nil
            and Unit_IsAreaFree(cell.row, cell.col, unit.width or 1, unit.height or 1)
        if free then
            local dr, dc = cell.row - unit_row, cell.col - unit_col
            local dist = dr * dr + dc * dc
            if best_dist == nil or dist < best_dist
                or (dist == best_dist and (cell.row < best.row
                    or (cell.row == best.row and cell.col < best.col))) then
                best, best_dist = cell, dist
            end
        end
    end
    if best == nil then return nil end
    return best.row, best.col
end

function Order_GetMoveGoal(unit)
    if not Order_IsAlive(unit) then return nil end
    if unit.follow_target ~= nil and unit.follow_target ~= 0 then
        local target = Unit_GetByHandle ~= nil and Unit_GetByHandle(unit.follow_target) or nil
        if not Order_IsAlive(target) or target.handle == unit.handle then
            unit.follow_target = nil
            if unit.squad_owner_handle ~= nil then
                unit.squad_owner_handle = nil
                unit.stance = "attack"
            end
            Order_SyncHeroMeta(unit)
        else
            return Order_FindFollowNeighbor(unit, target)
        end
    end
    if (unit.stance or "attack") == "defend" then return nil end
    return Order_FindNearestEnemyGoal(unit)
end

local function Order_EnemyWithinDefendRadius(unit, enemy, radius_sq)
    if enemy == nil or (enemy.hp or 0) <= 0 or enemy.state == "die" then return false end
    local unit_row, unit_col = Order_GetUnitCell(unit)
    local enemy_row, enemy_col = Order_GetEnemyCell(enemy)
    if unit_row == nil or enemy_row == nil then return false end
    local dr, dc = enemy_row - unit_row, enemy_col - unit_col
    return dr * dr + dc * dc <= radius_sq
end

function Order_CanAutoAttack(unit, enemy)
    if not Order_IsCoreMode() then return true end
    if not Order_IsAlive(unit) then return false end
    if (unit.stance or "attack") ~= "defend" then return true end
    local radius = math.max(0, Order_ConfigFloat("v2_defend_radius", 0))
    if radius <= 0 then return false end
    local radius_sq = radius * radius
    if enemy ~= nil then return Order_EnemyWithinDefendRadius(unit, enemy, radius_sq) end
    if Enemy_GetAllAlive == nil then return false end
    for _, candidate in ipairs(Enemy_GetAllAlive()) do
        if Order_EnemyWithinDefendRadius(unit, candidate, radius_sq) then return true end
    end
    return false
end

local function Order_GetNpcFootprint(npc_id)
    local npc = Unit_GetNpcRow ~= nil and Unit_GetNpcRow(npc_id) or nil
    local occupy_id = npc ~= nil and Row_GetInt ~= nil and Row_GetInt(npc, "occupy_id", 1) or 1
    local occupy = Unit_GetOccupy ~= nil and Unit_GetOccupy(occupy_id) or nil
    return occupy ~= nil and occupy.width or 1, occupy ~= nil and occupy.height or 1
end

local function Order_CellKey(row, col)
    return tostring(row) .. "," .. tostring(col)
end

local function Order_FootprintAvailable(row, col, width, height, reserved)
    if Unit_IsAreaFree == nil or not Unit_IsAreaFree(row, col, width, height) then return false end
    for check_row = row, row + height - 1 do
        for check_col = col, col + width - 1 do
            if reserved[Order_CellKey(check_row, check_col)] then return false end
            if Battle_IsCellInOwnZone ~= nil then
                if not Battle_IsCellInOwnZone(check_row, check_col) then return false end
            end
        end
    end
    return true
end

local function Order_ReserveFootprint(row, col, width, height, reserved)
    for check_row = row, row + height - 1 do
        for check_col = col, col + width - 1 do
            reserved[Order_CellKey(check_row, check_col)] = true
        end
    end
end

local function Order_BuildSpawnCandidates(spawn_row, spawn_cols, anchor_col)
    local rows = GridState_State ~= nil and GridState_State.rows or 0
    local cols = GridState_State ~= nil and GridState_State.cols or 0
    local preferred = {}
    for _, col in ipairs(spawn_cols) do preferred[col] = true end
    local result = {}
    for row = 1, rows do
        for col = 1, cols do
            local tier = (row == spawn_row and preferred[col]) and 0 or 1
            local distance = math.abs(row - spawn_row) + math.abs(col - anchor_col)
            result[#result + 1] = { row = row, col = col, tier = tier, distance = distance }
        end
    end
    table.sort(result, function(a, b)
        if a.tier ~= b.tier then return a.tier < b.tier end
        if a.distance ~= b.distance then return a.distance < b.distance end
        if a.row ~= b.row then return a.row < b.row end
        return a.col < b.col
    end)
    return result
end

local function Order_FindSquadSpawnCell(npc_id, spawn_row, spawn_cols, anchor_col, reserved)
    local width, height = Order_GetNpcFootprint(npc_id)
    for _, cell in ipairs(Order_BuildSpawnCandidates(spawn_row, spawn_cols, anchor_col)) do
        if Order_FootprintAvailable(cell.row, cell.col, width, height, reserved) then
            return cell.row, cell.col, width, height
        end
    end
    return nil
end

local function Order_ClearSpawnedSquads(handles)
    for _, handle in ipairs(handles or {}) do
        Order_State.squad_handles[handle] = nil
        if Unit_Destroy ~= nil then Unit_Destroy(handle) end
    end
end

function Order_SpawnAttachedSquads()
    if not Order_IsCorePreparation() then return Order_Fail("interaction_locked"), {} end
    -- Selection is only a prep-time cursor; an unmounted SKU has not spent gold
    -- and must not survive into read-only combat interactions.
    Order_State.pending_squad = nil
    if Order_State.squads_spawned then
        return true, Order_CopyArray(Order_State.spawned_squad_handles)
    end
    local spawn_row = Order_ConfigInt("v2_squad_spawn_row", 0)
    local spawn_cols = Order_ParseNumberList(Order_ConfigString("v2_squad_spawn_cols", ""))
    if spawn_row <= 0 or #spawn_cols == 0 then return Order_Fail("squad_spawn_config"), {} end

    local heroes = {}
    local max_squads = math.max(1, Order_ConfigInt("v2_squad_max_per_hero", 2))
    for index = 1, #Order_State.own_hero_order do
        local unit = Order_GetOwnUnit(Order_State.own_hero_order[index])
        if Order_IsAlive(unit) then heroes[#heroes + 1] = { unit = unit, index = index } end
    end

    local requests = {}
    for squad_index = 1, max_squads do
        for _, hero_entry in ipairs(heroes) do
            local npc_id = hero_entry.unit.squads and hero_entry.unit.squads[squad_index] or nil
            if npc_id ~= nil then
                requests[#requests + 1] = {
                    npc_id = npc_id,
                    owner = hero_entry.unit,
                    hero_index = hero_entry.index,
                }
            end
        end
    end

    local reserved, placements = {}, {}
    for _, request in ipairs(requests) do
        local anchor_col = spawn_cols[((request.hero_index - 1) % #spawn_cols) + 1]
        local row, col, width, height = Order_FindSquadSpawnCell(
            request.npc_id, spawn_row, spawn_cols, anchor_col, reserved)
        if row == nil then return Order_Fail("squad_spawn_no_space"), {} end
        Order_ReserveFootprint(row, col, width, height, reserved)
        placements[#placements + 1] = {
            npc_id = request.npc_id,
            owner = request.owner,
            row = row,
            col = col,
        }
    end

    local spawned = {}
    local level = BattleV2_State ~= nil and BattleV2_State.config ~= nil
        and BattleV2_State.config.unit_level or 1
    for _, placement in ipairs(placements) do
        local squad = Unit_Spawn ~= nil
            and Unit_Spawn(placement.npc_id, placement.row, placement.col, level) or nil
        if squad == nil then
            Order_ClearSpawnedSquads(spawned)
            Order_State.spawned_squad_handles = {}
            Order_State.squads_spawned = false
            Order_State.last_error = "squad_spawn_failed"
            return false, {}
        end
        squad.stance = "attack"
        squad.follow_target = placement.owner.handle
        squad.squad_owner_handle = placement.owner.handle
        squad.squads = {}
        squad.order_managed = true
        squad.is_squad = true
        Order_State.squad_handles[squad.handle] = true
        spawned[#spawned + 1] = squad.handle
    end
    Order_State.spawned_squad_handles = Order_CopyArray(spawned)
    Order_State.squads_spawned = true
    Order_State.last_error = nil
    Order_Notify("squads_spawned", #spawned)
    return true, spawned
end

function Order_OnTrackedUnitKilled(handle)
    handle = tonumber(handle)
    if handle == nil then return end
    local own_meta = Order_State.own_hero_meta[handle]
    if own_meta ~= nil then
        own_meta.dead = true
        own_meta.follow_target = nil
    end
    local enemy_meta = Order_State.enemy_hero_meta[handle]
    if enemy_meta ~= nil then
        enemy_meta.dead = true
        enemy_meta.follow_target = nil
    end

    local killed_unit = Unit_GetByHandle ~= nil and Unit_GetByHandle(handle) or nil
    if killed_unit ~= nil then killed_unit.follow_target = nil end

    if Unit_State ~= nil and Unit_State.unit_by_handle ~= nil then
        for _, unit in pairs(Unit_State.unit_by_handle) do
            if unit ~= nil and unit.follow_target == handle then
                unit.follow_target = nil
                if unit.squad_owner_handle == handle then
                    unit.squad_owner_handle = nil
                    unit.stance = "attack"
                end
                Order_SyncHeroMeta(unit)
            end
        end
    end
    if Order_State.squad_handles[handle] then
        Order_State.squad_handles[handle] = nil
        local alive_handles = {}
        for _, squad_handle in ipairs(Order_State.spawned_squad_handles) do
            if squad_handle ~= handle then alive_handles[#alive_handles + 1] = squad_handle end
        end
        Order_State.spawned_squad_handles = alive_handles
    end
    Order_Notify("tracked_unit_killed", handle)
end

function Order_GetHeroSummary(handle)
    handle = tonumber(handle)
    if handle == nil then return nil end
    local meta = Order_State.own_hero_meta[handle]
    local unit = Unit_GetByHandle ~= nil and Unit_GetByHandle(handle) or nil
    if meta == nil and unit == nil then return nil end
    meta = meta or {}
    local npc_id = unit ~= nil and unit.npc_id or meta.npc_id
    local follow_target = unit ~= nil and unit.follow_target or meta.follow_target
    local follow_label = "不跟随"
    if follow_target ~= nil and follow_target ~= 0 then
        local target_meta = Order_State.own_hero_meta[follow_target]
        local target = Unit_GetByHandle ~= nil and Unit_GetByHandle(follow_target) or nil
        if target ~= nil then
            follow_label = Order_GetNpcName(target.npc_id)
        elseif target_meta ~= nil then
            follow_label = target_meta.name or "已阵亡"
        else
            follow_label = "已阵亡"
        end
    end
    return {
        handle = handle,
        index = unit ~= nil and unit.order_index or meta.index,
        npc_id = npc_id,
        name = unit ~= nil and Order_GetNpcName(npc_id) or meta.name,
        stance = unit ~= nil and (unit.stance or "attack") or (meta.stance or "attack"),
        follow_target = follow_target,
        follow_label = follow_label,
        squad_count = unit ~= nil and #(unit.squads or {}) or (meta.squad_count or 0),
        max_squads = math.max(1, Order_ConfigInt("v2_squad_max_per_hero", 2)),
        alive = Order_IsAlive(unit) and not (meta ~= nil and meta.dead == true),
        readonly = not Order_IsCorePreparation(),
    }
end

print("[order_manager] loaded")
