-- Game/lua/module/core/metric_collector.lua
-- P1.7 新建（2026-05-26）— E 相 C1 metric 埋点 stub
-- 按 CLAUDE.md §12 MVP 数据准入门槛
--
-- 当前实现：本地 PlayerPrefs 落盘（不上传）
-- TODO P2: 接抖音/微信 SDK 上报
--
-- 3 个核心 metric:
--   - pick_rate[card_id]:  抽卡时被 pick / 看到次数
--   - win_rate[deck_sig]:  带某英雄组合的胜率
--   - retention_d1:        次日留存（last_play_date 比对）
--
-- 命名约定 CLAUDE.md §6: 全局函数 + State 表幂等

Metric_State = Metric_State or {
    pick_rate     = {},   -- [card_id] = {pick=0, shown=0}
    win_rate      = {},   -- [deck_sig] = {wins=0, runs=0}
    retention     = { last_play_date = nil },
    run_heroes    = {},   -- 局内部署过的武将集合 [npc_id]=true（算 deck_sig）
    -- v2 批2 (2026-06-14) 新增 5 metric
    skill_dmg     = {},   -- [card_id] = {skill=0, total=0} → skill_dmg_share[card_id]=skill/total
    cast_count    = {},   -- [skill_id] = 累计施法次数
    first_tier    = {},   -- ["purple"/"orange"/"red"] = 首次达成对局时间（秒，重复不覆盖）
    nodmg_wave    = { settled = 0, nodmg = 0 },  -- 波结算无伤计数 → nodmg_wave_rate（数据源批3）
    _initialized  = false,
}

-- ============ 工具：本地落盘 ============

local function _save_kv(key, val)
    if CS == nil or CS.UnityEngine == nil or CS.UnityEngine.PlayerPrefs == nil then return end
    CS.UnityEngine.PlayerPrefs.SetString(key, tostring(val))
    CS.UnityEngine.PlayerPrefs.Save()
end

local function _load_kv(key, default_val)
    if CS == nil or CS.UnityEngine == nil or CS.UnityEngine.PlayerPrefs == nil then return default_val end
    return CS.UnityEngine.PlayerPrefs.GetString(key, tostring(default_val or ""))
end

local function _today_str()
    if os and os.date then return os.date("%Y-%m-%d") end
    return ""
end

-- ============ pick_rate ============

-- 抽卡 UI 展示该卡时调用
function Metric_OnCardShown(card_id)
    if card_id == nil then return end
    local rec = Metric_State.pick_rate[card_id] or { pick = 0, shown = 0 }
    rec.shown = rec.shown + 1
    Metric_State.pick_rate[card_id] = rec
    _save_kv("metric.pick_rate." .. tostring(card_id) .. ".shown", rec.shown)
end

-- 玩家选了该卡（合成 / pick / drag 入场）时调用
function Metric_OnCardPicked(card_id)
    if card_id == nil then return end
    local rec = Metric_State.pick_rate[card_id] or { pick = 0, shown = 0 }
    rec.pick = rec.pick + 1
    Metric_State.pick_rate[card_id] = rec
    _save_kv("metric.pick_rate." .. tostring(card_id) .. ".pick", rec.pick)
end

function Metric_GetPickRate(card_id)
    local rec = Metric_State.pick_rate[card_id]
    if rec == nil or rec.shown == 0 then return 0 end
    return rec.pick / rec.shown
end

-- ============ win_rate ============

-- 局开始时记录 deck_sig（英雄组合 hash）
function Metric_OnRunStart(deck_sig)
    if deck_sig == nil then return end
    local rec = Metric_State.win_rate[deck_sig] or { wins = 0, runs = 0 }
    rec.runs = rec.runs + 1
    Metric_State.win_rate[deck_sig] = rec
    _save_kv("metric.win_rate." .. tostring(deck_sig) .. ".runs", rec.runs)
end

-- 局结束 - victory 时
function Metric_OnRunVictory(deck_sig)
    if deck_sig == nil then return end
    local rec = Metric_State.win_rate[deck_sig] or { wins = 0, runs = 0 }
    rec.wins = rec.wins + 1
    Metric_State.win_rate[deck_sig] = rec
    _save_kv("metric.win_rate." .. tostring(deck_sig) .. ".wins", rec.wins)
end

function Metric_GetWinRate(deck_sig)
    local rec = Metric_State.win_rate[deck_sig]
    if rec == nil or rec.runs == 0 then return 0 end
    return rec.wins / rec.runs
end

-- ============ retention_d1 ============

-- 启动期调用一次（main.lua）
function Metric_OnSessionStart()
    local today = _today_str()
    local last = _load_kv("metric.last_play_date", "")
    Metric_State.retention.last_play_date = last
    _save_kv("metric.last_play_date", today)

    -- 简易 D1 判定：上次开 = 昨天 → D1 留存命中
    if last ~= "" and last ~= today then
        -- 计算两个日期差（粗糙：仅检测是否同年同月差 1 天，跨月不严格）
        local d_last = tonumber(string.sub(last, -2)) or 0
        local d_today = tonumber(string.sub(today, -2)) or 0
        if math.abs(d_today - d_last) == 1 then
            local d1_count = tonumber(_load_kv("metric.retention_d1_count", "0")) or 0
            d1_count = d1_count + 1
            _save_kv("metric.retention_d1_count", d1_count)
        end
    end
end

-- ============ deck_sig（局内武将集合 → win_rate 分桶）============

