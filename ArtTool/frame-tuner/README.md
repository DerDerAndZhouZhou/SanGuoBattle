# HeroDefense Frame Tuner Desktop v2

Frame Tuner 是 HeroDefense 的桌面动画工程编辑器。交付物是免安装目录，不是单文件
安装包。将整个 `dist/FrameTuner-win-x64/` 目录复制到目标电脑后，双击其中的
`FrameTuner.exe` 即可使用；成品已携带 Electron、Python worker 和 ffmpeg，不需要另装
Node、npm、Python、pip 或 ffmpeg。

## 首次启动与导入

工具会从程序所在位置向上寻找同时包含 `Game/` 与 `ArtResource/` 的 Product 根。若未能
自动找到，首次使用时请选择 HeroDefense 的 `Product` 目录，后续会记住该选择。

左侧四个入口依次是：

1. `单图导入`：导入角色本体或特效图，并按填写的行列和帧数切分。
2. `一键导入整角色`：读取 `ArtResource/Raw_Sheet/<武将拼音>/` 的整套角色素材。
3. `视频导入`：按 FPS 或步长从视频抽帧。
4. `打开动画包`：打开此前保存的 `.hdanimproj` 可编辑工程。

角色下拉会列出当前 `Product/ArtResource/Raw_Sheet/` 下可导入的安全一级角色目录。选择
角色后点击 `一键导入整角色`，工具会直接扫描整套状态图，不再要求选择某张图片。新增角色
目录后点击 `刷新角色列表` 即可，无需重启。正式资源键使用 `hero/<武将拼音>`，卡面文件
使用 `<武将拼音>_card.png`；新流程不再使用 `_lv1` 命名。

整角色导入开始后，左侧“当前任务”面板会立即显示中文阶段、当前状态、百分比和进度条：
“预处理动作图”对应逐状态读取 Raw Sheet，“生成标准帧”对应使用全局 scale 生成成品帧。
同一任务内百分比只会前进，不会倒退。任务执行期间，单图、整角色、视频、打开动画包、
刷新角色列表、保存和导出入口会明确变为 disabled，避免把另一项工程修改静默排到长任务
后面；播放、时间线滚动/缩放和纯选择仍可使用。

取得 worker 任务编号后可点击 `取消当前任务`。取消会终止当前 worker 进程树并等待清理，
在应用结果前不会替换当前工程，也不会写入正式动画包、工程包或 manifest。按钮会在清理
完成后恢复；若已经进入“正在应用结果…”阶段，取消按钮会被禁用，以免把已经提交的结果
误报成取消。整角色任务的安全超时上限为 `600` 秒，这只是异常兜底，不代表正常导入预期
需要等待 600 秒。

### 导入卡片与任务反馈

- 左侧四张导入卡片在启动时均为收起状态；它们互斥展开，且没有公共导入参数区。
- 单图与视频的状态、素材类型在同一工具会话内各自独立保存；视频只显示当前采样模式对应的 FPS 或步长字段。
- 导入、打开编辑包和刷新角色的进度与结果只显示在当前展开卡片内。保存、主包导出、VFX 导出和烘焙派生帧的进度显示在顶栏。
- 任一导入或顶栏任务执行期间，`Ctrl+S` / `Cmd+S` 只阻止浏览器默认行为，不会绕过 busy 门启动第二个保存任务；空闲时仍可正常快捷保存。
- 关闭并重新启动工具会把这些导入参数恢复为默认值；工具不为它们写入跨启动持久化状态。

## 工程、编辑与导出

- `.hdanimproj` 是自包含的可编辑源文件，保存了工程结构和素材；换电脑时只需携带这一个
  工程文件。
- `.hdanim` 是游戏运行使用的不可编辑产物，不能作为工程重新打开。
- 点击 `保存动画` 保存或更新 `.hdanimproj`。保存完成后界面会显示实际文件体积。
- 点击 `导出动画包` 生成主角色 `.hdanim`。
- `导出特效包` 只导出当前状态中已勾选为 VFX 输出的特效行；未勾选的行不会进入独立
  特效包。
- `独立特效层级` 可选择 `人物上方` 或 `人物下方`，决定公共独立特效相对人物的层级。

单个 `.hdanimproj` 达到 `90 MiB` 时仍可保存，但工具会提示它不可标记为“可提交”。
请先清理重复素材；若确实需要提交大工程，由项目负责人另行决定是否引入 Git LFS。工具
不会自行启用 Git LFS。

## 开发与便携构建

开发构建需要 Windows PowerShell、Node.js `>=22.12.0`、npm、Python 3.11，并按
`requirements.lock` 安装固定的 Pillow、ImageIO、imageio-ffmpeg 与 PyInstaller 版本。
Electron、打包器和 Node 依赖由 `package-lock.json` 锁定。

在本目录执行：

```powershell
npm ci
npm run check
npm test
$env:PYTHONDONTWRITEBYTECODE='1'; npm run test:worker
npm run test:e2e
npm run build
npm run verify:portable
```

`npm run build` 会先重跑静态检查、JavaScript 测试、worker 测试和真实 Electron E2E，
再生成：

```text
dist/FrameTuner-win-x64/
├─ FrameTuner.exe
├─ resources/app.asar
└─ worker/FrameTunerWorker.exe
```

`dist/` 与 `build/` 都是本机生成物，只用于本地验收或目录交付，不进入 Git。需要远程
分发时使用发布附件，不要把整个目录作为普通 Git 文件提交。

`npm run verify:portable` 的 renderer smoke 会在隐藏的真实 Electron 页面里依次点击
`单图导入`、`视频导入`、`打开动画包` 和 `一键导入整角色`，再点击取消并检查忙碌状态、
进度更新、入口恢复和零残留；它不访问或修改 Product 正式文件。

## 安全与常见问题

- Frame Tuner 不启动本地 HTTP 服务，也不监听 TCP 端口。界面只加载本地文件，网络协议
  被主进程和内容安全策略阻断。
- 提示“请选择 Product 目录”时，应选择同时含有 `Game/` 与 `ArtResource/` 的目录，
  不要选择仓库顶层或某个武将素材目录。
- 提示 worker、Python 模块或 ffmpeg 缺失时，开发环境先按 `requirements.lock` 重装；
  交付环境应重新复制完整的 `FrameTuner-win-x64` 目录，不要只复制主 EXE。
- 打开 `.hdanim` 被拒绝属于正常行为；请改为打开 `.hdanimproj`。
- 非正常退出后若检测到恢复稿，请先核对恢复稿内容。确认要继续时恢复，确认正式工程更新
  时丢弃旧恢复稿；不要在不清楚来源时覆盖正式工程。
- 便携验证失败后可重新执行 `npm run verify:portable`。该命令会在隔离 PATH 中检查
  worker ping、工程保存/重开、禁止源码缓存、零监听端口和零残留进程。
