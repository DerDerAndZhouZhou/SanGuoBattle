# Game/resources/art — 运行时美术资源

本目录属于 `Product/Game` 热更数据，由 `ResourceHost` 按
`Product/Game/manifest.json` 读取。资源键统一使用相对
`resources/art/` 的无扩展名小写路径；配置表和 Lua 不得写绝对路径。

## 现行目录

| 目录 | 内容 | 主要引用 |
|---|---|---|
| `hero/` | 武将 32×32、11 状态×16 帧自包含动画包、512×512 卡面与 256×256 同源头像 | `npc.sprite_key`、`npc_card_sprite.card_sprite_key`、HUD 头像 |
| `scene/` | 720×1280 纯地形战场背景 | `ui/scene3d/battlefield.xml` |
| `ui/` | 当前菜单、战场 HUD、进度条和网格高亮 | `ui_asset.tab`、C# 通用视图 |
| `vfx/` | 技能和受击帧序列或 `.hdanim` | `hero_innate_skill.vfx_key`、`vfx.tab` |
| `font/` | 内置中文字体子集 | UI 构建层 |
| `atlas/` | 仅保留的兼容/编辑器素材，不得作为新对局入口 | 非正式 Match 数据 |

兵种与建筑正式资源按 `npc.sprite_key` 创建 `troop/`、`building/`
目录；资源尚未提供时由渲染层使用安全占位，不得把主营、拒马或箭塔
烘进战场背景。

## 命名规则

- 小写英文和下划线，禁止空格及大小写混用。
- 动画包直接使用武将名：`hero/guan_yu.hdanim`。
- 动作帧：`{hero}_{state}_{index}.png`，不使用 `_lv1` 等版本后缀。
- 卡面：`hero/guan_yu_card.png`，由同一 UI 原画母版派生为 512×512。
- 头像：`hero/guan_yu_avatar.png`，由同一母版派生为 256×256。
- 场景动画状态固定为
  `idle_down / combat_idle / combat_idle_left / walk / walk_left /
  walk_up / walk_down / attack / attack_left / die / die_left`，每状态 16 帧。
- 具体画布、锚点、方向和扩展画布规则以
  `Docs/art-generation-rules.md` 为唯一权威。

示例：

```text
hero/guan_yu.hdanim
hero/guan_yu_card.png
hero/guan_yu_avatar.png
scene/battlefield_terrain.png
ui/guofeng/btn_seal.png
```

## 接入流程

1. 在美术工具中完成透明边、脚底线、方向与 176 帧验收。
2. 将正式资源写入对应目录，配置只填无扩展名资源键。
3. 执行 Unity 菜单 `Tools/HeroDefense/Regenerate Manifest`。
4. 静态门、Unity 冷启动和目标界面验收全部通过后再发布热更。

缺失正式美术可以降级为占位，但不得请求虚构的默认资源、写入旧玩法
资源键或产生重复 Warning。
