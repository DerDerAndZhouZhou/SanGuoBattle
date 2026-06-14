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
            skill_id      = skill_id,
            srow          = srow,
            eids          = eids,
            target_hint   = target_hint,
            landing_row   = (target_hint and target_hint.row) or (caster and caster.row) or 0,
            landing_col   = (target_hint and target_hint.col) or (caster and caster.col) or 0,
            primary_target = target_hint and target_hint.enemy_handle or 0,
            aim_type      = (Row_GetInt and Row_GetInt(srow, "aim_type", 2)) or 2,
            projectile_key = (Row_GetString and Row_GetString(srow, "projectile_key", "")) or "",
            targets       = {},
        }
        -- 批2 五段式：[2]起手 —— 选落点/目标快照 + 进施法态 + 播 cast_anim/cast_vfx/预警圈，
        -- 排 cast_time 后 [3]投放（Skill_OnCastRelease）。无施法者(技能卡)直接结算（无前摇）。
        return Skill_BeginCast(ctx)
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

-- ============================================================================
-- 批3 3c (2026-06-14) — 四触发钩子 on_deploy / on_attack / on_kill / on_dmg_taken
--   接线点：unit_logic.Unit_Spawn 末尾(on_deploy) / attack_logic 命中后(on_attack/on_kill) / Unit_TakeDamage(on_dmg_taken)
--   公因子 Skill_DispatchTrigger：遍历 skill_ids → 按 trigger 过滤 → trigger_param cd/every_n 节流 → Skill_Cast + metric。
--   节流状态挂 unit.trigger_state[skill_id]（随单位 GC）：cd 型存「下次可触发时间戳」；every_n 型存「命中计数」。
--   判定顺序（架构稿 §A.5）天然满足：on_attack/on_kill 在普攻命中后；on_dmg_taken 在受击函数内；on_deploy 在 spawn 末尾。
-- ============================================================================

-- trigger_param cd 解析（与 scheduler:48 同口径）：{"cd":N}
local function _Skill_ParseTriggerCd(param_raw)
    return tonumber(string.match(tostring(param_raw or "{}"), '"cd"%s*:%s*([%d%.]+)'))
end

-- trigger_param every_n 解析（on_attack 命中计数门控）：{"every_n":N}
local function _Skill_ParseTriggerEveryN(param_raw)
    return tonumber(string.match(tostring(param_raw or "{}"), '"every_n"%s*:%s*([%d]+)'))
end

-- 公因子：按 want_trigger 派发该单位匹配的触发技。
--   want_trigger: "on_deploy" / "on_attack" / "on_kill" / "on_dmg_taken"
--   节流：on_attack 用 every_n（默认1=每击）；on_kill 无节流（每次致死）；on_deploy/on_dmg_taken 用 cd（无 cd=不节流/永续型一次性放行）。
function Skill_DispatchTrigger(caster_handle, skill_ids, want_trigger)
    if caster_handle == nil or caster_handle == 0 then return end
    if skill_ids == nil then return end
    local unit = (Unit_GetByHandle ~= nil) and Unit_GetByHandle(caster_handle) or nil
    if unit == nil then return end
    unit.trigger_state = unit.trigger_state or {}
    local now = (Battle_GetGameTime and Battle_GetGameTime()) or 0

    for _, sid in ipairs(skill_ids) do
        local srow = Skill_GetRow and Skill_GetRow(sid) or nil
        if srow ~= nil then
            local trigger = (Row_GetString and Row_GetString(srow, "trigger", "")) or ""
            if trigger == want_trigger then
                local param_raw = (Row_GetString and Row_GetString(srow, "trigger_param", "{}")) or "{}"
                local fire = true

                if want_trigger == "on_attack" then
                    -- every_n 命中计数门控（默认 1 = 每击触发）
                    local n = _Skill_ParseTriggerEveryN(param_raw) or 1
                    if n < 1 then n = 1 end
                    local cnt = (unit.trigger_state[sid] or 0) + 1
                    unit.trigger_state[sid] = cnt
                    fire = (cnt % n == 0)
                elseif want_trigger == "on_kill" then
                    -- 无节流：每次致死都尝试触发
                    fire = true
                else
                    -- on_deploy / on_dmg_taken：cd 型内置冷却（保命型/爆发窗型）；无 cd = 不节流（永续型一次放行）
                    local cd = _Skill_ParseTriggerCd(param_raw)
                    if cd ~= nil and cd > 0 then
                        local next_ok = unit.trigger_state[sid] or 0
                        if now < next_ok then
                            fire = false
                        else
                            unit.trigger_state[sid] = now + cd
                        end
                    end
                end

                if fire and Skill_Cast ~= nil then
                    local ok, started = pcall(Skill_Cast, caster_handle, sid, nil)
                    if not ok then
                        print(string.format("[skill_trigger] %s Skill_Cast err unit=%s skill=%s err=%s",
                            want_trigger, tostring(caster_handle), tostring(sid), tostring(started)))
                    elseif started == true and Metric_OnSkillCast ~= nil then
                        Metric_OnSkillCast(sid)
                    end
                end
            end
        end
    end
