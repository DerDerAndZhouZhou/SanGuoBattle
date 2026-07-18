-- 主菜单逻辑（热更 UI · 迁移自 C# MainMenuTabController + BattleTabController + MainWindowTopBar）。布局 ui/main_menu/wnd_main_menu.xml。
-- 设计：MainSceneController(MIGRATED) 进 MainScene 时抑制旧 MainWindow + 调 MainMenu_Open → 懒加载+显示+默认 Tab。
--   Tab 切换=MainMenu_ShowTab(SetActive 对应页)；战斗页从 GameConfig 构建画卷模式列表，出征始终使用当前画卷 level_id。
--   topbar/侧栏为占位（原 MainWindowTopBar 占位数据 + 侧栏未绑 onClick）。
WndMainMenu_State = WndMainMenu_State or {
    panel = nil, refs = nil, timer = nil, cur_tab = "",
    mode_index = 1, modes = {}, selected_level_id = nil,
}
if WndMainMenu_State.mode_index == nil then WndMainMenu_State.mode_index = 1 end
if WndMainMenu_State.modes == nil then WndMainMenu_State.modes = {} end

local TAB_PANELS = { shop = "shop_tab", hero = "hero_tab", battle = "battle_tab", castle = "castle_tab", dungeon = "dungeon_tab" }

function MainMenu_OnLoad(panel)
    WndMainMenu_State.panel = panel
    local r = { tabs = {}, tab_buttons = {}, tab_labels = {} }
    for name, node in pairs(TAB_PANELS) do
        r.tabs[name] = UI_Find(panel, node)
        r.tab_buttons[name] = UI_Find(panel, "tab_" .. name)
        if r.tab_buttons[name] ~= nil then
            r.tab_labels[name] = UI_Find(r.tab_buttons[name], "lbl")
        end
    end
    r.mode_ordinal = UI_Find(panel, "mode_ordinal")
    r.mode_title = UI_Find(panel, "mode_title")
    r.mode_subtitle = UI_Find(panel, "mode_subtitle")
    r.mode_banner = UI_Find(panel, "mode_banner")
    r.mode_page = UI_Find(panel, "mode_page")
    r.mode_chips = {}
    r.mode_chip_labels = {}
    for index = 1, 3 do
        r.mode_chips[index] = UI_Find(panel, "mode_chip_" .. tostring(index))
        r.mode_chip_labels[index] = UI_Find(panel, "mode_chip_" .. tostring(index) .. "_label")
    end
    WndMainMenu_State.refs = r
end

local function ensure_panel()
    if WndMainMenu_State.panel == nil then WndMainMenu_State.panel = UI_LoadPanel("ui/main_menu/wnd_main_menu.xml") end
    return WndMainMenu_State.panel
end

-- 默认 Tab（GameConfig.tab_default，默认 battle）
local function default_tab()
    local row = CS.HeroDefense.Config.ConfigBridge.GetTableInfo("GameConfig", "key", "tab_default")
    if row ~= nil then local v = Row_GetString(row, "value", "battle"); if v ~= "" then return v end end
    return "battle"
end

local function config_string(key, default_value)
    local bridge = CS and CS.HeroDefense and CS.HeroDefense.Config and CS.HeroDefense.Config.ConfigBridge
    if bridge == nil or Row_GetString == nil then return default_value end
    local row = bridge.GetTableInfo("GameConfig", "key", key)
    if row == nil then return default_value end
    local value = Row_GetString(row, "value", default_value or "")
    if value == nil or value == "" then return default_value end
    return value
end

local function config_int(key, default_value)
    local value = tonumber(config_string(key, tostring(default_value or 0)))
    return value ~= nil and math.floor(value) or (default_value or 0)
end

local function level_gameplay_mode_id(level_id)
    local bridge = CS and CS.HeroDefense and CS.HeroDefense.Config and CS.HeroDefense.Config.ConfigBridge
    if bridge == nil or Row_GetInt == nil then return 0 end
    local row = bridge.GetTableInfo("level", "id", tostring(level_id))
    return row ~= nil and Row_GetInt(row, "gameplay_mode_id", 0) or 0
end

local function banner_for_level(level_id)
    local mode_id = level_gameplay_mode_id(level_id)
    if mode_id == config_int("v2_gameplay_mode_id", 5) then
        return config_string("main_menu_banner_challenge", "")
    end
    return config_string("main_menu_banner_core", "")
end

