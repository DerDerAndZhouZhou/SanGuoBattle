-- Game/lua/managers/metric_collector.lua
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
    if is_victory then Metric_OnRunVictory(sig) end
    print(string.format("[metric] settle %s deck=%s winrate=%.2f",
        (is_victory and "WIN" or "LOSE"), sig, Metric_GetWinRate(sig)))
end

-- ============ 启动 ============

if Metric_State._initialized ~= true then
    Metric_State._initialized = true
    Metric_OnSessionStart()
    print('[metric_collector] loaded - pick/win/retention_d1 埋点已激活')
end
