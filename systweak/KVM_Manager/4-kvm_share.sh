#!/bin/bash
# VM 共享文件夹（9p virtio-fs mount）查看与配置

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=kvm_lib.sh
source "$SCRIPT_DIR/kvm_lib.sh"

usage() {
    cat <<'EOF'
用法: kvm_share.sh <命令> [参数...]

管理 VM 的 host 目录共享（libvirt filesystem）。
默认宿主机目录是桌面用户的 ~/VM_Share。
Guest 内需要挂载 tag；脚本会打印命令。虚拟机开着且装了 qemu-guest-agent 时，setup 会尝试自动挂载。

命令:
  status [VM]                       先查看共享和剪贴板是否已配置
  has-share [VM]                    已有共享返回 0，否则返回 1
  list [VM]                         列出共享目录
  add [VM] [宿主机路径] [Guest标签] [media|mnt]
                                    添加共享（需 VM 已关机）
                                    路径默认 ~/VM_Share，标签默认 Share
                                    虚拟机里默认挂到 /media/用户名/<标签>
                                    也可选 mnt，挂到 /mnt/<标签>
  remove [VM] <Guest标签>           移除共享（需 VM 已关机）
  guide [VM]                        打印 Guest 挂载与剪贴板命令
  setup [--start] [VM]              尝试在 Guest 里自动挂载共享
  spice [VM]                        先显示剪贴板状态，未配置时再询问是否打开

示例:
  kvm_share.sh list win10-dev
  kvm_share.sh add debian13
  kvm_share.sh add debian13 /home/jessie/VM_Share/FTR Share
  kvm_share.sh add debian13 /home/jessie/VM_Share Share mnt
  kvm_share.sh guide debian13
  kvm_share.sh setup debian13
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

kvm_share_where_ok() {
    [ "$1" = "media" ] || [ "$1" = "mnt" ]
}

kvm_share_where_get() {
    local domain="$1" xml where=""
    xml=$(kvm_virsh metadata "$domain" "$KVM_SHARE_WHERE_URI" --config 2>/dev/null || true)
    where=$(printf '%s\n' "$xml" | sed -n "s/.*where=['\"]\\([^'\"]*\\)['\"].*/\\1/p" | head -n 1)
    if kvm_share_where_ok "$where"; then
        printf '%s\n' "$where"
    else
        printf '%s\n' "media"
    fi
}

kvm_share_where_set() {
    local domain="$1" where="$2"
    kvm_share_where_ok "$where" || kvm_die "挂载位置只能是 media 或 mnt"
    if ! kvm_virsh metadata "$domain" "$KVM_SHARE_WHERE_URI" --config --key share \
        --set "<share where='${where}'/>" >/dev/null; then
        kvm_warn "没能记下挂载位置。这次仍按刚才的选择处理。"
    fi
}

kvm_share_ask_where() {
    local domain="$1" tag="${2:-Share}" current choice
    current=$(kvm_share_where_get "$domain")
    echo "虚拟机里挂到哪里？" >&2
    echo "  1) /media/用户名/${tag}    默认。图形界面的文件管理器侧栏能看到" >&2
    echo "  2) /mnt/${tag}" >&2
    if [ "$current" = "mnt" ]; then
        echo -n "请选择 [2]: " >&2
    else
        echo -n "请选择 [1]: " >&2
    fi
    kvm_read_line choice
    case "$choice" in
        "" )
            printf '%s\n' "$current"
            ;;
        1|media|/media)
            printf '%s\n' "media"
            ;;
        2|mnt|/mnt)
            printf '%s\n' "mnt"
            ;;
        *)
            kvm_die "请选择 1 或 2"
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
    local tag="$1" where="$2" user="${3:-}"
    if [ "$where" = "mnt" ]; then
        printf '/mnt/%s\n' "$tag"
    elif [ -n "$user" ]; then
        printf '/media/%s/%s\n' "$user" "$tag"
    else
        printf '/media/$USER/%s\n' "$tag"
    fi
}

