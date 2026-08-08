BattleReport_State = BattleReport_State or {
    panel = nil,
    refs = nil,
    snapshot = nil,
    events = {},
    filter = "all",
    current_round_only = false,
}

local function battle_report_find(parent, name)
    return parent ~= nil
        and UI_Find(parent, name)
        or nil
end

local function battle_report_scale()
    return BattleReport_State.snapshot
        and BattleReport_State.snapshot
            .presentation
        and BattleReport_State.snapshot
            .presentation.rules
        and BattleReport_State.snapshot
            .presentation.rules
                .fixed_point_scale
        or 100
end

local function battle_report_value(value_fp)
    return math.max(
        0,
        math.floor(
            (value_fp or 0)
                / battle_report_scale()
                + 0.5))
end

local function battle_report_side(side_id)
    return side_id == "own"
        and "我方"
        or side_id == "enemy"
            and "敌方" or ""
end

local function battle_report_command_amount(result)
    return (result.soldier_applied_fp or 0)
        + (result.hero_applied_fp or 0)
        + (result.applied_fp or 0)
end

local function battle_report_is_damage(event)
    local kind = tostring(event.kind or "")
    if string.sub(kind, 1, 8)
            ~= "command." then
        return false
    end
    local command = event.payload
        and event.payload.command
        or {}
    return command.kind == "normal_damage"
        or command.kind == "direct_hero_damage"
        or command.kind == "camp_damage"
        or command.kind == "fortification_damage"
        or command.kind == "heal_hero"
        or command.kind == "heal_over_time"
        or command.kind == "damage_over_time"
end

local function battle_report_is_key(event)
    local kind = tostring(event.kind or "")
    return kind == "round_began"
        or kind == "round_ready"
        or kind == "round_locked"
        or kind == "round_resolved"
        or kind == "skill.cast"
        or kind == "retreat.applied"
        or kind == "siege.started"
        or kind == "siege.beat"
        or kind == "match_end"
        or kind == "match_global_timeout"
        or (kind == "animation"
            and event.payload
            and event.payload.source
                == "hero_death")
end

local function battle_report_visible(event)
    if type(event) ~= "table"
            or string.sub(
                tostring(event.kind or ""),
                1, 6) == "setup."
            or string.sub(
                tostring(event.kind or ""),
                1, 4) == "bot."
            or event.kind == "batch_advanced"
            or event.kind
                == "navigation.target"
            or event.kind
                == "navigation.moved"
            or (event.kind == "animation"
                and not (event.payload
                    and event.payload.source
                        == "hero_death")) then
        return false
    end
    if BattleReport_State
            .current_round_only
            and event.round
                ~= BattleReport_State
                    .snapshot.round_index then
        return false
    end
    if BattleReport_State.filter
            == "damage" then
        return battle_report_is_damage(event)
    end
    if BattleReport_State.filter
            == "event" then
        return battle_report_is_key(event)
    end
    return battle_report_is_damage(event)
        or battle_report_is_key(event)
end

local function battle_report_describe(event)
    local kind = tostring(event.kind or "")
    local side = battle_report_side(
        event.side)
    local payload = event.payload or {}
    if string.sub(kind, 1, 8)
            == "command." then
        local command = payload.command or {}
        local result = payload.result or {}
        local amount =
            battle_report_value(
                battle_report_command_amount(
                    result))
        if command.kind == "heal_hero"
                or command.kind
                    == "heal_over_time" then
            return side .. " 槽"
                .. tostring(event.slot)
                .. " 恢复 " .. tostring(amount)
        end
        if command.kind == "grant_squad_shield"
                or command.kind
                    == "grant_hero_shield" then
            return side .. " 槽"
                .. tostring(event.slot)
                .. " 获得护盾 "
                .. tostring(amount)
        end
        return side .. " 槽"
            .. tostring(event.slot)
            .. " 受到 "
            .. tostring(amount)
            .. " 点 "
            .. tostring(command.kind or "伤害")
    end
    if kind == "round_began" then
        return "第 "
            .. tostring(event.round)
            .. " 回合开始"
    end
    if kind == "round_ready" then
        return side .. " 已准备"
    end
    if kind == "round_locked" then
        return "双方阵容锁定，开始交战"
    end
    if kind == "round_resolved" then
        return "本轮裁定："
            .. battle_report_side(
                payload.winner)
            .. " / "
            .. tostring(payload.reason or "")
    end
    if kind == "skill.cast" then
        return side .. " 槽"
            .. tostring(event.slot)
            .. " 释放固定技能 "
            .. tostring(payload.skill_id or 0)
    end
    if kind == "retreat.applied" then
        return side .. " 撤兵，永久战损 "
            .. tostring(payload.total_loss or 0)
    end
    if kind == "siege.started" then
        return side .. " 开始攻营"
    end
    if kind == "siege.beat" then
        return side .. " 完成第 "
            .. tostring(event.slot)
            .. " 拍攻营"
    end
    if kind == "animation"
            and payload.source
                == "hero_death" then
        return side .. " 槽"
            .. tostring(event.slot)
            .. " 武将阵亡"
    end
    if kind == "match_end"
            or kind
                == "match_global_timeout" then
        return "对局结束："
            .. battle_report_side(
                payload.winner)
            .. " / "
            .. tostring(payload.reason or "")
    end
    return side .. " "
        .. tostring(kind)
end

