-- Game/lua/module/battle/battle_manager.lua
-- Agent D / Step 6-9 — 战斗主状态机 + 局间 hook + 暂停 / 倍速
-- 核心循环 P0（2026-05-18）：并入关卡推进（P0-2）+ 结算页业务（P0-3）
--
-- 3 阶段：
--   "Preparation"   — 备战倒计时（20s/30s）
--   "WaveActive"    — spawn + 攻击
--   "Result"        — 关卡结束（victory / failed）
--
-- 入口：Battle_OnSceneReady(level_id) 由 C# BattleSceneController 调
--
-- 命名约定：CLAUDE.md §6
--   Battle_* / Result_* 全局 / Battle_State 幂等

Battle_State = Battle_State or {
    ready          = false,
    phase          = "Idle",   -- Idle / Preparation / WaveActive / Result
    level_id       = 0,
    chapter_id     = 0,
    wave_idx       = 0,
    castle_hp      = 0,
    castle_max_hp  = 0,
    gold_in_battle = 0,        -- 镜像 Economy_State.gold（方便查询）
    level_in_battle= 1,        -- 镜像 Economy_State.level
    level_exp      = 0,
    buff_pick_count= 0,
    revive_used    = false,
    paused         = false,
    time_scale     = 1.0,
    -- 结算（1.3.7）：进入 Result phase 时填，给 UI poll 用
    last_result_kind   = "",   -- ""/"victory"/"failed"
    last_result_gold   = 0,
    last_result_reason = "",
    -- 核心循环 P0-2：关卡推进结果（Battle_AdvanceLevelProgress 填）
    last_is_first_clear = false,
    last_next_level_id  = 0,
    -- 核心循环 P0-3：结算页整包数据（Result_Build*Payload 填，C# BattleResultController poll）
    result_payload      = nil,
    returning_to_menu   = false, -- 发起回主界面后立刻置 true；UI 轮询据此丢弃迟到结算/奖励弹窗。
    exit_cleanup_done   = false,
    failed_wave_idx     = 0,   -- 失败时所在波（复活后据此重开本波）
    -- 关卡进度内存兜底（Save_* 桥未就位时用，重启回退）
    mem_max_unlocked    = 0,
    mem_cleared_ids     = "",
    -- 句柄列表（场景退出时清）
    unit_handles   = {},
    enemy_handles  = {},
}

-- ============ 入口（C# BattleSceneController.TryEnterReady 调）============

function Battle_OnSceneReady(level_id)
    print(string.format("[battle] OnSceneReady level_id=%d", level_id or 0))

    Battle_State.level_id = level_id or 1001

    -- 读 level + chapter 配置
    local level_row = nil
    if CS ~= nil and CS.HeroDefense ~= nil and CS.HeroDefense.Config ~= nil then
        local cfg = CS.HeroDefense.Config.ConfigBridge
        level_row = cfg.GetTableInfo("level", "id", tostring(Battle_State.level_id))
    end
    if level_row == nil then
        print("[battle] level_row not found, using defaults")
    end
    local initial_gold = 60
    local camp_id = 1
    local difficulty_gold_mul = 1.0
    if level_row then
        Battle_State.chapter_id = Row_GetInt(level_row, "chapter_id", 1)
        initial_gold = Row_GetInt(level_row, "initial_gold", 60)
        camp_id = Row_GetInt(level_row, "camp_id", 1)
        difficulty_gold_mul = Row_GetFloat(level_row, "difficulty_gold_mul", 1.0)
    end

    Battle_State.phase = "Idle"
    Battle_State.wave_idx = 0
    Battle_State.buff_pick_count = 0
    Battle_State.revive_used = false
    Battle_State.paused = false
    Battle_State.time_scale = 1.0
    -- 防御性：上一局可能结束在 timeScale=0（OnVictory / FinalizeFail），如果未走正常出口（异常退出）会残留 → 这里强制恢复
    if Battle_SetTimeScale ~= nil then Battle_SetTimeScale(1) end
    Battle_State.last_result_kind = ""
    Battle_State.last_result_gold = 0
    Battle_State.last_result_reason = ""
    Battle_State.last_is_first_clear = false
    Battle_State.last_next_level_id = 0
    Battle_State.result_payload = nil
    Battle_State.returning_to_menu = false
    Battle_State.exit_cleanup_done = false
    Battle_State.failed_wave_idx = 0
    Battle_State.unit_handles = {}
    Battle_State.enemy_handles = {}
    if Metric_OnRunReset ~= nil then Metric_OnRunReset() end   -- §12 metric：重置局内 deck 追踪

    -- T195 (2026-05-21)：先读关卡 gameplay_mode_id 加载玩法模式参数（其它 manager 后续可读 Mode_Get*）
    -- v6：右基地(敌方城墙)显隐 = 是否 PVP 模式(mode 4)；CampVisualController poll Battle_ShowRightBase 切显隐。
    do
        local mode_id = level_row and (Row_GetInt and Row_GetInt(level_row, "gameplay_mode_id", 1) or 1) or 1
        if Mode_Init ~= nil then Mode_Init(mode_id) end
        -- v6：右基地(敌方城墙)显隐 = PVP(mode4) 或 挑战模式(time_ranking·P2c 玩家可破对方城墙取胜)
        Battle_ShowRightBase = (mode_id == 4) or (Challenge_IsMode ~= nil and Challenge_IsMode())
        print(string.format("[battle] gameplay_mode=%d show_right_base=%s", mode_id, tostring(Battle_ShowRightBase)))
        -- R6：假对局 bot（bot_playbook.tab 有该模式条目才激活；通关模式无条目=不启）
        if Bot_TryStart ~= nil then Bot_TryStart(mode_id) end
    end

    -- 顺序初始化各 manager
    if Economy_Init ~= nil then Economy_Init(initial_gold, difficulty_gold_mul) end
    if Camp_Init ~= nil then Camp_Init(camp_id) end
    if Stash_Init ~= nil then Stash_Init() end
    -- v6：每局重置商场 + 免费铺满（商场常显，进局即有货；修复 replay 复用旧 stock 的问题）
    if Shop_Init ~= nil then Shop_Init() end
    if Shop_FillFree ~= nil then Shop_FillFree() end
    if Synthesis_Init ~= nil then Synthesis_Init() end
    if Rogue_Init ~= nil then Rogue_Init() end
    if SkillCard_Init ~= nil then SkillCard_Init() end   -- Task 2.7
    if Unit_Init ~= nil then Unit_Init() end
    if Enemy_Init ~= nil then Enemy_Init() end
    -- T194 (2026-05-21)：网格状态系统按 level.grid_id 初始化（需在 Drag/Place 之前）
    if GridState_Init ~= nil then
        local grid_id = level_row and (Row_GetInt and Row_GetInt(level_row, "grid_id", 1) or 1) or 1
        GridState_Init(grid_id)
    end
    -- R1c (2026-06-10) 结构重设计·块1-D1.2：按基地等级设三区列阈值（己方区=左起 N 列）。
    --   需在 GridState_Init 后（网格 rows/cols 已就位）+ Camp_Init 后（Camp_GetLevel 可用）。
    if Battle_RefreshZones ~= nil then Battle_RefreshZones() end
    if Drag_Init ~= nil then Drag_Init() end
    if Place_Init ~= nil then Place_Init() end
    if Merge_Init ~= nil then Merge_Init() end
    if Attack_Init ~= nil then Attack_Init() end
    -- P0 (2026-05-31)：技能 runtime 帧驱动接通（buff 到期/DOT + active_cd 调度）（破 Break A）
    if Skill_StartRuntime ~= nil then Skill_StartRuntime() end
    if Wave_Init ~= nil then Wave_Init() end
    -- P1-5：局内任务（抽 3 个 in_battle 任务 + 清零计数器）
    if Task_Init ~= nil then Task_Init() end

    -- 启动怪 AI tick
    if Enemy_StartAITick ~= nil then Enemy_StartAITick() end

    -- 监听 hook
    Battle_RegisterEventHooks()

    -- T207 (2026-05-21)：Lua math.random 默认 seed 固定 → 每局相同随机序列。
    -- 关卡开始时用 os.time() 重置 seed,让怪 spawn row / 抽卡 / buff 选项每局不同。
    -- 加 level_id 让同一秒切关也能拿到不同序列。
    math.randomseed(os.time() + (Battle_State.level_id or 0))
    -- Lua 习惯:randomseed 后前几次输出有偏,丢掉 3 次预热
    math.random(); math.random(); math.random()

    -- 同步 camp_hp 缓存
    if Camp_State then
        Battle_State.castle_hp = Camp_State.hp or 0
        Battle_State.castle_max_hp = Camp_State.max_hp or 0
    end

    Battle_State.ready = true
    Event_Emit(Events.LEVEL_STARTED, Battle_State.level_id)
    Event_Emit("BattleStateChanged", "Idle")

    -- 启动：MVP0 演武模式由 BattleV2 接管；挑战模式走计分计时；其余走塔防波次。
    if BattleV2_IsMode ~= nil and BattleV2_IsMode() then
        if BattleV2_Start ~= nil then BattleV2_Start() end
        print("[battle] v2 mode → BattleV2 接管")
    elseif Challenge_IsMode ~= nil and Challenge_IsMode() then
        Battle_State.phase = "WaveActive"
        Event_Emit("BattleStateChanged", "WaveActive")
        if Challenge_Start ~= nil then Challenge_Start() end
        print("[battle] challenge mode → 计分计时对局开始（跳过波次）")
    elseif Wave_StartLevel ~= nil then
        Wave_StartLevel(Battle_State.level_id)
    end
