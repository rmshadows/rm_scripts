#!/bin/bash
# VM 共享文件夹（9p virtio-fs mount）查看与配置

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=kvm_lib.sh
source "$SCRIPT_DIR/kvm_lib.sh"
# shellcheck source=kvm_hw.sh
source "$SCRIPT_DIR/kvm_hw.sh"

usage() {
    cat <<'EOF'
用法: kvm_share.sh <命令> [参数...]

管理 VM 的 host 目录共享（libvirt filesystem）。
默认宿主机目录是桌面用户的 ~/VM_Share。
Guest 内需要挂载 tag；脚本会打印命令。虚拟机开着且装了 qemu-guest-agent 时，setup 会尝试自动挂载。
Windows 虚拟机会改问盘符，并可代理下载 virtio-win / WinFsp，再尝试自动安装和挂盘。

命令:
  status [VM]                       先查看共享和剪贴板是否已配置
  has-share [VM]                    已有共享返回 0，否则返回 1
  list [VM]                         列出共享目录
  add [VM] [宿主机路径] [Guest标签] [media|mnt|盘符]
                                    添加共享（需 VM 已关机）
                                    路径默认 ~/VM_Share，标签默认 Share
                                    Linux 默认挂到 /media/用户名/<标签>，也可选 mnt
                                    Windows 默认挂成 Z:
  remove [VM] <Guest标签>           移除共享（需 VM 已关机）
  guide [VM]                        打印 Guest 挂载与剪贴板命令
  setup [--start] [--media|--mnt|--letter Z:] [--proxy 10808] [VM]
                                    尝试在 Guest 里自动挂载共享
  drivers [--proxy 10808] [VM]      下载并挂上 Windows 共享所需驱动
  ask-where [VM] [标签]             询问虚拟机里挂到哪里，打印 media、mnt 或盘符
  guest-kind [VM]                   判断 windows / linux / unknown
  spice [VM]                        先显示剪贴板状态，未配置时再询问是否打开

示例:
  kvm_share.sh list win10-dev
  kvm_share.sh add debian13
  kvm_share.sh add debian13 /home/jessie/VM_Share/FTR Share
  kvm_share.sh add debian13 /home/jessie/VM_Share Share mnt
  kvm_share.sh add win10-dev /home/jessie/VM_Share Share Z:
  kvm_share.sh guide debian13
  kvm_share.sh setup debian13
  kvm_share.sh setup --letter Z: --proxy 10808 win10-dev
  kvm_share.sh spice debian-kde
  kvm_share.sh remove debian13 Share

EOF
}

# 解析 dumpxml 中的 filesystem，输出: tag|host_path|mode|driver
kvm_share_parse_filesystems() {
    local domain="$1"
    kvm_virsh dumpxml "$domain" | awk '
        /<filesystem / { tag=""; dir=""; mode=""; driver="9p"; in_fs=1 }
        in_fs {
            if (/accessmode=/) {
                sub(/.*accessmode='"'"'/, "")
                sub(/'"'"'.*/, "")
                mode=$0
            }
            if (/<driver / && /virtiofs/) driver="virtiofs"
            if (/<source dir='"'"'/) { split($0, a, "'\''"); dir=a[2] }
            if (/<target dir='"'"'/) { split($0, a, "'\''"); tag=a[2] }
        }
        in_fs && /<\/filesystem>/ {
            if (tag != "") print tag "|" dir "|" mode "|" driver
            in_fs=0
        }
    '
}

kvm_share_guest_mount_cmd() {
    local tag="$1" driver="$2" mount_pt="$3"
    if [ "$driver" = "virtiofs" ]; then
        printf 'sudo mount -t virtiofs %s %s\n' "$tag" "$mount_pt"
    else
        printf 'sudo mount -t 9p -o trans=virtio,version=9p2000.L,rw %s %s\n' "$tag" "$mount_pt"
    fi
}

KVM_SHARE_WHERE_URI="https://systweak.local/ns/kvm-share"

kvm_share_normalize_letter() {
    local raw="${1:-}"
    raw="${raw^^}"
    raw="${raw%:}"
    [[ "$raw" =~ ^[D-Z]$ ]] || return 1
    printf '%s:\n' "$raw"
}

kvm_share_where_ok() {
    [ "$1" = "media" ] || [ "$1" = "mnt" ] || kvm_share_normalize_letter "$1" >/dev/null
}

kvm_share_guest_kind() {
    local domain="$1" blob os name guest
    blob=$(kvm_hw_inspect "$domain" 2>/dev/null || true)
    os=$(kvm_hw_field "$blob" os)
    case "$os" in
        win10|win11) printf '%s\n' "windows"; return 0 ;;
        linux) printf '%s\n' "linux"; return 0 ;;
    esac
    if kvm_domain_is_running "$domain"; then
        guest=$(kvm_share_guest_os "$domain")
        case "$guest" in
            *win*|*mswindows*) printf '%s\n' "windows"; return 0 ;;
            unknown|"") ;;
            *) printf '%s\n' "linux"; return 0 ;;
        esac
    fi
    name=$(printf '%s' "$domain" | tr '[:upper:]' '[:lower:]')
    case "$name" in
        *win10*|*win11*|*windows*|*win-*) printf '%s\n' "windows"; return 0 ;;
    esac
    local disk_bus nic
    disk_bus=$(kvm_hw_field "$blob" disk_bus)
    nic=$(kvm_hw_field "$blob" nic)
    if [ "$disk_bus" = "virtio" ] && [ "$nic" = "virtio" ]; then
        printf '%s\n' "linux"
        return 0
    fi
    if [ "$nic" = "e1000e" ]; then
        printf '%s\n' "windows"
        return 0
    fi
    printf '%s\n' "unknown"
}

kvm_share_where_default() {
    local domain="$1"
    if [ "$(kvm_share_guest_kind "$domain")" = "windows" ]; then
        printf '%s\n' "Z:"
    else
        printf '%s\n' "media"
    fi
}

kvm_share_where_get() {
    local domain="$1" xml where="" letter
    xml=$(kvm_virsh metadata "$domain" "$KVM_SHARE_WHERE_URI" --config 2>/dev/null || true)
    where=$(printf '%s\n' "$xml" | sed -n "s/.*where=['\"]\\([^'\"]*\\)['\"].*/\\1/p" | head -n 1)
    if letter=$(kvm_share_normalize_letter "$where"); then
        printf '%s\n' "$letter"
        return 0
    fi
    if [ "$where" = "media" ] || [ "$where" = "mnt" ]; then
        if [ "$(kvm_share_guest_kind "$domain")" = "windows" ]; then
            printf '%s\n' "Z:"
        else
            printf '%s\n' "$where"
        fi
        return 0
    fi
    kvm_share_where_default "$domain"
}

kvm_share_where_set() {
    local domain="$1" where="$2" letter
    if letter=$(kvm_share_normalize_letter "$where"); then
        where="$letter"
    fi
    kvm_share_where_ok "$where" || kvm_die "挂载位置只能是 media、mnt，或 Windows 盘符如 Z:"
    if ! kvm_virsh metadata "$domain" "$KVM_SHARE_WHERE_URI" --config --key share \
        --set "<share where='${where}'/>" >/dev/null; then
        kvm_warn "没能记下挂载位置。这次仍按刚才的选择处理。"
    fi
}

