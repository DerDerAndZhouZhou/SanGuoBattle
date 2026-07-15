-- modules/core/challenge_manager.lua
-- 挑战模式（PVE 人机 · gameplay_mode time_ranking=true 的模式，如 mode 2）。玩法重构 P2c (2026-06-28)。
--
-- 规则（用户 req#4 + 决策）：
--   - 击杀对方任意卡片 → 双向计分（积分 = 被击杀卡片"战力"之和）。
--   - 固定对局时长 match_time_sec（GameConfig.challenge_match_time，默认 180s）。
--   - 时间归零：比分高的一方获胜；平分按城墙剩余血量% 破平。
--   - 破坏对方城墙的一方立即获胜（经 GridState_DamageBase 既有出口：own→0=Battle_OnFailed / enemy→0=Battle_OnVictory）。
--
-- 接线：battle_manager.Battle_OnSceneReady 在挑战模式调 Challenge_Start（不走波次胜负），
--   Battle_OnVictory/OnFailed 调 Challenge_Stop，Battle_OnSceneExit 调 Challenge_Reset。
--   计分钩子：Events.ENEMY_KILLED（bot 单位死→玩家加分）+ "UnitKilled"（玩家单位死→bot 加分）。
--   结算统一走 Battle_OnVictory/OnFailed（内含 Metric_OnBattleSettle，§12 硬门槛不回归）。
--
-- 命名约定 CLAUDE.md §6：Challenge_* 全局 / Challenge_State 幂等。

Challenge_State = Challenge_State or {
    active      = false,
    time_left   = 0,
    match_time  = 0,
    score_own   = 0,
    score_enemy = 0,
    timer_id    = 0,
    hooks       = false,
}

-- 当前关卡是否挑战模式（gameplay_mode time_ranking=true）。Mode_Init 后可用。
function Challenge_IsMode()
    return (Mode_HasTimeRanking ~= nil) and Mode_HasTimeRanking() == true
end

-- 对局时长（秒）：GameConfig.challenge_match_time，默认 180
function Challenge_MatchTime()
    local t = 180
    if CS ~= nil and CS.HeroDefense ~= nil and CS.HeroDefense.Config ~= nil and Row_GetFloat ~= nil then
        local row = CS.HeroDefense.Config.ConfigBridge.GetTableInfo("GameConfig", "key", "challenge_match_time")
        if row ~= nil then local n = math.floor(Row_GetFloat(row, "value", 180)); if n > 0 then t = n end end
    end
    return t
end

-- 卡片战力（计分单位）：atk + max_hp*0.1（攻防都计；下限 1）
function Challenge_Power(atk, max_hp)
    return math.max(1, math.floor((atk or 0) + (max_hp or 0) * 0.1))
end

-- 城墙剩余血量%（破平用）
function Challenge_BaseHpPct(side)
    if GridState_GetBaseHp == nil or GridState_GetBaseMaxHp == nil then return 1 end
    local mx = GridState_GetBaseMaxHp(side)
    if mx <= 0 then return 0 end
    return GridState_GetBaseHp(side) / mx
end

-- 计分钩子（一次注册·active 时才计；幂等防重复订阅）
function Challenge_RegisterHooks()
    if Challenge_State.hooks then return end
    Challenge_State.hooks = true
    -- 玩家击杀 bot 单位 → 玩家加分（ENEMY_KILLED 对全部敌人触发，只认 is_bot）
    Event_On(Events.ENEMY_KILLED, function(handle, mid)
        if not Challenge_State.active then return end
        local e = (Enemy_GetByHandle ~= nil) and Enemy_GetByHandle(handle) or nil
        if e ~= nil and e.is_bot then
            Challenge_AddScore("own", Challenge_Power(e.atk, e.max_hp))
        end
    end)
    -- bot 击杀玩家单位 → bot 加分
    Event_On("UnitKilled", function(handle, npc_id)
        if not Challenge_State.active then return end
        local u = (Unit_GetByHandle ~= nil) and Unit_GetByHandle(handle) or nil
        if u == nil and Unit_State ~= nil and Unit_State.unit_by_handle ~= nil then
            u = Unit_State.unit_by_handle[handle]
        end
        local atk = (u and u.atk) or 0
        local hp  = (u and u.max_hp) or 0
        Challenge_AddScore("enemy", Challenge_Power(atk, hp))
    end)
end

function Challenge_AddScore(side, amount)
    amount = amount or 0
    if side == "own" then
        Challenge_State.score_own = Challenge_State.score_own + amount
    else
        Challenge_State.score_enemy = Challenge_State.score_enemy + amount
    end
    Event_Emit("ChallengeScoreChanged", Challenge_State.score_own, Challenge_State.score_enemy)
end

function Challenge_Start()
    Challenge_Reset()
    Challenge_RegisterHooks()
    local t = Challenge_MatchTime()
    Challenge_State.match_time = t
    Challenge_State.time_left  = t
    Challenge_State.active     = true
    Challenge_State.timer_id   = Timer_Every(1.0, Challenge_Tick)
    Event_Emit("ChallengeScoreChanged", 0, 0)
    print(string.format("[challenge] start match_time=%ds", t))
end

function Challenge_Tick()
    if not Challenge_State.active then return end
    -- 暂停/结算阶段不走表（与权威 phase 一致）
    if Battle_State ~= nil and Battle_State.phase ~= "WaveActive" then return end
    Challenge_State.time_left = Challenge_State.time_left - 1
    Event_Emit("ChallengeTick", Challenge_State.time_left)
    if Challenge_State.time_left <= 0 then
        Challenge_SettleByScore()
    end
end

-- 时间到结算：比分高者胜；平分→城墙剩余血量% 高者胜；仍平→判玩家胜（兜底）
function Challenge_SettleByScore()
    if not Challenge_State.active then return end
    Challenge_State.active = false
    if Challenge_State.timer_id ~= 0 then Timer_Cancel(Challenge_State.timer_id); Challenge_State.timer_id = 0 end
    local so, se = Challenge_State.score_own, Challenge_State.score_enemy
    local win
    if so ~= se then
        win = (so > se)
    else
        win = (Challenge_BaseHpPct("own") >= Challenge_BaseHpPct("enemy"))
    end
    print(string.format("[challenge] time up own=%d enemy=%d → player_win=%s", so, se, tostring(win)))
    if win then
        if Battle_OnVictory ~= nil then Battle_OnVictory() end
    else
        if Battle_OnFailed ~= nil then Battle_OnFailed("challenge_score_lose") end
    end
end

-- ============ getters（HUD poll）============
function Challenge_IsActive()     return Challenge_State.active == true end
function Challenge_GetTimeLeft()  return math.max(0, math.floor(Challenge_State.time_left or 0)) end
function Challenge_GetScoreOwn()  return Challenge_State.score_own or 0 end
function Challenge_GetScoreEnemy()return Challenge_State.score_enemy or 0 end

-- 停（破墙结算/胜负出口调；不清分，供结算页可能读）
function Challenge_Stop()
    Challenge_State.active = false
    if Challenge_State.timer_id ~= 0 then Timer_Cancel(Challenge_State.timer_id); Challenge_State.timer_id = 0 end
end

-- 重置（关卡切换/退出）
function Challenge_Reset()
    Challenge_Stop()
    Challenge_State.time_left   = 0
    Challenge_State.match_time  = 0
    Challenge_State.score_own   = 0
    Challenge_State.score_enemy = 0
end

