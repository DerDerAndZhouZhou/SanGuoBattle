# HeroDefense 帧动画制作器

这是 HeroDefense 自用的本地帧动画调参工具。它负责把单张图集、整名武将的多张图集或视频素材整理成编辑态散帧，再完成挑帧、重排、逐帧时长、事件、特效混合、尺寸调整和动画包导出。

编辑态散帧与 anim json 默认写在：

    Product/ArtResource/staging/

源图集和视频只从这里读取：

    Product/ArtResource/

导出动画包仍写入运行库：

    Product/Game/resources/art/

可用 `FT_ART_ROOT` 把编辑根临时指向其他 staging 目录。工具只监听本机地址，不使用 CDN、远程字体、联网更新或第三方 npm 包。

## 启动

需要 Node.js 18 或更高版本，推荐 Node.js 24。工具没有 npm 依赖，不需要执行 `npm install`。

双击：

    start_frame_tuner.bat

或在本目录运行：

    node tools/animation_tuner/server.js

浏览器打开：

    http://127.0.0.1:5179/

服务只监听 `127.0.0.1`。网页、图片和 API 都走本机同源请求。

## 三种导入入口

左栏只有三个互斥展开的入口：单图导入、一键导入、视频导入。目录浏览、动画组下拉框和未分组 PNG 手工归组已经下线。

### 单图导入

用于非常规图集或需要手调参数的素材。

1. 选择一张 PNG 图集。
2. 填写 `base_key` 和 `state`。
3. 设置帧数、行列、切分策略、处理模式和目标画布。
4. 点“切帧并载入”。

切分策略包括：

- `cells`：按行列等分；只在此模式检查等分切线上的 alpha。
- `components`：按 alpha 连通域识别帧，适合武器越过等分线的图集。
- `overlap`、`overlap-clean`、`bodyaware`：保留给旧素材和特殊攻击图集。

64×64 fixed 会对整组使用同一个缩放系数，并按底部中心落位。任一帧无法放入画布时整组失败，不会只缩小个别帧。

### 一键导入

用于按武将导入已经晋级的定稿状态图集。一键发现只读取：

    Product/ArtResource/Raw_Sheet/{拼音}/{拼音}_{状态}.png

`Raw_Sheet/` 的一级子目录名就是武将拼音。文件中的状态必须使用工具词表里的完整状态名；基础朝向写 `idle`、`walk`、`attack`，其他方向写 `walk_left`、`attack_up` 等完整名称，`die` 不带方向。

例如：

    Raw_Sheet/cao_cao/cao_cao_idle.png
    Raw_Sheet/cao_cao/cao_cao_walk.png
    Raw_Sheet/cao_cao/cao_cao_attack.png
    Raw_Sheet/cao_cao/cao_cao_die.png

发现过程不递归扫描其他目录，也不解析版本号。`generated/` 中的过程文件和带 `_sheet_vN` 的旧文件不会进入一键列表；需要先由产线晋级为上述定稿路径。

使用顺序：

1. 展开“一键导入”，从武将列表选择名字。
2. 列表会显示发现的 sheet 状态数和“已入库（staging）”标记。
3. 在确认框检查预填的 `base_key`；默认画布为 64×64。
4. 开始导入。每个状态固定按 12 帧、`components` 连通域、fixed canvas 处理。
5. 百分比进度条先显示“测量缩放中”（占 40%），再显示“导入中”（占 60%），并标出当前 state。
6. 查看每个 state 的成功帧数或失败原因。
7. 全部完成后工具自动载入该 `base_key`。

只存在 staged 帧、没有新 sheet 的武将可直接从同一列表重新载入，不会重复切分。

### 视频导入

支持 `.mp4`、`.mov`、`.webm` 和 `.gif`，文件必须位于 `Product/ArtResource/` 内。

1. 选择视频。
2. 填写 `base_key`、`state` 和目标画布。
3. 选择“每秒帧数”或“每隔帧数”，两者只用一个。
4. 可选填开始秒和结束秒。
5. 点“抽帧、标准化并载入”。

视频先抽为 `frame_0001.png` 起的顺序帧，再复用图集切帧工具的统一缩放、底部中心锚和 fixed canvas 链路。单次最多 500 帧；超过时保留前 500 帧，并在结果中标记截断。当前版本不做 chroma 键控或自动裁剪。

视频导入会立即创建后台作业；进度条覆盖“抽帧”与“标准化”两个阶段，各占总进度的 50%。页面切走或折叠入口时停止轮询，重新展开后继续读取同一作业。

