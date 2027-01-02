#!/bin/bash
# http://t.zoukankan.com/yuandaozhe-p-14519296.html

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=ffmpeg_progress.sh
source "$SCRIPT_DIR/ffmpeg_progress.sh"

# 截取时间
t="00:00:04"
# 视频扩展名
vext="mp4"

doFiles(){
    local dir="$1" ext="$2" file fn
    shopt -s nullglob
    for file in "$dir"/*."$ext" "$dir"/*."${ext^^}"; do
        [[ -f "$file" ]] || continue
        fn="$file"
        echo "封面: $(basename "$file")"
        ffmpeg_run 0 "封面" \
            ffmpeg -ss "$t" -i "$fn" "${file}.jpg" -r 1 -frames:v 1 -an -vcodec mjpeg -y
    done
}

doFiles "." "$vext"
