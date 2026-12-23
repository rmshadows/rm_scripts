#!/bin/bash
# 在自己的电脑上生成一次性挂载脚本和 U 盘密钥文件。不要在第三方环境运行本文件。
# 本目录只放生成器，可以单独存放。旁边没有 VeraCrypt 时只警告，询问是否继续。
# 生成出的脚本怎样找到 VeraCrypt，写在 config.sh 的 veraRel。
# 这台电脑需要 python3 和 gcc。第三方机器不需要 python。
#   ./mk-once.sh                 询问生成几组，文件写到本目录的 output
#   ./mk-once.sh -2              生成 2 组，每组一个临时口令和一对文件
#   ./mk-once.sh --days 7        7 天后过期（覆盖 expireDays）
#   ./mk-once.sh --comments      生成的脚本保留注释。默认去掉注释。
#   ./mk-once.sh -2 /未加密分区/目录
# 每组是 once-*.sh 和 once-key-*。默认写到 output。把 once-key-* 剪到 U 盘。

HERE="$(cd "$(dirname "$0")" && pwd)"
CALLER="$(pwd)"
cd "$HERE" || exit 1
need_install=()
command -v python3 >/dev/null 2>&1 || need_install+=(python3)
command -v gcc >/dev/null 2>&1 || need_install+=(gcc)
if [ "${#need_install[@]}" -gt 0 ]; then
  echo "缺少工具，正在安装。" >&2
  if command -v apt-get >/dev/null 2>&1; then
    if [ "$(id -u)" -eq 0 ]; then
      apt-get install -y "${need_install[@]}" >/dev/null || true
    elif command -v sudo >/dev/null 2>&1; then
      sudo apt-get install -y "${need_install[@]}" >/dev/null || true
    fi
  fi
fi
miss=""
command -v python3 >/dev/null 2>&1 || miss="$miss 没有python3"
command -v gcc >/dev/null 2>&1 || miss="$miss 没有gcc"
if [ -n "$miss" ]; then
  echo "环境缺陷:$miss。" >&2
  exit 1
fi
exec python3 ./mk-once.py --caller "$CALLER" "$@"
