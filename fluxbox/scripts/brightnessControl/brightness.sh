#!/bin/bash
# 按屏幕调亮度。GNOME、XFCE、Fluxbox 共用。默认自动选方法，也可以手动指定屏幕和方法。
# 部署、卸载、重新配置：brightness-setup.sh --apply | --undo | --reconfigure
#
#   brightness.sh [动作] [屏幕] [方法]
# 动作：0|down 减    1|up 增    2|reset 回到最亮    3 清掉检测缓存
#       不写动作则只打印将要用的方法
# 屏幕：xrandr 的输出名，如 eDP-1、HDMI-A-0。不写则看设置文件
# 方法：brightnessctl | ddcutil | xrandr。命令行优先于设置文件。
#       第二个参数若直接是方法名，就当成没指定屏幕。
#
# 设置文件（brightness-setup.sh 来改）：
#   ${XDG_CONFIG_HOME:-$HOME/.config}/systweak/brightness.conf
#   screen=pointer|primary|first|某个输出名
#   percent=10
#   method.HDMI-A-0=auto|brightnessctl|ddcutil|xrandr
#
# 自动规则：
#   内屏 eDP/LVDS/DSI 且有背光设备 -> brightnessctl
#   外接屏能对上 ddcutil 的 VCP 10（不使用 sudo）-> ddcutil
#   其余 -> xrandr --brightness（只把画面乘暗，不改显示器背光）
# 探测结果按「当前连着哪些屏幕」缓存。换屏幕或执行动作 3 会重测。
set -u

PERCENT="${BRIGHTNESS_PERCENT:-}"
CACHE_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/systweak-brightness"
CACHE_FILE="$CACHE_DIR/routes"
CONF_FILE="${BRIGHTNESS_CONF:-${XDG_CONFIG_HOME:-$HOME/.config}/systweak/brightness.conf}"
CONF_SCREEN="pointer"
declare -gA CONF_METHOD=()

load_conf() {
  [[ -f "$CONF_FILE" ]] || return 0
  local line key val
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%%#*}"
    line="${line#"${line%%[![:space:]]*}"}"
    [[ -n "$line" ]] || continue
    [[ "$line" == *=* ]] || continue
    key="${line%%=*}"
    val="${line#*=}"
    key="${key%"${key##*[![:space:]]}"}"
    val="${val#"${val%%[![:space:]]*}"}"
    val="${val%"${val##*[![:space:]]}"}"
    case "$key" in
      screen) CONF_SCREEN="$val" ;;
      percent)
        [[ "$val" =~ ^[0-9]+$ ]] && CONF_PERCENT="$val"
        ;;
      method.*) CONF_METHOD["${key#method.}"]="$val" ;;
    esac
  done <"$CONF_FILE"
  if [[ -z "$PERCENT" && -n "${CONF_PERCENT:-}" ]]; then
    PERCENT="$CONF_PERCENT"
  fi
}

die() { echo "$*" >&2; exit 1; }

is_internal() {
  case "$1" in
    eDP*|LVDS*|DSI*) return 0 ;;
  esac
  return 1
}

have() { command -v "$1" >/dev/null 2>&1; }