cmd_guest_guide() {
    local domain="$1"
    local -a tags=() paths=() modes=() drivers=()
    local line tag path mode driver mount_pt where guest_user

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
    guest_user=""
    if kvm_domain_is_running "$domain"; then
        guest_user=$(kvm_share_guest_login_user "$domain")
    fi

    if [ "${#tags[@]}" -gt 0 ]; then
        kvm_heading "1) 在虚拟机里挂载共享目录"
        echo "  Guest 里用的名字必须与「Guest标签」完全一致。"
        echo "  默认挂到 /media/用户名/<标签>，文件管理器侧栏能看到。也可改挂 /mnt/<标签>。"
        echo "  虚拟机开着并且装了 qemu-guest-agent 时，可让脚本尝试自动挂载："
        echo "    sudo kvm-manager  → 选该机 → u) 自动配置共享"
        echo
        local i
        for i in "${!tags[@]}"; do
            tag="${tags[$i]}"
            path="${paths[$i]}"
            mode="${modes[$i]}"
            driver="${drivers[$i]:-9p}"
            mount_pt=$(kvm_share_mount_point "$tag" "$where" "$guest_user")
            printf "  ── "; kvm_label "标签"; printf " "; kvm_name "$tag"; printf "（"; kvm_paint "$_C_BLUE" "$driver"; printf "）──\n"
            kvm_kv "宿主机路径:" "$path" path
            kvm_kv "访问模式:" "${mode:-passthrough}" value
            echo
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
            echo "  Windows 虚拟机:"
            if [ "$driver" = "virtiofs" ]; then
                echo "  需安装 VirtIO / WinFsp，再用标签 ${tag} 挂成磁盘。"
            else
                echo "  需安装 VirtIO 9p 驱动，再用标签 ${tag} 挂载。"
            fi
            echo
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
    echo "  Guest 内（Debian / Ubuntu）:"
    echo "  sudo apt update"
    echo "  sudo apt install spice-vdagent"
    echo "  sudo systemctl enable --now spice-vdagent"
    echo "  # 安装后重启 VM 或重新登录桌面"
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
    kvm_info "Windows Guest: 共享盘需安装对应 VirtIO / WinFsp 驱动；剪贴板随 Spice 通道自动可用"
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
        kvm_hint "    宿主机请用 virt-viewer 打开；虚拟机里还需 spice-vdagent"; printf "\n"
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
    local tag driver where guest_user mount_pt
    where=$(kvm_share_where_get "$domain")
    guest_user=""
    if kvm_domain_is_running "$domain"; then
        guest_user=$(kvm_share_guest_login_user "$domain")
    fi
    while IFS='|' read -r tag _ _ driver; do
        [ -n "$tag" ] || continue
        mount_pt=$(kvm_share_mount_point "$tag" "$where" "$guest_user")
        printf "  "; kvm_label "Linux 挂载:"; printf " "
        kvm_path "$(kvm_share_guest_mount_cmd "$tag" "${driver:-9p}" "$mount_pt")"
        printf "\n"
    done < <(kvm_share_parse_filesystems "$domain")
}

kvm_share_domain_uses_virtiofs() {
    kvm_virsh dumpxml "$1" | grep -q "type='virtiofs'"
}

cmd_add() {
    local domain="$1"
    local host_path="${2:-}"
    local guest_tag="${3:-Share}"
    local where="${4:-}"
    local default_dir

    default_dir=$(kvm_default_share_dir)
    [ -n "$host_path" ] || host_path="$default_dir"
    host_path=$(kvm_expand_host_path "$host_path")
    [ -n "$guest_tag" ] || guest_tag="Share"
    if [ -z "$where" ]; then
        if [ -t 0 ]; then
            where=$(kvm_share_ask_where "$domain" "$guest_tag")
        else
            where=$(kvm_share_where_get "$domain")
        fi
    fi
    kvm_share_where_ok "$where" || kvm_die "挂载位置只能是 media 或 mnt"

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

    local tmp driver_xml=""
    tmp=$(mktemp)
    if kvm_share_domain_uses_virtiofs "$domain"; then
        driver_xml="  <driver type='virtiofs'/>"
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
    kvm_info "虚拟机里将挂到 $(kvm_share_mount_point "$guest_tag" "$where")"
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
    python3 - "$domain" "${KVM_VIRSH_URI:-qemu:///system}" "$@" <<'PY'
import json, subprocess, sys, time

domain, uri = sys.argv[1], sys.argv[2]
argv = sys.argv[3:]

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

deadline = time.time() + 40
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

cmd_setup_guest() {
    local domain="$1" allow_start="${2:-0}" where="${3:-}"
    local line tag path mode driver mount_pt os tries guest_user

    mapfile -t _share_lines < <(kvm_share_parse_filesystems "$domain")
    if [ "${#_share_lines[@]}" -eq 0 ]; then
        kvm_die "该 VM 尚未配置共享目录。请先添加共享，默认目录是 $(kvm_default_share_dir)"
    fi

    kvm_heading "自动配置共享: $domain"
    echo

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
        kvm_warn "Windows 共享需要来宾里先装 VirtIO / WinFsp，脚本目前只尝试探测，不自动装驱动。"
        echo
        cmd_guest_guide "$domain"
        return 1
    fi

    if [ -z "$where" ]; then
        if [ -t 0 ]; then
            where=$(kvm_share_ask_where "$domain" "Share")
        else
            where=$(kvm_share_where_get "$domain")
        fi
    fi
    kvm_share_where_ok "$where" || kvm_die "挂载位置只能是 media 或 mnt"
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
                cmd_status "$domain"
                echo
                if kvm_share_has_any "$domain"; then
                    kvm_confirm "已经有共享，还要再加一个?" || { kvm_menu_pause || break; continue; }
                else
                    kvm_confirm "当前没有共享，现在添加?" || { kvm_menu_pause || break; continue; }
                fi
                echo -n "宿主机目录路径 [$default_dir]: "
                read -r host_path || true
                host_path="${host_path:-$default_dir}"
                echo -n "Guest 标签 [Share]: "
                read -r guest_tag || true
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
            local allow_start=0 where=""
            while [ $# -gt 0 ]; do
                case "$1" in
                    --start) allow_start=1; shift ;;
                    --media) where=media; shift ;;
                    --mnt) where=mnt; shift ;;
                    *) break ;;
                esac
            done
            cmd_setup_guest "$(kvm_resolve_domain "${1:-}")" "$allow_start" "$where"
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
