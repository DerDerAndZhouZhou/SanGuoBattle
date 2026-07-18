-- 对局结算弹窗逻辑（热更 UI · 迁移自 C# BattleResultController）。布局 ui/battle_result/wnd_battle_result.xml。
-- 设计：Timer_Every(0.3) 轮询 Battle_State.result_payload（Lua table，直读无需跨 xLua，复刻原 C# 0.3s poll）。
--   revive_available→复活页；kind=victory/failed/draw→结算页；nil→全隐。视图签名(revive:kind/result:kind)变化才重渲。
--   按钮→Result_OnClick*；task 奖励行按行 task_id（task_map 以按钮 GameObject 为键，onClick sender 反查）。
WndResult_State = WndResult_State or { panel = nil, refs = nil, timer = nil, shown_sig = "", task_map = {} }

-- OnLoad：缓存子控件引用 + 初始隐藏两子面板
function WndResult_OnLoad(panel)
    WndResult_State.panel = panel
    local r = {}
    r.result    = UI_Find(panel, "result_panel")
    r.revive    = UI_Find(panel, "revive_panel")
    r.title     = UI_Find(panel, "title")
    r.chapter   = UI_Find(panel, "chapter")
    r.rewardlist= UI_Find(panel, "rewardlist")
    r.btn_next  = UI_Find(panel, "btn_next")
    r.btn_retry = UI_Find(panel, "btn_retry")
    r.btn_double= UI_Find(panel, "btn_doublead")
    r.btn_back  = UI_Find(panel, "btn_back")
    r.rtitle    = UI_Find(panel, "rtitle")
    r.rdesc     = UI_Find(panel, "rdesc")
    WndResult_State.refs = r
    if r.result ~= nil then UI_SetActive(r.result, false) end
    if r.revive ~= nil then UI_SetActive(r.revive, false) end
end

local function ensure_panel()
    if WndResult_State.panel == nil then
        WndResult_State.panel = UI_LoadPanel("ui/battle_result/wnd_battle_result.xml")
    end
    return WndResult_State.panel
end

local function hide_all()
    local r = WndResult_State.refs
    if r == nil then return end
    if r.result ~= nil then UI_SetActive(r.result, false) end
    if r.revive ~= nil then UI_SetActive(r.revive, false) end
end

-- 奖励行（normal=文本; task=文本+领取/翻倍按钮）
local function render_rewards(payload)
    local r = WndResult_State.refs
    if r == nil or r.rewardlist == nil then return end
    UI_DestroyChildren(r.rewardlist)
    WndResult_State.task_map = {}
    local rewards = payload.rewards
    if rewards == nil then return end
    for i = 1, #rewards do
        local row = rewards[i]
        if row ~= nil then
            local entry = UI_CreateFromTemplate(r.rewardlist, "reward_row", "rw_" .. i)
            if entry ~= nil then
                local lbl   = UI_Find(entry, "rlabel")
                local claim = UI_Find(entry, "btn_claim")
                local dbl   = UI_Find(entry, "btn_double")
                if row.kind == "task" then
                    local progress = row.progress or 0
                    local target   = row.target or 0
                    local suffix   = row.claimed and "（已领）" or (row.done and "（可领）" or "")
                    if lbl ~= nil then UI_SetText(lbl, (row.label or "任务") .. "  " .. tostring(progress) .. "/" .. tostring(target) .. suffix) end
                    local can_claim = (row.done == true) and (row.claimed ~= true)
                    local meta = { task_id = row.task_id or "", claim = claim, double = dbl, label = lbl }
                    if claim ~= nil then UI_SetActive(claim, can_claim); WndResult_State.task_map[claim] = meta end
                    if dbl ~= nil then UI_SetActive(dbl, can_claim and (row.ad_double == true)); WndResult_State.task_map[dbl] = meta end
                else
                    local amount = row.amount or 0
                    local line
                    if amount > 0 then line = (row.label or "") .. "  +" .. tostring(amount)
                    elseif row.card_id ~= nil and row.card_id ~= "" then line = (row.label or "") .. "  " .. tostring(row.card_id)
                    else line = row.label or "" end
                    if lbl ~= nil then UI_SetText(lbl, line) end
                    if claim ~= nil then UI_SetActive(claim, false) end
                    if dbl ~= nil then UI_SetActive(dbl, false) end
                end
            end
        end
    end
end

