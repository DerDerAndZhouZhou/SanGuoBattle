-- Game/lua/module/battle/attack_logic.lua
-- Agent D / Step 6-8 — 攻击 tick + 伤害公式 + 元素克制
--
-- 职责：
--   - Attack_Tick 0.1s 一次（Timer_Every 驱动）
--   - 选目标优先级：R5/B2 敌方基地在射程内 → 任何卡无条件优先打基地；否则
--     amMelee 取相邻 cell 怪 / amRanged + amMix 取射程内最近怪（D3：本期目标=怪∪基地格）
--   - 伤害公式：dmg = base_atk × element_mul × crit_mul × atk_type_mul × (1 - phys_reduce × (1 - armor_pierce))
--     对建筑/基地：dmg = atk × vs_building（无暴击/元素，npc.tab 单列乘子）
--   - R5 器械三形态（块2.1，不追踪）：投石=FlyToPoint 落格 S×S / 连弩=直线第一个目标挡住(D1) / 冲车=通用近战
--   - 元素克制查 element_resist.txt（atk_elem, def_elem）→ multiplier
--   - 攻击触发 Feedback_Hit + Feedback_DamageXxx + Feedback_VFX
--   - 投射物：amRanged 调 Battle_SpawnProjectileTracking/ToCell/LineStop，命中由 Battle_OnProjectileHit 回调（本表实现）
--   - 批1c 三段式：出手帧 t0(Attack_FireT0 锁目标+播动画+排timer) → 命中帧 t_hit(Attack_OnStrike 复验+结算/发弹)；
--     CD 锚定 t0 立即重置；伤害公式拆 Attacker(攻方半快照)/Defender(守方半命中帧现值)；远程单体 t_hit 才 spawn 追踪弹 snap 随弹携带
--
-- 命名约定：CLAUDE.md §6
--   - Attack_* 全局函数
--   - Attack_State 幂等

Attack_State = Attack_State or {
    ready          = false,
    tick_interval  = 0.1,    -- 0.1s
    tick_timer_id  = 0,
    -- 元素克制矩阵缓存（atk_elem ".." def_elem → mul）
    element_cache  = nil,
    -- 全局 buff（rogue 永久 buff 累计）
    all_ally_atk_mul = 1.0,
    all_ally_hp_mul  = 1.0,
    all_hero_atk_mul = 1.0,
    all_hero_hp_mul  = 1.0,
    all_archer_atk_mul = 1.0,
    all_spearman_atk_mul = 1.0,
    all_swordshield_hp_mul = 1.0,
    all_ally_crit_add = 0.0,
    all_ally_range_add = 0.0,
    all_ally_atk_speed_mul = 1.0,
    all_ally_dmg_reduce = 0.0,
    -- 暴击全局开关
    crit_dmg_mul   = 1.5,
}

-- ============ GameConfig 读取（批1c 三段式投射物速度/默认 key 等）============
-- GameConfig 是 key/value 表；缓存避免每次出手都查表。
function Attack_GameConfigFloat(key, default_val)
    Attack_State._gc_cache = Attack_State._gc_cache or {}
    local c = Attack_State._gc_cache[key]
    if c ~= nil then return c end
    local v = default_val
    local Bridge = CS and CS.HeroDefense and CS.HeroDefense.Config and CS.HeroDefense.Config.ConfigBridge
    if Bridge ~= nil and Row_GetFloat ~= nil then
        local row = Bridge.GetTableInfo("GameConfig", "key", key)
        if row ~= nil then v = Row_GetFloat(row, "value", default_val) end
    end
    Attack_State._gc_cache[key] = v
    return v
end

-- 核心对局兵种克制：盾→弓→枪→骑→盾。mode 5 必须恒为 1，避免挑战数值回归。
function Attack_GetTroopCounterMul(attacker_type, defender_type)
    if BattleV2_IsCoreMode == nil or not BattleV2_IsCoreMode() then return 1.0 end
    local tt = _G.TROOP_TYPE or {}
    local beats = {
        [tt.ttShield or 1] = tt.ttBow or 3, [tt.ttBow or 3] = tt.ttSpear or 2,
        [tt.ttSpear or 2] = tt.ttCavalry or 4, [tt.ttCavalry or 4] = tt.ttShield or 1,
    }
    if beats[attacker_type] ~= defender_type then return 1.0 end
    return 1.0 + Attack_GameConfigFloat("v2_troop_counter_bonus", 0)
end

-- ============ 初始化 ============

function Attack_Init()
    Attack_State.element_cache = nil
    Attack_State.ready = true
    if Economy_GetCritDmgMul ~= nil then
        Attack_State.crit_dmg_mul = Economy_GetCritDmgMul()
    end
    -- 监听永久 buff（rogue_manager 选中后发送）
    Event_On("PermanentBuffApplied", Attack_OnPermanentBuff)
    -- 启 tick
    Attack_StartTick()
    print("[attack] init done (tick " .. Attack_State.tick_interval .. "s)")
end

function Attack_StartTick()
    if Attack_State.tick_timer_id ~= 0 then
        Timer_Cancel(Attack_State.tick_timer_id)
    end
    Attack_State.tick_timer_id = Timer_Every(Attack_State.tick_interval, Attack_Tick)
end

function Attack_StopTick()
    if Attack_State.tick_timer_id ~= 0 then
        Timer_Cancel(Attack_State.tick_timer_id)
        Attack_State.tick_timer_id = 0
    end
end

-- ============ 元素克制 ============

function Attack_LoadElementMatrix()
    if Attack_State.element_cache ~= nil then return end
    Attack_State.element_cache = {}
    if CS == nil or CS.HeroDefense == nil or CS.HeroDefense.Config == nil then return end
    local cfg = CS.HeroDefense.Config.ConfigBridge
    local ilist = cfg.GetTableList("element_resist")
    if ilist == nil then return end
    local cnt = 0
    if ilist.Count ~= nil then cnt = ilist.Count end
    for i = 0, cnt - 1 do
        local r = ilist[i]
        local atk_e = tostring(r["attacker_element"] or r.attacker_element or "elNone")
        local def_e = tostring(r["defender_element"] or r.defender_element or "elNone")
        local mul   = tonumber(tostring(r["multiplier"] or r.multiplier or 1.0)) or 1.0
        Attack_State.element_cache[atk_e .. "_" .. def_e] = mul
    end
    -- 兜底：未列 = 1.0
end

-- 单值 atk_elem × def_elem → 倍率（字符串枚举名）
function Attack_GetElementMul(atk_elem, def_elem)
    Attack_LoadElementMatrix()
    if atk_elem == "elNone" or def_elem == "elNone" then return 1.0 end
    local key = atk_elem .. "_" .. def_elem
    return Attack_State.element_cache[key] or 1.0
end

-- int 元素值 → 枚举名（用于查矩阵）
-- ELEMENT 名表与 Enum.txt 保持同步（elNone=0 / elWater=1 / elFire=2 / elWind=3 / elEarth=4 / elThunder=5 / elElectric=6 / elPoison=7 / elPhysical=8）
local _ELEMENT_NAMES = {
    [0] = "elNone",
    [1] = "elWater",
    [2] = "elFire",
    [3] = "elWind",
    [4] = "elEarth",
    [5] = "elThunder",
    [6] = "elElectric",
    [7] = "elPoison",
    [8] = "elPhysical",
}

