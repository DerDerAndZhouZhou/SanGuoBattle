WndMainMenu_State = WndMainMenu_State or {
    panel = nil,
    refs = nil,
    current_tab = "battle",
    hero_grid_built = false,
    hero_card_map = {},
    last_error = "",
}

local MAIN_MENU_HERO_COLUMNS = 3
local MAIN_MENU_FACTION_COLORS = {
    shu = "#A8C68FFF",
    wei = "#A9B8CCFF",
    wu = "#D5A39BFF",
}

local function main_menu_config_string(
        key, default_value)
    local bridge = CS
        and CS.HeroDefense
        and CS.HeroDefense.Config
        and CS.HeroDefense.Config.ConfigBridge
        or nil
    if bridge == nil or Row_GetString == nil then
        return default_value
    end
    local row = bridge.GetTableInfo(
        "GameConfig", "key", key)
    if row == nil then
        return default_value
    end
    local value = Row_GetString(
        row, "value", default_value or "")
    if value == nil or value == "" then
        return default_value
    end
    return value
end

local function main_menu_banner_key()
    local key = main_menu_config_string(
        "main_menu_banner_key",
        "ui/guofeng/banner_core")
    if Resource_Exists ~= nil
            and not Resource_Exists(
                "resources/art/"
                    .. key .. ".png") then
        return "ui/guofeng/banner_core"
    end
    return key
end

function MainMenu_OnLoad(panel)
    WndMainMenu_State.panel = panel
    WndMainMenu_State.refs = {
        battle_tab = UI_Find(
            panel, "battle_tab"),
        hero_tab = UI_Find(
            panel, "hero_tab"),
        tab_battle = UI_Find(
            panel, "tab_battle"),
        tab_hero = UI_Find(
            panel, "tab_hero"),
        tab_battle_label = UI_Find(
            UI_Find(panel, "tab_battle"),
            "label"),
        tab_hero_label = UI_Find(
            UI_Find(panel, "tab_hero"),
            "label"),
        mode_banner = UI_Find(
            panel, "mode_banner"),
        mode_title = UI_Find(
            panel, "mode_title"),
        mode_subtitle = UI_Find(
            panel, "mode_subtitle"),
        mode_chips = UI_Find(
            panel, "mode_chips"),
        player_progress = UI_Find(
            panel, "player_progress"),
        hero_grid_list = UI_Find(
            panel, "hero_grid_list"),
        hero_detail_name = UI_Find(
            panel, "hero_detail_name"),
        hero_detail_portrait = UI_Find(
            panel, "hero_detail_portrait"),
        hero_detail_stats = UI_Find(
            panel, "hero_detail_stats"),
        error_text = UI_Find(
            panel, "error_text"),
    }
    WndMainMenu_State.hero_grid_built = false
    WndMainMenu_State.hero_card_map = {}
end

local function main_menu_ensure_panel()
    if WndMainMenu_State.panel == nil then
        WndMainMenu_State.panel =
            UI_LoadPanel(
                "ui/main_menu/wnd_main_menu.xml")
    end
    return WndMainMenu_State.panel
end

local function main_menu_set_hero_card(
        card, hero)
    if card == nil then
        return
    end
    UI_SetActive(card, hero ~= nil)
    if hero == nil then
        return
    end
    WndMainMenu_State.hero_card_map[
        card] = hero
    local portrait = UI_Find(
        card, "portrait")
    if portrait ~= nil then
        if hero.sprite ~= nil
                and hero.sprite ~= "" then
            UI_SetImage(
                portrait, hero.sprite)
            UI_SetColor(
                portrait, "#FFFFFFFF")
        else
            UI_SetColor(
                portrait,
                MAIN_MENU_FACTION_COLORS[
                    hero.faction]
                    or "#D8C8A8FF")
        end
    end
    UI_SetText(
        UI_Find(card, "hero_name"),
        (hero.faction_name or "")
            .. "·" .. (hero.name or ""))
    UI_SetText(
        UI_Find(card, "hero_info"),
        (hero.troop_name or "")
            .. "｜" .. (hero.role or "")
            .. "\n生命 " .. tostring(
                hero.max_hp or 0)
            .. "　输出 " .. tostring(
                hero.hero_dps or 0)
            .. "\n自带：" .. (
                hero.skill_name or ""))
    UI_SetText(
        UI_Find(card, "owned_badge"),
        hero.owned
            and "已解锁"
            or "未解锁")
    UI_SetColor(
        card,
        hero.owned
            and "#F2E6CCD9"
            or "#A6A29AE0")
end

local function main_menu_set_detail_portrait(
        node, hero)
    if node == nil then
        return
    end
    if hero ~= nil
            and hero.sprite ~= nil
            and hero.sprite ~= "" then
        UI_SetImage(node, hero.sprite)
        UI_SetColor(node, "#FFFFFFFF")
    else
        UI_SetColor(node, "#D8C8A8FF")
    end
end

