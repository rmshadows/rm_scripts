#!/bin/bash
# 亮度设置。写到 ~/.config/systweak/brightness.conf，brightness.sh 每次按键都会读。
# 命令行若写了屏幕或方法，仍以命令行为准。
# 改完要抄进 fluxbox：仓库根目录 shared/sync-brightness.sh
# （fluxbox/setup/deploy.sh 在完整仓库里也会先跑它。只拷 fluxbox 文件夹时用已抄好的副本。）
#
#   brightness-setup.sh --apply         部署到 ~/.local，并写入 Ctrl+Super+左/右
#   brightness-setup.sh --undo          只去掉本次加的亮度快捷键和安装副本
#   brightness-setup.sh --reconfigure   重新走检测、选择、测试
#   brightness-setup.sh --status
# 不带参数时进入重新配置。向导先问缺的程序要不要 apt 安装，再进入检测和选择。
set -u

HERE="$(dirname "$(readlink -f "$0")")"
ENGINE="$HERE/brightness.sh"
CONF="${XDG_CONFIG_HOME:-$HOME/.config}/systweak/brightness.conf"
INSTALL_DIR="${HOME}/.local/share/systweak/brightness"
BIN_DIR="${HOME}/.local/bin"
BIN="${BIN_DIR}/systweak-brightness"
SETUP_BIN="${BIN_DIR}/systweak-brightness-setup"
BACKUP_DIR="${SYSTWEAK_BACKUP:-$HOME/.systweak-backup}/brightness"
FIRST=0
ACTION="wizard"

C_RESET='' C_BOLD='' C_DIM='' C_RED='' C_GREEN='' C_YELLOW='' C_BLUE='' C_CYAN=''

setup_colors() {
  C_RESET=''; C_BOLD=''; C_DIM=''
  C_RED=''; C_GREEN=''; C_YELLOW=''; C_BLUE=''; C_CYAN=''
  [[ -t 1 ]] || return 0
  [[ -z "${NO_COLOR:-}" ]] || return 0
  C_RESET=$'\033[0m'
  C_BOLD=$'\033[1m'
  C_DIM=$'\033[2m'
  C_RED=$'\033[31m'
  C_GREEN=$'\033[32m'
  C_YELLOW=$'\033[33m'
  C_BLUE=$'\033[34m'
  C_CYAN=$'\033[36m'
}

die() { echo "${C_RED}[x]${C_RESET} $*" >&2; exit 1; }

step_title() { echo; echo "${C_BOLD}${C_CYAN}$*${C_RESET}"; }
block() { echo; echo "${C_BOLD}$1${C_RESET}"; }

# 显示宽度：ASCII 算 1，其余算 2。用来把列表对齐。
cols_width() {
  local s="$1" i c n=0
  for ((i = 0; i < ${#s}; i++)); do
    c=${s:i:1}
    if [[ "$c" == [[:ascii:]] ]]; then n=$((n + 1)); else n=$((n + 2)); fi
  done
  printf '%s' "$n"
}
col() {
  local text="$1" width="$2" gap
  gap=$((width - $(cols_width "$text")))
  ((gap < 0)) && gap=0
  printf '%s%*s' "$text" "$gap" ''
}

# 菜单和热键都没有终端。把自己放进一个终端里再问。
open_terminal() {
  local cmd desk="${XDG_CURRENT_DESKTOP:-}"
  cmd=$(printf '%q ' bash "$0" --inside "$@")
  if [[ "${desk,,}" == *gnome* ]] && command -v gnome-terminal >/dev/null 2>&1; then
    exec gnome-terminal -- bash "$0" --inside "$@"
  elif command -v xfce4-terminal >/dev/null 2>&1; then
    exec xfce4-terminal --hold -e "$cmd"
  elif command -v x-terminal-emulator >/dev/null 2>&1; then
    exec x-terminal-emulator -e bash "$0" --inside "$@"
  elif command -v xterm >/dev/null 2>&1; then
    exec xterm -e bash "$0" --inside "$@"
  fi
  die "没有终端，无法打开向导。请安装 gnome-terminal、xfce4-terminal 或 xterm 后重试。"
}

if [[ "${1:-}" == --inside ]]; then
  shift
fi
case "${1:-}" in
  --first) FIRST=1; ACTION="wizard"; shift ;;
  --reconfigure|reconfigure) ACTION="wizard"; shift ;;
  --apply|apply|--keys) ACTION="apply"; shift ;;
  --undo|undo|--uninstall|uninstall) ACTION="undo"; shift ;;
  --status|status) ACTION="status"; shift ;;
  -h|--help|help) ACTION="help"; shift ;;
  "") ACTION="wizard" ;;
  *) die "未知参数: $1（见 --help）" ;;
esac
if [[ "$ACTION" == wizard && ! -t 0 ]]; then
  open_terminal ${FIRST:+--first}
fi
if [[ "$ACTION" == wizard || "$ACTION" == apply ]]; then
  if [[ ! -e "$ENGINE" ]]; then
    die "找不到 $ENGINE"
  elif [[ ! -x "$ENGINE" ]]; then
    die "$ENGINE 没有执行权限。先执行 chmod +x $ENGINE"
  fi
fi

declare -A METHOD=()
declare -A DDCBUS=()
SCREEN="pointer"
PERCENT="10"

