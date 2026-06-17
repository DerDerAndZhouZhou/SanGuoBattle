# HeroDefense UI 编辑器（uieditor）

HeroDefense 的**独立可视化 UI 编辑器**，供美术 / 策划在本地电脑制作、修改对局与界面的 UI 面板。

## 它是什么
- 一个**独立运行的 Windows EXE**（无需安装 Unity，无需引擎源码）。
- 编辑对象 = `Game/ui/**/*.xml` 面板文件（XML 描述控件树）+ `Game/lua/ui/**` 面板逻辑。
- 预览渲染**复用游戏运行时同一套 `UIXmlBuilder`**（由 `HeroDefenseEngine` Unity 工程构建）→ 编辑器里看到的 = 游戏里实际长相，**所见即所得、零漂移**。

## 美术同学工作流
1. 拉取 HeroDefense 库（含 `Game` / `Build` / `ArtResource` / `uieditor`）。
2. 运行本目录下的 `uieditor.exe`。
3. 在编辑器里打开/新建/修改 `Game/ui/` 下的面板（控件拖拽、属性面板、锚点定位），预览用 `Game/art` / `ArtResource` 的美术资源。
4. 存盘（产物即 `Game/ui/*.xml`）→ 提交。
5. 游戏端走 CDN 热更读取新面板，**无需重新打包**。

## 构建来源（开发者）
- 编辑器**源码在独立工程 `E:\HeroDefense\uieditorengine\`**（Tuanjie 1.8.4 Unity 工程，与 `HeroDefenseEngine` 平级、不含游戏业务码），与游戏共用 `UIXmlBuilder` 运行时包（`com.herodefense.uixml`，相对路径引用 → 零漂移）。
- 构建：在 Tuanjie 打开 `uieditorengine` → 菜单 **Tools/HeroDefense/构建 UI 编辑器 (→ ../uieditor)** → 产物（`HDUIEditor.exe` + `HDUIEditor_Data/`）输出到本目录 → 提交进 HeroDefense 库供美术取用。
- 出包细节见 `uieditorengine/README.md`。

## 仓库归属
- 本目录隶属 **HeroDefense 库**（该库只放 `Game` / `Build` / `ArtResource` / `uieditor`）。
- `HeroDefenseEngine`（游戏引擎）与 `uieditorengine`（编辑器引擎）是**另两个独立 git 库**，不在 HeroDefense 库内。

## 现状
✅ 编辑器功能已完成（三栏布局 / 资源管理器式文件浏览器 + 图片预览 / BHQSL 式属性面板：显式相对窗口锚点 + 百分比尺寸 + 透明度·缩放·穿透等基础属性）。
⏳ 独立工程 `uieditorengine` 已 scaffold，待在 Tuanjie 里打开构建 → 本目录出 `HDUIEditor.exe`。设计详见 `Docs/bhqsl-ui-research-2026-06.md`。