-- 局开始（Battle_OnSceneReady）重置
function Metric_OnRunReset()
    Metric_State.run_heroes = {}
    -- v2 批2: 每局清 first_tier（time_to_first 按当局对局时间记，下局重新计时）
    Metric_State.first_tier = {}
end

-- 武将部署到场上时记一次（Unit_Spawn is_hero）
function Metric_NoteHeroDeployed(npc_id)
    if npc_id == nil then return end
    Metric_State.run_heroes = Metric_State.run_heroes or {}
    Metric_State.run_heroes[npc_id] = true
end

-- 由部署过的武将 id 排序拼成 deck 签名（如 "101-119-132"）
function Metric_ComputeDeckSig()
    local ids = {}
    for id, _ in pairs(Metric_State.run_heroes or {}) do ids[#ids + 1] = id end
    table.sort(ids)
    if #ids == 0 then return "empty" end
    return table.concat(ids, "-")
end

-- 局终局结算便捷入口（battle_manager 胜=Battle_OnVictory / 负=Battle_FinalizeFail 调）
function Metric_OnBattleSettle(is_victory)
    local sig = Metric_ComputeDeckSig()
    Metric_OnRunStart(sig)                       -- runs+1（用最终 deck 签名分桶）
    if is_victory == true then Metric_OnRunVictory(sig) end
    local label = is_victory == true and "WIN" or (is_victory == "draw" and "DRAW" or "LOSE")
    print(string.format("[metric] settle %s deck=%s winrate=%.2f",
        label, sig, Metric_GetWinRate(sig)))
end

-- ============ v2 批2 新增 5 metric ============

-- 当前对局时间（秒）—— 优先 Battle_GetGameTime（与 damage_stats/scheduler 同口径），缺则 0
local function _battle_time()
    if Battle_GetGameTime ~= nil then return Battle_GetGameTime() or 0 end
    if Battle_GetTime ~= nil then return Battle_GetTime() or 0 end
    return 0
end

-- 1) skill_dmg_share[card_id] —— damage_stats_manager.DamageStats_OnDamage 每次结算调。
--    按 card(npc_id) 累技能/总伤害额，share = skill / total（健康带 蓝25/紫30/橙38/红45%±5）。
function Metric_OnDamageDealt(card_id, dmg, is_skill)
    if card_id == nil or card_id == 0 or dmg == nil or dmg <= 0 then return end
    local rec = Metric_State.skill_dmg[card_id] or { skill = 0, total = 0 }
    rec.total = rec.total + dmg
    if is_skill == true then rec.skill = rec.skill + dmg end
    Metric_State.skill_dmg[card_id] = rec
    _save_kv("metric.skill_dmg." .. tostring(card_id) .. ".skill", rec.skill)
    _save_kv("metric.skill_dmg." .. tostring(card_id) .. ".total", rec.total)
end

function Metric_GetSkillDmgShare(card_id)
    local rec = Metric_State.skill_dmg[card_id]
    if rec == nil or rec.total == 0 then return 0 end
    return rec.skill / rec.total
end

-- 2) cast_count[skill_id] —— skill_active_scheduler 实际起手后调。
function Metric_OnSkillCast(skill_id)
    if skill_id == nil then return end
    local c = (Metric_State.cast_count[skill_id] or 0) + 1
    Metric_State.cast_count[skill_id] = c
    _save_kv("metric.cast_count." .. tostring(skill_id), c)
end

-- 3) time_to_first_purple/orange/red —— merge 产紫/橙/红那一刻调（rarity_name="purple"/"orange"/"red"）。
--    首次记录当前对局时间（秒），重复不覆盖（健康带 关1w3/关2w3/关3w4±1）。
function Metric_OnFirstTier(rarity_name)
    if rarity_name == nil then return end
    if Metric_State.first_tier[rarity_name] ~= nil then return end   -- 已记录 → 不覆盖
    local t = _battle_time()
    Metric_State.first_tier[rarity_name] = t
    _save_kv("metric.time_to_first_" .. tostring(rarity_name), t)
    print(string.format("[metric] first_tier %s @%.1fs", tostring(rarity_name), t))
end

-- 4) nodmg_wave_rate —— 波结算无伤判定（stub）。
--    TODO 批3：接 wave 结算的无伤判定（数据源在批3 wave 结算逻辑，本批仅落盘占位）。
--    no_dmg=true 表示本波营帐/基地未受伤；rate = nodmg / settled（健康带 30~45%）。
function Metric_OnWaveSettle(no_dmg)
    local rec = Metric_State.nodmg_wave
    rec.settled = rec.settled + 1
    if no_dmg == true then rec.nodmg = rec.nodmg + 1 end
    _save_kv("metric.nodmg_wave.settled", rec.settled)
    _save_kv("metric.nodmg_wave.nodmg", rec.nodmg)
end

function Metric_GetNoDmgWaveRate()
    local rec = Metric_State.nodmg_wave
    if rec == nil or rec.settled == 0 then return 0 end
    return rec.nodmg / rec.settled
end

-- 注：first_tier 每局清在 Metric_OnRunReset（与 run_heroes 同处）；
--     skill_dmg/cast_count/nodmg_wave 跨局累积（与 pick/win 同策略，不在此清）。

-- ============ 启动 ============

if Metric_State._initialized ~= true then
    Metric_State._initialized = true
    Metric_OnSessionStart()
    print('[metric_collector] loaded - pick/win/retention_d1 + 批2(skill_dmg_share/cast_count/time_to_first/nodmg_wave) 埋点已激活')
end

