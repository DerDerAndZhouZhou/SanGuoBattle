-- Game/lua/gameplay/grid_state.lua
-- T194 (2026-05-21) — 网格三状态系统
--
-- 职责：维护每个格子的运行时状态：
--   - hp / max_hp：单格生命值（grid.txt cell_hp，0=不可破坏）
--   - locked：是否锁住（init_unlocked_cells 之外的全锁）
--   - unlocking：解锁中（解锁卡放入后到 timer 结束）
--   - attackable：怪是否可攻击此格（grid.txt attackable，false=怪无视）
--
-- 接口：
--   GridState_Init(grid_id)        Battle_OnSceneReady 调
--   GridState_GetCell(r, c)        → {hp, max_hp, locked, unlocking, attackable}
--   GridState_IsUnlocked(r, c)     格子是否完全解锁（!locked && !unlocking）
--   GridState_IsUnlocking(r, c)    格子是否解锁中
--   GridState_CanPlace(r, c, w, h) 放置判定（unlocking 状态拒绝 w>1 / h>1）
--   GridState_StartUnlock(r, c)    解锁卡放入后调（启 timer）
--   GridState_TakeDamage(r, c, d)  怪打格子时调
--
-- 命名约定：CLAUDE.md §6
--   GridState_* 全局 / GridState_State 幂等

GridState_State = GridState_State or {
    rows = 0,
    cols = 0,
    cells = {},              -- {[key] = cell}
    unlock_timers = {},      -- {[key] = timer_id}
    cell_hp_cfg = 0,         -- grid.txt cell_hp 缓存
    attackable_cfg = false,  -- grid.txt attackable 缓存
    unlock_time_cfg = 0,     -- grid.txt unlock_time 缓存
}

local function _key(r, c) return r * 100 + c end

-- ============ 初始化 ============

function GridState_Init(grid_id)
    GridState_State.cells = {}
    GridState_State.unlock_timers = {}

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
    GridState_State.unlock_time_cfg = (Row_GetFloat and Row_GetFloat(row, "unlock_time", 0)) or 0

    -- 解析 init_unlocked_cells JSON：[[r,c],[r,c],...]
    local unlocked_set = {}
    local raw = (Row_GetString and Row_GetString(row, "init_unlocked_cells", "[]")) or "[]"
    for r_str, c_str in string.gmatch(raw, "%[(%-?%d+)%s*,%s*(%-?%d+)%]") do
        local r = tonumber(r_str)
        local c = tonumber(c_str)
        if r and c then unlocked_set[_key(r, c)] = true end
    end

    -- 营帐格固定视为已解锁（camp_rect=4,1,2,2 → 用 Row_GetIntArray 读 1-based Lua sequence）
    local arr = Row_GetIntArray and Row_GetIntArray(row, "camp_rect") or {}
    local cx = arr[1] or 0
    local cy = arr[2] or 0
    local cw = arr[3] or 0
    local ch = arr[4] or 0

    -- T195：玩法模式 grid_unlock_mode='full' → 所有 cell 初始解锁
    local unlock_all = (Mode_GetGridUnlockMode and Mode_GetGridUnlockMode()) == "full"

    -- T200 修：Lua 项目整体 1-based（与 C# GridMap.Cells[1..Rows, 1..Cols] / lane waypoints / enemy_manager CAMP_R0=4 一致）
    for r = 1, GridState_State.rows do
        for c = 1, GridState_State.cols do
            -- v7 双基地在网格外 → camp_rect 置空 → in_camp 恒 false → 80 格全可部署
            local in_camp = (r >= cx and r < cx + cw and c >= cy and c < cy + ch)
            local locked = (not unlocked_set[_key(r, c)]) and (not in_camp)
            if unlock_all then locked = false end
            GridState_State.cells[_key(r, c)] = {
                hp         = GridState_State.cell_hp_cfg,
                max_hp     = GridState_State.cell_hp_cfg,
                locked     = locked,
                unlocking  = false,
                attackable = GridState_State.attackable_cfg,
                is_camp    = in_camp,
            }
        end
    end

    print(string.format("[grid_state] init grid_id=%s rows=%d cols=%d cell_hp=%d attackable=%s unlock_time=%.1fs unlocked_init=%d unlock_mode=%s",
        tostring(grid_id), GridState_State.rows, GridState_State.cols,
        GridState_State.cell_hp_cfg, tostring(GridState_State.attackable_cfg),
        GridState_State.unlock_time_cfg,
        (function() local n=0; for _ in pairs(unlocked_set) do n=n+1 end; return n end)(),
        unlock_all and "full" or "preset"))

    -- T202 修：把所有 Lua state 已 unlock（locked=false 且非 camp）的 cell 同步到 C# CellView。
    -- 统一覆盖两种模式：① full 模式下所有非 camp 92 cell 全 unlock；② preset 模式下仅 init_unlocked_cells 8 个 unlock。
    -- 以前只在 unlock_all=true 时调，导致 preset 模式的 init_unlocked_cells 没在 C# 端 IsUnlocked=true（视觉灰）。
    if Battle_UnlockCell ~= nil then
        for r = 1, GridState_State.rows do
            for c = 1, GridState_State.cols do
                local cell = GridState_State.cells[_key(r, c)]
                if cell ~= nil and (not cell.locked) and (not cell.is_camp) then
                    Battle_UnlockCell(r, c)
                end
            end
        end
    end

    -- T202：把玩法模式 cell_visual_style 推给 C# 端 CellView（mode 1 transparent / mode 2-4 unlocked_shown）
    -- 必须在 Battle_UnlockCell 之后，否则 CellView 还是默认 transparent 样式，IsUnlocked=true 也看不见
    if Battle_SetGridVisualStyle ~= nil then
        local style = (Mode_GetCellVisualStyle and Mode_GetCellVisualStyle()) or "transparent"
        Battle_SetGridVisualStyle(style)
    end
