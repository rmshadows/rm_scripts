#!/usr/bin/env bash
# 开机自启动用现成工具，不自己解析 .desktop、也不自己改 systemd。
#
# 图形（推荐一个就够）:
#   Stacer  https://github.com/QuentiumYT/Stacer
#     Startup Apps：XDG 自启动。用户级 ~/.config/autostart，系统级 /etc/xdg/autostart
#     Services：systemd 服务的启用/停用（用户级和系统级）
#     原仓库 oguzhaninan/Stacer 已经不维护，用上面这个 fork。
#     Debian 13 仓库里往往没有新版，去 GitHub Releases 下 .deb。
#   只改当前用户、而且是 GNOME：gnome-session-properties
#   XFCE：xfce4-session-settings → 应用程序自启动
#
# 命令行（改 systemd 用这个，不必再包一层）:
#   systemctl --user enable|disable 单元名
#   sudo systemctl enable|disable 单元名
#   systemd-analyze blame          看谁拖慢开机
#
# 上面这些都没有「打开所在文件夹」。目录是固定的，本脚本只负责打开。
set -u

USER_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/autostart"
SYS_DIR="/etc/xdg/autostart"

log()  { echo "[+] $*"; }
warn() { echo "[!] $*" >&2; }
die()  { echo "[x] $*" >&2; exit 1; }

usage() {
  cat <<EOF
用法: $(basename "$0") [--open-user|--open-system|--stacer|--help]

  （无参数）     菜单：打开文件夹，或启动 Stacer
  --open-user    打开用户级自启动目录
  --open-system  打开系统级自启动目录
  --stacer       启动 Stacer（没装就只打印安装地址）
  --help

管理、勾选、停用都在 Stacer 里做。本脚本不改任何自启动项。
EOF
}

open_dir() {
  local dir="$1"
  [[ -d "$dir" ]] || die "目录不存在: $dir"
  if [[ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]] && command -v xdg-open >/dev/null 2>&1; then
    xdg-open "$dir" >/dev/null 2>&1 &
    log "已打开: $dir"
  else
    log "没有图形会话，目录在: $dir"
  fi
}

launch_stacer() {
  if command -v stacer >/dev/null 2>&1; then
    log "启动 Stacer。Startup Apps 管桌面自启动，Services 管 systemd。"
    exec stacer
  fi
  cat <<EOF
[!] 没找到 stacer。

装维护中的 fork（不要用已经停更的 oguzhaninan/Stacer）:
  https://github.com/QuentiumYT/Stacer/releases

Debian/Ubuntu 下好 .deb 之后:
  sudo apt install ./stacer_*.deb
  stacer

临时不装也可以:
  用户级目录  $USER_DIR
  系统级目录  $SYS_DIR
  GNOME 已有  gnome-session-properties
  XFCE 已有   xfce4-session-settings
  systemd     systemctl --user    或  sudo systemctl
EOF
}

menu() {
  local choice
  while true; do
    echo
    echo "开机自启动"
    echo "  1  打开用户级文件夹   $USER_DIR"
    echo "  2  打开系统级文件夹   $SYS_DIR"
    echo "  3  启动 Stacer（在里面改开关）"
    echo "  q  退出"
    read -r -p "选择: " choice
    case "$choice" in
      1) open_dir "$USER_DIR" ;;
      2) open_dir "$SYS_DIR" ;;
      3) launch_stacer ;;
      q|Q) exit 0 ;;
      *) warn "无效选择" ;;
    esac
  done
}

case "${1:---menu}" in
  --menu|menu|--apply|apply) menu ;;
  --open-user) open_dir "$USER_DIR" ;;
  --open-system) open_dir "$SYS_DIR" ;;
  --stacer) launch_stacer ;;
  --status|status)
    echo "用户级: $USER_DIR"
    echo "系统级: $SYS_DIR"
    if command -v stacer >/dev/null 2>&1; then
      echo "stacer: $(command -v stacer)"
    else
      echo "stacer: 未安装"
    fi
    ;;
  -h|--help|help) usage ;;
  *) die "未知参数: $1（见 --help）" ;;
esac
