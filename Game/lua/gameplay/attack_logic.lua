-- Game/lua/gameplay/attack_logic.lua
-- Agent D / Step 6-8 — 攻击 tick + 伤害公式 + 元素克制
--
-- 职责：
--   - Attack_Tick 0.1s 一次（Timer_Every 驱动）
--   - 选目标优先级：amMelee 取相邻 cell 怪 / amRanged + amMix 取射程内最近怪 / atHeroFirst 优先打武将
--   - 伤害公式：dmg = base_atk × element_mul × crit_mul × atk_type_mul × (1 - phys_reduce × (1 - armor_pierce))
--   - 元素克制查 element_resist.txt（atk_elem, def_elem）→ multiplier
--   - 攻击触发 Feedback_Hit + Feedback_DamageXxx + Feedback_VFX
--   - 投射物：amRanged 调 Battle_SpawnProjectile，命中由 Battle_OnProjectileHit 回调（本表实现）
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

function Attack_CalcDamage(attacker, target_enemy)
    if attacker == nil or target_enemy == nil then return 0, false end
    -- 基础攻击
    local base_atk = attacker.atk or 0
    -- attacker.element 是 int[] list（npc.element 字段 v3 int[] 升级）
    local atk_elem_list = attacker.element
    if type(atk_elem_list) ~= "table" then
        -- 兼容旧路径：若仍是字符串（unit 创建未走新路径），转为单元素 list
        atk_elem_list = (atk_elem_list ~= nil and atk_elem_list ~= "elNone") and { atk_elem_list } or {}
    end
    -- 元素 immune（任一 attacker 元素命中 immune → 整次免疫）
    if target_enemy.element_immune ~= nil
       and Attack_ElementListContains(atk_elem_list, target_enemy.element_immune) then
        return 0, false
    end
    -- 物理免疫（mtFlying 等 element_immune="elPhysical"，可能 string 名或 int 值 8）
    if attacker.atk_type == "atPhysical"
       and Attack_ElementIntToName(target_enemy.element_immune) == "elPhysical" then
        return 0, false
    end
    -- 元素克制（list 取乘积）
    local elem_mul = Attack_GetElementMulList(atk_elem_list, target_enemy.element or "elNone")
    -- 元素 weak（任一 attacker 元素命中 weak → 双倍）
    if target_enemy.element_weak ~= nil
       and Attack_ElementListContains(atk_elem_list, target_enemy.element_weak) then
        elem_mul = elem_mul * 2.0
    end

    -- 暴击
    local crit_rate = (attacker.crit_rate or 0) + (Attack_State.all_ally_crit_add or 0)
    local is_crit   = math.random() < crit_rate
    local crit_mul  = is_crit and (Attack_State.crit_dmg_mul or 1.5) or 1.0

    -- 物理 / 法术减伤
    local atk_type = attacker.atk_type or "atPhysical"
    local reduce = 0
    if atk_type == "atPhysical" then
        reduce = (target_enemy.phys_reduce or 0) * (1 - (attacker.armor_pierce or 0))
    elseif atk_type == "atMagic" then
        reduce = (target_enemy.magic_reduce or 0) * (1 - (attacker.armor_pierce or 0))
    elseif atk_type == "atMix" then
        local p = (target_enemy.phys_reduce or 0)
        local m = (target_enemy.magic_reduce or 0)
        reduce = ((p + m) * 0.5) * (1 - (attacker.armor_pierce or 0))
    end

    -- v5 §4.3：普攻伤害 = base_atk × shape_mul × elem_mul × crit_mul × (1 - reduce)
    local shape_mul = Attack_GetShapeMul(attacker.atk_shape)
    local dmg = base_atk * shape_mul * elem_mul * crit_mul * (1 - reduce)

    -- Task 2.8 羁绊：atk_pct 加成（桃园结义=+10% 等，激活时为 0.10，未激活为 0）
    if Bond_GetBuffs ~= nil then
        local b = Bond_GetBuffs()
        if b and b.atk_pct and b.atk_pct > 0 then
            dmg = dmg * (1 + b.atk_pct)
        end
    end
    -- Phase4 计数羁绊：trait_synergy atk_pct（与 bond 加法叠加）
    if Synergy_GetBuffs ~= nil then
        local s = Synergy_GetBuffs()
        if s and s.atk_pct and s.atk_pct > 0 then
            dmg = dmg * (1 + s.atk_pct)
        end
    end

    return math.max(1, math.floor(dmg)), is_crit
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