load_conf() {
  METHOD=()
  DDCBUS=()
  SCREEN="pointer"
  PERCENT="10"
  [[ -f "$CONF" ]] || return 0
  local line key val
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%%#*}"
    [[ "$line" == *=* ]] || continue
    key="${line%%=*}"
    val="${line#*=}"
    key="${key// /}"
    case "$key" in
      screen) SCREEN="$val" ;;
      percent) [[ "$val" =~ ^[0-9]+$ ]] && PERCENT="$val" ;;
      method.*) METHOD["${key#method.}"]="$val" ;;
      ddcbus.*) [[ "$val" =~ ^[0-9]+$ ]] && DDCBUS["${key#ddcbus.}"]="$val" ;;
    esac
  done <"$CONF"
}

save_conf() {
  local name dir
  dir="$(dirname "$CONF")"
  mkdir -p "$dir"
  {
    echo "# 亮度设置。brightness.sh 读取。screen=pointer|primary|first|输出名"
    echo "screen=$SCREEN"
    echo "percent=$PERCENT"
    for name in $(printf '%s\n' "${!METHOD[@]}" | LC_ALL=C sort); do
      [[ -n "${METHOD[$name]:-}" && "${METHOD[$name]}" != auto ]] || continue
      echo "method.$name=${METHOD[$name]}"
    done
    # 手工指定的 i2c 总线号要能穿过向导被保留下来。
    for name in $(printf '%s\n' "${!DDCBUS[@]}" | LC_ALL=C sort); do
      [[ -n "${DDCBUS[$name]:-}" ]] || continue
      echo "ddcbus.$name=${DDCBUS[$name]}"
    done
  } >"$CONF"
}

eng() { BRIGHTNESS_SKIP_WIZARD=1 BRIGHTNESS_CONF="$CONF" "$ENGINE" "$@"; }

# 名字、宽x高+x+y、是否主屏 yes/no
screen_rows() {
  xrandr --current 2>/dev/null | awk '
    $2 == "connected" {
      name = $1
      geom = $3
      primary = "no"
      if ($3 == "primary") { geom = $4; primary = "yes" }
      if (geom ~ /^[0-9]+x[0-9]+\+[0-9]+\+[0-9]+/)
        print name, geom, primary
    }
  '
}

screen_kind() {
  case "$1" in
    eDP*|LVDS*|DSI*) printf '%s\n' "笔记本内屏" ;;
    *) printf '%s\n' "外接显示器" ;;
  esac
}

method_plain() {
  case "$1" in
    brightnessctl) printf '%s\n' "内屏背光" ;;
    ddcutil) printf '%s\n' "显示器自己的亮度" ;;
    xrandr) printf '%s\n' "画面加减" ;;
    *) printf '%s\n' "还不知道" ;;
  esac
}

method_tag() {
  case "$1" in
    brightnessctl|ddcutil|xrandr) printf '%s · %s\n' "$1" "$(method_plain "$1")" ;;
    *) printf '%s\n' "还不知道" ;;
  esac
}

method_note() {
  case "$1" in
    brightnessctl) printf '%s\n' "改这块屏背后的灯，只对笔记本内屏有效。" ;;
    ddcutil) printf '%s\n' "改显示器硬件上的亮度，要显示器肯回答。" ;;
    xrandr) printf '%s\n' "不改灯。1.0 是原来的画面，可以再亮，也可以再暗。改分辨率或重新插上后会回到 1.0。" ;;
  esac
}

rule_plain() {
  case "$1" in
    pointer) printf '%s\n' "鼠标所在的屏" ;;
    primary) printf '%s\n' "主屏" ;;
    first) printf '%s\n' "列表里的第一块" ;;
    *) printf '%s\n' "固定 $1" ;;
  esac
}

picked() { eng which "$1" 2>/dev/null || true; }

detected_method() {
  eng routes 2>/dev/null | awk -v n="$1" '$1==n { print $2; exit }'
}

# 先试检测出的那条。n 换下一条：brightnessctl、ddcutil、xrandr 里还没试过的。
# 回车接受当前这条。跟着检测走的那条不写死；换过的才写死。
try_schemes() {
  local screen="$1" detected m key rest cur=0 total tag mark
  local -a methods=()
  detected=$(detected_method "$screen")
  [[ -n "$detected" ]] || detected=xrandr
  methods=("$detected")
  for m in brightnessctl ddcutil xrandr; do
    [[ "$m" == "$detected" ]] || methods+=("$m")
  done
  total=${#methods[@]}
  while true; do
    tag=$(method_tag "${methods[$cur]}")
    if [[ "${methods[$cur]}" == "$detected" ]]; then
      mark="预选，第 $((cur + 1))/${total} 条"
    else
      mark="第 $((cur + 1))/${total} 条"
    fi
    echo
    block "${C_YELLOW}测试  ${screen}"
    echo "  正在试  ${C_BOLD}${tag}${C_RESET}    ${C_DIM}${mark}${C_RESET}"
    echo "  ${C_RED}${C_BOLD}-${C_RESET} 或 ${C_RED}←${C_RESET}  变暗"
    echo "  ${C_GREEN}${C_BOLD}+${C_RESET} 或 ${C_GREEN}→${C_RESET}  变亮"
    echo "  ${C_YELLOW}${C_BOLD}n${C_RESET}  这条不行，换下一条"
    echo "  回车  就用这条"
    echo "  ${C_DIM}先按 -。画面已经最亮时，加号看不出变化。${C_RESET}"
    while true; do
      IFS= read -rsn1 key || exit 1
      if [[ -z "$key" ]]; then
        echo
        if [[ "${methods[$cur]}" == "$detected" ]]; then
          unset "METHOD[$screen]"
        else
          METHOD["$screen"]="${methods[$cur]}"
        fi
        return 0
      fi
      if [[ "$key" == $'\e' ]]; then
        rest=""
        IFS= read -rsn2 -t 0.05 rest || true
        key+="$rest"
      fi
      case "$key" in
        "-"|$'\e[D'|$'\eOD')
          echo "${C_RED}${C_BOLD}变暗${C_RESET}  ${tag}"
          eng 0 "$screen" "${methods[$cur]}" || echo "${C_RED}这条没有变暗。按 n 换下一条。${C_RESET}"
          ;;
        "+"|$'\e[C'|$'\eOC')
          echo "${C_GREEN}${C_BOLD}变亮${C_RESET}  ${tag}"
          eng 1 "$screen" "${methods[$cur]}" || echo "${C_RED}这条没有变亮。按 n 换下一条。${C_RESET}"
          ;;
        n|N)
          cur=$(((cur + 1) % total))
          break
          ;;
      esac
    done
  done
}

