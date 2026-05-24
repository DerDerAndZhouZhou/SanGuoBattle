-- Game/lua/gameplay/unit_inspect.lua
-- 阶段 3-C — 兵种 / 武将 / 建筑详情面板「数据通道」
--
-- 职责：
--   - 维护当前被「检视（inspect）」的场上目标，供 C# UnitDetailController 轮询渲染详情面板
--   - 纯状态容器：不查配置表、不做表现，配置读取由 C# 控制器直读 ConfigManager 完成
--
-- 全局接口（C# / 其他 Lua 调用）：
--   - Battle_SetInspectTarget(kind, id, handle)  设置当前检视目标
--       kind   ∈ {"unit","monster","building"}（兵种/武将走 "unit"，建筑走 "building"，怪物走 "monster"）
--       id     <int>  对应 npc.txt（unit/building）或 monster.txt（monster）的行 id
--       handle <long> 场上单位句柄（BattleBridge.Battle_SpawnUnit 返回值），用于后续定位实体
--   - Battle_GetInspectTarget()  返回 nil（无）或 table {kind=,id=,handle=}
--   - Battle_ClearInspectTarget()  清除当前检视目标（关闭详情面板时调用）
--
-- 接线说明：
--   Battle_SetInspectTarget 当前无人调用。「点击场上单位弹详情」需改 DragInputBridge
--   以区分点按 / 拖拽（详 progress.md #179），该改动留用户决策。本模块为「触发就绪、待接线」。
--
-- 命名约定 CLAUDE.md §6：全局 Battle_* 函数 + Inspect_State 幂等 table；无 module table。

-- 幂等状态 table（domain reload / 重复 require 安全）
Inspect_State = Inspect_State or {
    target = nil,   -- nil 或 {kind=, id=, handle=}
}

-- ============ 写入 ============

-- 设置当前检视目标。kind 非法或 id 缺失 → 视为清除。
function Battle_SetInspectTarget(kind, id, handle)
    if kind ~= "unit" and kind ~= "monster" and kind ~= "building" then
        Inspect_State.target = nil
        return
    end
    if id == nil then
        Inspect_State.target = nil
        return
    end
    Inspect_State.target = {
        kind   = kind,
        id     = id,
        handle = handle or 0,
    }
end

-- ============ 读取 ============

-- 返回当前检视目标 table（{kind, id, handle}）或 nil。
function Battle_GetInspectTarget()
    return Inspect_State.target
end

-- ============ 清除 ============

-- 清除当前检视目标（C# 详情面板关闭按钮调用）。
function Battle_ClearInspectTarget()
    Inspect_State.target = nil
end
