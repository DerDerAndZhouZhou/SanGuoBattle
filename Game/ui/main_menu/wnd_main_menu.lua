-- 主菜单逻辑（热更 UI · 迁移自 C# MainMenuTabController + BattleTabController + MainWindowTopBar）。布局 ui/main_menu/wnd_main_menu.xml。
-- 设计：MainSceneController(MIGRATED) 进 MainScene 时抑制旧 MainWindow + 调 MainMenu_Open → 懒加载+显示+默认 Tab+起关卡选择 poll。
--   Tab 切换=MainMenu_ShowTab(SetActive 对应页)；关卡选择 poll LevelSelect_*；开始/上/下→LevelSelect_StartSelected/Prev/Next。
--   topbar/侧栏为占位（原 MainWindowTopBar 占位数据 + 侧栏未绑 onClick）。
WndMainMenu_State = WndMainMenu_State or { panel = nil, refs = nil, timer = nil, cur_tab = "" }

local TAB_PANELS = { shop = "shop_tab", hero = "hero_tab", battle = "battle_tab", castle = "castle_tab", dungeon = "dungeon_tab" }

function MainMenu_OnLoad(panel)
    WndMainMenu_State.panel = panel
    local r = { tabs = {} }
    for name, node in pairs(TAB_PANELS) do r.tabs[name] = UI_Find(panel, node) end
    r.thumb        = UI_Find(panel, "thumb")
    r.level_name   = UI_Find(panel, "level_name")
    r.level_status = UI_Find(panel, "level_status")
    r.btn_prev     = UI_Find(panel, "btn_prev")
    r.btn_next     = UI_Find(panel, "btn_next")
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

function MainMenu_ShowTab(name)
    local r = WndMainMenu_State.refs
    if r == nil then return end
    if r.tabs[name] == nil then name = "battle" end
    for tname, node in pairs(r.tabs) do
        if node ~= nil then UI_SetActive(node, tname == name) end
    end
    WndMainMenu_State.cur_tab = name
end

function MainMenu_OnTabShop()    MainMenu_ShowTab("shop") end
function MainMenu_OnTabHero()    MainMenu_ShowTab("hero") end
function MainMenu_OnTabBattle()  MainMenu_ShowTab("battle") end
function MainMenu_OnTabCastle()  MainMenu_ShowTab("castle") end
function MainMenu_OnTabDungeon() MainMenu_ShowTab("dungeon") end

-- 关卡选择刷新（复刻 BattleTabController.RefreshLevelSelect）
local function refresh_level()
    local r = WndMainMenu_State.refs
    if r == nil then return end
    if r.thumb ~= nil and LevelSelect_GetThumbKey ~= nil then
        local key = LevelSelect_GetThumbKey()
        if key ~= nil and key ~= "" then UI_SetImage(r.thumb, "bg/" .. key) end
    end
    if r.level_name ~= nil and LevelSelect_GetName ~= nil then
        local nm = LevelSelect_GetName()
        if nm ~= nil and nm ~= "" then UI_SetText(r.level_name, nm) end
    end
    if r.level_status ~= nil and LevelSelect_IsSelectedCleared ~= nil then
        local cleared = LevelSelect_IsSelectedCleared()
        UI_SetText(r.level_status, cleared and "已通关" or "未通关")
        UI_SetColor(r.level_status, cleared and "#73D973FF" or "#D9D9D9FF")
    end
    -- 边界箭头：无 UI_SetInteractable→用色表达禁用（处理器内 guard 防越界）
    if r.btn_prev ~= nil and LevelSelect_HasPrev ~= nil then
        UI_SetColor(r.btn_prev, LevelSelect_HasPrev() and "#4C73B2FF" or "#3A3A4AFF")
    end
    if r.btn_next ~= nil and LevelSelect_HasNext ~= nil then
        UI_SetColor(r.btn_next, LevelSelect_HasNext() and "#4C73B2FF" or "#3A3A4AFF")
    end
end

function MainMenu_OnStartBattle()
    if LevelSelect_StartSelected ~= nil then LevelSelect_StartSelected() end
end
function MainMenu_OnPrevLevel()
    if LevelSelect_HasPrev ~= nil and not LevelSelect_HasPrev() then return end
    if LevelSelect_Prev ~= nil then LevelSelect_Prev() end
    refresh_level()
end
function MainMenu_OnNextLevel()
    if LevelSelect_HasNext ~= nil and not LevelSelect_HasNext() then return end
    if LevelSelect_Next ~= nil then LevelSelect_Next() end
    refresh_level()
end

-- 显示主菜单（MainSceneController MIGRATED 进 MainScene 时抑制旧 MainWindow 后调本函数）
function MainMenu_Open()
    local panel = ensure_panel()
    if panel == nil then return end
    UI_SetActive(panel, true)
    if UI_BringToFront ~= nil then UI_BringToFront(panel) end
    MainMenu_ShowTab(default_tab())
    refresh_level()
    if WndMainMenu_State.timer == nil then
        WndMainMenu_State.timer = Timer_Every(0.2, refresh_level)
    end
end

-- 隐藏主菜单（进对局时调）
function MainMenu_Close()
    if WndMainMenu_State.panel ~= nil then UI_SetActive(WndMainMenu_State.panel, false) end
    if WndMainMenu_State.timer ~= nil then Timer_Cancel(WndMainMenu_State.timer); WndMainMenu_State.timer = nil end
end