kvm_share_ask_windows_letter() {
    local domain="$1" current choice letter
    current=$(kvm_share_where_get "$domain")
    letter=$(kvm_share_normalize_letter "$current" || true)
    [ -n "$letter" ] || letter="Z:"
    echo "Windows 里把共享挂成哪个盘符？" >&2
    echo "  文件资源管理器里会看到这个盘。默认 Z:。" >&2
    echo -n "盘符 [$letter]: " >&2
    kvm_read_line choice
    if [ -z "$choice" ]; then
        printf '%s\n' "$letter"
        return 0
    fi
    kvm_share_normalize_letter "$choice" || kvm_die "盘符请填 D: 到 Z:，例如 Z:"
}

kvm_share_ask_where() {
    local domain="$1" tag="${2:-Share}" current choice kind
    kind=$(kvm_share_guest_kind "$domain")
    if [ "$kind" = "windows" ]; then
        kvm_share_ask_windows_letter "$domain"
        return 0
    fi
    current=$(kvm_share_where_get "$domain")
    echo "虚拟机里挂到哪里？" >&2
    if [ "$kind" = "unknown" ]; then
        echo "  这台机还没标记系统。Linux 用目录，Windows 用盘符。" >&2
    fi
    echo "  1) /media/用户名/${tag}    Linux 默认。图形界面的文件管理器侧栏能看到" >&2
    echo "  2) /mnt/${tag}" >&2
    echo "  3) Windows 盘符，例如 Z:" >&2
    if [ "$current" = "mnt" ]; then
        echo -n "请选择 [2]: " >&2
    elif kvm_share_normalize_letter "$current" >/dev/null; then
        echo -n "请选择 [3]: " >&2
    else
        echo -n "请选择 [1]: " >&2
    fi
    kvm_read_line choice
    case "$choice" in
        "" )
            if [ "$kind" = "unknown" ] && kvm_share_normalize_letter "$current" >/dev/null; then
                kvm_share_normalize_letter "$current"
            elif [ "$current" = "mnt" ]; then
                printf '%s\n' "mnt"
            else
                printf '%s\n' "media"
            fi
            ;;
        1|media|/media)
            printf '%s\n' "media"
            ;;
        2|mnt|/mnt)
            printf '%s\n' "mnt"
            ;;
        3|windows|win)
            kvm_share_ask_windows_letter "$domain"
            ;;
        *)
            if kvm_share_normalize_letter "$choice" >/dev/null; then
                kvm_share_normalize_letter "$choice"
            else
                kvm_die "请选择 1、2、3，或直接填盘符如 Z:"
            fi
            ;;
    esac
}

kvm_share_guest_login_user() {
    local domain="$1" user=""
    user=$(kvm_share_guest_exec "$domain" /usr/bin/awk -F: '$3 >= 1000 && $3 < 65534 { print $1; exit }' /etc/passwd 2>/dev/null || true)
    user=$(printf '%s' "$user" | tr -d '\r' | head -n 1)
    if [[ "$user" =~ ^[A-Za-z0-9._-]+$ ]]; then
        printf '%s\n' "$user"
    else
        printf '%s\n' ""
    fi
}

kvm_share_mount_point() {
    local tag="$1" where="$2" user="${3:-}" letter
    if letter=$(kvm_share_normalize_letter "$where"); then
        printf '%s\n' "$letter"
    elif [ "$where" = "mnt" ]; then
        printf '/mnt/%s\n' "$tag"
    elif [ -n "$user" ]; then
        printf '/media/%s/%s\n' "$user" "$tag"
    else
        printf '/media/$USER/%s\n' "$tag"
    fi
}

kvm_share_windows_letter_for() {
    local first="$1" index="$2" letter code
    first=$(kvm_share_normalize_letter "$first") || first="Z:"
    code=$(printf '%d' "'${first:0:1}")
    code=$((code - index))
    if [ "$code" -lt 68 ]; then
        kvm_die "盘符不够用了。请把第一块共享改挂更靠后的盘符。"
    fi
    letter=$(printf "\\$(printf '%03o' "$code")")
    printf '%s:\n' "$letter"
}