视频入口需要 Python 3、Pillow 和 `imageio-ffmpeg`。本机可用下面的命令确认：

    python -c "import imageio_ffmpeg; print(imageio_ffmpeg.__version__); print(imageio_ffmpeg.get_ffmpeg_exe())"

缺少 `imageio-ffmpeg` 时，只有视频入口报出明确错误；单图、一键导入和编辑器其余功能不受影响。

视频抽帧命令行：

    python tools/视频抽帧.py --video <视频> --out-dir <帧目录> --fps 12 --json-out <结果.json>

也可用 `--step 2` 代替 `--fps 12`，并追加 `--start`、`--end` 和 `--max-frames`。

## 编辑与保存

导入或重开动画后：

1. 在源帧库选择帧。单击单选，Ctrl 多选，Shift 连选。
2. 点“加入所选源帧”建立播放序列。源帧可以重复加入。
3. 在播放序列中复制、删除或拖动重排。
4. 调整选中帧时长，或给整个 state 批量设时长。
5. 给选中帧添加事件。同一帧允许多个事件。
6. 设置循环或单次播放，在预览区检查节奏。
7. 点“保存动画”。

帧图命名为：

    {base_key}_{state}_{img}.png

例如：

    hero/cao_cao_lv1_attack_0.png
    hero/cao_cao_lv1_attack_1.png
    hero/cao_cao_lv1_attack_up_0.png

如果同目录已有 `{base_key 末段}.anim.json`，载入时会恢复帧重复、顺序、逐帧时长、循环和事件。坏 JSON 或缺失 PNG 会锁住保存；只有明确点“重置为 PNG 默认”后才能继续。

## 默认时长

- idle、idle_*：整段 1.2 秒，默认循环。
- walk、walk_*：整段 0.8 秒，默认循环。
- attack、attack_*：整段 0.55 秒，默认单次。
- cast：整段 0.6 秒，默认单次。
- die：整段 0.9 秒，默认单次。
- 未配置 state：每帧 0.0625 秒。

配置词表和默认值在：

    tools/animation_tuner/config.json

## 特效混合

1. 载入角色后展开“特效混合”，选择 state。
2. 添加特效轨，选择来源 `base_key` 和 state。
3. 调整起始帧、`src_from`、缩放、偏移、层级和透明度。
4. 播放预览后保存 `.fxmix.json` 侧车。
5. 填输出 state 并烘焙 PNG。

填原 state 会要求确认覆写；填新 state 会与原帧并存。烘焙不会自动改写 anim json。

## 尺寸调整

载入并选中一个 state，点“尺寸调整”。可选 64×64、256×384 或自定义画布，再按内容高度或缩放百分比统一调整整组。

整组始终使用同一缩放系数，并按画布底部中心重新锚定。任一帧放不下会整组失败，不留下半组结果。

## 导出动画包

挑帧、时长、事件和特效混合定稿后，点“导出动画包”。输出为：

    Product/Game/resources/art/{base_key}.hdanim

包内包含去重后的帧图集、状态时间线、事件和特效混合方案。编辑态散帧、anim json 和 fxmix 继续保留在 staging；动画包才是运行库产物。

命令行等价物：

    python tools/动画打包.py pack --src-dir <散帧目录> --base-key hero/xxx_lv1 --anim-json <路径> --out <路径>.hdanim
    python tools/动画打包.py verify --bundle <路径>.hdanim
    python tools/动画打包.py unpack --bundle <路径>.hdanim --out-dir <目录>

动画包写入成功后，工具会自动执行 `Product/Tools/重生清单.py`。重生失败时会等待 2 秒并重试 1 次；第二次仍失败不会推翻动画包导出成功，结果面板会显示失败原因，此时才需要手工重生 manifest。

## 自检

在本目录运行：

    npm run check
    npm test

Python 语法检查：

    python -m py_compile ../图集切帧.py tools/视频抽帧.py

`npm test` 会在临时目录验证 Raw_Sheet 命名解析与一级发现、旧版文件忽略、staged 合并、hero/video 参数与路径限制、异步作业百分比、32 条 FIFO 与 10 分钟结果保留、mock Python 管线、移除的路由、动画读写、特效混合、动画包导出、manifest 重试降级和零联网约束。

## 来源与许可

本工具基于 XSXB-Frame-Tuner 版本 089604f 改造，原项目采用 MIT License。许可原文见 `LICENSE`。
