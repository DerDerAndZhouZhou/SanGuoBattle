# HeroDefense 帧动画制作器

这是 HeroDefense 自用的本地帧动画调参页，用来把扁平 PNG 整理成 anim json v1。工具只读写：

    Product/Game/resources/art/

不会移动或删除源 PNG，也不接触工程外目录。

## 启动

需要 Node.js 18 或更高版本，推荐 Node.js 24。工具没有第三方依赖，不需要执行 npm install。

双击：

    start_frame_tuner.bat

然后打开：

    http://127.0.0.1:5179/

也可以在本目录运行：

    node tools/animation_tuner/server.js

服务只监听 127.0.0.1。网页、脚本、图片和 API 全部走本机同源请求，没有 CDN、远程字体和联网更新。

## 文件命名

帧图使用：

    {base_key}_{state}_{img}.png

例如：

    hero/cao_cao_attack_0.png
    hero/cao_cao_attack_1.png
    hero/cao_cao_attack_up_0.png

扫描时先去掉末尾 _<整数>.png，再从配置词表里做最长 state 后缀匹配。因此 attack_up 会优先于 attack。词表在：

    tools/animation_tuner/config.json

初始词表为：

    idle, walk, walk_up, walk_down,
    attack, attack_up, attack_down, die, cast

匹配不到的文件会进入“未分组 PNG”。选中文件后填写完整 base_key 和 state，服务端会先确认它们能逐一重建为真实 PNG，再允许载入。

## 使用顺序

1. 在左侧目录树进入帧图所在目录。
2. 点“扫描当前目录”，选择识别出的 base_key。
3. 在源帧库选帧。单击单选，Ctrl 多选，Shift 连选。
4. 点“加入所选源帧”建立播放序列。源帧库和播放序列彼此独立，同一张 PNG 可以重复加入。
5. 在播放序列中复制、删除或拖动重排。拖动多个选中帧时会按块移动，事件跟随序列条目移动。
6. 调整选中帧时长，或给整个 state 批量设时长。
7. 给选中帧添加事件。一个帧条目可以有多个事件，重名允许；空白名称或带首尾空白的名称会被拒绝。
8. 设置循环或单次播放，在预览区检查实际逐帧时长。背景可切换黑、白、透明、网格，也可以把当前选中帧设为半透明参考图。
9. 点“保存动画”。

保存成功后仍需在 Unity 中重生 manifest，改动才会进入热更清单。

## 默认值

- 每个源帧默认时长：0.0625 秒。
- idle、walk、walk_* 默认循环。
- attack、attack_*、die、cast 默认单次。

如果同目录已有 {base_key 末段}.anim.json，载入时会恢复帧重复、顺序、逐帧时长、循环设置和同帧多事件。坏 JSON 或引用缺失 PNG 时，页面会锁住保存，避免静默覆盖；只有点“重置为 PNG 默认”后才能继续。

## 输出格式

输出文件与帧图同目录，文件名由 base_key 自动推导，网页不能指定任意输出路径。例如：

    hero/cao_cao.anim.json

内容：

    {
      "version": 1,
      "base_key": "hero/cao_cao",
      "states": {
        "attack": {
          "loop": false,
          "frames": [
            { "img": 2, "dur": 0.06 },
            { "img": 1, "dur": 0.08 },
            { "img": 2, "dur": 0.2 }
          ],
          "events": [
            { "frame": 2, "name": "hit" }
          ]
        }
      }
    }

events[].frame 是播放序列索引，不是 PNG 的 img 号。

## 自检

安装 Node 后可运行：

    npm run check
    npm test

check 只做 JavaScript 语法检查。test 还会使用临时 art 根验证分组、默认值、序列操作、事件索引、路径逃逸、符号链接、保存和读回；临时目录在结束时删除。

## 来源与许可

本工具基于 XSXB-Frame-Tuner 改造，原项目采用 MIT License，来源版本 089604f。许可原文见 LICENSE。
