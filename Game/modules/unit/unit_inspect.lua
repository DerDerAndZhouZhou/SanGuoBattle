-- Game/lua/module/unit/unit_inspect.lua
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
-- 接线说明（R3b 2026-06-11 已接通）：
--   C# GestureArbiter（UnitView/DragInputBridge 共用）分类出 tap/双击 →
--   本模块 Battle_OnTap（轻点弹详情）/ Battle_OnDoubleTap（先清详情再收回背包）。
--
-- 命名约定 AGENTS.md §6：全局 Battle_* 函数 + Inspect_State 幂等 table；无 module table。

-- 幂等状态 table（domain reload / 重复 require 安全）
Inspect_State = Inspect_State or {
    target = nil,   -- nil 或 {kind=, id=, handle=}
}

-- ============ 写入 ============

-- 设置当前检视目标。kind 非法或 id 缺失 → 视为清除。
function Battle_SetInspectTarget(kind, id, handle)
    if (kind ~= "unit" and kind ~= "monster" and kind ~= "building") or id == nil then
        Inspect_State.target = nil
    else
        Inspect_State.target = {
            kind   = kind,
            id     = id,
            handle = handle or 0,
        }
    end
    -- 迁移到热更 UI：检视目标变化广播事件，wnd_unit_detail.lua 监听后渲染/显隐（替代原 C# UnitDetailController 的 0.3s 轮询）
    Event_Emit("InspectTargetChanged", Inspect_State.target)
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
    Event_Emit("InspectTargetChanged", nil)
end

-- ============ R3b 手势业务入口（2026-06-11）：C# GestureArbiter 分类回调 ============
-- 接线：UnitView/DragInputBridge → GestureArbiter → Battle_OnTap / Battle_OnDoubleTap。
-- 「触发待接线」状态自此解除（旧注释 §接线说明 作废）。

-- 轻点 → 弹详情（F1 拍板：tap 立即下发，详情秒弹，不等双击窗）。
-- 仅处理场上单位；背包/商店卡 tap 暂无业务（详情面板按场上实体设计）。
function Battle_OnTap(src_id_str, src_kind, sx, sy)
    if src_kind ~= "unit_field" then return end
    local handle = tonumber(src_id_str)
    if handle == nil then return end
    local u = (Unit_GetByHandle ~= nil) and Unit_GetByHandle(handle) or nil
    if u == nil or u.state == "die" then return end
    local kind = u.is_building and "building" or "unit"
    Battle_SetInspectTarget(kind, u.npc_id, handle)
    print(string.format("[inspect] tap handle=%d npc=%d kind=%s", handle, u.npc_id or 0, kind))
end

-- 双击 → 先清详情（F1 竞态硬解：第一击弹出的面板立即收）→ 收回背包。
-- 收回合法性（块2.3 矩阵：角色/工兵✅ 建筑/器械❌ + 行走/死亡/背包满）全在 Unit_RecallToStash 门控。
function Battle_OnDoubleTap(src_id_str, src_kind, sx, sy)
    if src_kind ~= "unit_field" then return end
    local handle = tonumber(src_id_str)
    if handle == nil then return end
    Battle_ClearInspectTarget()
    if Unit_RecallToStash ~= nil then Unit_RecallToStash(handle) end
end

