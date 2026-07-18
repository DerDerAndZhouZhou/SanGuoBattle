-- Game/lua/module/economy/shop_manager.lua
-- Phase4-D (2026-06-01) — 抽卡买卡商店（"商场"业务层）
--
-- 借云顶之弈：刷新(消金币)→出一批可买卡；点击购买入背包；场上单位拖入商场回收。
-- 业务全 Lua（CLAUDE §1.1）；UI(InventoryController 商场Tab)仅 poll Shop_State.stock + 调 Shop_*。
-- 出率(2026-06-27 玩法重构 P1a): shop_odds.tab（商店等级×颜色权重 蓝/紫/橙 + lv2_prob），红将不产=只合成。价: card_price.tab。
-- 反套利: 红卡 recyclable=false 禁回收；非购买来源(抽卡/掉落)回收 ×0.5；gold_cap 已在 Economy_AddGold 封顶。
-- 刷新费(v6): 固定值 economy.shop_refresh_cost（不随基地档,用户拍板）。一次出 8 张。
-- 购买落点(v6): 背包有空→入背包; 背包满→落网格随机空位; 网格也满→拒绝(set last_error='no_space',UI 弹提示)。
--
-- CLAUDE §6: 全局 Shop_* + Shop_State 幂等 table

Shop_State = Shop_State or {
    ready = false,
    stock = {},
    slot_count = 8,                                -- v6：5→8（一次刷新 8 张，居中）
    refresh_cost_fixed = 2,                        -- v6：固定刷新费（用户拍板，不随基地档；Shop_Init 从 economy.shop_refresh_cost 覆盖）
    last_error = nil,                              -- 最近买/刷失败原因 "gold"/"no_space"（C# 读以弹提示）
    _price = nil,                                  -- card_price by rarity_int 缓存
    _lvmul = nil,
}

local function _cfg() return CS and CS.HeroDefense and CS.HeroDefense.Config and CS.HeroDefense.Config.ConfigBridge end

local function _core_mode()
    return BattleV2_IsCoreMode ~= nil and BattleV2_IsCoreMode()
end

local function _rbool(r, k)
    if Row_GetBool ~= nil then return Row_GetBool(r, k, false) end
    local s = (Row_GetString and Row_GetString(r, k, "false")) or "false"
    return s == "true" or s == "True" or s == "1"
end

function Shop_Init()
    Shop_State.stock = {}
    Shop_State._price = nil
    Shop_State._lvmul = nil
    Shop_State.last_error = nil
    local cfg = _cfg()
    if cfg ~= nil then
        local sc = cfg.GetTableInfo("economy", "key", "shop_slot_count")
        if sc ~= nil then Shop_State.slot_count = Row_GetInt(sc, "value", 8) end
        -- v6：刷新费改"固定值"（用户拍板，不随基地档）。单源 economy.shop_refresh_cost。
        local rc = cfg.GetTableInfo("economy", "key", "shop_refresh_cost")
        if rc ~= nil then Shop_State.refresh_cost_fixed = Row_GetInt(rc, "value", 2) end
    end
    Shop_State.ready = true
    print(string.format("[shop] init done slot_count=%d refresh_cost(fixed)=%d", Shop_State.slot_count, Shop_State.refresh_cost_fixed or 2))
end

-- 商店等级（2026-06-27 玩法重构 P1a）：复用本局 Economy level（击杀/买经验喂），封顶 shop_level_cap。
function Shop_GetLevel()
    local lv = (Economy_State and Economy_State.level) or 1
    local cap = (Economy_State and Economy_State.shop_level_cap) or 9
    if lv > cap then lv = cap end
    if lv < 1 then lv = 1 end
    return lv
end

-- card_price 按 rarity_int 缓存
function Shop_GetPrice(rarity_int)
    if Shop_State._price == nil then
        Shop_State._price = {}
        local cfg = _cfg()
        if cfg ~= nil and Row_ListToArray ~= nil then
            for _, r in ipairs(Row_ListToArray(cfg.GetTableList("card_price"))) do
                local rr = Row_GetInt(r, "rarity", 0)
                if rr > 0 then
                    Shop_State._price[rr] = {
                        buy_base      = Row_GetInt(r, "buy_base", 0),
                        recycle_ratio = Row_GetFloat(r, "recycle_ratio", 0),
                        buyable       = _rbool(r, "buyable"),
                        recyclable    = _rbool(r, "recyclable"),
                    }
                end
            end
        end
    end
    return Shop_State._price[rarity_int]
