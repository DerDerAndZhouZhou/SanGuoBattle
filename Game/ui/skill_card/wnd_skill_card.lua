-- 已获得增益弹窗逻辑（热更 UI · 迁移自 C# SkillCardController）。布局 ui/skill_card/wnd_skill_card.xml。
-- 设计：HUD「buff」按钮 → SkillCardWnd_Toggle 显隐。显示期 Timer_Every(0.5) 刷新（与原 C# 0.5s poll 一致），
--   buff id 签名不变则跳过重建。数据走 Rogue_GetActiveBuffIds() + buff 表（name/description），原 C# 直读 ConfigManager 职责迁此。
WndSkillCard_State = WndSkillCard_State or { panel = nil, list = nil, visible = false, timer = nil, last_sig = "" }

-- 取当前增益 id 列表（Lua 表）
local function active_buff_ids()
    if Rogue_GetActiveBuffIds == nil then return {} end
    local ids = Rogue_GetActiveBuffIds()
    return ids or {}
end

-- 刷新列表（签名=ids 拼串，不变跳过；空 → 空提示）
local function refresh()
    local panel = WndSkillCard_State.panel
    local list  = WndSkillCard_State.list
    if panel == nil or list == nil then return end
    local ids = active_buff_ids()

    local sig = ""
    for i = 1, #ids do sig = sig .. tostring(ids[i]) .. "," end
    if sig == WndSkillCard_State.last_sig then return end
    WndSkillCard_State.last_sig = sig

    UI_DestroyChildren(list)
    if #ids == 0 then
        UI_CreateFromTemplate(list, "buff_empty", "empty")
        return
    end
    for i = 1, #ids do
        local id = ids[i]
        local name = "buff_" .. tostring(id)
        local desc = ""
        local row = CS.HeroDefense.Config.ConfigBridge.GetTableInfo("buff", "id", tostring(id))
        if row ~= nil then
            name = Row_GetString(row, "name", name)
            desc = Row_GetString(row, "description", "")
        end
        local entry = UI_CreateFromTemplate(list, "buff_entry", "buff_" .. i)
        if entry ~= nil then
            local bn = UI_Find(entry, "bname")
            local bd = UI_Find(entry, "bdesc")
            if bn ~= nil then UI_SetText(bn, name) end
            if bd ~= nil then UI_SetText(bd, desc) end
        end
    end
end

-- OnLoad：缓存 list 引用 + 初始隐藏
function WndSkillCard_OnLoad(panel)
    WndSkillCard_State.panel = panel
    WndSkillCard_State.list  = UI_Find(panel, "list")
    UI_SetActive(panel, false)
end

local function ensure_panel()
    if WndSkillCard_State.panel == nil then
        WndSkillCard_State.panel = UI_LoadPanel("ui/skill_card/wnd_skill_card.xml")
    end
    return WndSkillCard_State.panel
end

-- HUD buff 按钮 → 切换显隐
function SkillCardWnd_Toggle()
    local panel = ensure_panel()
    if panel == nil then return end
    local show = not WndSkillCard_State.visible
    WndSkillCard_State.visible = show
    UI_SetActive(panel, show)
    if show then
        if UI_BringToFront ~= nil then UI_BringToFront(panel) end
        WndSkillCard_State.last_sig = ""
        refresh()
        if WndSkillCard_State.timer == nil then
            WndSkillCard_State.timer = Timer_Every(0.5, refresh)
        end
    else
        if WndSkillCard_State.timer ~= nil then Timer_Cancel(WndSkillCard_State.timer); WndSkillCard_State.timer = nil end
    end
end

-- 关闭（遮罩点击 / 关闭按钮）
function SkillCardWnd_Hide(sender)
    if WndSkillCard_State.panel == nil or not WndSkillCard_State.visible then return end
    WndSkillCard_State.visible = false
    UI_SetActive(WndSkillCard_State.panel, false)
    if WndSkillCard_State.timer ~= nil then Timer_Cancel(WndSkillCard_State.timer); WndSkillCard_State.timer = nil end
end
