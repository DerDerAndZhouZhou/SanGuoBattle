HeroDefense PC 内测包（Windows Development Build · 网络共享部署）
================================================================

## 部署方式（网络共享盘）

开发把整个 <repo> 部署到团队共享盘 / 文件服务器（如 \\fileserver\HeroDefense\）：

  \\fileserver\HeroDefense\
    ├── Build/Windows/      ← 本目录（引擎产物 + 启动器）
    │   ├── HeroDefense.exe
    │   ├── start_with_log.bat
    │   └── ...
    └── Game/               ← 资源库（脚本 / 美术 / 配置）

测试 / 美术：映射网络盘 → 双击 Build/Windows/start_with_log.bat 即跑，无需安装 Unity。
ResourceHost 会自动从 exe 向上 2 级找到 Game/，部署在任何路径都能跑。

微信 / 抖音小游戏版本走 CDN，不依赖本地 Game/，独立部署。

## 启动游戏 + 日志

双击 start_with_log.bat：
  - 弹出 "HeroDefense Log (<你的用户名>) - 关本窗口同时退出游戏" PowerShell 窗口
  - 同时启动游戏

**关闭这个 PowerShell 窗口 = 同时关闭游戏 exe**（finally 块自动 Stop-Process）。
也可以反过来直接关游戏窗口，PowerShell 仍在 tail，再 X 它即可。

日志文件落在 **本机 %TEMP%\HeroDefense_output.log**（不写共享盘，避免多人覆盖）。
反馈 bug 时把这个文件附上即可，路径可在 PowerShell 窗口标题看到对应用户。

## 修改资源 / 配置（改 Game/ 直接生效）

  - 配置表  ：Game/settings/*.tab（Tab 分隔，4 行表头）
  - Lua 脚本：Game/scripts|modules|ui/**/*.lua
  - 美术资源：Game/resources/art/**/*.png 或 .jpg

改完流程：
  1. 关闭游戏窗口（PowerShell 日志窗可一并关）
  2. 重新双击 start_with_log.bat
  3. 改动即时生效

⚠️ 共享盘上的 Game/ 是团队同源，美术 / 测试改动**所有人立即受影响**。
   重要文件改动前请协调（特别是 settings/*.tab 数值平衡 / level.tab 关卡配置）。

## 已知限制 / 注意事项

  - 这是 Development Build，体积较大、启动稍慢，但保留完整日志栈
  - 修改 Lua 不触发热重载，必须关闭游戏重启
  - resources/art/*.png 或 .jpg 替换 / 修改无需 manifest 更新即生效（运行时直接 file IO）
  - 新增 / 删除文件后需重生 manifest.json，请联系开发跑 Tools/HeroDefense/Regenerate Manifest
  - 首次从共享盘运行 exe，Windows SmartScreen 可能弹「保护了你的电脑」
    → 点「更多信息 → 仍要运行」即可（一次过白名单后下次自动允许）
  - 网络盘读取慢于本地，启动时间可能多几秒（资源加载阶段）

## 常见问题

  Q: 启动后黑屏 / 没日志窗
  A: 看 PowerShell 窗口（或 %TEMP%\HeroDefense_output.log）有无 [ResourceHost] 报错；
     若提示「未找到 (Game/)settings/Enum.tab」说明共享盘上 Game/ 目录路径错位或未同步，
     检查 ../../Game/settings/Enum.tab（相对 exe）能不能访问。

  Q: 改了 resources/art/*.png 但没生效
  A: 关闭游戏完全重启。运行中改图不会热重载。

  Q: 我的电脑没装 Unity 能跑吗？
  A: 能。引擎运行时（TuanjiePlayer.dll + Mono）已经打包进 Build/Windows/。
     需要的是 Windows 10+ 64 位系统，其他无依赖。