# 已连接输出：名字、宽、高、x、y、是否 primary（yes/no）
connected_outputs() {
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

output_names() {
  connected_outputs | awk '{print $1}'
}

have_backlight() {
  have brightnessctl || return 1
  brightnessctl -c backlight -l >/dev/null 2>&1 || return 1
  brightnessctl -c backlight -l 2>/dev/null | grep -q "class 'backlight'"
}

# 从 ddcutil detect 得到「输出名 总线号」，一行一个。失败则什么都不打印。
ddc_buses() {
  have ddcutil || return 0
  local out
  out=$(ddcutil detect --brief 2>/dev/null) || return 0
  printf '%s\n' "$out" | awk '
    /I2C bus:/ {
      bus = $NF
      sub(/.*i2c-/, "", bus)
    }
    /DRM[_ ]connector:/ {
      conn = $NF
      sub(/^card[0-9]+-/, "", conn)
      if (conn != "" && bus != "") print conn, bus
      bus = ""
    }
  '
}

# 这一路 ddcutil 能否读到亮度。结果写入调用者的 DDC_BUS。
ddc_bus_for() {
  local want="$1" name bus
  DDC_BUS=""
  while read -r name bus; do
    [[ "$name" == "$want" ]] || continue
    if ddcutil --bus="$bus" getvcp 10 --terse >/dev/null 2>&1; then
      DDC_BUS="$bus"
      return 0
    fi
  done < <(ddc_buses)
  return 1
}

connected_key() {
  output_names | LC_ALL=C sort | paste -sd, -
}

load_cache() {
  CACHED_KEY=""
  declare -gA ROUTE=()
  [[ -f "$CACHE_FILE" ]] || return 1
  local line name method extra
  line=$(head -n 1 "$CACHE_FILE")
  [[ "$line" == "connected="* ]] || return 1
  CACHED_KEY="${line#connected=}"
  while read -r name method extra; do
    [[ -n "$name" && "$name" != connected=* ]] || continue
    ROUTE["$name"]="$method ${extra:-}"
  done <"$CACHE_FILE"
}

save_cache() {
  local key="$1"
  shift
  mkdir -p "$CACHE_DIR"
  {
    printf 'connected=%s\n' "$key"
    printf '%s\n' "$@"
  } >"$CACHE_FILE"
}

# 为当前连接的屏幕填 ROUTE[name]="method [bus]"
build_routes() {
  local key name geom primary method bus
  local -a lines=()
  key=$(connected_key)
  declare -gA ROUTE=()
  while read -r name geom primary; do
    [[ -n "$name" ]] || continue
    method="xrandr"
    bus=""
    if is_internal "$name" && have_backlight; then
      method="brightnessctl"
    elif ddc_bus_for "$name"; then
      method="ddcutil"
      bus="$DDC_BUS"
    fi
    ROUTE["$name"]="$method $bus"
    lines+=("$name $method $bus")
  done < <(connected_outputs)
  save_cache "$key" "${lines[@]}"
}

ensure_routes() {
  local key
  key=$(connected_key)
  [[ -n "$key" ]] || die "没有已连接的屏幕。xrandr 看不到输出。"
  if load_cache && [[ "$CACHED_KEY" == "$key" ]]; then
    return 0
  fi
  build_routes
}

pick_output() {
  local want="${1:-}" mode="${2:-pointer}"
  local name geom primary px="" py="" loc w h x y chosen="" primary_name="" first=""
  [[ -n "$want" ]] && { printf '%s\n' "$want"; return 0; }
  if [[ "$mode" == pointer ]] && have xdotool; then
    loc=$(xdotool getmouselocation --shell 2>/dev/null) || true
    px=$(printf '%s\n' "$loc" | awk -F= '$1=="X"{print $2}')
    py=$(printf '%s\n' "$loc" | awk -F= '$1=="Y"{print $2}')
  fi
  while read -r name geom primary; do
    [[ -n "$name" ]] || continue
    [[ -z "$first" ]] && first="$name"
    [[ "$primary" == yes ]] && primary_name="$name"
    [[ -n "$px" && -n "$py" ]] || continue
    w=${geom%%x*}
    h=${geom#*x}; h=${h%%+*}
    x=${geom#*+}; x=${x%%+*}
    y=${geom##*+}
    if (( px >= x && px < x + w && py >= y && py < y + h )); then
      chosen="$name"
      break
    fi
  done < <(connected_outputs)
  case "$mode" in
    primary) printf '%s\n' "${primary_name:-$first}" ;;
    first) printf '%s\n' "$first" ;;
    pointer|"") printf '%s\n' "${chosen:-${primary_name:-$first}}" ;;
    *) printf '%s\n' "$mode" ;;
  esac
}

# 写入 USE_METHOD / USE_BUS。不要放进 $()，否则 die 关不掉主进程。
resolve_route() {
  local name="$1" method bus
  local forced="${FORCE_METHOD:-}"
  read -r method bus <<< "${ROUTE[$name]:-}"
  [[ -n "$method" ]] || die "屏幕不在当前连接里: $name"
  if [[ -z "$forced" && -n "${CONF_METHOD[$name]:-}" && "${CONF_METHOD[$name]}" != auto ]]; then
    forced="${CONF_METHOD[$name]}"
  fi
  if [[ -n "$forced" ]]; then
    method="$forced"
    if [[ "$method" == ddcutil ]]; then
      ddc_bus_for "$name" || die "$name 没有可用的 ddcutil 亮度（VCP 10）。"
      bus="$DDC_BUS"
    fi
    if [[ "$method" == brightnessctl ]] && ! is_internal "$name"; then
      die "brightnessctl 只调内屏背光，不能用于 $name。"
    fi
  fi
  USE_METHOD="$method"
  USE_BUS="$bus"
}

apply_xrandr() {
  local name="$1" action="$2" cur dst step min=0.10 max=1.00
  step=$(awk -v p="$PERCENT" 'BEGIN{printf "%.4f", p/100}')
  cur=$(xrandr --verbose --current 2>/dev/null | awk -v out="$name" '
    $1 == out { hit = 1 }
    hit && /Brightness:/ { print $2; exit }
  ')
  [[ -n "$cur" ]] || cur=1.0
  case "$action" in
    down) dst=$(awk -v c="$cur" -v s="$step" -v m="$min" 'BEGIN{d=c-s; if(d<m)d=m; printf "%.4f", d}') ;;
    up)   dst=$(awk -v c="$cur" -v s="$step" -v m="$max" 'BEGIN{d=c+s; if(d>m)d=m; printf "%.4f", d}') ;;
    reset) dst=$max ;;
  esac
  echo "$name  xrandr  $cur -> $dst"
  xrandr --output "$name" --brightness "$dst"
}

