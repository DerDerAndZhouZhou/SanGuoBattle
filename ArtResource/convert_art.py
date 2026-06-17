# -*- coding: utf-8 -*-
"""
convert_art —— 把 ArtResource/{characters,vfx} 的美术资源转换进 Game/art/

规则（与现有 Game/art 命名对齐）:
  characters/hero/<key>/<key>.png            -> art/hero/<key>_lv1.png            (初始立绘)
  characters/hero/<key>/<state>/[frames/]*.png -> art/hero/<key>_lv1_<state>_<j>.png
  characters/unit/<key>/<key>.png (若有)      -> art/unit/<key>.png
  characters/unit/<key>/<state>/[frames/]*.png -> art/unit/<key>_<state>_<j>.png
  vfx/<key>/[frames/]*.png                    -> art/vfx/<key>_<j>.png   (当前 vfx 全空, 自动跳过)

要点:
  - 状态文件夹里的 frames 子层自动折叠（优先读 <state>/ 直出 png, 没有再读 <state>/frames/）。
  - 帧按文件名中"最后一段数字"排序（attack_2 在 attack_10 之前）。
  - 某状态帧数 > 12 -> 均匀抽 12（floor(i*n/12), 保证正好 12 张、均匀覆盖）。
  - 状态文件夹（含 frames）无图 -> 跳过该状态（不转换, 保留 Game/art 里旧资源）。
  - 覆盖策略=只清要写入的状态: 写某 state 前先删 art 里该 <prefix>_<state>_<N>.png 旧帧（解决 16->12 残留）; 初始图直接覆盖。

用法:
  convert_art.exe            正式转换
  convert_art --dry          只打印将做什么, 不写盘
  (内部 --no-pause 给自动化用; 双击 exe 结束会暂停以便查看结果)
"""
import os, sys, re, shutil

MAX_FRAMES = 12
IMG_EXT = ('.png',)

def base_dir():
    if getattr(sys, 'frozen', False):           # PyInstaller exe
        return os.path.dirname(sys.executable)
    return os.path.dirname(os.path.abspath(__file__))

BASE = base_dir()                                # ArtResource/
CHARACTERS = os.path.join(BASE, 'characters')
VFX = os.path.join(BASE, 'vfx')
GAME_ART = os.path.normpath(os.path.join(BASE, '..', 'Game', 'art'))

DRY = '--dry' in sys.argv
NO_PAUSE = '--no-pause' in sys.argv

stats = {'init': 0, 'states': 0, 'frames': 0, 'skip_empty': 0, 'vfx': 0, 'cleaned': 0}

def is_img(name):
    return name.lower().endswith(IMG_EXT)

def natural_key(name):
    nums = re.findall(r'\d+', name)
    return (int(nums[-1]) if nums else -1, name.lower())

def list_frames(state_dir):
    """返回 (帧所在目录, 排序后的帧文件名列表)。优先 state_dir 直出, 否则 state_dir/frames。"""
    direct = [f for f in os.listdir(state_dir)
              if is_img(f) and os.path.isfile(os.path.join(state_dir, f))]
    if direct:
        base = state_dir
        imgs = direct
    else:
        fdir = os.path.join(state_dir, 'frames')
        if os.path.isdir(fdir):
            base = fdir
            imgs = [f for f in os.listdir(fdir)
                    if is_img(f) and os.path.isfile(os.path.join(fdir, f))]
        else:
            return state_dir, []
    imgs.sort(key=natural_key)
    return base, imgs

