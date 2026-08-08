BattleResult_State = BattleResult_State or {
    panel = nil,
    refs = nil,
    result = nil,
    events = {},
    snapshot = nil,
}

local BATTLE_RESULT_REASON = {
    camp_destroyed = "主营摧毁",
    all_heroes_dead = "六将全亡",
    mutual_hero_elimination = "双方武将全亡",
    mutual_camp_destruction = "双方主营同时摧毁",
    siege_trade = "攻营同归",
    round_limit = "第五回合战损裁定",
    global_timeout = "全局时限裁定",
}

local function battle_result_find(parent, name)
    return parent ~= nil
        and UI_Find(parent, name)
        or nil
end

local function battle_result_scale(snapshot)
    return snapshot
        and snapshot.presentation
        and snapshot.presentation.rules
        and snapshot.presentation.rules
            .fixed_point_scale
        or 100
end

local function battle_result_value(
        snapshot, value_fp)
    return math.max(
        0,
        math.floor(
            (value_fp or 0)
                / battle_result_scale(snapshot)
                + 0.5))
end

local function battle_result_camp(side)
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

local function battle_result_loss_detail(
        snapshot, side)
    local camp = battle_result_camp(side)
    local camp_loss =
        battle_result_value(
            snapshot,
            camp
                and (camp.max_hp_fp
                    - camp.hp_fp)
                or 0)
    local hero_loss_fp = 0
    local dead = 0
    for index = 1, #(side.heroes or {}) do
        local hero = side.heroes[index]
        hero_loss_fp = hero_loss_fp
            + hero.max_hp_fp - hero.hp_fp
        if not hero.alive then
            dead = dead + 1
        end
    end
    local building_loss_fp = 0
    local buildings_destroyed = 0
    local ordered = side.fortifications
        and side.fortifications.ordered
        or {}
    for index = 1, #ordered do
        local building = ordered[index]
        if building.kind ~= "camp" then
            building_loss_fp =
                building_loss_fp
                + building.max_hp_fp
                - building.hp_fp
            if building.hp_fp <= 0 then
                buildings_destroyed =
                    buildings_destroyed + 1
            end
        end
    end
    return "主营损失 "
        .. tostring(camp_loss)
        .. "\n武将生命损失 "
        .. tostring(
            battle_result_value(
                snapshot,
                hero_loss_fp))
        .. "（阵亡 " .. tostring(dead)
        .. "）\n永久士兵战损 "
        .. tostring(
            side.permanent_troop_loss
                or 0)
        .. "\n建筑耐久损失 "
        .. tostring(
            battle_result_value(
                snapshot,
                building_loss_fp))
        .. "（摧毁 "
        .. tostring(buildings_destroyed)
        .. "）"
end

local function battle_result_score(
        result, side_id)
    local score = result
        and result.details
        and result.details.scores
        and result.details.scores[side_id]
        and result.details.scores[
            side_id].total_fp
        or 0
    return math.floor(score / 100 + 0.5)
end

local function battle_result_event_text(event)
    local side = event.side == "own"
        and "我方"
        or event.side == "enemy"
            and "敌方" or ""
    local payload = event.payload or {}
    if event.kind == "round_resolved" then
        return "R" .. tostring(event.round)
            .. " 裁定："
            .. (payload.winner == "own"
                and "我方"
                or payload.winner == "enemy"
                    and "敌方" or "平局")
            .. "（"
            .. tostring(payload.reason or "")
            .. "）"
    end
    if event.kind == "retreat.applied" then
        return "R" .. tostring(event.round)
            .. " " .. side
            .. "撤兵，永久战损 "
            .. tostring(payload.total_loss or 0)
    end
    if event.kind == "siege.beat" then
        return "R" .. tostring(event.round)
            .. " " .. side
            .. "完成第 "
            .. tostring(event.slot)
            .. " 拍攻营"
    end
    if event.kind == "animation"
            and payload.source
                == "hero_death" then
        return "R" .. tostring(event.round)
            .. " " .. side
            .. "槽 " .. tostring(event.slot)
            .. " 武将阵亡"
    end
    if event.kind == "match_end"
            or event.kind
                == "match_global_timeout" then
        return "终局："
            .. tostring(payload.reason or "")
    end
    return nil