# 用户自己加减亮度。回车进入下一步。参数和 brightness.sh 相同，第一项是动作，会被 + / - 替换。
hands_on() {
  local -a args=("$@")
  local key rest
  echo
  block "${C_YELLOW}测试"
  echo "  ${C_RED}${C_BOLD}-${C_RESET} 或 ${C_RED}←${C_RESET}  变暗"
  echo "  ${C_GREEN}${C_BOLD}+${C_RESET} 或 ${C_GREEN}→${C_RESET}  变亮"
  echo "  回车  下一步"
  echo "  ${C_DIM}先按 -，确认这块屏在变。${C_RESET}"
  while true; do
    IFS= read -rsn1 key || exit 1
    if [[ -z "$key" ]]; then
      echo
      return 0
    fi
    if [[ "$key" == $'\e' ]]; then
      rest=""
      IFS= read -rsn2 -t 0.05 rest || true
      key+="$rest"
    fi
    case "$key" in
      "-"|$'\e[D'|$'\eOD')
        args[0]=0
        echo "${C_RED}${C_BOLD}变暗${C_RESET}"
        eng "${args[@]}" || echo "${C_RED}没有变暗。${C_RESET}"
        ;;
      "+"|$'\e[C'|$'\eOC')
        args[0]=1
        echo "${C_GREEN}${C_BOLD}变亮${C_RESET}"
        eng "${args[@]}" || echo "${C_RED}没有变亮。${C_RESET}"
        ;;
    esac
  done
}

step_screen() {
  local choice name target now_pointer now_primary now_first count method w h
  local pre_choice kind pri mouse plain
  while true; do
    step_title "步骤 2  按键调哪块屏"
    now_pointer=$(picked pointer)
    now_primary=$(picked primary)
    now_first=$(picked first)
    count=0
    block "${C_BLUE}检测结果"
    echo "  $(col 名字 18) $(col 类型 6) $(col 分辨率 12) $(col 主屏 6) $(col 鼠标 6) 命令"
    while read -r name geom primary; do
      [[ -n "$name" ]] || continue
      count=$((count + 1))
      method=$(detected_method "$name")
      w=${geom%%x*}; h=${geom#*x}; h=${h%%+*}
      kind=$(screen_kind "$name")
      [[ "$kind" == 笔记本内屏 ]] && kind="内屏" || kind="外接"
      [[ "$primary" == yes ]] && pri="是" || pri="—"
      [[ "$name" == "$now_pointer" ]] && mouse="在" || mouse="—"
      plain=$(method_tag "$method")
      echo "  $(col "$name" 18) $(col "$kind" 6) $(col "${w}×${h}" 12) $(col "$pri" 6) $(col "$mouse" 6) ${plain}"
    done < <(screen_rows)
    if [[ "$count" -eq 0 ]]; then
      echo "  ${C_YELLOW}现在没有连着的屏幕。${C_RESET}"
      return 0
    fi
    case "$SCREEN" in
      pointer) pre_choice=1 ;;
      primary) pre_choice=2 ;;
      first) pre_choice=3 ;;
      *) pre_choice=4 ;;
    esac
    target=$(picked "$SCREEN")
    block "${C_GREEN}预选"
    echo "  ${C_GREEN}${C_BOLD}${pre_choice}${C_RESET}  $(col "$(rule_plain "$SCREEN")" 16)${target:-没有}"
    block "${C_YELLOW}选择"
    echo "  $(col 编号 4) $(col 规则 16) $(col 现在会调 18) 多一块屏时"
    echo "  $(col 1 4) $(col 鼠标所在的屏 16) $(col "${now_pointer:-没有}" 18) 跟鼠标"
    echo "  $(col 2 4) $(col 主屏 16) $(col "${now_primary:-没有}" 18) 跟主屏"
    echo "  $(col 3 4) $(col 列表第一块 16) $(col "${now_first:-没有}" 18) 跟第一块"
    echo "  $(col 4 4) $(col 固定名字 16) $(col "" 18) 只调你写的名字"
    read -r -p "${C_BOLD}编号，回车用 ${pre_choice}: ${C_RESET}" choice || exit 1
    [[ -n "$choice" ]] || choice="$pre_choice"
    case "$choice" in
      1) SCREEN="pointer" ;;
      2) SCREEN="primary" ;;
      3) SCREEN="first" ;;
      4)
        read -r -p "名字（检测结果第一列）: " name || continue
        [[ -n "${name:-}" ]] || continue
        SCREEN="$name"
        ;;
      *) echo "${C_YELLOW}请输入 1 到 4，或直接回车。${C_RESET}"; continue ;;
    esac
    target=$(picked "$SCREEN")
    [[ -n "$target" ]] || { echo "没有选出屏幕。"; continue; }
    try_schemes "$target"
    save_conf
    break
  done
}