-- 把任意 element 表示（int / "elFire" / "2" tostring 形式）→ 规范枚举名
function Attack_ElementIntToName(e)
    if e == nil then return "elNone" end
    if type(e) == "number" then return _ELEMENT_NAMES[e] or "elNone" end
    -- 字符串：可能是 "elFire" 或 "2"（Enemy_RowGetString tostring 后的 int）
    local n = tonumber(e)
    if n ~= nil then return _ELEMENT_NAMES[n] or "elNone" end
    return tostring(e)
end

-- attacker.element 是 int[] list，遍历乘积；空 list / 全 elNone → 1.0
function Attack_GetElementMulList(atk_elem_list, def_elem)
    if atk_elem_list == nil or type(atk_elem_list) ~= "table" or #atk_elem_list == 0 then return 1.0 end
    local def_name = Attack_ElementIntToName(def_elem)
    if def_name == "elNone" then return 1.0 end
    local p = 1.0
    for _, e in ipairs(atk_elem_list) do
        local name = Attack_ElementIntToName(e)
        if name ~= "elNone" then
            p = p * Attack_GetElementMul(name, def_name)
        end
    end
    return p
end

-- attacker 是否含某 element（element_weak / element_immune 比较用）
-- target_field 可能是 int（来自 Enum_ELEMENT 列）或 string（"elFire" / "4"）
function Attack_ElementListContains(atk_elem_list, target_field)
    if atk_elem_list == nil or type(atk_elem_list) ~= "table" then return false end
    if target_field == nil then return false end
    local target_name = Attack_ElementIntToName(target_field)
    if target_name == "elNone" then return false end
    for _, e in ipairs(atk_elem_list) do
        if Attack_ElementIntToName(e) == target_name then return true end
    end
    return false
end

-- ============ 攻击形状伤害系数（v5 value-system-design §4.3）============
-- GameConfig.dmg_shape_mul：{"asPoint":1.0,"asLine":0.7,"asArea":0.5,"asAround":0.5}
-- 单目标到手系数：asPoint 全伤砸 1 个 / asArea+asAround 摊给多目标 / asLine 通道半折。
-- 实际总伤 = base_atk × shape_mul × 命中数（命中数由 Attack_PickAffectedEnemies 决定）。
function Attack_GetShapeMul(atk_shape)
    if Attack_State._shape_mul == nil then
        local default_tbl = { asPoint=1.0, asLine=0.7, asArea=0.5, asAround=0.5 }
        local Bridge = CS and CS.HeroDefense and CS.HeroDefense.Config and CS.HeroDefense.Config.ConfigBridge
        if Bridge ~= nil then
            local row = Bridge.GetTableInfo("GameConfig", "key", "dmg_shape_mul")
            if row ~= nil and Row_GetString ~= nil then
                local raw = Row_GetString(row, "value", "")
                local parsed = {}
                for k, v in string.gmatch(raw, '"([%w_]+)":([%d%.]+)') do
                    parsed[k] = tonumber(v) or 1.0
                end
                if next(parsed) ~= nil then default_tbl = parsed end
            end
        end
        Attack_State._shape_mul = default_tbl
    end
    return Attack_State._shape_mul[atk_shape or "asPoint"] or 1.0
end

-- ============ 伤害公式 ============

-- ---- 批1c 拆两半：攻方半快照（t_hit 调，与目标当前值无关的部分一次性 roll）+ 守方半（命中帧 target 现值）----
--
-- 攻方半 Attack_CalcDamage_Attacker(u, target)：base_atk × shape × crit roll × 羁绊增伤
--   → 返回 snap = { dmg, is_crit, atk_elem_list, atk_type, armor_pierce }（攻方一次性快照随弹携带）。
--   注：暴击在攻方半 roll 定（远程弹飞行途中不再变）；元素 list / atk_type / armor_pierce 也随快照，
--       守方半才用它们对 target 当前 element/reduce 算最终。
-- 守方半 Attack_ApplyDamage_Defender(target, snap)：元素免疫/克制/weak + phys/magic reduce
--   按命中帧 target 现值算 → 扣血。
--
-- 原 Attack_CalcDamage 保留为薄包装（Attacker→Defender），避免别处调用回归。

function Attack_CalcDamage_Attacker(attacker, target_for_facing)
    if attacker == nil then return { dmg = 0, is_crit = false } end
    local base_atk = attacker.atk or 0
    -- attacker.element 是 int[] list（npc.element 字段 v3 int[] 升级）
    local atk_elem_list = attacker.element
    if type(atk_elem_list) ~= "table" then
        atk_elem_list = (atk_elem_list ~= nil and atk_elem_list ~= "elNone") and { atk_elem_list } or {}
    end
    -- 暴击（攻方一次性 roll）
    local crit_rate = (attacker.crit_rate or 0) + (Attack_State.all_ally_crit_add or 0)
    local is_crit   = math.random() < crit_rate
    local crit_mul  = is_crit and (Attack_State.crit_dmg_mul or 1.5) or 1.0
    -- v5 §4.3：攻方侧 = base_atk × shape_mul × crit_mul（元素/减伤留守方半）
    local shape_mul = Attack_GetShapeMul(attacker.atk_shape)
    local dmg = base_atk * shape_mul * crit_mul
    -- Task 2.8 羁绊 atk_pct（桃园结义=+10% 等）
    if Bond_GetBuffs ~= nil then
        local b = Bond_GetBuffs()
        if b and b.atk_pct and b.atk_pct > 0 then dmg = dmg * (1 + b.atk_pct) end
    end
    -- Phase4 计数羁绊 atk_pct（与 bond 加法叠加）
    if Synergy_GetBuffs ~= nil then
        local s = Synergy_GetBuffs()
        if s and s.atk_pct and s.atk_pct > 0 then dmg = dmg * (1 + s.atk_pct) end
    end
    return {
        dmg          = dmg,            -- 攻方侧未取整原始值（守方半再乘元素/减伤后取整）
        is_crit      = is_crit,
        atk_elem_list= atk_elem_list,
        atk_type     = attacker.atk_type or "atPhysical",
        armor_pierce = attacker.armor_pierce or 0,
        troop_type   = attacker.troop_type or 0,
    }
end

-- 守方半（规格命名入口）：按命中帧 target 现值算元素/免疫/减伤 → 扣血 + 被击反馈。
-- attacker 上下文可选（传 nil → 跳过攻方绿字/统计）；实现委托 Attack_ApplyDamageWithSnap。
function Attack_ApplyDamage_Defender(target_enemy, snap, attacker)
    Attack_ApplyDamageWithSnap(attacker, target_enemy, snap)
end

