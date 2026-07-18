-- 局内 GM 工具（热更 UI）。入口由背包条 GM 小按钮调用 GM_Toggle。
-- 工具：
--   1) 添加武将到背包：竖屏 4 列卡片网格，点击后把武将卡加入 Stash_State.cards。
--   2) 生成怪物：竖屏 4 列卡片网格，点击后生成在最后一排中间格。
local GM_PICKER_COLS = 4
GM_State = GM_State or {
    panel = nil,
    tool_panel = nil,
    picker_panel = nil,
    picker_list = nil,
    picker_title = nil,
    toast = nil,
    mode = "",
    open = false,
    card_map = {},
    heroes = nil,
    monsters = nil,
    toast_ticks = 0,
    timer = nil,
}

local function split_tab(line)
    local out = {}
    line = line or ""
    for part in (line .. "\t"):gmatch("([^\t]*)\t") do out[#out + 1] = part end
    return out
end

local function load_tab_rows(table_name)
    local text = Resource_LoadText and Resource_LoadText("settings/" .. table_name .. ".tab") or nil
    if text == nil or text == "" then return {} end
    local lines = {}
    for line in text:gmatch("[^\r\n]+") do
        if line ~= "" and not line:match("^%s*#") and not line:match("^%s*//") then
            lines[#lines + 1] = line
        end
    end
    if #lines < 5 then return {} end
    local keys = split_tab(lines[1])
    local idx = {}
    for i, k in ipairs(keys) do idx[k] = i end
    local rows = {}
    for i = 5, #lines do
        local cols = split_tab(lines[i])
        local r = {}
        for k, n in pairs(idx) do r[k] = cols[n] or "" end
        rows[#rows + 1] = r
    end
    return rows
end

local function card_sprite_key(npc_id)
    local row = CS.HeroDefense.Config.ConfigBridge.GetTableInfo("npc_card_sprite", "npc_id", tostring(npc_id))
    if row == nil then return "" end
    return Row_GetString(row, "card_sprite_key", "")
end

local function hero_list()
    if GM_State.heroes ~= nil then return GM_State.heroes end
    local rows = load_tab_rows("npc")
    local out = {}
    for _, r in ipairs(rows) do
        local is_engineer = tostring(r.is_engineer or "") == "true"
        if (r.unit_kind == "uHero" or r.type == "utHero") and not is_engineer then
            local id = tonumber(r.id)
            if id ~= nil then
                local ck = card_sprite_key(id)
                out[#out + 1] = {
                    id = id,
                    name = r.name or ("npc_" .. tostring(id)),
                    sprite = (ck ~= "" and ck) or ((r.sprite_key or "") .. "_idle_0"),
                    badge = "加入",
                }
            end
        end
    end
    GM_State.heroes = out
    return out
end

local function monster_display_sprite(r)
    local dark_id = tonumber(r.dark_source_npc_id or "0") or 0
    if dark_id > 0 then
        local nrow = CS.HeroDefense.Config.ConfigBridge.GetTableInfo("npc", "id", tostring(dark_id))
        if nrow ~= nil then
            local k = Row_GetString(nrow, "sprite_key", "")
            if k ~= "" then return k .. "_idle_0" end
        end
    end
    return (r.sprite_key or "") .. "_idle_0"
end

local function monster_list()
    if GM_State.monsters ~= nil then return GM_State.monsters end
    local rows = load_tab_rows("monster")
    local out = {}
    for _, r in ipairs(rows) do
        if (r.id or "") ~= "" then
            out[#out + 1] = {
                id = r.id,
                name = r.name_cn or r.id,
                sprite = monster_display_sprite(r),
                badge = "生成",
            }
        end
    end
    GM_State.monsters = out
    return out
end

function GM_OnLoad(panel)
    GM_State.panel = panel
    GM_State.tool_panel = UI_Find(panel, "tool_panel")
    GM_State.picker_panel = UI_Find(panel, "picker_panel")
    GM_State.picker_list = UI_Find(panel, "picker_list")
    GM_State.picker_title = UI_Find(panel, "picker_title")
    GM_State.toast = UI_Find(panel, "toast")
    UI_SetActive(panel, false)
end

local function ensure_panel()
    if GM_State.panel == nil then GM_State.panel = UI_LoadPanel("ui/gm_tools/wnd_gm_tools.xml") end
    return GM_State.panel
end

local function show_toast(msg)
    if GM_State.toast == nil then return end
    UI_SetText(GM_State.toast, msg or "")
    UI_SetActive(GM_State.toast, true)
    GM_State.toast_ticks = 6
end

function GM_Poll()
    if GM_State.toast_ticks <= 0 then return end
    GM_State.toast_ticks = GM_State.toast_ticks - 1
    if GM_State.toast_ticks <= 0 and GM_State.toast ~= nil then UI_SetActive(GM_State.toast, false) end
end

function GM_HideAll(sender)
    if GM_State.panel ~= nil then UI_SetActive(GM_State.panel, false) end
    GM_State.mode = ""
    GM_State.open = false
end

function GM_Toggle(sender)
    if ensure_panel() == nil then return end
    local active = not GM_State.open
    GM_State.open = active
    UI_SetActive(GM_State.panel, active)
    if not active then return end
    UI_BringToFront(GM_State.panel)
    UI_SetActive(GM_State.tool_panel, true)
    UI_SetActive(GM_State.picker_panel, false)
    GM_State.mode = "tools"
end

local function set_card(btn, item)
    UI_SetActive(btn, item ~= nil)
    if item == nil then return end
    GM_State.card_map[btn] = item
    local pic = UI_Find(btn, "pic")
    if pic ~= nil and item.sprite ~= nil and item.sprite ~= "" then UI_SetImage(pic, item.sprite) end
    local nm = UI_Find(btn, "sname")
    if nm ~= nil then UI_SetText(nm, item.name or tostring(item.id)) end
    local bt = UI_Find(btn, "buytxt")
    if bt ~= nil then UI_SetText(bt, item.badge or "") end
end

local function rebuild_picker(items)
    if GM_State.picker_list == nil then return end
    UI_DestroyChildren(GM_State.picker_list)
    GM_State.card_map = {}
    local row_count = math.ceil(#items / GM_PICKER_COLS)
    for r = 1, row_count do
        local row = UI_CreateFromTemplate(GM_State.picker_list, "gm_card_row", "gm_row_" .. r)
        if row ~= nil then
            for c = 1, GM_PICKER_COLS do
                local btn = UI_Find(row, "slot_" .. c)
                if btn ~= nil then
                    local idx = (r - 1) * GM_PICKER_COLS + c
                    set_card(btn, items[idx])
                end
            end
        end
    end
end

function GM_ShowHeroPicker(sender)
    if ensure_panel() == nil then return end
    GM_State.mode = "hero"
    UI_SetActive(GM_State.panel, true)
    UI_SetActive(GM_State.tool_panel, false)
    UI_SetActive(GM_State.picker_panel, true)
    if GM_State.picker_title ~= nil then UI_SetText(GM_State.picker_title, "添加武将到背包") end
    rebuild_picker(hero_list())
end

function GM_ShowMonsterPicker(sender)
    if ensure_panel() == nil then return end
    GM_State.mode = "monster"
    UI_SetActive(GM_State.panel, true)
    UI_SetActive(GM_State.tool_panel, false)
    UI_SetActive(GM_State.picker_panel, true)
    if GM_State.picker_title ~= nil then UI_SetText(GM_State.picker_title, "生成怪物") end
    rebuild_picker(monster_list())
end

local function gm_config_level(key)
    local row = CS.HeroDefense.Config.ConfigBridge.GetTableInfo("GameConfig", "key", key)
    if row == nil or Row_GetInt == nil then return 0 end
    return Row_GetInt(row, "value", 0)
end

function GM_SwitchBattleMode(sender)
    local challenge_level = gm_config_level("challenge_level_id")
    local core_level = gm_config_level("core_level_id")
    if challenge_level <= 0 or core_level <= 0 or Battle_LoadLevel == nil then
        show_toast("模式关卡配置缺失")
        return
    end
    local current = Battle_State and Battle_State.level_id or 0
    local target = current == core_level and challenge_level or core_level
    GM_HideAll(sender)
    if Battle_SetSpeed ~= nil then Battle_SetSpeed(1) end
    Battle_LoadLevel(target)
end

local function gm_add_hero(npc_id)
    local ok = false
    if Stash_AddCard ~= nil then ok = Stash_AddCard(npc_id, 1, "gm") == true end
    if not ok then
        Stash_State = Stash_State or {}
        Stash_State.cards = Stash_State.cards or {}
        table.insert(Stash_State.cards, { npc_id = tonumber(npc_id) or 0, lv = 1, source = "gm", kind = "unit" })
        if Event_Emit ~= nil then Event_Emit("StashChanged") end
    end
    if Inv_Poll ~= nil then
        if WndInv_State ~= nil then WndInv_State.last_hash = "" end
        Inv_Poll()
    end
end

local function gm_spawn_monster(monster_id)
    if Enemy_Spawn == nil then return false end
    local rows = (GridState_State and GridState_State.rows) or 8
    local cols = (GridState_State and GridState_State.cols) or 10
    local row = math.max(1, rows)
    local col = math.max(1, math.ceil(cols / 2))
    local e = Enemy_Spawn(monster_id, 1, (Battle_State and Battle_State.level_id) or 1001, nil, {
        spawn_mode = "fixed_cell",
        row = row,
        col = col,
    })
    if e == nil or e.handle == nil then return false end
    e._engaged = true
    if Battle_PlayAnim ~= nil then Battle_PlayAnim(e.handle, "walk") end
    return true
end

function GM_OnCardClick(sender)
    local item = GM_State.card_map[sender]
    if item == nil then return end
    if GM_State.mode == "hero" then
        gm_add_hero(item.id)
        show_toast("已加入背包：" .. tostring(item.name))
    elseif GM_State.mode == "monster" then
        local ok = gm_spawn_monster(item.id)
        show_toast((ok and "已生成：" or "生成失败：") .. tostring(item.name))
    end
end

if GM_State.timer ~= nil then Timer_Cancel(GM_State.timer) end
GM_State.timer = Timer_Every(0.3, GM_Poll)
