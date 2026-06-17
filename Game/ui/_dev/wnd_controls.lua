-- 阶段1 控件集 demo 逻辑（业务层，CDN 热更）。配套布局 = Game/ui/_dev/wnd_controls.xml。
-- 演示新控件的事件回调：Edit(onEndEdit)/CheckBox(onValueChanged) 经统一 onChange 钩子回 Lua，传 (sender, value)。

function WndCtrl_Open()
    return UI_LoadPanel("ui/_dev/wnd_controls.xml")
end

function WndCtrl_OnLoad(panel)
    print("[WndCtrl] OnLoad 面板已构建: " .. tostring(panel))
end

-- Edit 回车提交 → value = 输入文本
function WndCtrl_OnInput(sender, value)
    print("[WndCtrl] 输入框提交: \"" .. tostring(value) .. "\"")
end

-- CheckBox 切换 → value = "true"/"false"
function WndCtrl_OnToggle(sender, value)
    print("[WndCtrl] 勾选变更 → " .. tostring(value))
end

function WndCtrl_OnClose(sender)
    print("[WndCtrl] 关闭按钮点击 → 销毁面板")
    UI_DestroyPanel("wnd_controls")
end
