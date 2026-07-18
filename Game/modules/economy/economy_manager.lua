-- Game/lua/module/economy/economy_manager.lua
-- Agent D / Step 6-7 — 三货币 + 局内经济
--
-- 职责：
--   - 三货币 gold（局内）/ diamond（局外硬通货）/ stamina（体力）— 本表只管 gold；diamond/stamina 由 SaveManager 持久化
--   - 局内 gold：起始 60 / 70 / 85 / 100 / 120（按 level chapter 查 economy.txt）
--   - 刷新阶梯：波次 1-3 = 10g / 波次 4 = 15g / 波次 5 = 20g（gacha_refresh_cost_curve）
--   - 失败保留 30%（fail_keep_gold_ratio）
--   - 击杀 / 营地受伤 / 局内升级经验回调
--
-- xLua delegate userdata 坑：ConfigBridge.GetTable* 返回的 Dictionary 在 Lua 端是 table，字段名按 C# 大小写访问
--
-- 命名约定（CLAUDE.md §6）：
--   - 全局 `Economy_*` 函数（动词式：Economy_AddGold / Economy_SpendGold）
--   - 状态用 `Economy_State = Economy_State or {...}` 幂等 table（支持热重载）
--   - 不返回 module table

Economy_State = Economy_State or {
    ready          = false,
    gold           = 0,        -- 局内金币
    level          = 1,        -- 局内 levelup 等级（不是关卡等级）
    exp            = 0,        -- 局内经验
    diamond_runtime= 0,        -- 局内累积钻石（局结算才结算到 SaveManager）
    -- 缓存（Economy_Init 时填）
    refresh_cost_curve = {},   -- { ["1"]=10, ["2"]=10, ... } string-key json
    exp_curve          = {},   -- 同上
    fail_keep_ratio    = 0.30,
    victory_extra_ratio= 1.50,
    ad_double_ratio    = 2.0,
    crit_default       = 0.05,
    crit_dmg_mul       = 1.5,
    gold_cap           = 0,    -- Phase4: 局内金币上限(0=不限)，反通胀
    difficulty_gold_mul= 1.0,  -- Phase6-B: 关卡难度赏金乘子(level.difficulty_gold_mul)，与怪血爬升同曲线防死亡螺旋
    -- 2026-06-27 玩法重构 P1a：商店经验升级（复用本局 level 轴；Shop_GetLevel 用它）
    buy_exp_cost       = 4,     -- 买经验花 gold
    buy_exp_amount     = 4,     -- 每次买经验得 exp
    shop_level_cap     = 9,     -- 商店等级上限（Shop_GetLevel 封顶；不限制 levelup 本身/肉鸽）
}

-- ============ 初始化 ============

function Economy_Init(initial_gold, difficulty_gold_mul)
    -- 读 economy.txt 全部 key/value 加载缓存
    if CS == nil or CS.HeroDefense == nil or CS.HeroDefense.Config == nil then
        print("[economy] ConfigBridge 不可用，跳过 economy.txt 加载")
    else
        local cfg = CS.HeroDefense.Config.ConfigBridge
        Economy_State.fail_keep_ratio     = Economy_ReadFloat(cfg, "fail_keep_gold_ratio", 0.30)
        Economy_State.victory_extra_ratio = Economy_ReadFloat(cfg, "victory_extra_gold_ratio", 1.50)
        Economy_State.ad_double_ratio     = Economy_ReadFloat(cfg, "ad_double_gold_ratio", 2.0)
        Economy_State.crit_default        = Economy_ReadFloat(cfg, "crit_default", 0.05)
        Economy_State.crit_dmg_mul        = Economy_ReadFloat(cfg, "crit_dmg_mul", 1.5)
        Economy_State.refresh_cost_curve  = Economy_ReadJson(cfg, "gacha_refresh_cost_curve", {})
        Economy_State.exp_curve           = Economy_ReadJson(cfg, "levelup_exp_curve", {})
        Economy_State.gold_cap            = Economy_ReadInt(cfg, "gold_cap", 0)
        Economy_State.buy_exp_cost        = Economy_ReadInt(cfg, "buy_exp_cost", 4)
        Economy_State.buy_exp_amount      = Economy_ReadInt(cfg, "buy_exp_amount", 4)
        Economy_State.shop_level_cap      = Economy_ReadInt(cfg, "shop_level_cap", 9)
    end

    Economy_State.gold     = initial_gold or 60
    Economy_State.level    = 1
    Economy_State.exp      = 0
    Economy_State.diamond_runtime = 0
    Economy_State.difficulty_gold_mul = difficulty_gold_mul or 1.0   -- Phase6-B
    Economy_State.ready    = true
    print("[economy] init done gold=" .. Economy_State.gold .. " diff_gold_mul=" .. tostring(Economy_State.difficulty_gold_mul))
    Event_Emit("GoldChanged", Economy_State.gold)
end

-- ============ 配置读取辅助（economy.txt 是 key/value 表）============

