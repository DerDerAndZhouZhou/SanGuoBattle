WndMatchSetup_State = WndMatchSetup_State or {
    panel = nil,
    refs = nil,
    snapshot = nil,
    selected_slot = 1,
    selected_hero_id = 0,
    replacement_card_map = {},
    passive_card_map = {},
    hero_card_map = {},
    replacement_open = false,
    passive_signature = "",
    last_error = "",
}

local MATCH_SETUP_REPLACEMENT_COLUMNS = 2
local MATCH_SETUP_PASSIVE_COLUMNS = 2
local MATCH_SETUP_FACTION_COLORS = {
    shu = "#A8C68FFF",
    wei = "#A9B8CCFF",
    wu = "#D5A39BFF",
}

local function match_setup_passive_name(
        passive_id)
    if passive_id == nil
            or passive_id == 0 then
        return "尚未镶卡"
    end
    local bridge = CS
        and CS.HeroDefense
        and CS.HeroDefense.Config
        and CS.HeroDefense.Config.ConfigBridge
        or nil
    if bridge == nil then
        return "被动 "
            .. tostring(passive_id)
    end
    local row = bridge.GetTableInfo(
        "prematch_passive",
        "id",
        tostring(passive_id))
    if row == nil then
        return "被动 "
            .. tostring(passive_id)
    end
    return Row_GetString(
        row,
        "name",
        tostring(passive_id))
end

local function match_setup_show_status(
        message)
    WndMatchSetup_State.last_error =
        tostring(message or "")
    local refs = WndMatchSetup_State.refs
    if refs ~= nil
            and refs.status_text ~= nil then
        UI_SetText(
            refs.status_text,
            WndMatchSetup_State.last_error)
    end
end

function WndMatchSetup_OnLoad(panel)
    WndMatchSetup_State.panel = panel
    local refs = {
        roster_layer = UI_Find(
            panel, "roster_layer"),
        replacement_layer = UI_Find(
            panel, "replacement_layer"),
        passive_layer = UI_Find(
            panel, "passive_layer"),
        phase_title = UI_Find(
            panel, "phase_title"),
        timer_text = UI_Find(
            panel, "timer_text"),
        roster_hint = UI_Find(
            panel, "roster_hint"),
        replacement_count = UI_Find(
            panel, "replacement_count"),
        replacement_title = UI_Find(
            panel, "replacement_title"),
        replacement_list = UI_Find(
            panel, "replacement_list"),
        passive_list = UI_Find(
            panel, "passive_list"),
        selected_hero_text = UI_Find(
            panel, "selected_hero_text"),
        btn_confirm_roster = UI_Find(
            panel, "btn_confirm_roster"),
        status_text = UI_Find(
            panel, "status_text"),
        hero_cards = {},
    }
    for slot_index = 1, 6 do
        refs.hero_cards[slot_index] =
            UI_Find(
                panel,
                "hero_card_"
                    .. tostring(slot_index))
    end
    WndMatchSetup_State.refs = refs
    WndMatchSetup_State.hero_card_map = {}
    UI_SetActive(panel, false)
end

local function match_setup_ensure_panel()
    if WndMatchSetup_State.panel == nil then
        WndMatchSetup_State.panel =
            UI_LoadPanel(
                "ui/match_setup/wnd_match_setup.xml")
    end
    return WndMatchSetup_State.panel
end

local function match_setup_set_portrait(
        node, hero, compact)
    if node == nil or hero == nil then
        return
    end
    local sprite = compact
        and hero.avatar_sprite
        or hero.sprite
    if (sprite == nil or sprite == "")
            and hero.sprite ~= nil then
        sprite = hero.sprite
    end
    if sprite ~= nil
            and sprite ~= "" then
        UI_SetImage(node, sprite)
        UI_SetColor(node, "#FFFFFFFF")
    else
        UI_SetColor(
            node,
            MATCH_SETUP_FACTION_COLORS[
                hero.faction]
                or "#D8C8A8FF")
    end
end

