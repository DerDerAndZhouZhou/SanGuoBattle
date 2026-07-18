-- modules/battle/occupy_score.lua
-- 对局占格归属：0 无主 / 1 玩家 / 2 敌方。逻辑独立于格子 HP 与部署状态。

Occupy_State = Occupy_State or {
    active = false,
    rows = 0,
    cols = 0,
    owners = {},
    own_count = 0,
    enemy_count = 0,
    neutral_count = 0,
    own_tint = "",
    enemy_tint = "",
}

local OWNER_NONE = 0
local OWNER_OWN = 1
local OWNER_ENEMY = 2

local function _occupy_key(row, col)
    return row * 1000 + col
end

local function _occupy_config_string(key)
    if CS == nil or CS.HeroDefense == nil or CS.HeroDefense.Config == nil then return nil end
    local row = CS.HeroDefense.Config.ConfigBridge.GetTableInfo("GameConfig", "key", key)
    if row == nil or Row_GetString == nil then return nil end
    local value = Row_GetString(row, "value", "")
    if value == nil or value == "" then return nil end
    return value
end

local function _occupy_owner_at_zone(row, col)
    if Battle_IsCellInOwnZone ~= nil and Battle_IsCellInOwnZone(row, col) then
        return OWNER_OWN
    end
    if Battle_IsCellInEnemyZone ~= nil and Battle_IsCellInEnemyZone(row, col) then
        return OWNER_ENEMY
    end
    return OWNER_NONE
end

local function _occupy_apply_tint(row, col, owner)
    if Battle_SetTileTint == nil then return end
    if owner == OWNER_OWN then
        Battle_SetTileTint(row, col, Occupy_State.own_tint)
    elseif owner == OWNER_ENEMY then
        Battle_SetTileTint(row, col, Occupy_State.enemy_tint)
    else
        Battle_SetTileTint(row, col, "")
    end
end

local function _occupy_emit_score(row, col, owner)
    if Event_Emit ~= nil then
        Event_Emit("OccupyScoreChanged", Occupy_State.own_count, Occupy_State.enemy_count,
            Occupy_State.neutral_count, row, col, owner)
    end
end

function Occupy_Reset()
    Occupy_State.active = false
    Occupy_State.rows = 0
    Occupy_State.cols = 0
    Occupy_State.owners = {}
    Occupy_State.own_count = 0
    Occupy_State.enemy_count = 0
    Occupy_State.neutral_count = 0
    Occupy_State.own_tint = ""
    Occupy_State.enemy_tint = ""
end

function Occupy_Init()
    Occupy_Reset()
    local rows = GridState_State and tonumber(GridState_State.rows) or 0
    local cols = GridState_State and tonumber(GridState_State.cols) or 0
    local own_tint = _occupy_config_string("occupy_own_tint_color")
    local enemy_tint = _occupy_config_string("occupy_enemy_tint_color")
    if rows <= 0 or cols <= 0 or own_tint == nil or enemy_tint == nil then
        print("[occupy] 网格尺寸或占格颜色配置缺失，停止初始化")
        return false
    end

    Occupy_State.active = true
    Occupy_State.rows = math.floor(rows)
    Occupy_State.cols = math.floor(cols)
    Occupy_State.own_tint = own_tint
    Occupy_State.enemy_tint = enemy_tint

    for row = 1, Occupy_State.rows do
        for col = 1, Occupy_State.cols do
            local owner = _occupy_owner_at_zone(row, col)
            Occupy_State.owners[_occupy_key(row, col)] = owner
            if owner == OWNER_OWN then
                Occupy_State.own_count = Occupy_State.own_count + 1
            elseif owner == OWNER_ENEMY then
                Occupy_State.enemy_count = Occupy_State.enemy_count + 1
            else
                Occupy_State.neutral_count = Occupy_State.neutral_count + 1
            end
            _occupy_apply_tint(row, col, owner)
        end
    end

    _occupy_emit_score(0, 0, OWNER_NONE)
    print(string.format("[occupy] init rows=%d cols=%d score=%d:%d neutral=%d",
        Occupy_State.rows, Occupy_State.cols, Occupy_State.own_count,
        Occupy_State.enemy_count, Occupy_State.neutral_count))
    return true
end

function Occupy_SetOwner(row, col, owner)
    if not Occupy_State.active then return false end
    row = math.floor(tonumber(row) or 0)
    col = math.floor(tonumber(col) or 0)
    owner = math.floor(tonumber(owner) or OWNER_NONE)
    if row < 1 or row > Occupy_State.rows or col < 1 or col > Occupy_State.cols then return false end
    if owner ~= OWNER_NONE and owner ~= OWNER_OWN and owner ~= OWNER_ENEMY then return false end

    local key = _occupy_key(row, col)
    local previous = Occupy_State.owners[key]
    if previous == owner then return false end

    if previous == OWNER_OWN then
        Occupy_State.own_count = Occupy_State.own_count - 1
    elseif previous == OWNER_ENEMY then
        Occupy_State.enemy_count = Occupy_State.enemy_count - 1
    else
        Occupy_State.neutral_count = Occupy_State.neutral_count - 1
    end

    if owner == OWNER_OWN then
        Occupy_State.own_count = Occupy_State.own_count + 1
    elseif owner == OWNER_ENEMY then
        Occupy_State.enemy_count = Occupy_State.enemy_count + 1
    else
        Occupy_State.neutral_count = Occupy_State.neutral_count + 1
    end

    Occupy_State.owners[key] = owner
    _occupy_apply_tint(row, col, owner)
    _occupy_emit_score(row, col, owner)
    return true
end

function Occupy_OnOwnUnitStep(handle, row, col)
    Occupy_SetOwner(row, col, OWNER_OWN)
end

function Occupy_OnEnemyUnitStep(handle, row, col)
    Occupy_SetOwner(row, col, OWNER_ENEMY)
end

function Occupy_GetOwner(row, col)
    return Occupy_State.owners[_occupy_key(row, col)] or OWNER_NONE
end

function Occupy_GetScore()
    return Occupy_State.own_count or 0, Occupy_State.enemy_count or 0
end

function Occupy_GetNeutralCount()
    return Occupy_State.neutral_count or 0
end
