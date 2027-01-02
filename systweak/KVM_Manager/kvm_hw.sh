#!/bin/bash
# 系统类型、固件、Windows 硬件、路径权限、virtio-win 帮助。
# 由 6-kvm_create.sh、3-kvm_vm.sh、kvm-guide.sh 引用。

KVM_HW_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
KVM_XML_PY="$KVM_HW_DIR/kvm_xml.py"

KVM_VIRTIO_WIN_URL="https://fedorapeople.org/groups/virt/virtio-win/direct-downloads/stable-virtio/virtio-win.iso"
KVM_VIRTIO_WIN_ARCHIVE="https://fedorapeople.org/groups/virt/virtio-win/direct-downloads/archive-virtio/"
KVM_VIRTIO_WIN_GT_URL="https://fedorapeople.org/groups/virt/virtio-win/direct-downloads/stable-virtio/virtio-win-gt-x64.msi"
KVM_WINFSP_URL="https://github.com/winfsp/winfsp/releases/download/v2.2/winfsp-2.2.26323.msi"
KVM_WINFSP_NAME="winfsp-2.2.26323.msi"

kvm_xml_py() {
    command -v python3 >/dev/null 2>&1 || kvm_die "需要 python3 才能改虚拟机硬件配置"
    [ -f "$KVM_XML_PY" ] || kvm_die "找不到 $KVM_XML_PY"
    python3 "$KVM_XML_PY" "$@"
}

kvm_q35_machine() {
    local latest=""
    if command -v qemu-system-x86_64 >/dev/null 2>&1; then
        latest=$(qemu-system-x86_64 -machine help 2>/dev/null | awk '
            $1 ~ /^pc-q35-[0-9]/ { print $1 }
        ' | sort -V | tail -1)
    fi
    if [ -n "$latest" ]; then
        printf '%s\n' "$latest"
    else
        printf '%s\n' "q35"
    fi
}

kvm_qemu_user() {
    if getent passwd libvirt-qemu >/dev/null 2>&1; then
        printf '%s\n' "libvirt-qemu"
    elif getent passwd qemu >/dev/null 2>&1; then
        printf '%s\n' "qemu"
    else
        printf '%s\n' "libvirt-qemu"
    fi
}

kvm_os_label() {
    case "$1" in
        linux) printf '%s\n' "Linux" ;;
        win10) printf '%s\n' "Windows 10" ;;
        win11) printf '%s\n' "Windows 11" ;;
        unknown|"") printf '%s\n' "未标记" ;;
        *) printf '%s\n' "${1:-未标记}" ;;
    esac
}

kvm_firmware_label() {
    case "$1" in
        bios) printf '%s\n' "BIOS" ;;
        uefi) printf '%s\n' "UEFI" ;;
        uefi-sb) printf '%s\n' "UEFI + Secure Boot" ;;
        *) printf '%s\n' "${1:-未知}" ;;
    esac
}

# 默认硬件。结果写到调用方的变量：由 kvm_hw_defaults 设置 KVM_HW_*。
kvm_hw_defaults() {
    local os_id="$1"
    KVM_HW_OS="$os_id"
    case "$os_id" in
        win10)
            KVM_HW_FIRMWARE="bios"
            KVM_HW_DISK_BUS="sata"
            KVM_HW_NIC="e1000e"
            KVM_HW_VIDEO="qxl"
            KVM_HW_TPM="0"
            KVM_HW_MEM="4"
            KVM_HW_CPU="2"
            KVM_HW_DISK="64"
            ;;
        win11)
            KVM_HW_FIRMWARE="uefi-sb"
            KVM_HW_DISK_BUS="sata"
            KVM_HW_NIC="e1000e"
            KVM_HW_VIDEO="qxl"
            KVM_HW_TPM="1"
            KVM_HW_MEM="4"
            KVM_HW_CPU="2"
            KVM_HW_DISK="64"
            ;;
        *)
            KVM_HW_OS="linux"
            KVM_HW_FIRMWARE="bios"
            KVM_HW_DISK_BUS="virtio"
            KVM_HW_NIC="virtio"
            KVM_HW_VIDEO="virtio"
            KVM_HW_TPM="0"
            KVM_HW_MEM="4"
            KVM_HW_CPU="2"
            KVM_HW_DISK="32"
            ;;
    esac
    KVM_HW_VIRTIO_ISO=""
}