end

-- ============ 三区 fallback 刷新（块1-D1.2） ============
-- 2026-07-08：优先由 Scene2D Cell.zone 定义每格 own/enemy/public；这里的 own/enemy 只作为无 zone 旧布局 fallback。
-- 接入点：Battle_OnSceneReady 初始化。CampUpgraded 不再扩列。
function Battle_RefreshZones()
    if Battle_SetZones == nil then return end
    -- 2026-06-27 玩法重构 P1b：分区固定——己方=最左 2 列、敌方=最右 2 列（不再随营帐升级扩列）。
    local own, enemy = 2, 2
    Battle_SetZones(own, enemy)
    print(string.format("[battle] zones fixed own=%d enemy=%d", own, enemy))
end

-- ============ 注册 hook（监听全场事件，同步 state） ============

Battle_State.hooks_registered = Battle_State.hooks_registered or false
function Battle_RegisterEventHooks()
    if Battle_State.hooks_registered then return end
    Battle_State.hooks_registered = true

    Event_On("CampHpChanged", function(hp, max_hp)
        Battle_State.castle_hp = hp
        Battle_State.castle_max_hp = max_hp
    end)
    -- 2026-06-27 玩法重构 P1b：分区固定 2/2、营帐不再升级 → 取消 CampUpgraded 扩列联动。
    Event_On("GoldChanged", function(gold)
        Battle_State.gold_in_battle = gold
    end)
    Event_On("LevelUp", function(new_level)
        Battle_State.level_in_battle = new_level
    end)
    Event_On("ExpChanged", function(exp, lv)
        Battle_State.level_exp = exp
        Battle_State.level_in_battle = lv
    end)
    Event_On("RogueChoicePicked", function(buff_id, name)
        Battle_State.buff_pick_count = Battle_State.buff_pick_count + 1
    end)
    Event_On(Events.WAVE_COMPLETED, function(wave_idx)
        Battle_State.wave_idx = wave_idx
    end)
end

-- ============ 配置 / 存档辅助（核心循环 P0）============

-- 取 level.txt 某行
function Battle_GetLevelRow(level_id)
    if CS == nil or CS.HeroDefense == nil or CS.HeroDefense.Config == nil then return nil end
    return CS.HeroDefense.Config.ConfigBridge.GetTableInfo("level", "id", tostring(level_id))
end

