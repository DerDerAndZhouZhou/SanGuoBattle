-- Game/lua/managers/rogue_manager.lua
-- Agent D / Step 6-7 — 局内 levelup 3 选 1 popup
--
-- 规则（P1-4 接线 2026-05-18 / design §1 + tech §1，制作人裁决 A）：
--   - 每次 levelup → 弹 3 选 1 popup
--   - 倒计时 10s，超时默认选第一项
--   - 10 次/局上限（pick_count_max）
--   - 三选一抽卡来源 = 统一随机池 1003（Pool_Generate(1003, ctx) 抽 3 去重）
--     1003 池带营地等级 / 章节门控，产物可为 buff / skill_card / unit / gold / exp / diamond
--   - 裁决 A：取消 rarity 保底（1003 条目无 rarity 列，回查重抽无意义）
--   - 玩家选定 → Rogue_DispatchPoolReward 按 kind 分发应用
--
-- 命名约定：CLAUDE.md §6
-- Rogue_State 幂等 table

Rogue_State = Rogue_State or {
    ready             = false,
    pick_count        = 0,          -- 本局已弹 levelup 次数
    pick_count_max    = 10,
    timeout_sec       = 10.0,
    current_choices   = nil,        -- { card_a, card_b, card_c }（弹窗中），nil = 无 popup
    current_timer_id  = 0,
    picked_buff_ids   = {},         -- 本局已选 buff id 列表（统一随机池 1002 Formula_HasBuff 用）
}

-- ============ 初始化 ============

function Rogue_Init()
    Rogue_State.pick_count = 0
    Rogue_State.current_choices = nil
    Rogue_State.current_timer_id = 0
    Rogue_State.picked_buff_ids = {}
    Rogue_State.ready = true
    print("[rogue] init done (max " .. Rogue_State.pick_count_max .. " picks/battle, timeout " .. Rogue_State.timeout_sec .. "s, pool=1003)")
end

-- 稀有度 int → 名（buff.txt / npc.txt 的 Enum_RARITY 字段经 ConfigBridge 转 int）
local RARITY_INT_TO_NAME = { [1] = "rCommon", [2] = "rRare", [3] = "rEpic", [4] = "rLegend", [5] = "rMythic" }

-- ============ 配置访问 ============

function Rogue_RowGet(r, key, default_val)
    local v = Row_GetRaw(r, key)
    if v == nil then return default_val end
    return v
end

function Rogue_RowGetInt(r, key, default_val)
    local v = Rogue_RowGet(r, key, nil)
    if v == nil then return default_val end
    return math.floor(tonumber(tostring(v)) or default_val)
end

function Rogue_RowGetString(r, key, default_val)
    local v = Rogue_RowGet(r, key, nil)
    if v == nil then return default_val end
    return tostring(v)
end