end

-- [A.1] 落子生效（仅「从背包部署」触发；unit_logic.Unit_Spawn 末尾 from_stash==true 时调）
function Skill_OnDeploy(caster_handle, skill_ids)
    Skill_DispatchTrigger(caster_handle, skill_ids, "on_deploy")
end

-- [A.2] 追击战法（普攻命中后；attack_logic.Attack_OnHostHitHook 调）
function Skill_OnAttackHit(caster_handle)
    local unit = (Unit_GetByHandle ~= nil) and Unit_GetByHandle(caster_handle) or nil
    if unit == nil then return end
    Skill_DispatchTrigger(caster_handle, unit.skill_ids, "on_attack")
end

-- [A.3] 击杀触发（普攻致死帧；attack_logic.Attack_ApplyDamageWithSnap 调）
function Skill_OnKill(caster_handle)
    local unit = (Unit_GetByHandle ~= nil) and Unit_GetByHandle(caster_handle) or nil
    if unit == nil then return end
    Skill_DispatchTrigger(caster_handle, unit.skill_ids, "on_kill")
end

-- [A.4] 受击战法（受击且存活；unit_logic.Unit_TakeDamage 调）
function Skill_OnDmgTaken(caster_handle)
    local unit = (Unit_GetByHandle ~= nil) and Unit_GetByHandle(caster_handle) or nil
    if unit == nil then return end
    Skill_DispatchTrigger(caster_handle, unit.skill_ids, "on_dmg_taken")
end

-- ============================================================================
-- 批2 (2026-06-14) — 主动技能五段式时序
--   [1]触发  scheduler/on_hit 调 Skill_Cast → Skill_BeginCast
--   [2]起手  Skill_BeginCast：预选目标/落点快照 + 进施法态 cast_state + 播 cast_anim/cast_vfx/预警圈
--             → Timer_After(cast_time, Skill_OnCastRelease)
--   [3]投放  Skill_OnCastRelease：清前摇态/预警圈 → projectile_key 空则直接结算；非空则 spawn 投射物
--   [4]命中  Skill_RunEffectIds（直接）/ Skill_TryResolveProjectile（投射物命中）→ 每 effect 按 delay 错峰结算
--   [5]余韵  delay 到点的 handler 内播 hit_vfx（hit_vfx 在各 handler 自带；本期复用现有 print/Feedback）
-- aim_type(Enum_TARGET_TYPE)：ttAroundCenter(1)/ttAreaAtEnemy(4)/ttLineToEnemy(5)=落点型 → 播预警圈；
--   ttNearestEnemy(2)/ttTrackingEnemy(3)=单体型 → 快照最近敌人格为落点；其余(ttSelf/ttAll*)=以施法者为中心。
-- cast_state 状态机字段：{ skill_id, t_end, landing_row, landing_col, primary_target, ring_id }
-- ============================================================================

-- 落点型 aim_type（需播落地预警圈）
local _AIM_LANDING = { [1] = true, [4] = true, [5] = true }
-- 单体型 aim_type（锁最近敌人）
local _AIM_SINGLE  = { [2] = true, [3] = true }