function Economy_ReadFloat(cfg, key, default_val)
    local row = cfg.GetTableInfo("economy", "key", key)
    return Row_GetFloat(row, "value", default_val)
end

function Economy_ReadInt(cfg, key, default_val)
    local v = Economy_ReadFloat(cfg, key, default_val)
    return math.floor(v)
end

-- economy.txt 的 json 字段是字符串 → 这里仅做最简 key=value 的 string-keyed 表解析
-- 完整 JSON 解析需 C# 端 ConfigManager 已展开，否则手动小解析
function Economy_ReadJson(cfg, key, default_tbl)
    local row = cfg.GetTableInfo("economy", "key", key)
    if row == nil then return default_tbl end
    local raw = Row_GetString(row, "value", nil)
    if raw == nil or raw == "" then return default_tbl end
    -- 简易 json 解析：{"1":10,"2":15,...}
    local result = {}
    for k, v in string.gmatch(raw, '"([^"]+)"%s*:%s*([%-%d%.]+)') do
        result[k] = tonumber(v)
    end
    if next(result) == nil then return default_tbl end
    return result
end

-- ============ 金币 ============

function Economy_GetGold()
    return Economy_State.gold or 0
end

function Economy_AddGold(amount, reason)
    if amount == nil or amount == 0 then return end
    Economy_State.gold = Economy_State.gold + math.floor(amount)
    -- Phase4 反通胀：gold_cap 封顶（>0 才限；不影响失败保留比例的持久化逻辑）
    local cap = Economy_State.gold_cap or 0
    if cap > 0 and Economy_State.gold > cap then Economy_State.gold = cap end
    Event_Emit("GoldChanged", Economy_State.gold)
    -- 调试日志（Phase 1）
    if amount > 0 then
        Event_Emit(Events.COINS_EARNED, amount, reason or "unknown")
    end
end

function Economy_SpendGold(amount, reason)
    amount = math.floor(amount or 0)
    if amount <= 0 then return false end
    if Economy_State.gold < amount then return false end
    Economy_State.gold = Economy_State.gold - amount
    Event_Emit("GoldChanged", Economy_State.gold)
    Event_Emit(Events.COINS_SPENT, amount, reason or "unknown")
    return true
end

-- 刷新背包成本（按波次阶梯）
function Economy_GetRefreshCost(wave_index)
    local key = tostring(wave_index or 1)
    local v = Economy_State.refresh_cost_curve[key]
    if v then return math.floor(v) end
    -- 兜底：超过曲线长度 = 末段
    -- planner-numbers §3：刷新曲线 10/10/10/15/20，超过取末段
    return 20
end

-- ============ 经验 / 局内 levelup ============

function Economy_GetExpRequired(level)
    local key = tostring(level)
    local v = Economy_State.exp_curve[key]
    if v then return math.floor(v) end
    -- 兜底：80 × level^1.5
    return math.floor(80 * (level ^ 1.5))
end

-- 加经验 → 若达到下一级阈值 → 触发 levelup popup（rogue_manager）
function Economy_AddExp(exp_gain)
    exp_gain = math.floor(exp_gain or 0)
    if exp_gain <= 0 then return end
    Economy_State.exp = Economy_State.exp + exp_gain
    Event_Emit("ExpChanged", Economy_State.exp, Economy_State.level)
    local guard = 0
    while true do
        local req = Economy_GetExpRequired(Economy_State.level)
        if Economy_State.exp < req then break end
        Economy_State.exp = Economy_State.exp - req
        Economy_State.level = Economy_State.level + 1
        Event_Emit("LevelUp", Economy_State.level)
        -- 触发 rogue 3 选 1 popup
        if Rogue_TriggerLevelUp ~= nil then
            Rogue_TriggerLevelUp(Economy_State.level)
        end
        guard = guard + 1
        if guard > 10 then
            print("[economy] AddExp guard hit, break level=" .. Economy_State.level)
            break
        end
    end
end

-- ============ 买经验（云顶式商店升级手段·2026-06-27 玩法重构 P1a）============

-- 花 gold 换固定 exp（喂 Economy_AddExp → 升级 → 商店等级↑ → 卡池出率改善）。
-- 已到商店等级上限则不再买（避免无意义消费/越级）。成功 true / 金不够或满级 false。
function Economy_BuyExp()
    local cap = Economy_State.shop_level_cap or 9
    if (Economy_State.level or 1) >= cap then
        if Event_Emit then Event_Emit("BuyExpFailed", "max_level") end
        return false
    end
    local cost = Economy_State.buy_exp_cost or 4
    if (Economy_State.gold or 0) < cost then
        if Event_Emit then Event_Emit("BuyExpFailed", "gold") end
        return false
    end
    Economy_SpendGold(cost, "buy_exp")
    Economy_AddExp(Economy_State.buy_exp_amount or 4)
    return true
end

-- ============ 击杀奖励 ============

