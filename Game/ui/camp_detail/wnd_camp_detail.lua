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
    local info = (Camp_GetUpgradeInfo ~= nil) and Camp_GetUpgradeInfo() or nil
    if info == nil then return end
    local cur_lv = info.current_lv or 1
    local is_max = (info.is_max == true)
    local cur_hp, max_hp = 0, 0
    if CS and CS.HeroDefense and CS.HeroDefense.Battle and CS.HeroDefense.Battle.BattleBridge then
        cur_hp = CS.HeroDefense.Battle.BattleBridge.Battle_GetCampHp()
        max_hp = CS.HeroDefense.Battle.BattleBridge.Battle_GetCampMaxHp()
    end
    if r.title ~= nil then UI_SetText(r.title, "营帐 lv" .. tostring(cur_lv)) end
    if r.hp ~= nil then UI_SetText(r.hp, "血量 " .. tostring(cur_hp) .. "/" .. tostring(max_hp)) end
    if is_max then
        if r.desc ~= nil then UI_SetText(r.desc, "已满级") end
        if r.btntext ~= nil then UI_SetText(r.btntext, "已满级") end
    else
        local cost   = info.cost or 0
        local hp_mul = info.next_hp_mul or 1.0
        local gacha  = info.gacha_boost or 0
        local reward = info.reward_boost or 0
        if r.desc ~= nil then UI_SetText(r.desc, string.format("下一级血 x%.1f、传奇 +%d%%、奖励 +%d%%", hp_mul, gacha, reward)) end
        if r.btntext ~= nil then UI_SetText(r.btntext, "升级（花费 " .. tostring(cost) .. " 金币）") end
    end
    -- 无 UI_SetInteractable → 用颜色表达满级禁用（灰）/可升级（蓝）
    if r.upgrade_btn ~= nil then UI_SetColor(r.upgrade_btn, is_max and "#555566FF" or "#4C8CD9FF") end
end

-- 点击基地 → 打开（CampVisualController 调）
function CampDetail_Open()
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
