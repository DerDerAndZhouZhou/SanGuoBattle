-- Game/lua/module/economy/merge_logic.lua
-- Agent D / Step 7 — 合成 / 升级执行（绿色态完全重合后调用）
--
-- 入口：
--   Merge_Upgrade(overlap_unit, source) — 同种同级 升级 lv+1
--   Merge_Synth(overlap_unit, source, target_row, target_col) — 异种合成新单位
--
-- 关键规则：
--   - 删两个单位 → 目标位生成新单位
--   - 新单位占位被阻碍 → 入背包（事件 InventoryCardAdded）
--   - 合成 vfx + 飘字 + 触觉（Feedback_SynthSuccess）
--   - 升级 vfx + 触觉（Feedback_LevelUp）
--
-- 命名约定：AGENTS.md §6
--   Merge_* 全局函数

Merge_State = Merge_State or {
    ready = false,
}

function Merge_Init()
    Merge_State.ready = true
    Merge_State.rules = nil   -- R4：每局重读 merge_rule.tab（配置热更/调参生效）
    print("[merge] init done")
end

-- R4 (2026-06-11)：合成产物由颜色模型决定（Merge_RollColorModel，块2.5.3），不再走 Pool_Generate(1001)。
-- 下游（vfx / 角标 / UnitSynthesized 事件）需稀有度时，用产物 npc_id 查 npc.txt rarity。
-- npc.txt rarity 是 Enum_RARITY → int；转回名字给事件消费方。
local _RARITY_INT_TO_NAME = { [0] = "rNone", [1] = "rCommon", [2] = "rRare", [3] = "rEpic", [4] = "rLegend", [5] = "rMythic" }
function Merge_GetRarityByNpcId(npc_id)
    if npc_id == nil then return "rNone" end
    local row = Unit_GetNpcRow and Unit_GetNpcRow(npc_id) or nil
    if row == nil and CS ~= nil and CS.HeroDefense ~= nil and CS.HeroDefense.Config ~= nil then
        row = CS.HeroDefense.Config.ConfigBridge.GetTableInfo("npc", "id", tostring(npc_id))
    end
    if row == nil then return "rNone" end
    local rarity_int = (Row_GetInt and Row_GetInt(row, "rarity", 0)) or 0
    return _RARITY_INT_TO_NAME[rarity_int] or "rNone"
end

-- ============ 升级（同种同级）============

-- overlap_unit: 已在场上 / source: 拖拽进来的（可能来自背包或场上）
-- 升级后：overlap_unit.lv +1，hp/atk 按新等级倍率重算（max_hp 提升 + 当前 hp 等比放大）
function Merge_Upgrade(overlap_unit, source)
    if overlap_unit == nil then return false end
    if source == nil then return false end
    -- 1. 删 source 单位（unit_field 拖拽 → 删原 / 背包卡 → 扣卡）
    if source.kind == "unit_field" and source.from_handle and source.from_handle ~= 0 then
        if Unit_Destroy then Unit_Destroy(source.from_handle) end
    elseif source.kind == "card_inventory" or source.kind == "inventory" then
        Event_Emit("InventoryCardConsumed", source.id, source.lv or 1)
        if Stash_RemoveByNpcId ~= nil then Stash_RemoveByNpcId(source.id) end
    end

    -- 2. overlap 升级：lv +1 + 数值放大
    local old_lv = overlap_unit.lv
    local new_lv = old_lv + 1
    local max_lv = Synthesis_GetMaxLv and Synthesis_GetMaxLv(overlap_unit.npc_id) or 3
    if new_lv > max_lv then
        print(string.format("[merge] upgrade fail: %d 已满级 %d", overlap_unit.npc_id, max_lv))
        return false
    end

    -- 重新计算 hp / atk（按线性倍率） — 用 Row_GetInt 走 ConfigBridge，xLua 不能直接 dict[key]
    local npc = Unit_GetNpcRow and Unit_GetNpcRow(overlap_unit.npc_id) or nil
    if npc then
        local base_hp  = (Row_GetInt and Row_GetInt(npc, "hp",  100)) or 100
        local base_atk = (Row_GetInt and Row_GetInt(npc, "atk", 10))  or 10
        local new_hp_mul  = Unit_GetHpMul(new_lv, max_lv)
        local new_atk_mul = Unit_GetAtkMul(new_lv, max_lv)
        -- 卡片血量持久化（2026-05-22）：升级 = 生成全新卡 → 满血（不再保留残血百分比）
        overlap_unit.max_hp = math.floor(base_hp * new_hp_mul)
        overlap_unit.hp     = overlap_unit.max_hp
        overlap_unit.atk    = math.floor(base_atk * new_atk_mul)
    end
    overlap_unit.lv = new_lv

    -- 3. 视觉反馈：闪光 vfx + 升级触觉
    if Feedback_LevelUp ~= nil and Battle_CellToWorldX ~= nil then
        local wx = Battle_CellToWorldX(overlap_unit.row, overlap_unit.col)
        local wy = Battle_CellToWorldY(overlap_unit.row, overlap_unit.col)
        Feedback_LevelUp(wx, wy)
    end

    -- 4. sprite_key 是否更新？npc.txt 武将 lv1/2/3/4/5 通常用不同 sprite — Phase 1 简化：不切 sprite
    -- 触发动画"levelup"（若 SpriteAnimator 已支持）
    if Battle_PlayAnim ~= nil then
        Battle_PlayAnim(overlap_unit.handle, "idle")  -- 升级后回到 idle
    end
    Event_Emit(Events.TOWER_UPGRADED, overlap_unit.handle, overlap_unit.npc_id, new_lv)
    print(string.format("[merge] upgrade npc=%d lv %d→%d (hp=%d atk=%d)",
        overlap_unit.npc_id, old_lv, new_lv, overlap_unit.max_hp, overlap_unit.atk))
    return true