step_percent() {
  local choice target method
  while true; do
    step_title "步骤 3  每次按键调多少"
    block "${C_BLUE}检测结果"
    echo "  ${PERCENT}%"
    block "${C_GREEN}预选"
    echo "  ${C_GREEN}${C_BOLD}${PERCENT}%${C_RESET}"
    block "${C_YELLOW}选择"
    echo "  回车用 ${PERCENT}，或输入数字"
    read -r -p "${C_BOLD}数字，回车用 ${PERCENT}: ${C_RESET}" choice || exit 1
    if [[ -n "$choice" ]]; then
      [[ "$choice" =~ ^[0-9]+$ ]] || { echo "${C_YELLOW}要正整数，例如 5 或 10。${C_RESET}"; continue; }
      PERCENT="$choice"
    fi
    save_conf
    target=$(picked "$SCREEN")
    [[ -n "$target" ]] || { echo "没有选出屏幕。"; continue; }
    method="${METHOD[$target]:-}"
    [[ -n "$method" ]] || method=$(detected_method "$target")
    echo "  这条用 $(method_tag "$method")"
    hands_on 0 "$target" "$method"
    break
  done
}

confirm_save() {
  local name ans kind
  echo
  block "${C_YELLOW}确认写入"
  echo "  $(col 屏幕 18) $(rule_plain "$SCREEN")"
  echo "  $(col 步长 18) ${PERCENT}%"
  while read -r name _; do
    [[ -n "$name" ]] || continue
    if [[ -n "${METHOD[$name]:-}" ]]; then
      kind=$(method_tag "${METHOD[$name]}")
    else
      kind="跟着检测（$(method_tag "$(detected_method "$name")")）"
    fi
    echo "  $(col "$name" 18) $kind"
  done < <(screen_rows)
  echo
  read -r -p "${C_BOLD}回车写入配置，n 放弃: ${C_RESET}" ans || ans=n
  [[ -z "$ans" || "$ans" == y || "$ans" == Y ]]
}

# 列出缺的命令。用户决定装或不装之后，才进入后面的配置。
offer_packages() {
  local cmd pkg use ans state
  local -a missing_pkg=()
  step_title "步骤 1  缺的程序"
  block "${C_BLUE}检测结果"
  echo "  $(col 命令 16) $(col 软件包 22) $(col 状态 6) 用来"
  while IFS='|' read -r cmd pkg use; do
    [[ -n "$cmd" ]] || continue
    if command -v "$cmd" >/dev/null 2>&1; then
      state=$(col "已有" 6)
      echo "  $(col "$cmd" 16) $(col "$pkg" 22) ${C_GREEN}${state}${C_RESET} $use"
    else
      state=$(col "没有" 6)
      echo "  $(col "$cmd" 16) $(col "$pkg" 22) ${C_YELLOW}${state}${C_RESET} $use"
      missing_pkg+=("$pkg")
    fi
  done << 'EOF'
xrandr|x11-xserver-utils|列出屏幕，并用画面加减亮度
brightnessctl|brightnessctl|笔记本内屏背光
ddcutil|ddcutil|显示器自己的亮度
xdotool|xdotool|判断鼠标在哪块屏
EOF
  if [[ "${#missing_pkg[@]}" -eq 0 ]]; then
    echo
    echo "  ${C_GREEN}这些程序都在。${C_RESET}"
  else
    block "${C_GREEN}预选"
    echo "  apt 安装 ${missing_pkg[*]}"
    block "${C_YELLOW}选择"
    echo "  回车安装。n 不装。"
    echo "  ${C_DIM}装或不装，都继续后面的配置。${C_RESET}"
    read -r -p "${C_BOLD}回车安装，n 不装: ${C_RESET}" ans || ans=n
    if [[ -z "$ans" || "$ans" == y || "$ans" == Y ]]; then
      if ! command -v apt-get >/dev/null 2>&1 || ! command -v sudo >/dev/null 2>&1; then
        echo "${C_YELLOW}没有 apt-get 或 sudo，没有安装。继续配置。${C_RESET}"
      else
        echo "正在安装：${missing_pkg[*]}"
        if sudo DEBIAN_FRONTEND=noninteractive apt-get install -y "${missing_pkg[@]}"; then
          echo "${C_GREEN}安装结束。${C_RESET}"
        else
          echo "${C_YELLOW}安装没有完成。继续配置。${C_RESET}"
        fi
      fi
    else
      echo "不安装。继续配置。"
    fi
  fi
  local i2c_grp=""
  if compgen -G /dev/i2c-* >/dev/null; then
    i2c_grp=$(ls -l /dev/i2c-* 2>/dev/null | awk 'NR==1 { print $4 }')
  fi
  if command -v ddcutil >/dev/null 2>&1 && [[ -n "$i2c_grp" ]] && ! id -nG | tr ' ' '\n' | grep -qx "$i2c_grp"; then
    echo
    echo "  ${C_YELLOW}ddcutil 在，但当前用户不在 $i2c_grp 组，打不开 /dev/i2c-*。${C_RESET}"
    echo "  这不是软件包。组名以 ls -l /dev/i2c-* 为准，加入后要重新登录才读得到显示器亮度。"
    read -r -p "${C_BOLD}回车加入 $i2c_grp 组，n 不加入: ${C_RESET}" ans || ans=n
    if [[ -z "$ans" || "$ans" == y || "$ans" == Y ]]; then
      if sudo usermod -aG "$i2c_grp" "$USER"; then
        echo "${C_GREEN}已加入 $i2c_grp 组。这次登录仍然读不到，重新登录后再检测。${C_RESET}"
      else
        echo "${C_YELLOW}没有加入 $i2c_grp 组。继续配置。${C_RESET}"
      fi
    else
      echo "不加入。继续配置。"
    fi
  fi
}