cmd_guest_guide() {
    local domain="$1"
    local -a tags=() paths=() modes=() drivers=()
    local line tag path mode driver mount_pt where guest_user kind letter index

    kvm_heading "Guest 共享指南: $domain"
    echo
    echo "  宿主机这边改完还不够。虚拟机里面还要挂载，才能看到文件。"
    echo "  默认共享目录: $(kvm_default_share_dir)"
    echo

    while IFS= read -r line; do
        [ -n "$line" ] || continue
        IFS='|' read -r tag path mode driver <<< "$line"
        tags+=("$tag")
        paths+=("$path")
        modes+=("$mode")
        drivers+=("$driver")
    done < <(kvm_share_parse_filesystems "$domain")

    where=$(kvm_share_where_get "$domain")
    kind=$(kvm_share_guest_kind "$domain")
    guest_user=""
    if [ "$kind" != "windows" ] && kvm_domain_is_running "$domain"; then
        guest_user=$(kvm_share_guest_login_user "$domain")
    fi

    if [ "${#tags[@]}" -gt 0 ]; then
        kvm_heading "1) 在虚拟机里挂载共享目录"
        echo "  Guest 里用的名字必须与「Guest标签」完全一致。"
        if [ "$kind" = "windows" ]; then
            echo "  Windows 会把共享挂成盘符，默认 Z:。文件资源管理器里能看到。"
            echo "  需要先装 WinFsp 和 VirtIO。脚本可以代理下载，并在装好 guest agent 后尝试自动设置。"
        else
            echo "  Linux 默认挂到 /media/用户名/<标签>，文件管理器侧栏能看到。也可改挂 /mnt/<标签>。"
        fi
        echo "  虚拟机开着并且装了 qemu-guest-agent 时，可让脚本尝试自动挂载："
        echo "    sudo kvm-manager  → 选该机 → u) 自动配置共享"
        echo
        local i
        for i in "${!tags[@]}"; do
            tag="${tags[$i]}"
            path="${paths[$i]}"
            mode="${modes[$i]}"
            driver="${drivers[$i]:-9p}"
            if [ "$kind" = "windows" ]; then
                letter=$(kvm_share_windows_letter_for "$where" "$i")
                mount_pt="$letter"
            else
                mount_pt=$(kvm_share_mount_point "$tag" "$where" "$guest_user")
            fi
            printf "  ── "; kvm_label "标签"; printf " "; kvm_name "$tag"; printf "（"; kvm_paint "$_C_BLUE" "$driver"; printf "）──\n"
            kvm_kv "宿主机路径:" "$path" path
            kvm_kv "访问模式:" "${mode:-passthrough}" value
            echo
            if [ "$kind" != "windows" ]; then
                echo "  Linux 虚拟机里执行:"
                if [ "$driver" = "virtiofs" ]; then
                    echo "  sudo mkdir -p ${mount_pt}"
                    echo "  sudo mount -t virtiofs ${tag} ${mount_pt}"
                    echo "  ls -la ${mount_pt}"
                    echo
                    echo "  # 开机自动挂载（写入 /etc/fstab）"
                    echo "  ${tag}  ${mount_pt}  virtiofs  defaults  0  0"
                else
                    echo "  sudo modprobe 9pnet_virtio"
                    echo "  sudo mkdir -p ${mount_pt}"
                    echo "  sudo mount -t 9p -o trans=virtio,version=9p2000.L,rw ${tag} ${mount_pt}"
                    echo "  ls -la ${mount_pt}"
                    echo
                    echo "  # 开机自动挂载（写入 /etc/fstab）"
                    echo "  ${tag}  ${mount_pt}  9p  trans=virtio,version=9p2000.L,rw,_netdev  0  0"
                fi
                echo
            fi
            if [ "$kind" = "windows" ]; then
                echo "  Windows 虚拟机:"
                if [ "$driver" = "virtiofs" ]; then
                    echo "  1. 先运行: sudo ./4-kvm_share.sh drivers ${domain}"
                    echo "     然后打开 virtio-win 光盘，运行 virtio-win-guest-tools.exe，再重启"
                    echo "  2. 打开驱动光盘，先装 WinFsp"
                    echo "  3. 管理员命令提示符执行:"
                    echo "     sc start VirtioFsSvc"
                    echo "     net use ${mount_pt} \\\\?\\VirtioFs\\${tag} /persistent:yes"
                    echo "  4. 打开文件资源管理器，应能看到 ${mount_pt}"
                else
                    echo "  当前共享还是 9p。Windows 请改用 virtiofs。"
                    echo "  关机后重新添加共享，脚本会改成 virtiofs 并打开共享内存。"
                fi
                echo
            fi
        done
    else
        kvm_warn "该 VM 尚未配置共享目录"
        echo "  先添加共享。默认会用 $(kvm_default_share_dir)"
        echo "  sudo kvm-manager 选中该机后选 10) 添加共享"
        echo
    fi

    kvm_heading "2) Spice 剪贴板（宿主机 ↔ Guest 复制粘贴）"
    echo "  宿主机: 必须用 virt-viewer 连接（sudo kvm-manager 选中该机后选 1) 打开虚拟机）"
    echo "          不要用纯 VNC 客户端。"
    echo
    if [ "$kind" = "windows" ]; then
        echo "  Guest 内（Windows）:"
        echo "  安装 virtio-win-guest-tools 后，Spice 剪贴板一般就能用。"
        echo "  如果还不能复制粘贴，再安装 spice-guest-tools。"
    else
        echo "  Guest 内（Debian / Ubuntu）:"
        echo "  sudo apt update"
        echo "  sudo apt install spice-vdagent"
        echo "  sudo systemctl enable --now spice-vdagent"
        echo "  # 安装后重启 VM 或重新登录桌面"
    fi
    echo
    local xml has_spice_channel=0 has_spice_gfx=0
    xml=$(kvm_virsh dumpxml "$domain")
    echo "$xml" | grep -q "com.redhat.spice.0" && has_spice_channel=1
    echo "$xml" | grep -q "type='spice'" && has_spice_gfx=1
    if [ "$has_spice_channel" -eq 1 ] && [ "$has_spice_gfx" -eq 1 ]; then
        kvm_ok "XML 已含 Spice 剪贴板通道"
    else
        kvm_warn "XML 缺少 Spice 剪贴板配置（channel spicevmc 或 graphics spice）"
        echo "  宿主机执行: sudo ./4-kvm_share.sh spice ${domain}"
        echo "  或 sudo kvm-manager 选中该机后选 s) 打开剪贴板通道"
    fi
    echo
    if [ "$kind" = "windows" ]; then
        kvm_info "Windows 共享需要 WinFsp 和 VirtIO。可运行: sudo ./4-kvm_share.sh drivers ${domain}"
        kvm_info "剪贴板随 Spice 通道自动可用。宿主机请用 virt-viewer 打开。"
    else
        kvm_info "剪贴板：Guest 内安装 spice-vdagent 后可用"
        if [ "$kind" = "unknown" ]; then
            kvm_info "如果这是 Windows，请用盘符挂载，并运行: sudo ./4-kvm_share.sh drivers ${domain}"
        fi
    fi
}

kvm_share_has_any() {
    local -a lines=()
    mapfile -t lines < <(kvm_share_parse_filesystems "$1")
    [ "${#lines[@]}" -gt 0 ]
}

kvm_share_clipboard_graphics_ok() {
    local xml
    xml=$(kvm_virsh dumpxml "$1")
    [[ "$xml" == *"type='spice'"* ]]
}

kvm_share_clipboard_channel_ok() {
    local xml
    xml=$(kvm_virsh dumpxml "$1")
    [[ "$xml" == *"com.redhat.spice.0"* ]]
}

kvm_share_clipboard_ready() {
    kvm_share_clipboard_graphics_ok "$1" && kvm_share_clipboard_channel_ok "$1"
}

cmd_status() {
    local domain="$1"
    local line tag path mode driver
    local share_count=0

    kvm_heading "当前配置: $domain"
    echo
    printf "  "; kvm_label "共享文件夹:"; printf "\n"
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        share_count=$((share_count + 1))
        IFS='|' read -r tag path mode driver <<< "$line"
        printf "    "; kvm_onoff_paint "已配置"
        printf "  "; kvm_label "标签"
        printf " "; kvm_name "$(printf '%-12s' "$tag")"
        printf "  "; kvm_path "$path"
        printf "  ("; kvm_paint "$_C_BLUE" "${driver:-9p}"; printf ")\n"
    done < <(kvm_share_parse_filesystems "$domain")
    if [ "$share_count" -eq 0 ]; then
        printf "    "; kvm_onoff_paint "未配置"; printf "\n"
    fi
    echo
    printf "  "; kvm_label "剪贴板:"; printf "\n"
    if kvm_share_clipboard_ready "$domain"; then
        printf "    "; kvm_onoff_paint "已配置"
        printf "  Spice 画面和剪贴板通道都在\n"
        if [ "$(kvm_share_guest_kind "$domain")" = "windows" ]; then
            kvm_hint "    宿主机请用 virt-viewer 打开；Windows 里装好 virtio-win-guest-tools 后一般就能复制粘贴"; printf "\n"
        else
            kvm_hint "    宿主机请用 virt-viewer 打开；虚拟机里还需 spice-vdagent"; printf "\n"
        fi
    else
        printf "    "; kvm_onoff_paint "未配置"; printf "\n"
        printf "    "; kvm_label "Spice 画面:"; printf " "
        if kvm_share_clipboard_graphics_ok "$domain"; then
            kvm_onoff_paint "有"
        else
            kvm_onoff_paint "无"
        fi
        printf "\n    "; kvm_label "剪贴板通道:"; printf " "
        if kvm_share_clipboard_channel_ok "$domain"; then
            kvm_onoff_paint "有"
        else
            kvm_onoff_paint "无"
        fi
        printf "\n"
    fi
}

cmd_spice_enable() {
    local domain="$1"

    cmd_status "$domain"
    echo
    if kvm_share_clipboard_ready "$domain"; then
        kvm_ok "剪贴板通道已经配置好，不用再设"
        return 0
    fi

    if [ -t 0 ]; then
        kvm_confirm "剪贴板还没配好，现在打开通道?" || { kvm_warn "已取消"; return 0; }
    fi

    kvm_require_shutoff "$domain"

    local xml tmp changed=0
    xml=$(kvm_virsh dumpxml "$domain")

    if ! echo "$xml" | grep -q "type='spice'"; then
        kvm_warn "当前 graphics 不是 Spice，剪贴板无法通过本功能启用"
        kvm_info "请 virsh edit ${domain} 将 graphics 改为 type='spice'，或用 virt-manager 打开"
        return 1
    fi

    if ! echo "$xml" | grep -q "com.redhat.spice.0"; then
        tmp=$(mktemp)
        cat > "$tmp" <<'EOF'
<channel type='spicevmc'>
  <target type='virtio' name='com.redhat.spice.0'/>
</channel>
EOF
        kvm_info "添加 Spice 剪贴板通道…"
        kvm_virsh attach-device "$domain" "$tmp" --config
        rm -f "$tmp"
        changed=1
    else
        kvm_info "Spice 剪贴板通道已存在"
    fi

    xml=$(kvm_virsh dumpxml "$domain")
    if ! echo "$xml" | grep -q "input type='tablet'"; then
        tmp=$(mktemp)
        cat > "$tmp" <<'EOF'
<input type='tablet' bus='usb'/>
EOF
        kvm_info "添加 USB tablet（改善鼠标与 Spice 协同）…"
        kvm_virsh attach-device "$domain" "$tmp" --config
        rm -f "$tmp"
        changed=1
    fi

    if [ "$changed" -eq 1 ]; then
        kvm_ok "已更新 libvirt 配置，下次启动生效"
    else
        kvm_ok "无需修改"
    fi
    echo
    cmd_status "$domain"
}