function Rogue_IListToArray(ilist)
    local result = {}
    if ilist == nil then return result end
    if ilist.Count ~= nil then
        for i = 0, ilist.Count - 1 do
            result[#result + 1] = ilist[i]
        end
    else
        for _, v in ipairs(ilist) do
            result[#result + 1] = v
        end
    end
    return result
end

-- ============ 1003 池产物 → 三选一卡片 ============

-- 去重键：同 buff / 同 skill_card / 同 unit / 同数值类不在一次三选一里重复
function Rogue_ProductKey(r)
    if r == nil then return "nil" end
    if r.kind == "buff" then return "buff:" .. tostring(r.buff_id) end
    if r.kind == "skill_card" then return "skill:" .. tostring(r.skill_card_id) end
    if r.kind == "unit" then return "unit:" .. tostring(r.npc_id) end
    if r.kind == "unlock_card" then return "unlock:" .. tostring(r.card_id) end
    if r.kind == "gold" or r.kind == "exp" or r.kind == "diamond" then
        return "amt:" .. tostring(r.kind)
    end
    return tostring(r)
end

-- 把 1003 产物（只有 kind + id）按 kind 回查配置表，包装成
-- RewardChooseController 能读的卡片：{ id, name, rarity, description } + { _kind, _product }
function Rogue_WrapPoolProduct(r)
    if r == nil then return nil end
    local cfg = (CS and CS.HeroDefense and CS.HeroDefense.Config) and CS.HeroDefense.Config.ConfigBridge or nil
    local card = { _kind = r.kind, _product = r, id = 0, name = "?", rarity = "rCommon", description = "" }

    if r.kind == "buff" then
        card.id = r.buff_id or 0
        if cfg ~= nil then
            local brow = cfg.GetTableInfo("buff", "id", tostring(r.buff_id))
            if brow ~= nil then
                card.name = Rogue_RowGetString(brow, "name", "?")
                card.description = Rogue_RowGetString(brow, "description", "")
                local ri = Rogue_RowGetInt(brow, "rarity", 1)
                card.rarity = RARITY_INT_TO_NAME[ri] or "rCommon"
            end
        end
    elseif r.kind == "skill_card" then
        card.id = r.skill_card_id or 0
        card.rarity = "rRare"   -- 技能卡统一蓝（skill.txt 无 rarity 用于此处展示）
        if cfg ~= nil then
            local srow = cfg.GetTableInfo("skill", "id", tostring(r.skill_card_id))
            if srow ~= nil then
                card.name = "【技能】" .. Rogue_RowGetString(srow, "name", "?")
                card.description = Rogue_RowGetString(srow, "description", "")
            end
        end
        if card.name == "?" then card.name = "【技能】技能卡" end
    elseif r.kind == "unit" then
        card.id = r.npc_id or 0
        card.description = "武将卡"
        if cfg ~= nil then
            local nrow = cfg.GetTableInfo("npc", "id", tostring(r.npc_id))
            if nrow ~= nil then
                card.name = "【武将】" .. Rogue_RowGetString(nrow, "name", "?")
                local ri = Rogue_RowGetInt(nrow, "rarity", 1)
                card.rarity = RARITY_INT_TO_NAME[ri] or "rCommon"
            end
        end
        if card.name == "?" then card.name = "【武将】武将卡" end
    elseif r.kind == "unlock_card" then
        card.id = 0
        card.name = "【解锁卡】扩展格子"
        card.description = "落地解锁网格"
    elseif r.kind == "gold" then
        card.name = "金币 +" .. tostring(r.amount or 0)
        card.description = "立即获得金币"
    elseif r.kind == "exp" then
        card.name = "经验 +" .. tostring(r.amount or 0)
        card.description = "立即获得经验"
    elseif r.kind == "diamond" then
        card.name = "钻石 +" .. tostring(r.amount or 0)
        card.description = "立即获得钻石"
    end
    return card
end

-- ============ levelup 触发 + 3 选 1 弹窗（抽卡来源 = 1003 池）============

-- Economy_AddExp 触发 levelup 后调（new_level）
function Rogue_TriggerLevelUp(new_level)
    if not Rogue_State.ready then return end
    if Rogue_State.pick_count >= Rogue_State.pick_count_max then
        print("[rogue] levelup but pick_count_max reached, skip popup")
        return
    end
    if Rogue_State.current_choices ~= nil then
        -- 已有 popup 中 → 默认选第一个再弹新的（不堆栈）
        Rogue_PickChoice(1)
    end

    if Pool_Generate == nil then
        print("[rogue] Pool 模块未就位，三选一跳过")
        return
    end

    -- 1003 池上下文：营地等级 + 章节门控（Pool_BuildContext 亦能自动补，显式传更清晰）
    local ctx = {
        camp_level = (Camp_GetLevel and Camp_GetLevel()) or 1,
        chapter    = (Battle_State and Battle_State.chapter_id) or 1,
    }

    -- 抽 3 个候选（去重，无 rarity 保底 — 裁决 A）
    local seen = {}
    local choices = {}
    local tries = 0
    while #choices < 3 and tries < 12 do
        tries = tries + 1
        local r = Pool_Generate(1003, ctx)
        if r ~= nil then
            local key = Rogue_ProductKey(r)
            if not seen[key] then
                seen[key] = true
                local card = Rogue_WrapPoolProduct(r)
                if card ~= nil then
                    choices[#choices + 1] = card
                end
            end
        end
    end
    if #choices == 0 then
        print("[rogue] 1003 pool empty, skip popup")
        return
    end
    Rogue_State.current_choices = choices

    -- 启 10s 超时（自动选第一项）
    if Rogue_State.current_timer_id ~= 0 then
        Timer_Cancel(Rogue_State.current_timer_id)
    end
    Rogue_State.current_timer_id = Timer_After(Rogue_State.timeout_sec, function()
        if Rogue_State.current_choices ~= nil then
            print("[rogue] popup timeout → 默认选第一项")
            Rogue_PickChoice(1)
        end
    end)

    -- 通知 UI 弹窗（C# RewardChooseController 监听 / poll current_choices）
    Event_Emit("RogueChoicePopup", choices, Rogue_State.timeout_sec)
    print(string.format("[rogue] popup level=%d choices=%d pick_count=%d/%d (pool 1003)",
        new_level, #choices, Rogue_State.pick_count + 1, Rogue_State.pick_count_max))
end

-- 玩家点击 / 倒计时超时 → 选一项 (1/2/3)
function Rogue_PickChoice(index)
    if Rogue_State.current_choices == nil then return end
    local picked = Rogue_State.current_choices[index]
    if picked == nil then
        picked = Rogue_State.current_choices[1]
    end
    Rogue_State.current_choices = nil
    if Rogue_State.current_timer_id ~= 0 then
        Timer_Cancel(Rogue_State.current_timer_id)
        Rogue_State.current_timer_id = 0
    end
    Rogue_State.pick_count = Rogue_State.pick_count + 1

    -- picked 是包装后的卡片 { id, name, rarity, description, _kind, _product }
    local product = picked._product
    local pname = picked.name or "?"
    print(string.format("[rogue] picked kind=%s name=%s", tostring(picked._kind), pname))

    -- 按 kind 分发应用
    Rogue_DispatchPoolReward(product)

    -- buff 类记录已选 buff id（统一随机池 1002 Formula_HasBuff / HasAnyBuff 上下文）
    local picked_id = 0
    if product ~= nil and product.kind == "buff" then
        picked_id = product.buff_id or 0
        if picked_id > 0 then
            Rogue_State.picked_buff_ids = Rogue_State.picked_buff_ids or {}
            table.insert(Rogue_State.picked_buff_ids, picked_id)
        end
    end

    Event_Emit("RogueChoicePicked", picked.id or picked_id, pname)
    -- BUFF_APPLIED 仅 buff 类产物发（battle_manager / 1002 池上下文依赖）
    if product ~= nil and product.kind == "buff" then
        Event_Emit(Events.BUFF_APPLIED, picked_id)
    end
end

-- 统一随机池接口：返回本局已选 buff id 列表（1002 刷新池 Formula_HasBuff 上下文）
function Rogue_GetActiveBuffIds()
    return Rogue_State.picked_buff_ids or {}
end

-- ============ buff 应用（极简实现，完整 buff 系统留待 Phase 2）============

function Rogue_ApplyBuff(buff_id, buff_type, effect_json, duration)
    -- 简易 json 解析（提取 add_gold / freeze_all_enemies 等关键字段）
    -- 完整实现需 json 库；Phase 1 用 string.match
    local raw = effect_json or "{}"

    -- 立即金币
    local add_gold = string.match(raw, '"add_gold"%s*:%s*(%-?%d+)')
    if add_gold then
        local g = tonumber(add_gold) or 0
        if g > 0 and Economy_AddGold ~= nil then
            Economy_AddGold(g, "buff_" .. buff_id)
        end
    end

    -- buff 3006「赵子龙模式」：effect 经 picked_buff_ids → Pool 1001 formula 门控（HasBuff 3006）实现，
    -- 不在 ApplyBuff 分发。effect_json 的 next_synth_legend 键保留作意图记录。

    -- 全场冰冻（freeze_all_enemies: 秒数）
    local freeze_sec = string.match(raw, '"freeze_all_enemies"%s*:%s*([%d%.]+)')
    if freeze_sec then
        local s = tonumber(freeze_sec) or 0
        if s > 0 then
            Event_Emit("FreezeAllEnemies", s)
        end
    end

    -- 全场烧伤 instant_burn
    local burn_per_sec = string.match(raw, '"burn_dmg_per_sec"%s*:%s*([%d%.]+)')
    local burn_dur = string.match(raw, '"burn_dur"%s*:%s*([%d%.]+)')
    if burn_per_sec and burn_dur then
        Event_Emit("BurnAllEnemies", tonumber(burn_per_sec) or 0, tonumber(burn_dur) or 0)
    end

    -- 全场减速 instant_slow
    local slow = string.match(raw, '"slow_all_enemies"%s*:%s*([%d%.]+)')
    local slow_dur = string.match(raw, '"duration"%s*:%s*([%d%.]+)')
    if slow then
        Event_Emit("SlowAllEnemies", tonumber(slow) or 0.5, tonumber(slow_dur) or 8)
    end

    -- 卡片 instant_card（card_id + count）
    local card_id = string.match(raw, '"card_id"%s*:%s*"([^"]+)"')
    if card_id then
        local count = string.match(raw, '"count"%s*:%s*(%-?%d+)')
        Event_Emit("AddCard", card_id, tonumber(count) or 1)
    end

    -- 羁绊瞬间激活 bond_id
    local bond_id = string.match(raw, '"bond_id"%s*:%s*(%-?%d+)')
    if bond_id then
        Event_Emit("BondInstantActivate", tonumber(bond_id) or 0)
    end

    -- 永久 buff 类型（atk_mul / hp_mul / atk_speed_mul / crit_add / etc）
    -- 通过事件广播给 unit_logic / attack_logic 应用
    if duration < 0 or duration == -1 then
        Event_Emit("PermanentBuffApplied", buff_id, buff_type, raw)
    end
end

-- ============ 查询接口 ============

function Rogue_GetPickCount()
    return Rogue_State.pick_count or 0
end

function Rogue_CanPickMore()
    return (Rogue_State.pick_count or 0) < Rogue_State.pick_count_max
end

function Rogue_GetCurrentChoices()
    return Rogue_State.current_choices
end

-- 三选一自动选择倒计时剩余秒数（权威值 = 真实 Timer 的 delay-elapsed）。
-- RewardChooseController 直接 poll 此值显示 → 与权威计时器一致，暂停时随计时器一起冻结。
function Rogue_GetChoiceTimeLeft()
    local id = Rogue_State.current_timer_id or 0
    if id == 0 then return 0 end
    if Timer_State == nil or Timer_State.timers == nil then return 0 end
    local t = Timer_State.timers[id]
    if t == nil then return 0 end
    return math.max(0, (t.delay or 0) - (t.elapsed or 0))
end

-- ============ 单个 1003 产物发放执行体 ============
--
-- Rogue_PickChoice 选定后 / Rogue_GrantPoolReward 抽到后调，按 kind 把产物发到对应系统。

function Rogue_DispatchPoolReward(product)
    if product == nil or product.kind == nil then return end
    local kind = product.kind
    if kind == "buff" then
        -- buff 走 buff.txt 查 row → Rogue_ApplyBuff（与三选一同款应用路径）
        local cfg = (CS and CS.HeroDefense and CS.HeroDefense.Config) and CS.HeroDefense.Config.ConfigBridge or nil
        if cfg ~= nil then
            local brow = cfg.GetTableInfo("buff", "id", tostring(product.buff_id))
            if brow ~= nil then
                local btype = Rogue_RowGetString(brow, "type", "?")
                local beffect = Rogue_RowGetString(brow, "effect_json", "{}")
                local bdur = tonumber(tostring(Rogue_RowGet(brow, "duration", 0))) or 0
                Rogue_ApplyBuff(product.buff_id, btype, beffect, bdur)
            end
        end
    elseif kind == "skill_card" then
        if SkillCard_Add ~= nil then SkillCard_Add(product.skill_card_id, 1) end
    elseif kind == "unit" then
        -- hero/兵种/建筑卡 → 进暂存盘
        if Stash_AddCard ~= nil then
            Stash_AddCard({ kind = "unit", npc_id = product.npc_id, lv = product.lv or 1, source = "levelup_reward" })
        end
    elseif kind == "unlock_card" then
        if Stash_AddCard ~= nil then
            product.source = product.source or "levelup_reward"
            Stash_AddCard(product)
        end
    elseif kind == "gold" then
        if Economy_AddGold ~= nil then Economy_AddGold(product.amount or 0, "levelup_reward") end
    elseif kind == "exp" then
        -- 注意：Economy_AddExp 会再触发升级，economy_manager guard 已防爆栈
        if Economy_AddExp ~= nil then Economy_AddExp(product.amount or 0) end
    elseif kind == "diamond" then
        -- 钻石走 SDK / 账号系统，对局内暂无接口 → 仅事件广播
        Event_Emit("DiamondRewarded", product.amount or 0)
    end
    print(string.format("[rogue] dispatch pool reward: kind=%s", tostring(kind)))
end

-- ============ 统一随机池 1003 等级奖励池备用入口（不弹窗直接抽 1 发 1）============
--
-- 默认升级流程不调本函数（走 Rogue_TriggerLevelUp 三选一）。
-- 保留作「立即再得一份升级奖励」类 buff 效果的备用接口。

function Rogue_GrantPoolReward()
    if Pool_Generate == nil then
        print("[rogue] Pool 模块未就位，1003 奖励跳过")
        return nil
    end
    local ctx = {
        camp_level = (Camp_GetLevel and Camp_GetLevel()) or 1,
        chapter    = (Battle_State and Battle_State.chapter_id) or 1,
    }
    local result = Pool_Generate(1003, ctx)
    if result == nil then
        print("[rogue] Pool_Generate(1003) 返回 nil（空池）")
        return nil
    end
    Rogue_DispatchPoolReward(result)
    if result.kind == "buff" then
        Event_Emit(Events.BUFF_APPLIED, result.buff_id)
    end
    return result
end