wizard() {
  local real="$CONF" work
  work=$(mktemp)
  CONF="$work"
  # 退出时 work 已经离开函数，不能再写 "$work"。
  trap "rm -f $(printf '%q' "$work")" EXIT
  save_conf
  offer_packages
  eng 3 >/dev/null || true
  step_screen
  step_percent
  if confirm_save; then
    CONF="$real"
    save_conf
    echo
    echo "${C_GREEN}${C_BOLD}已写入${C_RESET} $real"
    cmd_apply
    echo "之后 ${C_BOLD}Ctrl+Super+左/右${C_RESET} 会按这些选择调亮度。"
  else
    echo
    echo "${C_YELLOW}没有写入配置。${C_RESET}"
  fi
}

# 快捷键直接链到这一份脚本。改 systweak/brightness 里的文件即可，不用再复制。
install_tree() {
  mkdir -p "$BIN_DIR" "$BACKUP_DIR"
  ln -sfn "$(readlink -f "$HERE/brightness.sh")" "$BIN"
  ln -sfn "$(readlink -f "$HERE/brightness-setup.sh")" "$SETUP_BIN"
  rm -f "$INSTALL_DIR/brightness.sh" "$INSTALL_DIR/brightness-setup.sh"
  rmdir "$INSTALL_DIR" 2>/dev/null || true
  echo "命令: $BIN -> $(readlink -f "$BIN")"
}

cmd_apply() {
  install_tree
  if command -v gsettings >/dev/null 2>&1; then
    install_gnome_keys "$BIN" || echo "GNOME 快捷键没有写成。请在 GNOME 会话里再运行一次 --apply。"
  else
    echo "没有 gsettings，跳过 GNOME。"
  fi
  if command -v xfconf-query >/dev/null 2>&1; then
    install_xfce_keys "$BIN" || echo "XFCE 快捷键没有写成。请在 XFCE 会话里再运行一次 --apply。"
  else
    echo "没有 xfconf-query，跳过 XFCE。"
  fi
  patch_fluxbox_keys "$BIN" "$SETUP_BIN"
  if [[ ! -f "$CONF" ]]; then
    echo "还没选屏幕和方法。第一次按快捷键，或执行 --reconfigure，会打开向导。"
  fi
}

# 自定义快捷键只许追加亮度这两条。写启用列表时，原来的每一条都必须还在。
# 少一条、读失败，都不写。卸载只拿掉亮度这两条。
gnome_list_prefix="/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings"
GNOME_LIST_READ_OK=0
GNOME_DUMP_OK=0
GNOME_DIR_OK=0

gnome_is_ours() {
  [[ "$1" == */systweak-brightness-down/ || "$1" == */systweak-brightness-up/ ]]
}

gnome_custom_paths() {
  local prefix="$gnome_list_prefix"
  local name section dump
  local -a found=()
  GNOME_LIST_READ_OK=0
  GNOME_DUMP_OK=0
  GNOME_DIR_OK=0
  if dump=$(dconf dump "${prefix}/" 2>/dev/null); then
    GNOME_LIST_READ_OK=1
    GNOME_DUMP_OK=1
    while IFS= read -r section; do
      [[ -n "$section" ]] && found+=("${prefix}/${section}/")
    done < <(printf '%s\n' "$dump" | sed -n 's/^\[\([^]]*\)\]$/\1/p')
  fi
  if dconf list "${prefix}/" >/dev/null 2>&1; then
    GNOME_LIST_READ_OK=1
    GNOME_DIR_OK=1
    while IFS= read -r name; do
      [[ -n "$name" ]] && found+=("${prefix}/${name}")
    done < <(dconf list "${prefix}/" 2>/dev/null)
  fi
  while IFS= read -r name; do
    [[ -n "$name" ]] && found+=("$name")
  done < <(gsettings get org.gnome.settings-daemon.plugins.media-keys custom-keybindings 2>/dev/null \
    | grep -oE "${prefix}/[^']+/" || true)
  if [[ "${#found[@]}" -eq 0 ]]; then
    return 0
  fi
  printf '%s\n' "${found[@]}" | awk 'NF && !seen[$0]++'
}

# 必须在当前 shell 里调用。放进 $() 或进程替换会丢掉读取结果标记。
gnome_load_paths() {
  local tmp
  tmp=$(mktemp)
  gnome_custom_paths >"$tmp"
  mapfile -t "$1" <"$tmp"
  rm -f "$tmp"
}