cmd_list() {
    local domain="$1"
    kvm_heading "共享文件夹: $domain"
    echo
    local xml
    xml=$(kvm_virsh dumpxml "$domain")
    if ! echo "$xml" | grep -q "<filesystem"; then
        kvm_hint "  （无共享目录）"; printf "\n"
        return
    fi
    printf "  "
    kvm_label "$(printf '%-20s' "Guest标签")"
    printf "  "
    kvm_label "$(printf '%-40s' "宿主机路径")"
    printf "  "
    kvm_label "访问模式"
    printf "\n"
    printf "  %s\n" "$(printf '%.0s-' {1..72})"
    local tag path mode driver
    while IFS='|' read -r tag path mode driver; do
        [ -n "$tag" ] || continue
        printf "  "
        kvm_name "$(printf '%-20s' "$tag")"
        printf "  "
        kvm_path "$(printf '%-40s' "$path")"
        printf "  "
        kvm_paint "$_C_BLUE" "${mode:-passthrough}"
        printf "\n"
    done < <(kvm_share_parse_filesystems "$domain")
    echo
    local tag driver where guest_user mount_pt kind index=0
    where=$(kvm_share_where_get "$domain")
    kind=$(kvm_share_guest_kind "$domain")
    guest_user=""
    if [ "$kind" != "windows" ] && kvm_domain_is_running "$domain"; then
        guest_user=$(kvm_share_guest_login_user "$domain")
    fi
    while IFS='|' read -r tag _ _ driver; do
        [ -n "$tag" ] || continue
        if [ "$kind" = "windows" ]; then
            mount_pt=$(kvm_share_windows_letter_for "$where" "$index")
            printf "  "; kvm_label "Windows 盘符:"; printf " "
            kvm_path "net use ${mount_pt} \\\\?\\VirtioFs\\${tag} /persistent:yes"
            printf "\n"
        else
            mount_pt=$(kvm_share_mount_point "$tag" "$where" "$guest_user")
            printf "  "; kvm_label "Linux 挂载:"; printf " "
            kvm_path "$(kvm_share_guest_mount_cmd "$tag" "${driver:-9p}" "$mount_pt")"
            printf "\n"
        fi
        index=$((index + 1))
    done < <(kvm_share_parse_filesystems "$domain")
}

kvm_share_domain_uses_virtiofs() {
    kvm_virsh dumpxml "$1" | grep -q "type='virtiofs'"
}

kvm_share_iso_attached() {
    local domain="$1" path="$2"
    kvm_virsh dumpxml "$domain" | grep -Fq "$path"
}

kvm_share_has_guest_agent_channel() {
    kvm_virsh dumpxml "$1" | grep -q "org.qemu.guest_agent.0"
}

kvm_share_attach_iso() {
    local domain="$1" path="$2"
    [ -f "$path" ] || kvm_die "找不到光盘文件: $path"
    if kvm_share_iso_attached "$domain" "$path"; then
        kvm_info "已经挂着: $path"
        return 0
    fi
    if kvm_domain_is_running "$domain"; then
        local target
        target=$(python3 - "$domain" "${KVM_VIRSH_URI:-qemu:///system}" <<'PY'
import subprocess, sys, xml.etree.ElementTree as ET
domain, uri = sys.argv[1], sys.argv[2]
xml = subprocess.check_output(["virsh", "-c", uri, "dumpxml", domain], text=True)
root = ET.fromstring(xml)
used = set()
for disk in root.findall("./devices/disk"):
    target = disk.find("target")
    if target is not None and target.get("dev"):
        used.add(target.get("dev"))
for letter in "abcdefghijklmnopqrstuvwxyz":
    name = f"sd{letter}"
    if name not in used:
        print(name)
        break
else:
    raise SystemExit("没有空闲的光盘位置")
PY
)
        kvm_virsh attach-disk "$domain" "$path" "$target" --type cdrom --mode readonly --live --config
    else
        kvm_hw_apply_dump "$domain" attach-cdrom --path "$path"
    fi
    kvm_ok "已挂上光盘: $path"
}

kvm_share_prepare_windows() {
    local domain="$1" iso driver_iso
    kvm_heading "准备 Windows 共享驱动"
    echo
    echo "  Windows 要先装 WinFsp 和 VirtIO，才能把共享挂成盘符。"
    echo "  脚本可以下载这两份文件，并挂到虚拟机光驱里。"
    echo
    local need_download=0
    kvm_find_virtio_win >/dev/null || need_download=1
    kvm_file_ready "$(kvm_driver_dir)/$KVM_WINFSP_NAME" 1000000 || need_download=1
    kvm_file_ready "$(kvm_driver_dir)/virtio-win-gt-x64.msi" 1000000 || need_download=1
    if [ "$need_download" -eq 1 ]; then
        echo "  本机还没有这些安装包。virtio-win.iso 大约几百 MB，下载可能要一会儿。"
        if [ -t 0 ]; then
            kvm_ask_download_proxy
        elif [ -z "${KVM_DOWNLOAD_PROXY:-}" ]; then
            KVM_DOWNLOAD_PROXY=$(kvm_resolve_download_proxy || true)
        fi
    fi
    iso=$(kvm_ensure_virtio_win_iso)
    driver_iso=$(kvm_make_windows_driver_iso || true)
    if ! kvm_domain_is_running "$domain"; then
        kvm_hw_apply_dump "$domain" ensure-virtiofs
        if ! kvm_share_has_guest_agent_channel "$domain"; then
            kvm_hw_apply_dump "$domain" ensure-guest-agent
            kvm_info "已补上 Windows 自动设置需要的来宾通道。下次启动后生效。"
        fi
    elif ! kvm_share_has_guest_agent_channel "$domain"; then
        kvm_warn "这台 Windows 还没有来宾通道。请先关机，再运行 drivers 或 setup，脚本才能自动设置。"
    fi
    kvm_share_attach_iso "$domain" "$iso"
    if [ -n "${driver_iso:-}" ] && [ -f "$driver_iso" ]; then
        kvm_share_attach_iso "$domain" "$driver_iso"
        kvm_info "驱动光盘里有 WinFsp 和 virtio-win-guest-tools 安装包"
    else
        kvm_warn "没能做成驱动光盘。WinFsp 安装包在: $(kvm_driver_dir)"
    fi
}

cmd_drivers() {
    local domain="$1"
    if [ "$(kvm_share_guest_kind "$domain")" = "linux" ]; then
        kvm_warn "这台看起来是 Linux 虚拟机。Windows 驱动下载是给 Windows 共享用的。"
    fi
    kvm_share_prepare_windows "$domain"
}

