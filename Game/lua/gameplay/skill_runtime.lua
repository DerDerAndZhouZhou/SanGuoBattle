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
