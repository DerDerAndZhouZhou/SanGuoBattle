-- Game/lua/module/grid/grid_state.lua
-- 网格单格血量系统 + 基地目标格（R1d 删逐格解锁；R1e 加基地目标格+单一血量源 2026-06-10）
--
-- 职责：
--   - in-grid 单格：hp / max_hp（grid.tab cell_hp，0=不可破）/ attackable / is_camp
--   - 基地目标格（块1-D1.3）：网格外 rows5-6、己方 col=0 / 敌方 col=cols+1，每侧 2 格 1 逻辑血量池。
--     是【唯一基地血量真相源】（R1e 把 Camp_State.hp 整体迁来；城墙图 poll Base_State 切帧；
--     怪打空己方基地=失败、打空敌方基地=胜利）。
--
-- 接口：
--   GridState_Init(grid_id)              Battle_OnSceneReady 调（内含基地格注入；需 Camp_Init 先行供 max_hp）
--   GridState_GetCell(r, c)              → cell（含基地格 marker）
--   GridState_IsAttackable(r, c)         怪是否可攻击此格
--   GridState_TakeDamage(r, c, d)        怪打格（基地格 → 路由 GridState_DamageBase）
--   GridState_DamageBase(side, d)        基地受伤单一入口（side='own'/'enemy'；Camp_TakeDamage 重定向到此）
--   GridState_GetBaseHp(side) / GetBaseMaxHp(side) / IsBaseAlive(side) / RefillBase(side, hp)
--   Base_State.{left,right}_{hp,max_hp}  城墙 CampVisualController poll 读
--
-- 命名约定：AGENTS.md §6  GridState_* 全局 / GridState_State 幂等

GridState_State = GridState_State or {
    rows = 0,
    cols = 0,
    cells = {},              -- {[key] = cell}
    cell_hp_cfg = 0,
    attackable_cfg = false,
    own_base_col = 0,        -- 己方基地格列（网格外左，col=0）
    enemy_base_col = 0,      -- 敌方基地格列（网格外右，col=cols+1）
    base_rows = { 5, 6 },    -- 基地目标格所占行（块1-D1.3：rows5-6；数值/可配留 R7）
}

-- 城墙图 poll 源 + 基地血量真相（R1e）。CampVisualController 读 left_*/right_*。
Base_State = Base_State or {
    left_hp = 0, left_max_hp = 0,    -- 己方基地（左）
    right_hp = 0, right_max_hp = 0,  -- 敌方基地（右）
}

-- _key 余量 r*1000+c：基地格 col=0 / col=cols+1 与 in-grid（cols<1000）无碰撞
local function _key(r, c) return r * 1000 + c end

-- ============ 初始化 ============

function GridState_Init(grid_id)
    GridState_State.cells = {}

    if CS == nil or CS.HeroDefense == nil or CS.HeroDefense.Config == nil then
        print("[grid_state] ConfigBridge 不可用，跳过 init")
        return
    end
    local cfg = CS.HeroDefense.Config.ConfigBridge
    local row = cfg.GetTableInfo("grid", "id", tostring(grid_id))
    if row == nil then
        print(string.format("[grid_state] grid_id=%s row 未找到", tostring(grid_id)))
        return
    end

    GridState_State.rows = (Row_GetInt and Row_GetInt(row, "rows", 8)) or 8
    GridState_State.cols = (Row_GetInt and Row_GetInt(row, "cols", 12)) or 12
    GridState_State.cell_hp_cfg = (Row_GetInt and Row_GetInt(row, "cell_hp", 0)) or 0
    GridState_State.attackable_cfg = (Row_GetBool and Row_GetBool(row, "attackable", false)) or false

    -- 营帐格固定标记（v7 双基地在网格外 → camp_rect 置空 → in_camp 恒 false → 全格可部署）
    local arr = Row_GetIntArray and Row_GetIntArray(row, "camp_rect") or {}
    local cx = arr[1] or 0
    local cy = arr[2] or 0
    local cw = arr[3] or 0
    local ch = arr[4] or 0

    -- in-grid 1..Rows×1..Cols
    for r = 1, GridState_State.rows do
        for c = 1, GridState_State.cols do
            local in_camp = (r >= cx and r < cx + cw and c >= cy and c < cy + ch)
            GridState_State.cells[_key(r, c)] = {
                hp         = GridState_State.cell_hp_cfg,
                max_hp     = GridState_State.cell_hp_cfg,
                attackable = GridState_State.attackable_cfg,
                is_camp    = in_camp,
            }
        end
    end

    _init_base_cells()

    print(string.format("[grid_state] init grid_id=%s rows=%d cols=%d cell_hp=%d attackable=%s base_hp=%d(own col=%d/enemy col=%d)",
        tostring(grid_id), GridState_State.rows, GridState_State.cols,
        GridState_State.cell_hp_cfg, tostring(GridState_State.attackable_cfg),
        Base_State.left_max_hp, GridState_State.own_base_col, GridState_State.enemy_base_col))

    -- T202：cell 视觉样式推 C#（R1d 保留；R1f 三区淡色复用）
    if Battle_SetGridVisualStyle ~= nil then
        local style = (Mode_GetCellVisualStyle and Mode_GetCellVisualStyle()) or "transparent"
        Battle_SetGridVisualStyle(style)
    end
end