-- 守方计算（纯函数，不扣血）：snap（攻方半）× target 现值元素/减伤 → (final_dmg, is_crit)
function Attack_ResolveDefense(target_enemy, snap)
    local atk_elem_list = snap.atk_elem_list or {}
    -- 元素 immune（任一 attacker 元素命中 immune → 整次免疫）
    if target_enemy.element_immune ~= nil
       and Attack_ElementListContains(atk_elem_list, target_enemy.element_immune) then
        return 0, snap.is_crit
    end
    -- 物理免疫（mtFlying 等 element_immune="elPhysical"）
    if snap.atk_type == "atPhysical"
       and Attack_ElementIntToName(target_enemy.element_immune) == "elPhysical" then
        return 0, snap.is_crit
    end
    -- 元素克制（list 取乘积）
    local elem_mul = Attack_GetElementMulList(atk_elem_list, target_enemy.element or "elNone")
    -- 元素 weak（任一 attacker 元素命中 weak → 双倍）
    if target_enemy.element_weak ~= nil
       and Attack_ElementListContains(atk_elem_list, target_enemy.element_weak) then
        elem_mul = elem_mul * 2.0
    end
    -- 物理 / 法术减伤
    local reduce = 0
    local pierce = snap.armor_pierce or 0
    if snap.atk_type == "atPhysical" then
        reduce = (target_enemy.phys_reduce or 0) * (1 - pierce)
    elseif snap.atk_type == "atMagic" then
        reduce = (target_enemy.magic_reduce or 0) * (1 - pierce)
    elseif snap.atk_type == "atMix" then
        local p = (target_enemy.phys_reduce or 0)
        local m = (target_enemy.magic_reduce or 0)
        reduce = ((p + m) * 0.5) * (1 - pierce)
    end
    local troop_mul = Attack_GetTroopCounterMul(snap.troop_type or 0, target_enemy.troop_type or 0)
    local dmg = (snap.dmg or 0) * elem_mul * troop_mul * (1 - reduce)
    if troop_mul > 1 then dmg = dmg + 0.0001 end -- 避免 100×1.15 的浮点表示被 floor 成 114
    return math.max(1, math.floor(dmg)), snap.is_crit
end

-- 薄包装：保留旧签名（先 Attacker 再 Defender），返回 (dmg, is_crit)。别处调用不回归。
function Attack_CalcDamage(attacker, target_enemy)
    if attacker == nil or target_enemy == nil then return 0, false end
    local snap = Attack_CalcDamage_Attacker(attacker, target_enemy)
    return Attack_ResolveDefense(target_enemy, snap)
end

-- ============ R5 (2026-06-11)：敌方基地目标（B2 无条件 base-first · D3 本期目标=怪∪基地格）============

-- 敌方基地当前可被攻击？（v6：右基地仅 PVP 模式(mode 4)显示；隐藏 / 已破 = 不可打）
function Attack_EnemyBaseTargetable()
    if Battle_ShowRightBase ~= true then return false end
    return GridState_IsBaseAlive ~= nil and GridState_IsBaseAlive("enemy") == true
end

-- 单位 → 敌方基地（整列墙）的水平格距（基地在网格右外一列）
function Attack_BaseDistance(u)
    local base_col = (GridState_State ~= nil and GridState_State.enemy_base_col) or 0
    if base_col <= 0 then return 9999 end
    return base_col - (u.col or 1)
end

-- B2：基地格在攻击距离内？（melee 相邻 / ranged atk_range，与 PickPoint 同口径）
function Attack_BaseInRange(u)
    local d = Attack_BaseDistance(u)
    if u.atk_mode == "amMelee" then return d <= 1.6 end
    local range = (u.atk_range or 0) + (Attack_State.all_ally_range_add or 0)
    return d <= range + 0.5
end

-- 对建筑/基地伤害（vs_building 单列乘子，块2.1：投石+加成/连弩−降低/冲车与角色同；
-- 结构是死物 → 无暴击/元素/减伤；数值占位 R7 调）
function Attack_CalcBuildingDamage(u)
    return math.max(1, math.floor((u.atk or 0) * (u.vs_building or 1.0)))
end

-- 基地伤害结算单入口（attacker 可为 nil = 弹已出膛但攻击者中途死亡，伤害照算）
function Attack_ApplyBaseDamage(attacker, dmg)
    if dmg == nil or dmg <= 0 then return end
    if not Attack_EnemyBaseTargetable() then return end   -- 飞行途中基地已破 → 不再结算
    if GridState_DamageBase ~= nil then GridState_DamageBase("enemy", dmg) end
    if attacker ~= nil and DamageStats_OnDamage ~= nil then
        -- v2 批2 metric: 普攻打基地 → is_skill=false
        DamageStats_OnDamage(attacker.handle, attacker.npc_id, attacker.lv, dmg, false)
    end
    if attacker ~= nil and Feedback_DamageDealt ~= nil and Battle_CellToWorldX ~= nil and attacker.row ~= nil then
        Feedback_DamageDealt(Battle_CellToWorldX(attacker.row, attacker.col),
                             Battle_CellToWorldY(attacker.row, attacker.col), dmg)
    end
end

-- ============ 选目标 ============

-- attacker: unit
-- 返回 enemy table 或 nil（保留：旧调用 / asPoint N=1 等价）
function Attack_PickTarget(attacker)
    local list = Attack_PickAffectedEnemies(attacker)
    return list[1]
end

function Attack_CellDistance(r1, c1, r2, c2)
    local dr = r1 - r2
    local dc = c1 - c2
    return math.sqrt(dr * dr + dc * dc)
end

-- ============ T192 (2026-05-21): 4 shape 选目标 ============
-- 按 attacker.atk_shape / atk_shape_param 选所有命中怪，返回 enemy[] 列表（可空）。
-- 距离单位 = 网格（1 cell = 1）。Chebyshev 半边长比较防 round 误差用 0.5 buffer。

-- enemies 可选（R5 热点：Attack_Tick 每 tick 取一次快照传入；不传则自取，兼容旧调用）
function Attack_PickAffectedEnemies(attacker, enemies)
    if attacker == nil then return {} end
    if enemies == nil then
        if Enemy_GetAllAlive == nil then return {} end
        enemies = Enemy_GetAllAlive()
    end
    if #enemies == 0 then return {} end

    local shape = attacker.atk_shape or "asPoint"
    local param = attacker.atk_shape_param or 1

    if shape == "asArea"   then return Attack_PickAreaTargets(attacker, enemies, param)   end
    if shape == "asLine"   then return Attack_PickLineTargets(attacker, enemies, param)   end
    if shape == "asAround" then return Attack_PickAroundTargets(attacker, enemies, param) end
    -- 默认 asPoint
    return Attack_PickPointTargets(attacker, enemies, param)
end

