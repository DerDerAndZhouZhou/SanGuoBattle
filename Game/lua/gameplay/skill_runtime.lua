-- Game/lua/gameplay/skill_runtime.lua
-- 阶段 2C — 数据驱动技能 runtime
--
-- 职责：
--   - Skill_RunGlobal(skill_id)        全局技能（cast_target=tNone）：全场冻结 / 营帐加血 / 全场灼烧 / 全场伤害
--   - Skill_RunAtCell(skill_id,row,col) 指向格技能（cast_target=tCell）：以 cell 为中心 aoe_radius 范围结算
--   - 查 skill.txt 的 effect_json → 复用 attack/enemy/camp 既有结算通道，不另造效果通道
--   - skill_card_manager.SkillCard_Cast 已留调用点；怪物 boss 技能后续同走此 runtime
--
-- 效果字段（skill.txt effect_json）：dmg_mul/dmg_add/aoe_radius/freeze_sec/heal_pct/burn_dps/burn_dur/slow_mul
--
-- 命名约定 CLAUDE.md §6：全局 Skill_* 函数；无 module table

-- 技能基础伤害基准 —— 技能卡无施法单位，伤害 = dmg_add + dmg_mul × 此基准。
-- 初版常量，阶段 4 数值设计时改为配置驱动（GameConfig）。
SKILL_BASE_DMG = SKILL_BASE_DMG or 120
SKILL_SLOW_DEFAULT_DUR = 5.0   -- slow_mul 未带时长时的默认持续

-- ============ 配置 / 解析 ============

function Skill_GetRow(skill_id)
    if CS == nil or CS.HeroDefense == nil or CS.HeroDefense.Config == nil then return nil end
    return CS.HeroDefense.Config.ConfigBridge.GetTableInfo("skill", "id", tostring(skill_id))
end

-- effect_json 按 string.match 解析（项目无 JSON 库，与 attack_logic 一致）
-- v5 (2026-05-23) 新增 D/E 类字段：knockback / atk_down / atkspd_down / disarm_sec / stun_sec / silence_sec
function Skill_ParseEffect(raw)
    raw = tostring(raw or "{}")
    local function num(k) return tonumber(string.match(raw, '"' .. k .. '"%s*:%s*([%d%.]+)')) end
    return {
        dmg_mul     = num("dmg_mul"),
        dmg_add     = num("dmg_add"),
        aoe_radius  = num("aoe_radius"),
        freeze_sec  = num("freeze_sec"),
        heal_pct    = num("heal_pct"),
        burn_dps    = num("burn_dps"),
        burn_dur    = num("burn_dur"),
        slow_mul    = num("slow_mul"),
        -- v5 §5.1 D/E 类新字段
        knockback   = num("knockback"),    -- 击退格数（C 控制）
        atk_down    = num("atk_down"),     -- 目标 ATK 减少 %（E 减益）
        atkspd_down = num("atkspd_down"),  -- 目标 atk_speed 减少 %（E 减益）
        disarm_sec  = num("disarm_sec"),   -- 缴械秒数（C 控制）
        stun_sec    = num("stun_sec"),     -- 眩晕秒数（C 控制）
        silence_sec = num("silence_sec"),  -- 沉默 / 封技秒数（C 控制）
    }
end

-- v5 §5.3 技能伤害%：梯度 → 系数（GameConfig.skill_dmg_pct）
-- 默认 {1:0.5, 2:0.5, 3a:0.5, 3b:1.0, 4:1.0}
function Skill_GetDmgPctForTier(tier_key)
    if Skill_State == nil then Skill_State = {} end
    if Skill_State._dmg_pct == nil then
        local default_tbl = { ["1"]=0.5, ["2"]=0.5, ["3a"]=0.5, ["3b"]=1.0, ["4"]=1.0 }
        local Bridge = CS and CS.HeroDefense and CS.HeroDefense.Config and CS.HeroDefense.Config.ConfigBridge
        if Bridge ~= nil then
            local row = Bridge.GetTableInfo("GameConfig", "key", "skill_dmg_pct")
            if row ~= nil and Row_GetString ~= nil then
                local raw = Row_GetString(row, "value", "")
                local parsed = {}
                for k, v in string.gmatch(raw, '"([%w]+)":([%d%.]+)') do
                    parsed[k] = tonumber(v) or 1.0
                end
                if next(parsed) ~= nil then default_tbl = parsed end
            end
        end
        Skill_State._dmg_pct = default_tbl
    end
    return Skill_State._dmg_pct[tostring(tier_key or "")] or 1.0
end

