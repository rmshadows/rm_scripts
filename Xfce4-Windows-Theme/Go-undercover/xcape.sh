#!/bin/bash
# 单击 Win 的开关已挪到各桌面通用的控制器。
# 这里只是转过去，避免旧路径失效。
HERE=$(cd "$(dirname "$0")" && pwd)
TOOL="${HERE}/../../systweak/xcape.sh"
if [[ ! -f "$TOOL" ]]; then
	echo "控制器在仓库的 systweak/xcape.sh。当前旁边没有这个文件。" >&2
	exit 1
fi
exec bash "$TOOL" "$@"
