BattleHud_State = BattleHud_State or {
    panel = nil,
    refs = nil,
    snapshot = nil,
    popup = "",
    target_slot = 1,
    roster_sender = {},
    replace_sender = {},
    refill_sender = {},
    bag_detail_sender = {},
    bag_action_sender = {},
    formation_sender = {},
    last_phase = "",
    last_round = 0,
}

local BATTLE_HUD_HERO_COLOR = "#B5423CFF"
local BATTLE_HUD_TROOP_COLOR = "#4F7658FF"
local BATTLE_HUD_FACTION = {
    shu = "蜀",
    wei = "魏",
    wu = "吴",
}

local BATTLE_HUD_PHASE = {
    round_prep = "准备",
    round_combat = "交战",
    round_siege = "攻营",
    round_resolve = "本轮结束",
    match_end = "对局结束",
}

local function battle_hud_find(parent, name)
    if parent == nil then
        return nil
    end
    return UI_Find(parent, name)
end

local function battle_hud_rules(snapshot)
    return snapshot
        and snapshot.presentation
        and snapshot.presentation.rules
        or {}
end

local function battle_hud_scale(snapshot)
    return battle_hud_rules(snapshot)
        .fixed_point_scale or 100
end

local function battle_hud_value(snapshot, value_fp)
    local scale = battle_hud_scale(snapshot)
    return math.max(
        0,
        math.floor(
            (value_fp or 0) / scale + 0.5))
end

local function battle_hud_list_find(list, field, value)
    for index = 1, #(list or {}) do
        local item = list[index]
        if item[field] == value then
            return item
        end
    end
    return nil
end

local function battle_hud_side(snapshot, side_id)
    return snapshot
        and snapshot.sides
        and snapshot.sides[side_id]
        or nil
end

local function battle_hud_hero(side, hero_id)
    for index = 1,
            #(side and side.heroes or {}) do
        local hero = side.heroes[index]
        if hero.hero_id == hero_id then
            return hero
        end
    end
    return nil
end

local function battle_hud_troop(snapshot, troop_type)
    return battle_hud_list_find(
        snapshot
            and snapshot.presentation
            and snapshot.presentation.troops,
        "troop_type",
        troop_type)
end

local function battle_hud_passive(snapshot, passive_id)
    return battle_hud_list_find(
        snapshot
            and snapshot.presentation
            and snapshot.presentation.passives,
        "id",
        passive_id)
end

local function battle_hud_skill(snapshot, skill_id)
    return battle_hud_list_find(
        snapshot
            and snapshot.presentation
            and snapshot.presentation.innate_skills,
        "id",
        skill_id)
end

local function battle_hud_set_portrait(node, hero_id)
    if node == nil then
        return
    end
    local info = HeroRoster_Get ~= nil
        and HeroRoster_Get(hero_id)
        or nil
    local sprite = info ~= nil
        and (info.avatar_sprite
            or info.sprite)
        or nil
    if info ~= nil
            and sprite ~= nil
            and sprite ~= "" then
        UI_SetImage(node, sprite)
        UI_SetColor(node, "#FFFFFFFF")
    else
        UI_SetColor(node, "#C7B995FF")
    end
end

local function battle_hud_show_status(message)
    local refs = BattleHud_State.refs
    if refs ~= nil and refs.status_text ~= nil then
        UI_SetText(
            refs.status_text,
            tostring(message or ""))
    end
end

local function battle_hud_error_text(error_code)
    local labels = {
        phase_not_round_prep = "当前阶段不能调整",
        phase_not_round_combat = "当前阶段不能收兵",
        slot_empty = "该上阵位为空",
        hero_already_active = "武将已经上阵",
        hero_dead = "阵亡武将不能上阵",
        troop_reserve_insufficient = "预备兵不足",
        deployment_incomplete_own = "请补齐所有可上阵槽位",
        retreat_hold_incomplete = "按住 0.6 秒才能收兵",
        retreat_cancelled = "已取消收兵",
    }
    return labels[tostring(error_code)]
        or tostring(error_code or "")
end

local function battle_hud_camp(side)
    local ordered = side
        and side.fortifications
        and side.fortifications.ordered
        or {}
    for index = 1, #ordered do
        if ordered[index].kind == "camp" then
            return ordered[index]
        end
    end
    return nil
end

