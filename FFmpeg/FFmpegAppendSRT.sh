#!/bin/bash
# 合并字幕
# 参考：链接：https://www.jianshu.com/p/a9b4f95c2d99

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=ffmpeg_progress.sh
source "$SCRIPT_DIR/ffmpeg_progress.sh"

VIDEO="1.MP4"
SRT="1.srt"
OUTPUT="SRT_OUT.MP4"

duration=$(ffmpeg_duration "$VIDEO")

# 内嵌字幕（速度快，但播放器不一定支持）
ffmpeg_run "$duration" "内嵌字幕" \
    ffmpeg -i "$VIDEO" -i "$SRT" -c:s mov_text -c:v copy -c:a copy "$OUTPUT"

# 硬字幕
# ffmpeg -i 1.MP4 -vf subtitles=1.srt:force_style='Fontsize=30\,FontName=FZYBKSJW--GB1-0' SRT_FORCE_OUT.MP4
