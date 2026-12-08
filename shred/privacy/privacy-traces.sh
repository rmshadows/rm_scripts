#!/usr/bin/env bash
# 隐私清理用 BleachBit，不自己写一套删除逻辑。
#   https://github.com/bleachbit/bleachbit
#   Debian: sudo apt install bleachbit && bleachbit
#
# 打开后自己勾选，先 Preview 再 Delete。上游已经有，别重复造:
#   LibreOffice → 最近文档（只改列表，不会把整个配置删掉）
#   System → Logs / Recent documents / Cache / Trash
#   Thumbnails、Bash → History
#
# 上游没有的，本脚本写成 CleanerML，丢进 BleachBit 的清洁器目录。
# 下次打开左侧多出「办公与打印痕迹」，仍由你勾选:
#   WPS 自动备份
#   LibreOffice 的 backup 目录（和「最近文档」不是一回事）
#   打印机已打印的任务文件、CUPS 日志（这两项要 sudo bleachbit）
#
# 用法:
#   ./privacy-traces.sh            # 装上清洁器并打开 BleachBit
#   sudo ./privacy-traces.sh       # 同时装给 root，便于清 /var/spool/cups
#   ./privacy-traces.sh --status
#   ./privacy-traces.sh --undo     # 只删本脚本放进去的 xml，不删隐私文件
set -u

NAME="privacy-traces"
CLEANER_NAME="systweak-privacy.xml"

log()  { echo "[+] $*"; }
warn() { echo "[!] $*" >&2; }
die()  { echo "[x] $*" >&2; exit 1; }

owner_home() {
  if [[ -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]]; then
    getent passwd "$SUDO_USER" | cut -d: -f6
  else
    printf '%s' "$HOME"
  fi
}

write_cleaner() {
  local dir="$1"
  mkdir -p "$dir"
  cat >"$dir/$CLEANER_NAME" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!-- 补 BleachBit 上游没有的项。日志和最近文档请勾选 BleachBit 自带的 System / LibreOffice / Bash。 -->
<cleaner id="systweak_privacy" os="linux">
  <label>办公与打印痕迹</label>
  <description>WPS 备份、LibreOffice 备份目录、打印机任务。勾选后先预览再删除。</description>
  <option id="wps_backup">
    <label>WPS 自动备份</label>
    <description>~/.local/share/Kingsoft/office6/data/backup 里的文件，不删配置</description>
    <action command="delete" search="walk.files" path="~/.local/share/Kingsoft/office6/data/backup"/>
    <action command="delete" search="walk.files" path="~/.local/share/kingsoft/office6/data/backup"/>
  </option>
  <option id="libreoffice_backup">
    <label>LibreOffice 自动备份</label>
    <description>~/.config/libreoffice/4/user/backup 里的文件，不动注册表</description>
    <action command="delete" search="walk.files" path="~/.config/libreoffice/4/user/backup"/>
  </option>
  <option id="cups_jobs">
    <label>打印机已打印文件</label>
    <description>要 root。只删 /var/spool/cups 里的任务文件，不删目录</description>
    <action command="delete" search="glob" path="/var/spool/cups/c*"/>
    <action command="delete" search="glob" path="/var/spool/cups/d*"/>
    <action command="delete" search="walk.files" path="/var/spool/cups/tmp"/>
  </option>
  <option id="cups_logs">
    <label>打印机日志</label>
    <description>要 root。/var/log/cups</description>
    <action command="delete" search="glob" path="/var/log/cups/*"/>
  </option>
</cleaner>
EOF
  log "已写入 $dir/$CLEANER_NAME"
}

install_cleaners() {
  local home
  home="$(owner_home)"
  [[ -n "$home" ]] || die "找不到家目录"
  write_cleaner "$home/.config/bleachbit/cleaners"
  if [[ "${EUID:-$(id -u)}" -eq 0 ]]; then
    write_cleaner /root/.config/bleachbit/cleaners
  else
    warn "打印机队列在 /var/spool/cups，普通用户删不掉。"
    warn "需要时再执行: sudo $0 && sudo bleachbit"
  fi
}

remove_cleaners() {
  local home f removed=0
  home="$(owner_home)"
  for f in "$home/.config/bleachbit/cleaners/$CLEANER_NAME" /root/.config/bleachbit/cleaners/$CLEANER_NAME; do
    if [[ -f "$f" ]]; then
      rm -f "$f"
      log "已去掉 $f"
      removed=1
    fi
  done
  [[ "$removed" -eq 1 ]] || log "没有本脚本装过的清洁器"
}

cmd_status() {
  local home
  home="$(owner_home)"
  if command -v bleachbit >/dev/null 2>&1; then
    echo "bleachbit: $(command -v bleachbit)"
  else
    echo "bleachbit: 未安装（sudo apt install bleachbit）"
  fi
  if [[ -f "$home/.config/bleachbit/cleaners/$CLEANER_NAME" ]]; then
    echo "用户清洁器: $home/.config/bleachbit/cleaners/$CLEANER_NAME"
  else
    echo "用户清洁器: 还没装，运行本脚本一次"
  fi
  if [[ -f /root/.config/bleachbit/cleaners/$CLEANER_NAME ]]; then
    echo "root 清洁器: 已装（sudo bleachbit 能看到打印机两项）"
  else
    echo "root 清洁器: 未装"
  fi
}

launch() {
  install_cleaners
  echo
  echo "BleachBit 里勾选「办公与打印痕迹」里你要的项。"
  echo "日志、最近使用、缩略图、LibreOffice 最近文档，用它自带的项，不在这个文件里。"
  if ! command -v bleachbit >/dev/null 2>&1; then
    die "还没装 BleachBit: sudo apt install bleachbit"
  fi
  if [[ "${EUID:-$(id -u)}" -eq 0 ]]; then
    log "当前是 root，直接打开 sudo 这份，才能清打印机文件。"
    exec bleachbit
  fi
  if [[ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]]; then
    exec bleachbit
  fi
  log "没有图形会话。装好清洁器了，到桌面再运行 bleachbit。"
}

usage() {
  cat <<EOF
用法: $(basename "$0") [--status|--undo|--help]

清理程序是 BleachBit（https://github.com/bleachbit/bleachbit）。
本脚本只补它没有的 WPS 备份、LibreOffice backup 目录、打印机任务/日志。
勾选和删除都在 BleachBit 里做。
EOF
}

case "${1:---apply}" in
  --apply|apply) launch ;;
  --status|status) cmd_status ;;
  --undo|undo) remove_cleaners ;;
  -h|--help|help) usage ;;
  *) die "未知参数: $1（见 --help）" ;;
esac
