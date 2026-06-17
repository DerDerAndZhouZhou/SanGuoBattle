-- 伤害统计弹窗逻辑（热更 UI · 迁移自 C# DamageStatsController）。布局 ui/damage_stats/wnd_damage_stats.xml。
-- 设计：HUD「伤害」按钮 → DmgStats_Toggle 显隐。显示期用 Timer_Every(0.5) 刷新列表（伤害持续累加，与原 C# 0.5s poll 一致），
--   签名(handle:total) 不变则跳过重建。数据走 DamageStats_GetSortedList()；名称/伤害格式复刻原 BattleBridge.FormatDamageRow*。
WndDmgStats_State = WndDmgStats_State or { panel = nil, list = nil, visible = false, timer = nil, last_sig = "" }

-- npc 名（缺名返回 nil）——复刻 FormatDamageRowName 的 npc 表 "name" 查找
local function npc_name(npc_id)
    local row = CS.HeroDefense.Config.ConfigBridge.GetTableInfo("npc", "id", tostring(npc_id))
    if row == nil then return nil end
    local n = Row_GetString(row, "name", "")
    if n == "" then return nil end
    return n
end

local function format_name(r)
    local n = npc_name(r.npc_id)
    if n == nil then return "#" .. tostring(r.npc_id) .. " lv" .. tostring(r.lv) end
    return n .. " lv" .. tostring(r.lv)
end

local function format_dmg(r)
    return tostring(r.total_damage) .. "  (" .. string.format("%.1f", r.dps or 0) .. "/s)"
end

-- 刷新列表（签名不变跳过；空 → 空提示行）
local function refresh()
    local panel = WndDmgStats_State.panel
    local list  = WndDmgStats_State.list
    if panel == nil or list == nil then return end
    local rows = (DamageStats_GetSortedList ~= nil) and DamageStats_GetSortedList() or {}

    local sig = ""
    for i = 1, #rows do sig = sig .. tostring(rows[i].handle) .. ":" .. tostring(rows[i].total_damage) .. ";" end
    if sig == WndDmgStats_State.last_sig then return end
    WndDmgStats_State.last_sig = sig

    UI_DestroyChildren(list)
    if #rows == 0 then
        UI_CreateFromTemplate(list, "dmg_empty", "empty")
        return
    end
    for i = 1, #rows do
        local r = rows[i]
        local row = UI_CreateFromTemplate(list, "dmg_row", "row_" .. i)
        if row ~= nil then
            local nm = UI_Find(row, "rowname")
            local dm = UI_Find(row, "rowdmg")
            if nm ~= nil then UI_SetText(nm, format_name(r)) end
            if dm ~= nil then UI_SetText(dm, format_dmg(r)) end
        end
    end
end

-- OnLoad：缓存 list 引用 + 初始隐藏
function WndDmgStats_OnLoad(panel)
    WndDmgStats_State.panel = panel
    WndDmgStats_State.list  = UI_Find(panel, "list")
    UI_SetActive(panel, false)
end

local function ensure_panel()
    if WndDmgStats_State.panel == nil then
        WndDmgStats_State.panel = UI_LoadPanel("ui/damage_stats/wnd_damage_stats.xml")
    end
    return WndDmgStats_State.panel
end

-- HUD 伤害按钮 → 切换显隐
function DmgStats_Toggle()
    local panel = ensure_panel()
    if panel == nil then return end
    local show = not WndDmgStats_State.visible
    WndDmgStats_State.visible = show
    UI_SetActive(panel, show)
    if show then
        if UI_BringToFront ~= nil then UI_BringToFront(panel) end
        WndDmgStats_State.last_sig = ""
        refresh()
        if WndDmgStats_State.timer == nil then
            WndDmgStats_State.timer = Timer_Every(0.5, refresh)   -- 显示期持续刷新（伤害累加）
        end
    else
        if WndDmgStats_State.timer ~= nil then Timer_Cancel(WndDmgStats_State.timer); WndDmgStats_State.timer = nil end
    end
end

-- 关闭（遮罩点击 / 关闭按钮）
function DmgStats_Hide(sender)
    if WndDmgStats_State.panel == nil or not WndDmgStats_State.visible then return end
    WndDmgStats_State.visible = false
    UI_SetActive(WndDmgStats_State.panel, false)
    if WndDmgStats_State.timer ~= nil then Timer_Cancel(WndDmgStats_State.timer); WndDmgStats_State.timer = nil end
end