function Attack_PickAffectedEnemies(attacker)
    if attacker == nil then return {} end
    if Enemy_GetAllAlive == nil then return {} end
    local enemies = Enemy_GetAllAlive()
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
function Attack_PickPointTargets(attacker, enemies, n)
    n = (n and n > 0) and n or 1
    local range = (attacker.atk_range or 0) + (Attack_State.all_ally_range_add or 0)
    local melee = (attacker.atk_mode == "amMelee")
    -- amMelee 视为相邻 cell（Chebyshev 1.5），amRanged/amMix 用 atk_range
    local max_d = melee and 1.6 or (range + 0.5)
    local cand = {}
    for _, e in ipairs(enemies) do
        local d = Attack_CellDistance(attacker.row, attacker.col, e.row or 4, e.col or 10)
        if d <= max_d then
            cand[#cand + 1] = { e = e, d = d }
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

function Attack_Tick()
    if not Attack_State.ready then return end
    if Battle_State == nil or Battle_State.phase ~= "WaveActive" then return end

    if Unit_GetAllOnField == nil then return end
    local units = Unit_GetAllOnField()
    for _, u in ipairs(units) do
        if u.state ~= "die" and (u.atk_speed or 0) > 0 then
            -- 冷却递减
            if u.atk_cd > 0 then
                u.atk_cd = u.atk_cd - Attack_State.tick_interval
            else
                -- T192 (2026-05-21)：按 atk_shape 选所有命中目标列表（可多个）
                local targets = Attack_PickAffectedEnemies(u)
                if #targets > 0 then
                    Attack_DoAttack(u, targets)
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
                    u.atk_cd = 1.0 / math.max(0.1, atk_speed)
                end
            end
        end
    end
end

-- ============ 执行攻击（远程发射 / 近战立即结算 / T192 多目标）============
-- targets 参数：enemy[] 列表（长度 1 兼容老调用语义）
-- - 单目标 + amRanged：走 projectile（飞行后命中结算）
-- - 多目标（含 amRanged 多目标 AOE 等）：逐个立即结算（避免多 projectile 复杂度，
--   远程 AOE 视觉表现由 vfx 补；用户后续如需要每目标各发一个 projectile 可再扩展）
-- - amMelee / amMix：所有目标立即结算
function Attack_DoAttack(attacker, targets)
    -- 兼容老调用：传单 enemy 而非 list 时自动包成 1 元素 list
    if targets ~= nil and targets.handle ~= nil then
        targets = { targets }
    end
    if targets == nil or #targets == 0 then return end

    -- 切动画（单次播放，不按目标数量多放）
    attacker.state = "attack"
    -- 按目标相对行选挥击角度：目标在上方→attack_up / 下方→attack_down / 同行→attack 平挥
    local atk_anim = "attack"
    if attacker.row ~= nil and targets[1].row ~= nil then
        local dr = (targets[1].row or attacker.row) - attacker.row
        if dr <= -1 then atk_anim = "attack_up"
        elseif dr >= 1 then atk_anim = "attack_down" end
    end
    if Battle_PlayAnim ~= nil then
        Battle_PlayAnim(attacker.handle, atk_anim)
    end
    -- 攻击时朝向主目标：目标 col ≥ 自身 col → 朝右；否则朝左（左右靠 flipX 镜像）
    if Battle_SetUnitFacing ~= nil and attacker.col ~= nil then
        Battle_SetUnitFacing(attacker.handle, (targets[1].col or 10) >= attacker.col)
    end
    Event_Emit(Events.TOWER_ATTACKED, attacker.handle, targets[1].handle)

    -- 单目标 + amRanged：走原 projectile 流程
    if #targets == 1 and attacker.atk_mode == "amRanged" and Battle_SpawnProjectile ~= nil then
        Attack_State_StashDamage = Attack_State_StashDamage or {}
        local proj_h = Battle_SpawnProjectile(attacker.handle, targets[1].handle, attacker.atk or 0)
        if proj_h and proj_h ~= 0 then
            Attack_State_StashDamage[proj_h] = {
                attacker_handle = attacker.handle,
                target_handle   = targets[1].handle,
            }
        end
        return
    end

    -- 多目标 / 近战 / 混合：逐个立即结算
    for _, t in ipairs(targets) do
        Attack_ApplyDamage(attacker, t)
    end
end

-- 实际结算（被命中 / 立即近战调用）
function Attack_ApplyDamage(attacker, target_enemy)
    if attacker == nil or target_enemy == nil then return end
    if target_enemy.hp == nil or target_enemy.hp <= 0 then return end

    local dmg, is_crit = Attack_CalcDamage(attacker, target_enemy)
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

    -- 测试观察：造成伤害方（attacker）自身位置飘绿字
    if Feedback_DamageDealt ~= nil and Battle_CellToWorldX ~= nil and attacker.row ~= nil then
        local awx = Battle_CellToWorldX(attacker.row, attacker.col)
        local awy = Battle_CellToWorldY(attacker.row, attacker.col)
        Feedback_DamageDealt(awx, awy, dmg)
    end

    -- Phase 2.10 伤害统计 hook（attacker 持 handle / npc_id / lv 字段，由 unit_logic.lua 维护）
    if DamageStats_OnDamage ~= nil and attacker ~= nil then
        DamageStats_OnDamage(attacker.handle, attacker.npc_id, attacker.lv, dmg)
    end
end

-- ============ Battle_OnProjectileHit 回调（C# 投射物命中时调 Lua 全局）============

-- C# ProjectileTicker.Update 命中后调 Battle_OnProjectileHit(proj_h, target_h)
function Battle_OnProjectileHit(proj_handle, target_handle)
    if Attack_State_StashDamage == nil then return end
    local stash = Attack_State_StashDamage[proj_handle]
    if stash == nil then return end
    Attack_State_StashDamage[proj_handle] = nil
    local attacker = Unit_GetByHandle(stash.attacker_handle)
    local target   = nil
    if Enemy_GetByHandle ~= nil then target = Enemy_GetByHandle(target_handle) end
    -- target_handle 可能在 C# 投射物飞行途中已死 → silent return
    if target == nil then return end
    Attack_ApplyDamage(attacker, target)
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
