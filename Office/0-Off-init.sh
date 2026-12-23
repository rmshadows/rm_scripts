#!/usr/bin/env bash
# Office 安装：apt 系统工具 + 选定一个 Python 环境 + 把右键脚本复制到文件管理器。
#
# 右键是文件管理器用 bash 直接执行的，不读 .bashrc / .zshrc。
# 环境只记在一个地方：~/.config/office/python-venv （一行绝对路径）。
# 终端通过 ~/.python_venv_activate 去读这一行；右键通过 nautilus_env.sh 读同一行。
#
# 用法:
#   ./0-Off-init.sh                  # 交互：确认用脚本自己的 ~/.PythonVenv
#   ./0-Off-init.sh --yes            # 静默：直接用 ~/.PythonVenv
#   ./0-Off-init.sh --status         # 只看会用哪个环境，不改任何文件
#   ./0-Off-init.sh --check          # 依赖没装好就返回非 0，不改文件
#   ./0-Off-init.sh --venv-auto      # 静默：改用当前终端的环境
#   ./0-Off-init.sh --venv-fixed ~/myenv
#   ./0-Off-init.sh --without-nautilus
#   ./0-Off-init.sh --with-imagegps
#   ./0-Off-init.sh --apt-only | --py-only
#
# 不带参数才提问。带了任何一个参数就按参数安装，不再问。
# Debian 10 和 Debian 13 走同一条：自己的 venv，不往系统 Python 里 pip。
# bash 和 zsh 写同一段；右键两个文件都不读。
#
# 右键不对时，用和文件管理器一样的方式看它拿到哪个 Python（不读 bashrc）：
#   bash --noprofile --norc -c 'source ~/.local/share/nautilus/lib/Office/nautilus_env.sh; office_resolve_python'
# --status 里的「右键 Python」就是这么测的。
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# ---------- 可改参数（命令行同名开关会盖过这里）----------
# fixed / 2  脚本自己的环境。FIXED_VENV_DIR 留空就是 ~/.PythonVenv。不看当前终端。
# auto / 1   改用当前终端已经启用的环境。交互菜单第 2 项，或 --venv-auto。
VENV_MODE=fixed
FIXED_VENV_DIR=""
# 模式 1 里锁死目录。留空就按检测走。写了就不再看当前终端。
MANUAL_VENV_DIR=""

ASSUME_YES=0          # 1 = 静默安装。命令行 --yes。不带参数才会提问。
WITH_NAUTILUS=1       # 1 = 装右键要用的系统包（zenity、xsel 等）。关掉：--without-nautilus
WITH_IMAGEGPS=1       # 1 = 额外装 ImageGPS 的 pandas/geopandas。打开：--with-imagegps
DO_APT=1              # 1 = 装 apt 系统包。只要 Python：--py-only
DO_PY=1               # 1 = 建/选虚拟环境并 pip。只要系统包：--apt-only
APT_PY_EXTRA=0        # 1 = 再用 apt 装一份 python3-*（一般不需要）。打开：--apt-py
STATUS_ONLY=0         # 1 = 只检查，不安装、不改文件。命令行 --status
CHECK_ONLY=0          # 1 = 依赖不齐就失败。命令行 --check。给部署续跑补装用
# pip 镜像。临时换源设环境变量即可，不用改这一行：PYPI_INDEX_URL=地址 ./0-Off-init.sh
PYPI_INDEX="${PYPI_INDEX_URL:-https://pypi.tuna.tsinghua.edu.cn/simple}"

SHELL_BEGIN="# --- office python venv begin ---"
SHELL_END="# --- office python venv end ---"

CREATED_VENV=0
CHOSE_VENV=""
PLANNED_VENV=""
PLANNED_WHY=""
PLANNED_NEW=0
FOUND_TERM=""
FOUND_CFG=""
FOUND_ACT=""
FOUND_DEFAULT=""
TARGET_USER=""
TARGET_HOME=""
VENV_DIR=""
ACT_FILE=""
CONFIG_FILE=""

usage() {
  cat <<'EOF'
Office 安装：apt 系统工具 + 一个 Python 环境 + 复制右键脚本

用法:
  ./0-Off-init.sh                     # 交互安装，默认用脚本自己的 ~/.PythonVenv
  ./0-Off-init.sh --yes               # 静默，同样用 ~/.PythonVenv
  ./0-Off-init.sh --status            # 只检查，不安装、不改文件
  ./0-Off-init.sh --check             # 依赖没装好返回非 0，不改文件
  ./0-Off-init.sh --venv-auto         # 静默改用当前终端的环境
  ./0-Off-init.sh --venv-fixed ~/myenv
  ./0-Off-init.sh --without-nautilus  # 不装 zenity、xsel 等
  ./0-Off-init.sh --with-imagegps     # 额外装 pandas / geopandas
  ./0-Off-init.sh --apt-only | --py-only
  ./0-Off-init.sh --apt-py            # 额外用 apt 装一份 python3-*

不带参数才会提问。带了参数就按参数做，不再问。
默认不借用当前终端的 conda 或别的 venv。Debian 10、Debian 13 都新建或沿用 ~/.PythonVenv。
bashrc 和 zshrc 写同一段。右键不读这两个文件。换环境只改 ~/.config/office/python-venv 那一行。
EOF
  exit 0
}

log() { echo "[+] $*"; }
warn() { echo "[!] $*" >&2; }
die() { echo "[x] $*" >&2; exit 1; }

target_home() {
  if [[ -n "${SUDO_USER:-}" && "$SUDO_USER" != "root" ]]; then
    getent passwd "$SUDO_USER" | cut -d: -f6
  else
    printf '%s\n' "${HOME:-/tmp}"
  fi
}

target_user() {
  if [[ -n "${SUDO_USER:-}" && "$SUDO_USER" != "root" ]]; then
    printf '%s\n' "$SUDO_USER"
  else
    id -un
  fi
}

init_paths() {
  TARGET_USER="$(target_user)"
  TARGET_HOME="$(target_home)"
  VENV_DIR="$TARGET_HOME/.PythonVenv"
  ACT_FILE="$TARGET_HOME/.python_venv_activate"
  CONFIG_FILE="$TARGET_HOME/.config/office/python-venv"
}