apply_ddc() {
  local name="$1" bus="$2" action="$3"
  case "$action" in
    down) echo "$name  ddcutil 总线 $bus  -$PERCENT"; ddcutil --bus="$bus" setvcp 10 - "$PERCENT" ;;
    up)   echo "$name  ddcutil 总线 $bus  +$PERCENT"; ddcutil --bus="$bus" setvcp 10 + "$PERCENT" ;;
    reset) echo "$name  ddcutil 总线 $bus  100"; ddcutil --bus="$bus" setvcp 10 100 ;;
  esac
}

apply_backlight() {
  local name="$1" action="$2"
  have_backlight || die "没有 backlight 设备，brightnessctl 无法调 $name。"
  case "$action" in
    down) echo "$name  brightnessctl  -${PERCENT}%"; brightnessctl -c backlight set "${PERCENT}%-" ;;
    up)   echo "$name  brightnessctl  +${PERCENT}%"; brightnessctl -c backlight set "+${PERCENT}%" ;;
    reset) echo "$name  brightnessctl  100%"; brightnessctl -c backlight set "100%" ;;
  esac
}

show_status() {
  local name method bus
  ensure_routes
  echo "设置: $CONF_FILE"
  echo "未写屏幕时: $CONF_SCREEN    步长: ${PERCENT}%"
  echo "已连接: $(connected_key)"
  echo "这次会选: $(pick_output "" "$CONF_SCREEN")"
  for name in $(output_names); do
    read -r method bus <<< "${ROUTE[$name]}"
    if [[ -n "${CONF_METHOD[$name]:-}" && "${CONF_METHOD[$name]}" != auto ]]; then
      method="${CONF_METHOD[$name]}（设置）"
    fi
    if [[ "$method" == ddcutil || "$method" == ddcutil* ]]; then
      printf '  %s  %s  总线 %s\n' "$name" "$method" "$bus"
    else
      printf '  %s  %s\n' "$name" "$method"
    fi
  done
}

load_conf
[[ -n "$PERCENT" ]] || PERCENT=10

ACTION="${1:-}"
OUTPUT="${2:-}"
FORCE_METHOD="${3:-}"

if [[ "$OUTPUT" == brightnessctl || "$OUTPUT" == ddcutil || "$OUTPUT" == xrandr ]]; then
  FORCE_METHOD="$OUTPUT"
  OUTPUT=""
fi
case "${FORCE_METHOD:-}" in
  ""|brightnessctl|ddcutil|xrandr) ;;
  *) die "方法只能是 brightnessctl、ddcutil、xrandr（当前: $FORCE_METHOD）" ;;
esac

case "$ACTION" in
  0|down|-) ACTION=down ;;
  1|up|+) ACTION=up ;;
  2|reset) ACTION=reset ;;
  3|recheck)
    rm -f "$CACHE_FILE"
    echo "已清除检测缓存，重新探测。"
    show_status
    exit 0
    ;;
  ""|status) show_status; exit 0 ;;
  which)
    have xrandr || die "没有 xrandr。"
    pick_output "" "${OUTPUT:-$CONF_SCREEN}"
    exit 0
    ;;
  routes)
    have xrandr || die "没有 xrandr。"
    ensure_routes
    for name in $(output_names); do
      read -r method bus <<< "${ROUTE[$name]}"
      printf '%s %s %s\n' "$name" "$method" "${bus:-}"
    done
    exit 0
    ;;
  -h|--help|help)
    sed -n '2,20p' "$0"
    exit 0
    ;;
  *) die "动作只能是 0/down、1/up、2/reset、3（清缓存）。当前: $ACTION" ;;
esac

have xrandr || die "没有 xrandr。"
[[ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]] || die "没有图形会话，xrandr 无法列出屏幕。"

# 还没有设置文件时，第一次加减亮度只打开向导，这次不改亮度。
if [[ ! -f "$CONF_FILE" && "${BRIGHTNESS_SKIP_WIZARD:-}" != 1 ]]; then
  setup="$(dirname "$(readlink -f "$0")")/brightness-setup.sh"
  [[ -x "$setup" ]] || die "还没有设置文件，也找不到 $setup"
  mkdir -p "$CACHE_DIR"
  exec 9>"$CACHE_DIR/wizard.lock"
  flock -n 9 || exit 0
  "$setup" --first
  exit 0
fi

ensure_routes
if [[ -n "$OUTPUT" ]]; then
  chosen=$(pick_output "$OUTPUT")
else
  chosen=$(pick_output "" "$CONF_SCREEN")
fi
[[ -n "$chosen" ]] || die "没有选出屏幕。"
resolve_route "$chosen"

case "$USE_METHOD" in
  brightnessctl) apply_backlight "$chosen" "$ACTION" ;;
  ddcutil) apply_ddc "$chosen" "$USE_BUS" "$ACTION" ;;
  xrandr) apply_xrandr "$chosen" "$ACTION" ;;
  *) die "未知方法: $USE_METHOD" ;;
esac