cmd_add() {
    local domain="$1"
    local host_path="${2:-}"
    local guest_tag="${3:-Share}"
    local where="${4:-}"
    local default_dir kind letter

    default_dir=$(kvm_default_share_dir)
    [ -n "$host_path" ] || host_path="$default_dir"
    host_path=$(kvm_expand_host_path "$host_path")
    [ -n "$guest_tag" ] || guest_tag="Share"
    kind=$(kvm_share_guest_kind "$domain")
    if [ -z "$where" ]; then
        if [ -t 0 ]; then
            where=$(kvm_share_ask_where "$domain" "$guest_tag")
        else
            where=$(kvm_share_where_get "$domain")
        fi
    fi
    if letter=$(kvm_share_normalize_letter "$where"); then
        where="$letter"
        kind="windows"
    fi
    kvm_share_where_ok "$where" || kvm_die "挂载位置只能是 media、mnt，或 Windows 盘符如 Z:"
    if [ "$kind" = "windows" ] && ! kvm_share_normalize_letter "$where" >/dev/null; then
        where="Z:"
    fi

    kvm_require_shutoff "$domain"
    if [ "$host_path" = "$default_dir" ]; then
        kvm_ensure_share_dir "$host_path"
    fi
    [ -d "$host_path" ] || kvm_die "宿主机路径不存在或不是目录: $host_path"
    [[ "$guest_tag" =~ ^[A-Za-z0-9._-]+$ ]] || kvm_die "Guest 标签仅允许字母数字及 ._-"

    local xml
    xml=$(kvm_virsh dumpxml "$domain")
    if echo "$xml" | grep -q "<target dir='$guest_tag'"; then
        kvm_die "Guest 标签已存在: $guest_tag"
    fi

    if [ "$kind" = "windows" ] || kvm_share_normalize_letter "$where" >/dev/null; then
        [ -e /usr/libexec/virtiofsd ] || kvm_die "Windows 共享需要 virtiofsd。请安装: sudo apt install virtiofsd"
        kvm_info "Windows 共享改用 virtiofs，并打开共享内存"
        kvm_hw_apply_dump "$domain" ensure-virtiofs
        kvm_hw_apply_dump "$domain" ensure-guest-agent
    fi

    local tmp driver_xml=""
    tmp=$(mktemp)
    if [ "$kind" = "windows" ] || kvm_share_domain_uses_virtiofs "$domain"; then
        driver_xml="  <driver type='virtiofs'/>"
        if [ -x /usr/libexec/virtiofsd ]; then
            driver_xml+=$'\n  <binary path='\''/usr/libexec/virtiofsd'\'' xattr='\''on'\''/>'
        fi
    fi
    cat > "$tmp" <<EOF
<filesystem type='mount' accessmode='passthrough'>
${driver_xml}
  <source dir='$host_path'/>
  <target dir='$guest_tag'/>
</filesystem>
EOF

    kvm_info "添加共享: $host_path -> $guest_tag"
    kvm_virsh attach-device "$domain" "$tmp" --config
    rm -f "$tmp"
    kvm_share_where_set "$domain" "$where"
    kvm_ok "已添加，下次启动生效"
    if [ "$kind" = "windows" ] || kvm_share_normalize_letter "$where" >/dev/null; then
        kvm_info "Windows 里将挂成 $(kvm_share_normalize_letter "$where")"
        echo
        if [ -t 0 ] && [ -z "${KVM_DOWNLOAD_PROXY:-}" ]; then
            if kvm_confirm "现在下载并挂上 Windows 所需的 VirtIO / WinFsp?"; then
                kvm_share_prepare_windows "$domain" || true
            else
                kvm_info "稍后可执行: sudo ./4-kvm_share.sh drivers $domain"
            fi
        else
            kvm_share_prepare_windows "$domain" || true
        fi
    else
        kvm_info "虚拟机里将挂到 $(kvm_share_mount_point "$guest_tag" "$where")"
    fi
    echo
    cmd_list "$domain"
    echo
    cmd_guest_guide "$domain"
    echo
    kvm_info "虚拟机启动后，可再执行自动配置: sudo ./4-kvm_share.sh setup $domain"
}

# 通过 qemu-guest-agent 在 Guest 里执行命令。成功打印输出。
kvm_share_guest_exec() {
    local domain="$1"
    shift
    python3 - "$domain" "${KVM_VIRSH_URI:-qemu:///system}" "${KVM_GUEST_EXEC_TIMEOUT:-40}" "$@" <<'PY'
import json, subprocess, sys, time

domain, uri = sys.argv[1], sys.argv[2]
wait_s = int(sys.argv[3])
argv = sys.argv[4:]

def agent(payload, timeout=15):
    cmd = ["virsh", "-c", uri, "qemu-agent-command", domain, json.dumps(payload), "--timeout", str(timeout)]
    out = subprocess.check_output(cmd, stderr=subprocess.STDOUT, text=True)
    return json.loads(out)

try:
    agent({"execute": "guest-ping"}, timeout=5)
except Exception as exc:
    sys.stderr.write(str(exc) + "\n")
    sys.exit(2)

payload = {
    "execute": "guest-exec",
    "arguments": {
        "path": argv[0],
        "arg": argv[1:],
        "capture-output": True,
    },
}
started = agent(payload, timeout=10)
pid = started.get("return", {}).get("pid")
if pid is None:
    sys.stderr.write("guest-exec 没有返回 pid\n")
    sys.exit(1)

deadline = time.time() + wait_s
while time.time() < deadline:
    status = agent({"execute": "guest-exec-status", "arguments": {"pid": pid}}, timeout=10)
    info = status.get("return", {})
    if info.get("exited"):
        out_b64 = info.get("out-data") or ""
        err_b64 = info.get("err-data") or ""
        import base64
        if out_b64:
            sys.stdout.write(base64.b64decode(out_b64).decode("utf-8", "replace"))
        if err_b64:
            sys.stderr.write(base64.b64decode(err_b64).decode("utf-8", "replace"))
        sys.exit(int(info.get("exitcode") or 0))
    time.sleep(0.4)

sys.stderr.write("Guest 命令超时\n")
sys.exit(1)
PY
}

kvm_share_guest_put() {
    local domain="$1" host_path="$2" guest_path="$3"
    python3 - "$domain" "${KVM_VIRSH_URI:-qemu:///system}" "$host_path" "$guest_path" <<'PY'
import base64, json, subprocess, sys

domain, uri, host_path, guest_path = sys.argv[1:5]

def agent(payload, timeout=20):
    cmd = ["virsh", "-c", uri, "qemu-agent-command", domain, json.dumps(payload), "--timeout", str(timeout)]
    out = subprocess.check_output(cmd, stderr=subprocess.STDOUT, text=True)
    return json.loads(out)

handle = agent({
    "execute": "guest-file-open",
    "arguments": {"path": guest_path, "mode": "wb"},
}).get("return")
if handle is None:
    sys.stderr.write("guest-file-open 失败\n")
    sys.exit(1)
try:
    with open(host_path, "rb") as fh:
        while True:
            chunk = fh.read(48 * 1024)
            if not chunk:
                break
            agent({
                "execute": "guest-file-write",
                "arguments": {
                    "handle": handle,
                    "buf-b64": base64.b64encode(chunk).decode("ascii"),
                },
            }, timeout=30)
finally:
    agent({"execute": "guest-file-close", "arguments": {"handle": handle}})
PY
}

