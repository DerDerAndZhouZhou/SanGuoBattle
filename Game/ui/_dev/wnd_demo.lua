-- 热更 UI 系统 阶段0 demo 面板逻辑（业务层，CDN 热更）。
-- 配套布局 = Game/ui/_dev/wnd_demo.xml；C# UIXmlBuilder 构建后触发 OnLoad 钩子调到这里。
-- 桥接全局（LuaHost.Boot 注册）：UI_LoadPanel / UI_ReloadPanel / UI_DestroyPanel / UI_Find / UI_SetText / UI_SetActive。
-- xLua delegate userdata 坑（AGENTS.md §6）：判可用性用 `~= nil`，不要 `if fn then`。

-- 打开入口：构建面板。返回面板 GameObject。
function WndDemo_Open()
    return UI_LoadPanel("ui/_dev/wnd_demo.xml")
end

-- 面板构建完成回调（panel = 面板根 GameObject）。
-- 演示「Lua 拿到运行时构建的控件树并改它」：找到 hint 文本，注入一段由 Lua 写入的文字。
function WndDemo_OnLoad(panel)
    print("[WndDemo] OnLoad 触发，面板已构建: " .. tostring(panel))
    if panel == nil then return end
    local hint = UI_Find(panel, "hint")
    if hint ~= nil then
        UI_SetText(hint, "本面板由 Game/ui/_dev/wnd_demo.xml 构建\n这行字是 OnLoad 时 Lua 注入的")
        print("[WndDemo] OnLoad 已通过 UI_SetText 注入 hint 文本")
    else
        print("[WndDemo] OnLoad 警告：未找到 hint 控件")
    end
end

-- 关闭按钮 onClick（sender = 被点按钮 GameObject）。
function WndDemo_OnClose(sender)
    print("[WndDemo] 关闭按钮点击 → 销毁面板")
    UI_DestroyPanel("wnd_demo")
end

-- 「确定」按钮 onClick → 热重载面板（验证运行时 destroy + 重读 XML + 重建 + 重跑 OnLoad）。
function WndDemo_OnOk(sender)
    print("[WndDemo] 确定按钮点击 → 热重载 wnd_demo")
    UI_ReloadPanel("wnd_demo")
end

