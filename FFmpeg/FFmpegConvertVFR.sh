#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=ffmpeg_progress.sh
source "$SCRIPT_DIR/ffmpeg_progress.sh"

INPUT="${1:-1.MP4}"
OUTPUT="${INPUT%.*}_EDIT_30fps_CFR_HEVC.mp4"

duration=$(ffmpeg_duration "$INPUT")
ffmpeg_run "$duration" "转固定帧率" \
  ffmpeg -y \
  -vaapi_device /dev/dri/renderD128 \
  -i "$INPUT" \
  -vf "fps=30,format=nv12,hwupload" \
  -fps_mode cfr \
  -c:v hevc_vaapi \
  -qp 28 \
  -c:a aac \
  -b:a 128k \
  "$OUTPUT"