# 已经是 root 就直接跑。普通用户借 sudo。环境变量只作用于这一条 apt，避免安装过程弹窗。
apt_can() {
  if [[ $EUID -eq 0 ]]; then
    DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a APT_LISTCHANGES_FRONTEND=none "$@"
  elif command -v sudo >/dev/null 2>&1; then
    sudo DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a APT_LISTCHANGES_FRONTEND=none "$@"
  else
    die "需要 root 或 sudo 才能安装系统包"
  fi
}

pkg_installed() {
  dpkg-query -W -f '${Status}' "$1" 2>/dev/null | grep -q 'install ok installed'
}

cmd_ok() { command -v "$1" >/dev/null 2>&1; }

missing_any() {
  local p
  for p in "$@"; do
    pkg_installed "$p" && continue
    return 0
  done
  return 1
}

# clamav 装上后会同步 freshclam 下病毒库，apt 会停很久。
# 单独跑本脚本时先拦住启动；GNOME 部署已拦住时只沿用，不在这里恢复。
CLAMAV_DEFER_DIR="/var/lib/systweak-clamav-defer"
CLAMAV_POLICY="/usr/sbin/policy-rc.d"
CLAMAV_DEFER_OWNED=0

clamav_policy_is_ours() {
  [[ -f "$CLAMAV_POLICY" ]] && grep -q 'systweak-clamav-defer' "$CLAMAV_POLICY" 2>/dev/null
}

clamav_sudo() {
  if [[ $EUID -eq 0 ]]; then
    "$@"
  elif command -v sudo >/dev/null 2>&1; then
    sudo "$@"
  else
    die "需要 root 或 sudo 才能暂缓 ClamAV 病毒库下载"
  fi
}

clamav_write_policy() {
  clamav_sudo mkdir -p "$CLAMAV_DEFER_DIR"
  if [[ $EUID -eq 0 ]]; then
    cat >"$CLAMAV_POLICY" <<'EOF'
#!/bin/sh
# systweak-clamav-defer
# 安装期间禁止启动 ClamAV 更新和守护进程，避免 apt 卡在病毒库下载。
unit="$1"
action="$2"
if [ "$1" = "--quiet" ] || [ "$1" = "-q" ]; then
	unit="$2"
	action="$3"
fi
case "$unit" in
	clamav-freshclam|clamav-freshclam.service|clamav-freshclam-once|clamav-freshclam-once.service|clamav-freshclam-once.timer|clamav-daemon|clamav-daemon.service|clamav-daemon.socket|clamav-milter|clamav-milter.service)
		case "$action" in
			status|stop|force-stop) ;;
			*) exit 101 ;;
		esac
		;;
esac
if [ -x /var/lib/systweak-clamav-defer/policy-rc.d.orig ]; then
	exec /var/lib/systweak-clamav-defer/policy-rc.d.orig "$@"
fi
exit 0
EOF
    chmod 755 "$CLAMAV_POLICY"
  else
    sudo tee "$CLAMAV_POLICY" >/dev/null <<'EOF'
#!/bin/sh
# systweak-clamav-defer
# 安装期间禁止启动 ClamAV 更新和守护进程，避免 apt 卡在病毒库下载。
unit="$1"
action="$2"
if [ "$1" = "--quiet" ] || [ "$1" = "-q" ]; then
	unit="$2"
	action="$3"
fi
case "$unit" in
	clamav-freshclam|clamav-freshclam.service|clamav-freshclam-once|clamav-freshclam-once.service|clamav-freshclam-once.timer|clamav-daemon|clamav-daemon.service|clamav-daemon.socket|clamav-milter|clamav-milter.service)
		case "$action" in
			status|stop|force-stop) ;;
			*) exit 101 ;;
		esac
		;;
esac
if [ -x /var/lib/systweak-clamav-defer/policy-rc.d.orig ]; then
	exec /var/lib/systweak-clamav-defer/policy-rc.d.orig "$@"
fi
exit 0
EOF
    sudo chmod 755 "$CLAMAV_POLICY"
  fi
}

clamav_defer_begin() {
  if [[ "${SYSTWEAK_CLAMAV_DEFER:-0}" == "1" ]] || clamav_policy_is_ours; then
    log "ClamAV 病毒库下载已由部署脚本暂缓"
    return 0
  fi
  if [[ "${SYSTWEAK_CLAMAV_DEFER_UPDATE:-1}" == "0" ]]; then
    return 0
  fi
  if [[ -e "$CLAMAV_POLICY" ]]; then
    log "备份已有 $CLAMAV_POLICY"
    clamav_sudo mkdir -p "$CLAMAV_DEFER_DIR"
    clamav_sudo cp -a "$CLAMAV_POLICY" "$CLAMAV_DEFER_DIR/policy-rc.d.orig"
  fi
  log "安装 ClamAV 时先不下病毒库，避免 apt 卡住"
  clamav_write_policy
  CLAMAV_DEFER_OWNED=1
}

clamav_defer_restore() {
  [[ "$CLAMAV_DEFER_OWNED" -eq 1 ]] || return 0
  if [[ -e "$CLAMAV_DEFER_DIR/policy-rc.d.orig" ]]; then
    clamav_sudo mv "$CLAMAV_DEFER_DIR/policy-rc.d.orig" "$CLAMAV_POLICY"
    clamav_sudo chmod 755 "$CLAMAV_POLICY" 2>/dev/null || true
  elif clamav_policy_is_ours; then
    clamav_sudo rm -f "$CLAMAV_POLICY"
  fi
  clamav_sudo rm -rf "$CLAMAV_DEFER_DIR"
  CLAMAV_DEFER_OWNED=0
}

clamav_update_bg() {
  command -v freshclam >/dev/null 2>&1 || return 0
  log "后台更新 ClamAV 病毒库"
  clamav_sudo systemctl daemon-reload >/dev/null 2>&1 || true
  clamav_sudo systemctl start --no-block clamav-freshclam-once.timer >/dev/null 2>&1 || true
  clamav_sudo systemctl start --no-block clamav-freshclam-once.service >/dev/null 2>&1 || true
  clamav_sudo systemctl start --no-block clamav-freshclam.service >/dev/null 2>&1 || true
  clamav_sudo systemctl start --no-block clamav-daemon.service >/dev/null 2>&1 || true
}