kvm_find_ovmf() {
    local mode="$1"
    local -a codes=() vars=()
    if [ "$mode" = "uefi-sb" ]; then
        codes=(
            /usr/share/OVMF/OVMF_CODE_4M.ms.fd
            /usr/share/OVMF/OVMF_CODE.ms.fd
            /usr/share/OVMF/OVMF_CODE_4M.secboot.fd
        )
        vars=(
            /usr/share/OVMF/OVMF_VARS_4M.ms.fd
            /usr/share/OVMF/OVMF_VARS.ms.fd
            /usr/share/OVMF/OVMF_VARS_4M.fd
            /usr/share/OVMF/OVMF_VARS.fd
        )
    else
        codes=(
            /usr/share/OVMF/OVMF_CODE_4M.fd
            /usr/share/OVMF/OVMF_CODE.fd
            /usr/share/ovmf/OVMF.fd
        )
        vars=(
            /usr/share/OVMF/OVMF_VARS_4M.fd
            /usr/share/OVMF/OVMF_VARS.fd
        )
    fi
    local c v
    for c in "${codes[@]}"; do
        [ -f "$c" ] || continue
        for v in "${vars[@]}"; do
            if [ -f "$v" ]; then
                printf '%s\n%s\n' "$c" "$v"
                return 0
            fi
        done
        printf '%s\n\n' "$c"
        return 0
    done
    return 1
}

kvm_require_ovmf() {
    local mode="${1:-uefi}"
    if kvm_find_ovmf "$mode" >/dev/null; then
        return 0
    fi
    kvm_die "没有找到 OVMF 固件。请安装: sudo apt install ovmf"
}

kvm_require_swtpm() {
    if command -v swtpm >/dev/null 2>&1; then
        return 0
    fi
    kvm_die "没有找到 swtpm，无法提供 TPM 2.0。请安装: sudo apt install swtpm swtpm-tools"
}

kvm_nvram_path() {
    local name="$1"
    printf '%s\n' "/var/lib/libvirt/qemu/nvram/${name}_VARS.fd"
}

kvm_virtio_win_help() {
    local dest
    dest="$(kvm_desktop_home)/下载/virtio-win.iso"
    kvm_heading "virtio-win.iso"
    echo
    echo "Windows 原版安装盘没有 VirtIO 驱动。系统盘如果用 VirtIO，安装时要再挂这张驱动光盘。"
    echo
    kvm_kv "官方稳定版:" "$KVM_VIRTIO_WIN_URL" path
    kvm_kv "历史版本:" "$KVM_VIRTIO_WIN_ARCHIVE" path
    kvm_kv "建议放到:" "$dest" path
    echo
    echo "下载示例:"
    echo "  mkdir -p \"$(dirname "$dest")\""
    echo "  curl -L -o \"$dest\" \\"
    echo "    $KVM_VIRTIO_WIN_URL"
    echo
    echo "安装时:"
    echo "  1. 选盘界面如果看不到硬盘，点「加载驱动程序」"
    echo "  2. Windows 10 选 viostor\\w10\\amd64"
    echo "  3. Windows 11 选 viostor\\w11\\amd64"
    echo "  4. 装完系统后运行 virtio-win-guest-tools.exe"
    echo "  5. 驱动装好后，可以关机把磁盘、网卡、显卡改回 VirtIO"
    echo
    echo "没有这份 ISO 时，系统盘改用 SATA，Windows 安装盘就能直接看到硬盘。"
}

kvm_find_virtio_win() {
    local home path
    home=$(kvm_desktop_home)
    for path in \
        "${KVM_HW_VIRTIO_ISO:-}" \
        "$home/下载/virtio-win.iso" \
        "$home/Downloads/virtio-win.iso" \
        "$home/下载/Archive/virtio-win.iso" \
        "$home/下载/kvm-drivers/virtio-win.iso" \
        "/var/lib/libvirt/images/virtio-win.iso" \
        "/usr/share/virtio-win/virtio-win.iso"
    do
        [ -n "$path" ] && [ -f "$path" ] || continue
        printf '%s\n' "$path"
        return 0
    done
    return 1
}