local function match_setup_render_hero_card(
        card, slot_index, hero_id,
        snapshot)
    if card == nil then
        return
    end
    local hero = HeroRoster_Get ~= nil
        and HeroRoster_Get(hero_id)
        or nil
    UI_SetActive(card, hero ~= nil)
    if hero == nil then
        return
    end
    WndMatchSetup_State.hero_card_map[
        card] = slot_index
    match_setup_set_portrait(
        UI_Find(card, "portrait"),
        hero,
        false)
    UI_SetText(
        UI_Find(card, "hero_name"),
        (hero.faction_name or "")
            .. "·" .. (hero.name or ""))
    UI_SetText(
        UI_Find(card, "hero_info"),
        (hero.troop_name or "")
            .. "｜" .. (hero.role or "")
            .. "\n生命 "
            .. tostring(hero.max_hp or 0)
            .. "　自带 "
            .. (hero.skill_name or ""))
    local passive_id = snapshot.setup
        .passive.own.assignments[
            hero_id]
    UI_SetText(
        UI_Find(card, "passive_name"),
        match_setup_passive_name(
            passive_id))
    local locked =
        snapshot.setup.locked_slots[
            slot_index] == true
    UI_SetText(
        UI_Find(card, "lock_label"),
        locked and "已锁定" or "")
    local selected =
        snapshot.phase == "setup_passive"
        and hero_id
            == WndMatchSetup_State
                .selected_hero_id
    UI_SetColor(
        card,
        selected
            and "#D8C36CFF"
            or locked
                and "#B6AA92E8"
                or "#F2E6CCD9")
end

local function match_setup_render_roster(
        snapshot)
    local refs = WndMatchSetup_State.refs
    local roster = snapshot
        and snapshot.setup
        and snapshot.setup.rosters
        and snapshot.setup.rosters.own
        or {}
    for slot_index = 1, 6 do
        match_setup_render_hero_card(
            refs.hero_cards[slot_index],
            slot_index,
            roster[slot_index],
            snapshot)
    end
end

local function match_setup_set_replacement_card(
        card, hero_id)
    if card == nil then
        return
    end
    local hero = HeroRoster_Get ~= nil
        and HeroRoster_Get(hero_id)
        or nil
    UI_SetActive(card, hero ~= nil)
    if hero == nil then
        return
    end
    WndMatchSetup_State
        .replacement_card_map[card] =
        hero_id
    match_setup_set_portrait(
        UI_Find(card, "portrait"),
        hero,
        true)
    UI_SetText(
        UI_Find(card, "hero_name"),
        (hero.faction_name or "")
            .. "·" .. (hero.name or ""))
    UI_SetText(
        UI_Find(card, "hero_info"),
        (hero.troop_name or "")
            .. "｜" .. (hero.role or "")
            .. "\n生命 "
            .. tostring(hero.max_hp or 0)
            .. "　输出 "
            .. tostring(hero.hero_dps or 0)
            .. "\n自带："
            .. (hero.skill_name or ""))
end

local function match_setup_build_replacement_list(
        slot_index)
    local refs = WndMatchSetup_State.refs
    if refs == nil
            or refs.replacement_list == nil then
        return false
    end
    local candidates, candidate_error =
        MatchSetup_GetReplacementCandidates(
            slot_index)
    if candidates == nil then
        match_setup_show_status(
            "无法替换："
                .. tostring(candidate_error))
        return false
    end
    UI_DestroyChildren(
        refs.replacement_list)
    WndMatchSetup_State
        .replacement_card_map = {}
    local row_count = math.ceil(
        #candidates
            / MATCH_SETUP_REPLACEMENT_COLUMNS)
    for row_index = 1, row_count do
        local row = UI_CreateFromTemplate(
            refs.replacement_list,
            "match_replacement_row",
            "replacement_row_"
                .. tostring(row_index))
        if row ~= nil then
            for column_index = 1,
                    MATCH_SETUP_REPLACEMENT_COLUMNS do
                local candidate_index =
                    (row_index - 1)
                        * MATCH_SETUP_REPLACEMENT_COLUMNS
                        + column_index
                match_setup_set_replacement_card(
                    UI_Find(
                        row,
                        "slot_"
                            .. tostring(
                                column_index)),
                    candidates[
                        candidate_index])
            end
        end
    end
    local roster =
        WndMatchSetup_State.snapshot
            .setup.rosters.own
    local current = HeroRoster_Get(
        roster[slot_index])
    UI_SetText(
        refs.replacement_title,
        "替换 "
            .. (current
                and current.name
                or ("槽位 "
                    .. tostring(
                        slot_index))))
    return true
end

