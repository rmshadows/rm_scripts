#!/bin/bash
# 倍速
V_SPEED=5
# 输入文件名
V_FILE="1.MP4"
# 输出文件名
OUTPUT_NAME="OUT1.MP4"

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=ffmpeg_progress.sh
source "$SCRIPT_DIR/ffmpeg_progress.sh"

VS=$(awk -v s="$V_SPEED" 'BEGIN { printf "%.3f", 1 / s }')
AS=$(awk -v s="$V_SPEED" 'BEGIN { printf "%.3f", s / 1 }')

in_dur=$(ffmpeg_duration "$V_FILE")
duration=$(awk -v d="$in_dur" -v s="$V_SPEED" 'BEGIN { if (s + 0 <= 0) print 0; else printf "%.3f", d / s }')

ffmpeg_run "$duration" "倍速" \
    ffmpeg -i "$V_FILE" -filter_complex "[0:v]setpts=${VS}*PTS[v];[0:a]atempo=${AS}[a]" -map "[v]" -map "[a]" "$OUTPUT_NAME"
