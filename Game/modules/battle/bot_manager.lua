-- Game/lua/module/battle/bot_manager.lua
-- R6 (2026-06-11) — 假对局 bot（结构重设计块3.4 + tech-research E1/E2/E3 拍板）
--
-- 分层（E1）：
--   预设脚本：出什么阵容 / 何时出牌 = bot_playbook.tab（mode_id/t_offset/npc_id/lv/count）
--   实时 Utility（E2 起步版）：部署到哪行 = 选"玩家单位最少的行"（推进阻力最小），同分随机；
--     部署列 = GameConfig.bot_deploy_col（敌方区）。推进时机 = 部署即推进（hold-then-push 留后续）。
--   集火/战斗 = 复用 L2 怪物战斗 AI（bot 单位走 enemy 管线，Enemy_CombatStep 原样跑）
--   移动 = 复用 L1 greedy 网格步进（块3.2 同一套规则）
-- 难度（E3）：单套预设阵容 + GameConfig.bot_difficulty_mul 数值缩放（hp/atk）；多套阵容留后。
-- 调度：挂 Enemy_AITick 0.2s 节拍（tech-research「不各起 timer」），Bot_Tick 由其调用。
--
-- 命名约定 CLAUDE.md §6：Bot_* 全局函数 + Bot_State 幂等

Bot_State = Bot_State or {
    active     = false,
    mode_id    = 0,
    elapsed    = 0,       -- 开局后秒（bot 战法时间轴）
    queue      = {},      -- 未触发的 playbook 条目（按 t_offset 升序）
    difficulty = 1.0,     -- GameConfig.bot_difficulty_mul
    deploy_col = 9,       -- GameConfig.bot_deploy_col
    source     = {},      -- P2c：playbook 原始条目副本（循环出牌用）
    loop       = false,   -- P2c：挑战模式 queue 放完后循环重入列
}

local function _cfg_get(key, default)
    if CS == nil or CS.HeroDefense == nil or CS.HeroDefense.Config == nil then return default end
    local row = CS.HeroDefense.Config.ConfigBridge.GetTableInfo("GameConfig", "key", key)
    if row == nil or Row_GetString == nil then return default end
    local v = Row_GetString(row, "value", "")
    if v == "" then return default end
    return v
end