-- 取 chapter.txt 某行
function Battle_GetChapterRow(chapter_id)
    if CS == nil or CS.HeroDefense == nil or CS.HeroDefense.Config == nil then return nil end
    return CS.HeroDefense.Config.ConfigBridge.GetTableInfo("chapter", "id", tostring(chapter_id))
end

-- 取 GameConfig.txt 文案（key/value 表），缺失返回 default
function Battle_GetConfigText(key, default_val)
    if CS == nil or CS.HeroDefense == nil or CS.HeroDefense.Config == nil then return default_val end
    local row = CS.HeroDefense.Config.ConfigBridge.GetTableInfo("GameConfig", "key", key)
    if row == nil then return default_val end
    local v = Row_GetString(row, "value", nil)
    if v == nil or v == "" then return default_val end
    return v
end

-- 存档桥可用性（CLAUDE.md §6/§10：xLua delegate 注入后是 userdata，判 nil 不判真假）
function Battle_SaveBridgeReady()
    return Save_GetInt ~= nil and Save_SetInt ~= nil
        and Save_GetString ~= nil and Save_SetString ~= nil
end

-- 读「已解锁最高关卡 id」（桥未就位 → 内存兜底）
-- T218 (2026-05-21):上次通关末关后 Battle_SetMaxUnlocked 可能写 next_level_id 但下一章未配置（如关 1005.next=2001 但 level.txt 无 2001）
--                    → 读出来的 max_unlocked 在 level.txt 找不到 row → LevelSelect 整窗坏掉。
--                    校验 row 存在,不存在则 fallback 到 cleared_ids 内最大已通关 id（保留用户已有进度）,
--                    无 cleared 则 1001;同时回写 save 清坏值。
function Battle_GetMaxUnlocked()
    -- T218 (2026-05-21):直接基于 cleared_ids 算 maxu,不再读 save 里的 level_max_unlocked(以前 SetMaxUnlocked 写过越界值导致整窗坏)
    -- 规则:max(cleared).next_level_id 在 level.txt 则为 maxu;否则停在 max(cleared);无 cleared 则 1001
    if Battle_GetLevelRow == nil then return 1001 end
    local raw = Battle_GetClearedRaw and Battle_GetClearedRaw() or ""
    local maxCleared = 0
    for id_str in string.gmatch(raw, "(%d+)") do
        local id = tonumber(id_str)
        if id and id > maxCleared and Battle_GetLevelRow(id) ~= nil then
            maxCleared = id
        end
    end
    if maxCleared == 0 then return 1001 end
    local row = Battle_GetLevelRow(maxCleared)
    local nxt = Row_GetInt(row, "next_level_id", 0)
    if nxt >= 1001 and Battle_GetLevelRow(nxt) ~= nil then return nxt end
    return maxCleared   -- 末关已通关(下一章未配置) → 停在末关
end

function Battle_SetMaxUnlocked(level_id)
    -- T218:防御 level_id 在 level.txt 不存在(下一章未配置) → 拒绝更新,保留旧值,避免下次启动 LevelSelect 整窗坏
    if Battle_GetLevelRow ~= nil and Battle_GetLevelRow(level_id) == nil then
        print(string.format("[battle] SetMaxUnlocked 拒绝越界 id=%d (level.txt 无该行)", level_id))
        return
    end
    if Battle_SaveBridgeReady() then
        Save_SetInt("level_max_unlocked", level_id)
    else
        Battle_State.mem_max_unlocked = level_id
    end
end

-- 读「已通关 level id 串」（逗号拼接，两端补逗号便于精确匹配）
function Battle_GetClearedRaw()
    if Battle_SaveBridgeReady() then
        return Save_GetString("level_cleared_ids", "")
    end
    return Battle_State.mem_cleared_ids or ""
end

function Battle_SetClearedRaw(raw)
    if Battle_SaveBridgeReady() then
        Save_SetString("level_cleared_ids", raw)
    else
        Battle_State.mem_cleared_ids = raw
    end
end

-- 关卡是否已通关（用逗号包裹避免 100 误匹配 1001）
function Battle_IsLevelCleared(level_id)
    local raw = Battle_GetClearedRaw()
    if raw == nil or raw == "" then return false end
    local wrapped = "," .. raw .. ","
    return string.find(wrapped, "," .. tostring(level_id) .. ",", 1, true) ~= nil
end

-- 标记关卡已通关（追加到逗号串）
function Battle_MarkLevelCleared(level_id)
    if Battle_IsLevelCleared(level_id) then return end
    local raw = Battle_GetClearedRaw()
    if raw == nil or raw == "" then
        raw = tostring(level_id)
    else
        raw = raw .. "," .. tostring(level_id)
    end
    Battle_SetClearedRaw(raw)
end

-- ============ 关卡推进（核心循环 P0-2 流程 A）============

-- 通关后推进关卡进度：标记首通 + 解锁下一关，结果写 Battle_State 供结算页取
function Battle_AdvanceLevelProgress()
    local level_id = Battle_State.level_id or 1001
    local level_row = Battle_GetLevelRow(level_id)

    -- 1. 首通判定 + 标记
    local is_first_clear = not Battle_IsLevelCleared(level_id)
    if is_first_clear then
        Battle_MarkLevelCleared(level_id)
    end

    -- 2. 推进解锁（next_level_id 自然跨章，无需额外章节代码）
    local next_id = 0
    if level_row then
        next_id = Row_GetInt(level_row, "next_level_id", 0)
    end
    if next_id > 0 then
        local cur_max = Battle_GetMaxUnlocked()
        if next_id > cur_max then
            Battle_SetMaxUnlocked(next_id)
        end
    end

    -- 3. 兵种解锁：本批仅记录（无独立兵种系统，不阻塞循环）
    if level_row then
        local soldier_id = Row_GetInt(level_row, "unlock_soldier_id", 0)
        if soldier_id > 0 then
            print(string.format("[battle] level %d unlock soldier_id=%d (记录待兵种系统接入)", level_id, soldier_id))
        end
    end

    Battle_State.last_is_first_clear = is_first_clear
    Battle_State.last_next_level_id = next_id
    print(string.format("[battle] advance level=%d first_clear=%s next=%d",
        level_id, tostring(is_first_clear), next_id))
    return is_first_clear, next_id
