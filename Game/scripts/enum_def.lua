-- Lua mirrors the stable C# shell state and cross-layer event names.
-- Configuration enums are injected from settings/Enum.tab by EnumRegistry.

GameState = {
    Boot = 0,
    MainMenu = 1,
    Loading = 2,
}

Events = {
    GAME_STATE_CHANGED = "GameStateChanged",
    COINS_EARNED = "CoinsEarned",
    COINS_SPENT = "CoinsSpent",
    GEMS_EARNED = "GemsEarned",
    UI_PANEL_OPENED = "UIPanelOpened",
    UI_PANEL_CLOSED = "UIPanelClosed",
    SCENE_LOAD_STARTED = "SceneLoadStarted",
    SCENE_LOAD_COMPLETED = "SceneLoadCompleted",
}
