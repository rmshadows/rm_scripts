#!/usr/bin/env bash
# 交互管理系统启动项，分三级：
#   1. 当前用户 · 桌面自启动
#      合并 ~/.config/autostart 与 /etc/xdg/autostart（及 $XDG_CONFIG_DIRS）。
#      启用/禁用只写用户目录：系统项被禁用时复制一份并设 Hidden=true，
#      同时写 X-GNOME-Autostart-enabled=false。不改 /etc，也不动软件包自带文件。
#   2. 当前用户 · systemd 用户服务（systemctl --user）
#   3. 系统 · systemd 开机服务（sudo systemctl）
# 编号可多选：1 3 5-8 或 all。一批只用一个动作。
# 桌面环境若是 OnlyShowIn / NotShowIn 排除的，列表里会标明，开关本身不改这两项。
set -u

USER_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/autostart"
SYS_DIRS=()

C_RESET='' C_BOLD='' C_DIM='' C_RED='' C_GREEN='' C_YELLOW='' C_BLUE='' C_MAGENTA='' C_CYAN=''

setup_colors() {
  C_RESET=''; C_BOLD=''; C_DIM=''
  C_RED=''; C_GREEN=''; C_YELLOW=''; C_BLUE=''; C_MAGENTA=''; C_CYAN=''
  [[ -t 1 ]] || return 0
  [[ -z "${NO_COLOR:-}" ]] || return 0
  C_RESET=$'\033[0m'
  C_BOLD=$'\033[1m'
  C_DIM=$'\033[2m'
  C_RED=$'\033[31m'
  C_GREEN=$'\033[32m'
  C_YELLOW=$'\033[33m'
  C_BLUE=$'\033[34m'
  C_MAGENTA=$'\033[35m'
  C_CYAN=$'\033[36m'
}

# 终端显示宽度。ASCII 算 1，其它字符算 2。颜色码不要放进这里。
disp_width() {
  local s="$1" i=0 n=0 c
  for ((i = 0; i < ${#s}; i++)); do
    c=${s:i:1}
    if [[ "$c" =~ [!-~] ]]; then
      n=$((n + 1))
    else
      n=$((n + 2))
    fi
  done
  printf '%s' "$n"
}

# 按显示宽度补空格，再套颜色。
paint() {
  local color="$1" text="$2" width="${3:-}" gap=0
  if [[ -n "$width" ]]; then
    gap=$((width - $(disp_width "$text")))
    ((gap < 0)) && gap=0
  fi
  printf '%s%s%*s%s' "$color" "$text" "$gap" '' "$C_RESET"
}

state_color() {
  case "$1" in
    开) printf '%s' "$C_GREEN$C_BOLD" ;;
    关|本次关) printf '%s' "$C_RED" ;;
    本次) printf '%s' "$C_YELLOW" ;;
    *) printf '%s' '' ;;
  esac
}

src_color() {
  case "$1" in
    用户) printf '%s' "$C_CYAN" ;;
    系统) printf '%s' "$C_BLUE" ;;
    用户覆盖) printf '%s' "$C_MAGENTA" ;;
    *) printf '%s' '' ;;
  esac
}

log()  { echo "${C_GREEN}[+]${C_RESET} $*"; }
warn() { echo "${C_YELLOW}[!]${C_RESET} $*" >&2; }
die()  { echo "${C_RED}[x]${C_RESET} $*" >&2; exit 1; }

usage() {
  cat <<EOF
用法: $(basename "$0") [--status|--open-user|--open-system|--help]

  （无参数）     交互菜单：选级别，多选编号，批量启用或禁用
  --status       只列出三级里「会启动」的项目，不修改
  --open-user    打开用户级桌面自启动目录
  --open-system  打开系统级桌面自启动目录
  --help

桌面项的禁用可以恢复：选 r 会删掉用户目录里的覆盖，系统原件还在。
systemd 的 d 只取消开机启动，D 会同时停掉正在运行的服务。
EOF
}