end

-- ============ R4 合成颜色模型（2026-06-11，块2.5.3 · 取代旧 1001 池产稀有度模型）============
-- 规则：同色升阶（蓝→紫→橙→红，逐档概率 merge_rule.promote；失败=同色随机一张）
--       红+红 = 同色随机一张红（红为顶无升阶规则 → 100% 同色随机；用户 2026-06-11 改：可合成）
--       异色 = 两张里最高稀有度档的随机一张（不升阶）
--       工兵+工兵 = 概率出器械（merge_rule.engineer_equipment）；失败回落「蓝+蓝→紫」
--       建筑·器械不可作素材（块2.3）→ 门控拒，上游走 Replace 入包
-- 合成只看颜色、与 lv 解耦（产物恒 lv=1）。概率/候选集全在 merge_rule.tab（数值 R7 调）。

local _RARITY_NAME_TO_INT = { rNone = 0, rCommon = 1, rRare = 2, rEpic = 3, rLegend = 4, rMythic = 5 }

local function _cfg()
    if CS == nil or CS.HeroDefense == nil or CS.HeroDefense.Config == nil then return nil end
    return CS.HeroDefense.Config.ConfigBridge
end

-- merge_rule.tab 缓存：{ promote = { [in_rarity_int] = {out_int=, prob=} }, engineer = {prob=, candidates={}} }
function Merge_GetRules()
    if Merge_State.rules ~= nil then return Merge_State.rules end
    local rules = { promote = {}, engineer = nil }
    local cfg = _cfg()
    if cfg ~= nil then
        local pr = Row_ListToArray(cfg.GetTableInfoList("merge_rule", "rule_type", "promote"))
        for _, r in ipairs(pr) do
            local in_int = _RARITY_NAME_TO_INT[Row_GetString(r, "in_rarity", "")] or -1
            if in_int >= 0 then
                rules.promote[in_int] = {
                    out_int = _RARITY_NAME_TO_INT[Row_GetString(r, "out_rarity", "")] or in_int,
                    prob    = Row_GetFloat(r, "prob", 1.0),
                }
            end
        end
        local er = Row_ListToArray(cfg.GetTableInfoList("merge_rule", "rule_type", "engineer_equipment"))
        if er[1] ~= nil then
            rules.engineer = {
                prob       = Row_GetFloat(er[1], "prob", 0),
                candidates = (Row_GetIntArray and Row_GetIntArray(er[1], "candidate_ids")) or {},
            }
        end
    end
    Merge_State.rules = rules
    return rules
