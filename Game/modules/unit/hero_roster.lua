HeroRoster_State = HeroRoster_State or {
    by_hero_id = {},
    ordered = {},
}

local HERO_ROSTER_TROOP_NAMES = {
    [1] = "盾兵",
    [2] = "枪兵",
    [3] = "弓兵",
    [4] = "骑兵",
}

local HERO_ROSTER_FACTION_NAMES = {
    shu = "蜀",
    wei = "魏",
    wu = "吴",
}

local function HeroRoster_Config()
    return CS
        and CS.HeroDefense
        and CS.HeroDefense.Config
        and CS.HeroDefense.Config.ConfigBridge
        or nil
end

local function HeroRoster_OwnedSet()
    local owned = {}
    local profile =
        MatchSetup_GetProfile ~= nil
        and MatchSetup_GetProfile()
        or MatchPlayer_DefaultProfile
            and MatchPlayer_DefaultProfile()
            or nil
    for index = 1,
            #(profile
                and profile.unlocked_hero_ids
                or {}) do
        owned[
            profile.unlocked_hero_ids[index]] =
            true
    end
    return owned
end

local function HeroRoster_CardSprite(
        config, npc_id)
    local row = config.GetTableInfo(
        "npc_card_sprite",
        "npc_id",
        tostring(npc_id))
    if row == nil then
        return ""
    end
    local key =
        Row_GetString(
            row, "card_sprite_key", "")
    if key == ""
            or Resource_Exists == nil
            or not Resource_Exists(
                "resources/art/"
                    .. key .. ".png") then
        return ""
    end
    return key
end

local function HeroRoster_AvatarSprite(
        card_sprite)
    if card_sprite == nil
            or card_sprite == "" then
        return ""
    end
    local avatar = string.gsub(
        card_sprite,
        "_card$",
        "_avatar")
    if avatar == card_sprite
            or Resource_Exists == nil
            or not Resource_Exists(
                "resources/art/"
                    .. avatar .. ".png") then
        return card_sprite
    end
    return avatar
end

local function HeroRoster_SkillName(
        config, skill_id)
    local row = config.GetTableInfo(
        "hero_innate_skill",
        "id",
        tostring(skill_id))
    return row ~= nil
        and Row_GetString(
            row, "name", "")
        or ""
end

function HeroRoster_Refresh()
    local config = HeroRoster_Config()
    HeroRoster_State.by_hero_id = {}
    HeroRoster_State.ordered = {}
    if config == nil
            or Row_ListToArray == nil then
        return false
    end
    local owned = HeroRoster_OwnedSet()
    local rows =
        Row_ListToArray(
            config.GetTableList(
                "hero_combat"))
    for index = 1, #rows do
        local row = rows[index]
        local hero_id =
            Row_GetInt(row, "id", 0)
        if hero_id > 0 then
            local npc_id =
                Row_GetInt(
                    row, "npc_id", 0)
            local troop_type =
                Row_GetInt(
                    row, "troop_type", 0)
            local skill_id =
                Row_GetInt(
                    row,
                    "innate_skill_id",
                    0)
            local card_sprite =
                HeroRoster_CardSprite(
                    config, npc_id)
            local item = {
                id = hero_id,
                hero_id = hero_id,
                npc_id = npc_id,
                name =
                    Row_GetString(
                        row,
                        "name",
                        tostring(hero_id)),
                faction =
                    Row_GetString(
                        row,
                        "faction",
                        ""),
                faction_name =
                    HERO_ROSTER_FACTION_NAMES[
                        Row_GetString(
                            row,
                            "faction",
                            "")]
                    or "",
                troop_type = troop_type,
                troop_name =
                    HERO_ROSTER_TROOP_NAMES[
                        troop_type]
                    or "",
                role =
                    Row_GetString(
                        row, "role", ""),
                max_hp =
                    Row_GetInt(
                        row, "max_hp", 0),
                hero_dps =
                    Row_GetInt(
                        row, "hero_dps", 0),
                innate_skill_id = skill_id,
                skill_name =
                    HeroRoster_SkillName(
                        config, skill_id),
                sprite = card_sprite,
                avatar_sprite =
                    HeroRoster_AvatarSprite(
                        card_sprite),
                owned =
                    owned[hero_id] == true,
            }
            HeroRoster_State.by_hero_id[
                hero_id] = item
            HeroRoster_State.ordered[
                #HeroRoster_State.ordered + 1] =
                item
        end
    end
    table.sort(
        HeroRoster_State.ordered,
        function(left, right)
            return left.hero_id
                < right.hero_id
        end)
    return #HeroRoster_State.ordered == 15
end

function HeroRoster_Get(hero_id)
    if #HeroRoster_State.ordered == 0 then
        HeroRoster_Refresh()
    end
    return HeroRoster_State.by_hero_id[
        tonumber(hero_id) or 0]
end

function HeroRoster_ListAll()
    HeroRoster_Refresh()
    local result = {}
    for index = 1,
            #HeroRoster_State.ordered do
        result[index] =
            HeroRoster_State.ordered[index]
    end
    return result
end

print("[hero_roster] 15-hero Match catalog loaded")
