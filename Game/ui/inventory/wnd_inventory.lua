-- 背包左竖条逻辑（热更 UI · 迁移自 C# InventoryController v6）。布局 ui/inventory/wnd_inventory.xml。
-- poll Stash_State.cards（Lua 全局表）→ inv_card 模板逐张重建；卡 = 可拖拽部署源（UI_AttachDragSource 挂 DragInputBridge）。
-- 显隐由 "BattleHudShown" 事件驱动（BattleHud_Open/Close 发）。显示时注册 Battle_SetInventoryRefs(strip,list) 给拖拽落点守卫。
WndInv_State = WndInv_State or { panel = nil, strip = nil, list = nil, timer = nil, shown = false, last_hash = "" }

local ROLE_COLOR = {
    ["坦克"] = "#3369D9EB", ["战士"] = "#D14233EB", ["法师"] = "#8F4CD1EB",
    ["射手"] = "#38A852EB", ["治疗"] = "#E0B333EB",
}

function Inv_OnLoad(panel)
    WndInv_State.panel = panel
    WndInv_State.strip = UI_Find(panel, "inv_strip")
    WndInv_State.list  = UI_Find(panel, "inv_list")
    UI_SetActive(panel, false)
end

local function ensure_panel()
    if WndInv_State.panel == nil then
        WndInv_State.panel = UI_LoadPanel("ui/inventory/wnd_inventory.xml")
    end
    return WndInv_State.panel
end

-- 查 npc 配置（name/sprite/role）
local function npc_info(npcId)
    local row = CS.HeroDefense.Config.ConfigBridge.GetTableInfo("npc", "id", tostring(npcId))
    if row == nil then return nil end
    return {
        sprite = Row_GetString(row, "sprite_key", ""),
        name   = Row_GetString(row, "name", "npc_" .. tostring(npcId)),
        role   = Row_GetString(row, "role", ""),
    }
end

-- 查卡面专用图（无则空串 → fallback idle_0）
local function card_sprite_key(npcId)
    local row = CS.HeroDefense.Config.ConfigBridge.GetTableInfo("npc_card_sprite", "npc_id", tostring(npcId))
    if row == nil then return "" end
    return Row_GetString(row, "card_sprite_key", "")
end

local function rebuild(cards)
    local list = WndInv_State.list
    if list == nil then return end
    UI_DestroyChildren(list)
    for i = 1, #cards do
        local c = cards[i]
        if c ~= nil then
            local npcId = c.npc_id or 0
            local lv    = c.lv or 0
            local info  = npc_info(npcId)
            local card  = UI_CreateFromTemplate(list, "inv_card", "inv_" .. i)
            if card ~= nil and info ~= nil then
                -- 立绘（卡面专用图优先，否则 idle_0）
                local portrait = UI_Find(card, "portrait")
                if portrait ~= nil then
                    local ck = card_sprite_key(npcId)
                    if ck ~= "" then UI_SetImage(portrait, ck) else UI_SetImage(portrait, info.sprite .. "_idle_0") end
                end
                -- 名
                local nm = UI_Find(card, "cname")
                if nm ~= nil then UI_SetText(nm, info.name) end
                -- lv 角标
                local lb = UI_Find(card, "lvbadge")
                if lb ~= nil then UI_SetText(lb, (lv >= 1) and ("lv " .. lv) or "") end
                -- 定位标签（无则隐）
                local rtag = UI_Find(card, "roletag")
                if rtag ~= nil then
                    if info.role ~= "" and info.role ~= "-" then
                        UI_SetActive(rtag, true)
                        UI_SetColor(rtag, ROLE_COLOR[info.role] or "#666666EB")
                        local rtxt = UI_Find(card, "roletxt")
                        if rtxt ~= nil then UI_SetText(rtxt, info.role) end
                    else
                        UI_SetActive(rtag, false)
                    end
                end
                -- 售价（红卡/不可回收 → 0 不显）
                local sell = 0
                if Shop_GetSellValue ~= nil then
                    sell = Shop_GetSellValue(npcId, (lv < 1) and 1 or lv, c.source or "") or 0
                end
                local sbg = UI_Find(card, "sellbg")
                if sbg ~= nil then
                    if sell > 0 then
                        UI_SetActive(sbg, true)
                        local stxt = UI_Find(card, "selltxt")
                        if stxt ~= nil then UI_SetText(stxt, "售\n" .. sell) end
                    else
                        UI_SetActive(sbg, false)
                    end
                end
                -- 挂拖拽源（核心机制：可拖拽部署到战场 / 入商场回收 / 背包内换位）
                if UI_AttachDragSource ~= nil then UI_AttachDragSource(card, npcId, "inventory") end
            end
        end
    end
end

-- 轮询（全局·显示期才更新；签名去重避免每帧重建）
function Inv_Poll()
    if not WndInv_State.shown then return end
    local cards = (Stash_State and Stash_State.cards) or nil
    if cards == nil then return end
    local parts = {}
    for i = 1, #cards do
        local c = cards[i]
        if c ~= nil then parts[#parts + 1] = (c.npc_id or 0) .. "," .. (c.lv or 0) end
    end
    local hash = table.concat(parts, ";")
    if hash == WndInv_State.last_hash then return end
    WndInv_State.last_hash = hash
    rebuild(cards)
end

-- 进/出对局显隐（监听 BattleHud_Open/Close 发的事件）
function Inv_OnBattleShown(shown)
    if shown then
        if ensure_panel() == nil then return end
        WndInv_State.shown = true
        WndInv_State.last_hash = ""   -- 强制重建
        UI_SetActive(WndInv_State.panel, true)
        -- 注册拖拽落点守卫引用：strip=遮挡矩形（210 竖条）, list=卡容器（slot 反查）
        if Battle_SetInventoryRefs ~= nil then Battle_SetInventoryRefs(WndInv_State.strip, WndInv_State.list) end
        Inv_Poll()
    else
        WndInv_State.shown = false
        if WndInv_State.panel ~= nil then UI_SetActive(WndInv_State.panel, false) end
    end
end

-- 注册事件 + 轮询（幂等·热重载安全：全局函数引用跨重载稳定）
Event_Off("BattleHudShown", Inv_OnBattleShown)
Event_On("BattleHudShown", Inv_OnBattleShown)
if WndInv_State.timer ~= nil then Timer_Cancel(WndInv_State.timer) end
WndInv_State.timer = Timer_Every(0.3, Inv_Poll)