def pick_uniform(items, k):
    n = len(items)
    if n <= k:
        return items
    return [items[(i * n) // k] for i in range(k)]   # k 个均匀下标, 必正好 k 张

def clean_indexed(out_dir, stem):
    """删除 out_dir 下形如 <stem>_<数字>.png 的旧帧。"""
    if not os.path.isdir(out_dir):
        return
    pat = re.compile(r'^' + re.escape(stem) + r'_\d+\.png$', re.I)
    for f in os.listdir(out_dir):
        if pat.match(f):
            stats['cleaned'] += 1
            if not DRY:
                os.remove(os.path.join(out_dir, f))

def copy_img(src, dst):
    stats['frames'] += 1
    if not DRY:
        shutil.copy2(src, dst)

def convert_states(kdir, out_dir, prefix):
    for state in sorted(os.listdir(kdir)):
        sdir = os.path.join(kdir, state)
        if not os.path.isdir(sdir):
            continue
        fbase, frames = list_frames(sdir)
        if not frames:                       # 空状态 -> 跳过, 保留旧资源
            stats['skip_empty'] += 1
            print('    [skip] %s/%s 空' % (os.path.basename(kdir), state))
            continue
        picked = pick_uniform(frames, MAX_FRAMES)
        stem = '%s_%s' % (prefix, state)
        clean_indexed(out_dir, stem)         # 只清该 state 旧帧
        for j, fn in enumerate(picked):
            copy_img(os.path.join(fbase, fn), os.path.join(out_dir, '%s_%d.png' % (stem, j)))
        stats['states'] += 1
        print('    %s/%s: %d 帧 -> %d 张' % (os.path.basename(kdir), state, len(frames), len(picked)))

def convert_characters():
    for cat in ('hero', 'unit'):
        cat_dir = os.path.join(CHARACTERS, cat)
        if not os.path.isdir(cat_dir):
            continue
        out_dir = os.path.join(GAME_ART, cat)
        if not DRY:
            os.makedirs(out_dir, exist_ok=True)
        print('== characters/%s -> art/%s ==' % (cat, cat))
        for key in sorted(os.listdir(cat_dir)):
            kdir = os.path.join(cat_dir, key)
            if not os.path.isdir(kdir):
                continue
            prefix = (key + '_lv1') if cat == 'hero' else key
            # 初始图: <key>.png 优先, 否则角色根目录第一张 png
            roots = [f for f in os.listdir(kdir)
                     if is_img(f) and os.path.isfile(os.path.join(kdir, f))]
            if roots:
                init = (key + '.png') if (key + '.png') in roots else sorted(roots)[0]
                dst = os.path.join(out_dir, prefix + '.png')
                stats['init'] += 1
                if not DRY:
                    shutil.copy2(os.path.join(kdir, init), dst)
                print('  %s: 初始图 %s -> %s.png' % (key, init, prefix))
            convert_states(kdir, out_dir, prefix)

def convert_vfx():
    if not os.path.isdir(VFX):
        return
    out_dir = os.path.join(GAME_ART, 'vfx')
    print('== vfx -> art/vfx ==')
    for key in sorted(os.listdir(VFX)):
        kdir = os.path.join(VFX, key)
        if not os.path.isdir(kdir):
            continue
        fbase, frames = list_frames(kdir)
        if not frames:
            stats['skip_empty'] += 1
            continue
        if not DRY:
            os.makedirs(out_dir, exist_ok=True)
        picked = pick_uniform(frames, MAX_FRAMES)
        clean_indexed(out_dir, key)
        for j, fn in enumerate(picked):
            copy_img(os.path.join(fbase, fn), os.path.join(out_dir, '%s_%d.png' % (key, j)))
        stats['vfx'] += 1
        print('  vfx/%s: %d 帧 -> %d 张' % (key, len(frames), len(picked)))

def main():
    print('convert_art  模式=%s' % ('DRY(不写盘)' if DRY else '正式转换'))
    print('源 ArtResource = %s' % BASE)
    print('目标 Game/art  = %s\n' % GAME_ART)
    if not os.path.isdir(GAME_ART) and not DRY:
        os.makedirs(GAME_ART, exist_ok=True)
    convert_characters()
    convert_vfx()
    print('\n---- 汇总 ----')
    print('初始图 %d · 转换状态 %d · 写入帧 %d · 跳过空状态 %d · vfx序列 %d · 清理旧帧 %d'
          % (stats['init'], stats['states'], stats['frames'],
             stats['skip_empty'], stats['vfx'], stats['cleaned']))
    print('完成%s。' % ('(DRY 未写盘)' if DRY else ''))
    if not NO_PAUSE:
        try:
            input('\n按回车退出...')
        except EOFError:
            pass

if __name__ == '__main__':
    main()
