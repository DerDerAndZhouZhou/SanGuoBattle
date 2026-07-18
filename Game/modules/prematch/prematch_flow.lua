-- MainScene 局前流程编排：抽将 → 点将 → 镶卡 → 生成一次性 pending → 进 GameScene。
PreMatch_State = PreMatch_State or {}
PreMatch_State.pending = PreMatch_State.pending
PreMatch_State.session = PreMatch_State.session
PreMatch_State.seed_nonce = PreMatch_State.seed_nonce or 0

local function PreMatch_GetConfigRow(key)
    local bridge = CS and CS.HeroDefense and CS.HeroDefense.Config and CS.HeroDefense.Config.ConfigBridge
    if bridge == nil then return nil end
    return bridge.GetTableInfo("GameConfig", "key", key)
end

function PreMatch_GetConfigString(key, default_value)
    local row = PreMatch_GetConfigRow(key)
    if row == nil or Row_GetString == nil then return default_value end
    local value = Row_GetString(row, "value", default_value or "")
    if value == nil or value == "" then return default_value end
    return value
end

function PreMatch_GetConfigInt(key, default_value)
    local row = PreMatch_GetConfigRow(key)
    if row == nil or Row_GetInt == nil then return default_value end
    return Row_GetInt(row, "value", default_value or 0)
end

function PreMatch_GetConfigFloat(key, default_value)
    local row = PreMatch_GetConfigRow(key)
    if row == nil or Row_GetFloat == nil then return default_value end
    return Row_GetFloat(row, "value", default_value or 0)
end

function PreMatch_GetConfigBool(key, default_value)
    local raw = tostring(PreMatch_GetConfigString(key, default_value and "true" or "false")):lower()
    if raw == "true" or raw == "1" then return true end
    if raw == "false" or raw == "0" then return false end
    return default_value == true
end