end

-- ============ 查询 ============

function GridState_GetCell(r, c)
    return GridState_State.cells[_key(r, c)]
end

function GridState_IsUnlocked(r, c)
    local cell = GridState_GetCell(r, c)
    if cell == nil then return false end
    return (not cell.locked) and (not cell.unlocking)
end

function GridState_IsUnlocking(r, c)
    local cell = GridState_GetCell(r, c)
    if cell == nil then return false end
    return cell.unlocking == true
end

function GridState_IsAttackable(r, c)
    local cell = GridState_GetCell(r, c)
    if cell == nil then return false end
    return cell.attackable == true and (cell.hp or 0) > 0
end

-- 放置判定：解锁中的格子只允许 1×1 单格卡
-- 多占位卡（w>1 或 h>1）拒绝；其它情况看 cell 是否锁
function GridState_CanPlace(r, c, w, h)
    local cell = GridState_GetCell(r, c)
    if cell == nil then return false end
    if cell.locked then return false end
    if cell.unlocking then
        return (w == 1 and h == 1)
    end
    return true
end

-- ============ 解锁流程 ============

-- 内部：完成解锁（cell.locked=false + 调 Battle_UnlockCell 同步 C# cell view）
local function _finalize_unlock(r, c)
    local cell = GridState_GetCell(r, c)
    if cell == nil then return end
    cell.unlocking = false
    cell.locked = false
    GridState_State.unlock_timers[_key(r, c)] = nil
    if Battle_UnlockCell ~= nil then Battle_UnlockCell(r, c) end
    if Event_Emit ~= nil then Event_Emit("GridCellUnlocked", r, c) end
end

-- 解锁卡放入后调。若 grid.txt unlock_time>0 → 进 unlocking 态 + 启 timer；
-- =0 → 立即解锁。内部统一调 Battle_UnlockCell 同步 C# 端 cell view。
function GridState_StartUnlock(r, c)
    local cell = GridState_GetCell(r, c)
    if cell == nil then return false end
    if not cell.locked then return false end   -- 已解锁
    if cell.unlocking then return false end    -- 解锁中

    local t = GridState_State.unlock_time_cfg
    if t <= 0 then
        _finalize_unlock(r, c)
        return true
    end

    cell.unlocking = true
    if Event_Emit ~= nil then Event_Emit("GridCellUnlockStarted", r, c, t) end

    -- T202：通知 C# CellView 启动 alpha 0→0.35 渐变动画（transparent 模式下 CellView 内部自动跳过视觉）
    if Battle_StartCellUnlockAnim ~= nil then Battle_StartCellUnlockAnim(r, c, t) end

    if Timer_After ~= nil then
        local tid = Timer_After(t, function() _finalize_unlock(r, c) end)
        if tid then GridState_State.unlock_timers[_key(r, c)] = tid end
    else
        -- 无 timer 系统：兜底立即完成
        _finalize_unlock(r, c)
    end
    return true
end

-- ============ 攻击 / 伤害 ============

-- 怪攻击格子时调；只在 attackable 且 hp>0 时生效
function GridState_TakeDamage(r, c, dmg)
    local cell = GridState_GetCell(r, c)
    if cell == nil then return end
    if not cell.attackable then return end
    if (cell.hp or 0) <= 0 then return end
    cell.hp = math.max(0, cell.hp - dmg)
    if Event_Emit ~= nil then
        Event_Emit("GridCellDamaged", r, c, cell.hp, cell.max_hp)
    end
    if cell.hp <= 0 then
        cell.locked = true   -- 0 血视为损毁回锁状态（用户后续可改语义）
        if Event_Emit ~= nil then Event_Emit("GridCellDestroyed", r, c) end
    end
end

-- ============ 清理 ============

function GridState_ResetAll()
    -- 取消所有解锁 timer
    if Timer_Cancel ~= nil then
        for _, tid in pairs(GridState_State.unlock_timers) do
            Timer_Cancel(tid)
        end
    end
    GridState_State.cells = {}
    GridState_State.unlock_timers = {}
end
