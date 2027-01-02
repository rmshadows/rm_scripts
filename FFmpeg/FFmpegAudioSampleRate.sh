#!/bin/bash
# 音频重新采样率
INPUT_FILE="1.MP4"
AR="44100"

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=ffmpeg_progress.sh
source "$SCRIPT_DIR/ffmpeg_progress.sh"

duration=$(ffmpeg_duration "$INPUT_FILE")
ffmpeg_run "$duration" "改采样率" \
    ffmpeg -i "$INPUT_FILE" -ac 1 -ar "$AR" -vcodec copy AR.MP4