init_sys_dirs() {
  local dirs="${XDG_CONFIG_DIRS:-/etc/xdg}" d
  SYS_DIRS=()
  IFS=':' read -ra parts <<< "$dirs"
  for d in "${parts[@]}"; do
    [[ -n "$d" && -d "$d/autostart" ]] && SYS_DIRS+=("$d/autostart")
  done
  if [[ ${#SYS_DIRS[@]} -eq 0 && -d /etc/xdg/autostart ]]; then
    SYS_DIRS+=("/etc/xdg/autostart")
  fi
}

confirm() {
  local reply
  read -r -p "$1 [y/N]: " reply || return 1
  [[ "$reply" == "y" || "$reply" == "Y" ]]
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

# 只读 [Desktop Entry] 里的一行。key 不含方括号时不会误匹配 Name[zh_CN]。
desktop_field() {
  local file="$1" key="$2"
  awk -v key="$key" '
    /^\[/ {
      if (in_entry) exit
      in_entry = ($0 == "[Desktop Entry]")
      next
    }
    in_entry && index($0, key "=") == 1 {
      print substr($0, length(key) + 2)
      exit
    }
  ' "$file" 2>/dev/null || true
}

desktop_name() {
  local file="$1" lang="${LANG:-}" short n
  lang="${lang%%.*}"
  short="${lang%%_*}"
  n=""
  [[ -n "$lang" ]] && n=$(desktop_field "$file" "Name[$lang]")
  [[ -z "$n" && -n "$short" && "$short" != "$lang" ]] && n=$(desktop_field "$file" "Name[$short]")
  [[ -z "$n" ]] && n=$(desktop_field "$file" "Name")
  [[ -z "$n" ]] && n=$(basename "$file" .desktop)
  printf '%s' "$n"
}

is_true() {
  local v="${1,,}"
  [[ "$v" == "true" || "$v" == "1" || "$v" == "yes" ]]
}

is_false() {
  local v="${1,,}"
  [[ "$v" == "false" || "$v" == "0" || "$v" == "no" ]]
}

# 当前桌面会不会因为 OnlyShowIn / NotShowIn 跳过。桌面未知时不当成跳过。
desktop_skipped_here() {
  local only="$1" notshow="$2" desk="${XDG_CURRENT_DESKTOP:-}" token d
  local -a limits desks
  [[ -n "$desk" ]] || return 1
  IFS=':' read -ra desks <<< "$desk"
  if [[ -n "$notshow" ]]; then
    IFS=';' read -ra limits <<< "$notshow"
    for token in "${limits[@]}"; do
      [[ -z "$token" ]] && continue
      for d in "${desks[@]}"; do
        [[ "${token,,}" == "${d,,}" ]] && return 0
      done
    done
  fi
  if [[ -n "$only" ]]; then
    IFS=';' read -ra limits <<< "$only"
    for token in "${limits[@]}"; do
      [[ -z "$token" ]] && continue
      for d in "${desks[@]}"; do
        [[ "${token,,}" == "${d,,}" ]] && return 1
      done
    done
    return 0
  fi
  return 1
}

set_desktop_key() {
  local file="$1" key="$2" value="$3" tmp
  tmp=$(mktemp "${TMPDIR:-/tmp}/autostart.XXXXXX")
  if awk -v key="$key" -v value="$value" '
    /^\[/ {
      if (section == "entry" && !done) {
        print key "=" value
        done = 1
      }
      section = ($0 == "[Desktop Entry]") ? "entry" : "other"
      print
      next
    }
    section == "entry" && index($0, key "=") == 1 {
      if (!done) {
        print key "=" value
        done = 1
      }
      next
    }
    { print }
    END {
      if (!done) print key "=" value
    }
  ' "$file" >"$tmp"; then
    mv "$tmp" "$file"
  else
    rm -f "$tmp"
    return 1
  fi
}

# 并行数组：ID NAME STATE SRC WIN SYSFILE USERFILE NOTE
D_ID=() D_NAME=() D_STATE=() D_SRC=() D_WIN=() D_SYS=() D_USER=() D_NOTE=()

load_desktop() {
  local -A seen=()
  local f base sys user win hidden gnome only notshow state src note
  D_ID=(); D_NAME=(); D_STATE=(); D_SRC=(); D_WIN=(); D_SYS=(); D_USER=(); D_NOTE=()
  shopt -s nullglob
  for f in "$USER_DIR"/*.desktop; do
    base=$(basename "$f")
    seen["$base"]=1
  done
  for sysdir in "${SYS_DIRS[@]}"; do
    for f in "$sysdir"/*.desktop; do
      base=$(basename "$f")
      [[ -n "${seen[$base]:-}" ]] && continue
      seen["$base"]=1
    done
  done
  shopt -u nullglob
  local names=() sorted=()
  local k
  for k in "${!seen[@]}"; do names+=("$k"); done
  if [[ ${#names[@]} -gt 0 ]]; then
    mapfile -t sorted < <(printf '%s\n' "${names[@]}" | LC_ALL=C sort)
  fi
  for base in "${sorted[@]:-}"; do
    [[ -n "$base" ]] || continue
    user="$USER_DIR/$base"
    sys=""
    for sysdir in "${SYS_DIRS[@]}"; do
      if [[ -f "$sysdir/$base" ]]; then
        sys="$sysdir/$base"
        break
      fi
    done
    if [[ -f "$user" ]]; then
      win="$user"
      if [[ -n "$sys" ]]; then src="用户覆盖"; else src="用户"; fi
    elif [[ -n "$sys" ]]; then
      win="$sys"
      src="系统"
    else
      continue
    fi
    hidden=$(desktop_field "$win" Hidden)
    gnome=$(desktop_field "$win" X-GNOME-Autostart-enabled)
    if is_true "$hidden" || is_false "$gnome"; then
      state="关"
    else
      state="开"
    fi
    only=$(desktop_field "$win" OnlyShowIn)
    notshow=$(desktop_field "$win" NotShowIn)
    note=""
    if desktop_skipped_here "$only" "$notshow"; then
      if [[ -n "$only" ]]; then
        note="当前桌面不在 OnlyShowIn=$only"
      else
        note="当前桌面被 NotShowIn=$notshow 排除"
      fi
    fi
    D_ID+=("$base")
    D_NAME+=("$(desktop_name "$win")")
    D_STATE+=("$state")
    D_SRC+=("$src")
    D_WIN+=("$win")
    D_SYS+=("$sys")
    D_USER+=("$user")
    D_NOTE+=("$note")
  done
  reorder_desktop
}

# 先用户（含用户覆盖），再系统。组内按显示名 a-z，同名再按文件名。
reorder_desktop() {
  local i rank
  local -a order=() nID=() nNAME=() nSTATE=() nSRC=() nWIN=() nSYS=() nUSER=() nNOTE=()
  ((${#D_ID[@]})) || return 0
  while IFS=$'\t' read -r rank _name _id i; do
    [[ "$i" =~ ^[0-9]+$ ]] || continue
    order+=("$i")
  done < <(
    for i in "${!D_ID[@]}"; do
      if [[ "${D_SRC[$i]}" == "系统" ]]; then rank=1; else rank=0; fi
      printf '%s\t%s\t%s\t%s\n' \
        "$rank" \
        "${D_NAME[$i]//$'\t'/ }" \
        "${D_ID[$i],,}" \
        "$i"
    done | LC_ALL=C sort -f -t $'\t' -k1,1n -k2,2 -k3,3
  )
  for i in "${order[@]}"; do
    nID+=("${D_ID[$i]}")
    nNAME+=("${D_NAME[$i]}")
    nSTATE+=("${D_STATE[$i]}")
    nSRC+=("${D_SRC[$i]}")
    nWIN+=("${D_WIN[$i]}")
    nSYS+=("${D_SYS[$i]}")
    nUSER+=("${D_USER[$i]}")
    nNOTE+=("${D_NOTE[$i]}")
  done
  D_ID=("${nID[@]}")
  D_NAME=("${nNAME[@]}")
  D_STATE=("${nSTATE[@]}")
  D_SRC=("${nSRC[@]}")
  D_WIN=("${nWIN[@]}")
  D_SYS=("${nSYS[@]}")
  D_USER=("${nUSER[@]}")
  D_NOTE=("${nNOTE[@]}")
}

short_path() {
  local p="$1"
  if [[ -n "$HOME" && "$p" == "$HOME/"* ]]; then
    printf '~/%s' "${p#"$HOME/"}"
  else
    printf '%s' "$p"
  fi
}

print_desktop() {
  local i note group prev=""
  echo
  echo "${C_BOLD}当前用户 · 桌面自启动${C_RESET}    共 ${#D_ID[@]} 项    桌面: ${C_CYAN}${XDG_CURRENT_DESKTOP:-未知}${C_RESET}"
  echo "${C_DIM}下面灰字是正在生效的文件。禁用只把 Hidden 写进用户目录，不删除。${C_RESET}"
  echo "${C_DIM}系统项选 r 删掉用户覆盖即恢复；自己的项选 e 再打开。只有 x 会删除用户目录里的文件。${C_RESET}"
  printf '  '
  paint "$C_DIM" "编号" 4
  printf ' '
  paint "$C_DIM" "状态" 4
  printf ' '
  paint "$C_DIM" "来源" 8
  echo " ${C_DIM}名称${C_RESET}"
  for i in "${!D_ID[@]}"; do
    if [[ "${D_SRC[$i]}" == "系统" ]]; then group="系统"; else group="用户"; fi
    if [[ "$group" != "$prev" ]]; then
      echo "${C_BOLD}── ${group} ──${C_RESET}"
      prev="$group"
    fi
    note="${D_NOTE[$i]}"
    printf '  '
    paint "$C_BOLD" "$((i + 1))" 4
    printf ' '
    paint "$(state_color "${D_STATE[$i]}")" "${D_STATE[$i]}" 4
    printf ' '
    paint "$(src_color "${D_SRC[$i]}")" "${D_SRC[$i]}" 8
    printf ' %s' "${D_NAME[$i]}"
    if [[ -n "$note" ]]; then
      printf '  %s%s%s' "$C_YELLOW" "$note" "$C_RESET"
    fi
    printf '\n       %s%s%s\n' "$C_DIM" "$(short_path "${D_WIN[$i]}")" "$C_RESET"
  done
}

ensure_user_copy() {
  local i="$1" user="${D_USER[$i]}" sys="${D_SYS[$i]}"
  mkdir -p "$USER_DIR"
  if [[ ! -f "$user" ]]; then
    [[ -n "$sys" && -f "$sys" ]] || return 1
    cp -a "$sys" "$user" || return 1
    chmod u+w "$user" 2>/dev/null || true
  fi
  printf '%s' "$user"
}

apply_desktop() {
  local act="$1" i file
  shift
  for i in "$@"; do
    case "$act" in
      e|d)
        file=$(ensure_user_copy "$i") || { warn "无法写入用户覆盖: ${D_ID[$i]}"; continue; }
        if [[ "$act" == "d" ]]; then
          set_desktop_key "$file" Hidden true || { warn "写入失败: $file"; continue; }
          set_desktop_key "$file" X-GNOME-Autostart-enabled false || { warn "写入失败: $file"; continue; }
          log "已禁用  ${D_ID[$i]}"
        else
          set_desktop_key "$file" Hidden false || { warn "写入失败: $file"; continue; }
          set_desktop_key "$file" X-GNOME-Autostart-enabled true || { warn "写入失败: $file"; continue; }
          log "已启用  ${D_ID[$i]}"
        fi
        ;;
      r)
        if [[ -f "${D_USER[$i]}" && -n "${D_SYS[$i]}" ]]; then
          rm -f "${D_USER[$i]}"
          log "已去掉用户覆盖  ${D_ID[$i]}"
        elif [[ -f "${D_USER[$i]}" ]]; then
          warn "${D_ID[$i]} 没有系统原件，不能恢复。若要去掉，用 x 删除用户文件。"
        else
          log "本来就是系统原件  ${D_ID[$i]}"
        fi
        ;;
      x)
        if [[ -f "${D_USER[$i]}" ]]; then
          rm -f "${D_USER[$i]}"
          log "已删除用户文件  ${D_ID[$i]}"
        else
          warn "不删除系统文件: ${D_ID[$i]}"
        fi
        ;;
    esac
  done
}

# systemd：UNIT STATE
U_NAME=() U_STATE=()

load_systemd() {
  local scope="$1" line name state
  U_NAME=(); U_STATE=()
  if [[ "$scope" == "user" ]]; then
    command -v systemctl >/dev/null 2>&1 || die "没有 systemctl"
    line=$(systemctl --user list-unit-files --type=service --no-legend --no-pager 2>&1) || {
      warn "读不到用户服务。$line"
      return 1
    }
  else
    command -v systemctl >/dev/null 2>&1 || die "没有 systemctl"
    line=$(systemctl list-unit-files --type=service --no-legend --no-pager 2>&1) || {
      warn "读不到系统服务。$line"
      return 1
    }
  fi
  while read -r name state _; do
    [[ "$name" == *.service ]] || continue
    case "$state" in
      enabled|enabled-runtime|disabled|disabled-runtime) ;;
      *) continue ;;
    esac
    U_NAME+=("$name")
    U_STATE+=("$state")
  done <<< "$line"
}

state_cn() {
  case "$1" in
    enabled) echo "开" ;;
    enabled-runtime) echo "本次" ;;
    disabled) echo "关" ;;
    disabled-runtime) echo "本次关" ;;
    *) echo "$1" ;;
  esac
}

protected_unit() {
  case "$1" in
    systemd-journald.service|systemd-logind.service|systemd-udevd.service|systemd-userdbd.service|\
    systemd-sysctl.service|systemd-tmpfiles-setup.service|systemd-tmpfiles-setup-dev.service|\
    systemd-modules-load.service|systemd-remount-fs.service|systemd-random-seed.service|\
    kmod-static-nodes.service|dbus.service|dbus-broker.service|polkit.service|user@.service)
      return 0 ;;
  esac
  [[ "$1" == systemd-fsck* ]] && return 0
  return 1
}

print_systemd() {
  local title="$1" i label
  echo
  echo "${C_BOLD}${title}${C_RESET}    共 ${#U_NAME[@]} 项${C_DIM}（只列能 enable/disable 的服务）${C_RESET}"
  printf '  '
  paint "$C_DIM" "编号" 4
  printf ' '
  paint "$C_DIM" "状态" 6
  echo " ${C_DIM}单元${C_RESET}"
  for i in "${!U_NAME[@]}"; do
    label=$(state_cn "${U_STATE[$i]}")
    printf '  '
    paint "$C_BOLD" "$((i + 1))" 4
    printf ' '
    paint "$(state_color "$label")" "$label" 6
    printf ' %s\n' "${U_NAME[$i]}"
  done
}

apply_systemd() {
  local scope="$1" act="$2" i name
  shift 2
  local -a units=() cmd=()
  for i in "$@"; do
    name="${U_NAME[$i]}"
    if [[ "$scope" == "system" ]] && protected_unit "$name"; then
      warn "跳过启动必需项: $name"
      continue
    fi
    units+=("$name")
  done
  ((${#units[@]})) || return 0
  if [[ "$scope" == "user" ]]; then
    cmd=(systemctl --user)
  else
    sudo -v || { warn "没有 sudo 授权，未修改"; return 1; }
    cmd=(sudo systemctl)
  fi
  case "$act" in
    d) cmd+=(disable) ;;
    D) cmd+=(disable --now) ;;
    e) cmd+=(enable) ;;
    E) cmd+=(enable --now) ;;
    *) return 1 ;;
  esac
  if "${cmd[@]}" "${units[@]}"; then
    log "已处理 ${#units[@]} 个服务"
  else
    warn "systemctl 返回失败，请看上面的提示"
    return 1
  fi
}

# 把 "1 3 5-7,all" 收成 SELECTED 下标（从 0 开始）。
SELECTED=()
parse_selection() {
  local spec="$1" max="$2" token a b i t
  local -A uniq=()
  SELECTED=()
  [[ -n "$spec" ]] || return 1
  spec=${spec//,/ }
  if [[ "$spec" == "all" || "$spec" == "ALL" || "$spec" == "*" ]]; then
    for ((i = 0; i < max; i++)); do SELECTED+=("$i"); done
    return 0
  fi
  for token in $spec; do
    if [[ "$token" =~ ^([0-9]+)-([0-9]+)$ ]]; then
      a=$((10#${BASH_REMATCH[1]}))
      b=$((10#${BASH_REMATCH[2]}))
      if ((a > b)); then t=$a; a=$b; b=$t; fi
      ((a >= 1 && b <= max)) || return 1
      for ((i = a; i <= b; i++)); do
        [[ -n "${uniq[$((i - 1))]:-}" ]] && continue
        uniq[$((i - 1))]=1
        SELECTED+=("$((i - 1))")
      done
    elif [[ "$token" =~ ^[0-9]+$ ]]; then
      token=$((10#$token))
      ((token >= 1 && token <= max)) || return 1
      [[ -n "${uniq[$((token - 1))]:-}" ]] && continue
      uniq[$((token - 1))]=1
      SELECTED+=("$((token - 1))")
    else
      return 1
    fi
  done
  ((${#SELECTED[@]})) || return 1
}

prompt_selection() {
  local max="$1" spec
  echo
  echo "编号用空格或逗号分隔，可用 3-6 或 all。直接回车刷新，q 返回。"
  read -r -p "编号: " spec || return 1
  [[ "$spec" == "q" || "$spec" == "Q" ]] && return 1
  [[ -z "$spec" ]] && return 2
  if ! parse_selection "$spec" "$max"; then
    warn "编号无效（范围 1-$max）"
    return 2
  fi
  return 0
}

desktop_loop() {
  local rc act i
  while true; do
    load_desktop
    if [[ ${#D_ID[@]} -eq 0 ]]; then
      warn "没有桌面自启动项。用户目录: $USER_DIR"
      return 0
    fi
    print_desktop
    prompt_selection "${#D_ID[@]}"
    rc=$?
    [[ "$rc" -eq 1 ]] && return 0
    [[ "$rc" -eq 2 ]] && continue
    echo -n "已选:"
    for i in "${SELECTED[@]}"; do echo -n " ${D_ID[$i]}"; done
    echo
    read -r -p "操作  d 禁用  e 启用  r 去掉用户覆盖  x 删除用户文件  q 取消: " act || return 0
    case "$act" in
      q|Q|"") continue ;;
      d|e|r|x) ;;
      *) warn "无效操作"; continue ;;
    esac
    confirm "对这 ${#SELECTED[@]} 项执行？" || continue
    apply_desktop "$act" "${SELECTED[@]}"
  done
}

systemd_loop() {
  local scope="$1" title="$2" rc act verb
  while true; do
    load_systemd "$scope" || return 0
    if [[ ${#U_NAME[@]} -eq 0 ]]; then
      warn "没有可开关的服务。"
      return 0
    fi
    print_systemd "$title"
    prompt_selection "${#U_NAME[@]}"
    rc=$?
    [[ "$rc" -eq 1 ]] && return 0
    [[ "$rc" -eq 2 ]] && continue
    echo -n "已选:"
    for i in "${SELECTED[@]}"; do echo -n " ${U_NAME[$i]}"; done
    echo
    if [[ "$scope" == "system" ]]; then
      echo "d/e 只改开机是否启动。D/E 还会立刻停止或启动。必需项（dbus、logind 等）会跳过。"
    else
      echo "d/e 只改登录是否启动。D/E 还会立刻停止或启动。"
    fi
    read -r -p "操作  d 禁用  D 禁用并停止  e 启用  E 启用并启动  q 取消: " act || return 0
    case "$act" in
      q|Q|"") continue ;;
      d|D|e|E) ;;
      *) warn "无效操作"; continue ;;
    esac
    case "$act" in
      d) verb="取消开机启动" ;;
      D) verb="取消开机启动并立刻停止" ;;
      e) verb="设为开机启动" ;;
      E) verb="设为开机启动并立刻启动" ;;
    esac
    if [[ "$scope" == "user" && "$act" == "e" || "$scope" == "user" && "$act" == "E" ]]; then
      verb=${verb/开机/登录}
    fi
    if [[ "$scope" == "user" && "$act" == "d" || "$scope" == "user" && "$act" == "D" ]]; then
      verb=${verb/开机/登录}
    fi
    confirm "将对这 ${#SELECTED[@]} 个服务${verb}？" || continue
    apply_systemd "$scope" "$act" "${SELECTED[@]}"
  done
}

cmd_status() {
  local i n=0 label
  init_sys_dirs
  load_desktop
  echo "桌面自启动（状态为开）  目录 $USER_DIR"
  for i in "${!D_ID[@]}"; do
    [[ "${D_STATE[$i]}" == "开" ]] || continue
    printf '  '
    paint "$(state_color 开)" "开" 4
    printf ' '
    paint "$(src_color "${D_SRC[$i]}")" "${D_SRC[$i]}" 8
    printf ' %s  %s%s%s\n' "${D_NAME[$i]}" "$C_DIM" "${D_ID[$i]}" "$C_RESET"
    n=$((n + 1))
  done
  echo "  共 $n 个会尝试启动（OnlyShowIn 不匹配的桌面仍可能跳过）"
  echo
  if load_systemd user; then
    echo "用户 systemd（enabled）"
    n=0
    for i in "${!U_NAME[@]}"; do
      [[ "${U_STATE[$i]}" == enabled || "${U_STATE[$i]}" == enabled-runtime ]] || continue
      label=$(state_cn "${U_STATE[$i]}")
      printf '  '
      paint "$(state_color "$label")" "$label" 6
      printf ' %s\n' "${U_NAME[$i]}"
      n=$((n + 1))
    done
    echo "  共 $n 个"
  fi
  echo
  if load_systemd system; then
    echo "系统 systemd（enabled）"
    n=0
    for i in "${!U_NAME[@]}"; do
      [[ "${U_STATE[$i]}" == enabled || "${U_STATE[$i]}" == enabled-runtime ]] || continue
      label=$(state_cn "${U_STATE[$i]}")
      printf '  '
      paint "$(state_color "$label")" "$label" 6
      printf ' %s\n' "${U_NAME[$i]}"
      n=$((n + 1))
    done
    echo "  共 $n 个"
  fi
}

menu() {
  local choice
  init_sys_dirs
  while true; do
    echo
    echo "${C_BOLD}自启动${C_RESET}"
    echo "  $(paint "$C_GREEN$C_BOLD" 开 4) 会启动    $(paint "$C_RED" 关 4) 已禁用    ${C_YELLOW}黄字${C_RESET} 当前桌面不会跑"
    echo "  $(paint "$C_CYAN" 用户 4) 自己的项  $(paint "$C_BLUE" 系统 4) 系统项  $(paint "$C_MAGENTA" 用户覆盖 8) 你改过的系统项"
    printf '  %s1%s  当前用户 · 桌面自启动\n' "$C_CYAN$C_BOLD" "$C_RESET"
    printf '  %s2%s  当前用户 · systemd 服务\n' "$C_CYAN$C_BOLD" "$C_RESET"
    printf '  %s3%s  系统 · systemd 开机服务（sudo）\n' "$C_CYAN$C_BOLD" "$C_RESET"
    printf '  %s4%s  打开用户级文件夹   %s%s%s\n' "$C_CYAN$C_BOLD" "$C_RESET" "$C_DIM" "$USER_DIR" "$C_RESET"
    printf '  %s5%s  打开系统级文件夹   %s%s%s\n' "$C_CYAN$C_BOLD" "$C_RESET" "$C_DIM" "${SYS_DIRS[0]:-/etc/xdg/autostart}" "$C_RESET"
    printf '  %sq%s  退出\n' "$C_CYAN$C_BOLD" "$C_RESET"
    read -r -p "选择: " choice || exit 0
    case "$choice" in
      1) desktop_loop ;;
      2) systemd_loop user "当前用户 · systemd 服务" ;;
      3) systemd_loop system "系统 · systemd 开机服务" ;;
      4) open_dir "$USER_DIR" ;;
      5) open_dir "${SYS_DIRS[0]:-/etc/xdg/autostart}" ;;
      q|Q) exit 0 ;;
      *) warn "无效选择" ;;
    esac
  done
}

setup_colors

case "${1:---menu}" in
  --menu|menu) menu ;;
  --status|status) cmd_status ;;
  --open-user) open_dir "$USER_DIR" ;;
  --open-system)
    init_sys_dirs
    open_dir "${SYS_DIRS[0]:-/etc/xdg/autostart}"
    ;;
  --stacer)
    if command -v stacer >/dev/null 2>&1; then
      exec stacer
    fi
    die "没找到 stacer。本脚本自己就能改这三级，不必装 Stacer。"
    ;;
  -h|--help|help) usage ;;
  *) die "未知参数: $1（见 --help）" ;;
esac
