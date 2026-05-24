-- Game/lua/gameplay/unit_logic.lua
-- Agent D / Step 6-7 — 单位实例（兵种 / 武将 / 建筑）
--
-- 职责：
--   - 维护场上所有单位的 Lua 端 table（句柄 → unit）
--   - 状态机 idle / walk / attack / die（建筑无 walk）
--   - 数值线性倍率 1.0/1.8/3.2 (HP) + 1.0/1.6/2.5 (ATK)（planner-numbers §2.2，禁 1.8^N）
--   - 武将 lv1-5 用同样线性外推（取首两段 1.0 / 1.5 / 2.0 / 2.5 / 3.0 ATK 与 1.0 / 1.4 / 1.8 / 2.3 / 3.0 HP）
--   - 攻击 AI 由 attack_logic.lua 0.1s tick 接管，本表只持 unit data
--
-- 命名约定：CLAUDE.md §6
--   - Unit_* 全局函数
--   - Unit_State 幂等 table（unit_by_handle 句柄表）

Unit_State = Unit_State or {
    ready          = false,
    unit_by_handle = {},   -- handle → unit table
    cells_occupied = {},   -- "row,col" → handle（占位反向映射，含多格单位）
    -- 缓存
    npc_rows_cache = {},   -- npc_id → npc.txt row
    occupy_cache   = {},   -- occupy_id → { width, height }
}

-- 单位数据结构示例：
-- unit = {
--   handle   = 12345,           -- BattleBridge 返回的句柄
--   npc_id   = 1,
--   lv       = 1,
--   row      = 4,               -- 锚点 cell
--   col      = 1,
--   occupy_id= 1,
--   width    = 1,
--   height   = 1,
--   hp       = 80,
--   max_hp   = 80,
--   atk      = 12,
--   atk_speed= 1.0,
--   atk_mode = "amMelee",
--   atk_type = "atPhysical",
--   element  = {2},             -- int[]（list of Enum_ELEMENT 值），单值如 elFire 解析为 {2}；elNone/[]/{0} 视为无元素
--   crit_rate= 0.05,
--   armor_pierce = 0,
--   atk_range= 0,              -- 0=近战 melee 触怪取相邻 cell
--   atk_cd   = 0,              -- 攻击冷却（attack_logic 跑）
--   state    = "idle",         -- idle / walk / attack / die
--   sprite_key   = "unit/spearman_basic",
--   state_seq    = nil,        -- json 解析后的 idle/walk/attack/die 切片
--   target_handle= 0,
--   faction      = "neutral",
--   is_building  = false,
--   is_hero      = false,
-- }

-- ============ 初始化 ============

function Unit_Init()
    Unit_State.unit_by_handle = {}
    Unit_State.cells_occupied = {}
    Unit_State.npc_rows_cache = {}
    Unit_State.occupy_cache   = {}
    Unit_State.ready = true
    print("[unit] init done")
end

-- ============ 配置读取（代理到 framework/config_row.lua 走 ConfigBridge 强类型 helper）============
-- xLua 不能 row[key] 直接访问 C# Dictionary<string,object>，必须经 ConfigBridge.GetField*

function Unit_RowGet(r, key, default_val)
    if r == nil or key == nil then return default_val end
    local v = (Row_GetRaw and Row_GetRaw(r, key)) or nil
    if v == nil then return default_val end
    return v
end

function Unit_RowGetInt(r, k, dv)
    if Row_GetInt == nil then return dv end
    return Row_GetInt(r, k, dv)
end

function Unit_RowGetFloat(r, k, dv)
    if Row_GetFloat == nil then return dv end
    return Row_GetFloat(r, k, dv)
end

function Unit_RowGetString(r, k, dv)
    if Row_GetString == nil then return dv or "" end
    return Row_GetString(r, k, dv or "")
end

-- Enum 列值（ConfigManager 已转 int → tostring 后是 "0"/"1"/...）→ 规范枚举名。
-- 已是名字（fallback 路径）则原样返回。
function Unit_EnumName(raw, name_map)
    if raw == nil then return nil end
    return name_map[tostring(raw)] or raw
end