end

-- lv_mul（GameConfig.card_buy_lv_mul {1:1,2:2,3:4}）
function Shop_GetLvMul(lv)
    if Shop_State._lvmul == nil then
        local tbl = { 1, 2, 4 }
        local cfg = _cfg()
        if cfg ~= nil then
            local row = cfg.GetTableInfo("GameConfig", "key", "card_buy_lv_mul")
            if row ~= nil then
                local parsed = {}
                for k, v in string.gmatch(Row_GetString(row, "value", ""), '"([%w]+)"%s*:%s*([%d%.]+)') do parsed[tonumber(k)] = tonumber(v) end
                if parsed[1] then tbl = { parsed[1], parsed[2] or 2, parsed[3] or 4 } end
            end
        end
        Shop_State._lvmul = tbl
    end
    return Shop_State._lvmul[lv] or Shop_State._lvmul[#Shop_State._lvmul]
end

-- 买价：buy_base × lv_mul；不可买(红卡/无价)返回 -1
function Shop_GetBuyCost(rarity_int, lv)
    local p = Shop_GetPrice(rarity_int)
    if p == nil or not p.buyable or p.buy_base <= 0 then return -1 end
    return math.floor(p.buy_base * Shop_GetLvMul(lv or 1))
end

function Shop_GetRefreshCost()
    -- v6 固定刷新费（不随基地档；云顶式）
    return Shop_State.refresh_cost_fixed or 2
end

local function _npc_rarity(npc_id)
    local cfg = _cfg(); if cfg == nil then return 0 end
    local row = cfg.GetTableInfo("npc", "id", tostring(npc_id))
    return (row and Row_GetInt(row, "rarity", 0)) or 0
end

-- 池→stock 填充（共用：付费刷新 / 免费铺货）。不处理扣费/事件。
-- 2026-06-27 玩法重构 P1a：出率改由 shop_odds.tab（商店等级×颜色权重 + lv2_prob）驱动，不再走 random_pool 1004。
--   流程：按 shop_level 行 roll 颜色(蓝2/紫3/橙4) → Pool_PickHeroByRarity（含 npc_card_sprite 放行 + 后续武将树80/20）
--          → 按 lv2_prob roll 卡牌合成等级(1或2，永不3)。某颜色无已接入武将则该格跳过(出卡数<slot)。
local function _shop_odds_row()
    local cfg = _cfg(); if cfg == nil then return nil end
    return cfg.GetTableInfo("shop_odds", "shop_level", tostring(Shop_GetLevel()))
end

local function _fill_stock()
    Shop_State.stock = {}
    if _core_mode() then
        local skus = (Order_GetSquadSkus ~= nil and Order_GetSquadSkus()) or {}
        for _, sku in ipairs(skus) do
            Shop_State.stock[#Shop_State.stock + 1] = {
                npc_id = sku.npc_id, lv = 1, rarity_int = 0,
                buy_cost = sku.price, squad_sku = true,
            }
        end
        return
    end
    local row = _shop_odds_row()
    local wr = (row and Row_GetInt(row, "w_rare",   0)) or 100   -- 蓝 rRare(2)
    local we = (row and Row_GetInt(row, "w_epic",   0)) or 0     -- 紫 rEpic(3)
    local wl = (row and Row_GetInt(row, "w_legend", 0)) or 0     -- 橙 rLegend(4)
    local lv2p = (row and Row_GetInt(row, "lv2_prob", 0)) or 0
    local total = wr + we + wl
    for _ = 1, (Shop_State.slot_count or 8) do
        local rarity_int = 2
        if total > 0 then
            local roll = math.random(1, total)
            if roll <= wr then rarity_int = 2
            elseif roll <= wr + we then rarity_int = 3
            else rarity_int = 4 end
        end
        local npc_id = (Pool_PickHeroByRarity and Pool_PickHeroByRarity(rarity_int)) or nil
        if npc_id ~= nil and npc_id > 0 then
            local lv = 1
            if lv2p > 0 and math.random(1, 100) <= lv2p then lv = 2 end
            local rr = _npc_rarity(npc_id)
            Shop_State.stock[#Shop_State.stock + 1] = {
                npc_id = npc_id, lv = lv, rarity_int = rr, buy_cost = Shop_GetBuyCost(rr, lv),
            }
            if Metric_OnCardShown ~= nil then Metric_OnCardShown(npc_id) end  -- §12 选率分母
        end
    end
end

-- 刷新：扣费 → Pool_GenerateN(1004) 填 stock
function Shop_Refresh()
    if not Shop_State.ready then return false end
    if _core_mode() then
        Shop_State.last_error = "locked"
        return false
    end
    local cost = Shop_GetRefreshCost()
    if Economy_GetGold == nil or Economy_GetGold() < cost then
        if Event_Emit then Event_Emit("ShopRefreshFailed", "gold") end
        return false
    end
    Economy_SpendGold(cost, "shop_refresh")
    _fill_stock()
    if Event_Emit then
        Event_Emit("ShopChanged")
        Event_Emit("InventoryRefreshed")  -- F2/D-4：刷新归商店后，IB001-003「本局刷新N次」任务计数迁此
    end
    print(string.format("[shop] refresh spent %dg → %d cards", cost, #Shop_State.stock))
    return true
end

-- 免费铺货（首次打开 / 空货架）：不扣费
function Shop_FillFree()
    if not Shop_State.ready then return false end
    _fill_stock()
    if Event_Emit then Event_Emit("ShopChanged") end
    print(string.format("[shop] free fill → %d cards", #Shop_State.stock))
    return true
end

-- C# 商场打开钩子：空货架则免费铺一次（云顶式首抽免费；UI 仅渲染）
function Shop_OnOpen()
    if not Shop_State.ready then return end
    if #(Shop_State.stock or {}) == 0 then Shop_FillFree() end
end

-- v6 — 取 npc 的占位 w/h（落网格随机空位用）
local function _npc_occupy_wh(npc_id)
    local npc = Unit_GetNpcRow and Unit_GetNpcRow(npc_id) or nil
    local occ_id = (npc and Row_GetInt and Row_GetInt(npc, "occupy_id", 1)) or 1
    if Unit_GetOccupy ~= nil then
        local occ = Unit_GetOccupy(occ_id)
        if occ and occ.width and occ.height then return occ.width, occ.height end
    end
    return 1, 1
end

-- v6 — bbox(row,col,w,h) 是否完全可落（界内 + 非基地列 + 己方区 + 无单位相交）
-- R1c (2026-06-10) 三区门控：买卡=背包来源新部署 → 与拖背包卡(place_logic.Place_BboxInOwnZone)同受限，
--   满背包直落网格只能落【己方区】，不得随机落到公共区/敌方区（块1-D1.2）。
function Shop_CellFootprintFree(row, col, w, h)
    for r = row, row + h - 1 do
        for c = col, col + w - 1 do
            if Battle_IsCellInBounds == nil or not Battle_IsCellInBounds(r, c) then return false end
            if Battle_IsCellInCamp ~= nil and Battle_IsCellInCamp(r, c) then return false end   -- 左/右基地列禁
            if Battle_IsCellInOwnZone ~= nil and not Battle_IsCellInOwnZone(r, c) then return false end  -- R1c 己方区限制
        end
    end
    if Unit_FindIntersecting ~= nil then
        local hits = Unit_FindIntersecting(row, col, w, h)
        if hits and #hits > 0 then return false end
    end
    return true
end

-- v6 — 为 npc 找一个随机可落空位（背包满时买卡直落网格）。返回 row,col 或 nil。
function Shop_FindRandomEmptyCellFor(npc_id)
    local w, h = _npc_occupy_wh(npc_id)
    local rows = (GridState_State and GridState_State.rows) or 8
    local cols = (GridState_State and GridState_State.cols) or 12
    local cands = {}
    for r = 1, rows do
        for c = 1, cols do
            if Shop_CellFootprintFree(r, c, w, h) then cands[#cands + 1] = { r = r, c = c } end
        end
    end
    if #cands == 0 then return nil end
    local pick = cands[math.random(1, #cands)]
    return pick.r, pick.c
end

-- 购买 stock[idx]（v6 落点规则）：背包有空→入背包；背包满→落网格随机空位；网格也满→拒绝(不扣钱+last_error)
function Shop_OnBuyClicked(idx)
    Shop_State.last_error = nil
    local card = Shop_State.stock[idx]
    if card == nil or card.buy_cost <= 0 then return false end
    if _core_mode() then
        if Order_SelectSquadByNpcId ~= nil and Order_SelectSquadByNpcId(card.npc_id) then
            if Event_Emit ~= nil then Event_Emit("ShopChanged") end
            return true
        end
        Shop_State.last_error = (Order_State and Order_State.last_error) or "locked"
        return false
    end
    if Economy_GetGold == nil or Economy_GetGold() < card.buy_cost then
        Shop_State.last_error = "gold"
        if Event_Emit then Event_Emit("ShopBuyFailed", "gold") end
        return false
    end
    -- 先定落点（不先扣钱）
    local stash_ok = (Stash_IsFull == nil) or (not Stash_IsFull())
    local gr, gc = nil, nil
    if not stash_ok then
        -- 2026-06-27 玩法重构 P1c：背包满→买卡直落网格=新部署，超人口上限则拒绝（不扣钱）。
        if Pop_CanDeploy ~= nil and not Pop_CanDeploy(card.npc_id) then
            Shop_State.last_error = "population"
            if Event_Emit then Event_Emit("ShopBuyFailed", "population") end
            return false
        end
        gr, gc = Shop_FindRandomEmptyCellFor(card.npc_id)
        if gr == nil then
            Shop_State.last_error = "no_space"
            if Event_Emit then Event_Emit("ShopBuyFailed", "no_space") end
            print("[shop] buy blocked: 背包+网格都满 npc=" .. tostring(card.npc_id))
            return false
        end
    end
    Economy_SpendGold(card.buy_cost, "shop_buy")
    if stash_ok then
        if Stash_AddCard then Stash_AddCard(card.npc_id, card.lv, "shop") end
    else
        if Unit_Spawn then Unit_Spawn(card.npc_id, gr, gc, card.lv or 1, nil) end
        print(string.format("[shop] 背包满→买卡直落网格 (%d,%d) npc=%d", gr, gc, card.npc_id))
    end
    if Metric_OnCardPicked ~= nil then Metric_OnCardPicked(card.npc_id) end  -- §12 选率分子
    table.remove(Shop_State.stock, idx)
    if Event_Emit then Event_Emit("ShopChanged") end
    return true
end

-- 纯查询：某卡出售价（不扣不加金）。给背包卡右侧售价标签 + 回收逻辑共用（DRY）。
-- 反套利：红卡/不可回收 → 0；非购买来源(抽卡/掉落/合成) ×0.5。
function Shop_GetSellValue(npc_id, lv, source)
    local rr = _npc_rarity(npc_id)
    local p = Shop_GetPrice(rr)
    if p == nil or not p.recyclable then return 0 end
    local buy_cost = Shop_GetBuyCost(rr, lv or 1)
    if buy_cost <= 0 then return 0 end
    local value = math.floor(buy_cost * p.recycle_ratio)
    if source ~= "shop" and source ~= "buy" then value = math.floor(value * 0.5) end  -- 反套利①来源衰减
    return value
end

-- 回收：场上 / 背包卡拖入商场出售。返回回收值(>0)或 false。
function Shop_RecycleUnit(npc_id, lv, source)
    if _core_mode() then return false end
    local value = Shop_GetSellValue(npc_id, lv, source)
    if value <= 0 then return false end                          -- 红卡/不可回收/无价 → 拒
    if Economy_AddGold then Economy_AddGold(value, "shop_recycle") end
    return value
end

function Shop_GetStock() return Shop_State.stock or {} end
function Shop_ResetAll() Shop_State.stock = {} end

if Shop_State._loaded ~= true then Shop_State._loaded = true; print("[shop_manager] loaded") end

