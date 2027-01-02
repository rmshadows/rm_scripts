#!/bin/bash

extn="MTS"

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=ffmpeg_progress.sh
source "$SCRIPT_DIR/ffmpeg_progress.sh"

shopt -s nullglob
for f in *."$extn"; do
  duration=$(ffmpeg_duration "$f")
  ffmpeg_run "$duration" "转 MP4 $(basename "$f")" \
    ffmpeg -i "$f" -q 0 "${f%.*}.MP4"
done