-- 按 aim_type 预选落点 cell（返回 row, col, primary_enemy_handle）
function Skill_ResolveAim(ctx)
    local caster = ctx.caster
    local crow = (caster and caster.row) or ctx.landing_row or 0
    local ccol = (caster and caster.col) or ctx.landing_col or 0
    -- target_hint 已带落点（玩家手放卡）→ 直接用
    if ctx.target_hint ~= nil and ctx.target_hint.row ~= nil then
        return ctx.target_hint.row, ctx.target_hint.col, ctx.target_hint.enemy_handle or 0
    end
    local aim = ctx.aim_type or 2
    -- 单体型 / 落点型(ttAreaAtEnemy/ttLineToEnemy)：取离施法者最近的存活敌人格当落点
    if _AIM_SINGLE[aim] or aim == 4 or aim == 5 then
        local best, bestd, brow, bcol = 0, nil, crow, ccol
        if Enemy_GetAllAlive ~= nil then
            for _, e in ipairs(Enemy_GetAllAlive()) do
                local dr = (e.row or 0) - crow
                local dc = (e.col or 0) - ccol
                local d = dr * dr + dc * dc
                if bestd == nil or d < bestd then bestd, best, brow, bcol = d, e.handle, e.row or crow, e.col or ccol end
            end
        end
        return brow, bcol, best
    end
    -- ttAroundCenter / ttSelf / ttAll* → 以施法者为中心
    return crow, ccol, 0
end

-- 按 aim_type 判断当前是否有合法目标（scheduler 前置检查 + Skill_BeginCast 复验共用）
function Skill_HasValidTarget(caster_handle, srow)
    local aim = (Row_GetInt and Row_GetInt(srow, "aim_type", 2)) or 2
    -- ttSelf(0)/ttAllAllies(9)/ttLowestHpAlly(8)/ttAroundCenter(1) 友方或自身系 → 恒有目标（施法者自己）
    if aim == 0 or aim == 1 or aim == 8 or aim == 9 then return true end
    -- 敌方系（2/3/4/5/6/7）→ 需要场上有存活敌人
    if Enemy_GetAllAlive == nil then return false end
    local list = Enemy_GetAllAlive()
    return list ~= nil and #list > 0
end

-- [2] 起手：进施法态 + 播 cast_anim / cast_vfx / 落点预警圈，排 cast_time 后投放。
function Skill_BeginCast(ctx)
    local caster = ctx.caster
    -- 无施法者（技能卡，caster_handle=0）→ 无前摇，直接结算（保持旧技能卡行为）
    if caster == nil then
        Skill_RunEffectIds(ctx.eids, ctx)
        return true
    end
    local srow = ctx.srow
    local now = (Battle_GetGameTime and Battle_GetGameTime()) or 0
    local cast_time = (Row_GetFloat and Row_GetFloat(srow, "cast_time", 0.4)) or 0.4

    -- 预选落点 / 锁主目标（前摇期间敌人会移动；快照落点 = 起手那一刻）
    local lrow, lcol, primary = Skill_ResolveAim(ctx)
    ctx.landing_row    = lrow
    ctx.landing_col    = lcol
    ctx.primary_target = primary

    -- 进施法态（attack_logic 跳过普攻、drag 拒绝拖拽、scheduler 互斥）
    caster.cast_state = {
        skill_id      = ctx.skill_id,
        t_end         = now + cast_time,
        landing_row   = lrow,
        landing_col   = lcol,
        primary_target = primary,
        ring_id       = nil,
    }

    -- 播施法动画（无 cast 帧时引擎回退 attack/idle，照调）+ 起手特效（cast_vfx，时长=cast_time）
    if Battle_PlayAnim ~= nil and caster.handle ~= nil then
        local mult = (Attack_AtkSpdBuffMul ~= nil) and Attack_AtkSpdBuffMul(caster) or 1.0
        Battle_PlayAnim(caster.handle, "cast", mult)
    end
    local cast_vfx = (Row_GetString and Row_GetString(srow, "cast_vfx", "")) or ""
    if cast_vfx ~= "" and VFX_PlayOnUnit ~= nil and caster.handle ~= nil then
        VFX_PlayOnUnit(caster.handle, cast_vfx, cast_time)   -- 第3参 durationOverride=cast_time
    end

    -- 落点型 aim → 播落地预警圈（无独立 warn_vfx 列 → 复用 cast_vfx 定点；待配置专用预警 art）
    if (_AIM_LANDING[ctx.aim_type or 2]) and cast_vfx ~= "" and VFX_Play ~= nil and Battle_CellToWorldX ~= nil then
        local wx = Battle_CellToWorldX(lrow, lcol)
        local wy = Battle_CellToWorldY(lrow, lcol)
        local ring = VFX_Play(cast_vfx, wx, wy, cast_time)
        if ring ~= nil and ring ~= 0 then caster.cast_state.ring_id = ring end
    end

    -- 排 [3] 投放（cast_time 后）
    if Timer_After ~= nil then
        Timer_After(cast_time, function() Skill_OnCastRelease(ctx) end)
    else
        Skill_OnCastRelease(ctx)   -- 无 timer 兜底：退化为即时
    end
    return true