kvm_share_guest_os() {
    local domain="$1"
    python3 - "$domain" "${KVM_VIRSH_URI:-qemu:///system}" <<'PY'
import json, subprocess, sys
domain, uri = sys.argv[1], sys.argv[2]
try:
    out = subprocess.check_output(
        ["virsh", "-c", uri, "qemu-agent-command", domain,
         json.dumps({"execute": "guest-get-osinfo"}), "--timeout", "5"],
        stderr=subprocess.DEVNULL, text=True)
    info = json.loads(out).get("return", {})
    ident = (info.get("id") or info.get("name") or "").lower()
    print(ident or "unknown")
except Exception:
    print("unknown")
PY
}

kvm_share_windows_exec() {
    local domain="$1" cmdline="$2"
    KVM_GUEST_EXEC_TIMEOUT="${KVM_GUEST_EXEC_TIMEOUT:-180}" \
        kvm_share_guest_exec "$domain" 'C:\Windows\System32\cmd.exe' /c "$cmdline"
}

kvm_share_setup_windows() {
    local domain="$1" where="$2"
    local line tag path mode driver letter index=0 failed=0
    local winfsp gt need_reboot=0

    if [ "$(kvm_share_guest_kind "$domain")" = "windows" ] || kvm_share_normalize_letter "$where" >/dev/null; then
        :
    fi
    if ! kvm_share_normalize_letter "$where" >/dev/null; then
        where="Z:"
    fi
    kvm_share_where_set "$domain" "$where"

    if ! kvm_domain_is_running "$domain"; then
        kvm_hw_apply_dump "$domain" ensure-virtiofs
        kvm_hw_apply_dump "$domain" ensure-guest-agent
    elif ! kvm_share_has_guest_agent_channel "$domain"; then
        kvm_warn "这台 Windows 还没有来宾通道，脚本没法自动装驱动、挂盘符。"
        echo "  请先关机，再运行 setup。脚本会补上来宾通道，下次启动后才能自动设置。"
        cmd_guest_guide "$domain"
        return 1
    elif ! kvm_share_domain_uses_virtiofs "$domain"; then
        kvm_warn "这台 Windows 还在用 9p 共享。请先关机，再运行 setup，脚本会改成 virtiofs。"
        cmd_guest_guide "$domain"
        return 1
    fi

    kvm_share_prepare_windows "$domain" || true

    if ! kvm_domain_is_running "$domain"; then
        kvm_warn "虚拟机还没开。Windows 自动设置需要先启动。"
        if [ "${KVM_SHARE_ALLOW_START:-0}" = "1" ] || { [ -t 0 ] && kvm_confirm "现在启动 $domain ?"; }; then
            kvm_ensure_domain_networks "$domain"
            kvm_virsh start "$domain"
        else
            echo
            cmd_guest_guide "$domain"
            return 1
        fi
    fi

    kvm_info "等待 Windows 里的 qemu-guest-agent…"
    echo "  请先登录 Windows。如果还没装来宾工具，打开 virtio-win 光盘运行 virtio-win-guest-tools.exe，然后重启。"
    local tries=0
    while [ "$tries" -lt 45 ]; do
        if kvm_virsh qemu-agent-command "$domain" '{"execute":"guest-ping"}' --timeout 3 >/dev/null 2>&1; then
            break
        fi
        tries=$((tries + 1))
        sleep 2
    done
    if [ "$tries" -ge 45 ]; then
        kvm_warn "还连不上 Windows 的 Guest agent。"
        echo "  请在虚拟机里打开 virtio-win 光盘，运行 virtio-win-guest-tools.exe，重启后再执行 setup。"
        echo "  也可以先打开驱动光盘，安装 WinFsp 和 virtio-win-guest-tools。"
        echo
        cmd_guest_guide "$domain"
        return 1
    fi

    winfsp=$(kvm_ensure_winfsp_msi)
    gt=$(kvm_ensure_virtio_gt_msi)
    kvm_info "把安装包复制进 Windows…"
    kvm_share_guest_put "$domain" "$winfsp" 'C:\Windows\Temp\winfsp.msi'
    kvm_share_guest_put "$domain" "$gt" 'C:\Windows\Temp\virtio-win-gt-x64.msi'

    kvm_info "安装 WinFsp…"
    local rc=0
    kvm_share_windows_exec "$domain" 'msiexec /i C:\Windows\Temp\winfsp.msi /qn /norestart' || rc=$?
    if [ "$rc" -eq 0 ] || [ "$rc" -eq 1638 ]; then
        kvm_ok "WinFsp 已安装或本来就有"
    elif [ "$rc" -eq 3010 ]; then
        need_reboot=1
        kvm_warn "WinFsp 装好了，需要重启 Windows"
    else
        kvm_warn "WinFsp 自动安装没有成功。请打开驱动光盘手动安装。"
        failed=1
    fi

    kvm_info "安装 VirtIO 来宾工具…"
    rc=0
    kvm_share_windows_exec "$domain" 'msiexec /i C:\Windows\Temp\virtio-win-gt-x64.msi /qn /norestart' || rc=$?
    if [ "$rc" -eq 0 ] || [ "$rc" -eq 1638 ]; then
        kvm_ok "VirtIO 来宾工具已安装或本来就有"
    elif [ "$rc" -eq 3010 ]; then
        need_reboot=1
        kvm_warn "VirtIO 装好了，需要重启 Windows"
    else
        kvm_warn "VirtIO 自动安装没有成功。请运行光盘里的 virtio-win-guest-tools.exe。"
        failed=1
    fi

    letter=$(kvm_share_normalize_letter "$where")
    kvm_share_windows_exec "$domain" "reg add HKLM\\Software\\VirtIO-FS /v MountPoint /t REG_SZ /d ${letter} /f" >/dev/null || true
    kvm_share_windows_exec "$domain" 'sc config VirtioFsSvc start= auto' >/dev/null || true
    kvm_share_windows_exec "$domain" 'sc start VirtioFsSvc' >/dev/null || true

    for line in "${_share_lines[@]}"; do
        [ -n "$line" ] || continue
        IFS='|' read -r tag path mode driver <<< "$line"
        letter=$(kvm_share_windows_letter_for "$where" "$index")
        kvm_info "挂载 ${tag} -> ${letter}"
        if kvm_share_windows_exec "$domain" "net use ${letter} /delete /y & net use ${letter} \\\\?\\VirtioFs\\${tag} /persistent:yes"; then
            if kvm_share_windows_exec "$domain" "if exist ${letter}\\ (echo ok) else (exit /b 1)"; then
                kvm_ok "已挂上: ${letter}"
            else
                kvm_warn "命令执行了，但还看不到 ${letter}"
                failed=1
            fi
        else
            kvm_warn "自动挂盘失败: $tag"
            failed=1
        fi
        index=$((index + 1))
    done

    echo
    if [ "$need_reboot" -eq 1 ]; then
        kvm_warn "Windows 需要重启一次，驱动才会生效。重启后再运行 setup。"
        if [ -t 0 ] && kvm_confirm "现在让 Windows 重启?"; then
            kvm_share_windows_exec "$domain" 'shutdown /r /t 5' || true
        fi
        return 1
    fi
    if [ "$failed" -eq 0 ]; then
        kvm_ok "共享已在 Windows 里挂上。打开文件资源管理器就能看到对应盘符。"
        return 0
    fi
    cmd_guest_guide "$domain"
    return 1
}

