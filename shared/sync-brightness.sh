#!/bin/bash
# 把 systweak/brightness 抄进 fluxbox/scripts/brightnessControl。
# 亮度逻辑只改 systweak/brightness。完整仓库里 fluxbox/setup/deploy.sh 会先跑本脚本。
# 只拷贝 fluxbox 文件夹时没有 shared/，部署用文件夹里已经抄好的那两份。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC="$ROOT/systweak/brightness"
DST="$ROOT/fluxbox/scripts/brightnessControl"

[[ -f "$SRC/brightness.sh" && -f "$SRC/brightness-setup.sh" ]] || {
	echo "缺少 $SRC 下的亮度脚本" >&2
	exit 1
}

mkdir -p "$DST"
cp -f "$SRC/brightness.sh" "$DST/brightness.sh"
cp -f "$SRC/brightness-setup.sh" "$DST/brightness-setup.sh"
chmod +x "$DST/brightness.sh" "$DST/brightness-setup.sh"
echo "已同步亮度脚本 -> $DST"
