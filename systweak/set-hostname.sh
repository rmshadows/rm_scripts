#!/usr/bin/env bash
# 主机名修改已并进 net/hostdns.sh（窗口和命令行都能改，并且马上生效）。
# 这里保留原来的入口：
#   sudo ./set-hostname.sh --apply 新主机名
#   sudo ./set-hostname.sh 新主机名
#   sudo ./set-hostname.sh --undo
#   sudo ./set-hostname.sh --status
set -euo pipefail

HERE=$(dirname "$(readlink -f "$0")")
target="$HERE/net/hostdns.sh"

die() { echo "[x] $*" >&2; exit 1; }

[[ -f "$target" ]] || die "找不到 $target"
if [[ $# -eq 0 ]]; then
	exec "$target" --status
fi
exec "$target" "$@"