-- 注入基地目标格（网格外 rows5-6，己方 col=0 / 敌方 col=cols+1，每侧 1 逻辑血量池）
-- 基地 max_hp 取 camp.tab（Camp_GetMaxHp，配置驱动）；Camp_Init 先于 GridState_Init 故已就位。
function _init_base_cells()
    local maxhp = (Camp_GetMaxHp and Camp_GetMaxHp()) or 0
    if maxhp <= 0 then maxhp = 300 end  -- 兜底（camp 未就位时）
    GridState_State.own_base_col = 0
    GridState_State.enemy_base_col = GridState_State.cols + 1

    for _, r in ipairs(GridState_State.base_rows) do
        GridState_State.cells[_key(r, GridState_State.own_base_col)] =
            { attackable = true, is_camp = false, is_base = true, side = "own" }
        GridState_State.cells[_key(r, GridState_State.enemy_base_col)] =
            { attackable = true, is_camp = false, is_base = true, side = "enemy" }
    end
    Base_State.left_hp  = maxhp; Base_State.left_max_hp  = maxhp
    Base_State.right_hp = maxhp; Base_State.right_max_hp = maxhp
end

-- ============ 查询 ============

function GridState_GetCell(r, c)
    return GridState_State.cells[_key(r, c)]
end

function GridState_IsAttackable(r, c)
    local cell = GridState_GetCell(r, c)
    if cell == nil then return false end
    if cell.is_base then return GridState_IsBaseAlive(cell.side) end
    return cell.attackable == true and (cell.hp or 0) > 0
end

-- ============ 基地血量（单一真相源；Camp_State.hp 已迁此）============

function GridState_GetBaseHp(side)
    if side == "enemy" then return Base_State.right_hp or 0 end
    return Base_State.left_hp or 0
end

function GridState_GetBaseMaxHp(side)
    if side == "enemy" then return Base_State.right_max_hp or 0 end
    return Base_State.left_max_hp or 0
end

function GridState_IsBaseAlive(side)
    return GridState_GetBaseHp(side) > 0
end

-- 基地受伤单一入口（side='own'/'enemy'）。怪打基地（reach 末点 / 近战）全经此（Camp_TakeDamage 重定向）。
-- 己方基地打空 = 玩家失败；敌方基地打空 = 胜利（通关现无玩家攻击敌基地的途径，留 R5/R6）。
function GridState_DamageBase(side, dmg)
    side = side or "own"
    dmg = dmg or 0
    if dmg <= 0 then return end
    local is_enemy = (side == "enemy")
    local hp = is_enemy and (Base_State.right_hp or 0) or (Base_State.left_hp or 0)
    if hp <= 0 then return end
    hp = math.max(0, hp - dmg)
    local maxhp
    if is_enemy then Base_State.right_hp = hp; maxhp = Base_State.right_max_hp
    else Base_State.left_hp = hp; maxhp = Base_State.left_max_hp end

    -- 批3 无伤波次奖励数据源：己方基地实际掉血 → emit（wave_manager 订阅置本波掉血标志）。
    -- 解耦：grid_state 不直接耦合 Wave_State，走现有 Event_Emit 基础设施。
    if not is_enemy and Event_Emit ~= nil then
        Event_Emit("OwnBaseDamaged", dmg)
    end

    -- 事件（城墙 poll Base_State，不依赖此事件；emit 供未来订阅 + 飘字/反馈）
    if Event_Emit ~= nil then
        local rep_r = GridState_State.base_rows[1] or 5
        local rep_c = is_enemy and GridState_State.enemy_base_col or GridState_State.own_base_col
        Event_Emit("GridCellDamaged", rep_r, rep_c, hp, maxhp or 0)
        Event_Emit("CampHpChanged", hp, maxhp or 0)  -- 兼容旧 UI/监听（castle_hp 已废，但 HUD 可能仍订阅）
    end

    if hp <= 0 then
        if Event_Emit ~= nil then Event_Emit("GridCellDestroyed", rep_r, rep_c) end
        if is_enemy then
            if Battle_OnVictory ~= nil then Battle_OnVictory() end
        else
            if Battle_OnFailed ~= nil then Battle_OnFailed("base_destroyed") end
        end
    end
end

-- 复活回血等用：直接设基地血量
function GridState_RefillBase(side, hp)
    local is_enemy = (side == "enemy")
    local maxhp = is_enemy and Base_State.right_max_hp or Base_State.left_max_hp
    hp = math.min(hp or maxhp, maxhp)
    if is_enemy then Base_State.right_hp = hp else Base_State.left_hp = hp end
    if Event_Emit ~= nil then Event_Emit("CampHpChanged", hp, maxhp or 0) end
end

-- ============ 攻击 / 伤害 ============

-- 怪攻击格子时调。基地格 → 路由 GridState_DamageBase（单一血量源）；普通格 → cell.hp。
function GridState_TakeDamage(r, c, dmg)
    local cell = GridState_GetCell(r, c)
    if cell == nil then return end
    if cell.is_base then
        GridState_DamageBase(cell.side, dmg)
        return
    end
    if not cell.attackable then return end
    if (cell.hp or 0) <= 0 then return end
    cell.hp = math.max(0, cell.hp - dmg)
    if Event_Emit ~= nil then
        Event_Emit("GridCellDamaged", r, c, cell.hp, cell.max_hp)
    end
    if cell.hp <= 0 then
        if Event_Emit ~= nil then Event_Emit("GridCellDestroyed", r, c) end
    end
end

-- ============ 清理 ============

function GridState_ResetAll()
    GridState_State.cells = {}
end