-- 技能绝对伤害值
-- v5 §4.3/§5.3：有施法者用 caster.atk × dmg_mul × skill_dmg_pct[tier]，
-- 无施法者（技能卡）用 SKILL_BASE_DMG 兜底（保持 9001-9003 旧行为）。
function Skill_DamageValue(effect, caster_unit)
    local dmg_add = effect.dmg_add or 0
    local dmg_mul = effect.dmg_mul or 0
    if caster_unit ~= nil and caster_unit.atk ~= nil then
        local tier = Unit_GetTier and Unit_GetTier(caster_unit) or 0
        local sub = Unit_GetTierSub and Unit_GetTierSub(caster_unit)
        -- 优先用 3a/3b 子档；不存在则用 tier 顶档
        local pct = Skill_GetDmgPctForTier(sub or tier)
        return math.floor(dmg_add + dmg_mul * caster_unit.atk * pct)
    end
    return math.floor(dmg_add + dmg_mul * SKILL_BASE_DMG)
end

-- v5 §5.1 D/E 类效果应用：对命中怪逐个调消费分支
-- enemy 端 buff API 若未实现 → print 标记（不打断流程，留 stub 等 enemy_manager 补 debuff_state）
function Skill_ApplyDebuffsTo(enemies, fx)
    if #enemies == 0 then return end
    -- 击退 knockback（cells）
    if fx.knockback and fx.knockback > 0 then
        if Battle_KnockbackEnemy ~= nil then
            for _, e in ipairs(enemies) do Battle_KnockbackEnemy(e.handle, fx.knockback) end
        else
            print(string.format("[skill] knockback=%s 待 Battle_KnockbackEnemy API", tostring(fx.knockback)))
        end
    end
    -- 缴械 / 沉默 / 眩晕（统一走 Enemy_ApplyDebuff 通道，duration 秒）
    local controls = {
        { name="disarm",  sec=fx.disarm_sec },
        { name="silence", sec=fx.silence_sec },
        { name="stun",    sec=fx.stun_sec },
    }
    for _, c in ipairs(controls) do
        if c.sec and c.sec > 0 then
            if Enemy_ApplyDebuff ~= nil then
                for _, e in ipairs(enemies) do Enemy_ApplyDebuff(e.handle, c.name, 1.0, c.sec) end
            else
                print(string.format("[skill] %s=%ss 待 Enemy_ApplyDebuff API", c.name, tostring(c.sec)))
            end
        end
    end
    -- 减伤减速类 E（atk_down / atkspd_down）
    local debuffs = {
        { name="atk_down",    val=fx.atk_down },
        { name="atkspd_down", val=fx.atkspd_down },
    }
    for _, d in ipairs(debuffs) do
        if d.val and d.val > 0 then
            if Enemy_ApplyDebuff ~= nil then
                local dur = SKILL_SLOW_DEFAULT_DUR
                for _, e in ipairs(enemies) do Enemy_ApplyDebuff(e.handle, d.name, d.val, dur) end
            else
                print(string.format("[skill] %s=%s 待 Enemy_ApplyDebuff API", d.name, tostring(d.val)))
            end
        end
    end
end