gnome_set_custom_list() {
  local p joined=""
  local -a want=("$@") foreign=() current=()
  gnome_load_paths current
  if [[ "$GNOME_LIST_READ_OK" -ne 1 || "$GNOME_DUMP_OK" -ne 1 || "$GNOME_DIR_OK" -ne 1 ]]; then
    echo "没有同时读到现有的自定义快捷键，没有改列表。" >&2
    return 1
  fi
  if [[ "${#current[@]}" -gt 0 ]]; then
    for p in "${current[@]}"; do
      gnome_is_ours "$p" || foreign+=("$p")
    done
  fi
  if [[ "${#foreign[@]}" -gt 0 ]]; then
    local one found
    for p in "${foreign[@]}"; do
      found=0
      if [[ "${#want[@]}" -gt 0 ]]; then
        for one in "${want[@]}"; do
          [[ "$one" == "$p" ]] && found=1
        done
      fi
      if [[ "$found" -ne 1 ]]; then
        echo "拒绝改快捷键列表：会清掉原来的 ${p}" >&2
        return 1
      fi
    done
  fi
  if [[ "${#want[@]}" -eq 0 ]]; then
    if [[ "${#foreign[@]}" -gt 0 ]]; then
      echo "拒绝把自定义快捷键写成空的。" >&2
      return 1
    fi
    gsettings set org.gnome.settings-daemon.plugins.media-keys custom-keybindings "@as []"
    return
  fi
  for p in "${want[@]}"; do
    joined+="'$p', "
  done
  gsettings set org.gnome.settings-daemon.plugins.media-keys custom-keybindings "[${joined%, }]"
}

install_gnome_keys() {
  local bin="$1"
  local schema="org.gnome.settings-daemon.plugins.media-keys"
  local item="org.gnome.settings-daemon.plugins.media-keys.custom-keybinding"
  local prefix="$gnome_list_prefix"
  local down="$prefix/systweak-brightness-down/"
  local up="$prefix/systweak-brightness-up/"
  local p
  local -a paths=()
  gnome_load_paths paths
  if [[ "$GNOME_LIST_READ_OK" -ne 1 ]]; then
    echo "读不到现有的自定义快捷键，没有改。" >&2
    return 1
  fi
  for p in "$down" "$up"; do
    local one seen=0
    if [[ "${#paths[@]}" -gt 0 ]]; then
      for one in "${paths[@]}"; do
        [[ "$one" == "$p" ]] && seen=1
      done
    fi
    [[ "$seen" -eq 1 ]] || paths+=("$p")
  done
  gnome_set_custom_list "${paths[@]}" || return 1
  gsettings set "${item}:${down}" name "亮度减少" || return 1
  gsettings set "${item}:${down}" command "$bin 0" || return 1
  gsettings set "${item}:${down}" binding "<Control><Super>Left" || return 1
  gsettings set "${item}:${up}" name "亮度增加" || return 1
  gsettings set "${item}:${up}" command "$bin 1" || return 1
  gsettings set "${item}:${up}" binding "<Control><Super>Right" || return 1
  echo "GNOME：Ctrl+Super+左 减，Ctrl+Super+右 增"
}

install_xfce_keys() {
  local bin="$1" key cmd prop cur side file label
  local set_left=0 set_right=0
  if ! timeout 2 xfconf-query -c xfce4-keyboard-shortcuts -l >/dev/null 2>&1; then
    echo "当前没有 XFCE 会话，跳过 XFCE 快捷键。"
    return 0
  fi
  mkdir -p "$BACKUP_DIR"
  for key in "<Control><Super>Left" "<Control><Super>Right"; do
    if [[ "$key" == *Left ]]; then
      cmd="$bin 0"; side="left"; label="Ctrl+Super+左"
    else
      cmd="$bin 1"; side="right"; label="Ctrl+Super+右"
    fi
    prop="/commands/custom/${key}"
    file="$BACKUP_DIR/xfce-${side}.txt"
    cur=$(xfconf-query -c xfce4-keyboard-shortcuts -p "$prop" 2>/dev/null || true)
    if [[ ! -f "$file" ]]; then
      if [[ -z "$cur" || "$cur" == "$cmd" ]]; then
        echo "__absent__" >"$file"
      else
        printf '%s\n' "$cur" >"$file"
      fi
    fi
    if [[ -n "$cur" && "$cur" != "$cmd" && "$cur" != *systweak-brightness* ]]; then
      echo "${C_YELLOW}${label} 已经绑定了：${C_RESET}"
      echo "  $cur"
      echo "没有改这条。要给亮度用，请自己改掉原来的快捷键，再运行一次 --apply。"
      continue
    fi
    if [[ -z "$cur" ]]; then
      xfconf-query -c xfce4-keyboard-shortcuts -p "$prop" -n -t string -s "$cmd"
    else
      xfconf-query -c xfce4-keyboard-shortcuts -p "$prop" -t string -s "$cmd"
    fi
    if [[ "$side" == left ]]; then set_left=1; else set_right=1; fi
  done
  if [[ "$set_left" -eq 1 && "$set_right" -eq 1 ]]; then
    echo "XFCE：Ctrl+Super+左 减，Ctrl+Super+右 增"
  elif [[ "$set_left" -eq 1 ]]; then
    echo "XFCE：Ctrl+Super+左 减"
  elif [[ "$set_right" -eq 1 ]]; then
    echo "XFCE：Ctrl+Super+右 增"
  fi
}

restore_xfce_key() {
  local side="$1" key="$2" file saved prop
  file="$BACKUP_DIR/xfce-${side}.txt"
  prop="/commands/custom/${key}"
  if [[ -f "$file" ]]; then
    saved=$(cat "$file")
  else
    saved="__absent__"
  fi
  local cur
  cur=$(xfconf-query -c xfce4-keyboard-shortcuts -p "$prop" 2>/dev/null || true)
  if [[ "$saved" == __absent__ ]]; then
    [[ "$cur" == *systweak-brightness* ]] || return 0
    xfconf-query -c xfce4-keyboard-shortcuts -p "$prop" -r
  elif [[ -n "$saved" ]]; then
    xfconf-query -c xfce4-keyboard-shortcuts -p "$prop" -t string -s "$saved"
  fi
  rm -f "$file"
}

