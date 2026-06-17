-- 阶段2c 动态列表 demo 逻辑（业务层，CDN 热更）。配套 = Game/ui/_dev/wnd_dynlist.xml + 模板 row_item(common.xml)。
-- 演示迁移真实面板的核心生产模式：Lua 按数据运行时填列表（UI_CreateFromTemplate + 逐行 UI_SetText/UI_SetColor），
-- 刷新先 UI_DestroyChildren 清旧。所有控件操控走阶段2 新增 UI_* API。

local DEMO_NAMES = {"关羽","张飞","赵云","马超","黄忠","诸葛亮","周瑜","吕布","典韦","许褚"}
local COLORS = {"#FFC850","#50C8FF","#FF7A7A","#9AE66E","#C89BFF"}

WndDyn_State = WndDyn_State or {}

function WndDyn_Open()
    return UI_LoadPanel("ui/_dev/wnd_dynlist.xml")
end

-- 数据驱动填充：清空 → 按随机数据逐行实例化模板 + 设文本/图标色
function WndDyn_Fill(panel)
    local list = UI_Find(panel, "list")
    if list == nil then print("[WndDyn] 未找到 list"); return end
    UI_DestroyChildren(list)
    local n = 5 + math.random(0, 5)
    for i = 1, n do
        local row = UI_CreateFromTemplate(list, "row_item", "row_" .. i)
        if row ~= nil then
            local lbl = UI_Find(row, "label")
            if lbl ~= nil then
                UI_SetText(lbl, i .. ". " .. DEMO_NAMES[((i - 1) % #DEMO_NAMES) + 1] .. "    战力 " .. tostring(math.random(100, 999)))
            end
            local icon = UI_Find(row, "icon")
            if icon ~= nil then UI_SetColor(icon, COLORS[((i - 1) % #COLORS) + 1]) end
        end
    end
    print("[WndDyn] 动态填充 " .. n .. " 行")
end

function WndDyn_OnLoad(panel)
    print("[WndDyn] OnLoad 面板已构建: " .. tostring(panel))
    WndDyn_State.panel = panel
    WndDyn_Fill(panel)
end

function WndDyn_OnRefresh(sender)
    if WndDyn_State.panel ~= nil then WndDyn_Fill(WndDyn_State.panel) end
end

function WndDyn_OnClose(sender)
    UI_DestroyPanel("wnd_dynlist")
    WndDyn_State.panel = nil
end
