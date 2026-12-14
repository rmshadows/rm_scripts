#!/usr/bin/env bash
# 一键部署 Shorewall（配置来自 Debian_GNOME_Init/8/SW_CONF）
# 默认：安装软件包 + 写入配置 + shorewall check；**不**自动 start/enable（防锁死）
# 可选：--start 检查通过后启动并开机自启
#
# 开发时直接改同目录 shorewall/SW_CONF/，不必再打包。
# tar.gz 只是旧的兜底，目录存在时不会用它。
#
# 用法:
#   sudo ./setup-shorewall.sh
#   sudo ./setup-shorewall.sh --start
#   sudo ./setup-shorewall.sh --undo
#   sudo ./setup-shorewall.sh --status
#   sudo ./setup-shorewall.sh --check
set -euo pipefail

NAME="setup-shorewall"
BACKUP_DIR="${SYSTWEAK_BACKUP:-$HOME/.systweak-backup}/${NAME}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ETC_SW="${SHOREWALL_ETC:-/etc/shorewall}"
DO_START=0
TEST_MODE=0
SNAP_STAMP=""

if [[ "${SHOREWALL_TEST:-}" == 1 ]]; then
  TEST_MODE=1
  if [[ -z "${SHOREWALL_ETC:-}" ]]; then
    echo "[x] 测试模式必须设置 SHOREWALL_ETC" >&2
    exit 1
  fi
  case "$ETC_SW" in
    /etc|/etc/*) echo "[x] 测试模式不能写 /etc（当前: $ETC_SW）" >&2; exit 1 ;;
  esac
  case "$BACKUP_DIR" in
    /etc|/etc/*) echo "[x] 测试模式不能把备份写进 /etc" >&2; exit 1 ;;
  esac
fi

log() { echo "[+] $*"; }
warn() { echo "[!] $*" >&2; }
die() { echo "[x] $*" >&2; exit 1; }

if [[ "$TEST_MODE" -ne 1 && $EUID -ne 0 ]]; then
  die "请用 root/sudo 运行"
fi
case "$ETC_SW" in
  /|/etc|/usr|/home|"") die "拒绝写入 $ETC_SW" ;;
esac
if [[ "$TEST_MODE" -ne 1 && "$ETC_SW" != /etc/shorewall ]]; then
  die "正式部署只能写 /etc/shorewall（当前: $ETC_SW）"
fi

find_bundle() {
  # 返回可用的配置源：目录路径，或解压后的目录
  local candidates=(
    "${SYSTWEAK_SHOREWALL_CONF:-}"
    "$SCRIPT_DIR/shorewall/SW_CONF"
    "$SCRIPT_DIR/SW_CONF"
  )
  local c
  for c in "${candidates[@]}"; do
    [[ -n "$c" && -d "$c" && -f "$c/shorewall.conf" ]] && { echo "$c"; return 0; }
  done

  local tars=(
    "$SCRIPT_DIR/shorewall/SW_CONF.tar.gz"
    "$SCRIPT_DIR/SW_CONF.tar.gz"
    "$SCRIPT_DIR/shorewall-SW_CONF.tar.gz"
  )
  local t extract
  for t in "${tars[@]}"; do
    [[ -f "$t" ]] || continue
    extract="$(mktemp -d /tmp/systweak-sw-XXXXXX)"
    tar -xzf "$t" -C "$extract"
    if [[ -f "$extract/SW_CONF/shorewall.conf" ]]; then
      echo "$extract/SW_CONF"
      echo "$extract" >"$BACKUP_DIR/.extract_tmpdir"
      return 0
    fi
    if [[ -f "$extract/shorewall.conf" ]]; then
      echo "$extract"
      echo "$extract" >"$BACKUP_DIR/.extract_tmpdir"
      return 0
    fi
    rm -rf "$extract"
  done
  return 1
}

cleanup_extract() {
  if [[ -f "$BACKUP_DIR/.extract_tmpdir" ]]; then
    rm -rf "$(cat "$BACKUP_DIR/.extract_tmpdir")"
    rm -f "$BACKUP_DIR/.extract_tmpdir"
  fi
}

# 每次部署都整份快照。不把已有 backups/ 再套一层，避免一次比一次大。
# 快照在 $BACKUP_DIR/<时间戳>/，部署完成后再抄一份到 $ETC_SW/backups/<时间戳>/。
snapshot_etc() {
  SNAP_STAMP=""
  mkdir -p "$BACKUP_DIR"
  if [[ "$TEST_MODE" -ne 1 ]]; then
    if systemctl is-enabled shorewall >/dev/null 2>&1; then
      echo "enabled" >"$BACKUP_DIR/service.enabled.prev"
    else
      echo "disabled" >"$BACKUP_DIR/service.enabled.prev"
    fi
  fi
  if [[ ! -d "$ETC_SW" ]]; then
    touch "$BACKUP_DIR/etc-shorewall.missing"
    log "原先无 $ETC_SW"
    return 0
  fi
  local stamp stage item
  stamp="$(date +%Y%m%d-%H%M%S)"
  stage="$(mktemp -d "${TMPDIR:-/tmp}/systweak-sw-snap-XXXXXX")"
  shopt -s dotglob nullglob
  for item in "$ETC_SW"/*; do
    [[ "$(basename "$item")" == backups ]] && continue
    cp -a "$item" "$stage/"
  done
  shopt -u dotglob nullglob
  if [[ -z "$(ls -A "$stage")" ]]; then
    rm -rf "$stage"
    log "$ETC_SW 里没有需要备份的文件"
    return 0
  fi
  rm -rf "${BACKUP_DIR:?}/$stamp"
  mv "$stage" "$BACKUP_DIR/$stamp"
  echo "$stamp" >"$BACKUP_DIR/last-stamp"
  SNAP_STAMP="$stamp"
  log "已备份 $ETC_SW -> $BACKUP_DIR/$stamp"
}

# 部署前先挪走旧的 backups/，拷完新配置再放回去，并加上这一次的快照。
hold_backups() {
  HELD_BACKUPS=""
  [[ -d "$ETC_SW/backups" ]] || return 0
  HELD_BACKUPS="$(mktemp -d "${TMPDIR:-/tmp}/systweak-sw-hold-XXXXXX")"
  mv "$ETC_SW/backups" "$HELD_BACKUPS/backups"
}

restore_held_backups() {
  mkdir -p "$ETC_SW/backups"
  if [[ -n "${HELD_BACKUPS:-}" && -d "$HELD_BACKUPS/backups" ]]; then
    cp -a "$HELD_BACKUPS/backups"/. "$ETC_SW/backups/"
    rm -rf "$HELD_BACKUPS"
    HELD_BACKUPS=""
  fi
  if [[ -n "${SNAP_STAMP:-}" && -d "$BACKUP_DIR/$SNAP_STAMP" ]]; then
    rm -rf "${ETC_SW:?}/backups/${SNAP_STAMP:?}"
    cp -a "$BACKUP_DIR/$SNAP_STAMP" "$ETC_SW/backups/$SNAP_STAMP"
    log "同一份备份也在 $ETC_SW/backups/$SNAP_STAMP"
  fi
}

cmd_status() {
  echo "备份: $BACKUP_DIR"
  [[ "$TEST_MODE" -eq 1 ]] && echo "模式: 测试（不写 /etc，不改路由，不启动服务）"
  command -v shorewall >/dev/null && echo "shorewall: $(command -v shorewall)" || echo "shorewall: 未安装"
  if [[ -d "$ETC_SW" ]]; then
    echo "配置目录: $ETC_SW"
    [[ -f "$ETC_SW/shorewall.conf" ]] && grep -E '^STARTUP_ENABLED=' "$ETC_SW/shorewall.conf" || true
    if [[ -d "$ETC_SW/backups" ]]; then
      echo "时间戳备份:"
      ls -1 "$ETC_SW/backups"
    fi
  else
    echo "配置目录: 无"
  fi
  if [[ "$TEST_MODE" -eq 1 ]]; then
    return 0
  fi
  systemctl is-enabled shorewall 2>/dev/null || echo "service: not enabled / absent"
  systemctl is-active shorewall 2>/dev/null || echo "service: inactive / absent"
}

cmd_check() {
  command -v shorewall >/dev/null || die "未安装 shorewall"
  shorewall check
}

cmd_apply() {
  mkdir -p "$BACKUP_DIR"
  local src
  src="$(find_bundle)" || die "找不到 SW_CONF。请把 shorewall/SW_CONF 或 SW_CONF.tar.gz 放在脚本旁（见 --help）"
  log "使用配置源: $src"

  if [[ "$TEST_MODE" -eq 1 ]]; then
    log "测试模式：不安装软件包，不调用 shorewall。"
  elif ! command -v shorewall >/dev/null 2>&1; then
    log "安装 shorewall..."
    apt-get update -y
    DEBIAN_FRONTEND=noninteractive apt-get install -y shorewall
    echo "installed=1" >"$BACKUP_DIR/pkgs.env"
  fi

  snapshot_etc
  hold_backups
  mkdir -p "$ETC_SW"
  # 清空后拷入（不依赖 rsync）。backups 已挪走。
  find "$ETC_SW" -mindepth 1 -maxdepth 1 -exec rm -rf {} +
  cp -a "$src"/. "$ETC_SW"/
  mkdir -p "$ETC_SW/log"
  [[ -f "$ETC_SW/setup_rules.sh" ]] && chmod +x "$ETC_SW/setup_rules.sh"
  [[ -f "$ETC_SW/three-nic/policy-route.sh" ]] && chmod +x "$ETC_SW/three-nic/policy-route.sh"
  restore_held_backups

  if [[ "$TEST_MODE" -eq 1 ]]; then
    log "测试模式：跳过 shorewall check，不启动。"
  else
    log "运行 shorewall check..."
    if ! shorewall check; then
      cleanup_extract
      die "shorewall check 失败。配置已写入但未启动。可 --undo 还原。"
    fi
    log "check 通过。"

    if [[ "$DO_START" -eq 1 ]]; then
      warn "即将 start + enable shorewall（错误规则可能导致断网，请确认本机可操作）"
      shorewall start
      systemctl enable shorewall
      log "已 start 并 enable"
    else
      warn "为安全起见未自动启动。确认 interfaces/rules 后执行："
      warn "  sudo shorewall start && sudo systemctl enable shorewall"
      warn "或重新运行: sudo $0 --start"
      warn "切换规则集可用: sudo $ETC_SW/setup_rules.sh"
    fi
  fi

  cleanup_extract
  echo "applied=$(date -Iseconds)" >"$BACKUP_DIR/state.env"
  cmd_status
}

cmd_undo() {
  [[ -d "$BACKUP_DIR" ]] || die "无备份目录"
  if [[ "$TEST_MODE" -ne 1 ]]; then
    if systemctl is-active shorewall >/dev/null 2>&1; then
      shorewall stop || true
    fi
    if [[ -f "$BACKUP_DIR/service.enabled.prev" ]]; then
      if [[ "$(cat "$BACKUP_DIR/service.enabled.prev")" != "enabled" ]]; then
        systemctl disable shorewall 2>/dev/null || true
      fi
    else
      systemctl disable shorewall 2>/dev/null || true
    fi
  fi

  local stamp=""
  if [[ -f "$BACKUP_DIR/last-stamp" ]]; then
    stamp="$(tr -d '[:space:]' <"$BACKUP_DIR/last-stamp")"
  fi
  if [[ -n "$stamp" && -d "$BACKUP_DIR/$stamp" ]]; then
    hold_backups
    rm -rf "${ETC_SW:?}"
    mkdir -p "$ETC_SW"
    cp -a "$BACKUP_DIR/$stamp"/. "$ETC_SW"/
    restore_held_backups
    log "已按时间戳还原 $ETC_SW <- $BACKUP_DIR/$stamp"
  elif [[ -f "$BACKUP_DIR/etc-shorewall.tar.gz" ]]; then
    [[ "$TEST_MODE" -eq 1 ]] && die "测试模式不使用会解到 / 的旧 tar 备份"
    rm -rf "${ETC_SW:?}"
    tar -xzf "$BACKUP_DIR/etc-shorewall.tar.gz" -C /
    log "已从旧的 tar 备份还原 /etc/shorewall"
  elif [[ -f "$BACKUP_DIR/etc-shorewall.missing" ]]; then
    rm -rf "${ETC_SW:?}"
    log "原先无配置目录，已删除 $ETC_SW"
  else
    die "无 $ETC_SW 备份"
  fi
  [[ -f "$BACKUP_DIR/pkgs.env" ]] && warn "shorewall 软件包未卸载"
  cmd_status
}

usage() {
  cat <<EOF
用法: sudo $0 [--apply|--start|--check|--undo|--status]

  --apply   安装(按需)+部署 SW_CONF + check（默认，不启动）
  --start   同 apply，且 check 通过后 start+enable
  --check   仅 shorewall check
  --undo    停止服务并还原最近一次部署前的 /etc/shorewall

每次部署都会把当时的 /etc/shorewall 整份复制到：
  /etc/shorewall/backups/<时间戳>/
  以及 $BACKUP_DIR/<时间戳>/（给 --undo 用）

配置查找顺序（目录优先，不必再打包）:
  \$SYSTWEAK_SHOREWALL_CONF
  $SCRIPT_DIR/shorewall/SW_CONF/
  $SCRIPT_DIR/SW_CONF/
  上述都不存在时才看 SW_CONF.tar.gz

三网卡分流在 shorewall/SW_CONF/three-nic/，不会自动启用。
这不是本机要用的配置。SHOREWALL_TEST=1 时只能写临时目录，不能写 /etc。
EOF
}

case "${1:---apply}" in
  --apply|apply) cmd_apply ;;
  --start|start)
    DO_START=1
    cmd_apply
    ;;
  --check|check) cmd_check ;;
  --undo|undo) cmd_undo ;;
  --status|status) cmd_status ;;
  -h|--help|help) usage ;;
  *) die "未知参数: $1（见 --help）" ;;
esac