end

-- 工兵判定（npc.tab is_engineer 列；R4 取代旧 npc_id==4 硬编码）
function Merge_IsEngineerNpc(npc_id)
    local row = Unit_GetNpcRow and Unit_GetNpcRow(npc_id) or nil
    if row == nil then return false end
    return (Row_GetBool and Row_GetBool(row, "is_engineer", false)) == true
end

-- 工兵对判定：双方都是工兵 → 唯一允许"同 npc_id 走合成"的组合
-- （工兵 max_lv=1 不可升级，同 id 同 lv 的常规升级路由对它失效；块2.5.3 工兵+工兵=概率出器械）
function Merge_IsEngineerPair(npc_a, npc_b)
    return Merge_IsEngineerNpc(npc_a) and Merge_IsEngineerNpc(npc_b)
end

-- npc_id → rarity int（查不到 = 0）
function Merge_GetRarityIntByNpcId(npc_id)
    local row = Unit_GetNpcRow and Unit_GetNpcRow(npc_id) or nil
    if row == nil then return 0 end
    return (Row_GetInt and Row_GetInt(row, "rarity", 0)) or 0
end

-- 合成门控（块2.3 能力矩阵）：仅角色(uHero，含工兵)+角色 可合成。
-- 红+红 也可合成（2026-06-11 用户改）：走同色分支，无 rMythic 升阶规则 → 100% 同色随机红。
-- 建筑(uBuilding=2)/器械(uEquipment=3)/兵种遗留(uSoldier=0) → 拒 → 上游 Place_ReplaceAll 入包。
function Merge_CanSynthesize(npc_a, npc_b)
    if Unit_GetKind == nil then return false end
    if Unit_GetKind(npc_a) ~= 1 or Unit_GetKind(npc_b) ~= 1 then return false end
    return true
end

-- 按颜色模型掷产物。返回 { npc_id=N, rarity_int=R, via="equipment"/"promote"/"promote_fail"/"highest" } 或 nil。
-- 随机来源：器械=merge_rule.candidate_ids 等概率；武将=Pool_PickHeroByRarity（npc.tab 按 rarity 索引，已排除工兵）。
function Merge_RollColorModel(npc_a, npc_b)
    local rules = Merge_GetRules()
    -- 1) 工兵+工兵 → 概率出器械；失败落到同色(蓝+蓝)升阶
    if Merge_IsEngineerNpc(npc_a) and Merge_IsEngineerNpc(npc_b) then
        local eng = rules.engineer
        if eng ~= nil and #eng.candidates > 0 and math.random() < eng.prob then
            local pick = eng.candidates[math.random(1, #eng.candidates)]
            return { npc_id = pick, rarity_int = 0, via = "equipment" }
        end
    end
    local ra = Merge_GetRarityIntByNpcId(npc_a)
    local rb = Merge_GetRarityIntByNpcId(npc_b)
    if ra <= 0 or rb <= 0 then return nil end
    if ra == rb then
        -- 2) 同色升阶（概率失败 → 同色随机一张；红+红无升阶规则 → via="same" 同色随机）
        local rule = rules.promote[ra]
        local out_int = ra
        local via = (rule ~= nil) and "promote_fail" or "same"
        if rule ~= nil and math.random() < rule.prob then
            out_int = rule.out_int
            via = "promote"
        end
        local pick = Pool_PickHeroByRarity and Pool_PickHeroByRarity(out_int) or nil
        if pick == nil then return nil end
        Merge_NoteTierProduced(out_int)
        return { npc_id = pick, rarity_int = out_int, via = via }
    end
    -- 3) 异色 = 最高档随机一张（不升阶）
    local hi = (ra > rb) and ra or rb
    local pick = Pool_PickHeroByRarity and Pool_PickHeroByRarity(hi) or nil
    if pick == nil then return nil end
    Merge_NoteTierProduced(hi)
    return { npc_id = pick, rarity_int = hi, via = "highest" }
end

