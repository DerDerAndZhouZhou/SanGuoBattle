-- Game/lua/module/economy/synergy_manager.lua
-- Phase4 (2026-06-01) — 计数式羁绊（trait_synergy.tab）
--
-- 凑够 N 个同标签(faction / troop_type)的玩家武将 → 全队 buff。与 bond(指定集合羁绊) 并存互补。
-- 数据: trait_synergy.tab (trait_id/name/tag_field/tag_value/break_n/effect/value)
-- 触发: unit_logic Unit_Spawn / Unit_Destroy 调 Synergy_Recalc（与 Bond_CheckActivate 并列，事件驱动不每帧）
-- 消费: attack_logic 取 Synergy_GetBuffs().atk_pct（与 bond atk_pct 加法叠加）
--
-- 枚举坑：npc.troop_type 是 Enum 列→存 int；trait_synergy.tag_value 是 string(如 "ttCavalry")。
--   故 Init 时把 troop_type 类 def 的 tag_value 名 → int（查全局 TROOP_TYPE）；unit 存 troop_type int 对齐。
--   faction 是 string 列，直接字符串比较。
--
-- AGENTS §6: 全局 Synergy_* + Synergy_State 幂等 table

Synergy_State = Synergy_State or {
    ready = false,
    defs  = nil,
    buffs = { atk_pct = 0.0, hp_pct = 0.0, atk_spd_pct = 0.0, skill_cd_pct = 0.0 },
}

-- ============ 初始化（main.lua 在 Bond_Init 后调一次）============

function Synergy_Init()
    Synergy_State.defs = {}
    Synergy_State.buffs = { atk_pct = 0.0, hp_pct = 0.0, atk_spd_pct = 0.0, skill_cd_pct = 0.0 }
    local Bridge = CS and CS.HeroDefense and CS.HeroDefense.Config and CS.HeroDefense.Config.ConfigBridge
    if Bridge == nil then
        Synergy_State.ready = true; print("[synergy] init skip: ConfigBridge 不可达"); return
    end
    local rows = Bridge.GetTableList("trait_synergy")
    if rows == nil then
        Synergy_State.ready = true; print("[synergy] init skip: trait_synergy 未加载"); return
    end
    for i = 0, rows.Count - 1 do
        local row = rows[i]
        local tid = Row_GetInt(row, "trait_id", 0)
        if tid > 0 then
            local tag_field = Row_GetString(row, "tag_field", "faction")
            local tag_value = Row_GetString(row, "tag_value", "")
            -- troop_type 标签：name → int（对齐 unit 存的 enum int）
            local tag_key = tag_value
            if tag_field == "troop_type" and _G.TROOP_TYPE ~= nil and _G.TROOP_TYPE[tag_value] ~= nil then
                tag_key = _G.TROOP_TYPE[tag_value]
            end
            table.insert(Synergy_State.defs, {
                trait_id  = tid,
                name      = Row_GetString(row, "name", ""),
                tag_field = tag_field,
                tag_key   = tag_key,
                break_n   = Row_GetInt(row, "break_n", 3),
                effect    = Row_GetString(row, "effect", "eAtkPct"),
                value     = Row_GetFloat(row, "value", 0.0),
            })
        end
    end
    Synergy_State.ready = true
    print(string.format("[synergy] init done, traits_loaded=%d", #Synergy_State.defs))
end

-- ============ 触发：扫场上玩家武将 → 计数 → 激活 → 汇总 buff ============

function Synergy_Recalc()
    if not Synergy_State.ready or not Synergy_State.defs then return end
    -- 统计场上玩家武将各 tag 计数（仅玩家武将：非建筑、非中立/怪、未死）
    local cnt = { faction = {}, troop_type = {} }
    if Unit_GetAllOnField ~= nil then
        for _, u in ipairs(Unit_GetAllOnField()) do
            if u and u.is_building ~= true and u.faction and u.faction ~= "neutral" and u.state ~= "die" then
                local f = u.faction
                cnt.faction[f] = (cnt.faction[f] or 0) + 1
                local t = u.troop_type or 0
                cnt.troop_type[t] = (cnt.troop_type[t] or 0) + 1
            end
        end
    end
    -- 取高式聚合（v2 批3 切片3e 拍板#1）：同一 (tag_field, tag_value) 多档，
    -- 只生效「满足的最高 break_n 那一档」，不叠加（骑4张→只 trait2 +0.16，不是 +0.08+0.16）。
    -- 先按 (tag_field, tag_key) 分组，每组选 n>=break_n 中 break_n 最大的 def，只取它的 value。
    local best = {}  -- key = tag_field.."#"..tostring(tag_key) → 满足的最高档 def
    for _, d in ipairs(Synergy_State.defs) do
        local pool = cnt[d.tag_field]
        local n = (pool and pool[d.tag_key]) or 0
        if n >= d.break_n then
            local gk = d.tag_field .. "#" .. tostring(d.tag_key)
            local cur = best[gk]
            if cur == nil or d.break_n > cur.break_n then
                best[gk] = d
            end
        end
    end
    local atk, hp, spd, cd = 0.0, 0.0, 0.0, 0.0
    local active = {}
    for _, d in pairs(best) do
        active[#active + 1] = d.name
        if     d.effect == "eAtkPct"     then atk = atk + d.value
        elseif d.effect == "eHpPct"      then hp  = hp  + d.value
        elseif d.effect == "eAtkSpdPct"  then spd = spd + d.value
        elseif d.effect == "eSkillCdPct" then cd  = cd  + d.value
        end
    end
    Synergy_State.buffs.atk_pct      = atk
    Synergy_State.buffs.hp_pct       = hp
    Synergy_State.buffs.atk_spd_pct  = spd
    Synergy_State.buffs.skill_cd_pct = cd
    if #active > 0 then
        print(string.format("[synergy] active=%s atk_pct=%.2f cd_pct=%.2f", table.concat(active, "/"), atk, cd))
    end
end

-- ============ 查询（消费端）============

function Synergy_GetBuffs() return Synergy_State.buffs end

function Synergy_ResetAll()
    Synergy_State.buffs = { atk_pct = 0.0, hp_pct = 0.0, atk_spd_pct = 0.0, skill_cd_pct = 0.0 }
end

if Synergy_State._loaded ~= true then
    Synergy_State._loaded = true
    print("[synergy_manager] loaded")
end

