#!/usr/bin/env python3
"""把 record.sh 录的素材剪成 Weft v1.0 宣传讲解视频：
片头 → 6 段真实录屏（轻柔毛玻璃 + 底部字幕卡 + 神经语音中文旁白 + 轻微氛围铺底）→ 片尾。
同时导出无声精选 GIF 给 README 顶部使用。
用法：python3 promo/record/edit.py   → dist/Weft-介绍.mp4、assets/demo.gif
需要本机 Chrome（截字幕卡）、ffmpeg、uvx(edge-tts)。"""
import os, re, subprocess, sys, tempfile, urllib.parse
from pathlib import Path

here = Path(__file__).resolve().parent
root = here.parents[1]
raw = here / 'raw'
out_dir = here / 'build'
out_dir.mkdir(exist_ok=True)
CHROME = os.environ.get('CHROME', '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome')
VOICE = os.environ.get('WEFT_VOICE', 'zh-CN-YunxiNeural')
VOICE_RATE = os.environ.get('WEFT_VOICE_RATE', '+6%')
owner = (re.search(r'GITHUB_OWNER:-([^}"]+)', (root / 'scripts/repo.env').read_text()) or [None, 'ahuili'])[1]
W, H, FPS, XF = 1920, 1080, 30, 0.45

# 每一步的字幕（[键] 画成键帽）与对应中文讲解旁白
INTRO_TEXT = '窗口越开越多，桌面乱成一团？试试 Weft——把散乱的窗口织成清晰工作面的 macOS 场景工作台。'
OUTRO_TEXT = 'Weft 现已开源，支持 macOS 14 及以上系统，数据完全留在本地。用 Homebrew 一行命令即可安装，欢迎来 GitHub 试试看。'

CAPS = {
    '舞台模式': (
        '舞台模式 · 极速分屏',
        '双击右 [⌘] 选版式，左右 · 一主两辅 · 三栏 · 四宫格一键排好',
        '进入舞台模式，双击右 Command 随时换版式。左右、一主两辅、三栏、四宫格一键就位，其余窗口自动原生隐藏，不再挤占视野。',
    ),
    '叠放': (
        '一格叠放 · 立体翻看',
        '多个相关窗口叠在同一格，[⌥] + 滚轮立体展开随手切换',
        '屏幕放不下时，可以把多个相关窗口叠进同一个格子，按住 Option 滚动滚轮，就能像翻书一样立体展开切换。',
    ),
    '切场景': (
        '每块屏独立切场景',
        '[⌃] [←] [→] 或四指左右滑秒切，多账号 Chrome 重启也不乱',
        '每一组窗口都能存成独立场景。按 Control 加方向键或四指左右滑，每块屏幕各自秒切，连多账号 Chrome 重启后也能精准归位。',
    ),
    '命令栏': (
        '统一命令栏 · 按窗口直达',
        '双击左 [⌃] 按数字 [1]–[9] 直达场景，[⌥] [Tab] 按窗口切换',
        '双击左 Control 唤出统一命令栏，按数字一到九直达任意场景，支持拼音找窗口；Option Tab 直接按窗口切换，告别同类应用来回翻找。',
    ),
    '氛围幕布': (
        '原生 GPU 氛围幕布与穿透动效',
        '赛博脉冲击键电火花 · 星空流星雨 · 萤火微尘，静止 0% CPU',
        '内置纯原生 GPU 氛围幕布。敲字越快发光越强的赛博脉冲、划过屏幕的流星雨，还有萤火、飘雪和樱花微动效，不挡工作，静止几乎零 CPU 占用。',
    ),
    '场景工坊': (
        '场景工坊 · 蓝图保护与 AI 整理',
        '拖拽排序、定制专属氛围，或一句话让 AI 按习惯自动分组',
        '打开场景工坊，可以自由拖拽排序、给每个场景配专属氛围，固定蓝图防误改，也能一句话让 AI 结合你的习惯自动分组。',
    ),
}


def sh(*a, **k):
    r = subprocess.run(a, capture_output=True, text=True, **k)
    if r.returncode:
        sys.exit(f'✗ {a[0]} 失败：\n{r.stderr[-2000:]}')
    return r.stdout


def dur(p):
    return float(sh('ffprobe', '-v', 'error', '-show_entries', 'format=duration', '-of', 'csv=p=0', str(p)))


def card(name, **q):
    png = out_dir / f'{name}.png'
    url = (here / 'cards.html').as_uri() + '?' + urllib.parse.urlencode(q)
    with tempfile.TemporaryDirectory() as prof:
        sh(CHROME, '--headless=new', f'--user-data-dir={prof}', '--hide-scrollbars', '--allow-file-access-from-files',
           '--force-device-scale-factor=1', '--default-background-color=00000000', f'--window-size={W},{H}',
           f'--screenshot={png}', '--virtual-time-budget=1500', url)
    return png


