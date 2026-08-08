BuildingDetail_State = BuildingDetail_State or {
    panel = nil,
    refs = nil,
    snapshot = nil,
    side_id = "",
    building_id = 0,
}

local BUILDING_DETAIL_KIND = {
    camp = "主营",
    barricade = "拒马",
    tower_left = "左箭塔",
    tower_right = "右箭塔",
}

local BUILDING_DETAIL_COLOR = {
    camp = "#C2A061FF",
    barricade = "#84735FFF",
    tower_left = "#9A7651FF",
    tower_right = "#9A7651FF",
}

local function building_detail_find(
        parent, name)
    return parent ~= nil
        and UI_Find(parent, name)
        or nil
end

local function building_detail_lookup(
        snapshot, side_id, building_id)
    local side = snapshot
        and snapshot.sides
        and snapshot.sides[side_id]
        or nil
    local ordered = side
        and side.fortifications
        and side.fortifications.ordered
        or {}
    for index = 1, #ordered do
        if ordered[index].building_id
                == building_id then
            return ordered[index]
        end
    end
    return nil
end

local function building_detail_value(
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

local function building_detail_priority(kind)
    local priority = {
        barricade =
            "第一优先级：只拦截本列来袭单位",
        tower_left =
            "第二优先级：拒马之后承受攻营伤害",
        tower_right =
            "第二优先级：拒马之后承受攻营伤害",
        camp =
            "最终目标：拒马与两座箭塔之后受击",
    }
    return priority[kind] or "未定义优先级"
end

local function building_detail_parameters(
        snapshot, building)
    local rules = snapshot.presentation
        and snapshot.presentation.rules
        or {}
    if building.kind == "barricade" then
        return "独立单位；占据第 "
            .. tostring(building.col)
            .. " 列来路。\n"
            .. "该列拒马被摧毁后，敌军才能继续攻击共享箭塔层。"
    end
    if building.kind == "tower_left"
            or building.kind == "tower_right" then
        return "单发伤害 "
            .. tostring(rules.tower_damage or 0)
            .. "；攻击间隔 "
            .. tostring(rules.tower_interval_ms
                or 0)
            .. "ms；防守区域 "
            .. tostring(rules.tower_zone_rows
                or 0)
            .. " 行。\n攻城部队攻击箭塔期间仍会承受箭塔反击。"
    end
    if building.kind == "camp" then
        return "主营横跨 C2～C4，共用一份耐久。\n"
            .. "单次攻营进入主营的伤害上限 "
            .. tostring(
                rules.siege_camp_damage_cap
                    or 0)
            .. "；主营归零立即结束对局。"
    end
    return "暂无参数说明"
end

function BuildingDetail_OnLoad(panel)
    BuildingDetail_State.panel = panel
    BuildingDetail_State.refs = {
        building_icon =
            building_detail_find(
                panel, "building_icon"),
        building_name =
            building_detail_find(
                panel, "building_name"),
        building_health =
            building_detail_find(
                panel, "building_health"),
        building_state =
            building_detail_find(
                panel, "building_state"),
        position_text =
            building_detail_find(
                panel, "position_text"),
        priority_text =
            building_detail_find(
                panel, "priority_text"),
        parameter_text =
            building_detail_find(
                panel, "parameter_text"),
    }
    UI_SetActive(panel, false)
end

local function building_detail_ensure()
    if BuildingDetail_State.panel == nil then
        BuildingDetail_State.panel =
            UI_LoadPanel(
                "ui/building_detail/wnd_building_detail.xml")
    end
    return BuildingDetail_State.panel
end

local function building_detail_render()
    local snapshot =
        BuildingDetail_State.snapshot
    local building =
        building_detail_lookup(
            snapshot,
            BuildingDetail_State.side_id,
            BuildingDetail_State
                .building_id)
    local refs = BuildingDetail_State.refs
    if building == nil or refs == nil then
        return false
    end
    UI_SetColor(
        refs.building_icon,
        BUILDING_DETAIL_COLOR[
            building.kind]
            or "#D8C8A8FF")
    UI_SetText(
        refs.building_name,
        BUILDING_DETAIL_KIND[
            building.kind]
            or building.name
            or "建筑")
    UI_SetText(
        refs.building_health,
        "耐久 "
            .. tostring(
                building_detail_value(
                    snapshot,
                    building.hp_fp))
            .. "/"
            .. tostring(
                building_detail_value(
                    snapshot,
                    building.max_hp_fp)))
    UI_SetText(
        refs.building_state,
        (building.hp_fp or 0) > 0
            and "状态：运作中"
            or "状态：已摧毁")
    UI_SetText(
        refs.position_text,
        "位置：R"
            .. tostring(building.row)
            .. " / C"
            .. tostring(building.col)
            .. "　阵营："
            .. (BuildingDetail_State.side_id
                == "own" and "我方"
                or "敌方"))
    UI_SetText(
        refs.priority_text,
        building_detail_priority(
            building.kind))
    UI_SetText(
        refs.parameter_text,
        building_detail_parameters(
            snapshot, building))
    return true
end

function BuildingDetail_Open(
        snapshot, side_id, building_id)
    if type(snapshot) ~= "table"
            or (side_id ~= "own"
                and side_id ~= "enemy") then
        return false
    end
    if BattleHud_BeginExternalPopup
            ~= nil then
        BattleHud_BeginExternalPopup(
            "building_detail")
    end
    local panel = building_detail_ensure()
    if panel == nil then
        return false
    end
    BuildingDetail_State.snapshot = snapshot
    BuildingDetail_State.side_id = side_id
    BuildingDetail_State.building_id =
        building_id
    if not building_detail_render() then
        return false
    end
    UI_SetActive(panel, true)
    if UI_BringToFront ~= nil then
        UI_BringToFront(panel)
    end
    return true
end

function BuildingDetail_Close(silent)
    if BuildingDetail_State.panel ~= nil then
        UI_SetActive(
            BuildingDetail_State.panel,
            false)
    end
    if silent ~= true
            and BattleHud_State ~= nil
            and BattleHud_State.popup
                == "building_detail" then
        BattleHud_State.popup = ""
    end
end

print("[building_detail] snapshot-only building popup loaded")
