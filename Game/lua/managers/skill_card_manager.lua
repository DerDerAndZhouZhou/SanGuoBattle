-- Game/lua/managers/skill_card_manager.lua
-- Phase 2.7 — 玩家可释放技能卡（Skill Card）
--
-- 职责：
--   - 维护 SkillCard_State.cards：{ {skill_id, count}, ... }
--   - SkillCard_Init() 每波 / 战斗开始清空
--   - SkillCard_Add(skill_id, n) 加卡（rogue 奖励发放调）
--   - SkillCard_GetAll() 返回当前持有列表（UI poll）
--   - SkillCard_Cast(skill_id, target_row, target_col) 释放一张
--       按 skill.cast_target 判断 cell / none，调既有 Skill_Run* 接口；
--       若运行时未就位 → 退化为发事件，等待 attack_logic 实现接管。
--
-- 命名约定（CLAUDE.md §6）：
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

    -- 查 skill.txt 取 cast_target
    local row = nil
    if CS ~= nil and CS.HeroDefense ~= nil and CS.HeroDefense.Config ~= nil then
        row = CS.HeroDefense.Config.ConfigBridge.GetTableInfo("skill", "id", tostring(skill_id))
    end
    local target = row and Row_GetInt(row, "cast_target", 0) or 0   -- 0=tNone 1=tCell 2=tEnemy

    -- 调既有运行时（如果存在），不存在则发事件等业务接管
    local handled = false
    if target == 1 then
        if Skill_RunAtCell ~= nil then
            Skill_RunAtCell(skill_id, target_row or 0, target_col or 0)
            handled = true
        end
    else
        if Skill_RunGlobal ~= nil then
            Skill_RunGlobal(skill_id)
            handled = true
        end
    end
    if not handled then
        -- 退化：发事件 + 简化兜底（9003 救援令 → 营帐 +50% maxhp）
        if Event_Emit ~= nil then
            Event_Emit("SkillCardCastFallback", skill_id, target, target_row or 0, target_col or 0)
        end
        if skill_id == 9003 and Camp_State ~= nil then
            local heal = math.floor((Camp_State.max_hp or 300) * 0.5)
            Camp_State.hp = math.min((Camp_State.hp or 0) + heal, Camp_State.max_hp or 300)
            if Event_Emit ~= nil then
                Event_Emit("CampHpChanged", Camp_State.hp, Camp_State.max_hp)
            end
            print(string.format("[skill_card] fallback heal: camp.hp → %d/%d", Camp_State.hp, Camp_State.max_hp))
        end
        if skill_id == 9001 and Event_Emit ~= nil then
            -- 复用既有 buff 通道（rogue buff 中 freeze_all_enemies 已在 attack/enemy 端 listen）
            Event_Emit("FreezeAllEnemies", 2.0)
            print("[skill_card] fallback freeze all 2s")
        end
        if skill_id == 9002 and Event_Emit ~= nil then
            Event_Emit("ThunderAtCell", target_row or 0, target_col or 0, 1.5)
            print(string.format("[skill_card] fallback thunder at (%d,%d)", target_row or 0, target_col or 0))
        end
    end

    rec.count = rec.count - 1
    if Event_Emit ~= nil then Event_Emit("SkillCardCast", skill_id, target_row or 0, target_col or 0) end
    print(string.format("[skill_card] cast id=%d target=%d remain=%d", skill_id, target, rec.count))
    return true
end

-- ============ 测试便利（Editor / execute_code 调用）============

function SkillCard_TestGrant(skill_id)
    return SkillCard_Add(skill_id or 9003, 1)
end

print("[skill_card_manager] loaded")
