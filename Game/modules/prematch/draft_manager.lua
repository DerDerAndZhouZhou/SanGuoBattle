-- 局前抽将：3 轮不重复抽取、免费/重抽令重抽、换将与 bot 阵容生成。
Draft_State = Draft_State or { countdown_id = "prematch_draft" }

local DRAFT_ROUND_COUNT = 3
local DRAFT_POOL_RETRY_LIMIT = 96

function Draft_GetSession()
    local session = PreMatch_State and PreMatch_State.session or nil
    return session and session.draft or nil
end

local function Draft_CopyList(source)
    local out = {}
    for i, value in ipairs(source or {}) do out[i] = value end
    return out
end

local function Draft_MakeSet(values)
    local set = {}
    for _, value in ipairs(values or {}) do set[tonumber(value) or 0] = true end
    return set
end

local function Draft_IsHeroAllowed(npc_id)
    if npc_id == nil or npc_id <= 0 then return false end
    if Pool_IsHeroProductionEnabled ~= nil then return Pool_IsHeroProductionEnabled(npc_id) end
    return true
end

local function Draft_CollectPoolHeroIds(pool_id, excluded)
    local out, seen = {}, {}
    local rows = Pool_GetEntries ~= nil and Pool_GetEntries(pool_id) or {}
    for _, row in ipairs(rows or {}) do
        local fixed = Row_GetInt ~= nil and Row_GetInt(row, "gen_id", 0) or 0
        if fixed > 0 and not excluded[fixed] and not seen[fixed] and Draft_IsHeroAllowed(fixed) then
            seen[fixed] = true
            out[#out + 1] = fixed
        end
        local ids = Row_GetIntArray ~= nil and Row_GetIntArray(row, "gen_id_set") or {}
        for _, npc_id in ipairs(ids or {}) do
            if npc_id > 0 and not excluded[npc_id] and not seen[npc_id] and Draft_IsHeroAllowed(npc_id) then
                seen[npc_id] = true
                out[#out + 1] = npc_id
            end
        end
    end
    return out
end

function Draft_DrawUniqueHero(excluded)
    excluded = excluded or {}
    local pool_id = PreMatch_GetConfigInt("prematch_hero_pool_id", 0)
    if pool_id <= 0 then return nil end

    if Pool_Generate ~= nil then
        for _ = 1, DRAFT_POOL_RETRY_LIMIT do
            local product = Pool_Generate(pool_id, { prematch = true })
            local npc_id = product and tonumber(product.npc_id) or nil
            if npc_id ~= nil and npc_id > 0 and not excluded[npc_id] then return npc_id end
        end
    end

    -- 有放回池连续撞重复时，直接从同一池的合法集合兜底，避免极端随机卡死流程。
    local candidates = Draft_CollectPoolHeroIds(pool_id, excluded)
    if #candidates == 0 then return nil end
    return candidates[math.random(1, #candidates)]
end

local function Draft_IsSwapStage()
    local session = PreMatch_State and PreMatch_State.session or nil
    return session ~= nil and session.stage == "SwapScreen"
end

local function Draft_NotifyUi()
    if Draft_IsSwapStage() then
        if WndSwap_Refresh ~= nil then WndSwap_Refresh() end
    elseif WndDraft_Refresh ~= nil then
        WndDraft_Refresh()
    end
end

local function Draft_OnTick(left, total)
    if Draft_IsSwapStage() then
        if WndSwap_OnCountdown ~= nil then WndSwap_OnCountdown(left, total) end
    elseif WndDraft_OnCountdown ~= nil then
        WndDraft_OnCountdown(left, total)
    end
end

local function Draft_StartTimer(seconds, on_timeout)
    if Countdown_Start == nil then return false end
    return Countdown_Start(Draft_State.countdown_id, seconds, Draft_OnTick, on_timeout)
end

function Draft_CancelTimer()
    if Countdown_Cancel ~= nil then Countdown_Cancel(Draft_State.countdown_id) end
end

local function Draft_CurrentExclusions(include_current)
    local draft = Draft_GetSession()
    local excluded = Draft_MakeSet(draft and draft.heroes or {})
    if include_current and draft and draft.current_hero then excluded[draft.current_hero] = true end
    return excluded
end

function Draft_StartRound(round_index)
    local draft = Draft_GetSession()
    if draft == nil then return false end
    draft.round = round_index
    draft.free_left = PreMatch_GetConfigInt("prematch_free_reroll_per_round", 1)
    draft.paid_used = 0
    draft.current_hero = nil

    PreMatch_SetStage("DraftRound" .. tostring(round_index))
    local seconds = PreMatch_GetConfigFloat("prematch_draft_round_seconds", 10)
    if not Draft_StartTimer(seconds, Draft_OnRoundTimeout) then
        PreMatch_Abort("draft_countdown_unavailable")
        return false
    end
    Draft_NotifyUi()
    return true
end

function Draft_Start()
    local session = PreMatch_State and PreMatch_State.session or nil
    if session == nil then return false end
    session.draft = {
        round = 0,
        heroes = {},
        current_hero = nil,
        free_left = 0,
        paid_used = 0,
        owned_heroes = {},
        swap_owned_index = nil,
        swap_target_index = nil,
        swap_used = false,
    }
    return Draft_StartRound(1)
end

function Draft_DrawCurrent()
    local draft = Draft_GetSession()
    if draft == nil or draft.current_hero ~= nil then return false end
    local npc_id = Draft_DrawUniqueHero(Draft_CurrentExclusions(false))
    if npc_id == nil then
        PreMatch_Abort("hero_pool_exhausted")
        return false
    end
    draft.current_hero = npc_id
    Draft_NotifyUi()
    return true
end

function Draft_OnRoundTimeout()
    local draft = Draft_GetSession()
    if draft == nil then return false end
    if draft.current_hero == nil and not Draft_DrawCurrent() then return false end
    return Draft_ConfirmCurrent()
end

local function Draft_TryReplacement()
    local draft = Draft_GetSession()
    if draft == nil or draft.current_hero == nil then return false end
    local npc_id = Draft_DrawUniqueHero(Draft_CurrentExclusions(true))
    if npc_id == nil then return false end
    if Countdown_Refresh == nil or not Countdown_Refresh(Draft_State.countdown_id) then return false end
    draft.current_hero = npc_id
    Draft_NotifyUi()
    return true
end

function Draft_UseFreeReroll()
    local draft = Draft_GetSession()
    if draft == nil or (draft.free_left or 0) <= 0 then return false end
    if not Draft_TryReplacement() then return false end
    draft.free_left = draft.free_left - 1
    Draft_NotifyUi()
    return true
end

function Draft_UseTokenReroll()
    local draft = Draft_GetSession()
    if draft == nil then return false end
    local max_paid = PreMatch_GetConfigInt("prematch_paid_reroll_max_per_round", 2)
    if (draft.paid_used or 0) >= max_paid then return false end
    local profile = PreMatch_GetProfile()
    if profile == nil or (profile.reroll_tokens or 0) <= 0 then return false end
    if not Draft_TryReplacement() then return false end

    draft.paid_used = (draft.paid_used or 0) + 1
    profile.reroll_tokens = profile.reroll_tokens - 1
    if Profile_SaveKey ~= nil then Profile_SaveKey("prematch") end
    Draft_NotifyUi()
    return true
end

function Draft_Reroll()
    local draft = Draft_GetSession()
    if draft == nil or draft.current_hero == nil then return false end
    if (draft.free_left or 0) > 0 then return Draft_UseFreeReroll() end
    return Draft_UseTokenReroll()
end

function Draft_ConfirmCurrent()
    local draft = Draft_GetSession()
    if draft == nil or draft.current_hero == nil then return false end
    Draft_CancelTimer()
    draft.heroes[#draft.heroes + 1] = draft.current_hero
    draft.current_hero = nil
    if draft.round < DRAFT_ROUND_COUNT then
        return Draft_StartRound(draft.round + 1)
    end
    return Draft_StartSwap()
end

function Draft_StartSwap()
    local draft = Draft_GetSession()
    if draft == nil then return false end
    local profile = PreMatch_GetProfile()
    draft.owned_heroes = Draft_CopyList(profile and profile.owned_hero_ids or {})
    draft.swap_owned_index = nil
    draft.swap_target_index = nil
    draft.swap_used = false
    PreMatch_SetStage("SwapScreen")
    local seconds = PreMatch_GetConfigFloat("prematch_swap_seconds", 10)
    if not Draft_StartTimer(seconds, Draft_SkipSwap) then
        PreMatch_Abort("swap_countdown_unavailable")
        return false
    end
    Draft_NotifyUi()
    return true
end

function Draft_SelectOwnedHero(index)
    local draft = Draft_GetSession()
    index = tonumber(index)
    if draft == nil or draft.swap_used == true or draft.swap_target_index == nil
        or index == nil or draft.owned_heroes[index] == nil then return false end
    if not Draft_IsOwnedHeroEligible(index) then return false end
    draft.swap_owned_index = index
    return Draft_ConfirmSwap()
end

function Draft_SelectSwapTarget(index)
    local draft = Draft_GetSession()
    index = tonumber(index)
    if draft == nil or draft.swap_used == true or index == nil or draft.heroes[index] == nil then return false end
    draft.swap_target_index = index
    draft.swap_owned_index = nil
    Draft_NotifyUi()
    return true
end

function Draft_IsOwnedHeroEligible(index)
    local draft = Draft_GetSession()
    index = tonumber(index)
    if draft == nil or draft.swap_used == true or draft.swap_target_index == nil
        or index == nil then return false end
    local candidate = draft.owned_heroes[index]
    if candidate == nil then return false end
    for _, npc_id in ipairs(draft.heroes or {}) do
        if npc_id == candidate then return false end
    end
    return true
end

function Draft_ConfirmSwap()
    local draft = Draft_GetSession()
    if draft == nil or draft.swap_used == true
        or draft.swap_owned_index == nil or draft.swap_target_index == nil then return false end
    local candidate = draft.owned_heroes[draft.swap_owned_index]
    if candidate == nil or not Draft_IsOwnedHeroEligible(draft.swap_owned_index) then return false end
    draft.heroes[draft.swap_target_index] = candidate
    draft.swap_used = true
    draft.swap_owned_index = nil
    draft.swap_target_index = nil
    Draft_NotifyUi()
    return true
end

function Draft_SkipSwap()
    local draft = Draft_GetSession()
    if draft == nil or not Draft_IsSwapStage() then return false end
    Draft_CancelTimer()
    return PreMatch_EnterSocket()
end

function Draft_GetHeroes()
    local draft = Draft_GetSession()
    return Draft_CopyList(draft and draft.heroes or {})
end

function Draft_GenerateBotHeroes()
    local heroes, excluded = {}, {}
    for _ = 1, DRAFT_ROUND_COUNT do
        local npc_id = Draft_DrawUniqueHero(excluded)
        if npc_id == nil then return nil end
        heroes[#heroes + 1] = npc_id
        excluded[npc_id] = true
    end
    return heroes
end

print("[draft_manager] loaded")
