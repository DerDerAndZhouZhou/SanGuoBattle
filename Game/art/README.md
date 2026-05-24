# Game/art/ — 美术资源根目录

本目录下所有内容**走 CDN 热更**（不进 Unity 主包），由 `ResourceHost` 通过 manifest 增量下载到 `persistentDataPath/Game/art/`。

GDD 铁律：所有跟随数据变化的美术资源必须在 `Game/config/*.txt` 中以 `*_key` 字段引用。详见 `Docs/GDD/1_整体.md §0.1`。

---

## 目录结构

| 子目录 | 内容 | 关联配置表 | 后缀 |
|-------|------|-----------|------|
| `tower/` | 塔默认形象 + lv.2/3/4 换皮 | `tower.sprite_key` / `tower_upgrade.sprite_variant` | `.png` |
| `enemy/` | 普通敌人 + boss | `enemy.sprite_key` | `.png` |
| `hero/` | 神话英雄圆头像 | `hero.portrait_key` | `.png` |
| `npc/` | NPC 立绘（维京铁匠 / 老巫师 / 剧情） | `npc.portrait_key` | `.png` |
| `bg/` | 战场背景 + 红月场景 | `chapter.bg_normal_key` / `bg_red_moon_key` | `.png` `.jpg` |
| `castle/` | 城堡换皮 | `chapter.castle_skin_key` | `.png` |
| `menu_decor/` | 主菜单装饰 mob | `menu_decor.sprite_key` | `.png` |
| `projectile/` | 投射物（箭/火球/炮弹/穿透/闪电） | `projectile.sprite_key` | `.png` |
| `sfx/` | 短促音效（PCM 16-bit WAV） | `sfx.clip_key` | `.wav` |
| `bgm/` | 章节背景音乐 | `chapter.bgm_key` | `.ogg` `.mp3` |
| `ui/` | 通用 UI（图标 / 按钮 9-slice / 面板 / 进度条 / 角标） | `ui_asset.sprite_key` / `buff.icon_key` 等 | `.png` |
| `i18n/` | 多语言文案 | （独立路径，不进配置表） | `.txt` |

> ⚠️ VFX Prefab **不在本目录**，放在 `HeroDefenseEngine/Assets/Resources/vfx/`（MVP 走 Unity 主包，M3+ 接 Addressables 后才热更）。

---

## 命名规范

- **格式**：`{category}/{id}_{variant}.{ext}`
- **小写 + 下划线**：避免 WebGL CDN 大小写敏感
- **不要空格**：URL encoding 麻烦
- **例**：✅ `tower/archer_01_lv2.png` ❌ `Tower/Archer 01.PNG`

---

## 占位资源（强制每个目录必备）

加载失败时 `LuaHost.LoadSprite/LoadAudio/LoadPrefab` 自动回落到同目录 `default.*`：

| 占位 | 替代场景 |
|------|---------|
| `tower/default.png` | 塔 sprite_key 缺失 |
| `enemy/default.png` | 敌人 sprite_key 缺失 |
| `hero/default_portrait.png` | 神话英雄头像缺失 |
| `npc/default.png` | NPC 立绘缺失 |
| `bg/desert_default.png` | 战场背景缺失（普通） |
| `bg/red_moon_default.png` | 战场背景缺失（红月） |
| `castle/skin_default.png` | 城堡换皮缺失 |
| `menu_decor/default.png` | 装饰 mob 缺失 |
| `projectile/default.png` | 投射物缺失 |
| `ui/default.png` | UI sprite 缺失 |
| `ui/icon_default.png` | UI 图标缺失 |
| `sfx/default.wav` | 音效缺失 |
| `Resources/vfx/default` | VFX Prefab 缺失（特殊位置） |

> 实际美术替换后只需把 `default.png` 换掉即可（命名不变，业务层零改动）。

---

## 资源尺寸建议（竖屏 560×994）

| 资源 | 推荐尺寸 |
|------|---------|
| 塔 / 敌人 sprite | 64×64 ~ 128×128 px |
| 神话英雄 portrait | 128×128 px |
| buff icon / 节点 icon | 48×48 ~ 64×64 px |
| 9-slice 按钮 | 边缘留 8-12 px 安全边 |
| 战场背景 | 560×900 px（顶部 100 px 给 UI 顶栏） |
| 装饰 mob | 32×32 ~ 48×48 px |
| 投射物 | 16×32 ~ 32×64 px |

---

## 当前状态

**所有目录均为空**（等美术资源接入）。

业务层调 `Resource_LoadSprite("tower/archer_01.png")` 时会触发占位回落 + LogWarning，不会崩溃。

---

## 资源接入流程

1. 美术按命名规范出图 → 放对应子目录
2. 策划在配置表（如 `tower.txt`）填 `sprite_key = "tower/archer_01.png"`
3. 跑 Unity 菜单 `Tools/HeroDefense/Regenerate Manifest` 生成 `manifest.json` MD5 清单
4. 上传 `Game/art/` 到 CDN（manifest.json 一并上传）
5. 玩家首启或热更触发时，`HotUpdateHost` 增量下载新资源到 `persistentDataPath/Game/art/`