local function battle_report_summary()
    local damage = 0
    local healing = 0
    local deaths = 0
    for index = 1,
            #BattleReport_State.events do
        local event =
            BattleReport_State.events[index]
        local kind = tostring(
            event.kind or "")
        if string.sub(kind, 1, 8)
                == "command." then
            local command =
                event.payload
                and event.payload.command
                or {}
            local result =
                event.payload
                and event.payload.result
                or {}
            local amount =
                battle_report_command_amount(
                    result)
            if command.kind == "heal_hero"
                    or command.kind
                        == "heal_over_time" then
                healing = healing + amount
            elseif battle_report_is_damage(
                    event) then
                damage = damage + amount
            end
        elseif kind == "animation"
                and event.payload
                and event.payload.source
                    == "hero_death" then
            deaths = deaths + 1
        end
    end
    local sides =
        BattleReport_State.snapshot.sides
    return "累计伤害 "
        .. tostring(
            battle_report_value(damage))
        .. "　治疗 "
        .. tostring(
            battle_report_value(healing))
        .. "　阵亡 " .. tostring(deaths)
        .. "\n永久战损：我方 "
        .. tostring(
            sides.own.permanent_troop_loss
                or 0)
        .. " / 敌方 "
        .. tostring(
            sides.enemy.permanent_troop_loss
                or 0)
end

local function battle_report_rebuild()
    local refs = BattleReport_State.refs
    if refs == nil then
        return
    end
    UI_SetText(
        refs.summary_text,
        battle_report_summary())
    UI_SetText(
        battle_report_find(
            refs.filter_round, "label"),
        BattleReport_State
                .current_round_only
            and ("仅 R"
                .. tostring(
                    BattleReport_State
                        .snapshot.round_index))
            or "全部回合")
    UI_SetColor(
        refs.filter_all,
        BattleReport_State.filter == "all"
            and "#8A392FFF"
            or "#706554FF")
    UI_SetColor(
        refs.filter_damage,
        BattleReport_State.filter
                == "damage"
            and "#8A392FFF"
            or "#706554FF")
    UI_SetColor(
        refs.filter_event,
        BattleReport_State.filter
                == "event"
            and "#8A392FFF"
            or "#706554FF")
    UI_DestroyChildren(refs.report_list)
    local shown = 0
    for index = 1,
            #BattleReport_State.events do
        local event =
            BattleReport_State.events[index]
        if battle_report_visible(event) then
            shown = shown + 1
            local row =
                UI_CreateFromTemplate(
                    refs.report_list,
                    "match_report_row",
                    "report_"
                        .. tostring(
                            event.seq or index))
            local seconds = math.floor(
                (event.round_ms or 0)
                    / 1000)
            UI_SetText(
                battle_report_find(
                    row, "time_text"),
                "R" .. tostring(
                    event.round or 0)
                    .. " "
                    .. string.format(
                        "%02d:%02d",
                        math.floor(seconds / 60),
                        seconds % 60))
            UI_SetText(
                battle_report_find(
                    row, "event_text"),
                battle_report_describe(event))
        end
    end
    if shown == 0 then
        local row = UI_CreateFromTemplate(
            refs.report_list,
            "match_report_row",
            "report_empty")
        UI_SetText(
            battle_report_find(
                row, "time_text"),
            "")
        UI_SetText(
            battle_report_find(
                row, "event_text"),
            "当前筛选下暂无事件")
    end
end

function BattleReport_OnLoad(panel)
    BattleReport_State.panel = panel
    BattleReport_State.refs = {
        summary_text =
            battle_report_find(
                panel, "summary_text"),
        filter_all =
            battle_report_find(
                panel, "filter_all"),
        filter_damage =
            battle_report_find(
                panel, "filter_damage"),
        filter_event =
            battle_report_find(
                panel, "filter_event"),
        filter_round =
            battle_report_find(
                panel, "filter_round"),
        report_list =
            battle_report_find(
                panel, "report_list"),
    }
    UI_SetActive(panel, false)
end

local function battle_report_ensure()
    if BattleReport_State.panel == nil then
        BattleReport_State.panel =
            UI_LoadPanel(
                "ui/battle_report/wnd_battle_report.xml")
    end
    return BattleReport_State.panel
end

function BattleReport_Open(snapshot, events)
    if type(snapshot) ~= "table" then
        return false
    end
    if events == nil
            and MatchFlow_GetEvents ~= nil then
        events = MatchFlow_GetEvents()
    end
    if BattleHud_BeginExternalPopup
            ~= nil then
        BattleHud_BeginExternalPopup(
            "battle_report")
    end
    local panel = battle_report_ensure()
    if panel == nil then
        return false
    end
    BattleReport_State.snapshot = snapshot
    BattleReport_State.events =
        type(events) == "table"
            and events or {}
    BattleReport_State.filter = "all"
    BattleReport_State
        .current_round_only = false
    battle_report_rebuild()
    UI_SetActive(panel, true)
    if UI_BringToFront ~= nil then
        UI_BringToFront(panel)
    end
    return true
end

function BattleReport_Close(silent)
    if BattleReport_State.panel ~= nil then
        UI_SetActive(
            BattleReport_State.panel,
            false)
    end
    if silent ~= true
            and BattleHud_State ~= nil
            and BattleHud_State.popup
                == "battle_report" then
        BattleHud_State.popup = ""
    end
end

function BattleReport_OnFilterAll()
    BattleReport_State.filter = "all"
    battle_report_rebuild()
end

function BattleReport_OnFilterDamage()
    BattleReport_State.filter = "damage"
    battle_report_rebuild()
end

function BattleReport_OnFilterEvent()
    BattleReport_State.filter = "event"
    battle_report_rebuild()
end

function BattleReport_OnToggleRound()
    BattleReport_State
        .current_round_only =
        not BattleReport_State
            .current_round_only
    battle_report_rebuild()
end

print("[battle_report] Match event trace report loaded")