-- 局开始时由 battle_manager 调（带本局 mode_id）。playbook 无该模式条目 → bot 不激活。
function Bot_TryStart(mode_id)
    Bot_Stop()
    Bot_State.mode_id = mode_id or 0
    Bot_State.difficulty = tonumber(_cfg_get("bot_difficulty_mul", "1.0")) or 1.0
    Bot_State.deploy_col = tonumber(_cfg_get("bot_deploy_col", "9")) or 9

    -- 读 bot_playbook.tab 本模式条目（预设出牌脚本，E1）
    local queue = {}
    if CS ~= nil and CS.HeroDefense ~= nil and CS.HeroDefense.Config ~= nil then
        local cfg = CS.HeroDefense.Config.ConfigBridge
        local rows = Row_ListToArray ~= nil and Row_ListToArray(cfg.GetTableInfoList("bot_playbook", "mode_id", tostring(mode_id))) or {}
        for _, r in ipairs(rows) do
            queue[#queue + 1] = {
                t_offset = (Row_GetFloat and Row_GetFloat(r, "t_offset", 0)) or 0,
                npc_id   = (Row_GetInt and Row_GetInt(r, "npc_id", 0)) or 0,
                lv       = (Row_GetInt and Row_GetInt(r, "lv", 1)) or 1,
                count    = (Row_GetInt and Row_GetInt(r, "count", 1)) or 1,
            }
        end
    end
    table.sort(queue, function(a, b) return a.t_offset < b.t_offset end)
    Bot_State.queue = queue
    Bot_State.elapsed = 0
    -- P2c：挑战模式（time_ranking）→ 循环出牌（整局持续施压）；存原始条目副本供重入列
    Bot_State.loop = (Challenge_IsMode ~= nil and Challenge_IsMode()) == true
    Bot_State.source = {}
    for _, e in ipairs(queue) do
        Bot_State.source[#Bot_State.source + 1] = { t_offset = e.t_offset, npc_id = e.npc_id, lv = e.lv, count = e.count }
    end
    Bot_State.active = (#queue > 0)
    if Bot_State.active then
        print(string.format("[bot] start mode=%d entries=%d difficulty=%.2f deploy_col=%d",
            mode_id, #queue, Bot_State.difficulty, Bot_State.deploy_col))
    end
    return Bot_State.active
end

function Bot_Stop()
    Bot_State.active = false
    Bot_State.queue = {}
    Bot_State.elapsed = 0
    Bot_State.source = {}
    Bot_State.loop = false
end

-- 实时 Utility（E1 部署格 = 实时决策）：选玩家单位最少的行（推进阻力最小），同分随机
function Bot_PickDeployRow()
    local rows = (GridState_State and GridState_State.rows) or 8
    local cnt = {}
    for r = 1, rows do cnt[r] = 0 end
    if Unit_GetAllOnField ~= nil then
        for _, u in ipairs(Unit_GetAllOnField()) do
            local r = u.row
            if r ~= nil and cnt[r] ~= nil then cnt[r] = cnt[r] + 1 end
        end
    end
    local best, best_n = {}, math.huge
    for r = 1, rows do
        if cnt[r] < best_n then
            best_n = cnt[r]
            best = { r }
        elseif cnt[r] == best_n then
            best[#best + 1] = r
        end
    end
    return best[math.random(1, #best)]
end

-- 部署一张卡（count 张逐行散开；目标格被占 → 顺延找空行，全满放弃该张）
function Bot_Deploy(entry)
    for _ = 1, math.max(1, entry.count) do
        local rows = (GridState_State and GridState_State.rows) or 8
        local cols = (GridState_State and GridState_State.cols) or 10
        local col = math.min(Bot_State.deploy_col, cols)
        local row = Bot_PickDeployRow()
        local placed = nil
        -- 首选 utility 行；被占则全行扫一遍找空格
        for try = 0, rows - 1 do
            local r = ((row - 1 + try) % rows) + 1
            if Enemy_CellFree ~= nil and Enemy_CellFree(r, col, rows, cols, nil) then
                placed = Enemy_SpawnFromNpc(entry.npc_id, entry.lv, r, col, Bot_State.difficulty)
                break
            end
        end
        if placed ~= nil then
            print(string.format("[bot] deploy npc=%d lv=%d at (%d,%d) hp=%d atk=%d",
                entry.npc_id, entry.lv, placed.row, placed.col, placed.hp, placed.atk))
        else
            print(string.format("[bot] deploy npc=%d 失败：col=%d 全行被占", entry.npc_id, col))
        end
    end
end

-- 挂 Enemy_AITick 0.2s 节拍（敌人管理器调；不自起 timer）
function Bot_Tick(dt)
    if not Bot_State.active then return end
    if Battle_State == nil or Battle_State.phase ~= "WaveActive" then return end
    Bot_State.elapsed = Bot_State.elapsed + (dt or 0.2)
    while #Bot_State.queue > 0 and Bot_State.queue[1].t_offset <= Bot_State.elapsed do
        local entry = table.remove(Bot_State.queue, 1)
        Bot_Deploy(entry)
    end
    if #Bot_State.queue == 0 then
        if Bot_State.loop and Bot_State.source ~= nil and #Bot_State.source > 0 then
            -- P2c：挑战模式循环——按当前 elapsed 偏移把原始条目重新入列（下一轮持续施压）
            for _, e in ipairs(Bot_State.source) do
                Bot_State.queue[#Bot_State.queue + 1] =
                    { t_offset = Bot_State.elapsed + e.t_offset, npc_id = e.npc_id, lv = e.lv, count = e.count }
            end
        else
            -- 通关/PVP 脚本放完：bot 静默（已部署单位继续推进/战斗）。
            Bot_State.active = false
            print("[bot] playbook 放完，bot 进入静默")
        end
    end
end