def tts(name, text):
    mp3 = out_dir / f'{name}.mp3'
    wav = out_dir / f'{name}.wav'
    sh('uvx', '--from', 'edge-tts', 'edge-tts', '--voice', VOICE, f'--rate={VOICE_RATE}',
       '--text', text, '--write-media', str(mp3))
    # 统一 48kHz 立体声并温和归一化，保证每段人声响度一致
    sh('ffmpeg', '-v', 'error', '-y', '-i', str(mp3), '-ar', '48000', '-ac', '2',
       '-af', 'silenceremove=start_periods=1:start_silence=0.05:start_threshold=-45dB,loudnorm=I=-16:TP=-1.5:LRA=11',
       str(wav))
    return wav


# 1) 读取 marks.txt 分段
marks = [(float(t), n) for t, n in (l.split('\t', 1) for l in (raw / 'marks.txt').read_text().strip().splitlines())]
segs = []
for (t, n), (t2, _) in zip(marks, marks[1:]):
    key = next((k for k in CAPS if n.startswith(k) or k in n), None)
    if key:
        segs.append((max(0.3, t - 0.15), max(t + 1.0, t2 - 0.1), CAPS[key]))
print(f'解析到 {len(segs)} 段素材，正在合成字幕卡与中文神经配音（{VOICE}）...')

# 2) 生成片头、片尾、字幕卡与每段旁白
intro_png = card('intro', k='intro')
outro_png = card('outro', k='outro', owner=owner)
intro_wav = tts('vo-00-intro', INTRO_TEXT)
outro_wav = tts('vo-99-outro', OUTRO_TEXT)

caps = []
vos = []
for i, (_, _, (title, sub, script)) in enumerate(segs):
    caps.append(card(f'cap{i}', k='cap', t=title, s=sub))
    vos.append(tts(f'vo-{i+1:02d}', script))

# 3) 每段单独合成为 1920×1080 30fps + 48kHz AAC（视频与旁白自动对齐，绝不截断旁白）
src = str(raw / 'ext.mov')
src_dur = dur(src)
clips = []


def make_still_clip(name, png, vo_wav, min_sec):
    p = out_dir / f'{name}.mp4'
    vd = max(min_sec, dur(vo_wav) + 1.1)
    # 人声延迟 0.35s 进场，尾部补齐静音到 vd
    sh('ffmpeg', '-v', 'error', '-y',
       '-loop', '1', '-t', f'{vd:.2f}', '-i', str(png),
       '-i', str(vo_wav),
       '-filter_complex',
       f'[0:v]scale={W}:{H},setsar=1,format=yuv420p[v];'
       f'[1:a]adelay=350|350,apad=whole_dur={vd:.3f},atrim=0:{vd:.3f}[a]',
       '-map', '[v]', '-map', '[a]',
       '-r', str(FPS), '-c:v', 'libx264', '-crf', '18', '-preset', 'medium',
       '-c:a', 'aac', '-b:a', '160k', '-ar', '48000', '-ac', '2', str(p))
    clips.append(p)
    return p


make_still_clip('00-intro', intro_png, intro_wav, 4.6)

for i, ((a, b, (title, _, _)), cap, vo_wav) in enumerate(zip(segs, caps, vos)):
    p = out_dir / f'{i+1:02d}-seg.mp4'
    raw_d = max(1.5, min(b, src_dur - 0.1) - a)
    vo_d = dur(vo_wav)
    # 留足 0.25s 前置 + 0.55s 收尾，画面不够长时温和定格最后一帧，绝不切掉半句话
    target_d = max(raw_d, vo_d + 0.85)
    pad_d = max(0.0, target_d - raw_d)
    tpad = f',tpad=stop_mode=clone:stop_duration={pad_d:.3f}' if pad_d > 0.02 else ''
    # 顶部菜单栏轻微打模糊（不暴露状态栏图标）；底部字幕卡顺滑淡入淡出
    fc = (
        f'[0:v]scale={W}:{H}:force_original_aspect_ratio=decrease,'
        f'pad={W}:{H}:(ow-iw)/2:(oh-ih)/2:color=#0e0b19,setsar=1{tpad},trim=0:{target_d:.3f},setpts=PTS-STARTPTS[v];'
        f'[v]split[base][top];[top]crop={W}:32:0:0,boxblur=luma_radius=12:luma_power=2:chroma_radius=6:chroma_power=2[mb];'
        f'[base][mb]overlay=0:0[v2];'
        f'[1:v]format=rgba,fade=in:st=0.25:d=0.35:alpha=1,fade=out:st={max(0.7, target_d - 0.5):.2f}:d=0.35:alpha=1[c];'
        f'[v2][c]overlay=0:0:shortest=1[vout];'
        f'[2:a]adelay=250|250,apad=whole_dur={target_d:.3f},atrim=0:{target_d:.3f}[aout]'
    )
    sh('ffmpeg', '-v', 'error', '-y',
       '-ss', f'{a:.2f}', '-t', f'{raw_d:.2f}', '-i', src,
       '-loop', '1', '-t', f'{target_d:.2f}', '-i', str(cap),
       '-i', str(vo_wav),
       '-filter_complex', fc,
       '-map', '[vout]', '-map', '[aout]',
       '-r', str(FPS), '-pix_fmt', 'yuv420p', '-c:v', 'libx264', '-crf', '18', '-preset', 'medium',
       '-c:a', 'aac', '-b:a', '160k', '-ar', '48000', '-ac', '2', str(p))
    clips.append(p)
    print(f'  ✓ {i+1:02d} {title}: 画面 {raw_d:.1f}s / 旁白 {vo_d:.1f}s → 成品 {target_d:.1f}s')