local function match_setup_set_passive_card(
        card, item)
    if card == nil then
        return
    end
    UI_SetActive(card, item ~= nil)
    if item == nil then
        return
    end
    WndMatchSetup_State
        .passive_card_map[card] = item
    UI_SetText(
        UI_Find(card, "passive_name"),
        item.name or tostring(item.passive_id))
    UI_SetText(
        UI_Find(card, "score"),
        "适配 " .. tostring(item.score))
    UI_SetText(
        UI_Find(card, "description"),
        item.description or "")
    local badge = ""
    if item.assigned_hero_id
            == WndMatchSetup_State
                .selected_hero_id then
        badge = "当前已镶嵌"
    elseif item.assigned_hero_id
            and item.assigned_hero_id > 0 then
        local owner =
            HeroRoster_Get(
                item.assigned_hero_id)
        badge = "已由 "
            .. (owner
                and owner.name
                or tostring(
                    item.assigned_hero_id))
            .. " 使用"
    elseif item.recommended then
        badge = item.favorite
            and "推荐 · 收藏"
            or "推荐"
    elseif item.favorite then
        badge = "收藏"
    end
    UI_SetText(
        UI_Find(card, "recommend_badge"),
        badge)
    UI_SetColor(
        card,
        item.assigned_hero_id
                == WndMatchSetup_State
                    .selected_hero_id
            and "#D8C36CFF"
            or item.assigned_hero_id
                    and item.assigned_hero_id > 0
                and "#AAA398E8"
                or item.recommended
                    and "#DDE8C7F2"
                    or "#F2E6CCF2")
end

