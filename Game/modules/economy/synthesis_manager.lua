-- Game/lua/module/economy/synthesis_manager.lua
-- 合成 / 升级规则 — 统一随机池迁移后仅保留 npc 满级查询。
--
-- 合成产物选取已全部迁至 pool.lua（Pool_Generate(1001)）+ script_formula.lua 门控引擎；
-- 旧 synthesis.txt / synthesis_pool.txt 三主键查表 + 加权采样池逻辑已删除（2026-05-18 清理）。
-- 升级（同种同级 lv+1）判定散落在 merge_logic / place_logic，本文件只提供 max_lv 查询。

Synthesis_State = Synthesis_State or {
    ready = false,
}

-- ============ 初始化 ============

function Synthesis_Init()
    Synthesis_State.ready = true
    print("[synthesis] init done (max_lv 查询)")
end

-- ============ 满级查询 ============

-- 读 npc.txt max_lv（升级满级判定用）；查不到回落 3。
function Synthesis_GetMaxLv(npc_id)
    if npc_id == nil then return 3 end
    local row = Unit_GetNpcRow and Unit_GetNpcRow(npc_id) or nil
    if row == nil and CS ~= nil and CS.HeroDefense ~= nil and CS.HeroDefense.Config ~= nil then
        row = CS.HeroDefense.Config.ConfigBridge.GetTableInfo("npc", "id", tostring(npc_id))
    end
    if row == nil then return 3 end
    return (Row_GetInt and Row_GetInt(row, "max_lv", 3)) or 3
end
