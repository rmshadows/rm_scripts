#!/bin/bash
# 用一条音频替换视频原声，音频不够长时循环，成品长度默认等于视频。
#
# VIDEO_DURATION 留空：用 ffprobe 读取视频时长。
# 需要固定长度时再写成 01:30:00 或秒数。

VIDEO="1.MP4"
AUDIO="1.mp3"
OUTPUT="Task.MP4"
VIDEO_DURATION=""

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=ffmpeg_progress.sh
source "$SCRIPT_DIR/ffmpeg_progress.sh"

if ! command -v ffmpeg >/dev/null 2>&1 || ! command -v ffprobe >/dev/null 2>&1; then
    echo "错误：需要 ffmpeg 和 ffprobe" >&2
    exit 1
fi
if [[ ! -f "$VIDEO" ]]; then
    echo "错误：找不到视频：$VIDEO" >&2
    exit 1
fi
if [[ ! -f "$AUDIO" ]]; then
    echo "错误：找不到音频：$AUDIO" >&2
    exit 1
fi

if [[ -z "$VIDEO_DURATION" ]]; then
    VIDEO_DURATION=$(ffmpeg_duration "$VIDEO")
    if [[ -z "$VIDEO_DURATION" || "$VIDEO_DURATION" == "0" ]]; then
        echo "错误：读不到视频时长：$VIDEO" >&2
        exit 1
    fi
    echo "视频时长：${VIDEO_DURATION} 秒"
else
    VIDEO_DURATION=$(ffmpeg_parse_time "$VIDEO_DURATION")
fi

ffmpeg_run "$VIDEO_DURATION" "合并音视频" \
    ffmpeg -an -i "$VIDEO" -stream_loop -1 -i "$AUDIO" -c:v copy -t "$VIDEO_DURATION" "$OUTPUT"