local function parse_level_ids(raw)
    local ids = {}
    for token in tostring(raw or ""):gmatch("[^,%s]+") do
        local level_id = tonumber(token)
        if level_id ~= nil and level_id > 0 then ids[#ids + 1] = math.floor(level_id) end
    end
    return ids
end

local function parse_chips(raw)
    local chips = {}
    for token in tostring(raw or ""):gmatch("[^,]+") do
        local copy = token:match("^%s*(.-)%s*$")
        if copy ~= "" then chips[#chips + 1] = copy end
    end
    return chips
end

local function load_modes()
    local previous_level_id = WndMainMenu_State.selected_level_id
    local modes = {}
    for _, level_id in ipairs(parse_level_ids(config_string("main_menu_mode_level_ids", ""))) do
        local prefix = "main_menu_mode_" .. tostring(level_id) .. "_"
        modes[#modes + 1] = {
            level_id = level_id,
            banner = banner_for_level(level_id),
            ordinal = config_string(prefix .. "ordinal", ""),
            title = config_string(prefix .. "title", ""),
            subtitle = config_string(prefix .. "subtitle", ""),
            chips = parse_chips(config_string(prefix .. "chips", "")),
        }
    end
    WndMainMenu_State.modes = modes
    WndMainMenu_State.mode_index = 1
    if previous_level_id ~= nil then
        for index, mode in ipairs(modes) do
            if mode.level_id == previous_level_id then WndMainMenu_State.mode_index = index; break end
        end
    end
end

local function current_mode()
    return WndMainMenu_State.modes[WndMainMenu_State.mode_index]
end

function MainMenu_ShowTab(name)
    local r = WndMainMenu_State.refs
    if r == nil then return end
    if r.tabs[name] == nil then name = "battle" end
    for tname, node in pairs(r.tabs) do
        local selected = tname == name
        if node ~= nil then UI_SetActive(node, selected) end
        if r.tab_buttons[tname] ~= nil then UI_SetColor(r.tab_buttons[tname], selected and "seal" or "paper") end
        if r.tab_labels[tname] ~= nil then UI_SetColor(r.tab_labels[tname], selected and "paper" or "ink") end
    end
    WndMainMenu_State.cur_tab = name
end

function MainMenu_OnTabShop()    MainMenu_ShowTab("shop") end
function MainMenu_OnTabHero()    MainMenu_ShowTab("hero") end
function MainMenu_OnTabBattle()  MainMenu_ShowTab("battle") end
function MainMenu_OnTabCastle()  MainMenu_ShowTab("castle") end
function MainMenu_OnTabDungeon() MainMenu_ShowTab("dungeon") end

-- 画卷模式刷新：所有模式文案来自 GameConfig，Lua 只负责状态映射。
local function refresh_mode()
    local r = WndMainMenu_State.refs
    if r == nil then return end
    local mode = current_mode()
    WndMainMenu_State.selected_level_id = mode and mode.level_id or nil
    if r.mode_banner ~= nil and mode ~= nil and mode.banner ~= nil and mode.banner ~= "" then
        UI_SetImage(r.mode_banner, mode.banner)
    end
    if r.mode_ordinal ~= nil then UI_SetText(r.mode_ordinal, mode and mode.ordinal or "") end
    if r.mode_title ~= nil then UI_SetText(r.mode_title, mode and mode.title or "") end
    if r.mode_subtitle ~= nil then UI_SetText(r.mode_subtitle, mode and mode.subtitle or "") end
    if r.mode_page ~= nil then
        UI_SetText(r.mode_page, mode and (tostring(WndMainMenu_State.mode_index) .. " / " .. tostring(#WndMainMenu_State.modes)) or "0 / 0")
    end
    for index = 1, 3 do
        local copy = mode and mode.chips[index] or ""
        if r.mode_chip_labels[index] ~= nil then UI_SetText(r.mode_chip_labels[index], copy) end
        if r.mode_chips[index] ~= nil then UI_SetActive(r.mode_chips[index], copy ~= "") end
    end
end

function MainMenu_OnStartBattle()
    if #WndMainMenu_State.modes == 0 then load_modes(); refresh_mode() end
    local selected_level_id = WndMainMenu_State.selected_level_id
    if selected_level_id == nil or selected_level_id <= 0 then return end
    if Battle_GetLevelRow ~= nil and Battle_GetLevelRow(selected_level_id) == nil then return end

    -- MVP1：仅主菜单开始按钮进入局前；GM/调试直接 Battle_LoadLevel 仍天然旁路。
    -- mode_id 必须从本次目标 level 行读取，MainScene 阶段不依赖尚未初始化的 Mode_State。
    if PreMatch_IsEnabled ~= nil and PreMatch_IsEnabled() then
        if PreMatch_Begin ~= nil then PreMatch_Begin(selected_level_id) end
        return
    end

    if PreMatch_ClearPending ~= nil then PreMatch_ClearPending() end
    if Battle_LoadLevel ~= nil then Battle_LoadLevel(selected_level_id) end
end

local function move_mode(delta)
    local count = #WndMainMenu_State.modes
    if count == 0 then load_modes(); count = #WndMainMenu_State.modes end
    if count == 0 then refresh_mode(); return end
    WndMainMenu_State.mode_index = ((WndMainMenu_State.mode_index - 1 + delta) % count) + 1
    refresh_mode()
end

function MainMenu_OnPrevMode() move_mode(-1) end
function MainMenu_OnNextMode() move_mode(1) end

-- 显示主菜单（MainSceneController MIGRATED 进 MainScene 时抑制旧 MainWindow 后调本函数）
function MainMenu_Open()
    local panel = ensure_panel()
    if panel == nil then return end
    UI_SetActive(panel, true)
    if UI_BringToFront ~= nil then UI_BringToFront(panel) end
    MainMenu_ShowTab(default_tab())
    if WndMainMenu_State.timer ~= nil then Timer_Cancel(WndMainMenu_State.timer); WndMainMenu_State.timer = nil end
    load_modes()
    refresh_mode()
end

-- 隐藏主菜单（进对局时调）
function MainMenu_Close()
    if WndMainMenu_State.panel ~= nil then UI_SetActive(WndMainMenu_State.panel, false) end
    if WndMainMenu_State.timer ~= nil then Timer_Cancel(WndMainMenu_State.timer); WndMainMenu_State.timer = nil end
end