-- monster.drop_table_id 决定金币 / 经验掉落（drop.txt）；planner-numbers §3：普通 6-10 / 精英 20-30 / 武将 40-60 / Boss 80-120
-- 简化版：按 monster_type 给定默认值（drop.txt 详查 Agent B 已填）
function Economy_OnEnemyKill(monster_row)
    if monster_row == nil then return end
    -- 修bug(2026-06-14)：monster_type 是 Enum_MONSTER_TYPE → Row_GetString 返「int 字符串形式」("4")，旧 ==\"mtBoss\" 永不命中 → 精英/Boss 经验恒落默认 5（gold 被 kill_gold 覆盖侥幸无感，exp 真坏）。改 tonumber 按 int 比对。
    local mt = tonumber(Row_GetString(monster_row, "monster_type", "0")) or 0
    local gold, exp = 8, 5
    if     mt == 0  then gold, exp = math.random(6, 10),   math.random(3, 6)    -- mtGrunt
    elseif mt == 1  then gold, exp = math.random(6, 10),   math.random(3, 6)    -- mtFast
    elseif mt == 2  then gold, exp = math.random(12, 18),  math.random(8, 12)   -- mtTank
    elseif mt == 3  then gold, exp = math.random(20, 30),  math.random(15, 25)  -- mtElite
    elseif mt == 4  then gold, exp = math.random(80, 120), math.random(80, 150) -- mtBoss
    elseif mt == 11 then gold, exp = math.random(40, 60),  math.random(30, 50)  -- mtMiniBoss
    elseif mt == 12 then gold, exp = math.random(150, 200),math.random(150, 250)-- mtMegaBoss
    elseif mt == 5  then gold, exp = math.random(10, 14),  math.random(6, 10)   -- mtRanged
    elseif mt == 6  then gold, exp = math.random(12, 16),  math.random(8, 12)   -- mtFlying
    end
    -- Phase4：monster.kill_gold（已按类型填值）优先覆盖 gold；exp 仍按类型 random
    local kg = Row_GetInt and Row_GetInt(monster_row, "kill_gold", 0) or 0
    if kg > 0 then gold = kg end
    -- Phase6-B：关卡难度赏金乘子（与怪血爬升同曲线，防后期"怪血翻倍赏金不变"死亡螺旋）
    gold = gold * (Economy_State.difficulty_gold_mul or 1.0)
    -- T195：玩法模式 gold_drop_mul 仅作用于"击杀掉落"，wave_clear bonus / 任务奖励 / buff 金币不受影响
    if Mode_GetGoldDropMul ~= nil then
        gold = math.max(1, math.floor(gold * Mode_GetGoldDropMul() + 0.5))
    else
        gold = math.max(1, math.floor(gold + 0.5))
    end
    Economy_AddGold(gold, "kill_" .. tostring(mt))
    Economy_AddExp(exp)
end

-- ============ 失败保留 ============

-- 失败时调；保留 30% 金币转入 SaveManager（持久化），清零局内
function Economy_OnBattleFailed()
    local keep_gold = math.floor((Economy_State.gold or 0) * Economy_State.fail_keep_ratio)
    Economy_State.gold = 0
    Economy_State.exp = 0
    Economy_State.level = 1
    print(string.format("[economy] battle failed: keep_gold=%d (ratio=%.2f)", keep_gold, Economy_State.fail_keep_ratio))
    Event_Emit("BattleFailedGoldKept", keep_gold)
    return keep_gold
end

-- 胜利结算；额外 ×1.5（victory_extra_gold_ratio）
function Economy_OnBattleVictory()
    local final_gold = math.floor((Economy_State.gold or 0) * Economy_State.victory_extra_ratio)
    Economy_State.gold = 0
    Economy_State.exp = 0
    Economy_State.level = 1
    print(string.format("[economy] battle victory: final_gold=%d (ratio=%.2f)", final_gold, Economy_State.victory_extra_ratio))
    Event_Emit("BattleVictoryGoldEarned", final_gold)
    return final_gold
end

-- 平局结算：以胜利金币口径乘 GameConfig 半奖励比例，不推进关卡。
function Economy_OnBattleDraw()
    local ratio = 0
    if CS ~= nil and CS.HeroDefense ~= nil and CS.HeroDefense.Config ~= nil then
        local row = CS.HeroDefense.Config.ConfigBridge.GetTableInfo("GameConfig", "key", "core_draw_reward_ratio")
        if row ~= nil and Row_GetFloat ~= nil then ratio = Row_GetFloat(row, "value", 0) end
    end
    ratio = math.max(0, math.min(1, ratio or 0))
    local final_gold = math.floor((Economy_State.gold or 0) * Economy_State.victory_extra_ratio * ratio)
    Economy_State.gold = 0
    Economy_State.exp = 0
    Economy_State.level = 1
    print(string.format("[economy] battle draw: final_gold=%d (ratio=%.2f)", final_gold, ratio))
    Event_Emit("BattleDrawGoldEarned", final_gold)
    return final_gold
end

-- ============ 暴击查询（attack_logic.lua 用）============

function Economy_GetCritDefault()
    return Economy_State.crit_default or 0.05
end

function Economy_GetCritDmgMul()
    return Economy_State.crit_dmg_mul or 1.5
end