local function match_setup_build_passive_list()
    local refs = WndMatchSetup_State.refs
    local hero_id =
        WndMatchSetup_State.selected_hero_id
    if refs == nil
            or refs.passive_list == nil
            or hero_id <= 0 then
        return
    end
    local built, build_error =
        MatchSetup_BuildPassiveCandidates()
    if not built then
        match_setup_show_status(
            "无法生成被动："
                .. tostring(build_error))
        return
    end
    local items, candidate_error =
        MatchSetup_GetPassiveCandidates(
            hero_id)
    if items == nil then
        match_setup_show_status(
            "无法读取被动："
                .. tostring(candidate_error))
        return
    end
    UI_DestroyChildren(
        refs.passive_list)
    WndMatchSetup_State.passive_card_map = {}
    local row_count = math.ceil(
        #items / MATCH_SETUP_PASSIVE_COLUMNS)
    for row_index = 1, row_count do
        local row = UI_CreateFromTemplate(
            refs.passive_list,
            "match_passive_row",
            "passive_row_"
                .. tostring(row_index))
        if row ~= nil then
            for column_index = 1,
                    MATCH_SETUP_PASSIVE_COLUMNS do
                local item_index =
                    (row_index - 1)
                        * MATCH_SETUP_PASSIVE_COLUMNS
                        + column_index
                match_setup_set_passive_card(
                    UI_Find(
                        row,
                        "slot_"
                            .. tostring(
                                column_index)),
                    items[item_index])
            end
        end
    end
    local hero = HeroRoster_Get(hero_id)
    UI_SetText(
        refs.selected_hero_text,
        "当前："
            .. (hero and hero.name
                or tostring(hero_id)))
end

local function match_setup_assignment_signature(
        snapshot)
    local parts = {
        snapshot.phase,
        tostring(
            WndMatchSetup_State
                .selected_hero_id),
    }
    local roster =
        snapshot.setup.rosters.own
    local assignments =
        snapshot.setup.passive.own
            .assignments
    for index = 1, #roster do
        local hero_id = roster[index]
        parts[#parts + 1] =
            tostring(hero_id)
                .. ":"
                .. tostring(
                    assignments[hero_id]
                        or 0)
    end
    return table.concat(parts, "|")
end

local function match_setup_refresh(
        snapshot)
    if snapshot == nil
            or WndMatchSetup_State.refs == nil then
        return
    end
    WndMatchSetup_State.snapshot = snapshot
    local refs = WndMatchSetup_State.refs
    local passive_phase =
        snapshot.phase == "setup_passive"
    UI_SetText(
        refs.phase_title,
        passive_phase
            and "镶嵌被动"
            or snapshot.phase
                    == "setup_roster"
                and "抽取六将"
                or "进入战场")
    UI_SetText(
        refs.timer_text,
        snapshot.phase_total_ms > 0
            and string.format(
                "剩余 %.1f 秒",
                snapshot.phase_remaining_ms
                    / 1000)
            or "准备完成")
    UI_SetText(
        refs.replacement_count,
        "已替换 "
            .. tostring(
                snapshot.setup
                    .replacements_used)
            .. " / 2")
    UI_SetActive(
        refs.replacement_count,
        snapshot.phase == "setup_roster")
    UI_SetText(
        refs.roster_hint,
        passive_phase
            and "点击上方武将，查看并选择其推荐被动"
            or "点击武将可选择替换；最多替换两名")
    UI_SetActive(
        refs.btn_confirm_roster,
        snapshot.phase == "setup_roster")
    UI_SetActive(
        refs.passive_layer,
        passive_phase)
    if not passive_phase then
        UI_SetActive(
            refs.replacement_layer,
            WndMatchSetup_State
                .replacement_open)
    else
        WndMatchSetup_State
            .replacement_open = false
        UI_SetActive(
            refs.replacement_layer,
            false)
    end
    local roster =
        snapshot.setup.rosters.own
    if passive_phase then
        local selected_found = false
        for index = 1, #roster do
            if roster[index]
                    == WndMatchSetup_State
                        .selected_hero_id then
                selected_found = true
            end
        end
        if not selected_found then
            WndMatchSetup_State
                .selected_slot = 1
            WndMatchSetup_State
                .selected_hero_id =
                roster[1] or 0
        end
    end
    match_setup_render_roster(snapshot)
    local signature =
        match_setup_assignment_signature(
            snapshot)
    if passive_phase
            and signature
                ~= WndMatchSetup_State
                    .passive_signature then
        WndMatchSetup_State.passive_signature =
            signature
        match_setup_build_passive_list()
    end
end

function WndMatchSetup_Open(snapshot)
    local panel = match_setup_ensure_panel()
    if panel == nil then
        if MatchSetup_Abort ~= nil then
            MatchSetup_Abort(
                "match_setup_ui_missing")
        end
        return
    end
    if snapshot == nil
            and MatchSetup_GetSnapshot ~= nil then
        snapshot = MatchSetup_GetSnapshot()
    end
    WndMatchSetup_State.selected_slot = 1
    WndMatchSetup_State.selected_hero_id = 0
    WndMatchSetup_State.replacement_open = false
    WndMatchSetup_State.passive_signature = ""
    WndMatchSetup_State.last_error = ""
    UI_SetActive(panel, true)
    if UI_BringToFront ~= nil then
        UI_BringToFront(panel)
    end
    match_setup_show_status("")
    match_setup_refresh(snapshot)
end

function WndMatchSetup_Close()
    if WndMatchSetup_State.panel ~= nil then
        UI_SetActive(
            WndMatchSetup_State.panel,
            false)
    end
    WndMatchSetup_State.replacement_open =
        false
end

function WndMatchSetup_OnFrame(snapshot)
    match_setup_refresh(snapshot)
end

function WndMatchSetup_OnHeroCard(sender)
    local slot_index =
        WndMatchSetup_State.hero_card_map[
            sender]
    local snapshot =
        WndMatchSetup_State.snapshot
    if slot_index == nil
            or snapshot == nil then
        return
    end
    local hero_id =
        snapshot.setup.rosters.own[
            slot_index]
    if snapshot.phase == "setup_roster" then
        if snapshot.setup.locked_slots[
                slot_index] then
            match_setup_show_status(
                "该槽位本局已完成替换，不能再次修改")
            return
        end
        WndMatchSetup_State.selected_slot =
            slot_index
        if match_setup_build_replacement_list(
                slot_index) then
            WndMatchSetup_State
                .replacement_open = true
            UI_SetActive(
                WndMatchSetup_State.refs
                    .replacement_layer,
                true)
            match_setup_show_status("")
        end
        return
    end
    if snapshot.phase == "setup_passive" then
        WndMatchSetup_State.selected_slot =
            slot_index
        WndMatchSetup_State.selected_hero_id =
            hero_id
        WndMatchSetup_State.passive_signature =
            ""
        match_setup_refresh(snapshot)
    end
end

function WndMatchSetup_OnReplacementCard(sender)
    local hero_id =
        WndMatchSetup_State
            .replacement_card_map[sender]
    if hero_id == nil then
        return
    end
    WndMatchSetup_OnReplaceHero(
        WndMatchSetup_State.selected_slot,
        hero_id)
end

function WndMatchSetup_OnReplaceHero(
        slot_index, hero_id)
    local replaced, replace_payload =
        MatchSetup_ReplaceHero(
            slot_index, hero_id)
    if not replaced then
        match_setup_show_status(
            "替换失败："
                .. tostring(
                    replace_payload))
        return false
    end
    WndMatchSetup_State.replacement_open =
        false
    UI_SetActive(
        WndMatchSetup_State.refs
            .replacement_layer,
        false)
    local snapshot, snapshot_error =
        MatchSetup_GetSnapshot()
    if snapshot == nil then
        match_setup_show_status(
            tostring(snapshot_error))
        return false
    end
    WndMatchSetup_State.selected_hero_id =
        snapshot.setup.rosters.own[1]
            or 0
    WndMatchSetup_State.passive_signature =
        ""
    match_setup_show_status(
        replace_payload.advanced
            and "已替换两名武将，进入镶卡阶段"
            or "替换成功；还可替换一名武将")
    match_setup_refresh(snapshot)
    return true
end

function WndMatchSetup_OnCloseReplacement()
    WndMatchSetup_State.replacement_open =
        false
    if WndMatchSetup_State.refs ~= nil then
        UI_SetActive(
            WndMatchSetup_State.refs
                .replacement_layer,
            false)
    end
end

function WndMatchSetup_OnConfirmRoster()
    local confirmed, confirm_payload =
        MatchSetup_ConfirmRoster()
    if not confirmed then
        match_setup_show_status(
            "确认失败："
                .. tostring(
                    confirm_payload))
        return
    end
    local snapshot, snapshot_error =
        MatchSetup_GetSnapshot()
    if snapshot == nil then
        match_setup_show_status(
            tostring(snapshot_error))
        return
    end
    WndMatchSetup_State.selected_hero_id =
        snapshot.setup.rosters.own[1]
            or 0
    WndMatchSetup_State.passive_signature =
        ""
    match_setup_show_status(
        "阵容已确认，请为六名武将各镶一张被动")
    match_setup_refresh(snapshot)
end

function WndMatchSetup_OnPassiveCard(sender)
    local item =
        WndMatchSetup_State.passive_card_map[
            sender]
    if item == nil then
        return
    end
    WndMatchSetup_OnAssignPassive(
        WndMatchSetup_State.selected_hero_id,
        item.passive_id)
end

function WndMatchSetup_OnAssignPassive(
        hero_id, passive_id)
    local assigned, assign_payload =
        MatchSetup_AssignPassive(
            hero_id, passive_id)
    if not assigned then
        match_setup_show_status(
            "镶嵌失败："
                .. tostring(
                    assign_payload))
        return false
    end
    WndMatchSetup_State.passive_signature =
        ""
    local snapshot, snapshot_error =
        MatchSetup_GetSnapshot()
    if snapshot == nil then
        match_setup_show_status(
            tostring(snapshot_error))
        return false
    end
    match_setup_show_status(
        "已镶嵌："
            .. match_setup_passive_name(
                passive_id))
    match_setup_refresh(snapshot)
    return true
end

function WndMatchSetup_OnAutoAssign()
    local assigned, assign_payload =
        MatchSetup_AutoAssignPassives()
    if not assigned then
        match_setup_show_status(
            "一键镶嵌失败："
                .. tostring(
                    assign_payload))
        return
    end
    WndMatchSetup_State.passive_signature =
        ""
    local snapshot =
        MatchSetup_GetSnapshot()
    match_setup_show_status(
        "已按推荐补齐所有空位，手动选择保持不变")
    match_setup_refresh(snapshot)
end

function WndMatchSetup_OnEnterBattle()
    local confirmed, confirm_payload =
        MatchSetup_ConfirmPassives()
    if not confirmed then
        match_setup_show_status(
            "无法进入战场："
                .. tostring(
                    confirm_payload))
        return
    end
    local requested, request_error =
        MatchSetup_RequestScene()
    if not requested then
        match_setup_show_status(
            "场景加载失败："
                .. tostring(
                    request_error))
    end
end

print("[match_setup_ui] roster replacement and passive setup loaded")
