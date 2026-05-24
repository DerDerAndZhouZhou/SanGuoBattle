-- Game/lua/managers/gameplay_mode_manager.lua
-- T195/T196 (2026-05-21) — 玩法模式参数管理
--
-- 职责：根据 level.gameplay_mode_id 加载 gameplay_mode.txt 行，缓存到 Mode_State.current
-- 其它 manager 通过 Mode_Get(key, default) 读取参数（怪 HP/数量乘子 / 抽卡张数 / 金币乘子等）
--
-- 接入点：Battle_OnSceneReady 在 level row 加载后调 Mode_Init(level.gameplay_mode_id)
--
-- 命名约定：CLAUDE.md §6
--   Mode_* 全局 / Mode_State 幂等

Mode_State = Mode_State or {
    current_id = 0,
    current    = nil,  -- gameplay_mode.txt row 句柄（C# Row）
}

-- 初始化：按 mode_id 加载 gameplay_mode.txt
function Mode_Init(mode_id)
    Mode_State.current_id = mode_id or 1
    Mode_State.current = nil

    if CS == nil or CS.HeroDefense == nil or CS.HeroDefense.Config == nil then
        print("[mode] ConfigBridge 不可用，跳过 init")
        return
    end
    local cfg = CS.HeroDefense.Config.ConfigBridge
    local row = cfg.GetTableInfo("gameplay_mode", "id", tostring(Mode_State.current_id))
    if row == nil then
        print(string.format("[mode] mode_id=%s row 未找到，走全 1.0 默认", tostring(Mode_State.current_id)))
        return
    end
    Mode_State.current = row

    local name = (Row_GetString and Row_GetString(row, "name", "?")) or "?"
    print(string.format("[mode] init mode_id=%d name=%s draw=%d hp_mul=%.2f count_mul=%.2f gold_mul=%.2f grid_unlock=%s",
        Mode_State.current_id, name,
        Mode_GetInt("draw_count", 5),
        Mode_GetFloat("monster_hp_mul", 1.0),
        Mode_GetFloat("monster_count_mul", 1.0),
        Mode_GetFloat("gold_drop_mul", 1.0),
        Mode_GetString("grid_unlock_mode", "preset")))
end

-- ============ Getter（带 default fallback）============

function Mode_GetInt(key, default)
    if Mode_State.current == nil then return default end
    if Row_GetInt == nil then return default end
    return Row_GetInt(Mode_State.current, key, default)
end

function Mode_GetFloat(key, default)
    if Mode_State.current == nil then return default end
    if Row_GetFloat == nil then return default end
    return Row_GetFloat(Mode_State.current, key, default)
end

function Mode_GetBool(key, default)
    if Mode_State.current == nil then return default end
    if Row_GetBool == nil then return default end
    return Row_GetBool(Mode_State.current, key, default)
end

function Mode_GetString(key, default)
    if Mode_State.current == nil then return default end
    if Row_GetString == nil then return default end
    return Row_GetString(Mode_State.current, key, default)
end

-- 通用乘子（其它 manager 用）
function Mode_GetMonsterHpMul()    return Mode_GetFloat("monster_hp_mul",    1.0) end
function Mode_GetMonsterCountMul() return Mode_GetFloat("monster_count_mul", 1.0) end
function Mode_GetMonsterSpeedMul() return Mode_GetFloat("monster_speed_mul", 1.0) end
function Mode_GetGoldDropMul()     return Mode_GetFloat("gold_drop_mul",     1.0) end
function Mode_GetDrawCount()       return Mode_GetInt(  "draw_count",        5) end
function Mode_GetRefreshCost()     return Mode_GetInt(  "refresh_cost",      15) end
function Mode_GetGridUnlockMode()  return Mode_GetString("grid_unlock_mode", "preset") end
function Mode_GetEliteRate()       return Mode_GetFloat("elite_rate",        0.0) end
function Mode_IsRefreshableInBattle() return Mode_GetBool("refreshable_in_battle", false) end
function Mode_GetInBattleRefreshAddN() return Mode_GetInt("in_battle_refresh_add_n", 0) end
function Mode_IsRepeatable()       return Mode_GetBool("repeatable",         true) end
function Mode_HasTimeRanking()     return Mode_GetBool("time_ranking",       false) end
function Mode_GetCellVisualStyle() return Mode_GetString("cell_visual_style", "transparent") end

-- 重置（关卡切换）
function Mode_Reset()
    Mode_State.current_id = 0
    Mode_State.current = nil
end
