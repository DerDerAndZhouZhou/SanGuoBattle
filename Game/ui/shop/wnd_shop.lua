-- 商场顶部带逻辑（热更 UI · 迁移自 C# ShopController v7）。布局 ui/shop/wnd_shop.xml。
-- 默认收起，HUD 右侧栏「商店」键 Shop_Toggle 切显隐；显示期 poll Shop_State.stock（Lua 全局表）→ shop_card 模板 8 卡。
-- 卡点击 Shop_OnCardClick(GO 键反查 idx)→Shop_OnBuyClicked；买失败读 Shop_State.last_error 弹 toast。刷新→Shop_Refresh。
-- 根面板显隐由 "BattleHudShown" 事件驱动 + 注册 Battle_SetShopRef(band)（拖场上单位入商场回收守卫）。
WndShop_State = WndShop_State or {
    panel = nil, band = nil, list = nil, gold = nil, refresh_lbl = nil, toast = nil,
    core_band = nil, core_list = nil, core_gold = nil, core_pending = nil, core_toast = nil,
    timer = nil, shown = false, open = false, core_active = false,
    last_hash = "", card_map = {}, toast_ticks = 0, opened_once = false,
}

function Shop_OnLoad(panel)
    WndShop_State.panel = panel
    WndShop_State.band  = UI_Find(panel, "shop_band")
    WndShop_State.list  = UI_Find(panel, "shop_list")
    WndShop_State.gold  = UI_Find(panel, "gold")
    WndShop_State.toast = UI_Find(panel, "toast")
    WndShop_State.core_band = UI_Find(panel, "core_shop_band")
    WndShop_State.core_list = UI_Find(panel, "core_shop_list")
    WndShop_State.core_gold = UI_Find(panel, "core_gold")
    WndShop_State.core_pending = UI_Find(panel, "core_pending")
    WndShop_State.core_toast = UI_Find(panel, "core_toast")
    WndShop_State.shop_lv = UI_Find(panel, "shop_lv")
    local rbtn = UI_Find(panel, "btn_refresh")
    if rbtn ~= nil then WndShop_State.refresh_lbl = UI_Find(rbtn, "lbl") end
    local ebtn = UI_Find(panel, "btn_buyexp")
    if ebtn ~= nil then WndShop_State.buyexp_lbl = UI_Find(ebtn, "lbl") end
    UI_SetActive(panel, false)
end

local function ensure_panel()
    if WndShop_State.panel == nil then
        WndShop_State.panel = UI_LoadPanel("ui/shop/wnd_shop.xml")
    end
    return WndShop_State.panel
end

local function rebuild_cards(stock)
    local is_core = BattleV2_IsCoreMode ~= nil and BattleV2_IsCoreMode()
    local list = is_core and WndShop_State.core_list or WndShop_State.list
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
            local template = is_core and "core_shop_card" or "shop_card"
            local card = UI_CreateFromTemplate(list, template, "shop_" .. i)
            if card ~= nil then
                WndShop_State.card_map[card] = i   -- GO 键反查 idx（onClick sender 用）
                local pic = UI_Find(card, "pic")
                if pic ~= nil and sprite ~= "" then
                    UI_SetImage(pic, is_core and sprite or (sprite .. "_idle_0"))
                end
                local snm = UI_Find(card, "sname")
                if snm ~= nil then UI_SetText(snm, nm) end
                local bt = UI_Find(card, "buytxt")
                if bt ~= nil then UI_SetText(bt, (cost > 0) and (cost .. " 金") or "不可购") end
                if is_core and UI_AttachDragSource ~= nil then
                    UI_AttachDragSource(card, npcId, "squad_shop")
                end
            end
        end
    end
end

-- 同步（金币 + 刷新费 + 货架·全局便于按钮后即时刷）
function Shop_SyncNow()
    local g = (Economy_State and Economy_State.gold) or 0
    if WndShop_State.gold ~= nil then UI_SetText(WndShop_State.gold, "金币: " .. g) end
    if WndShop_State.core_gold ~= nil then UI_SetText(WndShop_State.core_gold, "基金: " .. g) end
    if WndShop_State.core_pending ~= nil then
        local pending = Order_GetPendingSquad ~= nil and Order_GetPendingSquad() or nil
        UI_SetText(WndShop_State.core_pending,
            pending ~= nil and ("待挂载: " .. tostring(pending.name or pending.npc_id)) or "点/拖兵种，再点武将")
    end
    if WndShop_State.refresh_lbl ~= nil and Shop_GetRefreshCost ~= nil then
        local cost = Shop_GetRefreshCost() or 0
        UI_SetText(WndShop_State.refresh_lbl, "刷新(" .. cost .. "金)")
    end
    -- 商店等级 + 经验进度 + 买经验按钮（2026-06-27 玩法重构 P1a UI）
    local lv = (Shop_GetLevel and Shop_GetLevel()) or 1
    local cap = (Economy_State and Economy_State.shop_level_cap) or 9
    if WndShop_State.shop_lv ~= nil then
        if lv >= cap then
            UI_SetText(WndShop_State.shop_lv, "商店 Lv." .. lv .. " (满级)")
        else
            local exp = (Economy_State and Economy_State.exp) or 0
            local req = (Economy_GetExpRequired and Economy_GetExpRequired(lv)) or 0
            UI_SetText(WndShop_State.shop_lv, string.format("商店 Lv.%d  经验 %d/%d", lv, exp, req))
        end
    end
    if WndShop_State.buyexp_lbl ~= nil then
        if lv >= cap then
            UI_SetText(WndShop_State.buyexp_lbl, "满级")
        else
            local c = (Economy_State and Economy_State.buy_exp_cost) or 4
            UI_SetText(WndShop_State.buyexp_lbl, "买经验\n-" .. c .. "金")
        end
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
        if WndShop_State.toast_ticks <= 0 then
            if WndShop_State.toast ~= nil then UI_SetActive(WndShop_State.toast, false) end
            if WndShop_State.core_toast ~= nil then UI_SetActive(WndShop_State.core_toast, false) end
        end
    end
    Shop_SyncNow()
