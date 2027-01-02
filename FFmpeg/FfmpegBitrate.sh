#!/bin/bash
# 码率
BR="270k"
# 输入文件名
V_FILE="1.MP4"
# 输出文件名
OUTPUT_NAME="BOUT1.MP4"

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=ffmpeg_progress.sh
source "$SCRIPT_DIR/ffmpeg_progress.sh"

duration=$(ffmpeg_duration "$V_FILE")
ffmpeg_run "$duration" "改码率" ffmpeg -i "$V_FILE" -b:v "$BR" "$OUTPUT_NAME"