end

-- 清施法态 + 停预警圈（die/收回/正常投放 共用）。ring 用 VFX_StopById 定点清。
function Skill_ClearCastState(caster)
    if caster == nil or caster.cast_state == nil then return end
    local ring = caster.cast_state.ring_id
    if ring ~= nil and ring ~= 0 and VFX_StopById ~= nil then VFX_StopById(ring) end
    caster.cast_state = nil
end

-- 外部取消施法（unit_logic 死亡/销毁调）：清前摇态 + 停预警圈（CD 不退还，投放 timer 到点会复验空跑）
function Skill_CancelCast(caster)
    Skill_ClearCastState(caster)
end

-- [3] 投放：cast_time 到点。施法者已死/已收回 → 全取消（CD 不退还）。
--   projectile_key 空 → 直接结算 [4]；非空 → 按 aim_type spawn 投射物，命中走 Skill_TryResolveProjectile。
function Skill_OnCastRelease(ctx)
    local caster = ctx.caster
    -- 复验：施法者已死 / 已被销毁（handle 失效）→ 取消（清掉可能残留的 ring）
    local live = (Unit_GetByHandle ~= nil and ctx.caster_handle ~= nil and ctx.caster_handle ~= 0)
        and Unit_GetByHandle(ctx.caster_handle) or nil
    if caster == nil or live == nil or live ~= caster
        or caster.state == "die" or (caster.hp ~= nil and caster.hp <= 0) then
        if caster ~= nil then Skill_ClearCastState(caster) end
        return
    end

    -- 前摇结束：清施法态 + 停预警圈（落点即将命中）
    Skill_ClearCastState(caster)

    local pkey = ctx.projectile_key or ""
    if pkey == "" then
        -- 无投射物（瞬发技能）→ 直接命中结算 [4]
        Skill_RunEffectIds(ctx.eids, ctx)
        return
    end

    -- 有投射物：按 aim_type 三模式 spawn → ctx 入 projectile_ctx，命中由 Battle_OnProjectileHit → Skill_TryResolveProjectile 取
    local proj_h = Skill_SpawnProjectileForCast(caster, ctx, pkey)
    if proj_h == nil or proj_h == 0 then
        -- spawn 失败兜底：同帧结算（不丢这次技能伤害）
        Skill_RunEffectIds(ctx.eids, ctx)
        return
    end
    Skill_State.projectile_ctx[proj_h] = ctx
end

-- 按 aim_type 选投射物模式：
--   ttAreaAtEnemy(4)/ttAroundCenter(1) 落点型 → ToCell（飞到落点格，落地结算）
--   ttLineToEnemy(5) → LineStop（直线第一个挡住）
--   ttNearestEnemy(2)/ttTrackingEnemy(3) 单体型 → Tracking（追踪锁定目标）
--   其它 → 优先 Tracking(有 primary) 否则 ToCell
function Skill_SpawnProjectileForCast(caster, ctx, pkey)
    local aim = ctx.aim_type or 2
    local speed = 8
    if Attack_GameConfigFloat ~= nil then speed = Attack_GameConfigFloat("proj_speed_default", 8) end
    local ch = caster.handle

    if aim == 5 and Battle_SpawnProjectileLineStop ~= nil and Battle_CellToWorldX ~= nil then
        -- 直线：自身 → 落点列方向（沿 +X，与 attack_logic 连弩同口径）
        local x0 = Battle_CellToWorldX(caster.row, caster.col)
        local dist = math.abs(Battle_CellToWorldX(caster.row, ctx.landing_col) - x0)
        if dist <= 0 then dist = 1 end
        local width = math.abs(Battle_CellToWorldY((caster.row or 1) + 1, caster.col)
                              - Battle_CellToWorldY(caster.row, caster.col))
        return Battle_SpawnProjectileLineStop(ch, 1, 0, dist, width, pkey, speed)
    end

    if (aim == 2 or aim == 3) and ctx.primary_target ~= nil and ctx.primary_target ~= 0
       and Battle_SpawnProjectileTracking ~= nil then
        -- 单体追踪锁定目标
        return Battle_SpawnProjectileTracking(ch, ctx.primary_target, pkey, speed)
    end

    -- 落点型 / 兜底：飞到落点格
    if Battle_SpawnProjectileToCell ~= nil then
        return Battle_SpawnProjectileToCell(ch, ctx.landing_row, ctx.landing_col, pkey, speed)
    end
    -- 还有追踪可用就用追踪
    if ctx.primary_target ~= nil and ctx.primary_target ~= 0 and Battle_SpawnProjectileTracking ~= nil then
        return Battle_SpawnProjectileTracking(ch, ctx.primary_target, pkey, speed)
    end
    return nil