-- v2 批2 metric: time_to_first_purple/orange/red —— 合成产出紫(3)/橙(4)/红(5)梯度时打点。
-- rarity_int → metric_collector 的 rarity 名（Metric_OnFirstTier 内部首次记录当前对局时间，重复不覆盖）。
local _MERGE_TIER_METRIC = { [3] = "purple", [4] = "orange", [5] = "red" }
function Merge_NoteTierProduced(rarity_int)
    if Metric_OnFirstTier == nil then return end
    local name = _MERGE_TIER_METRIC[rarity_int or 0]
    if name ~= nil then Metric_OnFirstTier(name) end
end

-- 概率公示（合成 UI 用，如实列举所有可能产出及概率）。
-- 返回数组 { {kind="equipment"/"hero", rarity_int=R, prob=P, candidates=N}, ... }，不可合成返回 {}。
function Merge_DryRunColorModel(npc_a, npc_b)
    if not Merge_CanSynthesize(npc_a, npc_b) then return {} end
    local rules = Merge_GetRules()
    local out = {}
    local base = 1.0
    if Merge_IsEngineerNpc(npc_a) and Merge_IsEngineerNpc(npc_b) then
        local eng = rules.engineer
        if eng ~= nil and #eng.candidates > 0 and eng.prob > 0 then
            out[#out + 1] = { kind = "equipment", rarity_int = 0, prob = eng.prob, candidates = #eng.candidates }
            base = 1.0 - eng.prob   -- 剩余概率走同色升阶
        end
    end
    local ra = Merge_GetRarityIntByNpcId(npc_a)
    local rb = Merge_GetRarityIntByNpcId(npc_b)
    if ra == rb then
        local rule = rules.promote[ra]
        local p = (rule ~= nil) and rule.prob or 0
        if rule ~= nil and p > 0 then
            out[#out + 1] = { kind = "hero", rarity_int = rule.out_int, prob = base * p }
        end
        if p < 1.0 then
            out[#out + 1] = { kind = "hero", rarity_int = ra, prob = base * (1.0 - p) }
        end
    else
        local hi = (ra > rb) and ra or rb
        out[#out + 1] = { kind = "hero", rarity_int = hi, prob = base }
    end
    return out
end

-- ============ 合成（异种）============

-- overlap_unit: 场上单位 / source: 拖拽源
-- target_row/col: 落位 cell
function Merge_Synth(overlap_unit, source, target_row, target_col)
    if overlap_unit == nil or source == nil then return false end
    -- R4 (2026-06-11)：颜色模型门控（角色+角色可合，含红+红；建筑/器械拒）
    if not Merge_CanSynthesize(source.id, overlap_unit.npc_id) then
        print(string.format("[merge] synth gate fail: %d+%d 不可合成 → 上游 replace", source.id, overlap_unit.npc_id))
        return false
    end

    local a = { npc_id = overlap_unit.npc_id, lv = overlap_unit.lv }
    local b = { npc_id = source.id, lv = source.lv or 1 }
    -- R4：颜色模型取代 1001 池（同色升阶/异色取高/工兵出器械，块2.5.3）
    local roll = Merge_RollColorModel(a.npc_id, b.npc_id)
    local output_npc_id = roll and roll.npc_id or nil
    if output_npc_id == nil then
        print("[merge] synth fail: color model no candidate")
        return false
    end
    local output_rarity = Merge_GetRarityByNpcId(output_npc_id)
    local pool_id = 0   -- 颜色模型产出（兼容旧事件签名，0=非池）

    -- 1. 删原两单位（overlap 在场 / source 视 kind 处理）
    if Unit_Destroy then Unit_Destroy(overlap_unit.handle) end
    if source.kind == "unit_field" and source.from_handle and source.from_handle ~= 0 then
        if Unit_Destroy then Unit_Destroy(source.from_handle) end
    elseif source.kind == "card_inventory" or source.kind == "inventory" then
        Event_Emit("InventoryCardConsumed", source.id, source.lv or 1)
        if Stash_RemoveByNpcId ~= nil then Stash_RemoveByNpcId(source.id) end
    end

    -- 2. 在 target 位生成新单位（lv=1，按 npc.txt 新 occupy）
    -- v5 round 5 (2026-05-15) — Issue 3：替换 Unit_TrySpawnNearTarget(49 候选搜半径 3 圈) →
    --   Unit_TrySpawnAtOrAroundTarget(限定 target 必须在 shape 内，最多 w×h 个 anchor)
    --   target 周围放不下 → 直接 return nil → 入背包（符合用户期望"放不下回背包"）
    local new_u = nil
    if Unit_TrySpawnAtOrAroundTarget ~= nil then
        new_u = Unit_TrySpawnAtOrAroundTarget(output_npc_id, target_row, target_col, 1)
    else
        new_u = Unit_Spawn and Unit_Spawn(output_npc_id, target_row, target_col, 1) or nil
    end
    if new_u == nil then
        -- target + 占位 shape 内所有 anchor 均放不下 → 进背包
        Event_Emit("InventoryCardAdded", output_npc_id, 1)
        if Stash_AddCard ~= nil then Stash_AddCard(output_npc_id, 1, "synth_overflow") end
        print(string.format("[merge] synth %s → npc=%d (rarity=%s pool=%d) NEW_BLOCKED shape内全占 → 入背包",
            tostring(a.npc_id) .. "+" .. tostring(b.npc_id), output_npc_id, output_rarity or "?", pool_id or -1))
        return true
    end

    -- 3. 视觉 + 触觉
    if Feedback_SynthSuccess ~= nil and Battle_CellToWorldX ~= nil then
        local wx = Battle_CellToWorldX(target_row, target_col)
        local wy = Battle_CellToWorldY(target_row, target_col)
        Feedback_SynthSuccess(wx, wy)
    end

    Event_Emit("UnitSynthesized", new_u.handle, output_npc_id, output_rarity, pool_id)
    print(string.format("[merge] synth %d+%d (lv_sum=%d) → npc=%d (rarity=%s pool=%d)",
        a.npc_id, b.npc_id, a.lv + b.lv, output_npc_id, output_rarity or "?", pool_id or -1))
    return true
end

-- ============ Issue 3 — 背包内合成 / 升级 ============
--
-- 与场上的 Merge_Upgrade / Merge_Synth 区别：
--   - 场上：操作 Unit_State + 视觉 (Battle_SetSprite / Feedback_LevelUp + vfx)
--   - 背包：仅操作 Stash_State.cards（提升 target.lv 或 替换为合成产物 card）
-- 触觉 vibrate 还是要给（与场上一致），让玩家感知操作成功
-- 调用前提：Place_StashDrop 已校验 src_idx / target_slot 合法 + 升级条件满足
-- 返回 ok

-- 同种同级背包内升级：删 src 卡 + target.lv +1
function Merge_UpgradeInStash(src_idx, target_slot)
    if Stash_State == nil or Stash_State.cards == nil then return false end
    local cards = Stash_State.cards
    if src_idx < 1 or src_idx > #cards then return false end
    if target_slot < 1 or target_slot > #cards then return false end
    if src_idx == target_slot then return false end
    local src_card = cards[src_idx]
    local tgt_card = cards[target_slot]
    if src_card == nil or tgt_card == nil then return false end
    if src_card.npc_id == nil or src_card.npc_id ~= tgt_card.npc_id then return false end
    if (src_card.lv or 1) ~= (tgt_card.lv or 1) then return false end

    local max_lv = (Synthesis_GetMaxLv and Synthesis_GetMaxLv(tgt_card.npc_id)) or 3
    if (tgt_card.lv or 1) >= max_lv then return false end

    -- 删 src（要先删 src 再改 tgt，避免索引偏移）
    if Stash_RemoveAt ~= nil then
        Stash_RemoveAt(src_idx)
    else
        table.remove(cards, src_idx)
    end
    -- src_idx < target_slot 时删除会让 target_slot 下移 1；处理偏移
    local new_target = target_slot
    if src_idx < target_slot then new_target = target_slot - 1 end
    local refreshed = Stash_State.cards[new_target]
    if refreshed ~= nil then
        refreshed.lv = (refreshed.lv or 1) + 1
        -- 卡片血量持久化（2026-05-22）：升级 = 全新卡 → 新 lv 满血写回卡片
        if Stash_FullHpFor ~= nil then
            refreshed.hp = Stash_FullHpFor(refreshed.npc_id, refreshed.lv)
        else
            refreshed.hp = nil
        end
    end
    if Event_Emit ~= nil then Event_Emit("StashChanged") end
    if Feedback_VibrateSuccess ~= nil then Feedback_VibrateSuccess() end
    print(string.format("[merge] stash upgrade src=%d tgt=%d npc=%d → lv=%d",
        src_idx, new_target, refreshed and refreshed.npc_id or -1, refreshed and refreshed.lv or -1))
    return true
end

-- 异种背包内合成：删 src + 替换 tgt 为合成产物 (lv=1)
-- 合成失败（rule miss）返回 false，让 Place_StashDrop 退化为 swap
function Merge_SynthInStash(src_idx, target_slot)
    if Stash_State == nil or Stash_State.cards == nil then return false end
    local cards = Stash_State.cards
    if src_idx < 1 or src_idx > #cards then return false end
    if target_slot < 1 or target_slot > #cards then return false end
    if src_idx == target_slot then return false end
    local src_card = cards[src_idx]
    local tgt_card = cards[target_slot]
    if src_card == nil or tgt_card == nil then return false end
    if src_card.npc_id == nil or tgt_card.npc_id == nil then return false end
    -- R4：同 npc_id 默认拒（走升级路由）——唯工兵对例外（不可升级，同 id 也走合成出器械）
    if src_card.npc_id == tgt_card.npc_id and not Merge_IsEngineerPair(src_card.npc_id, tgt_card.npc_id) then
        return false
    end
    -- R4：颜色模型门控（背包内同款）
    if not Merge_CanSynthesize(src_card.npc_id, tgt_card.npc_id) then
        return false
    end

    local a = { npc_id = src_card.npc_id, lv = src_card.lv or 1 }
    local b = { npc_id = tgt_card.npc_id, lv = tgt_card.lv or 1 }
    -- R4：颜色模型取代 1001 池（块2.5.3）
    local roll = Merge_RollColorModel(a.npc_id, b.npc_id)
    local output_npc_id = roll and roll.npc_id or nil
    if output_npc_id == nil then
        print("[merge] stash synth fail: color model no candidate")
        return false
    end
    local output_rarity = Merge_GetRarityByNpcId(output_npc_id)
    local pool_id = 0

    -- 删 src + 把 tgt 改为合成产物
    if Stash_RemoveAt ~= nil then
        Stash_RemoveAt(src_idx)
    else
        table.remove(cards, src_idx)
    end
    local new_target = target_slot
    if src_idx < target_slot then new_target = target_slot - 1 end
    local refreshed = Stash_State.cards[new_target]
    if refreshed ~= nil then
        refreshed.npc_id = output_npc_id
        refreshed.lv = 1
        refreshed.kind = "unit"
        refreshed.source = "synth"
        refreshed.hp = nil  -- 卡片血量持久化：合成产物是全新卡 → 清残血 → 满血
    end
    if Event_Emit ~= nil then
        Event_Emit("StashChanged")
        Event_Emit("UnitSynthesized", 0, output_npc_id, output_rarity, pool_id)
    end
    if Feedback_VibrateSuccess ~= nil then Feedback_VibrateSuccess() end
    print(string.format("[merge] stash synth %d+%d (lv_sum=%d) → npc=%d (rarity=%s pool=%d)",
        a.npc_id, b.npc_id, a.lv + b.lv, output_npc_id, output_rarity or "?", pool_id or -1))
    return true
end

-- ============ 部分相交清场（Q16 备用流程，目前 place_logic.Place_EvalCell 已判 red 不走绿）============
-- 保留接口供未来扩展（如"绿色但允许部分相交时把相交单位入背包"）
function Merge_ClearIntersecting(row, col, w, h, exclude_handle)
    if Unit_FindIntersecting == nil then return end
    local list = Unit_FindIntersecting(row, col, w, h)
    for _, h2 in ipairs(list) do
        if h2 ~= exclude_handle then
            local u = Unit_GetByHandle(h2)
            if u then
                Event_Emit("InventoryCardAdded", u.npc_id, u.lv)
                Unit_Destroy(h2)
            end
        end
    end
end

