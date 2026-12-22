#!/bin/bash
# VHD 挂载公共函数。固定 VHD 必须按 vpc 打开，否则会把末尾 512 字节页脚算进磁盘。

VHD_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
VHD_CONF="${VHD_CONF:-$VHD_DIR/vhd.conf}"
VHD_STATE_DIR="/run/vhd-manager"
VHD_STATE_FILE="$VHD_STATE_DIR/state"

if [ -z "${NO_COLOR:-}" ] && { [ -t 1 ] || [ -t 2 ]; }; then
    _C_RED='\033[31m'
    _C_GREEN='\033[32m'
    _C_YELLOW='\033[33m'
    _C_CYAN='\033[36m'
    _C_RESET='\033[0m'
else
    _C_RED='' _C_GREEN='' _C_YELLOW='' _C_CYAN='' _C_RESET=''
fi

vhd_paint() {
    local color="$1"
    shift
    printf '%b%s%b' "$color" "$*" "$_C_RESET"
}

vhd_ok() { vhd_paint "$_C_GREEN" "成功"; printf ': %s\n' "$*"; }
vhd_fail() { vhd_paint "$_C_RED" "失败"; printf ': %s\n' "$*" >&2; }
vhd_warn() { vhd_paint "$_C_YELLOW" "$*"; printf '\n'; }
vhd_info() { vhd_paint "$_C_CYAN" "$*"; printf '\n'; }

