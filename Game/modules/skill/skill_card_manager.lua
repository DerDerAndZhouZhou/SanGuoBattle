-- Game/lua/module/skill/skill_card_manager.lua
-- Phase 2.7 — 玩家可释放技能卡（Skill Card）
--
-- 职责：
--   - 维护 SkillCard_State.cards：{ {skill_id, count}, ... }
--   - SkillCard_Init() 每波 / 战斗开始清空
--   - SkillCard_Add(skill_id, n) 加卡（rogue 奖励发放调）
--   - SkillCard_GetAll() 返回当前持有列表（UI poll）
--   - SkillCard_Cast(skill_id, target_row, target_col) 释放一张
--       统一走 Skill_Cast(0, skill_id, hint)（v2 批4 退役 effect_json 旧路径）；
--       9003 营帐回血无 etype → Skill_Cast 返 false → 落硬编码 Camp 回血兜底。
--
-- 命名约定（AGENTS.md §6）：
--   - SkillCard_* 全局
--   - SkillCard_State 幂等

SkillCard_State = SkillCard_State or { cards = {} }

-- ============ 初始化（每波 Wave_Start / Battle_OnSceneReady 清零）============

function SkillCard_Init()
    SkillCard_State.cards = {}
    print("[skill_card] init (cleared)")
end

-- ============ 加卡 ============

function SkillCard_Add(skill_id, n)
    skill_id = tonumber(skill_id) or 0
    if skill_id <= 0 then return false end
    local add = tonumber(n) or 1
    local rec = nil
    for _, c in ipairs(SkillCard_State.cards) do
        if c.skill_id == skill_id then rec = c; break end
    end
    if rec == nil then
        table.insert(SkillCard_State.cards, { skill_id = skill_id, count = 0 })
        rec = SkillCard_State.cards[#SkillCard_State.cards]
    end
    rec.count = (rec.count or 0) + add
    if Event_Emit ~= nil then Event_Emit("SkillCardAdded", skill_id, add) end
    print(string.format("[skill_card] added id=%d +%d (total=%d)", skill_id, add, rec.count))
    return true
end

-- ============ 查询 ============

-- 返回 list-style：{ {skill_id, count, name, rarity, cast_target, description}, ... }
-- C# SkillCardController 每 0.5s poll；附加 name/desc 字段方便直接渲染（避免 Controller 拆配置表）
function SkillCard_GetAll()
    local list = {}
    for _, c in ipairs(SkillCard_State.cards) do
        if (c.count or 0) > 0 then
            local row = nil
            if CS ~= nil and CS.HeroDefense ~= nil and CS.HeroDefense.Config ~= nil then
                row = CS.HeroDefense.Config.ConfigBridge.GetTableInfo("skill", "id", tostring(c.skill_id))
            end
            local entry = {
                skill_id    = c.skill_id,
                count       = c.count,
                name        = row and Row_GetString(row, "name", "?")             or "?",
                cast_target = row and Row_GetInt(row, "cast_target", 0)            or 0,
                description = row and Row_GetString(row, "description", "")       or "",
            }
            list[#list + 1] = entry
        end
    end
    return list
end

function SkillCard_GetCount(skill_id)
    skill_id = tonumber(skill_id) or 0
    for _, c in ipairs(SkillCard_State.cards) do
        if c.skill_id == skill_id then return c.count or 0 end
    end
    return 0
end

-- ============ 释放 ============

-- 返回 bool：成功扣 1
function SkillCard_Cast(skill_id, target_row, target_col)
    skill_id = tonumber(skill_id) or 0
    if skill_id <= 0 then return false end
    local rec = nil
    for _, c in ipairs(SkillCard_State.cards) do
        if c.skill_id == skill_id and (c.count or 0) > 0 then rec = c; break end
    end
    if rec == nil then
        print(string.format("[skill_card] cast fail: no card for skill_id=%d", skill_id))
        return false
    end

    -- v2 批4 (2026-06-14)：统一走 Skill_Cast(caster_handle=0 技能卡无施法者, target_hint)。
    --   9001/9002 已迁 effect_ids(591/590) → Skill_Cast 返 true → handled，不走 fallback；
    --   9003 营帐回血无 etype → effect_ids 空 → Skill_Cast 返 false → 落硬编码 fallback。
    local handled = false
    if Skill_Cast ~= nil then
        local hint = (target_row and target_col) and { row = target_row, col = target_col } or nil
        local ok, started = pcall(Skill_Cast, 0, skill_id, hint)
        handled = (ok and started == true)
    end
    if not handled then
        -- 9003 救援令 → 营帐 +50% maxhp（营帐回血无对应 etype，保留硬编码兜底）
        if skill_id == 9003 and Camp_State ~= nil then
            local heal = math.floor((Camp_State.max_hp or 300) * 0.5)
            Camp_State.hp = math.min((Camp_State.hp or 0) + heal, Camp_State.max_hp or 300)
            if Event_Emit ~= nil then
                Event_Emit("CampHpChanged", Camp_State.hp, Camp_State.max_hp)
            end
            print(string.format("[skill_card] fallback heal: camp.hp → %d/%d", Camp_State.hp, Camp_State.max_hp))
        end
    end

    rec.count = rec.count - 1
    if Event_Emit ~= nil then Event_Emit("SkillCardCast", skill_id, target_row or 0, target_col or 0) end
    print(string.format("[skill_card] cast id=%d remain=%d", skill_id, rec.count))
    return true
end

-- ============ 测试便利（Editor / execute_code 调用）============

function SkillCard_TestGrant(skill_id)
    return SkillCard_Add(skill_id or 9003, 1)
end

print("[skill_card_manager] loaded")

