# ArtResource — 视频抽帧动作 / 特效资源库

> 用视频源 + 抽帧 PNG 替代 AI 生图的新美术方案（2026-05-25 启动）
> 解决问题：wan2.7 i2i 生图角色身份/比例/锚点稳但**武器/动作细节漂移**，特效更难控

---

## 目录结构

```
ArtResource/
├── README.md                          ← 本文（命名规范 + 使用说明）
├── progress.md                        ← 团队进度表（哪些已做/进行中/未做）
├── characters/                        ← 角色动作（37 unit+hero × 6 状态）
│   ├── unit/                          (6 兵种)
│   │   ├── spearman/
│   │   │   ├── idle/
│   │   │   │   ├── source.mp4         ← 视频源（拍摄/动捕/录屏）
│   │   │   │   └── frames/            ← 抽帧 PNG
│   │   │   │       ├── frame_0001.png
│   │   │   │       ├── frame_0002.png
│   │   │   │       └── ...
│   │   │   ├── walk/   (同上结构)
│   │   │   ├── attack/
│   │   │   ├── attack_up/
│   │   │   ├── attack_down/
│   │   │   └── die/
│   │   └── ... (5 个其他兵种)
│   └── hero/                          (31 武将；feng_huo_lun 在 building 分类故不在此)
│       ├── cao_cao/
│       │   └── (同 6 状态结构)
│       └── ... (30 个其他)
└── vfx/                               (37 特效，VFX 不分状态)
    ├── hit_white/
    │   ├── source.mp4
    │   └── frames/
    │       └── frame_0001.png ~ frame_NNNN.png
    └── ... (36 个其他)
```

---

## 命名规范

### 视频源
- 文件名：**`source.mp4`**（统一一个名，不带后缀变体）
- 备选格式：`.mov` / `.webm` 也可，但只能放一个
- 建议码率：1080p / 30fps（够抽帧用）

### 抽帧 PNG
- 命名：**`frame_NNNN.png`**（4 位零填充，从 `frame_0001.png` 开始）
- 透明背景（带 alpha）；如视频背景为纯色，建议 ffmpeg 抽帧时去背
- 尺寸：与最终游戏 sprite 一致（角色 256×384 或 512×384，特效按 vfx.tab）

### 抽帧命令参考（ffmpeg）

```bash
# 角色动作：30fps 视频 → 每帧导出 PNG
ffmpeg -i source.mp4 -vsync 0 frames/frame_%04d.png

# 特效：可指定抽帧率（如 12fps）
ffmpeg -i source.mp4 -vf fps=12 frames/frame_%04d.png

# 带 alpha 通道（绿幕去背）
ffmpeg -i source.mp4 -vf "chromakey=0x00FF00:0.1:0.0" frames/frame_%04d.png
```

---

## 6 状态约定（角色）

| 状态 | 帧数建议 | 说明 |
|---|---|---|
| idle | 6 | 待机循环 — 重心微浮、武器贴身 |
| walk | 8 | 朝右行走循环 — 脚底踩同一基线 |
| attack | 8 | 水平正前方攻击 — 蓄力→出招→命中→收招 |
| attack_up | 8 | 斜上方攻击 |
| attack_down | 8 | 斜下方攻击 |
| die | 6 | 受击→踉跄→倒地 |

地面锚点：**所有帧脚底贴画布底部基线**，画布尺寸按角色 occupy 决定（兵种+蓝紫橙将 256×384 / 红将 512×384 田字）。

## VFX 帧数（按 vfx.tab）

各特效 duration 见 `Game/config/vfx.tab`；常驻特效（loop=true）首末帧需无缝衔接（loop 不能跳）。

---

## 团队协作流程

1. 美术认领角色/特效 → 改 `progress.md` 对应行：⏸️→🔄 + 填负责人
2. 拍摄/动捕/3D 渲染视频 → 放 `<dir>/source.mp4`
3. 抽帧 → `<dir>/frames/frame_NNNN.png`
4. 完成后改 `progress.md`：🔄→✅
5. 引擎侧：把 `frames/` 内 PNG 复制/链接到 `Game/art/{key}_{state}_{i}.png`（替换 AI 生图版本）

---

## 历史

- 2026-05-23/24：wan2.7 i2i 全量重生（3234 张），见 `Docs/art-asset-manifest.md`
- 2026-05-25：转向视频抽帧路径，新建本目录