local function battle_hud_side_totals(side)
    if side == nil then
        return 0, 0
    end
    local troops = side.remaining_troops
    if troops == nil then
        troops = side.reserve_troops or 0
        for index = 1, #(side.slots or {}) do
            troops = troops
                + (side.slots[index]
                    .troop_count or 0)
        end
    end
    local alive = side.alive_hero_count
    if alive == nil then
        alive = 0
        for index = 1, #(side.heroes or {}) do
            if side.heroes[index].alive then
                alive = alive + 1
            end
        end
    end
    return troops, alive
end

local function battle_hud_render_side_info(
        container, side, snapshot, side_id)
    if container == nil or side == nil then
        return
    end
    local camp = battle_hud_camp(side)
    local troops, heroes =
        battle_hud_side_totals(side)
    local portrait_hero_id = 0
    for index = 1, #(side.heroes or {}) do
        local hero = side.heroes[index]
        if hero ~= nil and hero.alive then
            portrait_hero_id = hero.hero_id or 0
            break
        end
    end
    if portrait_hero_id == 0
            and side.heroes ~= nil
            and side.heroes[1] ~= nil then
        portrait_hero_id =
            side.heroes[1].hero_id or 0
    end
    battle_hud_set_portrait(
        battle_hud_find(container, "avatar"),
        portrait_hero_id)
    UI_SetText(
        battle_hud_find(container, "name"),
        side_id == "own" and "我方" or "敌军")
    UI_SetText(
        battle_hud_find(container, "camp_hp"),
        "主营 "
            .. tostring(
                battle_hud_value(
                    snapshot,
                    camp and camp.hp_fp or 0))
            .. "/"
            .. tostring(
                battle_hud_value(
                    snapshot,
                    camp and camp.max_hp_fp or 0)))
    UI_SetText(
        battle_hud_find(container, "troops"),
        "剩余总兵力 " .. tostring(troops))
    UI_SetText(
        battle_hud_find(container, "heroes"),
        "剩余武将 " .. tostring(heroes))
end

local function battle_hud_enemy_withdrawn(snapshot)
    return snapshot ~= nil
        and snapshot.phase == "round_siege"
        and snapshot.siege ~= nil
        and snapshot.siege.defender_side == "enemy"
end

local function battle_hud_slot_refs(slot_node)
    return {
        portrait_button =
            battle_hud_find(
                slot_node, "portrait_button"),
        portrait =
            battle_hud_find(
                slot_node, "portrait"),
        plus =
            battle_hud_find(slot_node, "plus"),
        hero_name =
            battle_hud_find(
                slot_node, "hero_name"),
        troop_name =
            battle_hud_find(
                slot_node, "troop_name"),
        passive_name =
            battle_hud_find(
                slot_node, "passive_name"),
        status_icons =
            battle_hud_find(
                slot_node, "status_icons"),
        hero_fill =
            battle_hud_find(
                slot_node, "hero_fill"),
        troop_fill =
            battle_hud_find(
                slot_node, "troop_fill"),
        hero_value =
            battle_hud_find(
                slot_node, "hero_value"),
        troop_value =
            battle_hud_find(
                slot_node, "troop_value"),
        replace_button =
            battle_hud_find(
                slot_node, "replace_button"),
        state_cover =
            battle_hud_find(
                slot_node, "state_cover"),
        state_text =
            battle_hud_find(
                slot_node, "state_text"),
    }
end