# xfconf 重置后，频道文件可能还留着旧行。下一次进 XFCE 会把快捷键装回来。
scrub_xfce_xml() {
  local xml="${XDG_CONFIG_HOME:-$HOME/.config}/xfce4/xfconf/xfce-perchannel-xml/xfce4-keyboard-shortcuts.xml"
  [[ -f "$xml" ]] || return 0
  python3 - "$xml" << 'PY'
import pathlib, re, sys
file = pathlib.Path(sys.argv[1])
text = file.read_text()
new = re.sub(
    r'\n[ \t]*<property name="&lt;Control&gt;&lt;Super&gt;(?:Left|Right)" type="string" value="[^"]*systweak-brightness[^"]*"/>',
    "",
    text,
)
if new != text:
    file.write_text(new)
    print("changed")
PY
}

patch_fluxbox_keys() {
  local bin="$1" setup_bin="$2" f note
  mkdir -p "$BACKUP_DIR"
  f="$HOME/.fluxbox/keys"
  if [[ -f "$f" ]]; then
    note=$(python3 - "$f" "$bin" "$BACKUP_DIR/fluxbox-keys.bak" << 'PY'
import pathlib, sys
path, bin, backup = sys.argv[1:]
file = pathlib.Path(path)
text = file.read_text()
out = []
for line in text.splitlines(True):
    if "Control Mod4 Left" in line and "brightness" in line and not line.lstrip().startswith("#"):
        line = f"Control Mod4 Left :ExecCommand {bin} 0\n"
    elif "Control Mod4 Right" in line and "brightness" in line and not line.lstrip().startswith("#"):
        line = f"Control Mod4 Right :ExecCommand {bin} 1\n"
    out.append(line)
new = "".join(out)
if new != text:
    bak = pathlib.Path(backup)
    if not bak.exists():
        bak.write_text(text)
    file.write_text(new)
    print("changed")
PY
)
    [[ "$note" == changed ]] && echo "已更新 ~/.fluxbox/keys。"
  fi
  f="$HOME/.fluxbox/menu"
  [[ -f "$f" ]] || return 0
  note=$(python3 - "$f" "$bin" "$setup_bin" "$BACKUP_DIR/fluxbox-menu.bak" << 'PY'
import pathlib, sys
path, bin, setup, backup = sys.argv[1:]
file = pathlib.Path(path)
text = file.read_text()
lines = []
for line in text.splitlines(True):
    if "brightness.sh 1" in line or "xrandrBrightnessControl.sh 1" in line:
        line = f"    [exec] (Increase - 亮度增加) {{{bin} 1}}\n"
    elif "brightness.sh 0" in line or "xrandrBrightnessControl.sh 0" in line:
        line = f"    [exec] (Decrease - 亮度减少) {{{bin} 0}}\n"
    elif "brightness-setup.sh" in line:
        line = f"    [exec] (Configure - 重新配置) {{{setup} --reconfigure}}\n"
    lines.append(line)
new = "".join(lines)
if new != text:
    bak = pathlib.Path(backup)
    if not bak.exists():
        bak.write_text(text)
    file.write_text(new)
    print("changed")
PY
)
  [[ "$note" == changed ]] && echo "已更新 ~/.fluxbox/menu。"
}

remove_gnome_slots() {
  local item="org.gnome.settings-daemon.plugins.media-keys.custom-keybinding"
  local prefix="$gnome_list_prefix"
  local down="$prefix/systweak-brightness-down/"
  local up="$prefix/systweak-brightness-up/"
  local p
  local -a current=() kept=()
  gnome_load_paths current
  if [[ "$GNOME_LIST_READ_OK" -ne 1 ]]; then
    echo "读不到现有的自定义快捷键，没有改。" >&2
    return 1
  fi
  if [[ "${#current[@]}" -gt 0 ]]; then
    for p in "${current[@]}"; do
      [[ "$p" == "$down" || "$p" == "$up" ]] && continue
      kept+=("$p")
    done
  fi
  if [[ "${#kept[@]}" -eq 0 ]]; then
    gnome_set_custom_list || return 1
  else
    gnome_set_custom_list "${kept[@]}" || return 1
  fi
  local slot
  for slot in "$down" "$up"; do
    gsettings reset "${item}:${slot}" name >/dev/null 2>&1 || true
    gsettings reset "${item}:${slot}" command >/dev/null 2>&1 || true
    gsettings reset "${item}:${slot}" binding >/dev/null 2>&1 || true
  done
}

remove_install_tree() {
  local link target
  for link in "$BIN" "$SETUP_BIN"; do
    [[ -L "$link" ]] || continue
    target=$(readlink -f "$link" 2>/dev/null || true)
    if [[ "$target" == "$INSTALL_DIR/"* || "$target" == *"/systweak/brightness/"* ]]; then
      rm -f "$link"
    fi
  done
  rm -f "$INSTALL_DIR/brightness.sh" "$INSTALL_DIR/brightness-setup.sh"
  rmdir "$INSTALL_DIR" 2>/dev/null || true
  rmdir "${HOME}/.local/share/systweak" 2>/dev/null || true
}

