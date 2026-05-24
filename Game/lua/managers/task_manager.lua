-- Game/lua/managers/task_manager.lua
-- Agent F / Step 9 — 局内任务管理（每局开局随机抽 3 个 in_battle 任务）
--
-- 数据源：task_def.txt（Agent B 已填）
--   - IB001-IB003 刷新次数（3/5/10）
--   - IB004-IB006 解锁格子（12/20/30）
--   - IB007-IB009 合成次数（3/5/8）
--   - IB010-IB011 合成稀有度（紫/橙）
--   - IB012      击杀数（100）
--
-- 进度跟踪事件源（P1-5 接线 2026-05-18，事件名对齐现有系统实际 emit）：
--   - InventoryRefreshed → refresh_count   （stash_manager 刷新成功 emit）
--   - GridUnlocked       → unlock_cells    （place_logic 解锁卡落位 emit）
--   - UnitSynthesized    → synth_count / synth_epic / synth_legend（merge_logic / place_logic emit，参数 (handle, npc_id, rarity, pool_id)）
--   - EnemyKilled        → kill_count      （enemy_manager 击杀 emit）
--
-- 奖励：金币走持久货币 Save_AddCoins（结算页领取时局内 gold 已清零，不能走 Economy_AddGold）；
--       双倍领取（看广告）由结算页 C# 行按钮调 Task_ClaimDouble

Task_State = Task_State or {
    ready = false,
    active_tasks = nil,       -- 本局抽的 3 个任务（含 progress / target / done）
    task_pool = nil,          -- task_def.txt 中 type=in_battle 的全部任务
    counters = nil,           -- 共享计数器（refresh_count / unlock_cells / synth_count / synth_epic / synth_legend / kill_count）
    listeners_bound = false,
}

-- 任务展示数（开局抽几个）
Task_State.MAX_ACTIVE = Task_State.MAX_ACTIVE or 3

-- 解析 {"key":int,...} 形式的对象 json 列（task_def 的 condition_json / reward_json
-- 是对象 json，TabParser 不解析对象 json → 列值为原始串，须 string.match 提取）
function Task_ParseIntJson(raw)
    local t = {}
    if raw == nil then return t end
    for k, v in string.gmatch(tostring(raw), '"([%w_]+)"%s*:%s*(%-?%d+)') do
        t[k] = tonumber(v) or 0
    end
    return t
end

-- ============ 初始化 ============

