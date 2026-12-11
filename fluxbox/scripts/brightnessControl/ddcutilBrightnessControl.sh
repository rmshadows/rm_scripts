#!/bin/bash
# 旧入口。转到 brightness.sh，不写方法时按屏幕自动检测。
# 原脚本在同目录 archive/ddcutilBrightnessControl.sh。
exec "$(cd "$(dirname "$0")" && pwd)/brightness.sh" "$@"