cmd_undo() {
  if command -v gsettings >/dev/null 2>&1; then
    remove_gnome_slots && echo "已去掉 GNOME 的亮度快捷键。"
  fi
  if command -v xfconf-query >/dev/null 2>&1 \
    && timeout 2 xfconf-query -c xfce4-keyboard-shortcuts -l >/dev/null 2>&1; then
    restore_xfce_key left "<Control><Super>Left"
    restore_xfce_key right "<Control><Super>Right"
    echo "已去掉 XFCE 的亮度快捷键。"
  fi
  sleep 0.3
  scrub_xfce_xml >/dev/null || true
  sleep 0.3
  scrub_xfce_xml >/dev/null || true
  if [[ -f "$HOME/.fluxbox/keys" ]]; then
    python3 - "$HOME/.fluxbox/keys" "$BACKUP_DIR/fluxbox-keys.bak" << 'PY'
import pathlib, sys
path, backup = sys.argv[1:]
file = pathlib.Path(path)
lines = file.read_text().splitlines(True)
def brightness_key(line):
    return (not line.lstrip().startswith("#")
            and "brightness" in line
            and ("Control Mod4 Left" in line or "Control Mod4 Right" in line))
old = []
bak = pathlib.Path(backup)
if bak.exists():
    old = [line for line in bak.read_text().splitlines(True) if brightness_key(line)]
out, put = [], False
changed = False
for line in lines:
    if brightness_key(line):
        changed = True
        if old and not put:
            out.extend(old)
            put = True
        continue
    out.append(line)
if changed:
    file.write_text("".join(out))
PY
    rm -f "$BACKUP_DIR/fluxbox-keys.bak"
    echo "已去掉 Fluxbox 里本次加的亮度快捷键。"
  fi
  if [[ -f "$HOME/.fluxbox/menu" ]]; then
    python3 - "$HOME/.fluxbox/menu" "$BACKUP_DIR/fluxbox-menu.bak" << 'PY'
import pathlib, sys
path, backup = sys.argv[1:]
file = pathlib.Path(path)
lines = file.read_text().splitlines(True)
def brightness_item(line):
    return ("brightness.sh" in line or "xrandrBrightnessControl.sh" in line
            or "brightness-setup.sh" in line)
old = []
bak = pathlib.Path(backup)
if bak.exists():
    old = [line for line in bak.read_text().splitlines(True) if brightness_item(line)]
out, put = [], False
changed = False
for line in lines:
    if brightness_item(line):
        changed = True
        if old and not put:
            out.extend(old)
            put = True
        continue
    out.append(line)
if changed:
    file.write_text("".join(out))
PY
    rm -f "$BACKUP_DIR/fluxbox-menu.bak"
    echo "已去掉 Fluxbox 菜单里本次加的亮度项。"
  fi
  if [[ -f "$CONF" ]]; then
    mkdir -p "$BACKUP_DIR"
    cp -a "$CONF" "$BACKUP_DIR/brightness.conf.bak"
    rm -f "$CONF"
    echo "已卸下配置，副本在 $BACKUP_DIR/brightness.conf.bak"
  fi
  rm -f "${XDG_CACHE_HOME:-$HOME/.cache}/systweak-brightness/routes" \
    "${XDG_CACHE_HOME:-$HOME/.cache}/systweak-brightness/wizard.lock"
  rmdir "${XDG_CACHE_HOME:-$HOME/.cache}/systweak-brightness" 2>/dev/null || true
  remove_install_tree
  echo "已卸载。仓库里的脚本还在，要再用执行 --apply。"
}

cmd_status() {
  if [[ -L "$BIN" && -x "$BIN" ]]; then
    echo "部署: 已安装"
    echo "命令: $BIN -> $(readlink -f "$BIN")"
  else
    echo "部署: 未安装"
    echo "命令: 未接入 $BIN"
  fi
  if [[ -f "$CONF" ]]; then
    echo "配置: $CONF"
    sed -n '1,20p' "$CONF"
  else
    echo "配置: 还没有（--reconfigure 来写）"
  fi
  if command -v gsettings >/dev/null 2>&1; then
    echo "GNOME 减: $(gsettings get org.gnome.settings-daemon.plugins.media-keys.custom-keybinding:/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/systweak-brightness-down/ binding 2>/dev/null || echo 未设置)"
    echo "GNOME 增: $(gsettings get org.gnome.settings-daemon.plugins.media-keys.custom-keybinding:/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/systweak-brightness-up/ binding 2>/dev/null || echo 未设置)"
  fi
  if command -v xfconf-query >/dev/null 2>&1; then
    echo "XFCE 减: $(xfconf-query -c xfce4-keyboard-shortcuts -p '/commands/custom/<Control><Super>Left' 2>/dev/null || echo 未设置)"
    echo "XFCE 增: $(xfconf-query -c xfce4-keyboard-shortcuts -p '/commands/custom/<Control><Super>Right' 2>/dev/null || echo 未设置)"
  fi
}

usage() {
  cat <<EOF
用法: brightness-setup.sh <命令>

  --apply         部署到 ~/.local，写入 Ctrl+Super+左/右
  --undo          只去掉本次加的亮度快捷键和安装副本
  --reconfigure   重新走检测、选择、测试
  --status        看部署、快捷键和配置
  --help

不带参数时进入重新配置。向导结束也会再部署一次。
EOF
}

setup_colors

case "$ACTION" in
  apply) cmd_apply ;;
  undo) cmd_undo ;;
  status) cmd_status ;;
  help) usage ;;
  wizard)
    load_conf
    wizard
    ;;
esac