kvm_driver_dir() {
    printf '%s\n' "$(kvm_desktop_home)/下载/kvm-drivers"
}

kvm_ensure_driver_dir() {
    local dir user
    dir=$(kvm_driver_dir)
    user=$(kvm_desktop_user)
    mkdir -p "$dir"
    if [ "$(id -u)" -eq 0 ] && [ -n "$user" ] && [ "$user" != "root" ]; then
        chown "$user:$user" "$dir" 2>/dev/null || true
    fi
    printf '%s\n' "$dir"
}

kvm_normalize_proxy() {
    local value="${1:-}"
    value=$(kvm_trim "$value")
    [ -n "$value" ] || return 1
    if [[ "$value" =~ ^[0-9]+$ ]]; then
        printf 'http://127.0.0.1:%s\n' "$value"
        return 0
    fi
    if [[ "$value" != *://* ]]; then
        printf 'http://%s\n' "$value"
        return 0
    fi
    printf '%s\n' "$value"
}

kvm_port_open() {
    local host="$1" port="$2"
    python3 - "$host" "$port" <<'PY'
import socket, sys
host, port = sys.argv[1], int(sys.argv[2])
try:
    sock = socket.create_connection((host, port), 0.3)
    sock.close()
except OSError:
    raise SystemExit(1)
PY
}

kvm_resolve_download_proxy() {
    local chosen="" key value
    case "${KVM_DOWNLOAD_PROXY:-}" in
        none|NONE|直连|direct) return 1 ;;
    esac
    if chosen=$(kvm_normalize_proxy "${KVM_DOWNLOAD_PROXY:-}"); then
        printf '%s\n' "$chosen"
        return 0
    fi
    for key in https_proxy HTTPS_PROXY http_proxy HTTP_PROXY all_proxy ALL_PROXY; do
        value="${!key:-}"
        if chosen=$(kvm_normalize_proxy "$value"); then
            printf '%s\n' "$chosen"
            return 0
        fi
    done
    if kvm_port_open 127.0.0.1 10808; then
        printf '%s\n' "http://127.0.0.1:10808"
        return 0
    fi
    return 1
}

kvm_ask_download_proxy() {
    local current hint choice
    if [ -n "${KVM_DOWNLOAD_PROXY:-}" ]; then
        return 0
    fi
    current=$(kvm_resolve_download_proxy || true)
    if [ -n "$current" ]; then
        hint="$current"
    else
        hint="直连"
    fi
    if [ ! -t 0 ]; then
        if [ -n "$current" ]; then
            KVM_DOWNLOAD_PROXY="$current"
        fi
        return 0
    fi
    echo "下载代理 [$hint]："
    echo "  空回车用上面的值。可填 10808，或 http://127.0.0.1:10808。填 none 表示直连。"
    echo -n "代理: "
    kvm_read_line choice
    case "$choice" in
        "")
            if [ -n "$current" ]; then
                KVM_DOWNLOAD_PROXY="$current"
            else
                KVM_DOWNLOAD_PROXY="none"
            fi
            ;;
        none|NONE|直连|direct)
            KVM_DOWNLOAD_PROXY="none"
            ;;
        *)
            KVM_DOWNLOAD_PROXY=$(kvm_normalize_proxy "$choice") || kvm_die "代理格式不对: $choice"
            ;;
    esac
}