-- 读 npc.txt（缓存）
function Unit_GetNpcRow(npc_id)
    if Unit_State.npc_rows_cache[npc_id] then
        return Unit_State.npc_rows_cache[npc_id]
    end
    if CS == nil or CS.HeroDefense == nil or CS.HeroDefense.Config == nil then
        return nil
    end
    local cfg = CS.HeroDefense.Config.ConfigBridge
    local row = cfg.GetTableInfo("npc", "id", tostring(npc_id))
    Unit_State.npc_rows_cache[npc_id] = row
    return row
end

-- 读 occupy.txt（缓存）
function Unit_GetOccupy(occupy_id)
    if Unit_State.occupy_cache[occupy_id] then
        return Unit_State.occupy_cache[occupy_id]
    end
    if CS == nil or CS.HeroDefense == nil or CS.HeroDefense.Config == nil then
        return { width = 1, height = 1 }
    end
    local cfg = CS.HeroDefense.Config.ConfigBridge
    local row = cfg.GetTableInfo("occupy", "id", tostring(occupy_id))
    if row == nil then
        local fb = { width = 1, height = 1 }
        Unit_State.occupy_cache[occupy_id] = fb
        return fb
    end
    local result = {
        width  = Unit_RowGetInt(row, "width", 1),
        height = Unit_RowGetInt(row, "height", 1),
    }
    Unit_State.occupy_cache[occupy_id] = result
    return result
end

-- ============ 数值倍率（线性，禁 1.8^N，planner-numbers §2.2）============

-- 兵种 max_lv=3：HP 1.0/1.8/3.2 × ATK 1.0/1.6/2.5
-- 武将 max_lv=5：HP 1.0/1.4/1.8/2.3/3.0 × ATK 1.0/1.5/2.0/2.5/3.0（线性外推）
-- 建筑 max_lv=3：同兵种
function Unit_GetHpMul(lv, max_lv)
    if max_lv <= 3 then
        local tbl = { 1.0, 1.8, 3.2 }
        return tbl[lv] or tbl[#tbl]
    else
        local tbl = { 1.0, 1.4, 1.8, 2.3, 3.0 }
        return tbl[lv] or tbl[#tbl]
    end
end

function Unit_GetAtkMul(lv, max_lv)
    if max_lv <= 3 then
        local tbl = { 1.0, 1.6, 2.5 }
        return tbl[lv] or tbl[#tbl]
    else
        local tbl = { 1.0, 1.5, 2.0, 2.5, 3.0 }
        return tbl[lv] or tbl[#tbl]
    end
end

-- ============ 占位 / 阻碍判定 ============

function Unit_Cell_Key(row, col)
    return tostring(row) .. "," .. tostring(col)
end

-- 给定一个 (row, col, w, h)，遍历占用的所有 cell
function Unit_ForEachOccupyCell(row, col, w, h, fn)
    for r = row, row + h - 1 do
        for c = col, col + w - 1 do
            fn(r, c)
        end
    end
end

-- 该 cell 是否已被占用（含多格单位）
function Unit_IsCellOccupied(row, col)
    return Unit_State.cells_occupied[Unit_Cell_Key(row, col)] ~= nil
end

-- 单位是否完全在网格内（不出界，不踩营地，不落未解锁格）
-- Round 11 (2026-05-15) — Issue 1 修复：补解锁检查。
--   旧版仅查出界 + 营帐 → 合成产物 / 单位 spawn 会落到未解锁格。
--   cell 只会被解锁不会被重新锁，所以场上已有单位不会因新增此检查而失效。
function Unit_CanFit(row, col, w, h)
    if Battle_IsCellInBounds == nil then return false end
    for r = row, row + h - 1 do
        for c = col, col + w - 1 do
            if not Battle_IsCellInBounds(r, c) then return false end
            if Battle_IsCellInCamp ~= nil and Battle_IsCellInCamp(r, c) then return false end
            -- Round 11：补解锁检查（合成产物 / 单位 spawn / swap 不得落未解锁格）
            if Battle_IsCellUnlocked ~= nil and not Battle_IsCellUnlocked(r, c) then return false end
        end
    end
    return true
end

-- 是否完全无阻碍（所有占用 cell 当前为空）
function Unit_IsAreaFree(row, col, w, h)
    if not Unit_CanFit(row, col, w, h) then return false end
    for r = row, row + h - 1 do
        for c = col, col + w - 1 do
            if Unit_IsCellOccupied(r, c) then return false end
        end
    end
    return true
end

-- v5 round 5 (2026-05-15) — Issue 3：合成产物 spawn 严格限定 target 在产物 shape 范围内
--
-- 替换 Unit_TrySpawnNearTarget（49 候选搜半径 3 圈，会找到远处空位 → 用户期望"放不下回背包"未实现）
--
-- 新规则：anchor 偏移 (dr, dc) 满足 0 ≤ dr ≤ h-1 / 0 ≤ dc ≤ w-1
--   即 anchor = (target_row - dr, target_col - dc)
--   遍历 dr / dc 时，target 必然落在 anchor + shape 范围内
--
-- 候选数量：
--   1×1 → 1 个候选 (target 本身)
--   2×1 横向 (w=2 h=1) → 2 个候选 (dc=0 / dc=1)
--   1×2 纵向 (w=1 h=2) → 2 个候选 (dr=0 / dr=1)
--   2×2 田字 → 4 个候选
--   1×3 / 3×1 → 3 个候选
--   2×3 → 6 个候选
--
-- 全 fail → return nil（调用方入背包）
-- init_hp（卡片血量持久化 2026-05-22）：可选，透传给 Unit_Spawn（合成产物不传 = 满血）。
function Unit_TrySpawnAtOrAroundTarget(npc_id, target_row, target_col, lv, init_hp)
    lv = lv or 1
    local npc = Unit_GetNpcRow and Unit_GetNpcRow(npc_id) or nil
    if npc == nil then return nil end
    local occupy_id = (Row_GetInt and Row_GetInt(npc, "occupy_id", 1)) or 1
    local occ = Unit_GetOccupy and Unit_GetOccupy(occupy_id) or { width = 1, height = 1 }
    local w, h = occ.width or 1, occ.height or 1

    for dr = 0, h - 1 do
        for dc = 0, w - 1 do
            local ar = target_row - dr
            local ac = target_col - dc
            if Unit_IsAreaFree and Unit_IsAreaFree(ar, ac, w, h) then
                local u = Unit_Spawn and Unit_Spawn(npc_id, ar, ac, lv, init_hp) or nil
                if u ~= nil then
                    if not (dr == 0 and dc == 0) then
                        print(string.format("[unit] TrySpawnAtOrAroundTarget npc=%d 偏移 (-%d,-%d) anchor=(%d,%d) w=%d h=%d",
                            npc_id, dr, dc, ar, ac, w, h))
                    end
                    return u
                end
            end
        end
    end
    return nil
end

-- 该 bbox 范围内相交（覆盖到）的所有单位 handle 列表（去重）
function Unit_FindIntersecting(row, col, w, h)
    local found = {}
    local seen  = {}
    for r = row, row + h - 1 do
        for c = col, col + w - 1 do
            local h2 = Unit_State.cells_occupied[Unit_Cell_Key(r, c)]
            if h2 ~= nil and not seen[h2] then
                seen[h2] = true
                found[#found + 1] = h2
            end
        end
    end
    return found
end

-- 占位完全相同（同 row/col + 同 w/h）的单位（用于"合成 / 升级"严格判定）
function Unit_FindFullyOverlapping(row, col, w, h)
    -- 在该 bbox 找到的相交单位中，找占位完全等于 (row,col,w,h) 的那个
    local list = Unit_FindIntersecting(row, col, w, h)
    for _, hd in ipairs(list) do
        local u = Unit_State.unit_by_handle[hd]
        if u and u.row == row and u.col == col and u.width == w and u.height == h then
            return u
        end
    end
    return nil
end

-- v7 round 7 (2026-05-15) — Issue 2 修复：扩展"完全重合"语义到"任一 bbox 完全 cover 另一 bbox"
--
-- 用户拍板：异种 lv_sum>6 / 同种满级 / 异种合成 miss / 不同占位 完全 cover 时 → 触发 Place_Replace
-- 老 Unit_FindFullyOverlapping 要求 row/col/w/h 完全相等，但用户场景：
--   场上 2×2 + 拖 1×1 → 1×1 落在 2×2 内任一格 → 视觉应允许替换
--   场上 1×1 + 拖 2×2 → 2×2 完全包住 1×1 → 视觉应允许替换
--
-- 新函数：source bbox (row,col,w,h) 与场上某单位 u 任一方完全 cover 另一方时即返回 u
-- 限制：bbox 内只能有 1 个相交单位（避免多单位 partial overlap 的歧义）
function Unit_FindFullyOverlapOrCovered(row, col, w, h)
    local list = Unit_FindIntersecting(row, col, w, h)
    if #list ~= 1 then return nil end  -- 多单位歧义 / 无单位 → 不算 cover
    local u = Unit_State.unit_by_handle[list[1]]
    if u == nil then return nil end

    -- 检查 source bbox cover u bbox：u 的四角全部在 source bbox 内
    local src_covers_u = (u.row >= row) and (u.row + u.height - 1 <= row + h - 1)
                        and (u.col >= col) and (u.col + u.width - 1 <= col + w - 1)
    -- 检查 u bbox cover source bbox：source 的四角全部在 u bbox 内
    local u_covers_src = (row >= u.row) and (row + h - 1 <= u.row + u.height - 1)
                        and (col >= u.col) and (col + w - 1 <= u.col + u.width - 1)

    if src_covers_u or u_covers_src then return u end
    return nil
end

-- ============ 单位创建 ============

-- 实例化单位（调 BattleBridge.Battle_SpawnUnit 拿 handle）
-- init_hp（卡片血量持久化 2026-05-22）：可选；传入则单位以该血量上场（clamp 到 1..max_hp），
--   用于背包卡带残血重新上场；不传 = 满血（按 lv 倍率算）。
function Unit_Spawn(npc_id, row, col, lv, init_hp)
    lv = lv or 1
    local npc = Unit_GetNpcRow(npc_id)
    if npc == nil then
        print(string.format("[unit] npc_id=%d not found", npc_id))
        return nil
    end
    local occupy_id = Unit_RowGetInt(npc, "occupy_id", 1)
    local occ = Unit_GetOccupy(occupy_id)
    if not Unit_CanFit(row, col, occ.width, occ.height) then
        print(string.format("[unit] CanFit fail (%d,%d) w=%d h=%d", row, col, occ.width, occ.height))
        return nil
    end
    if not Unit_IsAreaFree(row, col, occ.width, occ.height) then
        print(string.format("[unit] AreaFree fail (%d,%d) — occupied", row, col))
        return nil
    end

    -- C# 端 spawn
    if Battle_SpawnUnit == nil then
        print("[unit] Battle_SpawnUnit not injected")
        return nil
    end
    local handle = Battle_SpawnUnit(npc_id, row, col)
    if handle == nil or handle == 0 then return nil end

    -- 数值计算
    local max_lv     = Unit_RowGetInt(npc, "max_lv", 3)
    local base_hp    = Unit_RowGetInt(npc, "hp", 100)
    local base_atk   = Unit_RowGetInt(npc, "atk", 10)
    local hp_mul     = Unit_GetHpMul(lv, max_lv)
    local atk_mul    = Unit_GetAtkMul(lv, max_lv)
    local utype      = Unit_RowGetString(npc, "type", "utSoldier")
    local is_building= (utype == "utBuilding")
    local is_hero    = (utype == "utHero")

    local atk_range  = 0
    -- atk_mode / atk_type 是 Enum 列 → ConfigManager 已转 int（amMelee=0/amRanged=1/amMix=2，
    -- atPhysical=0/atMagic=1/atMix=2）。下游 attack_logic 按字符串名比较，故此处转回规范名。
    local atk_mode = Unit_EnumName(Unit_RowGetString(npc, "atk_mode", "amMelee"),
        { ["0"]="amMelee", ["1"]="amRanged", ["2"]="amMix" })
    local atk_type = Unit_EnumName(Unit_RowGetString(npc, "atk_type", "atPhysical"),
        { ["0"]="atPhysical", ["1"]="atMagic", ["2"]="atMix" })
    -- T192 (2026-05-21)：atk_shape 是 Enum 列（同 atk_mode 套路 int→name）
    -- asPoint=0 单点(N=param) / asArea=1 区域(S=param) / asLine=2 通道(W=param) / asAround=3 范围(S=param)
    local atk_shape = Unit_EnumName(Unit_RowGetString(npc, "atk_shape", "asPoint"),
        { ["0"]="asPoint", ["1"]="asArea", ["2"]="asLine", ["3"]="asAround" })
    local atk_shape_param = Unit_RowGetInt and Unit_RowGetInt(npc, "atk_shape_param", 1) or 1
    -- v5 (2026-05-23 value-system-design §3.1)：atk_range 读 npc.txt 列（默认 1）；
    -- 缺失/0 时按 atk_mode fallback（向后兼容旧无列数据），近战走 0 触怪取相邻 cell。
    atk_range = Unit_RowGetInt(npc, "atk_range", 0)
    if atk_range <= 0 then
        if     atk_mode == "amMelee"  then atk_range = 0  -- 近战触相邻
        elseif atk_mode == "amRanged" then atk_range = 4
        elseif atk_mode == "amMix"    then atk_range = 3 end
    end

    -- 卡片血量持久化（2026-05-22）：max_hp 永远按 lv 算满血；
    --   init_hp 传入（背包卡带残血上场）→ 当前 hp 用 init_hp clamp 到 1..max_hp；不传 → 满血。
    local full_hp = math.floor(base_hp * hp_mul)
    local spawn_hp = full_hp
    if init_hp ~= nil then
        spawn_hp = math.max(1, math.min(math.floor(init_hp), full_hp))
    end

    local unit = {
        handle    = handle,
        npc_id    = npc_id,
        lv        = lv,
        row       = row,
        col       = col,
        occupy_id = occupy_id,
        width     = occ.width,
        height    = occ.height,
        hp        = spawn_hp,
        max_hp    = full_hp,
        atk       = math.floor(base_atk * atk_mul),
        atk_speed = Unit_RowGetFloat(npc, "atk_speed", 1.0),
        atk_mode  = atk_mode,
        atk_type  = atk_type,
        atk_shape = atk_shape,
        atk_shape_param = atk_shape_param,
        element   = (Row_GetIntArray and Row_GetIntArray(npc, "element")) or {},  -- int[] list；空 = 无元素（视同 elNone）
        crit_rate = Unit_RowGetFloat(npc, "crit_rate", 0.05),
        armor_pierce = Unit_RowGetFloat(npc, "armor_pierce", 0),
        atk_range = atk_range,
        atk_cd    = 0,
        state     = "idle",
        sprite_key= Unit_RowGetString(npc, "sprite_key", ""),
        faction   = Unit_RowGetString(npc, "faction", "neutral"),
        is_building = is_building,
        is_hero   = is_hero,
        target_handle = 0,
    }
    Unit_State.unit_by_handle[handle] = unit

    -- 标占位
    Unit_ForEachOccupyCell(row, col, occ.width, occ.height, function(r, c)
        Unit_State.cells_occupied[Unit_Cell_Key(r, c)] = handle
    end)

    -- 设 sprite + 初始动画
    if Battle_SetSprite ~= nil and unit.sprite_key ~= "" then
        Battle_SetSprite(handle, unit.sprite_key)
    end
    if Battle_PlayAnim ~= nil then
        Battle_PlayAnim(handle, "idle")
    end
    Event_Emit(Events.TOWER_PLACED, handle, npc_id, lv)
    -- Task 2.8 羁绊：上场即扫描
    if Bond_CheckActivate then Bond_CheckActivate() end
    return unit
end

-- ============ 销毁 ============

function Unit_Destroy(handle)
    local u = Unit_State.unit_by_handle[handle]
    if u == nil then return end
    -- 清占位
    Unit_ForEachOccupyCell(u.row, u.col, u.width, u.height, function(r, c)
        if Unit_State.cells_occupied[Unit_Cell_Key(r, c)] == handle then
            Unit_State.cells_occupied[Unit_Cell_Key(r, c)] = nil
        end
    end)
    Unit_State.unit_by_handle[handle] = nil
    if Battle_DestroyUnit ~= nil then
        Battle_DestroyUnit(handle)
    end
    Event_Emit(Events.TOWER_SOLD, handle)
    -- Task 2.8 羁绊：下场重扫
    if Bond_CheckActivate then Bond_CheckActivate() end
end

-- ============ 移动（合成后重定位用，不含动画过渡）============

function Unit_MoveTo(handle, new_row, new_col)
    local u = Unit_State.unit_by_handle[handle]
    if u == nil then return false end
    if not Unit_CanFit(new_row, new_col, u.width, u.height) then return false end
    -- 检测无阻碍（自己当前占位除外）
    local saved_self = {}
    Unit_ForEachOccupyCell(u.row, u.col, u.width, u.height, function(r, c)
        local k = Unit_Cell_Key(r, c)
        if Unit_State.cells_occupied[k] == handle then
            saved_self[k] = handle
            Unit_State.cells_occupied[k] = nil
        end
    end)
    local free = Unit_IsAreaFree(new_row, new_col, u.width, u.height)
    if not free then
        -- 恢复占位
        for k, v in pairs(saved_self) do
            Unit_State.cells_occupied[k] = v
        end
        return false
    end
    u.row = new_row
    u.col = new_col
    Unit_ForEachOccupyCell(new_row, new_col, u.width, u.height, function(r, c)
        Unit_State.cells_occupied[Unit_Cell_Key(r, c)] = handle
    end)
    -- 同步 C# 位置
    if Battle_CellToWorldX ~= nil and Battle_CellToWorldY ~= nil and Battle_SetWorldPosition ~= nil then
        local wx = Battle_CellToWorldX(new_row, new_col)
        local wy = Battle_CellToWorldY(new_row, new_col)
        Battle_SetWorldPosition(handle, wx, wy)
    end
    return true
end

-- ============ 受伤（被攻击）============

-- attacker_handle: 0 = 无攻击者（buff DOT 等）
function Unit_TakeDamage(handle, dmg, is_crit, attacker_handle)
    local u = Unit_State.unit_by_handle[handle]
    if u == nil then return end
    if u.hp <= 0 then return end
    dmg = math.max(1, math.floor(dmg))
    u.hp = math.max(0, u.hp - dmg)
    -- 同步 hp 条
    if Battle_SetEnemyHpBar ~= nil then
        Battle_SetEnemyHpBar(handle, u.hp / math.max(1, u.max_hp))
    end
    -- 飘字 + hit feedback
    if Feedback_Hit ~= nil then
        Feedback_Hit(handle, is_crit or false, u.hp <= 0)
    end
    -- 被击方自身飘红字（测试观察用）
    if Feedback_DamageTaken ~= nil and Battle_CellToWorldX ~= nil then
        local wx = Battle_CellToWorldX(u.row, u.col)
        local wy = Battle_CellToWorldY(u.row, u.col)
        Feedback_DamageTaken(wx, wy, dmg)
    end
    if u.hp <= 0 then
        u.state = "die"
        if Battle_PlayAnim ~= nil then Battle_PlayAnim(handle, "die") end
        Event_Emit("UnitKilled", handle, u.npc_id)
        -- 延迟销毁（让死亡动画跑 0.6s）
        Timer_After(0.6, function()
            Unit_Destroy(handle)
        end)
    end
end

-- ============ 查询 ============

function Unit_GetByHandle(handle)
    return Unit_State.unit_by_handle[handle]
end

-- 全场单位列表（attack_logic / bond_manager 用）
function Unit_GetAllOnField()
    local list = {}
    for _, u in pairs(Unit_State.unit_by_handle) do
        if u and u.state ~= "die" then
            list[#list + 1] = u
        end
    end
    return list
end

-- 获取占据某 cell 的单位（含多格单位的非锚点 cell）
function Unit_GetByCell(row, col)
    local h = Unit_State.cells_occupied[Unit_Cell_Key(row, col)]
    if h == nil then return nil end
    return Unit_State.unit_by_handle[h]
end

function Unit_Count()
    local c = 0
    for _ in pairs(Unit_State.unit_by_handle) do c = c + 1 end
    return c
end

-- 重置（场景退出时调）
function Unit_ResetAll()
    for handle, _ in pairs(Unit_State.unit_by_handle) do
        if Battle_DestroyUnit ~= nil then
            Battle_DestroyUnit(handle)
        end
    end
    Unit_State.unit_by_handle = {}
    Unit_State.cells_occupied = {}
end

-- ============ Phase 2.2 — 单位类型枚举查询 ============
-- 三级 fallback：unit_kind → type → id 段位
-- 值域：uSoldier=0 / uHero=1 / uBuilding=2（与 Enum_UNIT_TYPE 对齐）
-- 缺失哨兵：-1（因为 0 是合法 uSoldier 不能作"缺失"）
local function _kind_by_id_range(npc_id)
    if npc_id >= 1 and npc_id <= 99 then return 0 end       -- uSoldier
    if npc_id >= 100 and npc_id <= 199 then return 1 end    -- uHero
    if npc_id >= 200 and npc_id <= 299 then return 2 end    -- uBuilding
    return 0
end

function Unit_GetKind(npc_id)
    if not Unit_GetNpcRow then return _kind_by_id_range(npc_id) end
    local row = Unit_GetNpcRow(npc_id)
    if row == nil then return _kind_by_id_range(npc_id) end
    local k = (Row_GetInt and Row_GetInt(row, "unit_kind", -1)) or -1
    if k >= 0 then return k end
    -- fallback: 读 type 列
    k = (Row_GetInt and Row_GetInt(row, "type", -1)) or -1
    if k >= 0 then return k end
    -- 最终 fallback: id 段位
    return _kind_by_id_range(npc_id)
end

-- ============ 梯度推导（v5 value-system-design §1.3）============
-- 4 档实力规格：1=兵种 / 2=蓝将 / 3=紫橙将 / 4=红将；建筑=0 不入梯度
-- 由 unit_kind + rarity 推导，不进 config 新列
local _RARITY_TO_TIER = {
    ["rRare"]=2, ["rEpic"]=3, ["rLegend"]=3, ["rMythic"]=4,
    ["2"]=2,     ["3"]=3,     ["4"]=3,       ["5"]=4,
}

function Unit_GetTier(unit)
    if unit == nil then return 0 end
    if unit.is_building then return 0 end
    if not unit.is_hero then return 1 end
    local npc = Unit_GetNpcRow(unit.npc_id)
    if npc == nil then return 0 end
    local rarity = Unit_RowGetString(npc, "rarity", "")
    return _RARITY_TO_TIER[rarity] or 0
end

-- 仅 tier==3 时返回 "3a"（紫 rEpic）/ "3b"（橙 rLegend），其他 tier 返回 nil
function Unit_GetTierSub(unit)
    if Unit_GetTier(unit) ~= 3 then return nil end
    local npc = Unit_GetNpcRow(unit.npc_id)
    if npc == nil then return nil end
    local rarity = Unit_RowGetString(npc, "rarity", "")
    if rarity == "rEpic"   or rarity == "3" then return "3a" end
    if rarity == "rLegend" or rarity == "4" then return "3b" end
    return nil
end

-- 启动期校验：type / unit_kind 不一致就告警
function Unit_ValidateKindSync()
    -- ConfigBridge 不在 Lua 全局，需走 CS.HeroDefense.Config.ConfigBridge
    local Bridge = CS and CS.HeroDefense and CS.HeroDefense.Config and CS.HeroDefense.Config.ConfigBridge
    if Bridge == nil then
        print("[unit] ValidateKindSync skip: ConfigBridge 不可达")
        return
    end
    local rows = Bridge.GetTableList("npc")
    if rows == nil then
        print("[unit] ValidateKindSync skip: npc 表为空")
        return
    end
    -- rows 是 C# List<Dictionary>，不能用 ipairs / #；用 .Count + 0-based 索引
    local count = rows.Count
    local mismatches = {}
    for i = 0, count - 1 do
        local row = rows[i]
        local id = Row_GetInt(row, "id", 0)
        local t  = Row_GetInt(row, "type", -1)
        local k  = Row_GetInt(row, "unit_kind", -1)
        if t >= 0 and k >= 0 and t ~= k then
            table.insert(mismatches, string.format("id=%d type=%d unit_kind=%d", id, t, k))
        end
    end
    if #mismatches > 0 then
        print("[unit] WARN type/unit_kind 不一致行（" .. #mismatches .. " 条）：")
        for _, m in ipairs(mismatches) do print("  " .. m) end
    else
        print("[unit] type/unit_kind 全部一致 (" .. count .. " 条)")
    end
end
