#!/bin/bash
## 控制台颜色输出
# 红色：警告、重点
# 黄色：警告、一般打印
# 绿色：执行日志
# 蓝色、白色：常规信息
# 颜色colors
CDEF=" \033[0m"                                     # default color
CCIN=" \033[0;36m"                                  # info color
CGSC=" \033[0;32m"                                  # success color
CRER=" \033[0;31m"                                  # error color
CWAR=" \033[0;33m"                                  # warning color
b_CDEF=" \033[1;37m"                                # bold default color
b_CCIN=" \033[1;36m"                                # bold info color
b_CGSC=" \033[1;32m"                                # bold success color
b_CRER=" \033[1;31m"                                # bold error color
b_CWAR=" \033[1;33m"  
# echo like ...  with  flag type  and display message  colors
# -s 绿
# -e 红
# -w 黄
# -i 蓝
prompt () {
  case ${1} in
    "-s"|"--success")
      echo -e "${b_CGSC}${@/-s/}${CDEF}";;          # print success message
    "-x"|"--exec")
      echo -e "Exec Log：${b_CGSC}${@/-x/}${CDEF}";;          # print exec message
    "-e"|"--error")
      echo -e "${b_CRER}${@/-e/}${CDEF}";;          # print error message
    "-w"|"--warning")
      echo -e "${b_CWAR}${@/-w/}${CDEF}";;          # print warning message
    "-i"|"--info")
      echo -e "${b_CCIN}${@/-i/}${CDEF}";;          # print info message
    "-m"|"--msg")
      echo -e "Msg：${b_CCIN}${@/-m/}${CDEF}";;          # print iinfo message
    "-k"|"--kv")  # 三个参数
      echo -e "${b_CCIN} ${2} ${b_CWAR} ${3} ${CDEF}";;          # print k:v message
    *)
    echo -e "$@"
    ;;
  esac
}

# 整段操作的最后一块结论。ok=绿色，fail=红色。
print_result_banner() {
    local kind="$1" title="$2" detail="${3:-}"
    local color bar
    local G=$'\033[1;32m' R=$'\033[1;31m' N=$'\033[0m'
    if [ "$kind" = "ok" ]; then
        color="$G"
    else
        color="$R"
    fi
    bar="========================================"
    echo
    echo -e "${color}${bar}${N}"
    echo -e "${color} ${title}${N}"
    if [ -n "$detail" ]; then
        echo -e "${color} ${detail}${N}"
    fi
    echo -e "${color}${bar}${N}"
    echo
}

testPrintln(){
    prompt -s "成功信息（绿色）"
    prompt -x "执行日志（绿色）"
    prompt -e "错误信息（红色）"
    prompt -w "警告信息（黄色）"
    prompt -i "普通信息（蓝色）"
    prompt -m "普通消息（蓝色）"
    prompt -k "一个参数（蓝色）" "两个参数（黄色）"
}


civiccccc (){
  echo -e "\e[1;31m
_________  .___ ____   ____.___ _________  _________  _________  _________  _________  
\_   ___ \ |   |\   \ /   /|   |\_   ___ \ \_   ___ \ \_   ___ \ \_   ___ \ \_   ___ \ 
/    \  \/ |   | \   Y   / |   |/    \  \/ /    \  \/ /    \  \/ /    \  \/ /    \  \/ 
\     \____|   |  \     /  |   |\     \____\     \____\     \____\     \____\     \____
 \______  /|___|   \___/   |___| \______  / \______  / \______  / \______  / \______  /
        \/                              \/         \/         \/         \/         \/ 
\e[1;32m"
}


## 询问函数 Yes:1 No:2 ???:5
:<<'!询问函数'
函数调用请使用：
comfirmn "\e[1;33m? [y/N]\e[0m"
comfirmy "\e[1;33m? [Y/n]\e[0m"
choice=$?
if [ $choice == 1 ];then
  yes
elif [ $choice == 2 ];then
  prompt -i "——————————  下一项  ——————————"
else
  prompt -e "ERROR:未知返回值!"
  exit 5
fi
!询问函数
# 交互读输入：优先 /dev/tty，避免 shc 二进制下 stdin 异常
_read_user() {
  if [ -r /dev/tty ]; then
    read -r "$@" </dev/tty
  else
    read -r "$@"
  fi
}

comfirmy () {
  flag=true
  ask=$1
  while $flag
  do
    echo -e "$ask"
    _read_user input
    if [ -z "${input}" ];then
      # 默认选择Y
      input='y'
    fi
    case $input in [yY][eE][sS]|[yY])
      return 1
      flag=false
    ;;
    [nN][oO]|[nN])
      return 2
      flag=false
    ;;
    *)
      prompt -w "Invalid option..."
    ;;
    esac
  done
}