function PreMatch_ParseIdList(raw)
    local out = {}
    for token in tostring(raw or ""):gmatch("[^,%s]+") do
        local value = tonumber(token)
        if value ~= nil and value > 0 then out[#out + 1] = math.floor(value) end
    end
    return out
end

local function PreMatch_CopyList(source)
    local out = {}
    for index, value in ipairs(source or {}) do out[index] = value end
    return out
end

local function PreMatch_CopyLoadout(source)
    local out = {}
    for npc_id, skill_ids in pairs(source or {}) do out[npc_id] = PreMatch_CopyList(skill_ids) end
    return out
end

local function PreMatch_DefaultProfile()
    return {
        reroll_tokens = PreMatch_GetConfigInt("prematch_initial_reroll_tokens", 2),
        owned_hero_ids = PreMatch_ParseIdList(PreMatch_GetConfigString("prematch_owned_hero_ids", "")),
        inventory_skill_ids = PreMatch_ParseIdList(PreMatch_GetConfigString("prematch_inventory_skill_ids", "")),
    }
end

if Profile_RegisterSaved ~= nil then
    Profile_RegisterSaved("prematch", {
        version = 1,
        default = PreMatch_DefaultProfile,
        migrate = function(old) return type(old) == "table" and old or PreMatch_DefaultProfile() end,
    })
end

function PreMatch_GetProfile()
    if Profile_Get == nil then return PreMatch_DefaultProfile() end
    local profile = Profile_Get("prematch")
    if profile.reroll_tokens == nil then
        profile.reroll_tokens = PreMatch_GetConfigInt("prematch_initial_reroll_tokens", 2)
    end
    if type(profile.owned_hero_ids) ~= "table" or #profile.owned_hero_ids == 0 then
        profile.owned_hero_ids = PreMatch_ParseIdList(PreMatch_GetConfigString("prematch_owned_hero_ids", ""))
    end
    if type(profile.inventory_skill_ids) ~= "table" or #profile.inventory_skill_ids == 0 then
        profile.inventory_skill_ids = PreMatch_ParseIdList(PreMatch_GetConfigString("prematch_inventory_skill_ids", ""))
    end
    return profile
end

function PreMatch_IsEnabled()
    return PreMatch_GetConfigBool("prematch_enabled", true)
end

function PreMatch_ClearPending()
    PreMatch_State.pending = nil
end

local function PreMatch_ClosePanels()
    if WndDraft_Close ~= nil then WndDraft_Close() end
    if WndSwap_Close ~= nil then WndSwap_Close() end
    if WndSocket_Close ~= nil then WndSocket_Close() end
end

function PreMatch_SetStage(stage)
    local session = PreMatch_State.session
    if session == nil then return end
    session.stage = stage
    if stage == "SocketSkill" then
        if WndDraft_Close ~= nil then WndDraft_Close() end
        if WndSwap_Close ~= nil then WndSwap_Close() end
        if WndSocket_Open ~= nil then WndSocket_Open() end
    elseif stage == "SwapScreen" then
        if WndDraft_Close ~= nil then WndDraft_Close() end
        if WndSocket_Close ~= nil then WndSocket_Close() end
        if WndSwap_Open ~= nil then WndSwap_Open() end
    elseif stage == "Done" then
        PreMatch_ClosePanels()
    elseif type(stage) == "string" and stage:match("^DraftRound%d+$") ~= nil then
        if WndSwap_Close ~= nil then WndSwap_Close() end
        if WndSocket_Close ~= nil then WndSocket_Close() end
        if WndDraft_Open ~= nil then WndDraft_Open() end
    else
        PreMatch_ClosePanels()
    end
end

function PreMatch_Abort(reason)
    if Draft_CancelTimer ~= nil then Draft_CancelTimer() end
    if Socket_CancelTimer ~= nil then Socket_CancelTimer() end
    PreMatch_ClosePanels()
    PreMatch_State.pending = nil
    PreMatch_State.session = nil
    print("[prematch] aborted: " .. tostring(reason or "unknown"))
    if MainMenu_Open ~= nil then MainMenu_Open() end
    return false
end

local function PreMatch_GetLevelMode(level_id)
    local row = Battle_GetLevelRow ~= nil and Battle_GetLevelRow(level_id) or nil
    if row == nil then return nil end
    return Row_GetInt ~= nil and Row_GetInt(row, "gameplay_mode_id", 0) or 0
end

local function PreMatch_IsBattleActive()
    local ready_active = Battle_State ~= nil
        and Battle_State.ready == true
        and Battle_State.phase ~= "Result"
    local v2_active = BattleV2_State ~= nil and BattleV2_State.active == true
    return ready_active or v2_active
end

local function PreMatch_GetBattleBridge()
    local battle_ns = CS and CS.HeroDefense and CS.HeroDefense.Battle
    return battle_ns and battle_ns.BattleBridge or nil
end

local function PreMatch_ResetResidualBattlePause(level_id)
    local bridge = PreMatch_GetBattleBridge()
    if bridge == nil or bridge.BattlePaused ~= true then return true end
    local phase = Battle_State and Battle_State.phase or "unknown"
    print(string.format("[prematch] reset residual battle pause phase=%s level=%d", tostring(phase), level_id))
    if Battle_BeginReturnToMenu == nil or Battle_SetTimeScale == nil then
        print("[prematch] begin rejected: residual pause recovery unavailable")
        return false
    end

    -- 复用返回主菜单的完整清理链，但不切场景；显式复位 timeScale 兜底 cleanup 已执行的早退情形。
    Battle_BeginReturnToMenu()
    if Battle_State ~= nil then Battle_State.paused = false end
    Battle_SetTimeScale(1)
    if Event_Emit ~= nil then Event_Emit("BattlePaused", false) end
    if bridge.BattlePaused == true then
        print("[prematch] begin rejected: residual pause reset failed")
        return false
    end
    print("[prematch] residual battle pause reset bridge_paused=false time_scale=1")
    return true
end

local function PreMatch_SeedRandom(level_id)
    PreMatch_State.seed_nonce = (PreMatch_State.seed_nonce or 0) + 1
    local seed = os.time() + (tonumber(level_id) or 0) * 131 + PreMatch_State.seed_nonce * 977
    math.randomseed(seed)
    math.random(); math.random(); math.random()
end

function PreMatch_Begin(level_id)
    level_id = math.floor(tonumber(level_id) or 0)
    if PreMatch_IsBattleActive() then
        local phase = Battle_State and Battle_State.phase or "unknown"
        print(string.format("[prematch] begin rejected: battle active phase=%s level=%d", tostring(phase), level_id))
        return false
    end
    if not PreMatch_IsEnabled() then
        PreMatch_ClearPending()
        return false
    end
    local mode_id = PreMatch_GetLevelMode(level_id)
    if level_id <= 0 or mode_id == nil or mode_id <= 0 then
        print("[prematch] invalid level/mode level=" .. tostring(level_id))
        PreMatch_ClearPending()
        return false
    end
    if not PreMatch_ResetResidualBattlePause(level_id) then return false end

    if Draft_CancelTimer ~= nil then Draft_CancelTimer() end
    if Socket_CancelTimer ~= nil then Socket_CancelTimer() end
    PreMatch_ClosePanels()
    PreMatch_State.pending = nil
    PreMatch_State.session = {
        level_id = level_id,
        mode_id = mode_id,
        stage = "Init",
        draft = nil,
        socket = nil,
    }
    PreMatch_SeedRandom(level_id)
    if MainMenu_Close ~= nil then MainMenu_Close() end
    print(string.format("[prematch] begin level=%d mode=%d", level_id, mode_id))
    return Draft_Start ~= nil and Draft_Start() == true
end

function PreMatch_EnterSocket()
    local session = PreMatch_State.session
    local heroes = Draft_GetHeroes ~= nil and Draft_GetHeroes() or nil
    if session == nil or heroes == nil or #heroes ~= 3 then return PreMatch_Abort("draft_result_invalid") end
    return Socket_Start ~= nil and Socket_Start(heroes) == true
end

local function PreMatch_PlayerCardCount(mode_id)
    return math.max(0, PreMatch_GetConfigInt("prematch_cards_mode" .. tostring(mode_id), 0))
end

function PreMatch_Complete(skill_loadout)
    local session = PreMatch_State.session
    if session == nil or type(skill_loadout) ~= "table" then return false end
    local heroes = Draft_GetHeroes ~= nil and Draft_GetHeroes() or nil
    local bot_heroes = Draft_GenerateBotHeroes ~= nil and Draft_GenerateBotHeroes() or nil
    local bot_loadout = bot_heroes ~= nil and Socket_GenerateBotLoadout ~= nil
        and Socket_GenerateBotLoadout(bot_heroes) or nil
    if heroes == nil or #heroes ~= 3 or bot_heroes == nil or #bot_heroes ~= 3 or bot_loadout == nil then
        return PreMatch_Abort("bot_prematch_generation_failed")
    end

    local player_card_count = PreMatch_PlayerCardCount(session.mode_id)
    local player_pool_id = PreMatch_GetConfigInt("prematch_player_card_pool_id", 0)
    local player_cards = Socket_DrawUniqueSkillIds ~= nil
        and Socket_DrawUniqueSkillIds(player_pool_id, player_card_count, {}) or {}
    if #player_cards ~= player_card_count then return PreMatch_Abort("player_card_pool_exhausted") end

    local pending = {
        level_id = session.level_id,
        mode_id = session.mode_id,
        heroes = PreMatch_CopyList(heroes),
        skill_loadout = PreMatch_CopyLoadout(skill_loadout),
        player_cards = PreMatch_CopyList(player_cards),
        bot = {
            heroes = PreMatch_CopyList(bot_heroes),
            skill_loadout = PreMatch_CopyLoadout(bot_loadout),
        },
    }
    PreMatch_SetStage("Done")
    PreMatch_State.pending = pending
    PreMatch_State.session = nil
    print(string.format("[prematch] ready level=%d mode=%d heroes=%d player_cards=%d",
        pending.level_id, pending.mode_id, #pending.heroes, #pending.player_cards))
    if Battle_LoadLevel == nil then return PreMatch_Abort("battle_loader_unavailable") end
    Battle_LoadLevel(pending.level_id)
    return true
end

print("[prematch_flow] loaded")