end

-- [4] 投射物命中单入口：attack_logic Battle_OnProjectileHit 末尾未命中普攻 stash 时调本函数。
-- 命中 → 取 ctx + 走 RunEffectIds（含 delay 错峰）+ 清 ctx，返回 true；无则 false（不破普攻协议）。
function Skill_TryResolveProjectile(proj_handle)
    if Skill_State == nil or Skill_State.projectile_ctx == nil then return false end
    local ctx = Skill_State.projectile_ctx[proj_handle]
    if ctx == nil then return false end
    Skill_State.projectile_ctx[proj_handle] = nil
    Skill_RunEffectIds(ctx.eids, ctx)
    return true
end

-- 单 effect 结算（target 选择 + handler 调）—— 命中帧/延迟到点都走此函数，
-- 守方实判（目标存活/范围）在调用此刻发生（delay>0 时 = 延迟到点，目标此刻死则该 effect 落空，不报错）。
function Skill_RunOneEffect(erow, etype, ctx)
    local handler = SkillEffect_Handlers and SkillEffect_Handlers[etype] or nil
    if handler == nil then
        print(string.format("[skill_effect] no handler for etype=%s", tostring(etype)))
        return
    end
    -- 按 erow.target_type/range/count 选目标 → ctx.targets（在结算此刻取 = 守方现值）
    ctx.targets = Skill_SelectTargets(erow, ctx)
    local ok, err = pcall(handler, erow, ctx)
    if not ok then
        print(string.format("[skill_effect] handler err etype=%s err=%s", tostring(etype), tostring(err)))
    end
end