end

-- ============ 失败 / 胜利 / 平局 ============

-- camp.hp == 0 / 主动 GG 时调（核心循环 P0-3：先判复活，未用过 → 弹复活面板）
function Battle_OnFailed(reason)
    if Battle_State.phase == "Result" then return end
    print("[battle] battle FAILED reason=" .. tostring(reason or "?"))
    -- 失败时记录当前波次（Wave_ResetAll 会清零，复活后据此重开本波）
    Battle_State.failed_wave_idx = (Wave_State and Wave_State.current_wave) or 1
    -- 停 timer
    if Wave_ResetAll ~= nil then Wave_ResetAll() end
    if Attack_StopTick ~= nil then Attack_StopTick() end
    if Enemy_StopAITick ~= nil then Enemy_StopAITick() end
    if Challenge_Stop ~= nil then Challenge_Stop() end   -- P2c：停挑战计时（破墙/失败出口）

    Battle_State.phase = "Result"

    -- MVP0 v2 没有波次复活语义；失败直接进入现有最终结算，不影响旧模式分支。
    if BattleV2_IsMode ~= nil and BattleV2_IsMode() then
        print("[battle] v2 failed -> direct final result")
        Battle_FinalizeFail(reason)
        return
    end

    -- 复活分叉：首次失败且未用过复活 → 出复活面板（暂停），不立即进失败结算
    if not Battle_State.revive_used then
        if Battle_SetTimeScale ~= nil then Battle_SetTimeScale(0) end
        Battle_State.result_payload = {
            kind = "failed",
            revive_available = true,
            revive_title = Battle_GetConfigText("revive_title", "营地危急！"),
            revive_desc  = Battle_GetConfigText("revive_desc", "看广告召唤援军：营地恢复 50% + 全屏清场"),
        }
        Battle_State.last_result_kind = "failed"
        Battle_State.last_result_reason = tostring(reason or "unknown")
        Event_Emit("BattleStateChanged", "Result")
        Result_PublishPayload()
        print("[battle] failed → 复活面板（1 局 1 次机会）")
        return
    end

    -- 已复活过 → 直接失败结算
    Battle_FinalizeFail(reason)
end

-- 走完整失败结算（复活已用完 / 玩家放弃复活时调）
function Battle_FinalizeFail(reason)
    -- 对局结束冻结所有动画 / VFX / 位移 / Lua tick（timeScale=0 同 pause 机制）
    -- 出口（Next/Retry/Exit）会恢复为 1
    if Battle_SetTimeScale ~= nil then Battle_SetTimeScale(0) end
    -- 经济保留 30%
    local keep_gold = 0
    if Economy_OnBattleFailed ~= nil then
        keep_gold = Economy_OnBattleFailed()
    end
    Battle_State.last_result_kind = "failed"
    Battle_State.last_result_gold = keep_gold
    Battle_State.last_result_reason = tostring(reason or "unknown")
    if Metric_OnBattleSettle ~= nil then Metric_OnBattleSettle(false) end   -- §12 metric：失败终局结算
    Result_BuildFailPayload(keep_gold)
    Event_Emit(Events.LEVEL_FAILED, Battle_State.level_id, reason or "unknown", keep_gold)
    Event_Emit("BattleStateChanged", "Result")
    Result_PublishPayload()
end

-- 所有波次结束 / 主动通关时调
function Battle_OnVictory()
    if Battle_State.phase == "Result" then return end
    Battle_State.phase = "Result"
    print("[battle] battle VICTORY!")
    -- 对局结束冻结所有动画 / VFX / 位移 / Lua tick（timeScale=0 同 pause 机制）
    if Battle_SetTimeScale ~= nil then Battle_SetTimeScale(0) end
    if Wave_ResetAll ~= nil then Wave_ResetAll() end
    if Attack_StopTick ~= nil then Attack_StopTick() end
    if Enemy_StopAITick ~= nil then Enemy_StopAITick() end
    if Challenge_Stop ~= nil then Challenge_Stop() end   -- P2c：停挑战计时（破墙/胜利出口）
    local final_gold = 0
    if Economy_OnBattleVictory ~= nil then
        final_gold = Economy_OnBattleVictory()
    end
    -- 核心循环 P0-2：关卡推进（金币结算后、填 result 前）
    Battle_AdvanceLevelProgress()
    -- 结算状态供 UI poll
    Battle_State.last_result_kind = "victory"
    Battle_State.last_result_gold = final_gold
    Battle_State.last_result_reason = ""
    if Metric_OnBattleSettle ~= nil then Metric_OnBattleSettle(true) end   -- §12 metric：胜利结算
    -- 核心循环 P0-3：构建胜利结算页整包
    Result_BuildVictoryPayload(final_gold)
    Event_Emit(Events.LEVEL_COMPLETED, Battle_State.level_id, final_gold)
    Event_Emit("BattleStateChanged", "Result")
    Result_PublishPayload()
end

function Battle_OnDraw(reason)
    if Battle_State.phase == "Result" then return end
    Battle_State.phase = "Result"
    print("[battle] battle DRAW reason=" .. tostring(reason or "?"))
    if Battle_SetTimeScale ~= nil then Battle_SetTimeScale(0) end
    if Wave_ResetAll ~= nil then Wave_ResetAll() end
    if Attack_StopTick ~= nil then Attack_StopTick() end
    if Enemy_StopAITick ~= nil then Enemy_StopAITick() end
    if Challenge_Stop ~= nil then Challenge_Stop() end
    local final_gold = 0
    if Economy_OnBattleDraw ~= nil then final_gold = Economy_OnBattleDraw() end
    Battle_State.last_result_kind = "draw"
    Battle_State.last_result_gold = final_gold
    Battle_State.last_result_reason = tostring(reason or "draw")
    Battle_State.last_is_first_clear = false
    Battle_State.last_next_level_id = 0
    if Metric_OnBattleSettle ~= nil then Metric_OnBattleSettle("draw") end
    Result_BuildDrawPayload(final_gold)
    Event_Emit("BattleDraw", Battle_State.level_id, final_gold)
    Event_Emit("BattleStateChanged", "Result")
    Result_PublishPayload()