local function show_result(payload)
    local r = WndResult_State.refs
    if r == nil then return end
    if r.revive ~= nil then UI_SetActive(r.revive, false) end
    local is_victory = (payload.kind == "victory")
    local is_draw = (payload.kind == "draw")
    if r.title ~= nil then
        UI_SetText(r.title, payload.title or (is_victory and "凯旋！" or (is_draw and "战成平局" or "营帐失守")))
        UI_SetColor(r.title, is_victory and "#FFD94CFF" or (is_draw and "#D9D9D9FF" or "#E66666FF"))
    end
    if r.chapter ~= nil then
        local ct = payload.chapter_finish_text or ""
        UI_SetText(r.chapter, ct)
        UI_SetActive(r.chapter, ct ~= "")
    end
    render_rewards(payload)
    if r.btn_next ~= nil then UI_SetActive(r.btn_next, (payload.next_level_id or 0) > 0) end
    if r.btn_retry ~= nil then UI_SetActive(r.btn_retry, payload.can_retry == true) end
    if r.btn_double ~= nil then UI_SetActive(r.btn_double, true) end
    if r.btn_back ~= nil then UI_SetActive(r.btn_back, true) end
    if r.result ~= nil then UI_SetActive(r.result, true) end
    if UI_BringToFront ~= nil and WndResult_State.panel ~= nil then UI_BringToFront(WndResult_State.panel) end
end

local function show_revive(payload)
    local r = WndResult_State.refs
    if r == nil then return end
    if r.result ~= nil then UI_SetActive(r.result, false) end
    if r.rtitle ~= nil then UI_SetText(r.rtitle, payload.revive_title or "营地危急！") end
    if r.rdesc ~= nil then UI_SetText(r.rdesc, payload.revive_desc or "看广告召唤援军") end
    if r.revive ~= nil then UI_SetActive(r.revive, true) end
    if UI_BringToFront ~= nil and WndResult_State.panel ~= nil then UI_BringToFront(WndResult_State.panel) end
end

-- 轮询（全局，便于测试直接调）
function WndResult_Poll()
    if BattleUI_ShouldSuppressBattlePanels ~= nil and BattleUI_ShouldSuppressBattlePanels() then
        if WndResult_State.panel ~= nil then hide_all(); UI_SetActive(WndResult_State.panel, false) end
        WndResult_State.shown_sig = ""
        return
    end
    local payload = Battle_State and Battle_State.result_payload or nil
    if payload == nil then
        if WndResult_State.panel ~= nil then hide_all() end
        WndResult_State.shown_sig = ""
        return
    end
    if ensure_panel() == nil then return end
    local revive = (payload.revive_available == true)
    local sig = (revive and "revive:" or "result:") .. tostring(payload.kind or "")
    if sig == WndResult_State.shown_sig then return end
    WndResult_State.shown_sig = sig
    if revive then show_revive(payload) else show_result(payload) end
end

-- ===== 按钮 → Lua 全局（复刻原 C# 接线）=====
function WndResult_OnNext(sender)   if Result_OnClickNext ~= nil then Result_OnClickNext() end end
function WndResult_OnRetry(sender)  if Result_OnClickRetry ~= nil then Result_OnClickRetry() end end
function WndResult_OnDouble(sender) if Result_OnClickDoubleReward ~= nil then Result_OnClickDoubleReward() end end
function WndResult_OnBack(sender)
    if Result_OnClickClaimAndExit ~= nil then Result_OnClickClaimAndExit() end
    if Battle_ReturnToMenu ~= nil then Battle_ReturnToMenu() end   -- 复刻 C# UnloadGameScene（切回 MainScene）
end
function WndResult_OnRevive(sender) if Result_OnClickReviveAd ~= nil then Result_OnClickReviveAd() end end
function WndResult_OnGiveUp(sender) if Result_OnClickGiveUp ~= nil then Result_OnClickGiveUp() end end

-- task 行领取/翻倍：按 sender(按钮 GO) 反查 task_id + 本地即时刷新（sig 不变 poll 不重渲）
local function task_local_refresh(meta)
    if meta.claim ~= nil then UI_SetActive(meta.claim, false) end
    if meta.double ~= nil then UI_SetActive(meta.double, false) end
    if meta.label ~= nil then
        local cur = UI_GetText(meta.label)
        if string.find(cur, "（已领）", 1, true) == nil then
            cur = string.gsub(cur, "（可领）", "")
            UI_SetText(meta.label, cur .. "（已领）")
        end
    end
end

function WndResult_OnTaskClaim(sender)
    local meta = WndResult_State.task_map[sender]
    if meta == nil then return end
    if Task_ClaimReward ~= nil then Task_ClaimReward(meta.task_id) end
    task_local_refresh(meta)
end

function WndResult_OnTaskDouble(sender)
    local meta = WndResult_State.task_map[sender]
    if meta == nil then return end
    if Task_ClaimDouble ~= nil then Task_ClaimDouble(meta.task_id) end
    task_local_refresh(meta)
end

-- 注册轮询（幂等·热重载安全）
if WndResult_State.timer ~= nil then Timer_Cancel(WndResult_State.timer) end
WndResult_State.timer = Timer_Every(0.3, WndResult_Poll)