clamav_defer_finish() {
  [[ "$CLAMAV_DEFER_OWNED" -eq 1 ]] || return 0
  clamav_defer_restore
  clamav_update_bg
}

# 整批失败就改成逐个装。某个发行版没有的包跳过，不让整次安装停掉。
apt_install_list() {
  local -a pkgs=("$@") need=() failed=()
  local p
  [[ ${#pkgs[@]} -eq 0 ]] && return 0
  for p in "${pkgs[@]}"; do
    pkg_installed "$p" && continue
    need+=("$p")
  done
  [[ ${#need[@]} -eq 0 ]] && { log "apt 已齐全（本组）"; return 0; }

  log "apt 安装: ${need[*]}"
  if apt_can apt-get install -y \
      -o Dpkg::Options::=--force-confdef \
      -o Dpkg::Options::=--force-confold \
      "${need[@]}"; then
    return 0
  fi
  warn "批量安装有失败，改为逐个尝试"
  for p in "${need[@]}"; do
    pkg_installed "$p" && continue
    if apt_can apt-get install -y \
        -o Dpkg::Options::=--force-confdef \
        -o Dpkg::Options::=--force-confold \
        "$p"; then
      log "  ok  $p"
    else
      warn "  skip $p"
      failed+=("$p")
    fi
  done
  [[ ${#failed[@]} -gt 0 ]] && warn "未装上: ${failed[*]}"
  return 0
}

run_as_target() {
  if [[ "$(id -un)" == "$TARGET_USER" ]]; then
    "$@"
  else
    sudo -H -u "$TARGET_USER" -- "$@"
  fi
}

write_file() {
  local dest="$1" src="$2" mode="${3:-644}"
  run_as_target mkdir -p "$(dirname "$dest")"
  if [[ "$(id -un)" == "$TARGET_USER" ]]; then
    cat "$src" >"$dest"
    chmod "$mode" "$dest"
  else
    sudo -H -u "$TARGET_USER" tee "$dest" >/dev/null <"$src"
    sudo -H -u "$TARGET_USER" chmod "$mode" "$dest"
  fi
}

# 普通 venv 有 pyvenv.cfg。conda 没有，用 conda-meta 认。
venv_ok() {
  local dir="${1:-}"
  [[ -n "$dir" ]] || return 1
  { [[ -x "$dir/bin/python" ]] || [[ -x "$dir/bin/python3" ]]; } || return 1
  [[ -f "$dir/pyvenv.cfg" || -d "$dir/conda-meta" ]]
}

# 同 nautilus_env.sh：不能写 ${line#~/}，~ 会先被展开。
expand_path() {
  local line="$1" prefix
  line="${line#"${line%%[![:space:]]*}"}"
  line="${line%"${line##*[![:space:]]}"}"
  line="${line%$'\r'}"
  case "$line" in
    \~) line="$TARGET_HOME" ;;
    \~/*) line="$TARGET_HOME/${line#??}" ;;
  esac
  prefix='$HOME'
  if [[ "$line" == "$prefix" ]]; then
    line="$TARGET_HOME"
  elif [[ "$line" == "$prefix"/* ]]; then
    line="$TARGET_HOME/${line#"$prefix"/}"
  fi
  printf '%s\n' "$line"
}

read_config_dir() {
  local line=""
  [[ -f "$CONFIG_FILE" ]] || return 1
  IFS= read -r line <"$CONFIG_FILE" || return 1
  line="$(expand_path "$line")"
  [[ -n "$line" && "$line" != \#* ]] || return 1
  printf '%s\n' "$line"
}

current_terminal_env() {
  if venv_ok "${VIRTUAL_ENV:-}"; then
    printf '%s\n' "$VIRTUAL_ENV"
    return 0
  fi
  if venv_ok "${CONDA_PREFIX:-}"; then
    printf '%s\n' "$CONDA_PREFIX"
    return 0
  fi
  return 1
}

# 只用于认旧版安装写下的 activate。新版那个文件不写死路径，这里会认不出来，然后改看配置文件。
venv_from_act() {
  local act="$1" line="" path=""
  [[ -f "$act" ]] || return 1
  line="$(grep -E '^[[:space:]]*(export[[:space:]]+VIRTUAL_ENV=|(\.|source)[[:space:]]+)' "$act" | head -n 1 || true)"
  [[ -n "$line" ]] || return 1
  if [[ "$line" == *VIRTUAL_ENV=* ]]; then
    path="${line#*=}"
  else
    path="${line#*source }"
    path="${path#. }"
    path="${path%%/bin/activate*}"
  fi
  path="${path//\"/}"
  path="${path//\'/}"
  path="${path#"${path%%[![:space:]]*}"}"
  path="${path%"${path##*[![:space:]]}"}"
  path="$(expand_path "$path")"
  venv_ok "$path" || return 1
  printf '%s\n' "$path"
}

# 只计算，不建目录、不写文件。
plan_venv() {
  local manual="" from_env="" cfg="" act="" fixed=""
  if [[ -n "$MANUAL_VENV_DIR" ]]; then
    manual="$(expand_path "$MANUAL_VENV_DIR")"
  fi
  if [[ -n "${PYTHON_VENV_DIR:-}" ]]; then
    from_env="$(expand_path "$PYTHON_VENV_DIR")"
  fi
  cfg="$(read_config_dir 2>/dev/null || true)"
  act="$(venv_from_act "$ACT_FILE" 2>/dev/null || true)"
  FOUND_TERM="$(current_terminal_env 2>/dev/null || true)"
  FOUND_CFG="$cfg"
  FOUND_ACT="$act"
  FOUND_DEFAULT="$TARGET_HOME/.PythonVenv"

  if [[ "$VENV_MODE" == "fixed" ]]; then
    fixed="$FOUND_DEFAULT"
    if [[ -n "$FIXED_VENV_DIR" ]]; then
      fixed="$(expand_path "$FIXED_VENV_DIR")"
    elif [[ -n "$manual" ]]; then
      fixed="$manual"
    elif [[ -n "$from_env" ]]; then
      fixed="$from_env"
    fi
    PLANNED_VENV="$fixed"
    if venv_ok "$fixed"; then
      PLANNED_WHY="脚本自己的环境，已有，沿用"
    else
      PLANNED_WHY="脚本自己的环境，还没有，将新建"
    fi
  elif [[ -n "$manual" ]]; then
    PLANNED_VENV="$manual"
    PLANNED_WHY="脚本里的 MANUAL_VENV_DIR"
  elif [[ -n "$from_env" ]]; then
    PLANNED_VENV="$from_env"
    PLANNED_WHY="这次命令里的 PYTHON_VENV_DIR"
  elif venv_ok "$FOUND_TERM"; then
    PLANNED_VENV="$FOUND_TERM"
    if [[ -n "${CONDA_PREFIX:-}" && "$FOUND_TERM" == "$CONDA_PREFIX" ]]; then
      PLANNED_WHY="当前终端的 conda：${CONDA_DEFAULT_ENV:-$CONDA_PREFIX}"
    else
      PLANNED_WHY="当前终端已经启用的环境"
    fi
  elif venv_ok "$FOUND_CFG"; then
    PLANNED_VENV="$FOUND_CFG"
    PLANNED_WHY="配置文件 $CONFIG_FILE"
  elif venv_ok "$FOUND_ACT"; then
    PLANNED_VENV="$FOUND_ACT"
    PLANNED_WHY="旧的 $ACT_FILE 里写过的目录"
  elif venv_ok "$FOUND_DEFAULT"; then
    PLANNED_VENV="$FOUND_DEFAULT"
    PLANNED_WHY="已有的 ~/.PythonVenv"
  else
    PLANNED_VENV="$FOUND_DEFAULT"
    PLANNED_WHY="现在没有环境，将新建 ~/.PythonVenv"
  fi
  if venv_ok "$PLANNED_VENV"; then
    PLANNED_NEW=0
  else
    PLANNED_NEW=1
  fi
}

describe_venv() {
  local path="$1"
  if [[ -z "$path" ]]; then
    echo "无"
  elif venv_ok "$path"; then
    echo "$path"
  elif [[ -e "$path" ]]; then
    echo "$path （在，但不是虚拟环境）"
  else
    echo "无"
  fi
}

report_venv_plan() {
  plan_venv
  if [[ "$VENV_MODE" == "fixed" ]]; then
    echo "模式:         脚本自己的环境（没有就新建，有就沿用）"
  else
    echo "模式:         当前终端的环境"
  fi
  echo "当前终端:     $(describe_venv "$FOUND_TERM")"
  if [[ -n "${CONDA_DEFAULT_ENV:-}${CONDA_PREFIX:-}" ]]; then
    echo "conda:        ${CONDA_DEFAULT_ENV:-（未设置）}    ${CONDA_PREFIX:-无}"
  fi
  echo "配置文件:     $(describe_venv "$FOUND_CFG")"
  echo "旧 activate:  $(describe_venv "$FOUND_ACT")"
  echo "~/.PythonVenv: $(describe_venv "$FOUND_DEFAULT")"
  if [[ "$STATUS_ONLY" -eq 1 && "$PLANNED_NEW" -eq 1 ]]; then
    echo "检测选定:     $PLANNED_VENV （还没有，安装时才会新建）"
  elif [[ "$PLANNED_NEW" -eq 1 ]]; then
    echo "本次将使用:   $PLANNED_VENV （新建）"
  else
    echo "本次将使用:   $PLANNED_VENV"
  fi
  echo "选择原因:     $PLANNED_WHY"
  echo
}

write_config_dir() {
  local tmp
  tmp="$(mktemp)"
  printf '%s\n' "$1" >"$tmp"
  write_file "$CONFIG_FILE" "$tmp"
  rm -f "$tmp"
  log "环境路径: $CONFIG_FILE"
}

# 这个文件不写死路径。终端 source 它，它再去读配置文件。
write_act_file() {
  local tmp
  tmp="$(mktemp)"
  cat >"$tmp" <<'EOF'
# Office 用的 Python。要换目录，改 ~/.config/office/python-venv ，只留一行绝对路径。
# 右键不读 bashrc，读的是同一行。这个文件不要写路径。
_office_loader="$HOME/.local/share/nautilus/lib/Office/nautilus_env.sh"
if [ -f "$_office_loader" ]; then
  . "$_office_loader"
else
  _office_dir=""
  if [ -n "${PYTHON_VENV_DIR:-}" ]; then
    _office_dir="$PYTHON_VENV_DIR"
  elif [ -f "$HOME/.config/office/python-venv" ]; then
    IFS= read -r _office_dir < "$HOME/.config/office/python-venv" || _office_dir=""
  fi
  _office_dir="${_office_dir#"${_office_dir%%[![:space:]]*}"}"
  _office_dir="${_office_dir%"${_office_dir##*[![:space:]]}"}"
  case "$_office_dir" in
    \~) _office_dir="$HOME" ;;
    \~/*) _office_dir="$HOME/${_office_dir#??}" ;;
    '$HOME') _office_dir="$HOME" ;;
    '$HOME'/*) _office_dir="$HOME/${_office_dir#'$HOME'/}" ;;
  esac
  if [ -n "$_office_dir" ] && [ -x "$_office_dir/bin/python" ]; then
    PATH="$_office_dir/bin${PATH:+:$PATH}"
    export PATH
    export VIRTUAL_ENV="$_office_dir"
  elif [ -x "$HOME/.PythonVenv/bin/python" ]; then
    PATH="$HOME/.PythonVenv/bin${PATH:+:$PATH}"
    export PATH
    export VIRTUAL_ENV="$HOME/.PythonVenv"
  fi
  unset _office_dir
fi
unset _office_loader
EOF
  if [[ -f "$ACT_FILE" ]] && cmp -s "$tmp" "$ACT_FILE"; then
    rm -f "$tmp"
    return 0
  fi
  write_file "$ACT_FILE" "$tmp"
  rm -f "$tmp"
  log "终端加载文件: $ACT_FILE"
}

shell_venv_block() {
  cat <<EOF
$SHELL_BEGIN
# 换 Python 只改 ~/.config/office/python-venv （一行绝对路径）。
# 下面这段只给交互式终端用。文件管理器右键不会读到这里。
if [ -f "\$HOME/.python_venv_activate" ]; then
  . "\$HOME/.python_venv_activate"
fi
$SHELL_END
EOF
}

# 标记不成对就不动用户的 rc，避免把后半段文件删掉。
ensure_shell_rc() {
  local rc="$1" tmp begin_n=0 end_n=0
  tmp="$(mktemp)"
  if [[ -f "$rc" ]]; then
    begin_n="$(grep -F -c -x "$SHELL_BEGIN" "$rc" || true)"
    end_n="$(grep -F -c -x "$SHELL_END" "$rc" || true)"
    if [[ "$begin_n" != "$end_n" || "$begin_n" -gt 1 ]]; then
      warn "$rc 里的 office 标记不成对，没有改它。请检查 $SHELL_BEGIN"
      rm -f "$tmp"
      return 0
    fi
    awk -v begin="$SHELL_BEGIN" -v end="$SHELL_END" '
      function take_prev() {
        if (!have) return
        if (!(drop_blank && prev == "")) print prev
        have = 0
        drop_blank = 0
      }
      $0 == begin {
        drop_blank = 1
        take_prev()
        skip = 1
        next
      }
      skip {
        if ($0 == end) skip = 0
        next
      }
      {
        if (have) print prev
        prev = $0
        have = 1
      }
      END {
        if (!skip && have) print prev
      }
    ' "$rc" >"$tmp"
  else
    : >"$tmp"
  fi
  if [[ -s "$tmp" ]]; then
    printf '\n' >>"$tmp"
  fi
  shell_venv_block >>"$tmp"
  if [[ -f "$rc" ]] && cmp -s "$tmp" "$rc"; then
    rm -f "$tmp"
    return 0
  fi
  write_file "$rc" "$tmp"
  rm -f "$tmp"
  log "已写入 $rc"
}

create_venv_at() {
  local dest="$1"
  if [[ -e "$dest" && ! -f "$dest/pyvenv.cfg" ]]; then
    die "$dest 已经有内容，但不是虚拟环境。挪走后再运行。"
  fi
  if ! python3 -c 'import ensurepip' >/dev/null 2>&1; then
    log "没有 venv 模块，先安装 python3-venv（Debian 10 / 麒麟需要这个包）"
    apt_can apt-get update -y || warn "apt update 失败，仍尝试安装 python3-venv"
    apt_can apt-get install -y python3-venv python3-pip \
      || die "装不上 python3-venv，没法新建虚拟环境"
  fi
  log "新建虚拟环境: $dest"
  run_as_target mkdir -p "$(dirname "$dest")"
  run_as_target python3 -m venv "$dest" \
    || die "python3 -m venv 失败。确认已安装 python3-venv 后重试: $dest"
  [[ -x "$dest/bin/python" || -x "$dest/bin/python3" ]] \
    || die "环境建完了，但里面没有 python: $dest"
  CREATED_VENV=1
}

choose_venv() {
  local found=""
  plan_venv
  found="$PLANNED_VENV"
  if [[ "$PLANNED_NEW" -eq 1 ]]; then
    create_venv_at "$found"
  else
    log "使用已有环境（$PLANNED_WHY）: $found"
  fi
  CHOSE_VENV="$found"
  VENV_DIR="$found"
  write_config_dir "$found"
  write_act_file
  ensure_shell_rc "$TARGET_HOME/.bashrc"
  ensure_shell_rc "$TARGET_HOME/.zshrc"
}

py_bin() {
  local dir=""
  if [[ -n "${CHOSE_VENV:-}" ]]; then
    dir="$CHOSE_VENV"
  elif [[ -n "${PLANNED_VENV:-}" ]]; then
    dir="$PLANNED_VENV"
  fi
  [[ -n "$dir" ]] || return 0
  if [[ -x "$dir/bin/python" ]]; then
    printf '%s\n' "$dir/bin/python"
  elif [[ -x "$dir/bin/python3" ]]; then
    printf '%s\n' "$dir/bin/python3"
  fi
}

# pip 只进选定的虚拟环境，并且用目标用户执行，避免 root 把包装进系统 Python。
pip_py() {
  local py
  py="$(py_bin)"
  [[ -n "$CHOSE_VENV" ]] || die "还没有选定虚拟环境，拒绝装到系统 Python 上。"
  case "$py" in
    "$CHOSE_VENV"/bin/python|"$CHOSE_VENV"/bin/python3) ;;
    *) die "没有虚拟环境里的 python（$py），拒绝装到系统 Python 上。" ;;
  esac
  printf '%s\n' "$py"
}

ensure_venv_pip() {
  local py="$1"
  if run_as_target "$py" -m pip --version >/dev/null 2>&1; then
    return 0
  fi
  warn "这个环境里没有 pip，先补上: $py"
  run_as_target "$py" -m ensurepip --upgrade >/dev/null 2>&1 || true
  if run_as_target "$py" -m pip --version >/dev/null 2>&1; then
    return 0
  fi
  apt_can apt-get install -y python3-venv python3-pip >/dev/null 2>&1 || true
  run_as_target "$py" -m ensurepip --upgrade >/dev/null 2>&1 || true
  run_as_target "$py" -m pip --version >/dev/null 2>&1 \
    || die "虚拟环境里没有 pip，Python 依赖装不上: $py"
}

pip_install_args() {
  local py
  [[ $# -gt 0 ]] || return 0
  py="$(pip_py)"
  ensure_venv_pip "$py"
  log "pip 装进: $py"
  log "pip 镜像: $PYPI_INDEX"
  run_as_target "$py" -m pip install --disable-pip-version-check -i "$PYPI_INDEX" "$@" \
    || die "pip 安装失败。镜像: $PYPI_INDEX"
}

pip_install_pkgs() {
  pip_install_args "$@"
}

# 依赖名单以 requirements 文件为准。已经能 import 的也再交给 pip，缺的会补上。
pip_install_requirements() {
  local req="$1"
  [[ -f "$req" ]] || die "找不到 Python 依赖名单: $req"
  log "pip 安装依赖: $req"
  pip_install_args -r "$req"
}

py_import_ok() {
  local py=""
  py="$(py_bin)"
  [[ -n "$py" ]] || return 1
  "$py" -c "import $1" >/dev/null 2>&1
}

# 装完必须能 import。缺一个就停，避免部署显示完成、右键再报缺模块。
require_imports() {
  local pair mod
  local -a missing=()
  for pair in "$@"; do
    mod="${pair%%:*}"
    if py_import_ok "$mod"; then
      log "py 已有: $mod"
    else
      missing+=("$mod")
    fi
  done
  if [[ ${#missing[@]} -gt 0 ]]; then
    die "这些 Python 模块还不能用: ${missing[*]}"
  fi
}

# 只判断，不安装。缺虚拟环境、模块或关键命令时返回 1。
office_deps_ready() {
  local pair mod cmd
  local -a missing=()
  plan_venv
  if ! venv_ok "$PLANNED_VENV"; then
    echo "虚拟环境还不能用: ${PLANNED_VENV:-（空）}"
    return 1
  fi
  for pair in "${PIP_CORE_MAP[@]}"; do
    mod="${pair%%:*}"
    py_import_ok "$mod" || missing+=("$mod")
  done
  if [[ "$WITH_IMAGEGPS" -eq 1 ]]; then
    for pair in "${PIP_IMAGEGPS_MAP[@]}"; do
      mod="${pair%%:*}"
      py_import_ok "$mod" || missing+=("$mod")
    done
  fi
  for cmd in soffice pdftoppm gs pandoc; do
    cmd_ok "$cmd" || missing+=("$cmd")
  done
  if [[ ! -f "$TARGET_HOME/.local/share/nautilus/lib/Office/nautilus_env.sh" ]]; then
    missing+=("nautilus_env.sh")
  fi
  if [[ ${#missing[@]} -gt 0 ]]; then
    echo "还缺: ${missing[*]}"
    return 1
  fi
  echo "Office 依赖已就绪: $PLANNED_VENV"
  return 0
}

# 和文件管理器一样：不读 bashrc，也不继承当前终端的 PATH。
# 终端里 conda 在 PATH 最前面时，如果不换掉 PATH，这里会误报「右键已经在用 conda」。
right_click_python() {
  local installed="$TARGET_HOME/.local/share/nautilus/lib/Office/nautilus_env.sh"
  local loader="$SCRIPT_DIR/nautilus_env.sh"
  local desktop_path="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
  # 已经复制过的新加载器才拿来测。旧文件没有 office_resolve_python，用仓库里这份看安装之后的结果。
  if [[ -f "$installed" ]] && grep -q 'office_resolve_python()' "$installed"; then
    loader="$installed"
  fi
  env -u VIRTUAL_ENV -u CONDA_PREFIX -u CONDA_DEFAULT_ENV -u PYTHON_VENV_DIR \
    HOME="$TARGET_HOME" \
    PATH="$desktop_path" \
    bash --noprofile --norc -c 'set -u; source "$1"; office_resolve_python' _ "$loader"
}

show_status() {
  local py="" rc_py="" err
  py="$(py_bin)"
  err="$(mktemp)"
  if ! rc_py="$(right_click_python 2>"$err")"; then
    rc_py=""
  fi
  echo "=== 路径 ==="
  echo "  配置文件:   $CONFIG_FILE"
  echo "  终端加载:   $ACT_FILE"
  echo "  右键加载:   $TARGET_HOME/.local/share/nautilus/lib/Office/nautilus_env.sh"
  echo "=== Python ==="
  echo "  选定环境:   ${CHOSE_VENV:-${PLANNED_VENV:-（还没选）}}"
  echo "  环境 python: ${py:-（还没有）}"
  if [[ -n "$rc_py" ]]; then
    echo "  右键 python: $rc_py"
  else
    echo "  右键 python: 没拿到"
    [[ -s "$err" ]] && sed 's/^/    /' "$err" >&2
  fi
  if [[ -n "$rc_py" && -n "${PLANNED_VENV:-}" \
        && "$rc_py" != "$PLANNED_VENV/bin/python" \
        && "$rc_py" != "$PLANNED_VENV/bin/python3" ]]; then
    echo "  说明:       右键现在还不是上面那个环境。安装把路径写进配置文件之后，两边才一致。"
  fi
  rm -f "$err"
  echo "=== 命令 ==="
  local c
  for c in python3 soffice pdftoppm gs pandoc parallel zenity xsel xclip wl-copy convert gpg; do
    if cmd_ok "$c"; then
      printf '  OK  %s\n' "$c"
    else
      printf '  --  %s\n' "$c"
    fi
  done
  echo "=== 选定环境里的模块 ==="
  local m
  for m in openpyxl PIL pypdf PyPDF2 docx natsort inputimeout pdf2image pandas geopandas shapely qrcode; do
    if py_import_ok "$m"; then
      printf '  OK  %s\n' "$m"
    else
      printf '  --  %s\n' "$m"
    fi
  done
}

install_nautilus_files() {
  local base="$TARGET_HOME/.local/share/nautilus"
  log "复制脚本到 $base"
  run_as_target mkdir -p "$base/scripts" "$base/lib/Office"
  if command -v rsync >/dev/null 2>&1; then
    rsync -a \
      --exclude '.git' --exclude '__pycache__' --exclude '*.pyc' \
      --exclude 'log' --exclude '.idea' \
      "$SCRIPT_DIR/" "$base/lib/Office/"
    rsync -a --exclude 'res/' --exclude 'sample/' \
      "$SCRIPT_DIR/NautilusScripts/" "$base/scripts/"
  else
    cp -a "$SCRIPT_DIR/." "$base/lib/Office/"
    rm -rf "$base/lib/Office/__pycache__" "$base/lib/Office/.idea" "$base/lib/Office/log"
    cp -a "$SCRIPT_DIR/NautilusScripts/." "$base/scripts/"
    rm -rf "$base/scripts/res" "$base/scripts/sample"
  fi
  find "$base/scripts" -type f ! -name '.*' -exec chmod +x {} \;
  if [[ "$(id -un)" != "$TARGET_USER" ]]; then
    chown -R "${TARGET_USER}:${TARGET_USER}" "$base"
  fi
  log "右键菜单: $base/scripts"
  log "脚本库:   $base/lib/Office"
}

check_right_click() {
  local rc_py="" err
  [[ -n "$CHOSE_VENV" ]] || return 0
  err="$(mktemp)"
  if ! rc_py="$(right_click_python 2>"$err")"; then
    warn "右键方式启动失败。上面如果装成功了，终端仍可能可用。"
    [[ -s "$err" ]] && cat "$err" >&2
    rm -f "$err"
    return 0
  fi
  rm -f "$err"
  case "$rc_py" in
    "$CHOSE_VENV"/bin/python|"$CHOSE_VENV"/bin/python3)
      log "右键会用: $rc_py"
      ;;
    *)
      warn "右键拿到的是 ${rc_py:-（空）} ，选定的环境是 $CHOSE_VENV"
      ;;
  esac
}

print_later_edits() {
  echo
  echo "以后要改，去这里："
  echo
  echo "1. 换环境（右键和新终端一起换）"
  echo "   编辑 $CONFIG_FILE"
  echo "   里面只留一行绝对路径。保存后新开一个终端即可，不用重新安装。"
  echo
  echo "2. 当前这个窗口马上用"
  echo "   . ~/.python_venv_activate"
  echo
  echo "3. 下次安装时的选择方式"
  echo "   直接运行 ./0-Off-init.sh 会提问。加了参数就静默。"
  echo "   现在 VENV_MODE=$VENV_MODE    FIXED_VENV_DIR=${FIXED_VENV_DIR:-（空，即 ~/.PythonVenv）}"
  echo "   静默仍用自己的环境: ./0-Off-init.sh --yes"
  echo "   静默改用当前终端:   ./0-Off-init.sh --venv-auto"
  echo "   只指定一次: PYTHON_VENV_DIR=/路径 ./0-Off-init.sh"
  echo
  echo "4. 终端里那段自动加载"
  echo "   $TARGET_HOME/.bashrc"
  echo "   $TARGET_HOME/.zshrc"
  echo "   找 $SHELL_BEGIN 到 $SHELL_END 。它只负责 source ~/.python_venv_activate 。"
  echo
  echo "5. 右键"
  echo "   菜单: $TARGET_HOME/.local/share/nautilus/scripts"
  echo "   加载: $TARGET_HOME/.local/share/nautilus/lib/Office/nautilus_env.sh"
  echo "   改的是仓库里的脚本时，重新运行本脚本才会复制过去。"
  echo "   菜单没刷新就重新打开一次文件管理器。"
  echo
  echo "6. 安装开关和包名单都在本脚本里"
  echo "   WITH_NAUTILUS=$WITH_NAUTILUS  WITH_IMAGEGPS=$WITH_IMAGEGPS"
  echo "   PYPI_INDEX=$PYPI_INDEX"
  echo "   APT_CORE  APT_SOFT  APT_NAUTILUS"
  echo "   Python 名单: $SCRIPT_DIR/requirements.txt"
  echo "   ImageGPS 名单: $SCRIPT_DIR/ImageGPS/requirements.txt"
  echo
}

APT_CORE=(
  python3
  python3-pip
  python3-venv
  libreoffice
  libreoffice-java-common
  libreoffice-writer
  libreoffice-calc
  default-jre
  poppler-utils
  ghostscript
  pandoc
  parallel
  file
  openssl
  cups
)

# 旧文档转换。某个发行版没有对应包就跳过。
APT_SOFT=(
  antiword
  catdoc
  docx2txt
  gnumeric
)

APT_NAUTILUS=(
  zenity
  libnotify-bin
  xclip
  xsel
  wl-clipboard
  gnome-terminal
  xfce4-terminal
  imagemagick
  gnupg
  clamav
  clamav-daemon
)

APT_PY=(
  python3-openpyxl
  python3-pil
  python3-pypdf
  python3-pypdf2
  python3-docx
  python3-natsort
)

APT_IMAGEGPS=(
  python3-pandas
  python3-shapely
)

PIP_CORE_MAP=(
  "inputimeout:inputimeout"
  "pdf2image:pdf2image"
  "pypdf:pypdf"
  "PyPDF2:PyPDF2"
  "PIL:Pillow"
  "openpyxl:openpyxl"
  "docx:python-docx"
  "natsort:natsort"
)

PIP_IMAGEGPS_MAP=(
  "pandas:pandas"
  "geopandas:geopandas"
  "shapely:shapely"
  "qrcode:qrcode"
  "PIL:Pillow"
)

host_pretty() {
  (
    if [[ -r /etc/os-release ]]; then
      # shellcheck disable=SC1091
      . /etc/os-release
      printf '%s\n' "${PRETTY_NAME:-未知}"
    else
      printf '%s\n' "未知"
    fi
  )
}

# 不带参数时才进这里。选完就安装，不再问第二次。
interactive_choose() {
  local ans="" picked=""
  plan_venv
  echo "Office 安装"
  echo "  系统:       $(host_pretty)"
  echo "  登录 shell: ${SHELL:-未知}"
  if [[ -f "$TARGET_HOME/.bashrc" ]]; then
    echo "  bashrc:     $TARGET_HOME/.bashrc"
  else
    echo "  bashrc:     还没有，会新建"
  fi
  if [[ -f "$TARGET_HOME/.zshrc" ]]; then
    echo "  zshrc:      $TARGET_HOME/.zshrc"
  else
    echo "  zshrc:      还没有，会新建"
  fi
  if python3 -c 'import ensurepip' >/dev/null 2>&1; then
    echo "  venv 模块:  有"
  else
    echo "  venv 模块:  没有。Debian 10 / 麒麟会先 apt 安装 python3-venv"
  fi
  echo "  当前终端:   $(describe_venv "$FOUND_TERM")"
  echo "  自己的环境: $(describe_venv "$FOUND_DEFAULT")"
  echo
  echo "Debian 10 和 Debian 13 用同一条：包只装进 ~/.PythonVenv，不装进系统 Python。"
  echo "bashrc 和 zshrc 写同一段。右键两个都不读，只读配置文件那一行。"
  echo
  while true; do
    echo "  1) 用 ~/.PythonVenv（直接回车）"
    echo "  2) 改用当前终端的环境"
    echo "  3) 输入别的目录"
    echo "  q) 取消"
    read -r -p "请选择 [1]: " ans || return 1
    case "${ans:-1}" in
      1)
        VENV_MODE=fixed
        FIXED_VENV_DIR=""
        return 0
        ;;
      2)
        picked="$(current_terminal_env 2>/dev/null || true)"
        if [[ -z "$picked" ]]; then
          echo "当前终端没有虚拟环境，不能选 2。"
          echo
          continue
        fi
        VENV_MODE=fixed
        FIXED_VENV_DIR="$picked"
        return 0
        ;;
      3)
        read -r -p "目录（绝对路径，或 ~/某目录）: " picked || return 1
        if [[ -z "$picked" ]]; then
          echo "目录是空的。"
          echo
          continue
        fi
        VENV_MODE=fixed
        FIXED_VENV_DIR="$picked"
        return 0
        ;;
      q|Q)
        return 1
        ;;
      *)
        echo "没有这个选项。"
        echo
        ;;
    esac
  done
}

main() {
  local ans="" p silent=0
  local -a apt_all=()

  # 带了参数就静默。不带参数才进入下面的选择。
  [[ $# -gt 0 ]] && silent=1

  while [[ $# -gt 0 ]]; do
    case "$1" in
      -h|--help) usage ;;
      -y|--yes) ASSUME_YES=1; shift ;;
      --with-nautilus) WITH_NAUTILUS=1; shift ;;
      --without-nautilus|--no-nautilus) WITH_NAUTILUS=0; shift ;;
      --with-imagegps) WITH_IMAGEGPS=1; shift ;;
      --apt-only) DO_PY=0; shift ;;
      --py-only) DO_APT=0; shift ;;
      --apt-py) APT_PY_EXTRA=1; shift ;;
      --status) STATUS_ONLY=1; shift ;;
      --check) CHECK_ONLY=1; shift ;;
      --venv-auto) VENV_MODE=auto; shift ;;
      --venv-fixed)
        VENV_MODE=fixed
        shift
        if [[ $# -gt 0 && "$1" != -* ]]; then
          FIXED_VENV_DIR="$1"
          shift
        fi
        ;;
      *) die "未知参数: $1（见 --help）" ;;
    esac
  done

  case "$VENV_MODE" in
    1|auto) VENV_MODE=auto ;;
    2|fixed) VENV_MODE=fixed ;;
    *) die "VENV_MODE 只能是 auto（1）或 fixed（2）" ;;
  esac

  init_paths

  if [[ "$CHECK_ONLY" -eq 1 ]]; then
    if office_deps_ready; then
      exit 0
    fi
    exit 1
  fi

  if [[ "$STATUS_ONLY" -eq 1 ]]; then
    report_venv_plan
    show_status
    print_later_edits
    exit 0
  fi

  if [[ "$silent" -eq 0 ]]; then
    if [[ ! -t 0 ]]; then
      die "没有参数时要在终端里选择。静默安装请加参数，例如 ./0-Off-init.sh --yes"
    fi
    interactive_choose || { echo "已取消"; exit 0; }
    echo
  fi

  echo "Office 安装"
  echo "  目录: $SCRIPT_DIR"
  echo "  用户: $TARGET_USER    家目录: $TARGET_HOME"
  echo "  apt=$DO_APT  py=$DO_PY  nautilus=$WITH_NAUTILUS  imagegps=$WITH_IMAGEGPS  venv=$VENV_MODE"
  echo
  report_venv_plan
  if [[ "$DO_PY" -eq 0 ]]; then
    echo "本次 --apt-only，不会创建或改写虚拟环境。"
    echo
  fi

  if [[ "$DO_APT" -eq 1 ]]; then
    apt_all=("${APT_CORE[@]}" "${APT_SOFT[@]}")
    [[ "$WITH_NAUTILUS" -eq 1 ]] && apt_all+=("${APT_NAUTILUS[@]}")
    if [[ "$APT_PY_EXTRA" -eq 1 ]]; then
      apt_all+=("${APT_PY[@]}")
      [[ "$WITH_IMAGEGPS" -eq 1 ]] && apt_all+=("${APT_IMAGEGPS[@]}")
    fi
    if missing_any "${apt_all[@]}"; then
      log "更新 apt 索引…"
      apt_can apt-get update -y || warn "apt update 失败，仍尝试安装"
    fi
    apt_install_list "${APT_CORE[@]}"
    apt_install_list "${APT_SOFT[@]}"
    if [[ "$WITH_NAUTILUS" -eq 1 ]]; then
      clamav_defer_begin
      trap 'clamav_defer_restore' EXIT
      apt_install_list "${APT_NAUTILUS[@]}"
      trap - EXIT
      clamav_defer_finish
    fi
    if [[ "$APT_PY_EXTRA" -eq 1 ]]; then
      apt_install_list "${APT_PY[@]}"
      [[ "$WITH_IMAGEGPS" -eq 1 ]] && apt_install_list "${APT_IMAGEGPS[@]}"
    fi
  fi

  if [[ "$DO_PY" -eq 1 ]]; then
    choose_venv
    log "同步安装 Python 依赖，镜像 $PYPI_INDEX"
    pip_install_requirements "$SCRIPT_DIR/requirements.txt"
    require_imports "${PIP_CORE_MAP[@]}"
    if [[ "$WITH_IMAGEGPS" -eq 1 ]]; then
      pip_install_requirements "$SCRIPT_DIR/ImageGPS/requirements.txt"
      require_imports "${PIP_IMAGEGPS_MAP[@]}"
    fi
  fi

  install_nautilus_files
  check_right_click

  echo
  log "完成。可以用 ./0-Off-init.sh --status 再看一次"
  show_status
  print_later_edits
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