local function battle_hud_render_slot(
        node, side_id, slot_index, snapshot)
    if node == nil then
        return
    end
    local refs = battle_hud_slot_refs(node)
    local side = battle_hud_side(
        snapshot, side_id)
    local hidden = side_id == "enemy"
        and side ~= nil
        and side.hidden == true
    local withdrawn = side_id == "enemy"
        and battle_hud_enemy_withdrawn(snapshot)
    if hidden or withdrawn then
        UI_SetActive(refs.state_cover, true)
        UI_SetText(
            refs.state_text,
            withdrawn
                and "已撤兵"
                or "阵容隐藏")
        UI_SetActive(refs.replace_button, false)
        BattleHud_State.roster_sender[
            refs.portrait_button] = nil
        return
    end
    UI_SetActive(refs.state_cover, false)

    local slot = side
        and side.slots
        and side.slots[slot_index]
        or nil
    local hero = slot ~= nil
        and slot.hero_id ~= 0
        and battle_hud_hero(
            side, slot.hero_id)
        or nil
    local occupied = hero ~= nil
    UI_SetActive(refs.plus, not occupied)
    UI_SetText(
        refs.hero_name,
        occupied and hero.name or "空位")
    UI_SetText(
        refs.troop_name,
        occupied
            and ((battle_hud_troop(
                snapshot,
                slot.troop_type) or {})
                .name or "未知兵种")
            or "点击上阵")
    local passive = occupied
        and battle_hud_passive(
            snapshot, hero.passive_id)
        or nil
    UI_SetText(
        refs.passive_name,
        occupied
            and ("被动 "
                .. (passive
                    and passive.name
                    or "未配置"))
            or "")
    local status = ""
    if occupied then
        if not hero.alive then
            status = "阵亡"
        elseif (slot.troop_count or 0) <= 0 then
            status = "孤军"
        elseif #(slot.effects or {}) > 0 then
            status = "状态 "
                .. tostring(#slot.effects)
        end
    end
    UI_SetText(refs.status_icons, status)

    local hero_pct = occupied
        and hero.max_hp_fp > 0
        and hero.hp_fp / hero.max_hp_fp
        or 0
    local troop_cap =
        battle_hud_rules(snapshot)
            .slot_troop_cap or 100
    local troop_pct = occupied
        and troop_cap > 0
        and slot.troop_count / troop_cap
        or 0
    UI_SetFill(refs.hero_fill, hero_pct)
    UI_SetFill(refs.troop_fill, troop_pct)
    UI_SetColor(
        refs.hero_value,
        BATTLE_HUD_HERO_COLOR)
    UI_SetColor(
        refs.troop_value,
        BATTLE_HUD_TROOP_COLOR)
    UI_SetText(
        refs.hero_value,
        "武将 "
            .. tostring(
                occupied
                    and battle_hud_value(
                        snapshot, hero.hp_fp)
                    or 0)
            .. "/"
            .. tostring(
                occupied
                    and battle_hud_value(
                        snapshot,
                        hero.max_hp_fp)
                    or 0))
    UI_SetText(
        refs.troop_value,
        "兵力 "
            .. tostring(
                occupied
                    and slot.troop_count
                    or 0)
            .. "/"
            .. tostring(troop_cap))
    if occupied then
        battle_hud_set_portrait(
            refs.portrait,
            hero.hero_id)
    else
        UI_SetColor(
            refs.portrait,
            "#C7B995FF")
    end

    local can_adjust =
        snapshot.phase == "round_prep"
        and side_id == "own"
    UI_SetActive(
        refs.replace_button,
        occupied and can_adjust)
    BattleHud_State.roster_sender[
        refs.portrait_button] = {
            side = side_id,
            slot = slot_index,
            hero_id =
                occupied and hero.hero_id or 0,
        }
    BattleHud_State.replace_sender[
        refs.replace_button] = {
            slot = slot_index,
            hero_id =
                occupied and hero.hero_id or 0,
        }
end

local function battle_hud_phase_elapsed(snapshot)
    return math.max(
        0,
        (snapshot.global_elapsed_ms or 0)
            - (snapshot.phase_started_global_ms
                or 0))
end

local function battle_hud_phase_text(snapshot)
    local rules = battle_hud_rules(snapshot)
    local phase = snapshot.phase or ""
    local phase_name =
        BATTLE_HUD_PHASE[phase] or phase
    local detail = ""
    if phase == "round_prep" then
        detail = string.format(
            " %.1fs",
            math.max(
                0,
                (rules.round_prep_ms or 0)
                    - battle_hud_phase_elapsed(
                        snapshot))
                / 1000)
    elseif phase == "round_combat" then
        detail = string.format(
            " %.1fs",
            math.max(
                0,
                (rules.round_watchdog_ms or 0)
                    - battle_hud_phase_elapsed(
                        snapshot))
                / 1000)
    elseif phase == "round_siege"
            and snapshot.siege ~= nil then
        detail = " 第 "
            .. tostring(
                snapshot.siege.next_beat or 1)
            .. "/"
            .. tostring(
                rules.siege_beat_count or 3)
            .. " 拍"
    end
    return "R"
        .. tostring(snapshot.round_index or 0)
        .. " · " .. phase_name .. detail
end

local function battle_hud_round_banner(snapshot)
    local refs = BattleHud_State.refs
    if refs == nil then
        return
    end
    local visible =
        snapshot.phase == "round_resolve"
        and snapshot.last_round_result ~= nil
    UI_SetActive(refs.round_banner, visible)
    if not visible then
        return
    end
    local result = snapshot.last_round_result
    local label = result.winner == "own"
        and "本轮胜"
        or result.winner == "enemy"
            and "本轮败"
            or "本轮同归"
    UI_SetText(
        battle_hud_find(
            refs.round_banner, "title"),
        label)
    UI_SetText(
        battle_hud_find(
            refs.round_banner, "summary"),
        "裁定："
            .. tostring(result.reason or ""))
end

local function battle_hud_render_controls(snapshot)
    local refs = BattleHud_State.refs
    local prep =
        snapshot.phase == "round_prep"
    local combat =
        snapshot.phase == "round_combat"
    UI_SetActive(refs.btn_ready, prep)
    UI_SetActive(refs.btn_retreat, combat)
    UI_SetActive(refs.btn_refill, prep)
    UI_SetActive(refs.btn_formation, prep)
    local formation =
        battle_hud_list_find(
            snapshot.presentation
                and snapshot.presentation.formations,
            "id",
            snapshot.sides.own
                .formation_id)
    UI_SetText(
        battle_hud_find(
            refs.btn_formation, "label"),
        formation and formation.name or "阵型")
    local progress =
        MatchInput_GetRetreatProgress ~= nil
        and MatchInput_GetRetreatProgress()
        or 0
    UI_SetFill(
        refs.retreat_progress,
        progress)
    if not prep
            and BattleHud_State.popup
                ~= "battle_report"
            and BattleHud_State.popup
                ~= "hero_detail"
            and BattleHud_State.popup
                ~= "building_detail" then
        BattleHud_ClosePopup()
    end
end

local function battle_hud_apply_snapshot(snapshot)
    if type(snapshot) ~= "table"
            or type(snapshot.sides) ~= "table" then
        return false
    end
    BattleHud_State.snapshot = snapshot
    local refs = BattleHud_State.refs
    if refs == nil then
        return false
    end
    UI_SetText(
        refs.round_status,
        battle_hud_phase_text(snapshot))
    battle_hud_render_side_info(
        refs.enemy_match_info,
        snapshot.sides.enemy,
        snapshot,
        "enemy")
    battle_hud_render_side_info(
        refs.own_match_info,
        snapshot.sides.own,
        snapshot,
        "own")
    for slot_index = 1, 3 do
        battle_hud_render_slot(
            refs.enemy_slots[slot_index],
            "enemy",
            slot_index,
            snapshot)
        battle_hud_render_slot(
            refs.own_slots[slot_index],
            "own",
            slot_index,
            snapshot)
    end
    battle_hud_render_controls(snapshot)
    battle_hud_round_banner(snapshot)
    BattleHud_State.last_phase =
        snapshot.phase or ""
    BattleHud_State.last_round =
        snapshot.round_index or 0
    return true
end

function BattleHud_OnLoad(panel)
    BattleHud_State.panel = panel
    local left =
        battle_hud_find(
            panel, "left_roster_bar")
    local enemy_roster =
        battle_hud_find(
            left, "enemy_roster")
    local action_band =
        battle_hud_find(
            left, "action_band")
    local own_roster =
        battle_hud_find(
            left, "own_roster")
    local popup_host =
        battle_hud_find(
            panel, "popup_host")
    local refs = {
        round_status =
            battle_hud_find(
                panel, "round_status"),
        enemy_match_info =
            battle_hud_find(
                panel, "enemy_match_info"),
        own_match_info =
            battle_hud_find(
                panel, "own_match_info"),
        enemy_slots = {},
        own_slots = {},
        btn_report =
            battle_hud_find(
                action_band, "btn_report"),
        btn_ready =
            battle_hud_find(
                action_band, "btn_ready"),
        btn_retreat =
            battle_hud_find(
                action_band, "btn_retreat"),
        retreat_progress =
            battle_hud_find(
                action_band,
                "retreat_progress"),
        btn_refill =
            battle_hud_find(
                own_roster, "btn_refill"),
        btn_formation =
            battle_hud_find(
                own_roster, "btn_formation"),
        hero_bag_popup =
            battle_hud_find(
                popup_host, "hero_bag_popup"),
        hero_bag_list = nil,
        refill_popup =
            battle_hud_find(
                popup_host, "refill_popup"),
        refill_list = nil,
        formation_popup =
            battle_hud_find(
                popup_host, "formation_popup"),
        formation_list = nil,
        round_banner =
            battle_hud_find(
                panel, "round_banner"),
        status_text =
            battle_hud_find(
                panel, "status_text"),
    }
    refs.hero_bag_list =
        battle_hud_find(
            refs.hero_bag_popup,
            "hero_bag_list")
    refs.refill_list =
        battle_hud_find(
            refs.refill_popup,
            "refill_list")
    refs.formation_list =
        battle_hud_find(
            refs.formation_popup,
            "formation_list")
    for slot_index = 1, 3 do
        refs.enemy_slots[slot_index] =
            battle_hud_find(
                enemy_roster,
                "enemy_slot_"
                    .. tostring(slot_index))
        refs.own_slots[slot_index] =
            battle_hud_find(
                own_roster,
                "own_slot_"
                    .. tostring(slot_index))
    end
    BattleHud_State.refs = refs
    if UI_AttachPressBridge ~= nil
            and refs.btn_retreat ~= nil then
        UI_AttachPressBridge(
            refs.btn_retreat,
            "BattleHud_OnRetreatDown",
            "BattleHud_OnRetreatUp",
            "BattleHud_OnRetreatCancel")
    end
    UI_SetActive(panel, false)
end

local function battle_hud_ensure_panel()
    if BattleHud_State.panel == nil then
        BattleHud_State.panel =
            UI_LoadPanel(
                "ui/battle_hud/wnd_battle_hud.xml")
    end
    return BattleHud_State.panel
end

function BattleHud_Open()
    local panel = battle_hud_ensure_panel()
    if panel == nil then
        return false
    end
    UI_SetActive(panel, true)
    if UI_BringToFront ~= nil then
        UI_BringToFront(panel)
    end
    local snapshot =
        MatchFlow_GetSnapshot ~= nil
        and MatchFlow_GetSnapshot()
        or nil
    if type(snapshot) == "table" then
        battle_hud_apply_snapshot(snapshot)
    end
    return true
end

function BattleHud_Close()
    BattleHud_ClosePopup()
    if BattleHud_State.panel ~= nil then
        UI_SetActive(
            BattleHud_State.panel,
            false)
    end
end

function BattleHud_OnMatchFrame(snapshot)
    BattleHud_State.snapshot = snapshot
    if BattleHud_State.panel == nil
            or BattleHud_State.panel.activeSelf
                ~= true then
        return true
    end
    return battle_hud_apply_snapshot(snapshot)
end

function BattleHud_ClosePopup()
    local refs = BattleHud_State.refs
    if refs ~= nil then
        UI_SetActive(refs.hero_bag_popup, false)
        UI_SetActive(refs.refill_popup, false)
        UI_SetActive(refs.formation_popup, false)
    end
    if HeroDetail_Close ~= nil then
        HeroDetail_Close(true)
    end
    if BuildingDetail_Close ~= nil then
        BuildingDetail_Close(true)
    end
    if BattleReport_Close ~= nil then
        BattleReport_Close(true)
    end
    BattleHud_State.popup = ""
end

function BattleHud_BeginExternalPopup(name)
    BattleHud_ClosePopup()
    BattleHud_State.popup =
        tostring(name or "")
end

local function battle_hud_show_internal(name)
    BattleHud_ClosePopup()
    local refs = BattleHud_State.refs
    if refs == nil then
        return false
    end
    local node = refs[name .. "_popup"]
    if node == nil then
        return false
    end
    BattleHud_State.popup = name
    UI_SetActive(node, true)
    return true
end

function BattleHud_OnClosePopup()
    BattleHud_ClosePopup()
end

local function battle_hud_refresh_after_command(
        ok, result, snapshot)
    if not ok then
        battle_hud_show_status(
            battle_hud_error_text(result))
        return false
    end
    battle_hud_show_status("")
    if type(snapshot) == "table" then
        battle_hud_apply_snapshot(snapshot)
    end
    return true
end

function BattleHud_OnOwnSlot(
        slot_index, hero_id)
    local snapshot = BattleHud_State.snapshot
    if snapshot == nil
            or snapshot.phase
                ~= "round_prep" then
        return false
    end
    if hero_id ~= nil and hero_id ~= 0 then
        if HeroDetail_Open ~= nil then
            HeroDetail_Open(
                snapshot,
                "own",
                hero_id,
                slot_index)
        end
        return true
    end
    return BattleHud_OpenHeroBag(
        slot_index)
end

function BattleHud_OnEnemySlot(
        slot_index, hero_id)
    local snapshot = BattleHud_State.snapshot
    if snapshot == nil
            or snapshot.phase
                == "round_prep"
            or hero_id == nil
            or hero_id == 0 then
        return false
    end
    if HeroDetail_Open ~= nil then
        HeroDetail_Open(
            snapshot,
            "enemy",
            hero_id,
            slot_index)
    end
    return true
end

function BattleHud_OnRosterPortrait(sender)
    local item =
        BattleHud_State.roster_sender[
            sender]
    if item == nil then
        return
    end
    if item.side == "own" then
        BattleHud_OnOwnSlot(
            item.slot, item.hero_id)
    else
        BattleHud_OnEnemySlot(
            item.slot, item.hero_id)
    end
end

function BattleHud_OnReplace(sender)
    local item =
        BattleHud_State.replace_sender[
            sender]
    if item ~= nil then
        BattleHud_OpenHeroBag(item.slot)
    end
end

local function battle_hud_build_hero_bag()
    local refs = BattleHud_State.refs
    local snapshot = BattleHud_State.snapshot
    if refs == nil or snapshot == nil then
        return false
    end
    UI_DestroyChildren(refs.hero_bag_list)
    BattleHud_State.bag_detail_sender = {}
    BattleHud_State.bag_action_sender = {}
    local side = snapshot.sides.own
    local target_slot =
        side.slots[
            BattleHud_State.target_slot]
    for index = 1, #(side.heroes or {}) do
        local hero = side.heroes[index]
        local row = UI_CreateFromTemplate(
            refs.hero_bag_list,
            "match_hero_bag_row",
            "bag_hero_"
                .. tostring(hero.hero_id))
        local detail =
            battle_hud_find(
                row, "detail_button")
        local action =
            battle_hud_find(
                row, "action_button")
        BattleHud_State.bag_detail_sender[
            detail] = hero.hero_id
        BattleHud_State.bag_action_sender[
            action] = hero.hero_id
        battle_hud_set_portrait(
            battle_hud_find(
                row, "portrait"),
            hero.hero_id)
        local troop =
            battle_hud_troop(
                snapshot,
                hero.troop_type)
        local passive =
            battle_hud_passive(
                snapshot,
                hero.passive_id)
        local skill =
            battle_hud_skill(
                snapshot,
                hero.innate_skill_id)
        UI_SetText(
            battle_hud_find(
                row, "hero_name"),
            (BATTLE_HUD_FACTION[
                hero.faction] or hero.faction)
                .. "·" .. hero.name)
        UI_SetText(
            battle_hud_find(
                row, "hero_meta"),
            (troop and troop.name
                or "未知兵种")
                .. "｜" .. tostring(
                    hero.role or "")
                .. "｜生命 "
                .. tostring(
                    battle_hud_value(
                        snapshot,
                        hero.hp_fp))
                .. "/"
                .. tostring(
                    battle_hud_value(
                        snapshot,
                        hero.max_hp_fp))
                .. "｜普通输出 "
                .. tostring(
                    battle_hud_value(
                        snapshot,
                        hero.hero_dps_fp)))
        UI_SetText(
            battle_hud_find(
                row, "hero_skills"),
            "自带："
                .. (skill and skill.name
                    or "未配置")
                .. "\n被动："
                .. (passive and passive.name
                    or "未配置"))
        local state = not hero.alive
            and "阵亡"
            or hero.active_slot ~= 0
                and ("上阵槽 "
                    .. tostring(
                        hero.active_slot))
                or "候选"
        UI_SetText(
            battle_hud_find(
                row, "hero_state"),
            state)
        local available =
            hero.alive
            and hero.active_slot == 0
        UI_SetActive(action, available)
        UI_SetText(
            battle_hud_find(
                action, "label"),
            target_slot.hero_id == 0
                and "上阵" or "替换")
    end
    return true
end

function BattleHud_OpenHeroBag(slot_index)
    local snapshot = BattleHud_State.snapshot
    if snapshot == nil
            or snapshot.phase
                ~= "round_prep" then
        return false
    end
    BattleHud_State.target_slot =
        slot_index or 1
    if not battle_hud_show_internal(
            "hero_bag") then
        return false
    end
    return battle_hud_build_hero_bag()
end

function BattleHud_OnBagHeroDetail(sender)
    local hero_id =
        BattleHud_State
            .bag_detail_sender[sender]
    if hero_id ~= nil
            and HeroDetail_Open ~= nil then
        HeroDetail_Open(
            BattleHud_State.snapshot,
            "own",
            hero_id,
            0)
    end
end

function BattleHud_OnBagHeroAction(sender)
    local hero_id =
        BattleHud_State
            .bag_action_sender[sender]
    if hero_id == nil then
        return
    end
    local ok, result, snapshot =
        MatchFlow_AssignOrReplaceHero(
            BattleHud_State.target_slot,
            hero_id)
    if battle_hud_refresh_after_command(
            ok, result, snapshot) then
        BattleHud_ClosePopup()
    end
end

local function battle_hud_build_refill()
    local refs = BattleHud_State.refs
    local snapshot = BattleHud_State.snapshot
    if refs == nil or snapshot == nil then
        return false
    end
    local side = snapshot.sides.own
    local cap =
        battle_hud_rules(snapshot)
            .slot_troop_cap or 100
    UI_SetText(
        battle_hud_find(
            refs.refill_popup,
            "reserve_text"),
        "预备兵 "
            .. tostring(
                side.reserve_troops or 0))
    UI_DestroyChildren(refs.refill_list)
    BattleHud_State.refill_sender = {}
    for slot_index = 1, #side.slots do
        local slot = side.slots[slot_index]
        if slot.hero_id ~= 0 then
            local hero =
                battle_hud_hero(
                    side, slot.hero_id)
            local troop =
                battle_hud_troop(
                    snapshot,
                    slot.troop_type)
            local row =
                UI_CreateFromTemplate(
                    refs.refill_list,
                    "match_refill_row",
                    "refill_"
                        .. tostring(
                            slot_index))
            UI_SetText(
                battle_hud_find(
                    row, "hero_troop"),
                (hero and hero.name or "武将")
                    .. " / "
                    .. (troop
                        and troop.name
                        or "兵种"))
            UI_SetText(
                battle_hud_find(
                    row, "troop_count"),
                tostring(slot.troop_count)
                    .. "/" .. tostring(cap))
            for _, pair in ipairs({
                    { "minus_button", "minus" },
                    { "plus_button", "plus" },
                    { "max_button", "max" },
                }) do
                local button =
                    battle_hud_find(
                        row, pair[1])
                BattleHud_State
                    .refill_sender[button] = {
                        slot = slot_index,
                        action = pair[2],
                    }
            end
        end
    end
    return true
end

function BattleHud_OnRefill()
    local snapshot = BattleHud_State.snapshot
    if snapshot == nil
            or snapshot.phase
                ~= "round_prep" then
        return
    end
    if battle_hud_show_internal("refill") then
        battle_hud_build_refill()
    end
end

local function battle_hud_refill_action(
        sender, expected)
    local item =
        BattleHud_State
            .refill_sender[sender]
    if item == nil
            or item.action ~= expected then
        return
    end
    local ok, result, snapshot =
        MatchFlow_AdjustTroops(
            item.slot, item.action)
    if battle_hud_refresh_after_command(
            ok, result, snapshot) then
        battle_hud_build_refill()
    end
end

function BattleHud_OnRefillMinus(sender)
    battle_hud_refill_action(sender, "minus")
end

function BattleHud_OnRefillPlus(sender)
    battle_hud_refill_action(sender, "plus")
end

function BattleHud_OnRefillMax(sender)
    battle_hud_refill_action(sender, "max")
end

function BattleHud_OnRefillAll()
    local ok, result, snapshot =
        MatchFlow_AdjustTroops(
            0, "all_max")
    if battle_hud_refresh_after_command(
            ok, result, snapshot) then
        battle_hud_build_refill()
    end
end

local function battle_hud_formation_grid(
        formation)
    local occupied = {}
    for index = 1,
            #(formation.own_slots or {}) do
        local point =
            formation.own_slots[index]
        local row =
            point.row == 11 and 1 or 2
        occupied[
            tostring(row)
                .. ":" .. tostring(
                    point.col)] = true
    end
    local lines = {}
    for row = 1, 2 do
        local cells = {}
        for col = 2, 4 do
            cells[#cells + 1] =
                occupied[
                    tostring(row)
                        .. ":" .. tostring(
                            col)]
                    and "●" or "·"
        end
        lines[#lines + 1] =
            table.concat(cells, " ")
    end
    return table.concat(lines, "\n")
end

local function battle_hud_build_formations()
    local refs = BattleHud_State.refs
    local snapshot = BattleHud_State.snapshot
    if refs == nil or snapshot == nil then
        return false
    end
    UI_DestroyChildren(refs.formation_list)
    BattleHud_State.formation_sender = {}
    local current =
        snapshot.sides.own.formation_id
    local formations =
        snapshot.presentation
            and snapshot.presentation.formations
            or {}
    for index = 1, #formations do
        local formation = formations[index]
        local card = UI_CreateFromTemplate(
            refs.formation_list,
            "match_formation_card",
            "formation_"
                .. tostring(formation.id))
        BattleHud_State.formation_sender[
            card] = formation.id
        UI_SetText(
            battle_hud_find(
                card, "formation_grid"),
            battle_hud_formation_grid(
                formation))
        UI_SetText(
            battle_hud_find(
                card, "formation_name"),
            formation.name)
        UI_SetText(
            battle_hud_find(
                card, "formation_hint"),
            tostring(formation.ai_hint or ""))
        UI_SetText(
            battle_hud_find(
                card, "recommend_badge"),
            formation.id == current
                and "当前"
                or formation.id == 1
                    and "推荐" or "")
        UI_SetColor(
            card,
            formation.id == current
                and "#D8C36CFF"
                or "#F2E6CCF2")
    end
    return true
end

function BattleHud_OnFormation()
    local snapshot = BattleHud_State.snapshot
    if snapshot == nil
            or snapshot.phase
                ~= "round_prep" then
        return
    end
    if battle_hud_show_internal(
            "formation") then
        battle_hud_build_formations()
    end
end

function BattleHud_OnFormationCard(sender)
    local formation_id =
        BattleHud_State
            .formation_sender[sender]
    if formation_id == nil then
        return
    end
    local ok, result, snapshot =
        MatchFlow_SetFormation(
            formation_id)
    if battle_hud_refresh_after_command(
            ok, result, snapshot) then
        battle_hud_build_formations()
    end
end

function BattleHud_OnReport()
    local snapshot =
        MatchFlow_GetSnapshot ~= nil
        and MatchFlow_GetSnapshot()
        or BattleHud_State.snapshot
    local events =
        MatchFlow_GetEvents ~= nil
        and MatchFlow_GetEvents()
        or {}
    if type(snapshot) == "table"
            and BattleReport_Open ~= nil then
        BattleReport_Open(snapshot, events)
    end
end

function BattleHud_OnReady()
    BattleHud_ClosePopup()
    local ok, result, snapshot =
        MatchFlow_RequestReady()
    battle_hud_refresh_after_command(
        ok, result, snapshot)
end

function BattleHud_OnRetreatDown(sender)
    if MatchInput_RetreatDown ~= nil then
        return MatchInput_RetreatDown(sender)
    end
    return false
end

function BattleHud_OnRetreatUp(sender)
    if MatchInput_RetreatUp ~= nil then
        return MatchInput_RetreatUp(sender)
    end
    return false
end

function BattleHud_OnRetreatCancel(sender)
    if MatchInput_RetreatCancel ~= nil then
        return MatchInput_RetreatCancel(sender)
    end
    return false
end

function BattleHud_OnRetreatFeedback(feedback)
    if feedback == nil then
        return
    end
    if feedback.submitted then
        battle_hud_show_status(
            "收兵请求已提交")
    elseif feedback.error ~= ""
            and feedback.error
                ~= "retreat_cancelled" then
        battle_hud_show_status(
            battle_hud_error_text(
                feedback.error))
    else
        battle_hud_show_status("")
    end
end

print("[battle_hud] snapshot-only PVE HUD loaded")