end

local function battle_result_key_events(events)
    local key_events = {}
    for index = 1, #(events or {}) do
        local text =
            battle_result_event_text(
                events[index])
        if text ~= nil then
            key_events[#key_events + 1] =
                text
        end
    end
    local result = {}
    local first = math.max(
        1, #key_events - 7)
    for index = first, #key_events do
        result[#result + 1] =
            key_events[index]
    end
    return result
end

function BattleResult_OnLoad(panel)
    BattleResult_State.panel = panel
    local own =
        battle_result_find(
            panel, "own_summary")
    local enemy =
        battle_result_find(
            panel, "enemy_summary")
    BattleResult_State.refs = {
        result_title =
            battle_result_find(
                panel, "result_title"),
        result_reason =
            battle_result_find(
                panel, "result_reason"),
        round_time =
            battle_result_find(
                panel, "round_time"),
        own_score =
            battle_result_find(
                own, "score"),
        own_detail =
            battle_result_find(
                own, "detail"),
        enemy_score =
            battle_result_find(
                enemy, "score"),
        enemy_detail =
            battle_result_find(
                enemy, "detail"),
        key_event_list =
            battle_result_find(
                panel, "key_event_list"),
    }
    UI_SetActive(panel, false)
end

local function battle_result_ensure()
    if BattleResult_State.panel == nil then
        BattleResult_State.panel =
            UI_LoadPanel(
                "ui/battle_result/wnd_battle_result.xml")
    end
    return BattleResult_State.panel
end

function BattleResult_OpenMatch(
        result, events, final_snapshot)
    if type(result) ~= "table"
            or type(final_snapshot)
                ~= "table" then
        return false
    end
    local panel = battle_result_ensure()
    if panel == nil then
        return false
    end
    BattleResult_State.result = result
    BattleResult_State.events =
        type(events) == "table"
            and events or {}
    BattleResult_State.snapshot =
        final_snapshot
    local refs = BattleResult_State.refs
    local title = result.winner == "own"
        and "胜"
        or result.winner == "enemy"
            and "负" or "平"
    UI_SetText(refs.result_title, title)
    UI_SetText(
        refs.result_reason,
        "终局原因："
            .. (BATTLE_RESULT_REASON[
                result.reason]
                or tostring(
                    result.reason or "未知")))
    UI_SetText(
        refs.round_time,
        "历经 "
            .. tostring(
                result.round_index or 0)
            .. " 回合　总时长 "
            .. string.format(
                "%.1f 秒",
                (result.global_elapsed_ms
                    or 0) / 1000))
    UI_SetText(
        refs.own_score,
        "战损分 "
            .. tostring(
                battle_result_score(
                    result, "own")))
    UI_SetText(
        refs.enemy_score,
        "战损分 "
            .. tostring(
                battle_result_score(
                    result, "enemy")))
    UI_SetText(
        refs.own_detail,
        battle_result_loss_detail(
            final_snapshot,
            final_snapshot.sides.own))
    UI_SetText(
        refs.enemy_detail,
        battle_result_loss_detail(
            final_snapshot,
            final_snapshot.sides.enemy))
    UI_DestroyChildren(refs.key_event_list)
    local key_events =
        battle_result_key_events(
            BattleResult_State.events)
    if #key_events == 0 then
        key_events[1] =
            "本局没有可展示的关键事件。"
    end
    for index = 1, #key_events do
        local row = UI_CreateFromTemplate(
            refs.key_event_list,
            "match_result_event_row",
            "result_event_"
                .. tostring(index))
        UI_SetText(
            battle_result_find(
                row, "event_text"),
            key_events[index])
    end
    if BattleHud_Close ~= nil then
        BattleHud_Close()
    end
    UI_SetActive(panel, true)
    if UI_BringToFront ~= nil then
        UI_BringToFront(panel)
    end
    return true
end

function BattleResult_Close()
    if BattleResult_State.panel ~= nil then
        UI_SetActive(
            BattleResult_State.panel,
            false)
    end
end

function BattleResult_OnBack()
    if MatchFlow_ReturnToMenu ~= nil then
        MatchFlow_ReturnToMenu()
    end
end

print("[battle_result] final Match result panel loaded")