comfirmn () {
  flag=true
  ask=$1
  while $flag
  do
    echo -e "$ask"
    _read_user input
    if [ -z "${input}" ];then
      # 默认选择N
      input='n'
    fi
    case $input in [yY][eE][sS]|[yY])
      return 1
      flag=false
    ;;
    [nN][oO]|[nN])
      return 2
      flag=false
    ;;
    *)
      prompt -w "Invalid option..."
    ;;
    esac
  done
}


# testPrintln

# ---- /media/用户名 挂载命名（fixed | label | label-or-fixed）----
media_user_root() {
  printf '%s\n' "/media/${_MEDIA_USER:-${SUDO_USER:-${USER:-$(id -un)}}}"
}

sanitize_mount_name() {
  local raw="$1"
  raw="$(printf '%s' "$raw" | tr -d '\0' | sed 's#[/\\]#_#g')"
  raw="$(printf '%s' "$raw" | sed 's/^[[:space:].]*//;s/[[:space:].]*$//')"
  if [ -z "$raw" ] || [ "$raw" = "." ] || [ "$raw" = ".." ]; then
    return 1
  fi
  printf '%s\n' "$raw"
}

# 判断「路径本身」是不是挂载点。
# 勿用 findmnt --target：对已存在的普通目录会命中父挂载 /，造成假阳性。
is_mountpoint() {
  local p="$1"
  [ -n "$p" ] || return 1
  findmnt -n --mountpoint "$p" >/dev/null 2>&1
}

pick_unique_media_path() {
  local base="$1" cand="$1" n=2
  while true; do
    if is_mountpoint "$cand"; then
      cand="${base}_${n}"
      n=$((n + 1))
      continue
    fi
    if [ -d "$cand" ] && [ -n "$(sudo ls -A "$cand" 2>/dev/null)" ]; then
      cand="${base}_${n}"
      n=$((n + 1))
      continue
    fi
    printf '%s\n' "$cand"
    return 0
  done
}

# $1=卷标（可空）。设置全局 readMount。
resolve_media_read_mount() {
  local label="${1:-}" mode="${mountNameMode:-label-or-fixed}"
  local fixed="${mountName:-mounted}" name root
  root="$(media_user_root)"
  case "$mode" in
    fixed)
      name="$fixed"
      prompt -k "挂载命名" "固定名 → $name"
      ;;
    label)
      if ! name="$(sanitize_mount_name "$label")"; then
        prompt -e "卷没有可用卷标，且 mountNameMode=label"
        return 1
      fi
      prompt -k "挂载命名" "卷标 → $name"
      prompt -k "原始卷标" "$label"
      ;;
    label-or-fixed|*)
      if name="$(sanitize_mount_name "$label")"; then
        prompt -k "挂载命名" "卷标 → $name"
        prompt -k "原始卷标" "$label"
      else
        name="$fixed"
        prompt -k "挂载命名" "无卷标，回退固定名 → $name"
      fi
      ;;
  esac
  readMount="$(pick_unique_media_path "$root/$name")"
  if [ "$readMount" != "$root/$name" ]; then
    prompt -w "目标目录被占用，改用: $readMount"
  fi
  prompt -k "访问目录" "$readMount"
  return 0
}

save_last_read_mount() {
  local state_dir="${1:-.}"
  mkdir -p "$state_dir" 2>/dev/null || true
  printf '%s\n' "$readMount" >"${state_dir}/.last-readmount"
}

load_last_read_mount() {
  local state_dir="${1:-.}" f="${state_dir}/.last-readmount" mp
  [ -f "$f" ] || return 1
  mp="$(tr -d '\r\n' <"$f")"
  [ -n "$mp" ] || return 1
  if is_mountpoint "$mp"; then
    readMount="$mp"
    return 0
  fi
  return 1
}