function MainMenu_BuildHeroGrid()
    local refs = WndMainMenu_State.refs
    if refs == nil
            or refs.hero_grid_list == nil
            or HeroRoster_ListAll == nil then
        return
    end
    UI_DestroyChildren(
        refs.hero_grid_list)
    WndMainMenu_State.hero_card_map = {}
    local heroes = HeroRoster_ListAll()
    local row_count = math.ceil(
        #heroes / MAIN_MENU_HERO_COLUMNS)
    for row_index = 1, row_count do
        local row = UI_CreateFromTemplate(
            refs.hero_grid_list,
            "main_hero_row",
            "main_menu_hero_row_"
                .. tostring(row_index))
        if row ~= nil then
            for column_index = 1,
                    MAIN_MENU_HERO_COLUMNS do
                local card = UI_Find(
                    row,
                    "slot_"
                        .. tostring(
                            column_index))
                local item_index =
                    (row_index - 1)
                        * MAIN_MENU_HERO_COLUMNS
                        + column_index
                main_menu_set_hero_card(
                    card,
                    heroes[item_index])
            end
        end
    end
    WndMainMenu_State.hero_grid_built = true
    if refs.player_progress ~= nil then
        local owned_count = 0
        for index = 1, #heroes do
            if heroes[index].owned then
                owned_count =
                    owned_count + 1
            end
        end
        UI_SetText(
            refs.player_progress,
            "武将图鉴 "
                .. tostring(owned_count)
                .. " / "
                .. tostring(#heroes))
    end
end

function MainMenu_OnHeroCard(sender)
    local hero =
        WndMainMenu_State.hero_card_map[
            sender]
    local refs = WndMainMenu_State.refs
    if hero == nil or refs == nil then
        return
    end
    UI_SetText(
        refs.hero_detail_name,
        (hero.faction_name or "")
            .. "·" .. (hero.name or ""))
    UI_SetText(
        refs.hero_detail_stats,
        (hero.troop_name or "")
            .. "｜" .. (hero.role or "")
            .. "　生命 " .. tostring(
                hero.max_hp or 0)
            .. "　普通输出 "
            .. tostring(hero.hero_dps or 0)
            .. "\n自带技能："
            .. (hero.skill_name or "")
            .. "　状态："
            .. (hero.owned
                and "已解锁"
                or "未解锁"))
    main_menu_set_detail_portrait(
        refs.hero_detail_portrait,
        hero)
end

function MainMenu_ShowTab(tab_name)
    local refs = WndMainMenu_State.refs
    if refs == nil then
        return
    end
    if tab_name ~= "hero" then
        tab_name = "battle"
    end
    local battle_selected =
        tab_name == "battle"
    UI_SetActive(
        refs.battle_tab,
        battle_selected)
    UI_SetActive(
        refs.hero_tab,
        not battle_selected)
    UI_SetColor(
        refs.tab_battle,
        battle_selected
            and "seal" or "paper")
    UI_SetColor(
        refs.tab_hero,
        battle_selected
            and "paper" or "seal")
    UI_SetColor(
        refs.tab_battle_label,
        battle_selected
            and "paper" or "ink")
    UI_SetColor(
        refs.tab_hero_label,
        battle_selected
            and "ink" or "paper")
    WndMainMenu_State.current_tab =
        tab_name
    if tab_name == "hero"
            and not WndMainMenu_State
                .hero_grid_built then
        MainMenu_BuildHeroGrid()
    end
end

function MainMenu_OnTabBattle()
    MainMenu_ShowTab("battle")
end

function MainMenu_OnTabHero()
    MainMenu_ShowTab("hero")
end

function MainMenu_ShowError(message)
    WndMainMenu_State.last_error =
        tostring(message or "")
    local refs = WndMainMenu_State.refs
    if refs ~= nil
            and refs.error_text ~= nil then
        UI_SetText(
            refs.error_text,
            WndMainMenu_State.last_error)
    end
end

function MainMenu_OnStartBattle()
    MainMenu_ShowError("")
    if MatchSetup_Begin == nil
            or WndMatchSetup_Open == nil then
        MainMenu_ShowError(
            "局前流程尚未加载")
        return
    end
    local started, snapshot_or_error =
        MatchSetup_Begin()
    if not started then
        MainMenu_ShowError(
            "无法开始对局："
                .. tostring(
                    snapshot_or_error))
        return
    end
    MainMenu_Close()
    WndMatchSetup_Open(
        snapshot_or_error)
end

function MainMenu_Open()
    local panel =
        main_menu_ensure_panel()
    if panel == nil then
        return
    end
    UI_SetActive(panel, true)
    if UI_BringToFront ~= nil then
        UI_BringToFront(panel)
    end
    local refs = WndMainMenu_State.refs
    if refs ~= nil then
        UI_SetImage(
            refs.mode_banner,
            main_menu_banner_key())
        UI_SetText(
            refs.mode_title,
            main_menu_config_string(
                "main_menu_mode_title",
                "演武对局"))
        UI_SetText(
            refs.mode_subtitle,
            main_menu_config_string(
                "main_menu_mode_subtitle",
                "六将成军，三将轮战"))
        local chips =
            main_menu_config_string(
                "main_menu_mode_chips",
                "六将轮换,三将出战,五回合")
        UI_SetText(
            refs.mode_chips,
            tostring(chips):gsub(
                ",", "　"))
        UI_SetText(
            refs.error_text,
            WndMainMenu_State.last_error)
    end
    MainMenu_ShowTab("battle")
    MainMenu_BuildHeroGrid()
end

function MainMenu_Close()
    if WndMainMenu_State.panel ~= nil then
        UI_SetActive(
            WndMainMenu_State.panel,
            false)
    end
end

print("[main_menu] battle and 15-hero gallery loaded")
