-- 升级三选一奖励弹窗逻辑（热更 UI · 迁移自 C# RewardChooseController）。布局 ui/reward_choose/wnd_reward_choose.xml。
-- 设计：Timer_Every(0.2) 轮询 Rogue_State.current_choices（Lua table·复刻 C# 0.2s poll）。非 nil→显示+填 3 卡(id 签名变才重填)+刷倒计时；nil→隐藏。
--   选项点击→Rogue_PickChoice(1/2/3)；倒计时读权威 Lua 计时器 Rogue_GetChoiceTimeLeft（暂停随之冻结）。
WndReward_State = WndReward_State or { panel = nil, refs = nil, timer = nil, last_hash = "", shown = false }

local RARITY_SHORT = { rCommon = "白", rRare = "蓝", rEpic = "紫", rMythic = "橙" }

function WndReward_OnLoad(panel)
    WndReward_State.panel = panel
    local r = { title = UI_Find(panel, "title"), countdown = UI_Find(panel, "countdown"), choices = {} }
    for i = 0, 2 do
        local c = UI_Find(panel, "choice_" .. i)
        r.choices[i + 1] = { btn = c, name = (c ~= nil) and UI_Find(c, "cname") or nil, desc = (c ~= nil) and UI_Find(c, "cdesc") or nil }
    end
    WndReward_State.refs = r
    UI_SetActive(panel, false)
end

local function ensure_panel()
    if WndReward_State.panel == nil then WndReward_State.panel = UI_LoadPanel("ui/reward_choose/wnd_reward_choose.xml") end
    return WndReward_State.panel
end

-- 填 3 张卡（超出选项数的卡隐藏）
local function fill(choices)
    local r = WndReward_State.refs
    if r == nil then return end
    if r.title ~= nil then UI_SetText(r.title, "升级！选择奖励") end
    for i = 1, 3 do
        local card = r.choices[i]
        local has = (i <= #choices)
        if card.btn ~= nil then UI_SetActive(card.btn, has) end
        if has then
            local c = choices[i]
            local short = RARITY_SHORT[c.rarity or "rCommon"] or (c.rarity or "")
            if card.name ~= nil then UI_SetText(card.name, (c.name or "?") .. "\n[" .. short .. "]") end
            if card.desc ~= nil then UI_SetText(card.desc, c.description or "") end
        end
    end
end

local function update_countdown()
    local r = WndReward_State.refs
    if r == nil or r.countdown == nil then return end
    local left = (Rogue_GetChoiceTimeLeft ~= nil) and Rogue_GetChoiceTimeLeft() or 0
    if left < 0 then left = 0 end
    UI_SetText(r.countdown, string.format("%.1fs", left))
end

local function hide()
    if WndReward_State.shown then
        WndReward_State.shown = false
        WndReward_State.last_hash = ""
        if WndReward_State.panel ~= nil then UI_SetActive(WndReward_State.panel, false) end
    end
end

-- 轮询（全局，便于测试直接调）
function WndReward_Poll()
    if BattleUI_ShouldSuppressBattlePanels ~= nil and BattleUI_ShouldSuppressBattlePanels() then
        hide()
        return
    end
    local choices = Rogue_State and Rogue_State.current_choices or nil
    if choices == nil then hide(); return end
    if ensure_panel() == nil then return end
    local hash = ""
    for i = 1, #choices do hash = hash .. tostring(choices[i].id) .. "," end
    if hash ~= WndReward_State.last_hash then
        WndReward_State.last_hash = hash
        fill(choices)
        WndReward_State.shown = true
        UI_SetActive(WndReward_State.panel, true)
        if UI_BringToFront ~= nil then UI_BringToFront(WndReward_State.panel) end
    end
    update_countdown()
end

local function pick(idx)
    if Rogue_PickChoice ~= nil then Rogue_PickChoice(idx) end
    WndReward_Poll()   -- 立即同步（选完 current_choices 可能清空→隐藏）
end
function WndReward_OnChoice0(sender) pick(1) end
function WndReward_OnChoice1(sender) pick(2) end
function WndReward_OnChoice2(sender) pick(3) end

-- 注册轮询（幂等·热重载安全）
if WndReward_State.timer ~= nil then Timer_Cancel(WndReward_State.timer) end
WndReward_State.timer = Timer_Every(0.2, WndReward_Poll)
