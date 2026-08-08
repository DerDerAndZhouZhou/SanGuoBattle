GM_State = GM_State or {
    panel = nil,
    status_text = nil,
    open = false,
    fixed_seed = 20260803,
    last_export = "",
}

local function gm_status(message)
    local text = tostring(message or "")
    if GM_State.status_text ~= nil then
        UI_SetText(GM_State.status_text, text)
    end
    print("[gm] " .. text)
    return text
end

function GM_OnLoad(panel)
    GM_State.panel = panel
    GM_State.status_text =
        UI_Find(panel, "status_text")
    GM_State.open = false
    UI_SetActive(panel, false)
end

local function gm_ensure_panel()
    if GM_State.panel == nil then
        GM_State.panel =
            UI_LoadPanel(
                "ui/gm_tools/wnd_gm_tools.xml")
    end
    return GM_State.panel
end

function GM_Show()
    local panel = gm_ensure_panel()
    if panel == nil then
        return false
    end
    GM_State.open = true
    UI_SetActive(panel, true)
    if UI_BringToFront ~= nil then
        UI_BringToFront(panel)
    end
    return true
end

function GM_Hide()
    GM_State.open = false
    if GM_State.panel ~= nil then
        UI_SetActive(GM_State.panel, false)
    end
end

function GM_Toggle()
    if GM_State.open then
        GM_Hide()
        return false
    end
    GM_Show()
    return true
end

local function gm_require(ok, result)
    if not ok then
        gm_status("失败："
            .. tostring(result))
        return false
    end
    return true
end

function GM_StartFixedSeed(seed_or_sender)
    if MatchFlow_IsActive ~= nil
            and MatchFlow_IsActive() then
        gm_status("失败：已有对局正在运行")
        return false, "match_flow_already_active"
    end
    local seed = type(seed_or_sender)
            == "number"
        and seed_or_sender
        or GM_State.fixed_seed
    local profile =
        MatchSetup_GetProfile ~= nil
        and MatchSetup_GetProfile()
        or nil
    if profile == nil then
        gm_status("失败：玩家档案不可用")
        return false, "profile_missing"
    end
    local match, create_error =
        Match_Create(
            seed,
            profile.unlocked_hero_ids)
    if match == nil then
        gm_status("失败：" .. tostring(
            create_error))
        return false, create_error
    end
    local ok, result =
        Match_SetupDrawRosters(match)
    if not gm_require(ok, result) then
        return false, result
    end
    ok, result =
        Match_BotPrepareRoster(match)
    if not gm_require(ok, result) then
        return false, result
    end
    ok, result =
        Match_SetupConfirmRoster(match)
    if not gm_require(ok, result) then
        return false, result
    end
    ok, result =
        Match_SetupBuildPassiveCandidates(
            match, {})
    if not gm_require(ok, result) then
        return false, result
    end
    ok, result =
        Match_SetupConfirmPassives(match)
    if not gm_require(ok, result) then
        return false, result
    end

    MatchSetup_State.current = match
    MatchSetup_State.pending = nil
    MatchSetup_State.scene_requested = false
    local published, publish_result =
        MatchSetup_PublishPending(match)
    if not gm_require(
            published, publish_result) then
        return false, publish_result
    end
    local requested, request_result =
        MatchSetup_RequestScene()
    if not gm_require(
            requested, request_result) then
        return false, request_result
    end
    gm_status(
        "固定 seed "
            .. tostring(seed)
            .. " 已跳过局前，正在进入战场")
    GM_Hide()
    return true, request_result
end

function GM_ForceReady()
    if MatchFlow_ForceReady == nil then
        gm_status("失败：MatchFlow 未加载")
        return false, "match_flow_missing"
    end
    local ok, result, snapshot =
        MatchFlow_ForceReady()
    if not gm_require(ok, result) then
        return false, result
    end
    gm_status(
        "准备完成，阶段="
            .. tostring(
                snapshot and snapshot.phase))
    return true, snapshot
end

function GM_AdvanceTicks(tick_count)
    local count = type(tick_count)
            == "number"
        and tick_count or 20
    if MatchFlow_AdvanceTicks == nil then
        gm_status("失败：MatchFlow 未加载")
        return false, "match_flow_missing"
    end
    local ok, result =
        MatchFlow_AdvanceTicks(count)
    if not gm_require(ok, result) then
        return false, result
    end
    gm_status(
        "已推进 " .. tostring(count)
            .. " tick，阶段="
            .. tostring(
                result and result.phase))
    return true, result
end

function GM_AdvanceOneSecond()
    return GM_AdvanceTicks(20)
end

function GM_AdvanceTenSeconds()
    return GM_AdvanceTicks(200)
end

function GM_RequestRetreat()
    if MatchFlow_RequestRetreatNow == nil then
        gm_status("失败：MatchFlow 未加载")
        return false, "match_flow_missing"
    end
    local ok, result =
        MatchFlow_RequestRetreatNow()
    if not gm_require(ok, result) then
        return false, result
    end
    gm_status("撤兵请求已提交")
    return true, result
end

local function gm_export(kind, value)
    if type(value) ~= "table" then
        gm_status("失败："
            .. tostring(kind)
            .. " 不可用")
        return nil, "export_value_missing"
    end
    local text =
        Match_CanonicalSerialize(value)
    GM_State.last_export = text
    local hash =
        Match_StableHash32 ~= nil
        and Match_StableHash32(text)
        or 0
    gm_status(
        tostring(kind)
            .. " 已导出，bytes="
            .. tostring(#text)
            .. " hash="
            .. tostring(hash))
    return text, nil
end

function GM_ExportSnapshot()
    if MatchFlow_GetSnapshot == nil then
        return nil, "match_flow_missing"
    end
    local snapshot, error_code =
        MatchFlow_GetSnapshot()
    if snapshot == nil then
        gm_status("失败："
            .. tostring(error_code))
        return nil, error_code
    end
    return gm_export("snapshot", snapshot)
end

function GM_ExportEvents()
    if MatchFlow_GetEvents == nil then
        return nil, "match_flow_missing"
    end
    local events, error_code =
        MatchFlow_GetEvents()
    if events == nil then
        gm_status("失败："
            .. tostring(error_code))
        return nil, error_code
    end
    return gm_export("events", events)
end

print("[gm_tools] current Match debugger loaded")
