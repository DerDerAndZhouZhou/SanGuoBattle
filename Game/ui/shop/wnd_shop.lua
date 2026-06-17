-- 商场顶部带逻辑（热更 UI · 迁移自 C# ShopController v7）。布局 ui/shop/wnd_shop.xml。
-- 默认收起，HUD 右侧栏「商店」键 Shop_Toggle 切显隐；显示期 poll Shop_State.stock（Lua 全局表）→ shop_card 模板 8 卡。
-- 卡点击 Shop_OnCardClick(GO 键反查 idx)→Shop_OnBuyClicked；买失败读 Shop_State.last_error 弹 toast。刷新→Shop_Refresh。
-- 根面板显隐由 "BattleHudShown" 事件驱动 + 注册 Battle_SetShopRef(band)（拖场上单位入商场回收守卫）。
WndShop_State = WndShop_State or {
    panel = nil, band = nil, list = nil, gold = nil, refresh_lbl = nil, toast = nil,
    timer = nil, shown = false, open = false, last_hash = "", card_map = {}, toast_ticks = 0, opened_once = false,
}

function Shop_OnLoad(panel)
    WndShop_State.panel = panel
    WndShop_State.band  = UI_Find(panel, "shop_band")
    WndShop_State.list  = UI_Find(panel, "shop_list")
    WndShop_State.gold  = UI_Find(panel, "gold")
    WndShop_State.toast = UI_Find(panel, "toast")
    local rbtn = UI_Find(panel, "btn_refresh")
    if rbtn ~= nil then WndShop_State.refresh_lbl = UI_Find(rbtn, "lbl") end
    UI_SetActive(panel, false)
end

local function ensure_panel()
    if WndShop_State.panel == nil then
        WndShop_State.panel = UI_LoadPanel("ui/shop/wnd_shop.xml")
    end
    return WndShop_State.panel
end

local function rebuild_cards(stock)
    local list = WndShop_State.list
    if list == nil then return end
    UI_DestroyChildren(list)
    WndShop_State.card_map = {}
    for i = 1, #stock do
        local sc = stock[i]
        if sc ~= nil then
            local npcId = sc.npc_id or 0
            local cost  = sc.buy_cost or 0
            local row   = CS.HeroDefense.Config.ConfigBridge.GetTableInfo("npc", "id", tostring(npcId))
            local nm     = row and Row_GetString(row, "name", "npc_" .. npcId) or ("npc_" .. npcId)
            local sprite = row and Row_GetString(row, "sprite_key", "") or ""
            local card = UI_CreateFromTemplate(list, "shop_card", "shop_" .. i)
            if card ~= nil then
                WndShop_State.card_map[card] = i   -- GO 键反查 idx（onClick sender 用）
                local pic = UI_Find(card, "pic")
                if pic ~= nil and sprite ~= "" then UI_SetImage(pic, sprite .. "_idle_0") end
                local snm = UI_Find(card, "sname")
                if snm ~= nil then UI_SetText(snm, nm) end
                local bt = UI_Find(card, "buytxt")
                if bt ~= nil then UI_SetText(bt, (cost > 0) and (cost .. " 金") or "不可购") end
            end
        end
    end
end

-- 同步（金币 + 刷新费 + 货架·全局便于按钮后即时刷）
function Shop_SyncNow()
    local g = (Economy_State and Economy_State.gold) or 0
    if WndShop_State.gold ~= nil then UI_SetText(WndShop_State.gold, "金币: " .. g) end
    if WndShop_State.refresh_lbl ~= nil and Shop_GetRefreshCost ~= nil then
        local cost = Shop_GetRefreshCost() or 0
        UI_SetText(WndShop_State.refresh_lbl, "刷新(" .. cost .. "金)")
    end
    local stock = (Shop_State and Shop_State.stock) or nil
    if stock == nil then return end
    local parts = {}
    for i = 1, #stock do
        local c = stock[i]
        if c ~= nil then parts[#parts + 1] = (c.npc_id or 0) .. "," .. (c.buy_cost or 0) end
    end
    local hash = table.concat(parts, ";")
    if hash ~= WndShop_State.last_hash then
        WndShop_State.last_hash = hash
        rebuild_cards(stock)
    end
end

-- 轮询（全局·仅显示且展开时）
function Shop_Poll()
    if not WndShop_State.shown or not WndShop_State.open then return end
    if WndShop_State.toast_ticks > 0 then
        WndShop_State.toast_ticks = WndShop_State.toast_ticks - 1
        if WndShop_State.toast_ticks <= 0 and WndShop_State.toast ~= nil then UI_SetActive(WndShop_State.toast, false) end
    end
    Shop_SyncNow()
end

-- HUD 右侧栏「商店」键 → 切顶部带显隐
function Shop_Toggle(sender)
    if ensure_panel() == nil then return end
    local band = WndShop_State.band
    if band == nil then return end
    WndShop_State.open = not WndShop_State.open
    UI_SetActive(band, WndShop_State.open)
    if WndShop_State.open then
        WndShop_State.last_hash = ""
        Shop_SyncNow()
    end
end

function Shop_ShowToast(msg)
    if WndShop_State.toast == nil then return end
    UI_SetText(WndShop_State.toast, msg)
    UI_SetActive(WndShop_State.toast, true)
    WndShop_State.toast_ticks = 6   -- ≈6×0.3s≈1.8s
end

-- 卡点击 → 买（按 GO 键反查 idx；失败弹 toast）
function Shop_OnCardClick(sender)
    local idx = WndShop_State.card_map[sender]
    if idx == nil then return end
    if Shop_OnBuyClicked == nil then return end
    local ok = Shop_OnBuyClicked(idx)
    if ok ~= true then
        local err = (Shop_State and Shop_State.last_error) or ""
        if err == "no_space" then Shop_ShowToast("背包与网格已满，没有空间")
        elseif err == "gold" then Shop_ShowToast("金币不足")
        else Shop_ShowToast("无法购买") end
    end
    WndShop_State.last_hash = ""
    Shop_SyncNow()
end

function Shop_OnRefresh(sender)
    if Shop_Refresh ~= nil then Shop_Refresh() end
    WndShop_State.last_hash = ""
    Shop_SyncNow()
end

-- 进/出对局显隐（监听 BattleHud_Open/Close 发的事件）
function Shop_OnBattleShown(shown)
    if shown then
        if ensure_panel() == nil then return end
        WndShop_State.shown = true
        WndShop_State.open = false
        UI_SetActive(WndShop_State.panel, true)
        if WndShop_State.band ~= nil then UI_SetActive(WndShop_State.band, false) end   -- 默认收起
        if Battle_SetShopRef ~= nil then Battle_SetShopRef(WndShop_State.band) end
        if not WndShop_State.opened_once then
            if Shop_OnOpen ~= nil then Shop_OnOpen() end   -- 进局先铺货一次
            WndShop_State.opened_once = true
        end
    else
        WndShop_State.shown = false
        WndShop_State.open = false
        if WndShop_State.panel ~= nil then UI_SetActive(WndShop_State.panel, false) end
    end
end

-- 注册事件 + 轮询（幂等·热重载安全）
Event_Off("BattleHudShown", Shop_OnBattleShown)
Event_On("BattleHudShown", Shop_OnBattleShown)
if WndShop_State.timer ~= nil then Timer_Cancel(WndShop_State.timer) end
WndShop_State.timer = Timer_Every(0.3, Shop_Poll)