-- 取范围内存活敌人（cell 欧氏距离 ≤ radius）
function Skill_EnemiesInRadius(row, col, radius)
    local list = {}
    if Enemy_GetAllAlive == nil then return list end
    radius = radius or 1.5
    for _, e in ipairs(Enemy_GetAllAlive()) do
        local dr = (e.row or 0) - row
        local dc = (e.col or 0) - col
        if math.sqrt(dr * dr + dc * dc) <= radius + 0.001 then
            list[#list + 1] = e
        end
    end
    return list
end

-- 在 world 坐标播技能特效（vfx_key 来自 skill.txt）
function Skill_PlayVFX(skill_row, wx, wy)
    if skill_row == nil or Feedback_VFX == nil then return end
    local key = Row_GetString and Row_GetString(skill_row, "vfx_key", "") or ""
    if key ~= nil and key ~= "" then
        Feedback_VFX(key, wx or 0, wy or 0, 0)
    end
end

-- ============ 全局技能 ============

function Skill_RunGlobal(skill_id, caster_unit)
    local srow = Skill_GetRow(skill_id)
    if srow == nil then
        print(string.format("[skill] RunGlobal: skill_id=%s 未找到", tostring(skill_id)))
        return false
    end
    local fx = Skill_ParseEffect(Row_GetString and Row_GetString(srow, "effect_json", "{}") or "{}")

    -- 营帐加血
    if fx.heal_pct and fx.heal_pct > 0 and Camp_Heal ~= nil then
        local heal = math.floor((Camp_GetMaxHp and Camp_GetMaxHp() or 0) * fx.heal_pct)
        Camp_Heal(heal)
    end
    -- 全场冻结
    if fx.freeze_sec and fx.freeze_sec > 0 and Enemy_OnFreezeAll ~= nil then
        Enemy_OnFreezeAll(fx.freeze_sec)
    end
    -- 全场灼烧
    if fx.burn_dps and fx.burn_dps > 0 and Enemy_OnBurnAll ~= nil then
        Enemy_OnBurnAll(fx.burn_dps, fx.burn_dur or 3)
    end
    -- 全场减速
    if fx.slow_mul and fx.slow_mul > 0 and Enemy_OnSlowAll ~= nil then
        Enemy_OnSlowAll(fx.slow_mul, SKILL_SLOW_DEFAULT_DUR)
    end
    -- 全场伤害（aoe_radius 很大如 99 → 视为全场；或显式带 dmg）
    local dmg = Skill_DamageValue(fx, caster_unit)
    local all_alive = Enemy_GetAllAlive and Enemy_GetAllAlive() or {}
    if dmg > 0 and Enemy_TakeDamage ~= nil then
        for _, e in ipairs(all_alive) do
            Enemy_TakeDamage(e.handle, dmg, false)
        end
    end
    -- v5 §5.1 D/E 类 debuff（全场目标）
    Skill_ApplyDebuffsTo(all_alive, fx)

    -- 特效：屏幕中部（全局技能无具体落点）
    local wx, wy = 0, 0
    if Battle_CellToWorldX ~= nil then
        wx = Battle_CellToWorldX(4, 6)
        wy = Battle_CellToWorldY(4, 6)
    end
    Skill_PlayVFX(srow, wx, wy)
    print(string.format("[skill] RunGlobal id=%s (heal=%s freeze=%s burn=%s dmg=%d)",
        tostring(skill_id), tostring(fx.heal_pct), tostring(fx.freeze_sec), tostring(fx.burn_dps), dmg))
    return true
end

-- ============ 指向格技能 ============

function Skill_RunAtCell(skill_id, row, col, caster_unit)
    local srow = Skill_GetRow(skill_id)
    if srow == nil then
        print(string.format("[skill] RunAtCell: skill_id=%s 未找到", tostring(skill_id)))
        return false
    end
    row = row or 0
    col = col or 0
    local fx = Skill_ParseEffect(Row_GetString and Row_GetString(srow, "effect_json", "{}") or "{}")
    local radius = fx.aoe_radius or 1.5
    local enemies = Skill_EnemiesInRadius(row, col, radius)

    local dmg = Skill_DamageValue(fx, caster_unit)
    local hit = 0
    for _, e in ipairs(enemies) do
        if dmg > 0 and Enemy_TakeDamage ~= nil then
            Enemy_TakeDamage(e.handle, dmg, false)
            hit = hit + 1
        end
        -- 范围灼烧：对命中怪叠加 DOT（复用 enemy DOT 通道）
        if fx.burn_dps and fx.burn_dps > 0 and Enemy_State ~= nil and Enemy_State.dot_state ~= nil then
            Enemy_State.dot_state[e.handle] = {
                dps = fx.burn_dps,
                end_time = (Battle_GetGameTime and Battle_GetGameTime() or 0) + (fx.burn_dur or 3),
            }
        end
    end
    -- 范围冻结：命中怪降速（无单体冻结 API，用 SetEnemySpeed + 计时恢复）
    if fx.freeze_sec and fx.freeze_sec > 0 and Battle_SetEnemySpeed ~= nil then
        for _, e in ipairs(enemies) do
            Battle_SetEnemySpeed(e.handle, 0)
        end
        if Timer_After ~= nil then
            Timer_After(fx.freeze_sec, function()
                for _, e in ipairs(enemies) do
                    if Enemy_State and Enemy_State.enemy_by_handle[e.handle] then
                        Battle_SetEnemySpeed(e.handle, e.speed or 1.0)
                    end
                end
            end)
        end
    end

    -- v5 §5.1 D/E 类 debuff（命中怪）
    Skill_ApplyDebuffsTo(enemies, fx)

    -- 特效：落点 cell
    local wx, wy = 0, 0
    if Battle_CellToWorldX ~= nil then
        wx = Battle_CellToWorldX(row, col)
        wy = Battle_CellToWorldY(row, col)
    end
    Skill_PlayVFX(srow, wx, wy)
    print(string.format("[skill] RunAtCell id=%s (%d,%d) r=%.1f 命中%d 怪 dmg=%d",
        tostring(skill_id), row, col, radius, hit, dmg))
    return true
end

-- ============================================================================
-- P1.5 (2026-05-26) — 新统一入口 Skill_Cast + 13 handler 派发
-- 按 Docs/skill-system-architecture.md §3 / §8 / §9
-- 兼容策略：effect_ids 非空 → 走新管线；空 → 兜底旧 Skill_RunGlobal/RunAtCell
-- ============================================================================

Skill_State = Skill_State or {}
Skill_State.projectile_ctx = Skill_State.projectile_ctx or {}  -- [projHandle] = ctx (投掷物 inflight)
Formula_Cache = Formula_Cache or {}

-- 工具：解析 effect_ids json (e.g. "[1001,1002]" -> {1001, 1002})
function Skill_ParseEffectIds(raw)
    raw = tostring(raw or "[]")
    local arr = {}
    for v in string.gmatch(raw, "(%d+)") do
        local n = tonumber(v)
        if n then table.insert(arr, n) end
    end
    return arr
end

-- 工具：查 skill_effect row
function SkillEffect_GetRow(eid)
    if CS == nil or CS.HeroDefense == nil or CS.HeroDefense.Config == nil then return nil end
    return CS.HeroDefense.Config.ConfigBridge.GetTableInfo("skill_effect", "id", tostring(eid))
end

-- 工具：formula 预编译 + pcall 求值（架构稿 §7）
function Skill_EvalFormula(expr, ctx)
    if expr == nil or expr == "" then return nil end
    local fn = Formula_Cache[expr]
    if fn == nil then
        local compiled, err = loadstring("return function(caster, target, ctx) return " .. expr .. " end")
        if compiled == nil then
            print(string.format("[skill] formula 编译失败 expr=%s err=%s", expr, tostring(err)))
            Formula_Cache[expr] = false
            return nil
        end
        fn = compiled()
        Formula_Cache[expr] = fn
    end
    if fn == false then return nil end
    local ok, result = pcall(fn, ctx.caster, ctx.target, ctx)
    if not ok then
        print(string.format("[skill] formula 运行失败 expr=%s err=%s", expr, tostring(result)))
        return nil
    end
    return result
end

-- ============ Skill_Cast 主入口 ============

-- @param caster_handle long 施法者（0=无施法者，技能卡走旧入口）
-- @param skill_id      int
-- @param target_hint   table|nil  { row=R, col=C, enemy_handle=H } 可选
-- @return bool
function Skill_Cast(caster_handle, skill_id, target_hint)
    local srow = Skill_GetRow(skill_id)
    if srow == nil then return false end

    -- P1 (2026-06-01)：unlock_level 门控 —— 技能未解锁（施法者等级不足）不释放（红将高槽随等级激活）
    local unlock_lv = (Row_GetInt and Row_GetInt(srow, "unlock_level", 1)) or 1
    if unlock_lv > 1 and Unit_GetByHandle ~= nil and caster_handle ~= nil and caster_handle ~= 0 then
        local c = Unit_GetByHandle(caster_handle)
        if c ~= nil and (c.lv or 1) < unlock_lv then return false end
    end

    -- 优先新管线：effect_ids 非空
    -- P0 (2026-05-31) 修复：effect_ids 是 int[] 列，必须用 Row_GetIntArray 读。
    --   旧 P1.5 用 Row_GetString → 对 int[] 返回 "System.Int32[]"，正则误取 "32"（永不命中真子技能）。
    --   过滤 0：旧空值数据解析成 [0]，剔除后回落 effect_json。
    local eids = {}
    local raw_eids = (Row_GetIntArray and Row_GetIntArray(srow, "effect_ids")) or {}
    for _, v in ipairs(raw_eids) do if v ~= nil and v > 0 then eids[#eids + 1] = v end end
    if #eids > 0 then
        -- P0 (2026-05-31)：接通 caster —— 由 handle 查回单位表（破 Break D）
        local caster = (Unit_GetByHandle ~= nil and caster_handle ~= nil and caster_handle ~= 0)
            and Unit_GetByHandle(caster_handle) or nil
        local ctx = {
            caster_handle = caster_handle,
            caster        = caster,
            target_hint   = target_hint,
            landing_row   = (target_hint and target_hint.row) or (caster and caster.row) or 0,
            landing_col   = (target_hint and target_hint.col) or (caster and caster.col) or 0,
            primary_target = target_hint and target_hint.enemy_handle or 0,
            targets       = {},
        }
        -- TODO P1.5b: cast_anim / cast_vfx 播放（在 caster cell）
        -- TODO P1.5b: aim_type 选 primary target / 落点
        -- TODO P1.5b: projectile_key 非空 → Battle_SpawnProjectileXXX → 飞行 → Battle_OnProjectileHit
        Skill_RunEffectIds(eids, ctx)
        return true
    end

    -- 兼容兜底：旧 effect_json 走旧入口
    local effect_json = (Row_GetString and Row_GetString(srow, "effect_json", "{}")) or "{}"
    if effect_json ~= "{}" then
        -- 旧 cast_target: cell / none。target_hint 有 row/col → RunAtCell；否则 RunGlobal
        if target_hint ~= nil and target_hint.row ~= nil then
            return Skill_RunAtCell(skill_id, target_hint.row, target_hint.col)
        else
            return Skill_RunGlobal(skill_id)
        end
    end

    print(string.format("[skill_cast] skill_id=%s 既无 effect_ids 也无 effect_json，跳过", tostring(skill_id)))
    return false
end

-- 遍历 effect_ids 按顺序派发
function Skill_RunEffectIds(effect_ids, ctx)
    -- P1 (2026-06-01)：施法者等级（无施法者=技能卡 视为满级 99，全放行）
    local caster_lv = (ctx.caster and ctx.caster.lv) or 99
    for _, eid in ipairs(effect_ids) do
        local erow = SkillEffect_GetRow(eid)
        if erow ~= nil then
            -- P1：min_level 解锁门控 —— 等级不足跳过该子技能（多等级解锁：lv1 基础 → 高 lv 解锁附加效果）
            local min_lv = (Row_GetInt and Row_GetInt(erow, "min_level", 1)) or 1
            if caster_lv >= min_lv then
                local etype = (Row_GetInt and Row_GetInt(erow, "effect_type", 0)) or 0
                local handler = SkillEffect_Handlers and SkillEffect_Handlers[etype] or nil
                if handler ~= nil then
                    -- P0 (2026-05-31)：按 erow.target_type/range/count 选目标 → ctx.targets（破 Break D）
                    ctx.targets = Skill_SelectTargets(erow, ctx)
                    local ok, err = pcall(handler, erow, ctx)
                    if not ok then
                        print(string.format("[skill_effect] handler err eid=%s etype=%s err=%s", tostring(eid), tostring(etype), tostring(err)))
                    end
                else
                    print(string.format("[skill_effect] no handler for etype=%s (eid=%s)", tostring(etype), tostring(eid)))
                end
            end
        end
    end
end

-- 目标选择器（架构稿 §4.2）—— 返回【句柄列表】(敌人 handle / 施法者 handle)
-- P0 (2026-05-31) 接通：覆盖 ttSelf(0)/ttAroundCenter(1)/ttNearestEnemy(2)/ttTrackingEnemy(3)/
--   ttAreaAtEnemy(4)/ttAllEnemies(6)/ttRandomEnemies(7)/ttLowestHpAlly(8,stub)/ttAllAllies(9,stub)
-- 敌方系返回敌人 handle（handler 调 Enemy_*）；友方系 P0 暂只含施法者 handle（全队增益待友方列表接入）
function Skill_SelectTargets(erow, ctx)
    local tt    = (Row_GetInt   and Row_GetInt(erow,   "target_type",  2)) or 2
    local range = (Row_GetFloat and Row_GetFloat(erow, "target_range", 1.5)) or 1.5
    local count = (Row_GetInt   and Row_GetInt(erow,   "target_count", 0)) or 0
    local caster = ctx.caster
    -- 中心格：优先施法者格，其次落点 hint
    local crow = (caster and caster.row) or ctx.landing_row or 0
    local ccol = (caster and caster.col) or ctx.landing_col or 0
    local out = {}

    if tt == 0 then
        -- ttSelf 施法者自身
        if ctx.caster_handle ~= nil and ctx.caster_handle ~= 0 then out[1] = ctx.caster_handle end
    elseif tt == 9 then
        -- P3 (2026-06-01) ttAllAllies 全场友军（己方单位）—— 红将全体光环/护盾/HOT 用
        if Unit_GetAllOnField ~= nil then
            for _, u in ipairs(Unit_GetAllOnField()) do
                if u.state ~= "die" and u.handle ~= nil then out[#out + 1] = u.handle end
            end
        elseif ctx.caster_handle ~= nil and ctx.caster_handle ~= 0 then out[1] = ctx.caster_handle end
    elseif tt == 8 then
        -- P3 (2026-06-01) ttLowestHpAlly 血量最低友军
        local best, besthp = nil, nil
        if Unit_GetAllOnField ~= nil then
            for _, u in ipairs(Unit_GetAllOnField()) do
                if u.state ~= "die" and (besthp == nil or (u.hp or 0) < besthp) then besthp, best = (u.hp or 0), u.handle end
            end
        end
        if best ~= nil then out[1] = best
        elseif ctx.caster_handle ~= nil and ctx.caster_handle ~= 0 then out[1] = ctx.caster_handle end
    elseif tt == 6 then
        -- ttAllEnemies 全场敌人
        if Enemy_GetAllAlive ~= nil then
            for _, e in ipairs(Enemy_GetAllAlive()) do out[#out + 1] = e.handle end
        end
    elseif tt == 2 or tt == 3 then
        -- ttNearestEnemy / ttTrackingEnemy —— 取离中心最近 1 个
        local best, bestd = nil, nil
        if Enemy_GetAllAlive ~= nil then
            for _, e in ipairs(Enemy_GetAllAlive()) do
                local dr = (e.row or 0) - crow
                local dc = (e.col or 0) - ccol
                local d = dr * dr + dc * dc
                if bestd == nil or d < bestd then bestd, best = d, e.handle end
            end
        end
        if best ~= nil then out[1] = best end
    else
        -- ttAroundCenter(1) / ttAreaAtEnemy(4) / ttLineToEnemy(5) / ttRandomEnemies(7) → 范围内敌人
        for _, e in ipairs(Skill_EnemiesInRadius(crow, ccol, range)) do
            out[#out + 1] = e.handle
        end
    end

    -- 目标数上限裁剪（ttRandomEnemies 等）
    if count and count > 0 then
        while #out > count do table.remove(out) end
    end
    return out
end

-- ============ 13 基础 handler（stub，P1.5b 补完逻辑）============
-- 签名: function SkillEffect_XXX(effect_row, ctx) ... end
-- 当前实现策略：调对应已有 API（已有的）或 print log（未有的）

function SkillEffect_Damage(erow, ctx)
    -- P3 (2026-06-01)：value = ATK 倍率（有施法者 caster.atk×value）；formula 优先；无施法者(技能卡)用 SKILL_BASE_DMG 兜底。
    local mul = (Row_GetFloat and Row_GetFloat(erow, "value", 0)) or 0
    local expr = (Row_GetString and Row_GetString(erow, "formula", "")) or ""
    local dmg
    if expr ~= "" then
        dmg = Skill_EvalFormula(expr, ctx) or 0
    elseif ctx.caster ~= nil and ctx.caster.atk ~= nil then
        dmg = ctx.caster.atk * mul
    else
        dmg = SKILL_BASE_DMG * mul
    end
    dmg = math.floor(dmg)
    print(string.format("[fx:Damage] dmg=%d (x%.2f atk) targets=%d", dmg, mul, #(ctx.targets or {})))
    if Enemy_TakeDamage == nil or dmg <= 0 then return end
    for _, h in ipairs(ctx.targets or {}) do
        Enemy_TakeDamage(h, dmg, false)
    end
end

function SkillEffect_Heal(erow, ctx)
    -- P3 (2026-06-01)：value = 施法者 ATK 倍率；duration>0 → HOT（每秒回，Buff_OnTick etHeal 调 Unit_Heal）；=0 → 一次性回友军。
    local mul = (Row_GetFloat and Row_GetFloat(erow, "value", 0)) or 0
    local dur = (Row_GetFloat and Row_GetFloat(erow, "duration", 0)) or 0
    local base = (ctx.caster and ctx.caster.atk) or SKILL_BASE_DMG
    local heal = math.floor(base * mul)
    local targets = ctx.targets or {}
    print(string.format("[fx:Heal] heal=%d dur=%.1f targets=%d", heal, dur, #targets))
    if heal <= 0 then return end
    if #targets == 0 then
        if Camp_Heal ~= nil then Camp_Heal(heal) end   -- 无友军目标兜底营帐
        return
    end
    for _, h in ipairs(targets) do
        if dur > 0 then
            Buff_Add(h, 2, heal, dur, nil, 1.0, "fx:HealHOT")   -- HOT：tick_interval=1s，etHeal=2
        elseif Unit_Heal ~= nil then
            Unit_Heal(h, heal)
        end
    end
end

function SkillEffect_Knockback(erow, ctx)
    local cells = (Row_GetFloat and Row_GetFloat(erow, "value", 0)) or 0
    if Battle_KnockbackEnemy == nil then print(string.format("[fx:Knockback] cells=%.0f (no API)", cells)); return end
    for _, h in ipairs(ctx.targets or {}) do Battle_KnockbackEnemy(h, cells) end
end

function SkillEffect_Slow(erow, ctx)
    local val = (Row_GetFloat and Row_GetFloat(erow, "value", 0)) or 0
    local dur = (Row_GetFloat and Row_GetFloat(erow, "duration", 0)) or 0
    print(string.format("[fx:Slow] val=%.2f dur=%.1f", val, dur))
    -- 走 Buff_Add 挂减速 buff（rollback=恢复 speed）
    for _, h in ipairs(ctx.targets or {}) do
        if Battle_SetEnemySpeed ~= nil then
            local original = 1.0  -- TODO: 查原速
            Battle_SetEnemySpeed(h, original * (1 - val))
            Buff_Add(h, 4, val, dur, function() Battle_SetEnemySpeed(h, original) end, 0, "fx:Slow")
        end
    end
end

function SkillEffect_Stun(erow, ctx)
    local dur = math.min((Row_GetFloat and Row_GetFloat(erow, "duration", 0)) or 0, 2.5)  -- 封顶 2.5s
    print(string.format("[fx:Stun] dur=%.1f", dur))
    for _, h in ipairs(ctx.targets or {}) do
        if Battle_SetEnemySpeed ~= nil then
            Battle_SetEnemySpeed(h, 0)
            Buff_Add(h, 5, 0, dur, function() if Battle_SetEnemySpeed then Battle_SetEnemySpeed(h, 1.0) end end, 0, "fx:Stun")
        end
    end
end

function SkillEffect_Disarm(erow, ctx)
    local dur = math.min((Row_GetFloat and Row_GetFloat(erow, "duration", 0)) or 0, 2.5)
    print(string.format("[fx:Disarm] dur=%.1f", dur))
    for _, h in ipairs(ctx.targets or {}) do
        Buff_Add(h, 6, 0, dur, nil, 0, "fx:Disarm")
    end
end

function SkillEffect_Root(erow, ctx)
    local dur = math.min((Row_GetFloat and Row_GetFloat(erow, "duration", 0)) or 0, 2.5)
    print(string.format("[fx:Root] dur=%.1f", dur))
    for _, h in ipairs(ctx.targets or {}) do
        if Battle_SetEnemySpeed ~= nil then
            Battle_SetEnemySpeed(h, 0)
            Buff_Add(h, 7, 0, dur, function() if Battle_SetEnemySpeed then Battle_SetEnemySpeed(h, 1.0) end end, 0, "fx:Root")
        end
    end
end

function SkillEffect_Silence(erow, ctx)
    local dur = math.min((Row_GetFloat and Row_GetFloat(erow, "duration", 0)) or 0, 4.0)
    print(string.format("[fx:Silence] dur=%.1f", dur))
    for _, h in ipairs(ctx.targets or {}) do
        Buff_Add(h, 8, 0, dur, nil, 0, "fx:Silence")
    end
end

function SkillEffect_BuffAtkSpd(erow, ctx)
    local val = (Row_GetFloat and Row_GetFloat(erow, "value", 0)) or 0
    local dur = (Row_GetFloat and Row_GetFloat(erow, "duration", 5.0)) or 5.0
    print(string.format("[fx:BuffAtkSpd] +%.0f%% dur=%.1f", val * 100, dur))
    for _, h in ipairs(ctx.targets or {}) do
        Buff_Add(h, 9, val, dur, nil, 0, "fx:BuffAtkSpd")
    end
end

function SkillEffect_DebuffAtk(erow, ctx)
    local val = (Row_GetFloat and Row_GetFloat(erow, "value", 0)) or 0
    local dur = (Row_GetFloat and Row_GetFloat(erow, "duration", 0)) or 0
    print(string.format("[fx:DebuffAtk] -%.0f%% dur=%.1f", val * 100, dur))
    for _, h in ipairs(ctx.targets or {}) do
        Buff_Add(h, 10, val, dur, nil, 0, "fx:DebuffAtk")
    end
end

function SkillEffect_DebuffAtkSpd(erow, ctx)
    local val = (Row_GetFloat and Row_GetFloat(erow, "value", 0)) or 0
    local dur = (Row_GetFloat and Row_GetFloat(erow, "duration", 0)) or 0
    print(string.format("[fx:DebuffAtkSpd] -%.0f%% dur=%.1f", val * 100, dur))
    for _, h in ipairs(ctx.targets or {}) do
        Buff_Add(h, 11, val, dur, nil, 0, "fx:DebuffAtkSpd")
    end
end

function SkillEffect_Shield(erow, ctx)
    local val = (Row_GetFloat and Row_GetFloat(erow, "value", 0)) or 0
    local dur = (Row_GetFloat and Row_GetFloat(erow, "duration", 0)) or 0
    -- Phase6-D：value<1 视为施法者 maxhp 百分比（随升级 ×hp_mul 成长，不贬值）；≥1 仍为裸 HP（向后兼容）
    local hp = val
    if val > 0 and val < 1 then
        local cm = (ctx.caster and (ctx.caster.max_hp or ctx.caster.maxhp)) or 0
        hp = math.floor(cm * val)
    end
    print(string.format("[fx:Shield] hp=%.0f dur=%.1f (val=%.2f)", hp, dur, val))
    if Unit_AddShield == nil then return end
    for _, h in ipairs(ctx.targets or {}) do Unit_AddShield(h, hp, dur) end
end

function SkillEffect_BuffTrigger(erow, ctx)
    local val = (Row_GetFloat and Row_GetFloat(erow, "value", 0)) or 0
    local dur = (Row_GetFloat and Row_GetFloat(erow, "duration", 0)) or 0
    print(string.format("[fx:BuffTrigger] +%.0f%% dur=%.1f", val * 100, dur))
    -- 通用：上调 trigger_bonus[handle]，到期回滚
    for _, h in ipairs(ctx.targets or {}) do
        Buff_Add(h, 13, val, dur, nil, 0, "fx:BuffTrigger")
    end
end

-- P1 (2026-06-01)：etDamageAmp(14) —— 易伤/减伤 buff。value>0 易伤（对敌：受伤↑），<0 减伤（对己方：受伤↓）。
-- 结算消费在 Enemy_TakeDamage / Unit_TakeDamage 查 Buff_GetDamageAmp。补红将"易伤滚雪球 + 全体减伤光环"两钦点卖点。
function SkillEffect_DamageAmp(erow, ctx)
    local val = (Row_GetFloat and Row_GetFloat(erow, "value", 0)) or 0
    local dur = (Row_GetFloat and Row_GetFloat(erow, "duration", 0)) or 0
    print(string.format("[fx:DamageAmp] %+.0f%% dur=%.1f targets=%d", val * 100, dur, #(ctx.targets or {})))
    for _, h in ipairs(ctx.targets or {}) do
        Buff_Add(h, 14, val, dur, nil, 0, "fx:DamageAmp")
    end
end

-- ============ 派发表（架构稿 §3）============
-- 14 基础 effect_type → handler 函数（13 原子 + P1 etDamageAmp）

SkillEffect_Handlers = {
    [1]  = SkillEffect_Damage,
    [2]  = SkillEffect_Heal,
    [3]  = SkillEffect_Knockback,
    [4]  = SkillEffect_Slow,
    [5]  = SkillEffect_Stun,
    [6]  = SkillEffect_Disarm,
    [7]  = SkillEffect_Root,
    [8]  = SkillEffect_Silence,
    [9]  = SkillEffect_BuffAtkSpd,
    [10] = SkillEffect_DebuffAtk,
    [11] = SkillEffect_DebuffAtkSpd,
    [12] = SkillEffect_Shield,
    [13] = SkillEffect_BuffTrigger,
    [14] = SkillEffect_DamageAmp,
}

-- ============================================================================
-- P0 (2026-05-31) — 技能 runtime 帧驱动接通（破 Break A）
-- 第 0 号前置：buff_runtime + skill_active_scheduler 接帧循环。
-- 由 battle_manager.Battle_OnSceneReady 调 Skill_StartRuntime / OnSceneExit 调 Skill_StopRuntime。
-- 帧驱动复用 framework Timer_Every（与 Attack_Tick / Enemy_AITick 同机制；暂停时 dt=0 自然冻结）。
-- ============================================================================

Skill_State.runtime_tick_id = Skill_State.runtime_tick_id or 0
Skill_State.runtime_tick_interval = 0.1

-- 每 0.1s：推进 buff 到期/DOT + active_cd 技能调度（scheduler 仅 WaveActive 释放）
function Skill_RuntimeTick()
    if Buff_Update ~= nil then Buff_Update(Skill_State.runtime_tick_interval) end
    local active_phase = (Battle_State == nil) or (Battle_State.phase == "WaveActive")
    if active_phase and SkillActive_Update ~= nil then
        SkillActive_Update(Skill_State.runtime_tick_interval)
    end
end

-- 进场：清空 buff/scheduler + 起 tick
function Skill_StartRuntime()
    if Buff_Clear ~= nil then Buff_Clear() end
    if SkillActive_Clear ~= nil then SkillActive_Clear() end
    if Skill_State.runtime_tick_id ~= 0 and Timer_Cancel ~= nil then
        Timer_Cancel(Skill_State.runtime_tick_id)
    end
    if Timer_Every ~= nil then
        Skill_State.runtime_tick_id = Timer_Every(Skill_State.runtime_tick_interval, Skill_RuntimeTick)
    end
    print(string.format('[skill_runtime] P0 runtime tick 启动 (%.2fs)', Skill_State.runtime_tick_interval))
end

-- 退场：停 tick + 清空
function Skill_StopRuntime()
    if Skill_State.runtime_tick_id ~= 0 and Timer_Cancel ~= nil then
        Timer_Cancel(Skill_State.runtime_tick_id)
        Skill_State.runtime_tick_id = 0
    end
    if Buff_Clear ~= nil then Buff_Clear() end
    if SkillActive_Clear ~= nil then SkillActive_Clear() end
end

if Skill_State._p1_5_loaded ~= true then
    Skill_State._p1_5_loaded = true
    print('[skill_runtime] P1.5 Skill_Cast + 13 handler + buff_runtime + scheduler 已加载')
end
