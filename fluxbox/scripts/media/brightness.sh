#!/bin/bash
# 亮度媒体键。和 Ctrl+Super 左右用同一套脚本。
here="$(dirname "$(readlink -f "$0")")"
exec "$here/../brightnessControl/brightness.sh" "${1:-}"
