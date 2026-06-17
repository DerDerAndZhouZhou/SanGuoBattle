-- 阶段1b InheritFrom 模板 demo 逻辑。配套 = Game/ui/_dev/wnd_inherit.xml + 模板 Game/ui/base/common.xml。

function WndInherit_Open()
    return UI_LoadPanel("ui/_dev/wnd_inherit.xml")
end

function WndInherit_OnLoad(panel)
    print("[WndInherit] OnLoad 面板已构建: " .. tostring(panel))
end

function WndInherit_OnClick(sender)
    print("[WndInherit] 模板按钮点击: " .. tostring(sender))
end

function WndInherit_OnClose(sender)
    print("[WndInherit] 关闭按钮点击 → 销毁面板")
    UI_DestroyPanel("wnd_inherit")
end
