-- 营帐详情弹窗逻辑（热更 UI · 迁移自 C# CampDetailController）。布局 ui/camp_detail/wnd_camp_detail.xml。
-- 设计：开/关式（非轮询）——CampVisualController.OnMouseUpAsButton 改调 CampDetail_Open → 懒加载+刷新+显示。
--   升级→Camp_Upgrade()+刷新；关闭→隐藏。数据走 Camp_GetUpgradeInfo()(Lua) + BattleBridge.Battle_GetCampHp/MaxHp(C#)。
WndCamp_State = WndCamp_State or { panel = nil, refs = nil }

function WndCamp_OnLoad(panel)
    WndCamp_State.panel = panel
    local up = UI_Find(panel, "upgrade_btn")
    WndCamp_State.refs = {
        title       = UI_Find(panel, "title"),
        hp          = UI_Find(panel, "hp"),
        desc        = UI_Find(panel, "desc"),
        upgrade_btn = up,
        btntext     = (up ~= nil) and UI_Find(up, "btnlabel") or nil,
    }
    UI_SetActive(panel, false)
end

local function ensure_panel()
    if WndCamp_State.panel == nil then WndCamp_State.panel = UI_LoadPanel("ui/camp_detail/wnd_camp_detail.xml") end
    return WndCamp_State.panel
end

local function refresh()
    local r = WndCamp_State.refs
    if r == nil then return end
    -- 2026-06-27 玩法重构 P1b：主城去等级化 → 详情改纯展示，隐藏升级按钮（升级体系移到商店）。
    local cur_hp, max_hp = 0, 0
    -- 2026-06-28 P2c 顺修：主城真实血量在 grid_state Base_State（R1e 迁此）；C# 桥 Battle_GetCampHp 已 stale，优先读 GridState。
    if GridState_GetBaseHp ~= nil and GridState_GetBaseMaxHp ~= nil then
        cur_hp = GridState_GetBaseHp("own")
        max_hp = GridState_GetBaseMaxHp("own")
    elseif CS and CS.HeroDefense and CS.HeroDefense.Battle and CS.HeroDefense.Battle.BattleBridge then
        cur_hp = CS.HeroDefense.Battle.BattleBridge.Battle_GetCampHp()
        max_hp = CS.HeroDefense.Battle.BattleBridge.Battle_GetCampMaxHp()
    end
    if r.title ~= nil then UI_SetText(r.title, "主城") end
    if r.hp ~= nil then UI_SetText(r.hp, "血量 " .. tostring(cur_hp) .. "/" .. tostring(max_hp)) end
    if r.desc ~= nil then UI_SetText(r.desc, "主城血量固定，不可升级") end
    if r.upgrade_btn ~= nil then UI_SetActive(r.upgrade_btn, false) end
end

-- 点击基地 → 打开（CampVisualController 调）
function CampDetail_Open()
    if BattleV2_IsCoreMode ~= nil and BattleV2_IsCoreMode() then return end
    local panel = ensure_panel()
    if panel == nil then return end
    refresh()
    UI_SetActive(panel, true)
    if UI_BringToFront ~= nil then UI_BringToFront(panel) end
end

function WndCamp_OnUpgrade(sender)
    if Camp_Upgrade ~= nil then Camp_Upgrade() end
    refresh()
end

function WndCamp_OnClose(sender)
    if WndCamp_State.panel ~= nil then UI_SetActive(WndCamp_State.panel, false) end
end