end

-- ============ 奖励 JSON 解析（first_clear_reward_json / replay_reward_json）============

-- 解析形如 {"gold":100,"exp":50,"card_id":"napc_002","diamond":10}
-- 返回 { gold=int, exp=int, diamond=int, card_id=string }（缺省 0 / ""）
function Battle_ParseRewardJson(raw)
    local out = { gold = 0, exp = 0, diamond = 0, card_id = "" }
    if raw == nil or raw == "" or raw == "{}" then return out end
    out.gold    = tonumber(string.match(raw, '"gold"%s*:%s*(%-?%d+)') or "0") or 0
    out.exp     = tonumber(string.match(raw, '"exp"%s*:%s*(%-?%d+)') or "0") or 0
    out.diamond = tonumber(string.match(raw, '"diamond"%s*:%s*(%-?%d+)') or "0") or 0
    out.card_id = string.match(raw, '"card_id"%s*:%s*"([^"]+)"') or ""
    return out
end

-- ============ 结算页整包构建（核心循环 P0-3）============
--
-- result_payload 拍平规则（技术方案 R4/R5）：
--   第一层只放标量字段 + 1 个行数组 rewards；行内字段也全是标量。
--   C# BattleResultController 直接逐字段 / 逐行 poll，不读深层嵌套。

-- 发布完整结算整包。旧 C# BattleResultController 用 unscaledDeltaTime 轮询；
-- 热更 UI 迁成 Timer_Every 后会随 Battle_SetTimeScale(0) 冻结，因此 payload
-- 就绪时必须同步触发一次 poll，不能只依赖 0.3s 周期轮询。
function Result_PublishPayload()
    local payload = Battle_State and Battle_State.result_payload or nil
    if payload == nil then return false end
    payload.ready = true
    if WndResult_Poll ~= nil then
        WndResult_Poll()
        return true
    end
    print("[result] payload ready but WndResult_Poll unavailable")
    return false
end

