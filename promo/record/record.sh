#!/bin/zsh
# 录 Weft v1.0 介绍视频的原始素材：
# 开轻柔毛玻璃演示模式（能认出各软件轮廓但不露文字细节），用 weft ctl 按分镜驱动真实 Weft，录制外接大屏。
# 用法：promo/record/record.sh [外接屏在 ctl 里的序号，默认 1]
# 产出：promo/record/raw/ext.mov、marks.txt（每一步开始的秒数，供 edit.py 剪辑、配音与加字幕）
set -uo pipefail
cd "$(dirname "$0")"
W=~/Applications/Weft.app/Contents/MacOS/Weft
D=${1:-1}                       # 外接屏在 weft ctl 里的序号（0 起）
RAW=raw; rm -rf $RAW; mkdir -p $RAW
c() { $W ctl "$@"; }
now() { python3 -c 'import time;print(time.time())'; }

# 外接屏的范围（CG 坐标），鼠标放到它上面：版式盘、切换器、命令栏都弹在鼠标所在屏
read EX EY EW EH <<< $($W displays | awk -F'\t' -v n=$((D+1)) 'NR==n+1 { gsub(/[(),]/," ",$3); split($3,a," "); print a[1], a[2], a[3], a[4] }')
CX=$(( EX + EW / 2 )); CY=$(( EY + EH / 2 ))
echo "录制目标屏 #$D：$EX $EY ${EW}x$EH，中心 $CX,$CY"

# 挑 6 个风格各异的真实 App 窗口（浏览器、聊天、终端、编辑器、日历等，视觉辨识度高）
typeset -a IDS
for app in "Google Chrome" "Haven" "Ghostty" "Orca" "ChatGPT" "Telegram" "Tabby" "日历" "钉钉" "企业微信" "Brave Browser"; do
  id=$($W list 2>/dev/null | grep -E "^[0-9]+ +$app " | head -1 | awk '{print $1}')
  [[ -n $id ]] && IDS+=$id
done
echo "选用的演示窗口（${#IDS} 个）：${IDS[*]}"
(( ${#IDS} >= 4 )) || { echo "可用窗口不够 4 个"; exit 1; }
# 兜底补齐下标（至少 4 个窗口即可跑满所有分镜）
ID1=$IDS[1]; ID2=$IDS[2]; ID3=$IDS[3]; ID4=$IDS[4]
ID5=${IDS[5]:-$ID2}; ID6=${IDS[6]:-$ID3}

trap 'c look auto; c demo off; c hide' EXIT INT TERM
c demo on; c hide
c look auto
c hover $CX $CY; sleep 3.2   # 等每个窗口的轻柔毛玻璃截图到位

# 录目标屏（screencapture -D 为 1-based 显示器序号）
SC_D=$(( D + 1 ))
LEN=${LEN:-74}
screencapture -v -C -V $LEN -D $SC_D $RAW/ext.mov &
SC_PID=$!
T0=$(now); sleep 1.2
mark() { printf '%.2f\t%s\n' $(( $(now) - T0 )) "$1" >> $RAW/marks.txt; }

# 1. 舞台模式与极速分屏（~11s）
mark "舞台模式"
c hover $CX $CY; c stagekey; sleep 2.0
c layoutkey 3; sleep 1.4
c assign $D 0 $ID1; c assign $D 1 $ID2; c assign $D 2 $ID3; sleep 0.4; c hide; sleep 2.2
c layout quad $D; sleep 0.4; c assign $D 3 $ID4; sleep 0.3; c hide; sleep 2.2
c layout split $D; sleep 0.4; c hide; sleep 2.0

# 2. 叠放与立体翻看（~9.5s）
mark "叠放"
c stack $D 0 $ID5; sleep 1.4
c stack $D 0 $ID6; sleep 1.4
c fan $D 0 1; sleep 1.6; c fan $D 0 2; sleep 1.6; c wheelend; sleep 2.0

# 3. 每块屏独立切场景（~11s）
mark "切场景"
c scenes $D; sleep 1.8; c scenes-move 1; sleep 0.9; c scenes-move 1; sleep 0.9; c scenes-apply; sleep 0.4; c hide; sleep 2.0
c peek $D 1; sleep 1.4; c peek-end; sleep 2.0
c peek $D -1; sleep 1.4; c peek-end; sleep 2.0

# 4. 统一命令栏与按窗口切换（~9.5s）
mark "命令栏"
c hover $CX $CY; c hub; sleep 3.2; c hide; sleep 0.6
c quick 1; sleep 1.3; c quick 1; sleep 1.3; c quick-end; c hide; sleep 1.6

# 5. 原生 GPU 氛围幕布与穿透动效（~12.5s）
mark "氛围幕布"
c layout split $D; sleep 0.4; c hide
c look cyber; sleep 0.6
for k in 1 2 3 4 5 6; do c pulse; sleep 0.45; done
sleep 0.9
c look meteor; sleep 0.5
c pulse; sleep 1.3; c pulse; sleep 1.8
c look firefly; sleep 2.6
c look auto; sleep 0.6

# 6. 场景工坊与 AI 整理（~8.5s）
mark "场景工坊"
c studio; sleep 7.2; c studio-hide; sleep 1.2

mark "结束"
wait $SC_PID
c look auto; c demo off; c hide
echo "录好了：$(pwd)/$RAW"
cat $RAW/marks.txt