-- 遍历 effect_ids 按顺序派发（[4]命中结算；每 effect 按 delay 错峰到点结算 [5]余韵）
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
                -- 批2：delay 错峰 —— delay<=0 同帧；delay>0 延迟到点再选目标+结算（对齐 AOE 爆点帧）
                local delay = (Row_GetFloat and Row_GetFloat(erow, "delay", 0)) or 0
                if delay <= 0 then
                    Skill_RunOneEffect(erow, etype, ctx)
                elseif Timer_After ~= nil then
                    Timer_After(delay, function() Skill_RunOneEffect(erow, etype, ctx) end)
                else
                    Skill_RunOneEffect(erow, etype, ctx)   -- 无 timer 兜底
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
    if Enemy_TakeDamage == nil or dmg <= 0 then return end
    local caster = ctx.caster
    -- 批3 D：tick>0 && duration>0 → 改挂 DOT buff（每 tick 秒结算 dmg，dmg=每跳伤害非总额）；否则一次性（现状）。
    local dur  = (Row_GetFloat and Row_GetFloat(erow, "duration", 0)) or 0
    local tick = (Row_GetFloat and Row_GetFloat(erow, "tick", 0)) or 0
    if tick > 0 and dur > 0 then
        -- Buff_OnTick etDamage(1) 分支每跳调 Enemy_TakeDamage(handle, value, false)。
        -- 注：DOT 每跳走裸 Enemy_TakeDamage 无 caster 上下文 → 不计 skill_dmg_share metric（MVP 取舍，架构稿 D.2-5）。
        print(string.format("[fx:Damage] DOT dmg/tick=%d dur=%.1f tick=%.1f targets=%d", dmg, dur, tick, #(ctx.targets or {})))
        for _, h in ipairs(ctx.targets or {}) do
            Buff_Add(h, 1, dmg, dur, nil, tick, "fx:DamageDOT")
        end
        return
    end
    print(string.format("[fx:Damage] dmg=%d (x%.2f atk) targets=%d", dmg, mul, #(ctx.targets or {})))
    -- v2 批2 metric: 技能伤害结算 → DamageStats_OnDamage is_skill=true（按 caster card_id 累 skill_dmg_share）
    for _, h in ipairs(ctx.targets or {}) do
        Enemy_TakeDamage(h, dmg, false)
        if caster ~= nil and DamageStats_OnDamage ~= nil and caster.handle ~= nil then
            DamageStats_OnDamage(caster.handle, caster.npc_id, caster.lv, dmg, true)
        end
    end
end

function SkillEffect_Heal(erow, ctx)
    -- v2 批2 (2026-06-14)：value = 受体 max_hp 百分比（小数，如 0.03=3%）；按每个 target 自身 max_hp 结算。
    --   duration>0 → HOT（每 tick 秒回，tick 列；Buff_OnTick etHeal 调 Unit_Heal）；=0 → 一次性回友军。
    local mul = (Row_GetFloat and Row_GetFloat(erow, "value", 0)) or 0
    local dur = (Row_GetFloat and Row_GetFloat(erow, "duration", 0)) or 0
    local tick = (Row_GetFloat and Row_GetFloat(erow, "tick", 0)) or 0
    if tick <= 0 then tick = 1.0 end   -- HOT 结算间隔兜底 1s（tick=0 数据 → 默认每秒）
    local targets = ctx.targets or {}
    print(string.format("[fx:Heal] %.0f%% maxhp dur=%.1f tick=%.1f targets=%d", mul * 100, dur, tick, #targets))
    if mul <= 0 then return end
    if #targets == 0 then
        if Camp_Heal ~= nil then Camp_Heal(math.floor(SKILL_BASE_DMG * mul)) end   -- 无友军目标兜底营帐（无 max_hp 时用基准）
        return
    end
    for _, h in ipairs(targets) do
        local cm = (h and (h.max_hp or h.maxhp)) or SKILL_BASE_DMG   -- 受体 max_hp，守卫 nil
        local heal = math.floor(cm * mul)
        if heal <= 0 then
            -- skip：无效目标
        elseif dur > 0 then
            Buff_Add(h, 2, heal, dur, nil, tick, "fx:HealHOT")   -- HOT：tick_interval=tick 列，etHeal=2
        elseif Unit_Heal ~= nil then
            Unit_Heal(h, heal)
        end
    end
end

-- ============ 批3 3f：boss 控制抗性 ============
-- GameConfig.boss_cc_resist（缺省 0.5）：boss/megaboss 控制时长 ×(1-resist)、击退格 floor×(1-resist)。缓存（模式同 Skill_GetDmgPctForTier）。
function Skill_BossCcResist()
    if Skill_State == nil then Skill_State = {} end
    if Skill_State._boss_cc_resist ~= nil then return Skill_State._boss_cc_resist end
    local r = 0.5
    local Bridge = CS and CS.HeroDefense and CS.HeroDefense.Config and CS.HeroDefense.Config.ConfigBridge
    if Bridge ~= nil and Row_GetFloat ~= nil then
        local row = Bridge.GetTableInfo("GameConfig", "key", "boss_cc_resist")
        if row ~= nil then r = Row_GetFloat(row, "value", 0.5) end
    end
    Skill_State._boss_cc_resist = r
    return r
end

-- 目标 handle 是否 boss（boss/megaboss 享控制抗性）。非敌人 handle（Enemy_GetByHandle 返 nil）→ false。
-- monster_type 是 Enum_MONSTER_TYPE → 运行时 Enemy_RowGetString 返回「int 的字符串形式」("4"/"12")；
--   用 tonumber 归一（mtBoss=4 / mtMegaBoss=12），同时兼容字符串名形式以防其他 spawn 路径。
function Skill_IsBossHandle(h)
    if Enemy_GetByHandle == nil then return false end
    local e = Enemy_GetByHandle(h)
    if e == nil then return false end
    local mt = e.monster_type
    local n = tonumber(mt)
    return n == 4 or n == 12 or mt == "mtBoss" or mt == "mtMegaBoss"
end

-- duration 型 CC（stun/slow/root/disarm/silence）按 boss 抗性折时长
function Skill_BossCcDur(h, dur)
    if Skill_IsBossHandle(h) then return dur * (1 - Skill_BossCcResist()) end
    return dur
end

function SkillEffect_Knockback(erow, ctx)
    local cells = (Row_GetFloat and Row_GetFloat(erow, "value", 0)) or 0
    if Battle_KnockbackEnemy == nil then print(string.format("[fx:Knockback] cells=%.0f (no API)", cells)); return end
    for _, h in ipairs(ctx.targets or {}) do
        local c = cells
        -- 批3 3f：boss 击退格数 floor×(1-resist)，0 则不推（撞停语义，§H 拍板#4）
        if Skill_IsBossHandle(h) then c = math.floor(cells * (1 - Skill_BossCcResist())) end
        if c > 0 then Battle_KnockbackEnemy(h, c) end
    end
end

function SkillEffect_Slow(erow, ctx)
    local val = (Row_GetFloat and Row_GetFloat(erow, "value", 0)) or 0
    local dur = (Row_GetFloat and Row_GetFloat(erow, "duration", 0)) or 0
    print(string.format("[fx:Slow] val=%.2f dur=%.1f", val, dur))
    -- 走 Buff_Add 挂减速 buff（rollback=恢复 speed）
    for _, h in ipairs(ctx.targets or {}) do
        if Battle_SetEnemySpeed ~= nil then
            local d = Skill_BossCcDur(h, dur)   -- 批3 3f boss 折时长
            if d > 0 then
                local original = 1.0  -- TODO: 查原速
                Battle_SetEnemySpeed(h, original * (1 - val))
                Buff_Add(h, 4, val, d, function() Battle_SetEnemySpeed(h, original) end, 0, "fx:Slow")
            end
        end
    end
end

function SkillEffect_Stun(erow, ctx)
    local dur0 = math.min((Row_GetFloat and Row_GetFloat(erow, "duration", 0)) or 0, 2.5)  -- 硬控帽 2.5s
    print(string.format("[fx:Stun] dur=%.1f", dur0))
    for _, h in ipairs(ctx.targets or {}) do
        if Battle_SetEnemySpeed ~= nil then
            local d = Skill_BossCcDur(h, dur0)   -- 批3 3f boss 折时长（帽后再折，d>0 守卫防全抗时无 rollback 冻死）
            if d > 0 then
                Battle_SetEnemySpeed(h, 0)
                Buff_Add(h, 5, 0, d, function() if Battle_SetEnemySpeed then Battle_SetEnemySpeed(h, 1.0) end end, 0, "fx:Stun")
            end
        end
    end
end

function SkillEffect_Disarm(erow, ctx)
    local dur0 = math.min((Row_GetFloat and Row_GetFloat(erow, "duration", 0)) or 0, 2.5)
    print(string.format("[fx:Disarm] dur=%.1f", dur0))
    for _, h in ipairs(ctx.targets or {}) do
        local d = Skill_BossCcDur(h, dur0)
        if d > 0 then Buff_Add(h, 6, 0, d, nil, 0, "fx:Disarm") end
    end
end

function SkillEffect_Root(erow, ctx)
    local dur0 = math.min((Row_GetFloat and Row_GetFloat(erow, "duration", 0)) or 0, 2.5)
    print(string.format("[fx:Root] dur=%.1f", dur0))
    for _, h in ipairs(ctx.targets or {}) do
        if Battle_SetEnemySpeed ~= nil then
            local d = Skill_BossCcDur(h, dur0)
            if d > 0 then
                Battle_SetEnemySpeed(h, 0)
                Buff_Add(h, 7, 0, d, function() if Battle_SetEnemySpeed then Battle_SetEnemySpeed(h, 1.0) end end, 0, "fx:Root")
            end
        end
    end
end

function SkillEffect_Silence(erow, ctx)
    local dur0 = math.min((Row_GetFloat and Row_GetFloat(erow, "duration", 0)) or 0, 4.0)
    print(string.format("[fx:Silence] dur=%.1f", dur0))
    for _, h in ipairs(ctx.targets or {}) do
        local d = Skill_BossCcDur(h, dur0)
        if d > 0 then Buff_Add(h, 8, 0, d, nil, 0, "fx:Silence") end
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
    -- v2 批2 (2026-06-14)：value<1 视为受体 max_hp 百分比（按每个 target 自身 max_hp 结算，不贬值）；≥1 仍为裸 HP（向后兼容）
    print(string.format("[fx:Shield] %.0f%% maxhp dur=%.1f (val=%.2f)", (val < 1 and val * 100) or 0, dur, val))
    if Unit_AddShield == nil then return end
    for _, h in ipairs(ctx.targets or {}) do
        local hp = val
        if val > 0 and val < 1 then
            local cm = (h and (h.max_hp or h.maxhp)) or 0   -- 受体 max_hp，守卫 nil
            hp = math.floor(cm * val)
        end
        if hp > 0 then Unit_AddShield(h, hp, dur) end
    end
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