make_still_clip('99-outro', outro_png, outro_wav, 5.8)

# 4) 音视频同步淡入淡出拼接 + 极轻柔温暖氛围铺底（不抢人声，淡入淡出）
ins, vfc, afc = [], [], []
for p in clips:
    ins += ['-i', str(p)]
vlast, alast, off = '0:v', '0:a', 0.0
for i in range(1, len(clips)):
    off += dur(clips[i - 1]) - XF
    vlab, alab = f'vx{i}', f'ax{i}'
    vfc.append(f'[{vlast}][{i}:v]xfade=transition=fade:duration={XF}:offset={off:.3f}[{vlab}]')
    afc.append(f'[{alast}][{i}:a]acrossfade=d={XF}:c1=tri:c2=tri[{alab}]')
    vlast, alast = vlab, alab

total_est = sum(dur(p) for p in clips) - XF * (len(clips) - 1)
# 轻柔的 Cmaj9 暖色氛围合成铺底（低通滤波 + 极低音量 0.032，只烘托科技质感，完全不盖人声）
bgm_expr = (
    '0.35*sin(2*PI*130.81*t)+0.25*sin(2*PI*196.00*t)+0.20*sin(2*PI*246.94*t)+'
    '0.15*sin(2*PI*293.66*t)+0.12*sin(2*PI*329.63*t)*(0.6+0.4*sin(2*PI*0.18*t))'
)
afc.append(
    f'aevalsrc=\'{bgm_expr}\':s=48000:c=stereo:d={total_est + 1.0:.2f},'
    f'lowpass=f=680,volume=0.032,afade=t=in:st=0:d=1.8,afade=t=out:st={max(1.0, total_est - 2.2):.2f}:d=2.2[bgm]'
)
afc.append(f'[{alast}][bgm]amix=inputs=2:duration=first:dropout_transition=2,alimiter=limit=0.95[aout]')

mp4 = root / 'dist' / 'Weft-介绍.mp4'
mp4.parent.mkdir(exist_ok=True)
sh('ffmpeg', '-v', 'error', '-y', *ins,
   '-filter_complex', ';'.join(vfc + afc),
   '-map', f'[{vlast}]', '-map', '[aout]',
   '-r', str(FPS), '-pix_fmt', 'yuv420p', '-c:v', 'libx264', '-crf', '20', '-preset', 'slow',
   '-c:a', 'aac', '-b:a', '192k', '-ar', '48000', '-ac', '2',
   '-movflags', '+faststart', str(mp4))
print(f'✓ 宣传讲解视频：{mp4}（{dur(mp4):.1f} 秒，{mp4.stat().st_size / 1e6:.1f} MB）')

# 5) README 用的无声精选 GIF：960 宽、11 帧、1.85 倍速，控制在 ~5–7MB 以内，GitHub 首页秒开
gif = root / 'assets' / 'demo.gif'
pal = out_dir / 'palette.png'
vf = 'setpts=PTS/1.85,fps=11,scale=960:-1:flags=lanczos'
sh('ffmpeg', '-v', 'error', '-y', '-i', str(mp4), '-vf', f'{vf},palettegen=max_colors=144:stats_mode=diff', str(pal))
sh('ffmpeg', '-v', 'error', '-y', '-i', str(mp4), '-i', str(pal),
   '-lavfi', f'{vf}[x];[x][1:v]paletteuse=dither=bayer:bayer_scale=4:diff_mode=rectangle', str(gif))
print(f'✓ README 预览动图：{gif}（{gif.stat().st_size / 1e6:.1f} MB）')