end

-- HUD 右侧栏「商店」键 → 切顶部带显隐
function Shop_Toggle(sender)
    if ensure_panel() == nil then return end
    local is_core = BattleV2_IsCoreMode ~= nil and BattleV2_IsCoreMode()
    if is_core and (Battle_State == nil or Battle_State.phase ~= "Preparation") then return end
    local band = is_core and WndShop_State.core_band or WndShop_State.band
    if band == nil then return end
    WndShop_State.open = not WndShop_State.open
    UI_SetActive(band, WndShop_State.open)
    if WndShop_State.open then
        WndShop_State.last_hash = ""
        Shop_SyncNow()
    end
end

function Shop_ShowToast(msg)
    local is_core = BattleV2_IsCoreMode ~= nil and BattleV2_IsCoreMode()
    local toast = is_core and WndShop_State.core_toast or WndShop_State.toast
    if toast == nil then return end
    UI_SetText(toast, msg)
    UI_SetActive(toast, true)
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
        elseif err == "locked" or err == "interaction_locked" then Shop_ShowToast("战斗已开始")
        else Shop_ShowToast("无法购买") end
    elseif BattleV2_IsCoreMode ~= nil and BattleV2_IsCoreMode() then
        Shop_ShowToast("已选中队伍，请点武将卡或拖到武将")
    end
    WndShop_State.last_hash = ""
    Shop_SyncNow()
end

-- mode 6 备战专用显隐；不经过 BattleHudShown，避免改变 mode 5 旧商店生命周期。
function Shop_CoreSetVisible(shown)
    if shown == true and (BattleV2_IsCoreMode == nil or not BattleV2_IsCoreMode()) then return end
    if shown ~= true and WndShop_State.panel == nil then return end
    if ensure_panel() == nil then return end
    if shown ~= true and WndShop_State.core_active ~= true then
        if WndShop_State.core_band ~= nil then UI_SetActive(WndShop_State.core_band, false) end
        if WndShop_State.core_toast ~= nil then UI_SetActive(WndShop_State.core_toast, false) end
        return
    end
    WndShop_State.core_active = shown == true
    WndShop_State.shown = shown == true
    WndShop_State.open = shown == true
    UI_SetActive(WndShop_State.panel, shown == true)
    if WndShop_State.band ~= nil then UI_SetActive(WndShop_State.band, false) end
    if WndShop_State.core_band ~= nil then UI_SetActive(WndShop_State.core_band, shown == true) end
    if Battle_SetShopRef ~= nil then
        Battle_SetShopRef(shown == true and WndShop_State.core_band or nil)
    end
    if shown == true then
        if Shop_OnOpen ~= nil then Shop_OnOpen() end
        WndShop_State.last_hash = ""
        Shop_SyncNow()
    elseif WndShop_State.core_toast ~= nil then
        UI_SetActive(WndShop_State.core_toast, false)
    end
end

function Shop_OnRefresh(sender)
    if Shop_Refresh ~= nil then Shop_Refresh() end
    WndShop_State.last_hash = ""
    Shop_SyncNow()
end

-- 买经验（2026-06-27 玩法重构 P1a UI）：花金升商店等级 → 卡池出率改善。失败弹 toast。
-- 注：升级仍走现有 levelup→肉鸽三选一（复用本局 level 轴，决策 E）。升级后需手动刷新看新出率（TFT 同款）。
function Shop_OnBuyExp(sender)
    if Economy_BuyExp == nil then return end
    local ok = Economy_BuyExp()
    if ok ~= true then Shop_ShowToast("金币不足或已满级") end
    Shop_SyncNow()
end

-- 进/出对局显隐（监听 BattleHud_Open/Close 发的事件）
function Shop_OnBattleShown(shown)
    if shown then
        if ensure_panel() == nil then return end
        WndShop_State.core_active = false
        WndShop_State.shown = true
        WndShop_State.open = false
        UI_SetActive(WndShop_State.panel, true)
        if WndShop_State.band ~= nil then UI_SetActive(WndShop_State.band, false) end   -- 默认收起
        if WndShop_State.core_band ~= nil then UI_SetActive(WndShop_State.core_band, false) end
        if Battle_SetShopRef ~= nil then Battle_SetShopRef(WndShop_State.band) end
        if not WndShop_State.opened_once then
            if Shop_OnOpen ~= nil then Shop_OnOpen() end   -- 进局先铺货一次
            WndShop_State.opened_once = true
        end
    else
        WndShop_State.core_active = false
        WndShop_State.shown = false
        WndShop_State.open = false
        if WndShop_State.core_band ~= nil then UI_SetActive(WndShop_State.core_band, false) end
        if WndShop_State.panel ~= nil then UI_SetActive(WndShop_State.panel, false) end
    end
end

-- 注册事件 + 轮询（幂等·热重载安全）
Event_Off("BattleHudShown", Shop_OnBattleShown)
Event_On("BattleHudShown", Shop_OnBattleShown)
if WndShop_State.timer ~= nil then Timer_Cancel(WndShop_State.timer) end
WndShop_State.timer = Timer_Every(0.3, Shop_Poll)