-- 胜利结算页
function Result_BuildVictoryPayload(final_gold)
    local level_id = Battle_State.level_id or 1001
    local level_row = Battle_GetLevelRow(level_id)
    local is_first = Battle_State.last_is_first_clear

    local rewards = {}
    -- 行 1：通关金币（Economy 已 ×victory_extra_gold_ratio）
    rewards[#rewards + 1] = { label = "通关金币", amount = final_gold or 0, kind = "gold" }

    -- 行 2+：首通 → first_clear_reward_json；重打 → replay_reward_json
    local reward_json = ""
    if level_row then
        reward_json = Row_GetString(level_row,
            is_first and "first_clear_reward_json" or "replay_reward_json", "{}")
    end
    local extra = Battle_ParseRewardJson(reward_json)
    local prefix = is_first and "首通" or "复战"
    if extra.gold > 0 then
        rewards[#rewards + 1] = { label = prefix .. "金币", amount = extra.gold, kind = "gold" }
    end
    if extra.exp > 0 then
        rewards[#rewards + 1] = { label = prefix .. "经验", amount = extra.exp, kind = "exp" }
    end
    if extra.diamond > 0 then
        rewards[#rewards + 1] = { label = prefix .. "钻石", amount = extra.diamond, kind = "diamond" }
    end
    if extra.card_id ~= "" then
        rewards[#rewards + 1] = { label = "获得卡牌", amount = 0, kind = "card", card_id = extra.card_id }
    end
    -- 行：解锁兵种提示
    local soldier_id = level_row and Row_GetInt(level_row, "unlock_soldier_id", 0) or 0
    if soldier_id > 0 then
        rewards[#rewards + 1] = { label = "解锁新兵种", amount = 0, kind = "soldier" }
    end

    -- P1-5：追加局内任务行（kind="task"）
    Result_AppendTaskRows(rewards)

    -- 章末关额外文案
    local chapter_finish = ""
    if level_row and Row_GetBool(level_row, "is_chapter_boss", false) then
        local ch = Battle_GetChapterRow(Row_GetInt(level_row, "chapter_id", 1))
        if ch then chapter_finish = Row_GetString(ch, "chapter_finish_text", "") end
    end

    Battle_State.result_payload = {
        kind = "victory",
        title = Battle_GetConfigText("result_title_victory", "凯旋！"),
        chapter_finish_text = chapter_finish,
        rewards = rewards,
        next_level_id = Battle_State.last_next_level_id or 0,
        can_retry = false,
        revive_available = false,
        -- 入库快照（玩家点领取时按此发放，避免重复 / 漏发）
        base_gold = final_gold or 0,
        extra_gold = extra.gold, extra_exp = extra.exp,
        extra_diamond = extra.diamond, extra_card_id = extra.card_id,
    }
    print(string.format("[result] victory payload built: rewards=%d next=%d first=%s",
        #rewards, Battle_State.last_next_level_id or 0, tostring(is_first)))
end

-- P1-5：把本局任务并入结算页 rewards 列表（kind="task"，胜/负页都追加）
-- 行内字段全标量（技术方案 R4），C# BattleResultController 逐字段读
function Result_AppendTaskRows(rewards)
    if Task_GetActive == nil then return end   -- task_manager 未加载 → 容错跳过
    local active = Task_GetActive()
    for _, t in ipairs(active) do
        rewards[#rewards + 1] = {
            kind      = "task",
            label     = t.description or "任务",
            amount    = 0,                             -- 任务行不用 amount
            progress  = t.progress or 0,
            target    = t.cond_target or 0,
            done      = t.done and true or false,
            claimed   = t.claimed and true or false,
            ad_double = t.ad_double and true or false,
            task_id   = t.task_id or "",
        }
    end
end

-- 失败结算页
local function Result_GetFailTitle()
    local fallback = Battle_GetConfigText("result_title_fail", "")
    if BattleV2_IsCoreMode == nil or not BattleV2_IsCoreMode() then return fallback end
    local reason = tostring(Battle_State.last_result_reason or "")
    local eliminated = reason == "v2_core_own_eliminated"
        or reason == "v2_core_simultaneous_elimination"
    local key = eliminated and "result_title_fail_core_eliminated" or "result_title_fail_core_judged"
    return Battle_GetConfigText(key, fallback)
end

function Result_BuildFailPayload(keep_gold)
    local rewards = {}
    rewards[#rewards + 1] = { label = "保留金币", amount = keep_gold or 0, kind = "gold" }

    -- P1-5：失败局完成的任务也可领（留存正向）
    Result_AppendTaskRows(rewards)

    Battle_State.result_payload = {
        kind = "failed",
        title = Result_GetFailTitle(),
        chapter_finish_text = "",
        rewards = rewards,
        next_level_id = 0,
        can_retry = true,            -- 失败页给「重试本关」
        revive_available = false,    -- 复活机会已在 Battle_OnFailed 阶段判完
        base_gold = keep_gold or 0,
        extra_gold = 0, extra_exp = 0, extra_diamond = 0, extra_card_id = "",
    }
    print(string.format("[result] fail payload built: keep_gold=%d", keep_gold or 0))
end

function Result_BuildDrawPayload(final_gold)
    local rewards = {
        { label = "平局奖励", amount = final_gold or 0, kind = "gold" },
    }
    Result_AppendTaskRows(rewards)
    Battle_State.result_payload = {
        kind = "draw",
        title = Battle_GetConfigText("result_title_draw", "战成平局"),
        chapter_finish_text = "",
        rewards = rewards,
        next_level_id = 0,
        can_retry = true,
        revive_available = false,
        base_gold = final_gold or 0,
        extra_gold = 0, extra_exp = 0, extra_diamond = 0, extra_card_id = "",
    }
    print(string.format("[result] draw payload built: reward_gold=%d", final_gold or 0))
end

-- 奖励入库（幂等：一局只发一次；gold_mult 只翻金币，钻石不翻防变现失衡）
-- 退出 / 下一关 / 重试任一按钮都会触发；广告翻倍只是先把 gold_mult 设成 2。
function Result_DispatchRewards(gold_mult)
    local p = Battle_State.result_payload
    if p == nil then return end
    if p.rewards_dispatched then return end   -- 幂等守卫：已发放则跳过
    p.rewards_dispatched = true
    gold_mult = gold_mult or 1.0

    local gold = math.floor(((p.base_gold or 0) + (p.extra_gold or 0)) * gold_mult)
    if Save_AddCoins ~= nil then
        Save_AddCoins(gold)
    end
    if (p.extra_diamond or 0) > 0 and Save_AddGems ~= nil then
        Save_AddGems(p.extra_diamond)   -- 钻石不翻倍，固定发放
    end
    -- exp / card_id：无局外消费方，本批仅展示不入库（技术方案 R7）
    print(string.format("[result] dispatch gold=%d (mult=%.1f) diamond=%d",
        gold, gold_mult, p.extra_diamond or 0))
end

-- 清结算页状态（领取 / 退出后调，防再触发）
function Result_Clear()
    Battle_State.result_payload = nil
    Battle_State.last_result_kind = ""
end

-- 发起回主界面时立即进入 UI 抑制态。不能等 GameScene OnDisable 后才清，
-- 否则 battle_result/reward_choose 的 0.2/0.3s 轮询可能在切场景途中迟到打开。
local function Battle_RunExitCleanup(reason)
    if Battle_State.exit_cleanup_done == true then return end
    Battle_State.exit_cleanup_done = true
    Battle_State.returning_to_menu = true
    Battle_State.paused = false
    Battle_State.result_payload = nil
    Battle_State.last_result_kind = ""
    Battle_State.last_result_gold = 0
    Battle_State.last_result_reason = ""
    Battle_State.last_is_first_clear = false
    Battle_State.last_next_level_id = 0
    Battle_State.failed_wave_idx = 0
    -- MVP1 防御清理：未匹配/未消费的局前包不得污染返回菜单后的 GM、重试或调试直进。
    if PreMatch_State ~= nil then PreMatch_State.pending = nil end

    if Event_Emit ~= nil then Event_Emit("BattlePaused", false) end
    if Wave_ResetAll ~= nil then Wave_ResetAll() end
    if Attack_ResetAll ~= nil then Attack_ResetAll() end
    if Skill_StopRuntime ~= nil then Skill_StopRuntime() end
    if Enemy_ResetAll ~= nil then Enemy_ResetAll() end
    if Unit_ResetAll ~= nil then Unit_ResetAll() end
    if BattleV2_Reset ~= nil then BattleV2_Reset() end
    if Challenge_Reset ~= nil then Challenge_Reset() end
    if Drag_ResetAll ~= nil then Drag_ResetAll() end

    -- 点击返回主界面时不要等 GameScene 卸载，立刻清掉 C# 侧单位 / 怪物 / VFX 句柄。
    if CS ~= nil and CS.HeroDefense ~= nil and CS.HeroDefense.Battle ~= nil
        and CS.HeroDefense.Battle.BattleBridge ~= nil
        and CS.HeroDefense.Battle.BattleBridge.OnBattleSceneExit ~= nil then
        CS.HeroDefense.Battle.BattleBridge.OnBattleSceneExit()
    end

    if Battle_SetTimeScale ~= nil then Battle_SetTimeScale(1) end
    Battle_State.phase = "Idle"
    Battle_State.ready = false
    print("[battle] exit cleanup reason=" .. tostring(reason or "unknown"))
end

function Battle_BeginReturnToMenu()
    Battle_RunExitCleanup("return_to_menu")
    if BattleUI_CloseAllForMainMenu ~= nil then BattleUI_CloseAllForMainMenu() end
end

-- ============ 结算页按钮路由（核心循环 P0-3，C# BattleResultController 转发）============

-- 取「本结算页金币倍率」（广告翻倍点过则为 2，否则 1）
function Result_GoldMult()
    local p = Battle_State.result_payload
    return (p and p.gold_doubled) and 2.0 or 1.0
end

-- 「下一关」：先按倍率结算入库，再设 PendingLevelId 重载 GameScene（不回主菜单）
function Result_OnClickNext()
    local p = Battle_State.result_payload
    local next_id = p and p.next_level_id or 0
    if next_id <= 0 then
        print("[result] OnClickNext: 无下一关")
        return
    end
    Result_DispatchRewards(Result_GoldMult())
    Result_Clear()
    if Battle_SetTimeScale ~= nil then Battle_SetTimeScale(1) end   -- 离开结算 → 恢复时间流
    Battle_LoadLevel(next_id)
end

-- 「返回主菜单」前的领取（C# 随后卸载 GameScene）
function Result_OnClickClaimAndExit()
    Result_DispatchRewards(Result_GoldMult())
    Result_Clear()
    if Battle_SetTimeScale ~= nil then Battle_SetTimeScale(1) end   -- 退出主菜单前恢复时间流（否则主菜单也会被冻）
    print("[result] claim and exit")
end

-- 「看广告翻倍领取」：只标记金币 ×2，不结算 / 不退出
-- 实际入库仍由玩家点「下一关」/「返回」/「重试」时统一执行（Result_DispatchRewards 幂等）
function Result_OnClickDoubleReward()
    local p = Battle_State.result_payload
    if p == nil or p.gold_doubled then return end   -- 已翻倍则无视重复点击
    local function on_reward()
        local pp = Battle_State.result_payload
        if pp ~= nil then pp.gold_doubled = true end
        print("[result] 金币翻倍已生效（待领取时按 ×2 结算）")
    end
    if Ad_Show ~= nil then
        Ad_Show("ad_double_reward", on_reward)
    else
        print("[result] Ad_Show 桥未就位，直接生效翻倍（兜底）")
        on_reward()
    end
end

-- 「重试本关」：先结算入库，再重进当前 level_id
function Result_OnClickRetry()
    Result_DispatchRewards(Result_GoldMult())
    Result_Clear()
    if Battle_SetTimeScale ~= nil then Battle_SetTimeScale(1) end   -- 离开结算 → 恢复时间流
    Battle_LoadLevel(Battle_State.level_id or 1001)
end

-- 复活面板「看广告复活」
function Result_OnClickReviveAd()
    local function on_reward()
        Battle_ClearField()                       -- 先清场（移除全部敌人）
        if Battle_TryRevive ~= nil then Battle_TryRevive() end  -- 营地回 50% + phase=WaveActive + 重启 tick
        if Battle_SetTimeScale ~= nil then Battle_SetTimeScale(1) end
        Battle_State.result_payload = nil
        -- 续战：Wave_ResetAll 已清波状态 → 重开失败时所在波（备战 banner + prep_time）
        local resume_wave = Battle_State.failed_wave_idx or 1
        print(string.format("[result] revive via ad → 重开波 %d", resume_wave))
        if Wave_Start ~= nil then Wave_Start(resume_wave) end
    end
    if Ad_Show ~= nil then
        Ad_Show("ad_revive", on_reward)
    else
        print("[result] Ad_Show 桥未就位，直接复活（兜底）")
        on_reward()
    end
end

-- 复活面板「放弃」→ 走完整失败结算
function Result_OnClickGiveUp()
    print("[result] give up revive → 失败结算")
    Battle_FinalizeFail(Battle_State.last_result_reason or "give_up")
end

-- 清全场敌人（复活清场用；enemy_manager 无独立清场函数 → 复用 Enemy_ResetAll）
function Battle_ClearField()
    if Enemy_ResetAll ~= nil then
        Enemy_ResetAll()
        print("[battle] field cleared (all enemies removed)")
    end
end

-- 切到指定关卡（设静态属性 + 加载 GameScene）
function Battle_LoadLevel(level_id)
    if CS == nil or CS.HeroDefense == nil then return end
    CS.HeroDefense.Battle.BattleSceneController.PendingLevelId = level_id
    local loader = CS.HeroDefense.Core.SceneLoader.Instance
    if loader ~= nil then
        print(string.format("[battle] load level %d → GameScene", level_id))
        loader:LoadContentScene("GameScene")
    end
end

-- 返回主菜单（暂停面板 wnd_pause / 结算面板复用）：恢复 timeScale + 切回 MainScene。
--   卸载 GameScene 时 BattleSceneController.OnDisable 自动跑 Lua 清理(Battle_OnSceneExit) + 显回主菜单。
function Battle_ReturnToMenu()
    if Battle_BeginReturnToMenu ~= nil then Battle_BeginReturnToMenu() end
    Battle_State.paused = false
    if Battle_SetTimeScale ~= nil then Battle_SetTimeScale(1) end   -- 暂停态 timeScale=0 → 卸载前强制恢复，避免主菜单冻结
    if CS ~= nil and CS.HeroDefense ~= nil then
        local loader = CS.HeroDefense.Core.SceneLoader.Instance
        if loader ~= nil then
            print("[battle] return to main menu → MainScene")
            loader:LoadContentScene("MainScene")
        end
    end
end

-- ============ 主界面关卡选择窗口（阶段 1）============
-- C# BattleTabController 驱动：展示选中关卡缩略图 + 前后切换 + 通关状态。
-- 选中关 id 存 Battle_State.select_level_id。

function LevelSelect_EnsureInit()
    local maxu = Battle_GetMaxUnlocked()
    if Battle_State.select_level_id == nil then
        Battle_State.select_level_id = maxu
    end
    -- 自由浏览模式：不强制 clamp 到 maxu 以下，只兜底首关下限（解锁判断留 StartSelected）
    if Battle_State.select_level_id < 1001 then Battle_State.select_level_id = 1001 end
    -- T218 (2026-05-21)：select 在 level.txt 没 row 时 fallback 1001（防止上次保存末关 next=2001 但 2001 未配置）
    if Battle_GetLevelRow ~= nil and Battle_GetLevelRow(Battle_State.select_level_id) == nil then
        Battle_State.select_level_id = 1001
    end
end

-- 上一关可切：prev_level_id 指向存在的关卡行（已通关前置关一定 ≤ max_unlocked，无需额外门控）
function LevelSelect_HasPrev()
    LevelSelect_EnsureInit()
    local row = Battle_GetLevelRow(Battle_State.select_level_id)
    if row == nil then return false end
    local prev = Row_GetInt(row, "prev_level_id", 0)
    return prev >= 1001 and Battle_GetLevelRow(prev) ~= nil
end

-- 下一关可切：next_level_id 已解锁（id <= max_unlocked_level_id）才亮
-- 设计：Docs/_archive/.../core-loop-design.md §2.4「id <= max_unlocked_level_id ? 可点 : 灰锁」
-- 即未通关当前关卡前，下一关 id > max_unlocked → Next 按钮灰
function LevelSelect_HasNext()
    LevelSelect_EnsureInit()
    local row = Battle_GetLevelRow(Battle_State.select_level_id)
    if row == nil then return false end
    local nxt = Row_GetInt(row, "next_level_id", 0)
    if nxt < 1001 or Battle_GetLevelRow(nxt) == nil then return false end
    return nxt <= Battle_GetMaxUnlocked()
end

function LevelSelect_Prev()
    if not LevelSelect_HasPrev() then return end
    local row = Battle_GetLevelRow(Battle_State.select_level_id)
    Battle_State.select_level_id = Row_GetInt(row, "prev_level_id", Battle_State.select_level_id)
end

function LevelSelect_Next()
    if not LevelSelect_HasNext() then return end
    local row = Battle_GetLevelRow(Battle_State.select_level_id)
    Battle_State.select_level_id = Row_GetInt(row, "next_level_id", Battle_State.select_level_id)
end

-- 窗口渲染数据（C# 逐项 poll）
function LevelSelect_GetName()
    LevelSelect_EnsureInit()
    local row = Battle_GetLevelRow(Battle_State.select_level_id)
    if row == nil then return "关卡 " .. tostring(Battle_State.select_level_id) end
    return Row_GetString(row, "name_cn", "关卡 " .. tostring(Battle_State.select_level_id))
end

-- 缩略图键（暂用 level.txt scene_bg_key；专属缩略图待阶段 2 美术）
function LevelSelect_GetThumbKey()
    LevelSelect_EnsureInit()
    local row = Battle_GetLevelRow(Battle_State.select_level_id)
    if row == nil then return "" end
    return Row_GetString(row, "scene_bg_key", "")
end

function LevelSelect_IsSelectedCleared()
    LevelSelect_EnsureInit()
    return Battle_IsLevelCleared(Battle_State.select_level_id)
end

-- 进入选中关
function LevelSelect_StartSelected()
    LevelSelect_EnsureInit()
    Battle_LoadLevel(Battle_State.select_level_id)
end

-- ============ 复活（看广告 / 钻石复活，buff 池 ad_revive_per_battle=1 单局上限）============

function Battle_TryRevive()
    if Battle_State.revive_used then return false end
    if Battle_State.phase ~= "Result" then return false end
    Battle_State.revive_used = true
    -- R1e：复活基地回 50%（基地血量真相在 grid_state 己方基地格）
    if GridState_RefillBase ~= nil and GridState_GetBaseMaxHp ~= nil then
        GridState_RefillBase("own", math.floor(GridState_GetBaseMaxHp("own") * 0.5))
    elseif Camp_State then
        Camp_State.hp = math.floor((Camp_State.max_hp or 300) * 0.5)
        Event_Emit("CampHpChanged", Camp_State.hp, Camp_State.max_hp)
    end
    Battle_State.phase = "WaveActive"
    if Attack_StartTick ~= nil then Attack_StartTick() end
    if Enemy_StartAITick ~= nil then Enemy_StartAITick() end
    Event_Emit("BattleRevived", Battle_State.level_id)
    Event_Emit("BattleStateChanged", "WaveActive")
    print("[battle] revive used")
    return true
end

-- ============ 暂停 / 恢复 ============

function Battle_TogglePause()
    Battle_State.paused = not Battle_State.paused
    local scale = Battle_State.paused and 0 or Battle_State.time_scale
    if Battle_SetTimeScale ~= nil then
        Battle_SetTimeScale(scale)
    end
    Event_Emit("BattlePaused", Battle_State.paused)
    print("[battle] paused=" .. tostring(Battle_State.paused))
end

function Battle_OnPauseRequest()
    -- C# 端 LuaBridge.FireEvent 或外部触发暂停
    Battle_TogglePause()
end

-- ============ 倍速 ============

function Battle_SetSpeed(scale)
    scale = scale or 1.0
    Battle_State.time_scale = scale
    if not Battle_State.paused and Battle_SetTimeScale ~= nil then
        Battle_SetTimeScale(scale)
    end
    Event_Emit("BattleSpeedChanged", scale)
end

function Battle_OnSpeedChange(scale)
    Battle_SetSpeed(scale)
end

-- ============ UI Handler（HUD 按钮 OnClick → Lua）============

function Battle_OnPauseClicked()
    Battle_TogglePause()
end

-- 倍速循环 1x → 2x → 3x → 1x
function Battle_OnSpeedToggleClicked()
    local cur = Battle_State.time_scale or 1.0
    local nxt = 1.0
    if math.abs(cur - 1.0) < 0.1 then nxt = 2.0
    elseif math.abs(cur - 2.0) < 0.1 then nxt = 3.0
    else nxt = 1.0
    end
    Battle_SetSpeed(nxt)
    print(string.format("[battle] speed toggled: %.0fx → %.0fx", cur, nxt))
end

-- ============ 查询 ============

function Battle_GetPhase()
    return Battle_State.phase or "Idle"
end

function Battle_IsWaveActive()
    return Battle_State.phase == "WaveActive"
end

function Battle_GetWaveIdx()
    return Battle_State.wave_idx or 0
end

function Battle_GetLevelId()
    return Battle_State.level_id or 0
end

function Battle_IsPaused()
    return Battle_State.paused or false
end

-- ============ 退出场景 ============

function Battle_OnSceneExit()
    Battle_RunExitCleanup("scene_exit")
end