kvm_download_file() {
    local url="$1" dest="$2" tmp proxy curl_args=()
    command -v curl >/dev/null 2>&1 || kvm_die "下载需要 curl。请安装: sudo apt install curl"
    mkdir -p "$(dirname "$dest")"
    tmp="${dest}.part"
    proxy=""
    if [ "${KVM_DOWNLOAD_PROXY:-}" != "none" ]; then
        proxy=$(kvm_resolve_download_proxy || true)
    fi
    curl_args=(-L --fail --retry 2 --retry-delay 2 --connect-timeout 20 -o "$tmp")
    if [ -t 1 ]; then
        curl_args+=(--progress-bar)
    else
        curl_args+=(-sS)
    fi
    if [ -n "$proxy" ]; then
        curl_args+=(--proxy "$proxy")
        kvm_info "通过代理下载: $proxy"
    fi
    kvm_info "下载: $url"
    if ! curl "${curl_args[@]}" "$url"; then
        rm -f "$tmp"
        kvm_die "下载失败: $url"
    fi
    mv -f "$tmp" "$dest"
    if [ "$(id -u)" -eq 0 ]; then
        chown "$(kvm_desktop_user):$(kvm_desktop_user)" "$dest" 2>/dev/null || true
    fi
    kvm_ok "已保存: $dest"
}

kvm_file_ready() {
    local path="$1" min_bytes="${2:-1024}"
    [ -f "$path" ] || return 1
    [ "$(stat -c%s "$path" 2>/dev/null || echo 0)" -ge "$min_bytes" ]
}

kvm_ensure_virtio_win_iso() {
    local found dest
    if found=$(kvm_find_virtio_win); then
        printf '%s\n' "$found"
        return 0
    fi
    dest="$(kvm_desktop_home)/下载/virtio-win.iso"
    mkdir -p "$(dirname "$dest")"
    kvm_download_file "$KVM_VIRTIO_WIN_URL" "$dest" >&2
    printf '%s\n' "$dest"
}

kvm_ensure_winfsp_msi() {
    local dest
    dest="$(kvm_ensure_driver_dir)/$KVM_WINFSP_NAME"
    if kvm_file_ready "$dest" 1000000; then
        printf '%s\n' "$dest"
        return 0
    fi
    kvm_download_file "$KVM_WINFSP_URL" "$dest" >&2
    printf '%s\n' "$dest"
}

kvm_ensure_virtio_gt_msi() {
    local dest
    dest="$(kvm_ensure_driver_dir)/virtio-win-gt-x64.msi"
    if kvm_file_ready "$dest" 1000000; then
        printf '%s\n' "$dest"
        return 0
    fi
    kvm_download_file "$KVM_VIRTIO_WIN_GT_URL" "$dest" >&2
    printf '%s\n' "$dest"
}

kvm_make_windows_driver_iso() {
    local dir iso winfsp gt
    dir=$(kvm_ensure_driver_dir)
    iso="$dir/kvm-windows-drivers.iso"
    winfsp=$(kvm_ensure_winfsp_msi)
    gt=$(kvm_ensure_virtio_gt_msi)
    if kvm_file_ready "$iso" 1000000 && [ "$iso" -nt "$winfsp" ] && [ "$iso" -nt "$gt" ]; then
        printf '%s\n' "$iso"
        return 0
    fi
    if command -v genisoimage >/dev/null 2>&1; then
        genisoimage -quiet -o "$iso" -J -R -V KVMDRV "$winfsp" "$gt"
    elif command -v xorriso >/dev/null 2>&1; then
        xorriso -as mkisofs -quiet -o "$iso" -J -R -V KVMDRV "$winfsp" "$gt"
    elif command -v mkisofs >/dev/null 2>&1; then
        mkisofs -quiet -o "$iso" -J -R -V KVMDRV "$winfsp" "$gt"
    else
        return 1
    fi
    if [ "$(id -u)" -eq 0 ]; then
        chown "$(kvm_desktop_user):$(kvm_desktop_user)" "$iso" 2>/dev/null || true
    fi
    printf '%s\n' "$iso"
}

