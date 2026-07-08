-- 单位详情面板逻辑（热更 UI · 迁移自 C# UnitDetailController）。布局 ui/unit_detail/wnd_unit_detail.xml。
-- 设计：事件驱动（替代原 C# 0.3s 轮询）——unit_inspect.lua 在检视目标变化时 Emit "InspectTargetChanged"，
--   本模块监听 → 懒加载面板并按目标渲染（target=nil → 隐藏）。关闭按钮 → Battle_ClearInspectTarget（亦触发事件→隐藏）。
--   配置读取由本业务模块直走 ConfigBridge（与 unit_logic 同款），原 C# 的「直读 ConfigManager」职责迁到此处。
WndUnitDetail_State = WndUnitDetail_State or { panel = nil, refs = nil }

-- XML <Scripts> OnLoad 钩子（arg = 面板根 GameObject）：缓存子控件引用 + 初始隐藏。
function WndUnitDetail_OnLoad(panel)
    WndUnitDetail_State.panel = panel
    WndUnitDetail_State.refs = {
        name     = UI_Find(panel, "name"),
        portrait = UI_Find(panel, "portrait"),
        stats    = UI_Find(panel, "stats"),
    }
    UI_SetActive(panel, false)
end

-- 懒加载面板（首次检视时构建；OnLoad 会回填 panel/refs 并隐藏）
local function ensure_panel()
    if WndUnitDetail_State.panel == nil then
        WndUnitDetail_State.panel = UI_LoadPanel("ui/unit_detail/wnd_unit_detail.xml")
    end
    return WndUnitDetail_State.panel
end

local function card_sprite_key(npc_id)
    local row = CS.HeroDefense.Config.ConfigBridge.GetTableInfo("npc_card_sprite", "npc_id", tostring(npc_id))
    if row == nil then return "" end
    return Row_GetString(row, "card_sprite_key", "")
end

-- 渲染目标（kind=unit/building→npc 表；monster→monster 表）
local function render(target)
    local panel = ensure_panel()
    if panel == nil then return end
    local refs = WndUnitDetail_State.refs
    if refs == nil then return end

    local is_monster  = (target.kind == "monster")
    local table_name  = is_monster and "monster" or "npc"
    local name_field  = is_monster and "name_cn" or "name"
    local row = CS.HeroDefense.Config.ConfigBridge.GetTableInfo(table_name, "id", tostring(target.id))
    if row == nil then
        UI_SetActive(panel, false)
        return
    end

    if refs.name ~= nil then
        UI_SetText(refs.name, Row_GetString(row, name_field, table_name .. "_" .. tostring(target.id)))
    end

    if refs.portrait ~= nil then
        local sprite_key = ""
        if not is_monster then
            sprite_key = card_sprite_key(target.id)
        end
        if sprite_key == "" then
            local base_key = Row_GetString(row, "sprite_key", "")
            if base_key ~= "" then sprite_key = base_key .. "_idle_0" end
        end
        if sprite_key ~= "" then
            UI_SetImage(refs.portrait, sprite_key)   -- 缺图 → UI_SetImage 白兜底
            UI_SetActive(refs.portrait, true)
        else
            UI_SetActive(refs.portrait, false)
        end
    end

    if refs.stats ~= nil then
        local lines = {}
        if is_monster then
            lines[#lines+1] = "生命：" .. tostring(Row_GetInt(row, "hp", 0))
            lines[#lines+1] = "攻击：" .. tostring(Row_GetInt(row, "atk", 0))
            lines[#lines+1] = "移速：" .. string.format("%.2f", Row_GetFloat(row, "speed", 0))
            lines[#lines+1] = "射程：" .. string.format("%.2f", Row_GetFloat(row, "atk_range", 0))
            lines[#lines+1] = "攻击间隔：" .. string.format("%.2f", Row_GetFloat(row, "atk_interval", 0))
        else
            local hp   = Row_GetInt(row, "hp", 0)
            local atk  = Row_GetInt(row, "atk", 0)
            local aspd = Row_GetFloat(row, "atk_speed", 0)
            lines[#lines+1] = "生命：" .. tostring(hp)
            lines[#lines+1] = "攻击：" .. tostring(atk)
            lines[#lines+1] = "攻速：" .. string.format("%.2f", aspd)
            lines[#lines+1] = "战力：" .. tostring(math.floor(hp * atk * aspd))
        end
        UI_SetText(refs.stats, table.concat(lines, "\n"))
    end

    UI_SetActive(panel, true)
end

-- 检视目标变化事件回调（target = {kind,id,handle} 或 nil）
function WndUnitDetail_OnTargetChanged(target)
    if target == nil then
        if WndUnitDetail_State.panel ~= nil then UI_SetActive(WndUnitDetail_State.panel, false) end
        return
    end
    render(target)
end

-- 关闭按钮 → 清检视目标（→ 触发 InspectTargetChanged(nil) → 本面板隐藏）
function WndUnitDetail_OnClose(sender)
    if Battle_ClearInspectTarget ~= nil then Battle_ClearInspectTarget() end
end

-- 注册监听（幂等·热重载安全：先 Off 再 On，与 wnd_pause 同款）
Event_Off("InspectTargetChanged", WndUnitDetail_OnTargetChanged)
Event_On("InspectTargetChanged", WndUnitDetail_OnTargetChanged)