cmd_setup_guest() {
    local domain="$1" allow_start="${2:-0}" where="${3:-}"
    local line tag path mode driver mount_pt os tries guest_user kind

    mapfile -t _share_lines < <(kvm_share_parse_filesystems "$domain")
    if [ "${#_share_lines[@]}" -eq 0 ]; then
        kvm_die "该 VM 尚未配置共享目录。请先添加共享，默认目录是 $(kvm_default_share_dir)"
    fi

    kvm_heading "自动配置共享: $domain"
    echo

    kind=$(kvm_share_guest_kind "$domain")
    if [ -n "$where" ] && kvm_share_normalize_letter "$where" >/dev/null; then
        kind="windows"
    fi
    if [ "$kind" = "windows" ]; then
        if [ -z "$where" ]; then
            where=$(kvm_share_where_get "$domain")
        fi
        KVM_SHARE_ALLOW_START="$allow_start" kvm_share_setup_windows "$domain" "$where"
        return
    fi

    if ! kvm_domain_is_running "$domain"; then
        kvm_warn "虚拟机还没开。自动配置需要先启动，并在系统里安装 qemu-guest-agent。"
        if [ "$allow_start" = "1" ] || { [ -t 0 ] && kvm_confirm "现在启动 $domain ?"; }; then
            kvm_ensure_domain_networks "$domain"
            kvm_virsh start "$domain"
        else
            echo
            cmd_guest_guide "$domain"
            return 1
        fi
    fi

    kvm_info "等待虚拟机里的 qemu-guest-agent…"
    tries=0
    while [ "$tries" -lt 30 ]; do
        if kvm_virsh qemu-agent-command "$domain" '{"execute":"guest-ping"}' --timeout 3 >/dev/null 2>&1; then
            break
        fi
        tries=$((tries + 1))
        sleep 2
    done
    if [ "$tries" -ge 30 ]; then
        kvm_warn "连不上 Guest agent。请在虚拟机里安装并启动 qemu-guest-agent 后重试。"
        echo "  Debian / Ubuntu: sudo apt install qemu-guest-agent && sudo systemctl enable --now qemu-guest-agent"
        echo
        cmd_guest_guide "$domain"
        return 1
    fi

    os=$(kvm_share_guest_os "$domain")
    kvm_info "Guest 系统: $os"

    if [[ "$os" == *win* ]] || [[ "$os" == *mswindows* ]]; then
        if [ -z "$where" ]; then
            where=$(kvm_share_where_get "$domain")
        fi
        KVM_SHARE_ALLOW_START="$allow_start" kvm_share_setup_windows "$domain" "$where"
        return
    fi

    if [ -z "$where" ]; then
        if [ -t 0 ]; then
            where=$(kvm_share_ask_where "$domain" "Share")
        else
            where=$(kvm_share_where_get "$domain")
        fi
    fi
    kvm_share_where_ok "$where" || kvm_die "挂载位置只能是 media 或 mnt"
    if kvm_share_normalize_letter "$where" >/dev/null; then
        kvm_die "这台是 Linux 虚拟机，挂载位置请用 media 或 mnt"
    fi
    kvm_share_where_set "$domain" "$where"

    guest_user=$(kvm_share_guest_login_user "$domain")
    if [ "$where" = "media" ] && [ -z "$guest_user" ]; then
        kvm_die "虚拟机里找不到普通用户，没法挂到 /media/用户名。可改选 /mnt/<标签>。"
    fi

    local failed=0
    for line in "${_share_lines[@]}"; do
        [ -n "$line" ] || continue
        IFS='|' read -r tag path mode driver <<< "$line"
        driver="${driver:-9p}"
        mount_pt=$(kvm_share_mount_point "$tag" "$where" "$guest_user")
        kvm_info "挂载 ${tag} -> ${mount_pt}"
        if [ "$driver" = "virtiofs" ]; then
            if kvm_share_guest_exec "$domain" /bin/sh -c "
                user='$guest_user'
                tag='$tag'
                mount_pt='$mount_pt'
                where='$where'
                if [ \"\$where\" = media ]; then
                    if [ ! -d \"/media/\$user\" ]; then
                        mkdir -p \"/media/\$user\"
                        chown \"\$user:\$user\" \"/media/\$user\"
                        chmod 750 \"/media/\$user\"
                    fi
                fi
                old=\$(awk -v tag=\"\$tag\" '\$1==tag && (\$3==\"9p\" || \$3==\"virtiofs\") { print \$2; exit }' /proc/mounts)
                if [ -n \"\$old\" ] && [ \"\$old\" != \"\$mount_pt\" ]; then
                    umount \"\$old\"
                fi
                mkdir -p \"\$mount_pt\"
                mountpoint -q \"\$mount_pt\" || mount -t virtiofs \"\$tag\" \"\$mount_pt\"
                tmp=\$(mktemp)
                awk -v tag=\"\$tag\" '\$1!=tag { print }' /etc/fstab > \"\$tmp\"
                printf '%s\n' \"\$tag  \$mount_pt  virtiofs  defaults  0  0\" >> \"\$tmp\"
                cat \"\$tmp\" > /etc/fstab
                rm -f \"\$tmp\"
            "; then
                kvm_ok "已挂载: $mount_pt"
            else
                kvm_warn "自动挂载失败: $tag"
                failed=1
            fi
        else
            if kvm_share_guest_exec "$domain" /bin/sh -c "
                user='$guest_user'
                tag='$tag'
                mount_pt='$mount_pt'
                where='$where'
                modprobe 9pnet_virtio 2>/dev/null || true
                if [ \"\$where\" = media ]; then
                    if [ ! -d \"/media/\$user\" ]; then
                        mkdir -p \"/media/\$user\"
                        chown \"\$user:\$user\" \"/media/\$user\"
                        chmod 750 \"/media/\$user\"
                    fi
                fi
                old=\$(awk -v tag=\"\$tag\" '\$1==tag && (\$3==\"9p\" || \$3==\"virtiofs\") { print \$2; exit }' /proc/mounts)
                if [ -n \"\$old\" ] && [ \"\$old\" != \"\$mount_pt\" ]; then
                    umount \"\$old\"
                fi
                mkdir -p \"\$mount_pt\"
                mountpoint -q \"\$mount_pt\" || mount -t 9p -o trans=virtio,version=9p2000.L,rw \"\$tag\" \"\$mount_pt\"
                tmp=\$(mktemp)
                awk -v tag=\"\$tag\" '\$1!=tag { print }' /etc/fstab > \"\$tmp\"
                printf '%s\n' \"\$tag  \$mount_pt  9p  trans=virtio,version=9p2000.L,rw,_netdev  0  0\" >> \"\$tmp\"
                cat \"\$tmp\" > /etc/fstab
                rm -f \"\$tmp\"
            "; then
                kvm_ok "已挂载: $mount_pt"
            else
                kvm_warn "自动挂载失败: $tag"
                failed=1
            fi
        fi
    done

    echo
    if [ "$failed" -eq 0 ]; then
        if [ "$where" = "media" ]; then
            kvm_ok "共享已在虚拟机里挂上。文件管理器侧栏应能看到 /media/${guest_user}/<标签>"
        else
            kvm_ok "共享已在虚拟机里挂上。文件会出现在 /mnt/<标签>"
        fi
    else
        cmd_guest_guide "$domain"
        return 1
    fi
}

cmd_remove() {
    local domain="$1"
    local guest_tag="$2"

    kvm_require_shutoff "$domain"

    local tmp found=0
    tmp=$(mktemp)
    if kvm_virsh dumpxml "$domain" | awk -v tag="$guest_tag" '
        /<filesystem / { buf=""; tgt=""; in_fs=1 }
        in_fs {
            buf=buf $0 ORS
            if (/<target dir='"'"'/) { split($0, a, "'\''"); tgt=a[2] }
        }
        in_fs && /<\/filesystem>/ {
            if (tgt == tag) { printf "%s", buf; found=1; exit }
            in_fs=0; buf=""
        }
        END { exit !found }
    ' > "$tmp"; then
        found=1
    fi

    if [ "$found" -ne 1 ] || [ ! -s "$tmp" ]; then
        rm -f "$tmp"
        kvm_die "未找到 Guest 标签: $guest_tag"
    fi

    kvm_warn "将移除共享标签: $guest_tag"
    kvm_confirm "确认?" || { rm -f "$tmp"; kvm_die "已取消"; }
    kvm_virsh detach-device "$domain" "$tmp" --config
    rm -f "$tmp"
    kvm_ok "已移除"
    echo
    cmd_list "$domain"
}

menu_interactive() {
    kvm_require_tty
    while true; do
        clear 2>/dev/null || true
        kvm_heading "共享文件夹"
        echo
        echo "  默认宿主机目录: $(kvm_default_share_dir)"
        echo
        kvm_print_menu_1col \
            "1) 查看共享和剪贴板是否已配置" \
            "2) 添加共享目录" \
            "3) 移除共享" \
            "4) 虚拟机里要执行的挂载命令" \
            "5) 尝试在虚拟机里自动挂载" \
            "6) 查看 / 打开剪贴板" \
            "q) 返回上级"
        echo
        echo -n "请选择（空回车返回上级）: "
        kvm_read_choice choice
        echo

        local domain host_path guest_tag default_dir where
        default_dir=$(kvm_default_share_dir)
        case "$choice" in
            1)
                domain=$(kvm_resolve_domain "") || continue
                cmd_status "$domain"
                kvm_menu_pause || break
                ;;
            2)
                domain=$(kvm_resolve_domain "") || continue
                if kvm_domain_is_running "$domain"; then
                    kvm_warn "添加共享前请先关闭虚拟机。"
                    kvm_menu_pause || break
                    continue
                fi
                cmd_status "$domain"
                echo
                if kvm_share_has_any "$domain"; then
                    kvm_confirm "已经有共享，还要再加一个?" || { kvm_menu_pause || break; continue; }
                else
                    kvm_confirm "当前没有共享，现在添加?" || { kvm_menu_pause || break; continue; }
                fi
                echo -n "宿主机目录路径 [$default_dir]: "
                kvm_read_line host_path
                host_path="${host_path:-$default_dir}"
                echo -n "Guest 标签 [Share]: "
                kvm_read_line guest_tag
                guest_tag="${guest_tag:-Share}"
                where=$(kvm_share_ask_where "$domain" "$guest_tag")
                cmd_add "$domain" "$host_path" "$guest_tag" "$where"
                if [ -t 0 ] && kvm_confirm "现在尝试在虚拟机里自动挂载?"; then
                    cmd_setup_guest "$domain" 0 "$where" || true
                fi
                kvm_menu_pause || break
                ;;
            3)
                domain=$(kvm_resolve_domain "") || continue
                cmd_status "$domain"
                echo
                if ! kvm_share_has_any "$domain"; then
                    kvm_warn "当前没有共享可移除"
                    kvm_menu_pause || break
                    continue
                fi
                echo -n "Guest 标签: "
                read -r guest_tag || true
                cmd_remove "$domain" "$guest_tag"
                kvm_menu_pause || break
                ;;
            4)
                domain=$(kvm_resolve_domain "") || continue
                cmd_status "$domain"
                echo
                cmd_guest_guide "$domain"
                kvm_menu_pause || break
                ;;
            5)
                domain=$(kvm_resolve_domain "") || continue
                cmd_status "$domain"
                echo
                cmd_setup_guest "$domain" || true
                kvm_menu_pause || break
                ;;
            6)
                domain=$(kvm_resolve_domain "") || continue
                cmd_spice_enable "$domain" || true
                kvm_menu_pause || break
                ;;
            ""|q|Q)
                break
                ;;
            *)
                kvm_warn "无效选择: $choice"
                sleep 1
                ;;
        esac
    done
}

main() {
    if [ $# -lt 1 ]; then
        kvm_ensure_config
        kvm_require_virsh
        menu_interactive
        exit 0
    fi

    local cmd="$1"
    shift

    case "$cmd" in
        -h|--help|help)
            usage
            exit 0
            ;;
    esac

    kvm_ensure_config
    kvm_require_virsh

    local domain host_path guest_tag

    case "$cmd" in
        status)
            cmd_status "$(kvm_resolve_domain "${1:-}")"
            ;;
        has-share)
            kvm_share_has_any "$(kvm_resolve_domain "${1:-}")"
            ;;
        list)
            cmd_list "$(kvm_resolve_domain "${1:-}")"
            ;;
        add)
            domain=$(kvm_resolve_domain "${1:-}")
            shift || true
            cmd_add "$domain" "${1:-}" "${2:-Share}" "${3:-}"
            ;;
        drivers)
            local proxy=""
            while [ $# -gt 0 ]; do
                case "$1" in
                    --proxy) proxy="${2:-}"; shift 2 ;;
                    --proxy=*) proxy="${1#--proxy=}"; shift ;;
                    *) break ;;
                esac
            done
            if [ -n "$proxy" ]; then
                KVM_DOWNLOAD_PROXY="$proxy"
            fi
            cmd_drivers "$(kvm_resolve_domain "${1:-}")"
            ;;
        remove)
            domain=$(kvm_resolve_domain "${1:-}")
            shift
            [ $# -ge 1 ] || kvm_die "用法: kvm_share.sh remove [VM] <Guest标签>"
            cmd_remove "$domain" "$1"
            ;;
        guide)
            cmd_guest_guide "$(kvm_resolve_domain "${1:-}")"
            ;;
        setup)
            local allow_start=0 where="" proxy=""
            while [ $# -gt 0 ]; do
                case "$1" in
                    --start) allow_start=1; shift ;;
                    --media) where=media; shift ;;
                    --mnt) where=mnt; shift ;;
                    --letter) where="${2:-}"; shift 2 ;;
                    --letter=*) where="${1#--letter=}"; shift ;;
                    --proxy) proxy="${2:-}"; shift 2 ;;
                    --proxy=*) proxy="${1#--proxy=}"; shift ;;
                    *) break ;;
                esac
            done
            if [ -n "$proxy" ]; then
                KVM_DOWNLOAD_PROXY="$proxy"
            fi
            cmd_setup_guest "$(kvm_resolve_domain "${1:-}")" "$allow_start" "$where"
            ;;
        ask-where)
            domain=$(kvm_resolve_domain "${1:-}")
            shift || true
            kvm_share_ask_where "$domain" "${1:-Share}"
            ;;
        guest-kind)
            kvm_share_guest_kind "$(kvm_resolve_domain "${1:-}")"
            ;;
        spice)
            cmd_spice_enable "$(kvm_resolve_domain "${1:-}")"
            ;;
        *)
            kvm_die "未知命令: $cmd（使用 -h 查看帮助）"
            ;;
    esac
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi
