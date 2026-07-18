-- Game/lua/module/unit/unit_logic.lua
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

-- 批1c：从 state_seq json 串解出投射物贴图 key（"proj" 键）。
-- 例：{"idle":..,"attack":..,"proj":"proj_stone",..} → "proj_stone"；无 "proj" 键 → ""（C# 回退 arrow）
function Unit_ParseProjKey(state_seq_raw)
    if state_seq_raw == nil then return "" end
    local raw = tostring(state_seq_raw)
    if raw == "" then return "" end
    return string.match(raw, '"proj"%s*:%s*"([^"]*)"') or ""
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
-- v2 批2 2b (§C) 武将升级拆双键：HP 走 GameConfig.hero_lv_hp_mul {1:1.0,2:1.8,3:3.24}，
--   ATK 走 GameConfig.hero_lv_atk_mul {1:1.0,2:1.5,3:2.25}（原 hero_lv_attr_mul 单键 ×1.6 已作废）。
-- 兵种(已删卡片)/建筑仍走旧 max_lv≤3 线性表；按 is_hero 分流，防误伤建筑。
Unit_HeroLvHpMulCache = Unit_HeroLvHpMulCache or nil
Unit_HeroLvAtkMulCache = Unit_HeroLvAtkMulCache or nil

-- 通用读取：从 GameConfig 某 key 读 {"1":..,"2":..,"3":..} → 数组；读不到用 fallback。
local function Unit_LoadHeroLvMul(cfg_key, fallback)
    local tbl = { fallback[1], fallback[2], fallback[3] }
    local Bridge = CS and CS.HeroDefense and CS.HeroDefense.Config and CS.HeroDefense.Config.ConfigBridge
    if Bridge ~= nil then
        local row = Bridge.GetTableInfo("GameConfig", "key", cfg_key)
        if row ~= nil and Row_GetString ~= nil then
            local parsed = {}
            for k, v in string.gmatch(Row_GetString(row, "value", ""), '"([%w]+)"%s*:%s*([%d%.]+)') do
                parsed[tonumber(k)] = tonumber(v)
            end
            if parsed[1] then tbl = { parsed[1] or fallback[1], parsed[2] or fallback[2], parsed[3] or fallback[3] } end
        end
    end
    return tbl
end

function Unit_GetHeroHpLvMul()
    if Unit_HeroLvHpMulCache == nil then
        Unit_HeroLvHpMulCache = Unit_LoadHeroLvMul("hero_lv_hp_mul", { 1.0, 1.8, 3.24 })
    end
    return Unit_HeroLvHpMulCache
end

function Unit_GetHeroAtkLvMul()
    if Unit_HeroLvAtkMulCache == nil then
        Unit_HeroLvAtkMulCache = Unit_LoadHeroLvMul("hero_lv_atk_mul", { 1.0, 1.5, 2.25 })
    end
    return Unit_HeroLvAtkMulCache
end

function Unit_GetHpMul(lv, max_lv, is_hero)
    if is_hero then local t = Unit_GetHeroHpLvMul(); return t[lv] or t[#t] end
    if max_lv <= 3 then
        local tbl = { 1.0, 1.8, 3.2 }
        return tbl[lv] or tbl[#tbl]
    else
        local tbl = { 1.0, 1.4, 1.8, 2.3, 3.0 }
        return tbl[lv] or tbl[#tbl]
    end
end

function Unit_GetAtkMul(lv, max_lv, is_hero)
    if is_hero then local t = Unit_GetHeroAtkLvMul(); return t[lv] or t[#t] end  -- 武将 ATK 独立曲线（拆键）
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
-- from_stash（批3 3c 2026-06-14，可选第6参，默认 false/nil）：仅「从背包部署」落子才为 true。
--   true → spawn 末尾分发 Skill_OnDeploy（on_deploy 指挥战法只在背包部署瞬间触发；
--   网格内移动/合成产物/商店直落 不传 = 不触发）。调用方 place_logic 按 source.kind 区分。
function Unit_Spawn(npc_id, row, col, lv, init_hp, from_stash)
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
    local utype      = Unit_RowGetString(npc, "type", "utSoldier")
    -- P4 修复：type 是 Enum 列(存 int)，须按 int 比 UNIT_TYPE 枚举。
    --   旧 string 比较("1"=="utHero") 恒 false → is_hero/is_building 长期失效（Phase2 后武将 max_lv=3 才暴露：升级走错兵种曲线）。
    local utype_int  = Unit_RowGetInt(npc, "type", -1)
    local _UT        = _G.UNIT_TYPE or {}
    local is_building= (utype_int == (_UT.utBuilding or 2))
    local is_hero    = (utype_int == (_UT.utHero or 1))
    -- R4 (2026-06-11) 块2.1：器械 utEquipment=3（正交梯度，不进 tier；工兵合成产出）
    local is_equipment = (utype_int == (_UT.utEquipment or 3))
    local hp_mul     = Unit_GetHpMul(lv, max_lv, is_hero)
    local atk_mul    = Unit_GetAtkMul(lv, max_lv, is_hero)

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
    -- Phase6-C 羁绊生命%（五虎上将/盾墙坚壁 eHpPct）：spawn 时快照（后续羁绊变化不回溯已上场单位 — MVP 近似）
    local hp_syn = 1.0
    if Bond_GetBuffs ~= nil then local b = Bond_GetBuffs(); if b and b.hp_pct and b.hp_pct > 0 then hp_syn = hp_syn + b.hp_pct end end
    if Synergy_GetBuffs ~= nil then local s = Synergy_GetBuffs(); if s and s.hp_pct and s.hp_pct > 0 then hp_syn = hp_syn + s.hp_pct end end
    local full_hp = math.floor(base_hp * hp_mul * hp_syn)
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
        vs_building = Unit_RowGetFloat(npc, "vs_building", 1.0),  -- R5：对建筑/基地伤害乘子（块2.1）
        -- 批1c 三段式：出手帧→命中帧延迟比例（npc.atk_hit_pct，默认0.5；近战=结算帧/远程=发射帧）
        atk_hit_pct = Unit_RowGetFloat(npc, "atk_hit_pct", 0.5),
        -- 批1c：投射物贴图 key（state_seq 的 "proj" 键解出；缺省 "" → C# 回退 proj_key_default=arrow）
        proj_key  = Unit_ParseProjKey(Unit_RowGetString(npc, "state_seq", "")),
        atk_cd    = 0,
        state     = "idle",
        sprite_key= Unit_RowGetString(npc, "sprite_key", ""),
        faction   = Unit_RowGetString(npc, "faction", "neutral"),
        role      = Unit_RowGetString(npc, "role", ""),
        troop_type = Unit_RowGetInt(npc, "troop_type", 0),   -- Phase4 计数羁绊（Enum→int）
        is_building = is_building,
        is_hero   = is_hero,
        is_equipment = is_equipment,   -- R4：器械（正交不进 tier；不可收回/不可作素材）
        target_handle = 0,
    }
    Unit_State.unit_by_handle[handle] = unit

    -- §12 metric：武将部署到场记一次（算 deck_sig）
    if is_hero and Metric_NoteHeroDeployed ~= nil then Metric_NoteHeroDeployed(npc_id) end

    -- P0 (2026-05-31)：技能接通（破 Break B）—— 存 skill_ids + 注册 active_cd 技能到调度器
    unit.skill_ids = (Row_GetIntArray and Row_GetIntArray(npc, "skill_ids")) or {}
    if SkillActive_RegisterUnit ~= nil then
        SkillActive_RegisterUnit(handle, unit.skill_ids)
    end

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
    if Synergy_Recalc then Synergy_Recalc() end   -- Phase4 计数羁绊
    -- 批3 3c (A.1)：从背包部署落子 → 分发 on_deploy 指挥战法（spawn 完成后才打 → 判定顺序最先满足）
    if from_stash == true and Skill_OnDeploy ~= nil then
        Skill_OnDeploy(handle, unit.skill_ids)
    end
    return unit
end

-- ============ 销毁 ============

function Unit_Destroy(handle)
    local u = Unit_State.unit_by_handle[handle]
    if u == nil then return end
    -- 批1c：销毁（合成/出售/回收/死亡延迟）前取消挂起的出手，防 timer 在 handle 复用后误触
    if Attack_CancelPending ~= nil then Attack_CancelPending(u) end
    -- 批2 (2026-06-14)：销毁前取消施法前摇（清施法态 + 停落点预警圈，防 ring vfx 泄漏）
    if Skill_CancelCast ~= nil then Skill_CancelCast(u) end
    -- 清占位
    Unit_ForEachOccupyCell(u.row, u.col, u.width, u.height, function(r, c)
        if Unit_State.cells_occupied[Unit_Cell_Key(r, c)] == handle then
            Unit_State.cells_occupied[Unit_Cell_Key(r, c)] = nil
        end
    end)
    Unit_State.unit_by_handle[handle] = nil
    -- P0 (2026-05-31)：技能接通 —— 注销调度器计时 + 清该单位 buff（防 handle 复用残留）
    if SkillActive_UnregisterUnit ~= nil then SkillActive_UnregisterUnit(handle) end
    if Buff_ClearByHandle ~= nil then Buff_ClearByHandle(handle) end
    -- 批3 3c (A.1 step5)：清掉该单位「施加给别人」的永续 buff（on_deploy 光环 source_handle=本 handle）。
    --   死亡/收回单点（Unit_RecallToStash 走 Unit_Destroy → 此处统一清，避免重复/漏）。与 Buff_ClearByHandle 职责互补。
    if Buff_ClearBySourceHandle ~= nil then Buff_ClearBySourceHandle(handle) end
    if Battle_DestroyUnit ~= nil then
        Battle_DestroyUnit(handle)
    end
    Event_Emit(Events.TOWER_SOLD, handle)
    -- Task 2.8 羁绊：下场重扫
    if Bond_CheckActivate then Bond_CheckActivate() end
    if Synergy_Recalc then Synergy_Recalc() end   -- Phase4 计数羁绊
end

-- ============ R3b 双击收回（2026-06-11，设计块2.3 能力矩阵）============
-- 角色(武将/工兵=utSoldier/utHero)可双击收回背包；建筑/器械(kind>=2)不可。
-- 行走中 / 死亡窗口 / 背包满 → 拒绝。收回保留当前血量（Stash_AddCard hp 参数，
-- 2026-05-22 卡片血量持久化语义——重新上场不回血，堵"收回奶血"漏洞）。
function Unit_RecallToStash(handle)
    if Order_IsInteractionLocked ~= nil and Order_IsInteractionLocked() then return false end
    local u = Unit_State.unit_by_handle[handle]
    if u == nil then return false end
    -- 2026-06-14 用户：移动中也能双击回背包 → 先停下当前行走,再回收(不再拒绝)
    if u.moving and Unit_StopWalk ~= nil then
        Unit_StopWalk(handle)
        u = Unit_State.unit_by_handle[handle] or u
    end
    if u.state == "die" or (u.hp or 0) <= 0 then return false end
    if u.is_building or Unit_GetKind(u.npc_id) >= 2 then
        print("[unit] recall rejected: not recallable kind npc=" .. tostring(u.npc_id))
        if Feedback_RedDenied ~= nil then Feedback_RedDenied() end
        return false
    end
    if Stash_AddCard == nil then return false end
    local ok = Stash_AddCard(u.npc_id, u.lv or 1, u.source, u.hp)
    if not ok then
        print("[unit] recall rejected: stash full")
        if Feedback_RedDenied ~= nil then Feedback_RedDenied() end
        return false
    end
    Unit_Destroy(handle)
    if Feedback_VibrateSuccess ~= nil then Feedback_VibrateSuccess() end
    print(string.format("[unit] recall npc=%d lv=%s hp=%s -> stash", u.npc_id or 0, tostring(u.lv), tostring(u.hp)))
    return true
end

-- ============ 移动（合成后重定位用，不含动画过渡）============

-- skip_snap=true（R2 玩家移动 2026-06-11）：只做占格转移 + row/col 更新，不瞬移视觉位置
--   （视觉由 C# GridMover 沿路径走，见 Unit_WalkTo）。默认 nil/false = 原瞬移行为。
function Unit_MoveTo(handle, new_row, new_col, skip_snap)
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
    -- 同步 C# 位置（skip_snap=true 时跳过：视觉交给 GridMover 行走）
    if not skip_snap then
        -- 瞬移 = 行走取消（审查 D：升级/合成等即时重定位打断行走，C# 端 Battle_SetWorldPosition 同步停 GridMover）
        u.moving = nil
        if Battle_CellToWorldX ~= nil and Battle_CellToWorldY ~= nil and Battle_SetWorldPosition ~= nil then
            local wx = Battle_CellToWorldX(new_row, new_col)
            local wy = Battle_CellToWorldY(new_row, new_col)
            Battle_SetWorldPosition(handle, wx, wy)
        end
    end
    return true
end

-- 2026-06-14 用户设计：己方区内两个 1×1 单位"互相拖拽换位置"——占格表对调 + 各自 snap 视觉(瞬间,不走路)。
-- 仅 1×1(可移动卡全 1×1);任一在移动中则拒绝。Place_Resolve 在"己方区内拖到已占格且不可升级/合成"时调。
function Unit_SwapCells(ha, hb)
    if ha == nil or hb == nil or ha == hb then return false end
    local a = Unit_State.unit_by_handle[ha]
    local b = Unit_State.unit_by_handle[hb]
    if a == nil or b == nil then return false end
    if (a.width or 1) ~= 1 or (a.height or 1) ~= 1 or (b.width or 1) ~= 1 or (b.height or 1) ~= 1 then return false end
    if a.moving or b.moving then return false end
    local ar, ac, br, bc = a.row, a.col, b.row, b.col
    -- 占格表对调（1×1 各占一格）
    Unit_State.cells_occupied[Unit_Cell_Key(ar, ac)] = hb
    Unit_State.cells_occupied[Unit_Cell_Key(br, bc)] = ha
    a.row, a.col = br, bc
    b.row, b.col = ar, ac
    a.moving = nil; b.moving = nil
    -- snap 视觉到各自新格（瞬移=取消行走）
    if Battle_CellToWorldX ~= nil and Battle_CellToWorldY ~= nil and Battle_SetWorldPosition ~= nil then
        Battle_SetWorldPosition(ha, Battle_CellToWorldX(br, bc), Battle_CellToWorldY(br, bc))
        Battle_SetWorldPosition(hb, Battle_CellToWorldX(ar, ac), Battle_CellToWorldY(ar, ac))
    end
    return true
end

-- ============ R2 玩家移动：沿路径行走（2026-06-11，设计块2.2）============

-- 寻路 blocked 判定：排除 self_handle 自己的占位，其余单位占的格不可通行。
function Unit_PathBlockedFn(self_handle)
    return function(r, c)
        local occ = Unit_State.cells_occupied[Unit_Cell_Key(r, c)]
        return occ ~= nil and occ ~= self_handle
    end
end

-- 行走版移动（拖拽落手用）。占格时序（findings「R2 占格时序」）：
--   起步即把占格 + row/col 转移到目标格（Unit_MoveTo skip_snap，目标格立刻被自己锁住、防他人落子），
--   视觉由 C# GridMover 沿路径逐格走（GameConfig.unit_move_speed），到达回调 Unit_OnWalkArrived。
--   MVP 简化：行走期间战斗按目标格判定（攻击/被索敌用 row/col）；逐格占格/撞停留 R2 收尾（需敌方卡，R6）。
-- 返回 false = 原地不动（无路径/占格失败/正在移动）。
function Unit_WalkTo(handle, new_row, new_col)
    local u = Unit_State.unit_by_handle[handle]
    if u == nil then return false end
    if u.moving then return false end
    if u.state == "die" or (u.hp or 0) <= 0 then return false end  -- 审查 B：die 窗口（0.6s 延迟销毁）尸体不可走
    local from_r, from_c = u.row, u.col
    if from_r == new_row and from_c == new_col then return true end
    -- 多格单位不走寻路（设计块2.4-(2) 可移动卡全 1×1；建筑 movable=false 不进拖拽）→ 退回瞬移
    if Path_Find == nil or u.width ~= 1 or u.height ~= 1 then
        return Unit_MoveTo(handle, new_row, new_col)
    end
    local path = Path_Find(from_r, from_c, new_row, new_col, Unit_PathBlockedFn(handle))
    if path == nil then return false end                       -- 不可达 → 拒绝（eval 已显红，此为兜底）
    if not Unit_MoveTo(handle, new_row, new_col, true) then return false end  -- 占格先行转移
    if Battle_UnitWalkPath ~= nil then
        u.moving = true
        u.cur_row, u.cur_col = from_r, from_c   -- 2026-06-14 起步"当前格"=出发格;每到一格 Unit_OnWalkStep 更新(战斗索敌/拖拽预览用)
        -- 批1c：开始行走 → 取消挂起的出手（行走期间不应在 t_hit 隔空结算）
        if Attack_CancelPending ~= nil then Attack_CancelPending(u) end
        u.walk_seq = (u.walk_seq or 0) + 1
        local seq = u.walk_seq
        -- 朝向交给 C# GridMover 的首段/拐弯回调处理，避免按最终列数预设导致第一段方向错误。
        if Battle_PlayAnim ~= nil then Battle_PlayAnim(handle, "walk") end
        local parts = {}
        for i = 2, #path do parts[#parts + 1] = string.format("%d,%d", path[i].r, path[i].c) end
        Battle_UnitWalkPath(handle, table.concat(parts, ";"))
        -- 审查 A：watchdog 兜底——C# 回调缺席（桥静默失败/回调异常）时清 moving，防单位永久不可拖。
        -- 预算 1s/格（2.5 u/s 下 ~2x 余量）+3s；walk_seq 防 stale watchdog 误清后续行走。
        if Timer_After ~= nil then
            Timer_After(#path * 1.0 + 3.0, function()
                local uu = Unit_State.unit_by_handle[handle]
                if uu ~= nil and uu.moving and uu.walk_seq == seq then
                    print(string.format("[unit] walk watchdog: handle=%d 回调缺席，强制落位", handle))
                    Unit_OnWalkArrived(handle)
                end
            end)
        end
    elseif Battle_SetWorldPosition ~= nil and Battle_CellToWorldX ~= nil then
        -- 桥不可用（热更老包）→ 占格已转移，视觉直接 snap 兜底
        Battle_SetWorldPosition(handle, Battle_CellToWorldX(new_row, new_col), Battle_CellToWorldY(new_row, new_col))
    end
    print(string.format("[unit] walk handle=%d (%d,%d)->(%d,%d) len=%d", handle, from_r, from_c, new_row, new_col, #path))
    return true
end

-- 2026-06-18 用户：非己方区"走过去合成" —— 场上单位 A 拖到可合成单位 B 上 → A 沿路径走到 B 格，
--   到达回调 Unit_OnWalkArrived 里再合成。与 Unit_WalkTo 区别：①不在起步把占格转移到 B 格（B 还占着）
--   → A 行走期间逻辑仍占原格；②寻路 blocked 额外排除 B，让 B 格成为合法终点。
-- 返回 false = 不可达/非法（上游 Place_Resolve 据此弹回；eval 黄/绿仅为"可合"提示）。
function Unit_WalkToMerge(a_handle, b_handle)
    local a = Unit_State.unit_by_handle[a_handle]
    local b = Unit_State.unit_by_handle[b_handle]
    if a == nil or b == nil then return false end
    if a.moving then return false end
    if a.state == "die" or (a.hp or 0) <= 0 then return false end
    if Path_Find == nil or a.width ~= 1 or a.height ~= 1 then return false end  -- 仅 1×1 走寻路合成
    local from_r, from_c = a.row, a.col
    local to_r, to_c = b.row, b.col
    if from_r == to_r and from_c == to_c then return false end
    -- 寻路 blocked：排除 A 自己 + B（B 格是终点，必须可达）
    local blocked = function(r, c)
        local occ = Unit_State.cells_occupied[Unit_Cell_Key(r, c)]
        return occ ~= nil and occ ~= a_handle and occ ~= b_handle
    end
    local path = Path_Find(from_r, from_c, to_r, to_c, blocked)
    if path == nil then return false end                       -- 不可达 → 拒绝（弹回）
    a.pending_merge = { target = b_handle, row = to_r, col = to_c }  -- 到达即结算
    a.moving = true
    a.cur_row, a.cur_col = from_r, from_c
    if Attack_CancelPending ~= nil then Attack_CancelPending(a) end
    a.walk_seq = (a.walk_seq or 0) + 1
    local seq = a.walk_seq
    -- 朝向交给 C# GridMover 的首段/拐弯回调处理，避免按最终列数预设导致第一段方向错误。
    if Battle_PlayAnim ~= nil then Battle_PlayAnim(a_handle, "walk") end
    if Battle_UnitWalkPath ~= nil then
        local parts = {}
        for i = 2, #path do parts[#parts + 1] = string.format("%d,%d", path[i].r, path[i].c) end
        Battle_UnitWalkPath(a_handle, table.concat(parts, ";"))
        if Timer_After ~= nil then
            Timer_After(#path * 1.0 + 3.0, function()
                local uu = Unit_State.unit_by_handle[a_handle]
                if uu ~= nil and uu.moving and uu.walk_seq == seq then
                    print(string.format("[unit] walk-merge watchdog: handle=%d 回调缺席，强制到达", a_handle))
                    Unit_OnWalkArrived(a_handle)
                end
            end)
        end
    else
        -- 桥不可用（热更老包）→ 直接到达结算（无行走动画，合成仍生效）
        Unit_OnWalkArrived(a_handle)
    end
    print(string.format("[unit] walk-merge handle=%d (%d,%d)->B%d(%d,%d) len=%d",
        a_handle, from_r, from_c, b_handle, to_r, to_c, #path))
    return true
end

-- C# GridMover 段方向回调（2026-06-11 四方向移动）：dir 0=右 1=左 2=上 3=下（段主轴判定，拐弯才调）。
-- 上下段播 walk_up/walk_down（缺帧时 Battle_PlayAnim 自动回退侧面 walk）；左右段播 walk + flipX 镜像。
-- 纵向缺专用帧时固定朝右，避免继承旧攻击/拖拽朝向导致竖向移动看起来随机翻转。
function Unit_OnWalkSegment(handle, dir)
    local u = Unit_State.unit_by_handle[handle]
    if u == nil or not u.moving or u.state == "die" then return end
    local anim = "walk"
    if dir == 2 then anim = "walk_up"
    elseif dir == 3 then anim = "walk_down" end
    if Battle_SetUnitFacing ~= nil then
        if dir == 1 then
            Battle_SetUnitFacing(handle, false)
        else
            Battle_SetUnitFacing(handle, true)
        end
    end
    if Battle_PlayAnim ~= nil then Battle_PlayAnim(handle, anim) end
end

-- 2026-06-14 用户：C# GridMover 每到一格回调。更新"当前格" u.cur_row/cur_col → 战斗(Enemy_PickTarget)按真实格索敌
-- (修"走路时卡片按 walk 目标格被攻击");拖拽中(本单位被拖)走到新格 → 刷新路径预览(光标不动也刷)。
function Unit_OnWalkStep(handle, r, c)
    local u = Unit_State.unit_by_handle[handle]
    if u == nil then return end
    u.cur_row, u.cur_col = r, c
    if u.state ~= "die" and (u.hp or 0) > 0 and Occupy_OnOwnUnitStep ~= nil then
        Occupy_OnOwnUnitStep(handle, r, c)
    end
    if Drag_State ~= nil and Drag_State.source ~= nil
        and Drag_State.source.from_handle == handle and Drag_RefreshMovePath ~= nil then
        Drag_RefreshMovePath()
    end
end

-- C# GridMover 到达回调：清 moving + 精确落位（消 MoveTowards 残差）+ 切回 idle
function Unit_OnWalkArrived(handle)
    local u = Unit_State.unit_by_handle[handle]
    if u == nil then return end
    u.moving = nil
    -- 2026-06-18：走过去合成 —— A 走到 B 格，到达即结算挂起的合成（A 去向由 Unit_ResolveWalkMerge 处理）。
    local pm = u.pending_merge
    if pm ~= nil then
        u.pending_merge = nil
        if u.state ~= "die" and (u.hp or 0) > 0 then
            Unit_ResolveWalkMerge(handle, pm)
            return
        end
    end
    if u.state == "die" then return end  -- 审查 H：途中死亡的单位不 snap 不切 idle（保 die 动画到销毁）
    if Battle_SetWorldPosition ~= nil and Battle_CellToWorldX ~= nil and Battle_CellToWorldY ~= nil then
        Battle_SetWorldPosition(handle, Battle_CellToWorldX(u.row, u.col), Battle_CellToWorldY(u.row, u.col))
    end
    if Battle_PlayAnim ~= nil then Battle_PlayAnim(handle, "idle") end
end

-- 2026-06-18：走过去合成的到达结算。A 已视觉走到 B 格；校验 B 仍在该格且仍可合成 → Merge_Upgrade/Synth；
--   否则取消合成 → A 落到 B 格（B 已空）或停回原逻辑格。pm = { target=B handle, row, col }。
function Unit_ResolveWalkMerge(a_handle, pm)
    local a = Unit_State.unit_by_handle[a_handle]
    if a == nil then return end
    local b = Unit_State.unit_by_handle[pm.target]
    local br, bc = pm.row, pm.col
    if b ~= nil and (b.hp or 0) > 0 and b.row == br and b.col == bc then
        local same_kind = b.npc_id == a.npc_id
        local same_lv   = b.lv == (a.lv or 1)
        local max_lv    = (Synthesis_GetMaxLv and Synthesis_GetMaxLv(b.npc_id)) or 3
        -- 用 A 的实时数据构造 source（Merge_* 用 source.from_handle 删 A）
        local source = { kind = "unit_field", from_handle = a_handle, id = a.npc_id, lv = a.lv, hp = a.hp, w = 1, h = 1 }
        if same_kind and same_lv and b.lv < max_lv then
            if Merge_Upgrade ~= nil and Merge_Upgrade(b, source) then
                if Feedback_VibrateSuccess ~= nil then Feedback_VibrateSuccess() end
                return
            end
        else
            local eng_pair = Merge_IsEngineerPair ~= nil and Merge_IsEngineerPair(a.npc_id, b.npc_id)
            if (not same_kind or eng_pair) and Merge_CanSynthesize and Merge_CanSynthesize(a.npc_id, b.npc_id)
                and Merge_Synth ~= nil and Merge_Synth(b, source, br, bc) then
                if Feedback_VibrateSuccess ~= nil then Feedback_VibrateSuccess() end
                return
            end
        end
    end
    -- 取消合成（B 没了/移走/不可合）→ A 落到目标格（B 已空），占不到则停回原逻辑格 + snap 视觉
    print(string.format("[unit] walk-merge canceled handle=%d → (%d,%d)", a_handle, br, bc))
    if not (Unit_MoveTo ~= nil and Unit_MoveTo(a_handle, br, bc)) then
        if Battle_SetWorldPosition ~= nil and Battle_CellToWorldX ~= nil and Battle_CellToWorldY ~= nil then
            Battle_SetWorldPosition(a_handle, Battle_CellToWorldX(a.row, a.col), Battle_CellToWorldY(a.row, a.col))
        end
    end
    if Battle_PlayAnim ~= nil then Battle_PlayAnim(a_handle, "idle") end
end

-- 2026-06-14 用户：移动中的单位被再拖 / 双击回收 → 停在【当前视觉格】(不回 walk 目标!)。
-- 坑(用户纠正):逻辑 row/col 在 Unit_WalkTo 起步时已转移到 walk 目标 → 旧实现 snap 回 row/col = 瞬移到目标(错)。
-- 正解:C# Battle_GetUnitCellAndStop 读 transform 当前格 + 停 GridMover → 返回 cellId;
--   Unit_MoveTo 把占格/row/col 从 walk 目标转移到当前格 + snap(=停在它走到一半的那格,后续从此格重算移动)。
-- 递增 walk_seq 作废在途 watchdog/GridMover 迟到回调。幂等(非 moving 直接返回)。
function Unit_StopWalk(handle)
    local u = Unit_State.unit_by_handle[handle]
    if u == nil then return false end
    if not u.moving then return true end
    u.pending_merge = nil                -- 2026-06-18：中途被再拖/双击回收 → 取消挂起的"走过去合成"
    u.walk_seq = (u.walk_seq or 0) + 1   -- 作废在途 watchdog / GridMover 迟到回调
    local cur_r, cur_c = u.row, u.col     -- 兜底=逻辑格(桥不可用时)
    if Battle_GetUnitCellAndStop ~= nil then
        local cid = Battle_GetUnitCellAndStop(handle)   -- 读当前视觉格 cellId + 停 GridMover
        if cid ~= nil and cid >= 0 then
            local cols = (GridState_State and GridState_State.cols) or 10
            cur_r = math.floor(cid / cols) + 1
            cur_c = (cid % cols) + 1
        end
    end
    -- 占格/row/col 从 walk 目标转移到当前格(Unit_MoveTo:清自占→检 free→占新→snap 视觉→moving=nil)。
    -- 当前格被占(罕见并发)→ Unit_MoveTo 失败,兜底:仅清 moving + snap 回逻辑格(保持有效占位)。
    if not Unit_MoveTo(handle, cur_r, cur_c) then
        u.moving = nil
        if Battle_SetWorldPosition ~= nil and Battle_CellToWorldX ~= nil and Battle_CellToWorldY ~= nil then
            Battle_SetWorldPosition(handle, Battle_CellToWorldX(u.row, u.col), Battle_CellToWorldY(u.row, u.col))
        end
    end
    if Battle_PlayAnim ~= nil then Battle_PlayAnim(handle, "idle") end
    print(string.format("[unit] stop walk handle=%d @当前格(%d,%d)", handle, u.row, u.col))
    return true
end

-- 2026-06-14 用户：拖拽中按卡片"当前格"动态算路径。
-- 移动中单位 row/col = walk 目标(占格先行转移),真实位置要读 transform(C# Battle_GetUnitCell,只读不停);
-- 非移动 → 直接 row/col。返回 r, c(单位不存在返回 nil)。
function Unit_GetCurrentCell(handle)
    local u = Unit_State.unit_by_handle[handle]
    if u == nil then return nil end
    if u.moving then
        -- 优先 per-cell 跟踪的当前格(Unit_OnWalkStep 更新,便宜);未就绪回退读 transform(Battle_GetUnitCell)
        if u.cur_row ~= nil then return u.cur_row, u.cur_col end
        if Battle_GetUnitCell ~= nil then
            local cid = Battle_GetUnitCell(handle)
            if cid ~= nil and cid >= 0 then
                local cols = (GridState_State and GridState_State.cols) or 10
                return math.floor(cid / cols) + 1, (cid % cols) + 1
            end
        end
    end
    return u.row, u.col
end

-- ============ 受伤（被攻击）============

-- attacker_handle: 0 = 无攻击者（buff DOT 等）
function Unit_TakeDamage(handle, dmg, is_crit, attacker_handle)
    local u = Unit_State.unit_by_handle[handle]
    if u == nil then return end
    if u.hp <= 0 then return end
    dmg = math.max(1, math.floor(dmg))
    -- P1 (2026-06-01)：etDamageAmp 减伤/易伤（友方一般 value<0=红将全体减伤光环；>0=被易伤）
    if Buff_GetDamageAmp ~= nil then
        local amp = Buff_GetDamageAmp(handle)
        if amp ~= 0 then dmg = math.max(1, math.floor(dmg * (1 + amp))) end
    end
    -- P3 (2026-06-01)：护盾吸收（etShield，u.shield；红/紫防御将全体护盾）
    if u.shield and u.shield > 0 then
        local absorbed = math.min(u.shield, dmg)
        u.shield = u.shield - absorbed
        dmg = dmg - absorbed
    end
    u.hp = math.max(0, u.hp - dmg)
    -- 批3 3c (A.4)：受击且存活 → on_dmg_taken 保命战法（致死那击不触发，已经死了无意义救场）。
    --   节流由 trigger_param cd 控（保命型必带 cd，防每击触发）。
    if u.hp > 0 and Skill_OnDmgTaken ~= nil and u.handle ~= nil then
        Skill_OnDmgTaken(u.handle)
    end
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
        -- 批1c 军规6：死亡先取消挂起的出手（pending_strike），避免尸体在 t_hit 仍结算
        if Attack_CancelPending ~= nil then Attack_CancelPending(u) end
        -- 批2 (2026-06-14)：死亡取消施法前摇（投放 timer 到点会复验死亡空跑；此处先清预警圈）
        if Skill_CancelCast ~= nil then Skill_CancelCast(u) end
        if Battle_PlayAnim ~= nil then Battle_PlayAnim(handle, "die") end
        Event_Emit("UnitKilled", handle, u.npc_id)
        -- 延迟销毁（让死亡动画播完）：批1c 用 die 动画实播秒数，GetAnimLen 返 0/缺桥 → 回落 0.6s
        local die_delay = 0.6
        if Battle_GetAnimLen ~= nil then
            local d = Battle_GetAnimLen(handle, "die", 1) or 0
            if d > 0 then die_delay = d end
        end
        Timer_After(die_delay, function()
            Unit_Destroy(handle)
        end)
    end
end

-- ============ 查询 ============

-- P3 (2026-06-01)：友军回血（辅助 HOT / 一次性治疗 用；Buff_OnTick etHeal 也调此）
function Unit_Heal(handle, amount)
    local u = Unit_State.unit_by_handle[handle]
    if u == nil or u.hp == nil or u.hp <= 0 then return end
    amount = math.floor(amount or 0)
    if amount <= 0 then return end
    u.hp = math.min(u.max_hp or u.hp, u.hp + amount)
    if Battle_SetEnemyHpBar ~= nil then
        Battle_SetEnemyHpBar(handle, u.hp / math.max(1, u.max_hp or 1))
    end
end

-- P3 (2026-06-01)：友军护盾（etShield；u.shield 在 Unit_TakeDamage 先于 hp 吸收）。dur>0 到期清残盾。
function Unit_AddShield(handle, hp, dur)
    local u = Unit_State.unit_by_handle[handle]
    if u == nil then return end
    hp = math.floor(hp or 0)
    if hp <= 0 then return end
    u.shield = (u.shield or 0) + hp
    if dur and dur > 0 and Buff_Add ~= nil then
        Buff_Add(handle, 12, hp, dur, function()
            local uu = Unit_State.unit_by_handle[handle]
            if uu then uu.shield = math.max(0, (uu.shield or 0) - hp) end
        end, 0, "fx:Shield")
    end
end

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
    if npc_id >= 300 and npc_id <= 399 then return 3 end    -- uEquipment（R4 器械段）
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
    if unit.is_equipment then return 0 end   -- R4 块2.1：器械正交梯度，不进 tier 1-4（与建筑同）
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