function Task_Init()
    Task_State.counters = {
        refresh_count = 0,
        unlock_cells  = 0,
        synth_count   = 0,
        synth_epic    = 0,
        synth_legend  = 0,
        kill_count    = 0,
    }

    -- 加载 task_def.txt，按 type==in_battle 过滤
    if not Task_State.task_pool then
        Task_State.task_pool = {}
        local cfg = (CS and CS.HeroDefense and CS.HeroDefense.Config) and CS.HeroDefense.Config.ConfigBridge or nil
        local rows = cfg ~= nil and Row_ListToArray(cfg.GetTableList("task_def")) or {}
        if #rows > 0 then
            for _, row in ipairs(rows) do
                if Row_GetString(row, "type", "") == "in_battle" then
                    table.insert(Task_State.task_pool, Task_ParseDef(row))
                end
            end
        else
            print("[task] task_def.txt empty / not loaded")
        end
    end

    -- 抽 3 个（按 weight 加权）
    Task_State.active_tasks = Task_PickWeighted(Task_State.task_pool, Task_State.MAX_ACTIVE)

    -- 注册事件监听（仅一次）
    if not Task_State.listeners_bound then
        Task_BindListeners()
        Task_State.listeners_bound = true
    end

    Task_State.ready = true
    if Event_Emit ~= nil then Event_Emit("TasksChanged") end
    print(string.format("[task] init done, %d tasks chosen", #Task_State.active_tasks))
end

function Task_ParseDef(row)
    return {
        task_id     = Row_GetString(row, "task_id", ""),
        type        = Row_GetString(row, "type", "in_battle"),
        -- condition_json / reward_json 是对象 json 列 → 取原始值解析为 table
        condition   = Task_ParseIntJson(Row_GetRaw(row, "condition_json")),
        reward      = Task_ParseIntJson(Row_GetRaw(row, "reward_json")),
        ad_double   = Row_GetBool(row, "ad_double_allow", false),
        weight      = Row_GetInt(row, "weight", 1),
        description = Row_GetString(row, "description", ""),
        -- 解出 condition 单一字段（IB001: condition={"refresh_count":3} → key=refresh_count target=3）
        cond_key    = nil,
        cond_target = 0,
    }
end

-- 加权抽样 N 个不重复任务（k=N <= pool size）
function Task_PickWeighted(pool, n)
    local out = {}
    if not pool or #pool == 0 then return out end

    local copy = {}
    for _, t in ipairs(pool) do table.insert(copy, t) end

    local count = math.min(n, #copy)
    for _ = 1, count do
        local total = 0
        for _, t in ipairs(copy) do total = total + (t.weight or 1) end
        if total <= 0 then break end
        local roll = math.random() * total
        local acc = 0
        local picked_index = #copy
        for i, t in ipairs(copy) do
            acc = acc + (t.weight or 1)
            if roll <= acc then picked_index = i; break end
        end
        local picked = table.remove(copy, picked_index)
        -- 解析 cond_key / cond_target（只取第一对）
        if picked.condition and type(picked.condition) == "table" then
            for k, v in pairs(picked.condition) do
                picked.cond_key = tostring(k)
                picked.cond_target = tonumber(v) or 0
                break
            end
        end
        picked.progress = 0
        picked.done = false
        picked.claimed = false
        table.insert(out, picked)
    end
    return out
end

-- ============ 事件监听 ============

function Task_BindListeners()
    if Event_On == nil then return end
    Event_On("InventoryRefreshed", function() Task_OnEvent("refresh_count", 1) end)
    Event_On("GridUnlocked",       function(count) Task_OnEvent("unlock_cells", count or 1) end)
    -- UnitSynthesized 实参 = (handle, npc_id, rarity, pool_id)；rarity 是字符串 rEpic/rLegend
    Event_On("UnitSynthesized",    function(handle, npc_id, rarity)
        Task_OnEvent("synth_count", 1)
        local r = tostring(rarity or "")
        if r == "rEpic"   then Task_OnEvent("synth_epic", 1) end
        if r == "rLegend" then Task_OnEvent("synth_legend", 1) end
    end)
    Event_On("EnemyKilled", function() Task_OnEvent("kill_count", 1) end)
end

-- 统一进度推进入口
function Task_OnEvent(counter_key, delta)
    if not Task_State.ready then return end
    if not Task_State.counters[counter_key] then
        Task_State.counters[counter_key] = 0
    end
    Task_State.counters[counter_key] = Task_State.counters[counter_key] + (delta or 1)

    -- 把 counter 同步给 active_tasks 的 progress
    local any_changed = false
    for _, t in ipairs(Task_State.active_tasks or {}) do
        if not t.done and t.cond_key == counter_key then
            t.progress = Task_State.counters[counter_key]
            if t.progress >= t.cond_target then
                t.progress = t.cond_target
                t.done = true
                if Feedback_VibrateSuccess ~= nil then Feedback_VibrateSuccess() end
                if Event_Emit ~= nil then Event_Emit("TaskCompleted", t.task_id) end
                print(string.format("[task] COMPLETE %s — %s", t.task_id, t.description))
            end
            any_changed = true
        end
    end
    if any_changed and Event_Emit ~= nil then Event_Emit("TasksChanged") end
end

-- ============ 奖励派发 ============

function Task_ClaimReward(task_id)
    if not Task_State.ready then return false end
    for _, t in ipairs(Task_State.active_tasks or {}) do
        if t.task_id == task_id then
            if not t.done or t.claimed then return false end
            Task_DispatchReward(t.reward, 1.0)
            t.claimed = true
            if Event_Emit ~= nil then Event_Emit("TaskRewarded", task_id, false) end
            return true
        end
    end
    return false
end

-- 双倍领取（看广告）
function Task_ClaimDouble(task_id)
    if not Task_State.ready then return false end
    for _, t in ipairs(Task_State.active_tasks or {}) do
        if t.task_id == task_id then
            if not t.done or t.claimed then return false end
            if not t.ad_double then
                -- 不支持双倍 → 普通领取
                return Task_ClaimReward(task_id)
            end
            -- 走广告
            local on_reward = function()
                Task_DispatchReward(t.reward, 2.0)
                t.claimed = true
                if Event_Emit ~= nil then Event_Emit("TaskRewarded", task_id, true) end
            end
            if Ad_Show ~= nil then
                Ad_Show("ad_task_double", on_reward)
            else
                print("[task] Ad_Show not injected, simulating double reward")
                on_reward()
            end
            return true
        end
    end
    return false
end

function Task_DispatchReward(reward, mult)
    mult = mult or 1.0
    if not reward or type(reward) ~= "table" then return end
    for key, val in pairs(reward) do
        local v = tonumber(val) or 0
        v = math.floor(v * mult)
        if key == "gold" then
            -- R2：局内任务奖励在结算页领取，此时局内 gold 已清零 →
            -- 必须走持久货币 Save_AddCoins（与 P0 结算 Result_DispatchRewards 同款入库通道）
            if Save_AddCoins ~= nil then
                Save_AddCoins(v)
            elseif Economy_AddGold ~= nil then
                -- 桥未就位兜底（仅编辑器早期 / 异常路径）
                Economy_AddGold(v)
            end
        elseif key == "diamond" then
            if Save_AddGems ~= nil then
                Save_AddGems(v)
            elseif Economy_AddDiamond ~= nil then
                Economy_AddDiamond(v)
            end
        elseif key == "exp" and Economy_AddExp ~= nil then
            Economy_AddExp(v)
        elseif Economy_AddItem ~= nil then
            Economy_AddItem(key, val)
        else
            print(string.format("[task] reward %s=%s (no economy hook)", tostring(key), tostring(val)))
        end
    end
end

-- ============ 查询 ============

function Task_GetActive()
    return Task_State.active_tasks or {}
end

function Task_GetCounter(key)
    return Task_State.counters and Task_State.counters[key] or 0
end

function Task_GetCompletedCount()
    local n = 0
    for _, t in ipairs(Task_State.active_tasks or {}) do
        if t.done then n = n + 1 end
    end
    return n
end
