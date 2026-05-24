-- ============================================================
-- enum_def.lua - Lua 侧枚举定义（镜像 C# GameManager.GameState / PlayPhase / GameEvents）
-- Enum.txt 中的 TOWER_TYPE / ENEMY_TYPE 等由 EnumRegistry.InjectToLua 注入全局，不在此处定义
-- ============================================================

-- 游戏全局状态（对应 GameManager.GameState）
GameState = {
    Boot = 0,
    MainMenu = 1,
    RogueMap = 2,
    Loading = 3,
    Playing = 4,
    Paused = 5,
    WaveClear = 6,
    RunVictory = 7,
    RunFailed = 8,
}

-- 游戏内阶段（对应 GameManager.PlayPhase）
PlayPhase = {
    Preparation = 0,
    Wave = 1,
    BetweenWaves = 2,
    BossPrep = 3,
}

-- 事件名常量（对应 C# GameEvents）
Events = {
    -- 全局状态
    GAME_STATE_CHANGED = "GameStateChanged",
    PLAY_PHASE_CHANGED = "PlayPhaseChanged",

    -- 肉鸽流程
    RUN_STARTED = "RunStarted",
    RUN_COMPLETED = "RunCompleted",
    RUN_FAILED = "RunFailed",
    FLOOR_ENTERED = "FloorEntered",
    ROOM_ENTERED = "RoomEntered",
    ROOM_CLEARED = "RoomCleared",

    -- 战斗 / 波次
    LEVEL_STARTED = "LevelStarted",
    LEVEL_COMPLETED = "LevelCompleted",
    LEVEL_FAILED = "LevelFailed",
    WAVE_STARTED = "WaveStarted",
    WAVE_COMPLETED = "WaveCompleted",

    -- 塔
    TOWER_PLACED = "TowerPlaced",
    TOWER_UPGRADED = "TowerUpgraded",
    TOWER_SOLD = "TowerSold",
    TOWER_ATTACKED = "TowerAttacked",

    -- 敌人
    ENEMY_SPAWNED = "EnemySpawned",
    ENEMY_KILLED = "EnemyKilled",
    ENEMY_REACHED_GOAL = "EnemyReachedGoal",

    -- 肉鸽事件
    CARD_DRAFTED = "CardDrafted",
    SHOP_OPENED = "ShopOpened",
    EVENT_RESOLVED = "EventResolved",

    -- 经济
    COINS_EARNED = "CoinsEarned",
    COINS_SPENT = "CoinsSpent",
    GEMS_EARNED = "GemsEarned",

    -- Buff
    BUFF_APPLIED = "BuffApplied",
    BUFF_EXPIRED = "BuffExpired",

    -- UI
    UI_PANEL_OPENED = "UIPanelOpened",
    UI_PANEL_CLOSED = "UIPanelClosed",

    -- 场景
    SCENE_LOAD_STARTED = "SceneLoadStarted",
    SCENE_LOAD_COMPLETED = "SceneLoadCompleted",
}

-- 所有枚举和事件表均为全局，直接作为常量使用
