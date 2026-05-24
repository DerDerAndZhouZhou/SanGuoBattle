-- Game/lua/gameplay/merge_logic.lua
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
-- 命名约定：CLAUDE.md §6
--   Merge_* 全局函数

Merge_State = Merge_State or {
    ready = false,
}

function Merge_Init()
    Merge_State.ready = true
    print("[merge] init done")
end

-- 统一随机池迁移（2026-05-16）：合成走 Pool_Generate(1001)，rarity 不再由池返回。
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

-- ============ 合成规则门（2026-05-20 用户拍板）============
-- 仅 6 兵种（unit_kind = uSoldier = 0，对应 npc id 1-6）之间可合成。
-- 武将 / 建筑 / 解锁卡 / 任何 mixed 组合 → 不合成 → 上游走 Place_ReplaceAll 把目标入包。
function Merge_CanSynthesize(npc_a, npc_b)
    if Unit_GetKind == nil then return false end
    return Unit_GetKind(npc_a) == 0 and Unit_GetKind(npc_b) == 0
end

-- ============ 合成（异种）============

-- overlap_unit: 场上单位 / source: 拖拽源
-- target_row/col: 落位 cell
function Merge_Synth(overlap_unit, source, target_row, target_col)
    if overlap_unit == nil or source == nil then return false end
    if Pool_Generate == nil then return false end
    -- 用户拍板：仅 6 兵种之间可合成
    if not Merge_CanSynthesize(source.id, overlap_unit.npc_id) then
        print(string.format("[merge] synth gate fail: %d+%d 非兵种对，拒合成 → 上游 replace", source.id, overlap_unit.npc_id))
        return false
    end

    -- 模拟 a / b 单位 table（统一随机池 1001 合成池需 npc_id + lv + occupy_id）
    local a = { npc_id = overlap_unit.npc_id, lv = overlap_unit.lv, occupy_id = overlap_unit.occupy_id }
    local b = { npc_id = source.id, lv = source.lv or 1, occupy_id = source.occupy_id or 1 }
    -- 统一随机池迁移（2026-05-16）：合成走 1001 池，工兵/等级分流由池条目 formula_ids 实现
    local result = Pool_Generate(1001, {
        inputs = {
            { npc_id = a.npc_id, lv = a.lv, occupy_id = a.occupy_id },
            { npc_id = b.npc_id, lv = b.lv, occupy_id = b.occupy_id },
        },
    })
    local output_npc_id = result and result.npc_id or nil
    if output_npc_id == nil then
        print("[merge] synth fail: pool 1001 empty")
        return false
    end
    local output_rarity = Merge_GetRarityByNpcId(output_npc_id)
    local pool_id = 1001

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
    if Pool_Generate == nil then return false end
    local cards = Stash_State.cards
    if src_idx < 1 or src_idx > #cards then return false end
    if target_slot < 1 or target_slot > #cards then return false end
    if src_idx == target_slot then return false end
    local src_card = cards[src_idx]
    local tgt_card = cards[target_slot]
    if src_card == nil or tgt_card == nil then return false end
    if src_card.npc_id == nil or tgt_card.npc_id == nil then return false end
    if src_card.npc_id == tgt_card.npc_id then return false end
    -- 用户拍板：仅 6 兵种之间可合成（背包内同款门控）
    if not Merge_CanSynthesize(src_card.npc_id, tgt_card.npc_id) then
        return false
    end

    -- 用 occupy_id 占位（背包卡没存 occupy_id，按 npc.txt 查）
    local function get_occupy(npc_id)
        local row = Unit_GetNpcRow and Unit_GetNpcRow(npc_id) or nil
        if row and Row_GetInt then return Row_GetInt(row, "occupy_id", 1) end
        return 1
    end
    local a = { npc_id = src_card.npc_id, lv = src_card.lv or 1, occupy_id = get_occupy(src_card.npc_id) }
    local b = { npc_id = tgt_card.npc_id, lv = tgt_card.lv or 1, occupy_id = get_occupy(tgt_card.npc_id) }
    -- 统一随机池迁移（2026-05-16）：背包内合成同样走 1001 池
    local result = Pool_Generate(1001, {
        inputs = {
            { npc_id = a.npc_id, lv = a.lv, occupy_id = a.occupy_id },
            { npc_id = b.npc_id, lv = b.lv, occupy_id = b.occupy_id },
        },
    })
    local output_npc_id = result and result.npc_id or nil
    if output_npc_id == nil then
        print("[merge] stash synth fail: pool 1001 empty")
        return false
    end
    local output_rarity = Merge_GetRarityByNpcId(output_npc_id)
    local pool_id = 1001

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