# 实时过滤。参数：提示语，然后 id|显示名 ...
# 成功时打印选中的 id。取消返回 1。
kvm_pick_live() {
    local prompt="$1"
    shift
    local -a items=("$@")
    [ "${#items[@]}" -gt 0 ] || return 1
    if [ ! -t 0 ] || [ ! -t 1 ] || ! command -v python3 >/dev/null 2>&1; then
        kvm_pick_live_fallback "$prompt" "${items[@]}"
        return
    fi
    python3 - "$prompt" "${items[@]}" <<'PY'
import os, sys, termios, tty

prompt = sys.argv[1]
raw_items = sys.argv[2:]
items = []
for raw in raw_items:
    if "|" in raw:
        key, label = raw.split("|", 1)
    else:
        key, label = raw, raw
    items.append((key, label))

def width(text):
    n = 0
    for ch in text:
        n += 2 if ord(ch) > 127 else 1
    return n

def matches(query):
    q = query.strip().lower()
    if not q:
        return items[:]
    out = []
    for key, label in items:
        blob = f"{key} {label}".lower()
        if q in blob:
            out.append((key, label))
    return out

fd = sys.stdin.fileno()
old = termios.tcgetattr(fd)
query = ""
index = 0
chosen = None
cancelled = False

def read_key():
    ch = sys.stdin.read(1)
    if ch == "\x1b":
        rest = sys.stdin.read(2)
        return ch + rest
    return ch

def draw():
    nonlocal index
    filtered = matches(query)
    if index >= len(filtered):
        index = max(0, len(filtered) - 1)
    sys.stderr.write("\033[2J\033[H")
    sys.stderr.write(prompt + "\n")
    sys.stderr.write("输入文字过滤，例如 win。上下键移动，回车确认，Esc 取消。\n\n")
    sys.stderr.write(f"过滤: {query}_\n\n")
    if not filtered:
        sys.stderr.write("  （没有匹配项）\n")
    else:
        for i, (_key, label) in enumerate(filtered):
            mark = ">" if i == index else " "
            sys.stderr.write(f" {mark} {i + 1}) {label}\n")
        if len(filtered) == 1:
            sys.stderr.write("\n只剩一项，回车即可选用。\n")
    sys.stderr.flush()
    return filtered

try:
    tty.setcbreak(fd)
    while True:
        filtered = draw()
        ch = read_key()
        if ch in ("\n", "\r"):
            if filtered:
                chosen = filtered[index][0]
                break
            continue
        if ch in ("\x03", "\x1b"):
            cancelled = True
            break
        if ch == "\x1b[A":
            if filtered:
                index = (index - 1) % len(filtered)
            continue
        if ch == "\x1b[B":
            if filtered:
                index = (index + 1) % len(filtered)
            continue
        if ch in ("\x7f", "\b"):
            query = query[:-1]
            index = 0
            continue
        if ch.isprintable():
            query += ch
            index = 0
finally:
    termios.tcsetattr(fd, termios.TCSADRAIN, old)
    sys.stderr.write("\n")
    sys.stderr.flush()

if cancelled or not chosen:
    sys.exit(1)
print(chosen)
PY
}

kvm_pick_live_fallback() {
    local prompt="$1"
    shift
    local -a items=("$@")
    local i=1 raw key label choice
    echo "$prompt" >&2
    for raw in "${items[@]}"; do
        key="${raw%%|*}"
        label="${raw#*|}"
        printf "  %s) %s\n" "$i" "$label" >&2
        ((i++)) || true
    done
    echo -n "请选择序号（空回车取消）: " >&2
    kvm_read_choice choice
    if [ -z "$choice" ]; then
        return 1
    fi
    if [[ "$choice" =~ ^[0-9]+$ ]] && [ "$choice" -ge 1 ] && [ "$choice" -le "${#items[@]}" ]; then
        raw="${items[$((choice - 1))]}"
        printf '%s\n' "${raw%%|*}"
        return 0
    fi
    for raw in "${items[@]}"; do
        key="${raw%%|*}"
        label="${raw#*|}"
        if [ "$choice" = "$key" ] || [ "$choice" = "$label" ]; then
            printf '%s\n' "$key"
            return 0
        fi
    done
    kvm_warn "无效选择: $choice" >&2
    return 1
}

kvm_pick_os() {
    kvm_pick_live "选择要安装的系统" \
        "linux|Linux" \
        "win10|Windows 10" \
        "win11|Windows 11"
}

kvm_hw_inspect() {
    local domain="$1"
    kvm_virsh dumpxml "$domain" | kvm_xml_py inspect
}

kvm_hw_field() {
    local blob="$1" key="$2"
    printf '%s\n' "$blob" | awk -F= -v k="$key" '$1 == k { sub(/^[^=]*=/, ""); print; exit }'
}

kvm_define_xml_file() {
    local tmp="$1" out rc=0
    if out=$(kvm_virsh define "$tmp" 2>&1); then
        kvm_ok "$out"
    else
        rc=$?
        echo "$out" >&2
        return "$rc"
    fi
    return 0
}

kvm_hw_apply_dump() {
    local domain="$1"
    shift
    local tmp xml
    tmp=$(mktemp)
    xml=$(kvm_virsh dumpxml "$domain")
    if ! printf '%s\n' "$xml" | kvm_xml_py "$@" > "$tmp"; then
        rm -f "$tmp"
        return 1
    fi
    if ! kvm_virsh define "$tmp" >/dev/null; then
        rm -f "$tmp"
        kvm_die "写入虚拟机配置失败: $domain"
    fi
    rm -f "$tmp"
}

# 检查 libvirt-qemu 能否走进路径的每一层，并读取文件。
# 失败时打印原因，返回 1。成功返回 0。
kvm_path_access_report() {
    local path="$1" need_write="${2:-0}"
    local user dir parent failed=0 rc=0
    user=$(kvm_qemu_user)
    path=$(kvm_realpath "$path")

    if [ ! -e "$path" ]; then
        kvm_warn "路径不存在: $path"
        return 1
    fi

    kvm_as_qemu() {
        if [ "$(id -u)" -eq 0 ]; then
            sudo -u "$user" "$@"
        elif sudo -n -u "$user" true 2>/dev/null; then
            sudo -n -u "$user" "$@"
        else
            return 2
        fi
    }

    parent=$(dirname "$path")
    dir="/"
    local part
    local IFS='/'
    # 从根走到文件所在目录
    local -a parts=()
    read -r -a parts <<< "${parent#/}"
    local acc=""
    for part in "${parts[@]}"; do
        [ -n "$part" ] || continue
        acc="${acc}/${part}"
        rc=0
        kvm_as_qemu test -x "$acc" || rc=$?
        if [ "$rc" -eq 0 ]; then
            continue
        fi
        if [ "$rc" -eq 2 ]; then
            # 不能切换到 qemu 用户时，看 other 执行位和 ACL，不看当前用户自己能不能进
            if python3 -c 'import os,sys; st=os.stat(sys.argv[1]); raise SystemExit(0 if st.st_mode & 0o001 else 1)' "$acc" \
                || getfacl -p "$acc" 2>/dev/null | grep -q "user:${user}:..x"; then
                continue
            fi
        fi
        kvm_warn "$user 进不去目录: $acc"
        echo "  请执行: sudo setfacl -m u:${user}:--x $acc"
        failed=1
        break
    done

    if [ "$failed" -eq 0 ]; then
        rc=0
        kvm_as_qemu test -r "$path" || rc=$?
        if [ "$rc" -ne 0 ]; then
            if [ "$rc" -eq 2 ]; then
                if ! python3 -c 'import os,sys; st=os.stat(sys.argv[1]); raise SystemExit(0 if st.st_mode & 0o004 else 1)' "$path" \
                    && ! getfacl -p "$path" 2>/dev/null | grep -q "user:${user}:r"; then
                    kvm_warn "$user 读不到文件: $path"
                    echo "  请执行: sudo setfacl -m u:${user}:r $path"
                    failed=1
                fi
            else
                kvm_warn "$user 读不到文件: $path"
                echo "  请执行: sudo setfacl -m u:${user}:r $path"
                failed=1
            fi
        fi
        if [ "$need_write" = "1" ] && [ "$failed" -eq 0 ]; then
            rc=0
            kvm_as_qemu test -w "$path" || rc=$?
            if [ "$rc" -ne 0 ]; then
                if [ "$rc" -ne 2 ] || { ! python3 -c 'import os,sys; st=os.stat(sys.argv[1]); raise SystemExit(0 if st.st_mode & 0o002 else 1)' "$path" && ! getfacl -p "$path" 2>/dev/null | grep -q "user:${user}:.*w"; }; then
                    kvm_warn "$user 写不了磁盘: $path"
                    echo "  可先: sudo chgrp $user \"$path\" && sudo chmod 660 \"$path\""
                    failed=1
                fi
            fi
        fi
    fi
    unset -f kvm_as_qemu
    [ "$failed" -eq 0 ]
}

kvm_preflight_paths() {
    local path need_write="${2:-0}"
    shift || true
    local failed=0
    for path in "$@"; do
        [ -n "$path" ] || continue
        kvm_path_access_report "$path" "$need_write" || failed=1
    done
    [ "$failed" -eq 0 ]
}

kvm_preflight_start_env() {
    local domain="$1"
    local blob os firmware disk_bus tpm loader nvram virtio_iso
    local line kind target path
    local failed=0

    blob=$(kvm_hw_inspect "$domain" 2>/dev/null || true)
    os=$(kvm_hw_field "$blob" os)
    firmware=$(kvm_hw_field "$blob" firmware)
    disk_bus=$(kvm_hw_field "$blob" disk_bus)
    tpm=$(kvm_hw_field "$blob" tpm)
    loader=$(kvm_hw_field "$blob" loader)
    nvram=$(kvm_hw_field "$blob" nvram)
    virtio_iso=$(kvm_hw_field "$blob" virtio_iso)

    while IFS= read -r line; do
        [ -n "$line" ] || continue
        IFS='|' read -r kind target path <<< "$line"
        [ -e "$path" ] || continue
        if [ "$kind" = "cdrom" ]; then
            kvm_path_access_report "$path" 0 || failed=1
        else
            kvm_path_access_report "$path" 1 || failed=1
        fi
    done < <(kvm_domain_file_sources "$domain")

    if [ -n "$nvram" ] && [ -e "$nvram" ]; then
        kvm_path_access_report "$nvram" 1 || failed=1
    fi
    if [ -n "$loader" ] && [ ! -f "$loader" ]; then
        kvm_warn "UEFI 固件文件不存在: $loader"
        echo "  请安装: sudo apt install ovmf"
        failed=1
    fi

    if [ "$os" = "win11" ] || { [ "$firmware" = "uefi-sb" ] && [ "$tpm" = "1" ]; }; then
        if [ "$firmware" = "bios" ]; then
            kvm_warn "这台 Windows 11 虚拟机还是 BIOS。安装需要 UEFI。"
            failed=1
        fi
        if [ "$tpm" != "1" ]; then
            kvm_warn "这台 Windows 11 虚拟机没有 TPM 2.0。"
            failed=1
        fi
        if [ "$firmware" = "uefi-sb" ]; then
            local smm
            smm=$(kvm_hw_field "$blob" smm)
            if [ "$smm" != "1" ]; then
                kvm_warn "Secure Boot 需要打开 SMM。"
                failed=1
            fi
        fi
        if ! command -v swtpm >/dev/null 2>&1; then
            kvm_warn "没有 swtpm。请安装: sudo apt install swtpm swtpm-tools"
            failed=1
        fi
    fi

    if [[ "$os" == win* ]] && [ "$disk_bus" = "virtio" ] && [ -z "$virtio_iso" ]; then
        kvm_warn "系统盘是 VirtIO，并且没有挂 virtio-win.iso。Windows 安装盘可能看不见硬盘。"
        echo "  可改用 SATA，或挂上驱动光盘。帮助: 新建向导里的 virtio-win 说明"
    fi

    if [ "$failed" -ne 0 ]; then
        kvm_die "启动前检查没有通过。按上面的说明处理后重试。"
    fi
}

kvm_wizard_keep_or_abort() {
    local summary="$1"
    local choice
    echo
    kvm_warn "这一步没有完成。前面已经填好的内容还在。"
    printf '%s\n' "$summary"
    echo
    kvm_print_menu_1col "1) 继续改这一项" "2) 中断向导"
    echo -n "请选择 [1/2]: "
    kvm_read_choice choice
    case "$choice" in
        2|q|Q) return 1 ;;
        *) return 0 ;;
    esac
}
