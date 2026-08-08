HeroDetail_State = HeroDetail_State or {
    panel = nil,
    refs = nil,
    snapshot = nil,
    side_id = "",
    hero_id = 0,
    slot_index = 0,
}

local HERO_DETAIL_FACTION = {
    shu = "蜀",
    wei = "魏",
    wu = "吴",
}

local function hero_detail_find(parent, name)
    return parent ~= nil
        and UI_Find(parent, name)
        or nil
end

local function hero_detail_list_find(
        list, field, value)
    for index = 1, #(list or {}) do
        if list[index][field] == value then
            return list[index]
        end
    end
    return nil
end

local function hero_detail_find_hero(
        snapshot, side_id, hero_id)
    local side = snapshot
        and snapshot.sides
        and snapshot.sides[side_id]
        or nil
    for index = 1,
            #(side and side.heroes or {}) do
        if side.heroes[index].hero_id
                == hero_id then
            return side.heroes[index], side
        end
    end
    return nil, side
end

local function hero_detail_value(
        snapshot, value_fp)
    local scale = snapshot
        and snapshot.presentation
        and snapshot.presentation.rules
        and snapshot.presentation.rules
            .fixed_point_scale
        or 100
    return math.max(
        0,
        math.floor(
            (value_fp or 0) / scale + 0.5))
end

local function hero_detail_portrait(
        node, hero_id)
    local info = HeroRoster_Get ~= nil
        and HeroRoster_Get(hero_id)
        or nil
    if node ~= nil and info ~= nil
            and info.sprite ~= nil
            and info.sprite ~= "" then
        UI_SetImage(node, info.sprite)
        UI_SetColor(node, "#FFFFFFFF")
    elseif node ~= nil then
        UI_SetColor(node, "#D8C8A8FF")
    end
end

function HeroDetail_OnLoad(panel)
    HeroDetail_State.panel = panel
    HeroDetail_State.refs = {
        portrait =
            hero_detail_find(
                panel, "portrait"),
        hero_name =
            hero_detail_find(
                panel, "hero_name"),
        hero_meta =
            hero_detail_find(
                panel, "hero_meta"),
        hero_health =
            hero_detail_find(
                panel, "hero_health"),
        hero_state =
            hero_detail_find(
                panel, "hero_state"),
        skill_text =
            hero_detail_find(
                panel, "skill_text"),
        passive_text =
            hero_detail_find(
                panel, "passive_text"),
    }
    UI_SetActive(panel, false)
end

local function hero_detail_ensure()
    if HeroDetail_State.panel == nil then
        HeroDetail_State.panel =
            UI_LoadPanel(
                "ui/hero_detail/wnd_hero_detail.xml")
    end
    return HeroDetail_State.panel
end

local function hero_detail_render()
    local snapshot = HeroDetail_State.snapshot
    local hero, side =
        hero_detail_find_hero(
            snapshot,
            HeroDetail_State.side_id,
            HeroDetail_State.hero_id)
    local refs = HeroDetail_State.refs
    if hero == nil or refs == nil then
        return false
    end
    local presentation =
        snapshot.presentation or {}
    local troop =
        hero_detail_list_find(
            presentation.troops,
            "troop_type",
            hero.troop_type)
    local innate_skill =
        hero_detail_list_find(
            presentation.innate_skills,
            "id",
            hero.innate_skill_id)
    local passive =
        hero_detail_list_find(
            presentation.passives,
            "id",
            hero.passive_id)
    local current_hp =
        hero_detail_value(
            snapshot, hero.hp_fp)
    local maximum_hp =
        hero_detail_value(
            snapshot, hero.max_hp_fp)
    hero_detail_portrait(
        refs.portrait, hero.hero_id)
    UI_SetText(
        refs.hero_name,
        (HERO_DETAIL_FACTION[
            hero.faction] or hero.faction)
            .. "·" .. hero.name)
    UI_SetText(
        refs.hero_meta,
        (troop and troop.name
            or "未知兵种")
            .. "｜" .. tostring(
                hero.role or "")
            .. "\n普通输出 "
            .. tostring(
                hero_detail_value(
                    snapshot,
                    hero.hero_dps_fp))
            .. "｜攻击距离 "
            .. tostring(
                hero.attack_range or 0))
    UI_SetText(
        refs.hero_health,
        "武将生命 "
            .. tostring(current_hp)
            .. "/" .. tostring(maximum_hp))
    local slot_text =
        hero.active_slot ~= 0
            and ("上阵槽 "
                .. tostring(hero.active_slot))
            or "候选武将"
    if HeroDetail_State.slot_index ~= 0 then
        slot_text = "查看槽位 "
            .. tostring(
                HeroDetail_State.slot_index)
    end
    UI_SetText(
        refs.hero_state,
        (hero.alive and "存活" or "阵亡")
            .. "｜" .. slot_text
            .. "｜阵营 "
            .. (HeroDetail_State.side_id
                == "own" and "我方"
                or "敌方"))
    UI_SetText(
        refs.skill_text,
        (innate_skill
            and innate_skill.name
            or "未配置")
            .. "\n首次释放 "
            .. tostring(
                innate_skill
                    and innate_skill
                        .first_cast_ms
                    or 0)
            .. "ms；冷却 "
            .. tostring(
                innate_skill
                    and innate_skill
                        .cooldown_ms
                    or 0)
            .. "ms；目标 "
            .. tostring(
                innate_skill
                    and innate_skill
                        .ready_target
                    or "无"))
    UI_SetText(
        refs.passive_text,
        (passive and passive.name
            or "未配置")
            .. "\n"
            .. (passive
                and passive.description
                or "该武将没有已绑定被动。"))
    return true
end

function HeroDetail_Open(
        snapshot, side_id, hero_id,
        slot_index)
    if type(snapshot) ~= "table"
            or (side_id ~= "own"
                and side_id ~= "enemy") then
        return false
    end
    if BattleHud_BeginExternalPopup
            ~= nil then
        BattleHud_BeginExternalPopup(
            "hero_detail")
    end
    local panel = hero_detail_ensure()
    if panel == nil then
        return false
    end
    HeroDetail_State.snapshot = snapshot
    HeroDetail_State.side_id = side_id
    HeroDetail_State.hero_id = hero_id
    HeroDetail_State.slot_index =
        slot_index or 0
    if not hero_detail_render() then
        return false
    end
    UI_SetActive(panel, true)
    if UI_BringToFront ~= nil then
        UI_BringToFront(panel)
    end
    return true
end

function HeroDetail_Close(silent)
    if HeroDetail_State.panel ~= nil then
        UI_SetActive(
            HeroDetail_State.panel,
            false)
    end
    if silent ~= true
            and BattleHud_State ~= nil
            and BattleHud_State.popup
                == "hero_detail" then
        BattleHud_State.popup = ""
    end
end

print("[hero_detail] snapshot-only detail popup loaded")