-- asPoint(N): 攻击距离内最近 N 个目标
-- R5 热点优化：平方距离免 sqrt + 行差剪枝；n==1（普攻绝大多数）min 扫描免建表免排序
function Attack_PickPointTargets(attacker, enemies, n)
    n = (n and n > 0) and n or 1
    local range = (attacker.atk_range or 0) + (Attack_State.all_ally_range_add or 0)
    local melee = (attacker.atk_mode == "amMelee")
    -- amMelee 视为相邻 cell（Chebyshev 1.5），amRanged/amMix 用 atk_range
    local max_d = melee and 1.6 or (range + 0.5)
    local max_d2 = max_d * max_d
    local ar = attacker.row or 4
    local ac = attacker.col or 1
    if n == 1 then
        local best, best_d2 = nil, math.huge
        for _, e in ipairs(enemies) do
            local dr = (e.row or 4) - ar
            if dr <= max_d and dr >= -max_d then   -- 行差剪枝（最廉价的先筛）
                local dc = (e.col or 10) - ac
                local d2 = dr * dr + dc * dc
                if d2 <= max_d2 and d2 < best_d2 then best, best_d2 = e, d2 end
            end
        end
        if best == nil then return {} end
        return { best }
    end
    local cand = {}
    for _, e in ipairs(enemies) do
        local dr = (e.row or 4) - ar
        local dc = (e.col or 10) - ac
        local d2 = dr * dr + dc * dc
        if d2 <= max_d2 then
            cand[#cand + 1] = { e = e, d = d2 }
        end
    end
    table.sort(cand, function(a, b) return a.d < b.d end)
    local result = {}
    for i = 1, math.min(n, #cand) do result[i] = cand[i].e end
    return result
end

-- asArea(S): 距离内最近 1 个目标为中心，S×S 正方形范围内所有怪
function Attack_PickAreaTargets(attacker, enemies, s)
    s = (s and s > 0) and s or 1
    local picked = Attack_PickPointTargets(attacker, enemies, 1)
    if #picked == 0 then return {} end
    local primary = picked[1]
    local cr = primary.row or 4
    local cc = primary.col or 10
    local half = (s - 1) * 0.5
    local result = {}
    for _, e in ipairs(enemies) do
        local er = e.row or 4
        local ec = e.col or 10
        if math.abs(er - cr) <= half + 0.5 and math.abs(ec - cc) <= half + 0.5 then
            result[#result + 1] = e
        end
    end
    return result
end

-- asLine(W): 通道 — 自身→atk_range 远点矩形，宽度 W
-- 怪通常从右(高 col)往左(低 col)走 → 通道方向是 attacker 朝 +col 推进
-- 矩形：col 范围 [attacker.col, attacker.col + atk_range]，row 范围 ±half(W) 围绕 attacker.row
function Attack_PickLineTargets(attacker, enemies, w)
    w = (w and w > 0) and w or 1
    local range = (attacker.atk_range or 0) + (Attack_State.all_ally_range_add or 0)
    if range <= 0 then range = 1 end   -- 兜底防 amMelee 通道形状用 range=0 导致空集
    local ar = attacker.row or 4
    local ac = attacker.col or 1
    local half_w = (w - 1) * 0.5
    local result = {}
    for _, e in ipairs(enemies) do
        local er = e.row or 4
        local ec = e.col or 10
        local dr = math.abs(er - ar)
        local dc = ec - ac
        if dr <= half_w + 0.5 and dc >= -0.5 and dc <= range + 0.5 then
            result[#result + 1] = e
        end
    end
    return result
end

-- asAround(S): 自身为中心 S×S 正方形内所有怪（atk_range 字段无意义）
function Attack_PickAroundTargets(attacker, enemies, s)
    s = (s and s > 0) and s or 1
    local ar = attacker.row or 4
    local ac = attacker.col or 1
    local half = (s - 1) * 0.5
    local result = {}
    for _, e in ipairs(enemies) do
        local er = e.row or 4
        local ec = e.col or 10
        if math.abs(er - ar) <= half + 0.5 and math.abs(ec - ac) <= half + 0.5 then
            result[#result + 1] = e
        end
    end
    return result
end

-- ============ 主 tick ============

-- 移动中单位只有在真实当前格与怪发生碰撞/贴近时才停下参战，避免沿路远程单位因射程大而隔空刹车。
function Attack_ShouldStopMovingForCollision(u, enemies)
    if u == nil or not u.moving then return true end
    if Unit_GetCurrentCell == nil or Unit_StopWalk == nil then return false end
    local cr, cc = Unit_GetCurrentCell(u.handle)
    if cr == nil or cc == nil then return false end
    local collision_d2 = 1.6 * 1.6
    enemies = enemies or {}
    for _, e in ipairs(enemies) do
        if e ~= nil and (e.hp == nil or e.hp > 0) then
            local er, ec = e.row or 0, e.col or 0
            if Enemy_CurrentCell ~= nil then er, ec = Enemy_CurrentCell(e) end
            local dr = er - cr
            local dc = ec - cc
            if (dr * dr + dc * dc) <= collision_d2 then
                if Unit_StopWalk(u.handle) then
                    u.cur_row, u.cur_col = nil, nil
                    return true
                end
                return false
            end
        end
    end
    return false
end

function Attack_Tick()
    if not Attack_State.ready then return end
    if Battle_State == nil or Battle_State.phase ~= "WaveActive" then return end

    if Unit_GetAllOnField == nil then return end
    local units = Unit_GetAllOnField()
    if #units == 0 then return end

    -- R5 热点：敌人快照每 tick 取一次（旧版每单位各取一次 Enemy_GetAllAlive → O(units×enemies) 表构建）
    local enemies = (Enemy_GetAllAlive ~= nil) and Enemy_GetAllAlive() or {}
    local base_targetable = Attack_EnemyBaseTargetable()
    if #enemies == 0 and not base_targetable then return end

    for _, u in ipairs(units) do
        -- 2026-07-06：行走中与怪物碰撞/贴近时先停在当前视觉格，再进入普攻；自由行走仍不隔空出手。
        -- 批2 (2026-06-14) 施法态门控：前摇中（u.cast_state ~= nil）不普攻（释技与普攻互斥）。
        local can_attack = (not u.moving) or Attack_ShouldStopMovingForCollision(u, enemies)
        local order_allows = Order_CanAutoAttack == nil or Order_CanAutoAttack(u)
        if u.state ~= "die" and can_attack and order_allows and u.cast_state == nil and (u.atk_speed or 0) > 0 then
            -- 冷却递减（CD 锚定出手节拍，每 tick 该减就减，避免高攻速丢拍）
            if u.atk_cd > 0 then
                u.atk_cd = u.atk_cd - Attack_State.tick_interval
            -- 批1c 军规5：上一拍出手尚未命中（pending_strike 未结算）→ 本拍不重复出手；CD 仍继续递减。
            elseif u.pending_strike == nil then
                -- 批1c 三段式 — 出手帧 t0：锁定目标 + 播动画 + 排命中 timer；伤害/出弹延到 t_hit。
                local fired = Attack_FireT0(u, enemies, base_targetable)
                if fired then
                    -- 攻速：atk_cd = 1 / atk_speed × atk_interval（atk_speed=1.0 → 1s 一次）
                    local atk_speed = (u.atk_speed or 1.0) * (Attack_State.all_ally_atk_speed_mul or 1.0)
                    -- F5 (2026-06-01)：叠加单位级攻速 buff（etBuffAtkSpd/etDebuffAtkSpd，读时聚合）
                    if Buff_GetAtkSpdMul ~= nil and u.handle ~= nil then
                        atk_speed = atk_speed * Buff_GetAtkSpdMul(u.handle)
                    end
                    -- Phase6-C 羁绊攻速（弓阵齐射 eAtkSpdPct，计数羁绊全队加成，读时聚合）
                    if Synergy_GetBuffs ~= nil then
                        local s = Synergy_GetBuffs()
                        if s and s.atk_spd_pct and s.atk_spd_pct > 0 then atk_speed = atk_speed * (1 + s.atk_spd_pct) end
                    end
                    -- CD 在 t0 立即重置（锚定出手节拍，不等命中）
                    u.atk_cd = 1.0 / math.max(0.1, atk_speed)
                end
            end
        end
    end
end

-- ============ 批1c 三段式出手 ============
-- t0：选目标 + 切动画/朝向，记下"命中信息"快照(锁定的目标/格)，排 t_hit timer 调 Attack_OnStrike。
-- 不在 t0 结算伤害、不在 t0 spawn 投射物（远程单体延到 t_hit）。
-- 返回是否实际出手（决定进 CD）。
function Attack_FireT0(u, enemies, base_targetable)
    -- 命中延迟 = attack 动画实播秒数 × atk_hit_pct；GetAnimLen 返 0/缺桥 → 兜底 0.15s。
    local t_hit
    if Battle_GetAnimLen ~= nil then
        local anim_len = Battle_GetAnimLen(u.handle, "attack", Attack_AtkSpdBuffMul(u)) or 0
        t_hit = anim_len * (u.atk_hit_pct or 0.5)
    end
    if t_hit == nil or t_hit <= 0 then t_hit = 0.15 end

    local strike_info
    -- R5/B2 全局规则：敌方基地格在攻击距离内 → 任何卡无条件优先打基地
    if base_targetable and Attack_BaseInRange(u) then
        strike_info = Attack_PlanBaseStrike(u, enemies)
    else
        strike_info = Attack_PlanEnemyStrike(u, enemies)
    end
    if strike_info == nil then return false end

    -- t0：切动画 + 朝向（视觉先行）
    Attack_PlayAttackVisual(u, strike_info.face_row, strike_info.face_col)
    if strike_info.emit_attacked and u.handle ~= nil then
        Event_Emit(Events.TOWER_ATTACKED, u.handle, strike_info.target_handle or 0)
    end

    -- 排命中帧 timer（t_hit 后复验 + 结算 / 发射）
    if Timer_After == nil then
        -- 兜底：无 timer → 立即结算（退化为单段）
        Attack_OnStrike(u, strike_info)
        return true
    end
    u.pending_strike = Timer_After(t_hit, function() Attack_OnStrike(u, strike_info) end)
    return true
end

-- t0 规划普攻命中信息（不结算、不 spawn）：按形态决定 kind + 锁定目标快照。
-- 返回 strike_info table 或 nil（无目标 = 不出手）。
function Attack_PlanEnemyStrike(u, enemies)
    -- 器械形态分发（块2.1：攻击不追踪目标；冲车 amMelee 走通用近战）
    if u.is_equipment then
        if u.atk_mode == "amRanged" and u.atk_shape == "asArea" then
            -- 投石：射程内最近怪所在格为落点（FlyToPoint，t_hit 才发射）
            local picked = Attack_PickPointTargets(u, enemies, 1)
            if #picked == 0 then return nil end
            local p = picked[1]
            return { kind = "catapult", row = p.row or 4, col = p.col or 10,
                     face_row = p.row, face_col = p.col }
        end
        if u.atk_mode == "amRanged" and u.atk_shape == "asLine" then
            -- 连弩：沿 +X 直线（t_hit 才发射）
            local corridor = Attack_PickLineTargets(u, enemies, u.atk_shape_param or 1)
            if #corridor == 0 then return nil end
            return { kind = "crossbow", base_in_range = false,
                     face_row = u.row, face_col = (u.col or 1) + 1 }
        end
    end

    -- 通用：按 atk_shape 选所有命中目标列表
    local targets = Attack_PickAffectedEnemies(u, enemies)
    if #targets == 0 then return nil end
    local primary = targets[1]
    -- 单目标 + amRanged → t_hit 才 spawn 追踪弹；其余 t_hit 直接结算
    local kind = (#targets == 1 and u.atk_mode == "amRanged") and "ranged_single" or "direct"
    -- 锁定目标 handle 列表（t_hit 复验存活；direct 多目标全部锁定）
    local handles = {}
    for i, t in ipairs(targets) do handles[i] = t.handle end
    return {
        kind = kind,
        target_handle = primary.handle,
        target_handles = handles,
        face_row = primary.row, face_col = primary.col,
        emit_attacked = true,
    }
end

-- t0 规划打基地命中信息（B2）。
function Attack_PlanBaseStrike(u, enemies)
    local base_col = (GridState_State ~= nil and GridState_State.enemy_base_col) or 0
    if base_col <= 0 then return nil end
    -- 连弩：弩矢飞向基地，途中第一个怪先挡（D1 阻挡体语义）
    if u.is_equipment and u.atk_mode == "amRanged" and u.atk_shape == "asLine" then
        return { kind = "crossbow", base_in_range = true,
                 face_row = u.row, face_col = base_col }
    end
    -- 远程（投石 / 远程武将 / amMix）：飞固定格到基地墙
    if u.atk_mode == "amRanged" or u.atk_mode == "amMix" then
        return { kind = "base_ranged", row = u.row, col = base_col,
                 face_row = u.row, face_col = base_col }
    end
    -- 近战（冲车 / 近战武将）：t_hit 立即结算基地
    return { kind = "base_melee", row = u.row, col = base_col,
             face_row = u.row, face_col = base_col }
end

-- ============ 批1c 命中帧结算 Attack_OnStrike ============
-- t_hit 触发：复验（施法者/目标存活、目标仍在射程）→ 挥空丢弃 / 通过结算或发射投射物。
-- CD 已在 t0 扣过，挥空不退还、不转移目标。末尾必清 u.pending_strike。
function Attack_OnStrike(u, info)
    -- 必清 pending（无论结算成败），避免卡死后续出手
    u.pending_strike = nil
    if u == nil or info == nil then return end
    -- 复验①：施法者存活
    if u.state == "die" or (u.hp ~= nil and u.hp <= 0) then return end

    local kind = info.kind

    -- ---- 打基地（基地存活在 Attack_ApplyBaseDamage / FireToCell 内部已复验）----
    if kind == "base_melee" then
        if not Attack_EnemyBaseTargetable() then return end
        Attack_ApplyBaseDamage(u, Attack_CalcBuildingDamage(u))
        Attack_OnHostHitHook(u)
        return
    end
    if kind == "base_ranged" then
        if not Attack_EnemyBaseTargetable() then return end
        -- 远程武将/混合打基地：默认弹速 + 武将 proj_key（缺省 arrow）
        Attack_FireToCell(u, info.row, info.col, Attack_CalcBuildingDamage(u))
        Attack_OnHostHitHook(u)
        return
    end
    if kind == "crossbow" then
        -- 连弩 t_hit 发射（直线第一个目标挡住，命中由 Battle_OnProjectileHit 结算）
        Attack_FireCrossbow(u, Enemy_GetAllAlive and Enemy_GetAllAlive() or {}, info.base_in_range)
        Attack_OnHostHitHook(u)
        return
    end
    if kind == "catapult" then
        -- 投石 t_hit 发射到锁定落格（FlyToPoint，落地重取怪 = 真不追踪）；投石专属慢弹速
        Attack_FireToCell(u, info.row, info.col, nil, u.proj_key or "", Attack_GameConfigFloat("proj_speed_stone", 5))
        Attack_OnHostHitHook(u)
        return
    end

    -- ---- 远程单体：t_hit 才 spawn 追踪弹，snap 随弹携带 ----
    if kind == "ranged_single" then
        local target = (Enemy_GetByHandle ~= nil) and Enemy_GetByHandle(info.target_handle) or nil
        -- 复验②③：目标存活 + 仍在射程(+0.5 容差)；不过 = 挥空丢弃
        if target == nil or (target.hp ~= nil and target.hp <= 0) then return end
        if not Attack_TargetInRange(u, target) then return end
        local snap = Attack_CalcDamage_Attacker(u, target)
        local speed = Attack_GameConfigFloat("proj_speed_default", 8)
        local proj_key = u.proj_key or ""
        local proj_h = nil
        if Battle_SpawnProjectileTracking ~= nil then
            proj_h = Battle_SpawnProjectileTracking(u.handle, target.handle, proj_key, speed)
        end
        if proj_h ~= nil and proj_h ~= 0 then
            Attack_State_StashDamage = Attack_State_StashDamage or {}
            Attack_State_StashDamage[proj_h] = {
                attacker_handle = u.handle,
                target_handle   = target.handle,
                snap            = snap,   -- 攻方半快照随弹携带，命中由 Battle_OnProjectileHit 取守方半
            }
        else
            -- spawn 失败兜底：同帧用 snap 结算（无飞行视觉），不丢这次伤害
            Attack_ApplyDamageWithSnap(u, target, snap)
        end
        Attack_OnHostHitHook(u)
        return
    end

    -- ---- 直接命中（近战 / 混合 / 多目标 AOE）：t_hit 同帧结算 ----
    -- direct：对锁定的每个 handle 逐个复验存活 + 结算（不再要求全员在射程，AOE 已在 t0 框定范围）。
    -- 走全路径 Attack_ApplyDamage（含攻方绿字 + 伤害统计；snap 在此帧 roll = 命中帧现值，无回归）。
    local hit_any = false
    local handles = info.target_handles or { info.target_handle }
    for _, h in ipairs(handles) do
        local t = (Enemy_GetByHandle ~= nil) and Enemy_GetByHandle(h) or nil
        if t ~= nil and (t.hp == nil or t.hp > 0) then
            Attack_ApplyDamage(u, t)
            hit_any = true
        end
    end
    if hit_any then Attack_OnHostHitHook(u) end
end

-- 减CD hook（命中后调，guard 包裹——SkillActive_OnHostHit 批1d 实装，现在不报错）
-- 批3 3c (A.2)：任何成功命中后顺带分发 on_attack 追击战法（base_melee/base_ranged/crossbow/catapult/
--   ranged_single/direct 全部命中分支末尾都调本 hook = 命中即触发，符合「追击=命中后」语义）。
function Attack_OnHostHitHook(u)
    if u == nil or u.handle == nil then return end
    if SkillActive_OnHostHit ~= nil then
        SkillActive_OnHostHit(u.handle)
    end
    if Skill_OnAttackHit ~= nil then
        Skill_OnAttackHit(u.handle)
    end
end

-- 目标是否仍在 u 射程内（命中帧复验，+0.5 容差，与 PickPoint 同口径）
function Attack_TargetInRange(u, target)
    if u == nil or target == nil then return false end
    local melee = (u.atk_mode == "amMelee")
    local range = (u.atk_range or 0) + (Attack_State.all_ally_range_add or 0)
    local max_d = melee and 1.6 or (range + 0.5)
    local dr = (target.row or 4) - (u.row or 4)
    local dc = (target.col or 10) - (u.col or 1)
    return (dr * dr + dc * dc) <= (max_d * max_d)
end

-- 批1c：取消挂起的出手（die / 拖起 / reset 调）
function Attack_CancelPending(u)
    if u == nil then return end
    if u.pending_strike then
        if Timer_Cancel ~= nil then Timer_Cancel(u.pending_strike) end
        u.pending_strike = nil
    end
end

-- 批1c：旧 Attack_DoAttackPicked（t0 即时结算/spawn）已被三段式 Attack_FireT0 + Attack_PlanEnemyStrike 取代。

-- ============ R5 (2026-06-11)：器械三形态 + 打基地（块2.1 / B2 / D1）============

-- 攻击视觉（动画 + 朝向）抽取：单位目标与格目标共用
function Attack_PlayAttackVisual(u, t_row, t_col)
    u.state = "attack"
    -- 按目标相对行选挥击角度：目标在上方→attack_up / 下方→attack_down / 同行→attack 平挥
    local atk_anim = "attack"
    if u.row ~= nil and t_row ~= nil then
        local dr = t_row - u.row
        if dr <= -1 then atk_anim = "attack_up"
        elseif dr >= 1 then atk_anim = "attack_down" end
    end
    -- 攻击时朝向目标：目标 col ≥ 自身 col → 朝右；否则朝左（左右靠 flipX 镜像）
    if Battle_SetUnitFacing ~= nil and u.col ~= nil then
        Battle_SetUnitFacing(u.handle, (t_col or 10) >= u.col)
    end
    if Battle_PlayAnim ~= nil then
        Battle_PlayAnim(u.handle, atk_anim, Attack_AtkSpdBuffMul(u))
    end
end

-- 通用"飞固定格"出手（投石 vs 怪/基地、远程武将打基地 共用）。
-- base_dmg ~= nil → 落地对敌方基地结算；asArea → 落点 S×S 内的怪落地时结算（开火后不追踪）。
-- 批1c：t0 已播动画 → 此处（t_hit 调）不再重播；接通 proj_key/speed 传参（缺省走 GameConfig）。
function Attack_FireToCell(u, row, col, base_dmg, proj_key, speed)
    proj_key = proj_key or u.proj_key or ""
    speed = speed or Attack_GameConfigFloat("proj_speed_default", 8)
    if Battle_SpawnProjectileToCell == nil then
        -- 桥接缺失兜底：立即结算（无飞行视觉）
        Attack_ApplyBaseDamage(u, base_dmg)
        return true
    end
    local proj_h = Battle_SpawnProjectileToCell(u.handle, row, col, proj_key, speed)
    if proj_h == nil or proj_h == 0 then return false end
    Attack_State_StashDamage = Attack_State_StashDamage or {}
    Attack_State_StashDamage[proj_h] = {
        kind = "cell",
        attacker_handle = u.handle,
        row = row, col = col,
        aoe = (u.atk_shape == "asArea") and (u.atk_shape_param or 1) or 0,
        base_dmg = base_dmg,
    }
    return true
end

-- 批1c：旧 Attack_FireCatapult（t0 选格 + 即时 spawn）已被 Attack_PlanEnemyStrike(kind=catapult) + OnStrike 取代。

-- 连弩车：沿 +X 直线，第一个目标挡住即停（D1：怪/基地都算阻挡体，命中即回收）。
-- base_in_range=true（B2 基地优先分支进入）→ 弩矢飞到基地列，途中怪先挡先吃；直达则结算基地。
function Attack_FireCrossbow(u, enemies, base_in_range)
    local corridor = Attack_PickLineTargets(u, enemies, u.atk_shape_param or 1)
    if #corridor == 0 and not base_in_range then return false end
    if Battle_SpawnProjectileLineStop == nil or Battle_CellToWorldX == nil then
        -- 桥接缺失兜底：立即结算通道内 col 最近的一个（t0 已播动画，不重播）
        if #corridor > 0 then
            local first = corridor[1]
            for _, e in ipairs(corridor) do
                if (e.col or 99) < (first.col or 99) then first = e end
            end
            Attack_ApplyDamage(u, first)
            return true
        end
        return false
    end
    local range = (u.atk_range or 0) + (Attack_State.all_ally_range_add or 0)
    if range <= 0 then range = 1 end
    local end_col = (u.col or 1) + range
    local base_dmg = nil
    if base_in_range then
        end_col = (GridState_State ~= nil and GridState_State.enemy_base_col) or end_col
        base_dmg = Attack_CalcBuildingDamage(u)
    end
    -- cell 距离 → world 距离（C# Line 模式用 world 单位）
    local x0 = Battle_CellToWorldX(u.row, u.col)
    local y0 = Battle_CellToWorldY(u.row, u.col)
    local dist = math.abs(Battle_CellToWorldX(u.row, end_col) - x0)
    local width = math.abs(Battle_CellToWorldY(u.row + 1, u.col) - y0) * (u.atk_shape_param or 1)
    -- 批1c：t0 已播动画，t_hit 这里不重播；连弩专属快弹速 + 弩矢 proj_key（缺省 arrow）
    local bolt_speed = Attack_GameConfigFloat("proj_speed_bolt", 12)
    local proj_h = Battle_SpawnProjectileLineStop(u.handle, 1, 0, dist, width, u.proj_key or "", bolt_speed)
    if proj_h == nil or proj_h == 0 then return false end
    Attack_State_StashDamage = Attack_State_StashDamage or {}
    Attack_State_StashDamage[proj_h] = {
        kind = "line",
        attacker_handle = u.handle,
        base_dmg = base_dmg,
    }
    return true
end

-- 批1c：旧 Attack_DoAttackBase（t0 即时打基地）已被 Attack_PlanBaseStrike + OnStrike(kind=base_*) 取代。

-- ============ 攻速加成倍率（动画 fps 缩放 + CD 同口径）============
-- 攻速加成倍率(不含基础 atk_speed；基准 1.0)：全队攻速 buff × 单位攻速 buff(F5) × 羁绊攻速(Phase6-C)。
-- 用于攻击动画 fps 缩放(攻速越高出手越快)，与攻击 CD 同一套加成口径。
function Attack_AtkSpdBuffMul(u)
    local m = (Attack_State.all_ally_atk_speed_mul or 1.0)
    if Buff_GetAtkSpdMul ~= nil and u.handle ~= nil then
        m = m * Buff_GetAtkSpdMul(u.handle)
    end
    if Synergy_GetBuffs ~= nil then
        local s = Synergy_GetBuffs()
        if s and s.atk_spd_pct and s.atk_spd_pct > 0 then m = m * (1 + s.atk_spd_pct) end
    end
    return m
end

-- 批1c：旧 Attack_DoAttack（t0 即时切动画 + 即时 spawn/结算，用旧 Battle_SpawnProjectile 非追踪弹）
-- 已被三段式 Attack_FireT0 / Attack_OnStrike（用 Battle_SpawnProjectileTracking）取代。

-- 实际结算（立即近战 / 直接命中调用）：攻方半在此帧 roll → 守方半。
function Attack_ApplyDamage(attacker, target_enemy)
    if attacker == nil or target_enemy == nil then return end
    if target_enemy.hp == nil or target_enemy.hp <= 0 then return end
    local snap = Attack_CalcDamage_Attacker(attacker, target_enemy)
    Attack_ApplyDamageWithSnap(attacker, target_enemy, snap)
end

-- 用预滚 snap（攻方半）结算守方半 + 全反馈（被击红字 + 攻方绿字 + 伤害统计）。
-- 批1c：远程单体投射物命中（snap 随弹携带）+ 近战 t_hit 立即命中 共用此入口。
function Attack_ApplyDamageWithSnap(attacker, target_enemy, snap)
    if target_enemy == nil or snap == nil then return end
    if target_enemy.hp == nil or target_enemy.hp <= 0 then return end
    local dmg, is_crit = Attack_ResolveDefense(target_enemy, snap)
    if dmg <= 0 then
        -- 免疫 → MISS 飘字
        if Feedback_Miss ~= nil and Battle_CellToWorldX ~= nil then
            local wx = Battle_CellToWorldX(target_enemy.row or 4, target_enemy.col or 10)
            local wy = Battle_CellToWorldY(target_enemy.row or 4, target_enemy.col or 10)
            Feedback_Miss(wx, wy)
        end
        return
    end
    -- 调 enemy_manager 扣血（内部对被击方飘红字）
    if Enemy_TakeDamage ~= nil then
        Enemy_TakeDamage(target_enemy.handle, dmg, is_crit)
    end
    -- 批3 3c (A.3)：本次普攻把目标打死 → 触发 attacker 的 on_kill 滚雪球技能。
    --   Enemy_TakeDamage 内部已扣血，返回后 target_enemy.hp 即命中后现值，<=0 = 本击致死。
    --   仅接普攻致死路径（技能致死的 on_kill 延后，拍板 H.2-3）。
    if attacker ~= nil and attacker.handle ~= nil and target_enemy.hp ~= nil and target_enemy.hp <= 0 then
        if Skill_OnKill ~= nil then Skill_OnKill(attacker.handle) end
    end
    -- 测试观察：造成伤害方（attacker）自身位置飘绿字
    if attacker ~= nil and Feedback_DamageDealt ~= nil and Battle_CellToWorldX ~= nil and attacker.row ~= nil then
        local awx = Battle_CellToWorldX(attacker.row, attacker.col)
        local awy = Battle_CellToWorldY(attacker.row, attacker.col)
        Feedback_DamageDealt(awx, awy, dmg)
    end
    -- Phase 2.10 伤害统计 hook（attacker 持 handle / npc_id / lv 字段，由 unit_logic.lua 维护）
    -- v2 批2 metric: 普攻伤害结算 → is_skill=false
    if attacker ~= nil and DamageStats_OnDamage ~= nil then
        DamageStats_OnDamage(attacker.handle, attacker.npc_id, attacker.lv, dmg, false)
    end
end

-- ============ Battle_OnProjectileHit 回调（C# 投射物命中时调 Lua 全局）============

-- C# ProjectileTicker.Update 命中后调 Battle_OnProjectileHit(proj_h, target_h)
-- stash.kind：nil/缺省=追踪单体（旧） / "cell"=固定落格（投石 AOE / 打基地） / "line"=连弩直线
function Battle_OnProjectileHit(proj_handle, target_handle)
    local stash = Attack_State_StashDamage and Attack_State_StashDamage[proj_handle] or nil
    if stash == nil then
        -- 批2 (2026-06-14) 单入口：非普攻弹 → 尝试技能投射物 ctx（skill_runtime stash）。
        -- 普攻协议不破：普攻弹始终先命中上面的 stash 查找；只有未命中才走技能解析。
        if Skill_TryResolveProjectile ~= nil then Skill_TryResolveProjectile(proj_handle) end
        return
    end
    Attack_State_StashDamage[proj_handle] = nil
    local attacker = Unit_GetByHandle(stash.attacker_handle)

    -- R5 kind="cell"：落地结算（基地伤害 + asArea 落点 S×S 内的怪；落地时重取怪 = 真"不追踪"）
    if stash.kind == "cell" then
        Attack_ApplyBaseDamage(attacker, stash.base_dmg)
        if (stash.aoe or 0) > 0 and attacker ~= nil and Enemy_GetAllAlive ~= nil then
            local half = ((stash.aoe or 1) - 1) * 0.5 + 0.5
            for _, e in ipairs(Enemy_GetAllAlive()) do
                if math.abs((e.row or 4) - stash.row) <= half
                   and math.abs((e.col or 10) - stash.col) <= half then
                    Attack_ApplyDamage(attacker, e)
                end
            end
        end
        return
    end

    -- R5 kind="line"：连弩（target_handle>0 = 第一个怪挡住 / 0 = 直达基地列）
    if stash.kind == "line" then
        if target_handle ~= nil and target_handle ~= 0 then
            local t = (Enemy_GetByHandle ~= nil) and Enemy_GetByHandle(target_handle) or nil
            if t ~= nil then Attack_ApplyDamage(attacker, t) end
        else
            Attack_ApplyBaseDamage(attacker, stash.base_dmg)
        end
        return
    end

    -- 追踪单体（批1c：snap 在 t_hit spawn 时已 roll 并随弹携带 → 命中取 snap 算守方半）
    local target = nil
    if Enemy_GetByHandle ~= nil then target = Enemy_GetByHandle(target_handle) end
    -- target_handle 可能在 C# 投射物飞行途中已死 → silent return
    if target == nil then return end
    if stash.snap ~= nil then
        Attack_ApplyDamageWithSnap(attacker, target, stash.snap)
    else
        -- 兜底（无 snap，如旧协议）：命中帧重 roll
        Attack_ApplyDamage(attacker, target)
    end
end

-- ============ 永久 buff 监听（rogue_manager 选中）============

function Attack_OnPermanentBuff(buff_id, buff_type, effect_json)
    if effect_json == nil then return end
    local raw = tostring(effect_json)
    -- 解析常见 mul / add 字段
    local atk_mul = string.match(raw, '"atk_mul"%s*:%s*([%d%.]+)')
    local hp_mul  = string.match(raw, '"hp_mul"%s*:%s*([%d%.]+)')
    local crit_add= string.match(raw, '"crit_add"%s*:%s*([%d%.]+)')
    local range_add = string.match(raw, '"range_add"%s*:%s*([%d%.]+)')
    local atk_speed_mul = string.match(raw, '"atk_speed_mul"%s*:%s*([%d%.]+)')
    local dmg_reduce = string.match(raw, '"dmg_reduce"%s*:%s*([%d%.]+)')
    local target = string.match(raw, '"target"%s*:%s*"([^"]+)"') or "all_ally"

    if atk_mul then
        local m = tonumber(atk_mul) or 1.0
        if     target == "all_ally"        then Attack_State.all_ally_atk_mul = (Attack_State.all_ally_atk_mul or 1.0) * m
        elseif target == "all_hero"        then Attack_State.all_hero_atk_mul = (Attack_State.all_hero_atk_mul or 1.0) * m
        elseif target == "all_archer"      then Attack_State.all_archer_atk_mul = (Attack_State.all_archer_atk_mul or 1.0) * m
        elseif target == "all_spearman"    then Attack_State.all_spearman_atk_mul = (Attack_State.all_spearman_atk_mul or 1.0) * m
        end
    end
    if hp_mul then
        local m = tonumber(hp_mul) or 1.0
        if     target == "all_ally"      then Attack_State.all_ally_hp_mul = (Attack_State.all_ally_hp_mul or 1.0) * m
        elseif target == "all_hero"      then Attack_State.all_hero_hp_mul = (Attack_State.all_hero_hp_mul or 1.0) * m
        elseif target == "all_swordshield" then Attack_State.all_swordshield_hp_mul = (Attack_State.all_swordshield_hp_mul or 1.0) * m
        end
    end
    if crit_add then
        Attack_State.all_ally_crit_add = (Attack_State.all_ally_crit_add or 0) + (tonumber(crit_add) or 0)
    end
    if range_add then
        Attack_State.all_ally_range_add = (Attack_State.all_ally_range_add or 0) + (tonumber(range_add) or 0)
    end
    if atk_speed_mul then
        Attack_State.all_ally_atk_speed_mul = (Attack_State.all_ally_atk_speed_mul or 1.0) * (tonumber(atk_speed_mul) or 1.0)
    end
    if dmg_reduce then
        Attack_State.all_ally_dmg_reduce = math.min(0.9, (Attack_State.all_ally_dmg_reduce or 0) + (tonumber(dmg_reduce) or 0))
    end
    print(string.format("[attack] perm_buff %d applied (target=%s)", buff_id or 0, target))
end

-- ============ 重置 ============

function Attack_ResetAll()
    Attack_StopTick()
    -- 批1c：取消所有场上单位挂起的出手（pending_strike）+ 清攻击残留态，避免局间 timer 漏触
    if Unit_GetAllOnField ~= nil then
        for _, u in ipairs(Unit_GetAllOnField()) do
            Attack_CancelPending(u)
        end
    end
    -- 清 VFX 残留（批1c）
    if VFX_ClearAll ~= nil then VFX_ClearAll() end
    Attack_State._gc_cache = nil   -- 局间清 GameConfig 缓存（热更/改表后重读）
    Attack_State.all_ally_atk_mul = 1.0
    Attack_State.all_ally_hp_mul  = 1.0
    Attack_State.all_hero_atk_mul = 1.0
    Attack_State.all_hero_hp_mul  = 1.0
    Attack_State.all_archer_atk_mul = 1.0
    Attack_State.all_spearman_atk_mul = 1.0
    Attack_State.all_swordshield_hp_mul = 1.0
    Attack_State.all_ally_crit_add = 0.0
    Attack_State.all_ally_range_add = 0.0
    Attack_State.all_ally_atk_speed_mul = 1.0
    Attack_State.all_ally_dmg_reduce = 0.0
    Attack_State_StashDamage = {}
end