vhd_trim() {
    local s="${1:-}"
    s="${s#"${s%%[![:space:]]*}"}"
    s="${s%"${s##*[![:space:]]}"}"
    printf '%s' "$s"
}

vhd_normalize_input() {
    local s="${1-}"
    s="${s//$'\r'/}"
    if command -v python3 >/dev/null 2>&1; then
        s=$(python3 -c '
import sys
s = sys.argv[1]
out = []
for ch in s:
    o = ord(ch)
    if o == 0x3000:
        out.append(" ")
    elif 0xFF01 <= o <= 0xFF5E:
        out.append(chr(o - 0xFEE0))
    else:
        out.append(ch)
sys.stdout.write("".join(out))
' "$s")
    fi
    vhd_trim "$s"
}

vhd_read_line() {
    local _vhd_rl_dest="$1"
    local _vhd_rl_buf=""
    IFS= read -r _vhd_rl_buf || true
    printf -v "$_vhd_rl_dest" '%s' "$(vhd_normalize_input "$_vhd_rl_buf")"
}

vhd_read_choice() {
    local _vhd_rc_dest="$1"
    local _vhd_rc_buf=""
    vhd_read_line _vhd_rc_buf
    if [[ "$_vhd_rc_buf" =~ ^[A-Za-z]$ ]]; then
        _vhd_rc_buf="${_vhd_rc_buf,}"
    fi
    printf -v "$_vhd_rc_dest" '%s' "$_vhd_rc_buf"
}

vhd_desktop_user() {
    if [[ -n "${SUDO_USER:-}" && "${SUDO_USER}" != root ]]; then
        printf '%s\n' "$SUDO_USER"
    else
        printf '%s\n' "${USER:-$(id -un)}"
    fi
}

vhd_abs_path() {
    local path="$1"
    if [[ "$path" == /* ]]; then
        printf '%s\n' "$path"
    else
        printf '%s\n' "$(pwd)/$path"
    fi
}

# 脚本同目录下的 .vhd。放到数据包旁边时，不用先写路径。
vhd_list_local() {
    local f
    shopt -s nullglob nocaseglob
    for f in "$VHD_DIR"/*.vhd; do
        [[ -f "$f" ]] && printf '%s\n' "$f"
    done
    shopt -u nullglob nocaseglob
}

# 配置文件可选。顺序：命令行路径、脚本同目录的 vhd、vhd.conf。
vhd_load_conf() {
    local conf_path="" conf_parent="" conf_mount=""
    VHD_NEED_PICK=0
    if [[ -f "$VHD_CONF" ]]; then
        # shellcheck disable=SC1090
        source "$VHD_CONF"
        conf_path="${VHD_PATH:-}"
        conf_parent="${MOUNT_PARENT:-}"
        conf_mount="${MOUNT_POINT:-}"
    fi
    if [[ -n "${VHD_CLI_PATH:-}" ]]; then
        VHD_PATH="$(vhd_abs_path "$VHD_CLI_PATH")"
    else
        local -a local_vhds=()
        mapfile -t local_vhds < <(vhd_list_local)
        if [[ ${#local_vhds[@]} -eq 1 ]]; then
            VHD_PATH="${local_vhds[0]}"
        elif [[ ${#local_vhds[@]} -gt 1 ]]; then
            VHD_PATH=""
            VHD_NEED_PICK=1
        else
            VHD_PATH="$conf_path"
        fi
    fi
    if [[ -n "${VHD_CLI_MOUNT:-}" ]]; then
        MOUNT_POINT="$(vhd_abs_path "$VHD_CLI_MOUNT")"
    else
        MOUNT_POINT="$conf_mount"
    fi
    MOUNT_PARENT="$conf_parent"
    if [[ -z "${MOUNT_PARENT}" ]]; then
        MOUNT_PARENT="/media/$(vhd_desktop_user)"
    fi
}

vhd_mount_dir_for() {
    local label="$1"
    if [[ -n "${MOUNT_POINT:-}" ]]; then
        printf '%s\n' "$MOUNT_POINT"
    else
        printf '%s\n' "$MOUNT_PARENT/$label"
    fi
}

vhd_save_path() {
    local path="$1"
    local parent="${MOUNT_PARENT:-}"
    cat >"$VHD_CONF" <<EOF
# VHD 路径。换文件时改这里，或在菜单里选「更换文件」。
VHD_PATH="$path"

# 挂载点的上级目录。实际目录用解开后的卷标，没有卷标就用文件名。
# 放在 /media/用户名/ 下，文件管理器侧栏容易看到。
MOUNT_PARENT="$parent"
EOF
}

vhd_require_root() {
    [[ "$(id -u)" -eq 0 ]] && return 0
    if command -v sudo >/dev/null 2>&1 && sudo -n true 2>/dev/null; then
        exec sudo -n -E \
            DISPLAY="${DISPLAY:-}" \
            WAYLAND_DISPLAY="${WAYLAND_DISPLAY:-}" \
            XAUTHORITY="${XAUTHORITY:-}" \
            DBUS_SESSION_BUS_ADDRESS="${DBUS_SESSION_BUS_ADDRESS:-}" \
            XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-}" \
            "$VHD_DIR/vhd.sh" "$@"
    fi
    vhd_fail "需要管理员权限。请执行: sudo $VHD_DIR/vhd.sh"
    exit 1
}

vhd_need_cmds() {
    local missing=()
    local cmd
    for cmd in qemu-nbd qemu-img dislocker blkid lsblk mount umount; do
        command -v "$cmd" >/dev/null 2>&1 || missing+=("$cmd")
    done
    if [[ ${#missing[@]} -gt 0 ]]; then
        vhd_fail "缺少命令: ${missing[*]}"
        echo "请安装: sudo apt install qemu-utils dislocker mount" >&2
        return 1
    fi
}

vhd_state_get() {
    local key="$1"
    [[ -f "$VHD_STATE_FILE" ]] || return 1
    awk -F= -v k="$key" '$1==k {sub(/^[^=]*=/, ""); print; exit}' "$VHD_STATE_FILE"
}

vhd_state_write() {
    mkdir -p "$VHD_STATE_DIR"
    cat >"$VHD_STATE_FILE" <<EOF
VHD_PATH=$1
NBD_DEV=$2
PART_DEV=$3
DISLOCK_DIR=$4
DATA_DIR=$5
READ_ONLY=$6
ATTACH_ONLY=${7:-0}
EOF
}

vhd_state_clear() {
    rm -f "$VHD_STATE_FILE"
}

vhd_mounted() {
    local target="$1"
    [[ -n "$target" ]] && findmnt -n --mountpoint "$target" >/dev/null 2>&1
}

vhd_nbd_connected() {
    local dev="$1"
    local size
    [[ -b "$dev" ]] || return 1
    size=$(cat "/sys/block/$(basename "$dev")/size" 2>/dev/null || echo 0)
    [[ "$size" != 0 ]]
}

vhd_find_free_nbd() {
    local i size
    modprobe nbd max_part=16 >/dev/null 2>&1 || true
    for i in $(seq 0 15); do
        [[ -b "/dev/nbd$i" ]] || continue
        size=$(cat "/sys/block/nbd$i/size" 2>/dev/null || echo 0)
        if [[ "$size" == 0 ]]; then
            printf '/dev/nbd%s\n' "$i"
            return 0
        fi
    done
    return 1
}

vhd_wait_part() {
    local part="$1" n=0
    while (( n < 30 )); do
        [[ -b "$part" ]] && return 0
        sleep 0.2
        n=$((n + 1))
    done
    return 1
}

vhd_wait_partitions() {
    local disk="$1" n=0
    local base
    base=$(basename "$disk")
    while (( n < 30 )); do
        if lsblk -ln -o TYPE "$disk" 2>/dev/null | grep -qx part; then
            return 0
        fi
        if [[ -b "/dev/${base}p1" || -b "/dev/${base}p2" ]]; then
            return 0
        fi
        sleep 0.2
        n=$((n + 1))
    done
    partprobe "$disk" >/dev/null 2>&1 || true
    udevadm settle >/dev/null 2>&1 || true
    lsblk -ln -o TYPE "$disk" 2>/dev/null | grep -qx part
}

vhd_find_data_part() {
    local disk="$1" name type
    while read -r name type; do
        [[ "$type" == part ]] || continue
        if blkid -o value -s TYPE "/dev/$name" 2>/dev/null | grep -qx BitLocker; then
            printf '/dev/%s\n' "$name"
            return 0
        fi
    done < <(lsblk -ln -o NAME,TYPE "$disk")
    while read -r name type; do
        [[ "$type" == part ]] || continue
        type=$(blkid -o value -s TYPE "/dev/$name" 2>/dev/null || true)
        case "$type" in
            ntfs|vfat|exfat|ext4)
                printf '/dev/%s\n' "$name"
                return 0
                ;;
        esac
    done < <(lsblk -ln -o NAME,TYPE "$disk")
    return 1
}

vhd_safe_name() {
    local name="$1"
    name="${name//\//_}"
    name="$(vhd_trim "$name")"
    [[ -n "$name" ]] || name="vhd"
    printf '%s\n' "$name"
}

vhd_print_status() {
    local path nbd part dislock data ro label
    vhd_load_conf
    path="${VHD_PATH:-}"
    local -a local_vhds=()
    mapfile -t local_vhds < <(vhd_list_local)
    if [[ ${#local_vhds[@]} -gt 0 ]]; then
        echo "同目录 VHD:"
        for path_item in "${local_vhds[@]}"; do
            if [[ -n "$path" && "$path_item" == "$path" ]]; then
                printf '  - %s  （当前）\n' "$(basename "$path_item")"
            else
                printf '  - %s\n' "$(basename "$path_item")"
            fi
        done
    fi
    echo "文件: ${path:-未设置}"
    if [[ -n "$path" && -f "$path" ]]; then
        # 文件已被接入时 qemu-img 会拿不到锁。这里失败不能让菜单直接退出。
        local img_info=""
        if img_info=$(qemu-img info -f vpc "$path" 2>/dev/null); then
            awk '/virtual size|file format/ {print}' <<<"$img_info"
        else
            echo "信息: 文件正在使用，详情暂时读不到"
        fi
    elif [[ -n "$path" ]]; then
        vhd_warn "文件不存在。磁盘没挂上时，先确认 /media 下的卷还在。"
    fi

    nbd=$(vhd_state_get NBD_DEV || true)
    part=$(vhd_state_get PART_DEV || true)
    dislock=$(vhd_state_get DISLOCK_DIR || true)
    data=$(vhd_state_get DATA_DIR || true)
    ro=$(vhd_state_get READ_ONLY || true)

    if [[ -n "$nbd" ]] && vhd_nbd_connected "$nbd"; then
        echo "接入: $nbd"
    else
        echo "接入: 未接入"
    fi
    if [[ -n "$part" && -b "$part" ]]; then
        echo "分区: $part $(lsblk -dn -o FSTYPE "$part" 2>/dev/null || true)"
    else
        echo "分区: 无"
    fi
    if [[ -n "$dislock" ]] && vhd_mounted "$dislock"; then
        echo "解密: 已解开"
    else
        echo "解密: 未解开"
    fi
    if [[ -n "$data" ]] && vhd_mounted "$data"; then
        label=$(findmnt -n -o FSTYPE --mountpoint "$data" || true)
        if [[ "$ro" == 1 ]]; then
            echo "挂载: $data （只读，$label）"
        else
            echo "挂载: $data （$label）"
        fi
    elif [[ "$(vhd_state_get ATTACH_ONLY || true)" == 1 && -n "$part" && -b "$part" ]]; then
        local clear mp
        clear=$(vhd_cleartext_dev "$part" || true)
        mp=""
        if [[ -n "$clear" ]]; then
            mp=$(findmnt -n -o TARGET --source "$clear" 2>/dev/null | head -n 1 || true)
        fi
        if [[ -n "$mp" ]]; then
            echo "挂载: $mp （文件管理器已解锁）"
        else
            echo "挂载: 未挂载。BitLocker 可在文件管理器里点这个加密卷解锁"
        fi
    else
        echo "挂载: 未挂载"
    fi
}

vhd_cleartext_dev() {
    local part="$1" name type
    while read -r name type; do
        if [[ "$type" == crypt || "$name" == dm-* ]]; then
            printf '/dev/%s\n' "$name"
            return 0
        fi
    done < <(lsblk -ln -o NAME,TYPE "$part" 2>/dev/null)
    return 1
}

# 文件管理器解锁后，明文设备和挂载点不在 dislocker 目录里，卸载前要先收回。
vhd_release_desktop_unlock() {
    local nbd="$1" part clear mp
    [[ -n "$nbd" && -b "$nbd" ]] || return 0
    while read -r part; do
        [[ -b "$part" ]] || continue
        clear=$(vhd_cleartext_dev "$part" || true)
        [[ -n "$clear" ]] || continue
        while read -r mp; do
            [[ -n "$mp" ]] || continue
            umount "$mp" || return 1
        done < <(findmnt -n -o TARGET --source "$clear" 2>/dev/null || true)
        if command -v cryptsetup >/dev/null 2>&1 || [[ -x /usr/sbin/cryptsetup ]]; then
            /usr/sbin/cryptsetup close "$(basename "$clear")" 2>/dev/null || true
        fi
    done < <(lsblk -ln -o PATH,TYPE "$nbd" | awk '$2=="part" {print $1}')
}

vhd_ask_password() {
    local _vhd_pw_dest="$1"
    local buf=""
    if [[ -n "${VHD_PASSWORD:-}" ]]; then
        printf -v "$_vhd_pw_dest" '%s' "$VHD_PASSWORD"
        return 0
    fi
    if [[ ! -t 0 ]]; then
        vhd_fail "当前不是终端，无法输入密码"
        return 1
    fi
    printf 'BitLocker 密码: '
    IFS= read -r -s buf || true
    printf '\n'
    buf="${buf//$'\r'/}"
    if [[ -z "$buf" ]]; then
        vhd_fail "密码是空的"
        return 1
    fi
    printf -v "$_vhd_pw_dest" '%s' "$buf"
}

vhd_cleanup_partial() {
    local data="$1" dislock="$2" nbd="$3"
    if [[ -n "$data" ]] && vhd_mounted "$data"; then
        umount "$data" || true
    fi
    if [[ -n "$dislock" ]] && vhd_mounted "$dislock"; then
        umount "$dislock" || fusermount -u "$dislock" || true
    fi
    if [[ -n "$nbd" ]] && vhd_nbd_connected "$nbd"; then
        qemu-nbd -d "$nbd" >/dev/null || true
    fi
    [[ -n "$data" && -d "$data" ]] && rmdir "$data" 2>/dev/null || true
    [[ -n "$dislock" && -d "$dislock" ]] && rmdir "$dislock" 2>/dev/null || true
}

vhd_mount() {
    local read_only="${1:-0}"
    local path nbd part fstype dislock data label user uid gid
    local -a mount_opts

    vhd_load_conf
    vhd_need_cmds || return 1
    path="$VHD_PATH"
    if [[ -z "$path" ]]; then
        vhd_fail "没有给出 VHD 路径，也没有读到 vhd.conf"
        return 1
    fi
    if [[ ! -f "$path" ]]; then
        vhd_fail "找不到 VHD: $path"
        return 1
    fi

    data=$(vhd_state_get DATA_DIR || true)
    if [[ -n "$data" ]] && vhd_mounted "$data"; then
        vhd_ok "已经挂载在 $data"
        return 0
    fi

    if ! qemu-img info -f vpc "$path" >/dev/null 2>&1; then
        vhd_fail "这个文件不是能打开的 VHD"
        return 1
    fi

    nbd=$(vhd_find_free_nbd) || {
        vhd_fail "没有空闲的 nbd 设备"
        return 1
    }

    local -a nbd_args=(-f vpc -c "$nbd" "$path")
    if [[ "$read_only" == 1 ]]; then
        nbd_args=(-f vpc -r -c "$nbd" "$path")
    fi
    if ! qemu-nbd "${nbd_args[@]}"; then
        vhd_fail "接入 VHD 失败"
        return 1
    fi
    udevadm settle >/dev/null 2>&1 || true
    if ! vhd_wait_partitions "$nbd"; then
        vhd_cleanup_partial "" "" "$nbd"
        vhd_fail "VHD 已接入，但分区没有出现"
        return 1
    fi

    part=$(vhd_find_data_part "$nbd") || {
        vhd_cleanup_partial "" "" "$nbd"
        vhd_fail "VHD 里没有可挂载的数据分区"
        return 1
    }
    vhd_wait_part "$part" || true
    fstype=$(blkid -o value -s TYPE "$part" 2>/dev/null || true)

    user=$(vhd_desktop_user)
    uid=$(id -u "$user")
    gid=$(id -g "$user")
    dislock=""
    data=""

    if [[ "$fstype" == BitLocker ]]; then
        local password=""
        vhd_ask_password password || {
            vhd_cleanup_partial "" "" "$nbd"
            return 1
        }
        dislock="$VHD_STATE_DIR/dislocker"
        mkdir -p "$dislock"
        local -a dis_args=(-q -V "$part" -u"$password")
        if [[ "$read_only" == 1 ]]; then
            dis_args=(-q -r -V "$part" -u"$password")
        fi
        if ! dislocker "${dis_args[@]}" -- "$dislock"; then
            password=""
            vhd_cleanup_partial "" "$dislock" "$nbd"
            vhd_fail "BitLocker 密码不对，或解开失败"
            return 1
        fi
        password=""
        if [[ ! -f "$dislock/dislocker-file" ]]; then
            vhd_cleanup_partial "" "$dislock" "$nbd"
            vhd_fail "解开后没有得到磁盘内容"
            return 1
        fi
        label=$(blkid -o value -s LABEL "$dislock/dislocker-file" 2>/dev/null || true)
        label=$(vhd_safe_name "${label:-$(basename "$path" .vhd)}")
        data="$(vhd_mount_dir_for "$label")"
        mkdir -p "$data"
        mount_opts=(loop,uid="$uid",gid="$gid",umask=0022)
        [[ "$read_only" == 1 ]] && mount_opts=(loop,ro,uid="$uid",gid="$gid",umask=0022)
        if ! mount -o "$(IFS=,; echo "${mount_opts[*]}")" "$dislock/dislocker-file" "$data"; then
            vhd_cleanup_partial "$data" "$dislock" "$nbd"
            vhd_fail "NTFS 挂载失败"
            return 1
        fi
    else
        label=$(blkid -o value -s LABEL "$part" 2>/dev/null || true)
        label=$(vhd_safe_name "${label:-$(basename "$path" .vhd)}")
        data="$(vhd_mount_dir_for "$label")"
        mkdir -p "$data"
        mount_opts=(uid="$uid",gid="$gid",umask=0022)
        [[ "$read_only" == 1 ]] && mount_opts=(ro,uid="$uid",gid="$gid",umask=0022)
        if ! mount -o "$(IFS=,; echo "${mount_opts[*]}")" "$part" "$data"; then
            vhd_cleanup_partial "$data" "" "$nbd"
            vhd_fail "分区挂载失败"
            return 1
        fi
    fi

    vhd_state_write "$path" "$nbd" "$part" "$dislock" "$data" "$read_only"
    vhd_ok "已挂载到 $data"
}

vhd_attach() {
    local read_only="${1:-0}"
    local path nbd part fstype

    vhd_load_conf
    vhd_need_cmds || return 1
    path="$VHD_PATH"
    if [[ -z "$path" || ! -f "$path" ]]; then
        vhd_fail "找不到 VHD: ${path:-未设置}"
        return 1
    fi
    nbd=$(vhd_state_get NBD_DEV || true)
    if [[ -n "$nbd" ]] && vhd_nbd_connected "$nbd"; then
        vhd_ok "已经接入 $nbd。BitLocker 可在文件管理器里解锁"
        return 0
    fi
    if ! qemu-img info -f vpc "$path" >/dev/null 2>&1; then
        vhd_fail "这个文件不是能打开的 VHD"
        return 1
    fi
    nbd=$(vhd_find_free_nbd) || {
        vhd_fail "没有空闲的 nbd 设备"
        return 1
    }
    local -a nbd_args=(-f vpc -c "$nbd" "$path")
    [[ "$read_only" == 1 ]] && nbd_args=(-f vpc -r -c "$nbd" "$path")
    if ! qemu-nbd "${nbd_args[@]}"; then
        vhd_fail "接入 VHD 失败"
        return 1
    fi
    udevadm settle >/dev/null 2>&1 || true
    if ! vhd_wait_partitions "$nbd"; then
        vhd_cleanup_partial "" "" "$nbd"
        vhd_fail "VHD 已接入，但分区没有出现"
        return 1
    fi
    part=$(vhd_find_data_part "$nbd" || true)
    fstype=""
    [[ -n "$part" ]] && fstype=$(blkid -o value -s TYPE "$part" 2>/dev/null || true)
    vhd_state_write "$path" "$nbd" "${part:-}" "" "" "$read_only" 1
    if [[ "$fstype" == BitLocker ]]; then
        vhd_ok "已接入 $nbd。请在文件管理器里打开这个加密卷并输入密码"
    else
        vhd_ok "已接入 $nbd。可在文件管理器里挂载"
    fi
}

vhd_umount() {
    local nbd part dislock data
    nbd=$(vhd_state_get NBD_DEV || true)
    dislock=$(vhd_state_get DISLOCK_DIR || true)
    data=$(vhd_state_get DATA_DIR || true)

    if [[ -z "$nbd" && -z "$data" ]]; then
        vhd_fail "当前没有由本脚本挂上的 VHD"
        return 1
    fi

    if [[ -n "$data" ]] && vhd_mounted "$data"; then
        if ! umount "$data"; then
            vhd_fail "卸载失败，目录可能仍被占用: $data"
            return 1
        fi
    fi
    if [[ -n "$dislock" ]] && vhd_mounted "$dislock"; then
        if ! umount "$dislock" && ! fusermount -u "$dislock"; then
            vhd_fail "解密层卸载失败: $dislock"
            return 1
        fi
    fi
    if [[ -n "$nbd" ]] && vhd_nbd_connected "$nbd"; then
        if ! vhd_release_desktop_unlock "$nbd"; then
            vhd_fail "文件管理器里的解锁卷还在使用，先关掉相关窗口再卸载"
            return 1
        fi
    fi
    if [[ -n "$nbd" ]] && vhd_nbd_connected "$nbd"; then
        if ! qemu-nbd -d "$nbd" >/dev/null; then
            vhd_fail "断开 VHD 失败: $nbd"
            return 1
        fi
    fi
    [[ -n "$data" && -d "$data" ]] && rmdir "$data" 2>/dev/null || true
    [[ -n "$dislock" && -d "$dislock" ]] && rmdir "$dislock" 2>/dev/null || true
    vhd_state_clear
    vhd_ok "已卸载"
}

vhd_open_attached() {
    local part clear mp
    if vhd_open_dir; then
        return 0
    fi
    part=$(vhd_state_get PART_DEV || true)
    clear=""
    mp=""
    if [[ -n "$part" && -b "$part" ]]; then
        clear=$(vhd_cleartext_dev "$part" || true)
        if [[ -n "$clear" ]]; then
            mp=$(findmnt -n -o TARGET --source "$clear" 2>/dev/null | head -n 1 || true)
        fi
    fi
    if [[ -z "$mp" ]]; then
        vhd_fail "还没有挂载。BitLocker 请先在文件管理器里解锁"
        return 1
    fi
    DATA_DIR_OPEN="$mp" vhd_open_dir_at "$mp"
}

vhd_open_dir_at() {
    local data="$1" user
    user=$(vhd_desktop_user)
    if command -v xdg-open >/dev/null 2>&1; then
        if [[ "$(id -u)" -eq 0 && "$user" != root ]]; then
            sudo -u "$user" -E xdg-open "$data" >/dev/null 2>&1 || true
        else
            xdg-open "$data" >/dev/null 2>&1 || true
        fi
    fi
    vhd_ok "目录是 $data"
}

vhd_open_dir() {
    local data user
    data=$(vhd_state_get DATA_DIR || true)
    if [[ -z "$data" ]] || ! vhd_mounted "$data"; then
        return 1
    fi
    user=$(vhd_desktop_user)
    if command -v xdg-open >/dev/null 2>&1; then
        if [[ "$(id -u)" -eq 0 && "$user" != root ]]; then
            sudo -u "$user" -E xdg-open "$data" >/dev/null 2>&1 || true
        else
            xdg-open "$data" >/dev/null 2>&1 || true
        fi
    fi
    vhd_ok "目录是 $data"
}