# 卸载成功后删掉 /media/... 下空挂载目录，避免下次 name_2、_3…
remove_empty_media_dir() {
  local mp="$1"
  case "$mp" in
    /media/*) ;;
    *) return 0 ;;
  esac
  is_mountpoint "$mp" && return 0
  [ -d "$mp" ] || return 0
  if [ -z "$(sudo ls -A "$mp" 2>/dev/null)" ]; then
    if sudo rmdir "$mp" 2>/dev/null; then
      prompt -i "已删除空挂载目录: $mp"
    fi
  fi
}

# 把 /media/用户名/ 下的挂载点目录改成用户所有，方便 Nautilus 显示。
own_media_mount_dir() {
  local dir="$1"
  local owner="${_MEDIA_USER:-${SUDO_USER:-${USER:-$(id -un)}}}"
  if [[ "$dir" != /media/"$owner"/* ]]; then
    return 0
  fi
  if [ ! -d "/media/$owner" ]; then
    sudo mkdir -p "/media/$owner" || return 1
    sudo chown "$owner:$owner" "/media/$owner" || return 1
  fi
  if [ -d "$dir" ]; then
    sudo chown "$owner:$owner" "$dir" 2>/dev/null || true
  fi
  return 0
}

# 当前脚本自己和它的上级终端不能杀，否则卸载脚本会一起没掉。
pid_is_self_or_ancestor() {
  local want="$1" cur="$$" parent
  while [ -n "$cur" ] && [ "$cur" -gt 1 ] 2>/dev/null; do
    [ "$want" = "$cur" ] && return 0
    parent="$(ps -o ppid= -p "$cur" 2>/dev/null | tr -d ' ')"
    [ -n "$parent" ] || break
    [ "$parent" = "$cur" ] && break
    cur="$parent"
  done
  return 1
}

# 桌面会话进程不进结束名单。占着挂载点也不杀，避免把当前登录一起带走。
pid_is_session_process() {
  local comm
  comm="$(ps -o comm= -p "$1" 2>/dev/null | tr -d ' ')"
  case "$comm" in
    Xorg|Xwayland|gnome-shell|gnome-session|gnome-session-b|gnome-session-binary|gdm|gdm3|gdm-x-session|systemd|dbus-daemon)
      return 0
      ;;
  esac
  return 1
}

# 只收集这个挂载点目录下面打开的文件。不用 fuser -m / lsof +f，那两个看的是整个文件系统。
mount_holder_pids() {
  local mp="$1" real pid_dir pid link target
  real="$(readlink -f "$mp" 2>/dev/null || printf '%s\n' "$mp")"
  is_mountpoint "$real" || return 0
  {
    if command -v lsof >/dev/null 2>&1; then
      sudo lsof -t -nP +D "$real" 2>/dev/null || true
    fi
    for pid_dir in /proc/[0-9]*; do
      pid="${pid_dir#/proc/}"
      for link in "$pid_dir/cwd" "$pid_dir/root" "$pid_dir"/fd/*; do
        [ -L "$link" ] || continue
        target="$(readlink "$link" 2>/dev/null || sudo -n readlink "$link" 2>/dev/null || true)"
        target="${target% (deleted)}"
        case "$target" in
          "$real"|"$real"/*)
            printf '%s\n' "$pid"
            break
            ;;
        esac
      done
    done
  } | tr -cs '0-9\n' '\n' | awk 'NF && $1 > 1 { print $1 }' | sort -nu
}

# 卸载失败时列出占用进程。用户同意就 sudo kill -9，返回 0 表示可以再卸一次。
# 直接回车等于不杀。桌面会话进程不杀，但会提示怎么处理。
show_mount_holders() {
  local mp="$1" cwd out pid choice
  local -a pids=() kill_pids=() skip_pids=() session_pids=()
  prompt -w "卸载失败，正在查看谁占用了: $mp"
  cwd="$(pwd -P 2>/dev/null || pwd)"
  case "$cwd" in
    "$mp"|"$mp"/*)
      prompt -e "当前终端的工作目录就在这里: $cwd"
      prompt -i "先 cd 到别的目录，再卸载。"
      ;;
  esac

  if ! command -v lsof >/dev/null 2>&1 && ! command -v fuser >/dev/null 2>&1; then
    prompt -w "没有 lsof/fuser，尝试安装…"
    sudo apt install -y lsof psmisc || true
  fi

  if ! is_mountpoint "$mp"; then
    prompt -e "$mp 现在不是挂载点，不结束任何进程。"
    return 1
  fi

  if command -v lsof >/dev/null 2>&1; then
    out="$(sudo lsof -nP +D "$mp" 2>/dev/null || true)"
    if [ -n "$out" ]; then
      echo "$out"
    fi
  fi

  mapfile -t pids < <(mount_holder_pids "$mp")
  if [ "${#pids[@]}" -eq 0 ]; then
    prompt -w "没有查到打开该目录的进程。若刚关了窗口，等一两秒再卸一次。"
    return 1
  fi

  for pid in "${pids[@]}"; do
    if pid_is_session_process "$pid"; then
      session_pids+=("$pid")
      skip_pids+=("$pid")
    elif pid_is_self_or_ancestor "$pid"; then
      skip_pids+=("$pid")
    else
      kill_pids+=("$pid")
    fi
  done

  if [ "${#session_pids[@]}" -gt 0 ]; then
    prompt -w "桌面会话进程占着这个目录，不会结束它们:"
    ps -o pid=,user=,cmd= -p "$(IFS=,; echo "${session_pids[*]}")" 2>/dev/null || printf '%s\n' "${session_pids[@]}"
    prompt -i "解决办法: 关掉正在显示 $mp 的文件管理器窗口。"
    prompt -i "如果终端停在这个目录里，先 cd 到别处。"
    prompt -i "窗口关掉后再卸载一次。"
  fi
  if [ "${#skip_pids[@]}" -gt 0 ] && [ "${#session_pids[@]}" -eq 0 ]; then
    prompt -w "这些进程是当前终端自己，不杀: ${skip_pids[*]}"
    prompt -i "先 cd 到别的目录，再卸载。"
  fi
  if [ "${#kill_pids[@]}" -eq 0 ]; then
    return 1
  fi
  if [ "${#session_pids[@]}" -gt 0 ]; then
    prompt -w "就算结束下面这些程序，桌面窗口还开着的话，卸载仍会失败。"
  fi

  echo "将结束的进程:"
  ps -o pid=,user=,cmd= -p "$(IFS=,; echo "${kill_pids[*]}")" 2>/dev/null || printf '%s\n' "${kill_pids[@]}"

  comfirmn "\e[1;33m 警告：下面这些占用进程全部都会用 sudo kill -9 结束。要不要杀掉？ [y/N]\e[0m"
  choice=$?
  if [ "$choice" -ne 1 ]; then
    prompt -i "没有杀进程。关掉占用的程序后再卸载。"
    return 1
  fi

  prompt -x "sudo kill -9 ${kill_pids[*]}"
  sudo kill -9 "${kill_pids[@]}" || true
  sleep 1
  prompt -s "已发送 kill -9"
  return 0
}

# 卸不掉就列出占用进程。用户同意杀掉之后再卸一次。
umount_with_holders() {
  local mp="$1"
  sudo umount "$mp" && return 0
  if show_mount_holders "$mp"; then
    prompt -x "umount $mp"
    sudo umount "$mp" && return 0
  fi
  return 1
}

# 确保挂载目录存在且为空（可读挂载点专用）。
prepare_empty_mount_dir() {
  local dir="$1"
  if [ ! -d "$dir" ]; then
    prompt -x "mkdir $dir"
    sudo mkdir -p "$dir" || return 1
    own_media_mount_dir "$dir"
    return 0
  fi
  if [ -n "$(sudo ls -A "$dir" 2>/dev/null)" ]; then
    prompt -e "挂载点 $dir 非空。"
    sudo ls -la "$dir"
    comfirmn "\e[1;33m 是否清空 $dir ？此操作不可恢复 [y/N]\e[0m"
    choice=$?
    if [ "$choice" -eq 1 ]; then
      prompt -x "清空挂载点 $dir ..."
      sudo rm -rf "$dir" || return 1
      prompt -x "mkdir $dir"
      sudo mkdir -p "$dir" || return 1
      own_media_mount_dir "$dir"
    elif [ "$choice" -eq 2 ]; then
      prompt -w "已取消。"
      return 1
    else
      prompt -e "未知选项。"
      return 1
    fi
  else
    own_media_mount_dir "$dir"
  fi
  return 0
}

# 查找 BitLocker 可读挂载点（依赖 .last-readmount / 固定名）。
detect_existing_bitlocker_mount() {
  local fixed
  if load_last_read_mount "${SCRIPT_DIR:-.}" && is_mountpoint "$readMount"; then
    prompt -k "已挂载(记录)" "$readMount"
    return 0
  fi
  fixed="$(media_user_root)/${mountName:-bitlockermount}"
  if is_mountpoint "$fixed"; then
    readMount="$fixed"
    prompt -k "已挂载(固定名)" "$readMount"
    return 0
  fi
  return 1
}
