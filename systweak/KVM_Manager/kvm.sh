#!/bin/bash
# 管理员入口。首页列出虚拟机，选一台后再选操作。
# 办公窗口是 kvm-guide，不走这个菜单。
#
#   sudo kvm-manager
#   sudo ./kvm.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
# shellcheck source=kvm_lib.sh
source "$SCRIPT_DIR/kvm_lib.sh"
# shellcheck source=kvm_hw.sh
source "$SCRIPT_DIR/kvm_hw.sh"

kvm_brief_pause() {
    echo
    echo -n "回车返回: "
    read -r _ || true
}

kvm_run() {
    # 子脚本失败不踢出菜单，但要把失败说出来
    if ! "$@"; then
        kvm_warn "失败: 上一步没有完成"
        return 0
    fi
}

# 两列菜单，按竖向编号：先填满左列，再填右列。
kvm_print_menu_2col() {
    python3 - "$@" <<'PY'
import os, re, sys, unicodedata

items = sys.argv[1:]
rows = (len(items) + 1) // 2

ansi = re.compile(r"\033\[[0-9;]*m")
use_color = not os.environ.get("NO_COLOR") and (sys.stdout.isatty() or sys.stderr.isatty())
cyan, red, reset = ("\033[36m", "\033[31m", "\033[0m") if use_color else ("", "", "")

def width(text):
    n = 0
    for ch in ansi.sub("", text):
        n += 2 if unicodedata.east_asian_width(ch) in "WF" else 1
    return n

def paint_item(text):
    m = re.match(r"^(\S+\))(\s+)(.*)$", text)
    if not m:
        return text
    key, gap, rest = m.groups()
    color = red if key.lower().startswith("f)") else cyan
    return f"{color}{key}{reset}{gap}{rest}"

left_width = max((width(items[i]) for i in range(rows)), default=0)
left_width = max(left_width, 22)
for i in range(rows):
    left = items[i]
    pad = left_width - width(left)
    line = "  " + paint_item(left) + (" " * (pad + 4))
    right_i = i + rows
    if right_i < len(items):
        line += paint_item(items[right_i])
    print(line)
PY
}

# 管理员菜单默认要 root。已缓存 sudo 时自动提权，否则要求 sudo kvm-manager。
kvm_ensure_root() {
    [ "$(id -u)" -eq 0 ] && return 0
    if command -v sudo >/dev/null 2>&1 && sudo -n true 2>/dev/null; then
        exec sudo -n -E \
            DISPLAY="${DISPLAY:-}" \
            WAYLAND_DISPLAY="${WAYLAND_DISPLAY:-}" \
            XAUTHORITY="${XAUTHORITY:-}" \
            DBUS_SESSION_BUS_ADDRESS="${DBUS_SESSION_BUS_ADDRESS:-}" \
            XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-}" \
            "$SCRIPT_DIR/kvm.sh" "$@"
    fi
    kvm_die "KVM 管理需要管理员权限。请执行: sudo kvm-manager"
}

kvm_list_nets() {
    kvm_virsh net-list --all --name 2>/dev/null | sed '/^$/d'
}

kvm_net_autostart_label() {
    kvm_virsh net-info "$1" 2>/dev/null | awk '
        /Autostart|自动启动|自动开始/ && !done {
            if (match($0, /(yes|no|是|否|enable|disable|启用|禁用)/)) {
                print substr($0, RSTART, RLENGTH)
                done=1
            }
        }
    ' || true
}

kvm_net_autostart_is_on() {
    local label
    label=$(kvm_net_autostart_label "$1")
    [[ "$label" == yes || "$label" == 是 || "$label" == enable || "$label" == 启用 ]]
}

kvm_pick_net() {
    local nets=() i choice
    mapfile -t nets < <(kvm_list_nets)
    if [ "${#nets[@]}" -eq 0 ]; then
        kvm_warn "当前没有虚拟网络" >&2
        return 1
    fi
    if [ "${#nets[@]}" -eq 1 ]; then
        printf '%s\n' "${nets[0]}"
        return 0
    fi
    echo "虚拟网络:" >&2
    i=1
    for choice in "${nets[@]}"; do
        printf "  %s) " "$(kvm_idx "$(printf '%2d' "$i")")" >&2
        kvm_name "$choice" >&2
        printf "\n" >&2
        ((i++)) || true
    done
    echo -n "选网络序号: " >&2
    kvm_read_line choice
    if [[ "$choice" =~ ^[0-9]+$ ]] && [ "$choice" -ge 1 ] && [ "$choice" -le "${#nets[@]}" ]; then
        printf '%s\n' "${nets[$((choice - 1))]}"
        return 0
    fi
    kvm_warn "无效选择: $choice" >&2
    return 1
}

kvm_domain_autostart_label() {
    kvm_virsh dominfo "$1" 2>/dev/null | awk '
        /Autostart|自动启动/ && !done {
            if (match($0, /(enable|disable|启用|禁用)/)) {
                print substr($0, RSTART, RLENGTH)
                done=1
            }
        }
    ' || true
}

kvm_domain_autostart_is_on() {
    local label
    label=$(kvm_domain_autostart_label "$1")
    [[ "$label" == enable || "$label" == 启用 ]]
}

# 首页：虚拟机列表 + 少量全局操作
kvm_main_menu() {
    local choice domains=() unused_disks=() i name state place pool loc

    kvm_require_tty
    kvm_ensure_config
    kvm_require_virsh

    while true; do
        clear 2>/dev/null || true
        kvm_heading "KVM 管理"
        kvm_info "连接: ${KVM_VIRSH_URI:-默认}"
        echo
        mapfile -t domains < <(kvm_list_domains)
        if [ "${#domains[@]}" -eq 0 ]; then
            kvm_hint "  （还没有虚拟机）"; printf "\n"
        else
            KVM_POOL_PLACES=$(kvm_pool_places)
            i=1
            for name in "${domains[@]}"; do
                state=$(kvm_domain_state "$name" 2>/dev/null || echo "?")
                place=$(kvm_domain_storage_place "$name")
                pool="${place%%|*}"
                loc="${place#*|}"
                printf "  %s) " "$(kvm_idx "$(printf '%2d' "$i")")"
                kvm_name "$(printf '%-22s' "$name")"
                printf "  "
                kvm_state_paint "$(printf '%-6s' "$state")"
                printf "  "
                if [ "$pool" = "无硬盘" ]; then
                    kvm_hint "无硬盘"
                else
                    kvm_name "$(printf '%-10s' "$pool")"
                    printf "  "
                    kvm_path "$loc"
                fi
                printf "\n"
                ((i++)) || true
            done
        fi
        echo
        mapfile -t unused_disks < <(kvm_list_unregistered_qcow2)
        if [ "${#unused_disks[@]}" -gt 0 ]; then
            kvm_warn "未登记的硬盘（其他路径上的 qcow2，按 d 登记后才能打开）:"
            for name in "${unused_disks[@]}"; do
                printf "     "
                kvm_name "$(printf '%-22s' "$(basename "$name")")"
                printf "  "
                kvm_path "$name"
                printf "\n"
            done
            echo
        fi
        kvm_hint "  选序号进入虚拟机：打开、关闭、重启、快照、移动/复制到存储池"
        printf "\n  %s 新建虚拟机\n" "$(kvm_idx 'n)')"
        printf "  %s 登记已有硬盘\n" "$(kvm_idx 'd)')"
        printf "  %s 存储池：新建池、取消登记、转移到某个池\n" "$(kvm_idx 'p)')"
        printf "  %s 网络\n" "$(kvm_idx 'w)')"
        printf "  %s 连接设置\n" "$(kvm_idx 'c)')"
        printf "  %s 退出\n" "$(kvm_idx 'q)')"
        echo
        echo -n "选虚拟机序号，或 n/d/p/w/c/q: "
        kvm_read_choice choice
        echo

        case "$choice" in
            q|quit|exit) exit 0 ;;
            "") continue ;;
            n)
                kvm_run "$SCRIPT_DIR/6-kvm_create.sh" wizard
                kvm_brief_pause
                ;;
            d)
                kvm_run "$SCRIPT_DIR/6-kvm_create.sh" register
                kvm_brief_pause
                ;;
            p)
                kvm_pool_menu
                ;;
            w)
                kvm_net_menu
                ;;
            c)
                export KVM_FORCE_SETUP=1
                kvm_run "$SCRIPT_DIR/0-kvm_info.sh" --setup
                unset KVM_FORCE_SETUP
                kvm_brief_pause
                ;;
            *)
                if [[ "$choice" =~ ^[0-9]+$ ]] && [ "$choice" -ge 1 ] && [ "$choice" -le "${#domains[@]}" ]; then
                    kvm_vm_menu "${domains[$((choice - 1))]}" || true
                else
                    kvm_warn "无效选择: $choice"
                    sleep 1
                fi
                ;;
        esac
    done
}

kvm_pool_menu() {
    local choice domain
    while true; do
        clear 2>/dev/null || true
        kvm_heading "存储池"
        echo
        kvm_run "$SCRIPT_DIR/2-kvm_disk.sh" pool list
        echo
        kvm_print_menu_1col \
            "1) 新建存储池" \
            "2) 新建空硬盘" \
            "3) 把硬盘挂到某台虚拟机" \
            "4) 把虚拟机移动到某个存储池" \
            "5) 把虚拟机复制到某个存储池" \
            "6) 登记已有硬盘（按原路径打开）" \
            "7) 取消登记存储池（不删文件）" \
            "h) virtio-win 下载和用法" \
            "q) 返回"
        echo
        echo -n "请选择: "
        kvm_read_choice choice
        echo
        case "$choice" in
            1) kvm_run "$SCRIPT_DIR/2-kvm_disk.sh" pool create; kvm_brief_pause ;;
            2) kvm_run "$SCRIPT_DIR/2-kvm_disk.sh" create; kvm_brief_pause ;;
            3) kvm_run "$SCRIPT_DIR/2-kvm_disk.sh" attach; kvm_brief_pause ;;
            4)
                domain=$(kvm_resolve_domain "") || continue
                kvm_run "$SCRIPT_DIR/2-kvm_disk.sh" migrate --move "$domain"
                kvm_brief_pause
                ;;
            5)
                domain=$(kvm_resolve_domain "") || continue
                kvm_run "$SCRIPT_DIR/2-kvm_disk.sh" migrate --copy "$domain"
                kvm_brief_pause
                ;;
            6) kvm_run "$SCRIPT_DIR/6-kvm_create.sh" register; kvm_brief_pause ;;
            7) kvm_run "$SCRIPT_DIR/2-kvm_disk.sh" pool delete; kvm_brief_pause ;;
            h) kvm_run "$SCRIPT_DIR/6-kvm_create.sh" virtio-help; kvm_brief_pause ;;
            ""|q) return 0 ;;
            *)
                kvm_warn "无效选择: $choice"
                sleep 1
                ;;
        esac
    done
}

# 网络：一层菜单，直接开关虚拟网络
kvm_net_menu() {
    local choice domain net nets=() state auto
    while true; do
        clear 2>/dev/null || true
        kvm_heading "网络"
        echo
        mapfile -t nets < <(kvm_list_nets)
        if [ "${#nets[@]}" -eq 0 ]; then
            kvm_hint "  （没有虚拟网络）"; printf "\n"
        else
            for net in "${nets[@]}"; do
                if kvm_net_is_active "$net"; then
                    state="开"
                else
                    state="关"
                fi
                auto=$(kvm_net_autostart_label "$net")
                printf "  "
                kvm_name "$(printf '%-16s' "$net")"
                printf "  "
                kvm_onoff_paint "$state"
                printf "    "
                kvm_label "自启:"
                printf " "
                kvm_onoff_paint "${auto:-?}"
                printf "\n"
            done
        fi
        echo
        kvm_print_menu_1col \
            "1) 打开网络" \
            "2) 关闭网络" \
            "3) 自启开/关" \
            "4) 看网桥" \
            "5) 某台改 NAT / 桥接" \
            "q) 返回"
        echo
        echo -n "请选择: "
        kvm_read_choice choice
        echo
        case "$choice" in
            1)
                net=$(kvm_pick_net) || { sleep 1; continue; }
                kvm_run "$SCRIPT_DIR/1-kvm_net.sh" start "$net"
                kvm_brief_pause
                ;;
            2)
                net=$(kvm_pick_net) || { sleep 1; continue; }
                kvm_run "$SCRIPT_DIR/1-kvm_net.sh" stop "$net"
                kvm_brief_pause
                ;;
            3)
                net=$(kvm_pick_net) || { sleep 1; continue; }
                if kvm_net_autostart_is_on "$net"; then
                    kvm_run "$SCRIPT_DIR/1-kvm_net.sh" autostart off "$net"
                else
                    kvm_run "$SCRIPT_DIR/1-kvm_net.sh" autostart on "$net"
                fi
                kvm_brief_pause
                ;;
            4)
                kvm_run "$SCRIPT_DIR/1-kvm_net.sh" bridges
                kvm_brief_pause
                ;;
            5)
                domain=$(kvm_resolve_domain "") || continue
                kvm_run "$SCRIPT_DIR/1-kvm_net.sh" switch "$domain"
                kvm_brief_pause
                ;;
            ""|q) return 0 ;;
            *)
                kvm_warn "无效选择: $choice"
                sleep 1
                ;;
        esac
    done
}

kvm_vm_create_snap() {
    local domain="$1" snap desc
    echo -n "快照名称 [回车=自动]: "
    kvm_read_line snap
    echo -n "描述（可选）: "
    kvm_read_line desc
    if [ -n "$snap" ] && [ -n "$desc" ]; then
        kvm_run "$SCRIPT_DIR/5-kvm_snapshot.sh" create "$domain" "$snap" --desc "$desc"
    elif [ -n "$snap" ]; then
        kvm_run "$SCRIPT_DIR/5-kvm_snapshot.sh" create "$domain" "$snap"
    elif [ -n "$desc" ]; then
        kvm_run "$SCRIPT_DIR/5-kvm_snapshot.sh" create "$domain" --desc "$desc"
    else
        kvm_run "$SCRIPT_DIR/5-kvm_snapshot.sh" create "$domain"
    fi
}

kvm_vm_add_share() {
    local domain="$1" host_path guest_tag default_dir where
    if kvm_domain_is_running "$domain"; then
        kvm_warn "添加共享前请先关闭虚拟机。选 2) 关闭虚拟机。"
        return 0
    fi
    kvm_run "$SCRIPT_DIR/4-kvm_share.sh" status "$domain"
    echo
    if "$SCRIPT_DIR/4-kvm_share.sh" has-share "$domain" >/dev/null 2>&1; then
        kvm_confirm "已经有共享，还要再加一个?" || return 0
    else
        kvm_confirm "当前没有共享，现在添加?" || return 0
    fi
    default_dir=$(kvm_default_share_dir)
    echo -n "宿主机目录 [$default_dir]: "
    kvm_read_line host_path
    host_path="${host_path:-$default_dir}"
    echo -n "标签 [Share]: "
    kvm_read_line guest_tag
    guest_tag="${guest_tag:-Share}"
    where=$("$SCRIPT_DIR/4-kvm_share.sh" ask-where "$domain" "$guest_tag")
    kvm_run "$SCRIPT_DIR/4-kvm_share.sh" add "$domain" "$host_path" "$guest_tag" "$where"
    echo
    if kvm_confirm "现在尝试在虚拟机里自动设置共享?"; then
        case "$where" in
            mnt) kvm_run "$SCRIPT_DIR/4-kvm_share.sh" setup --mnt "$domain" ;;
            media) kvm_run "$SCRIPT_DIR/4-kvm_share.sh" setup --media "$domain" ;;
            *) kvm_run "$SCRIPT_DIR/4-kvm_share.sh" setup --letter "$where" "$domain" ;;
        esac
    else
        kvm_info "稍后可按 g 看虚拟机里要执行的步骤，或按 u 再试自动设置"
    fi
}

kvm_vm_remove_share() {
    local domain="$1" guest_tag
    kvm_run "$SCRIPT_DIR/4-kvm_share.sh" status "$domain"
    echo
    if ! "$SCRIPT_DIR/4-kvm_share.sh" has-share "$domain" >/dev/null 2>&1; then
        kvm_warn "当前没有共享可移除"
        return 0
    fi
    echo -n "要移除的标签: "
    kvm_read_line guest_tag
    [ -n "$guest_tag" ] || return 0
    kvm_run "$SCRIPT_DIR/4-kvm_share.sh" remove "$domain" "$guest_tag"
}

kvm_vm_toggle_autostart() {
    local domain="$1"
    if kvm_domain_autostart_is_on "$domain"; then
        kvm_run "$SCRIPT_DIR/3-kvm_vm.sh" autostart off "$domain"
    else
        kvm_run "$SCRIPT_DIR/3-kvm_vm.sh" autostart on "$domain"
    fi
}

kvm_vm_print_hw() {
    local domain="$1"
    local blob os firmware disk_target disk_bus nic video tpm virtio cpu mem place pool loc
    blob=$(kvm_hw_inspect "$domain" 2>/dev/null || true)
    os=$(kvm_hw_field "$blob" os)
    firmware=$(kvm_hw_field "$blob" firmware)
    disk_target=$(kvm_hw_field "$blob" disk_target)
    disk_bus=$(kvm_hw_field "$blob" disk_bus)
    nic=$(kvm_hw_field "$blob" nic)
    video=$(kvm_hw_field "$blob" video)
    tpm=$(kvm_hw_field "$blob" tpm)
    virtio=$(kvm_hw_field "$blob" virtio_iso)
    cpu=$(kvm_virsh dominfo "$domain" 2>/dev/null | awk '/CPU/ && !/时间/ && !/time/ && !done { if (match($0, /[0-9]+/)) { print substr($0, RSTART, RLENGTH); done=1 } }')
    mem=$(kvm_virsh dominfo "$domain" 2>/dev/null | awk '/Max memory|最大内存/ && !done { if (match($0, /[0-9]+/)) { print substr($0, RSTART, RLENGTH); done=1 } }')

    printf "  "
    kvm_label "配置"
    printf "\n"
    kvm_kv "系统:" "$(kvm_os_label "${os:-unknown}")"
    kvm_kv "固件:" "$(kvm_firmware_label "${firmware:-bios}")"
    kvm_kv "系统盘:" "${disk_target:-?} / ${disk_bus:-?}"
    place=$(kvm_domain_storage_place "$domain")
    pool="${place%%|*}"
    loc="${place#*|}"
    if [ "$pool" = "无硬盘" ]; then
        kvm_kv "存储池:" "无硬盘" hint
    else
        kvm_kv "存储池:" "$pool"
        kvm_kv "位置:" "$loc" path
    fi
    kvm_kv "网卡:" "${nic:-?}"
    kvm_kv "显卡:" "${video:-?}"
    kvm_kv "TPM:" "$([ "${tpm:-0}" = 1 ] && echo 2.0 || echo 无)"
    if [ -n "$virtio" ]; then
        kvm_kv "virtio-win:" "$virtio" path
    fi
    kvm_kv "CPU:" "${cpu:-?}" value
    if [ -n "$mem" ]; then
        kvm_kv "内存:" "$(kvm_format_kib "$mem")" value
    else
        kvm_kv "内存:" "?" value
    fi
}

kvm_vm_menu_section() {
    local title="$1"
    shift
    echo
    printf "  "
    kvm_paint "${_C_BOLD}${_C_CYAN}" "$title"
    printf "\n"
    kvm_print_menu_2col "$@"
}

# 单台虚拟机：常用操作全部摊在这一页。序号不变，按类分开。
kvm_vm_menu() {
    local domain="$1"
    local choice state autostart

    while true; do
        clear 2>/dev/null || true
        state=$(kvm_domain_state "$domain" 2>/dev/null || echo "?")
        autostart=$(kvm_domain_autostart_label "$domain")
        kvm_heading "$domain"
        printf "  "
        kvm_label "状态:"
        printf " "
        kvm_state_paint "$state"
        printf "    "
        kvm_label "自启:"
        printf " "
        kvm_onoff_paint "${autostart:-?}"
        printf "\n"
        echo
        kvm_vm_print_hw "$domain"
        echo
        kvm_run "$SCRIPT_DIR/5-kvm_snapshot.sh" list "$domain"
        echo
        kvm_run "$SCRIPT_DIR/4-kvm_share.sh" status "$domain"

        kvm_vm_menu_section "电源" \
            "1) 打开虚拟机" \
            "2) 关闭虚拟机" \
            "3) 重启" \
            "f) 强制断电" \
            "v) 只开画面" \
            "a) 自启开/关"
        kvm_vm_menu_section "快照" \
            "5) 创建快照" \
            "6) 恢复快照" \
            "7) 删除快照"
        kvm_vm_menu_section "配置" \
            "e) 改配置" \
            "n) 改上网方式" \
            "4) 详情"
        kvm_vm_menu_section "磁盘" \
            "8) 移动到其他存储池" \
            "9) 复制到其他存储池"
        kvm_vm_menu_section "共享" \
            "10) 共享文件夹" \
            "11) 移除共享" \
            "u) 自动配置共享" \
            "g) 挂载共享说明" \
            "s) 剪贴板"
        echo
        kvm_menu_item "q) 返回列表"
        echo
        echo -n "请选择: "
        kvm_read_choice choice
        echo

        case "$choice" in
            1) kvm_run "$SCRIPT_DIR/3-kvm_vm.sh" start --view "$domain"; kvm_brief_pause ;;
            2) kvm_run "$SCRIPT_DIR/3-kvm_vm.sh" shutdown "$domain"; kvm_brief_pause ;;
            3) kvm_run "$SCRIPT_DIR/3-kvm_vm.sh" reboot "$domain"; kvm_brief_pause ;;
            4) kvm_run "$SCRIPT_DIR/0-kvm_info.sh" -d "$domain" -s; kvm_brief_pause ;;
            5) kvm_vm_create_snap "$domain"; kvm_brief_pause ;;
            6) kvm_run "$SCRIPT_DIR/5-kvm_snapshot.sh" revert "$domain"; kvm_brief_pause ;;
            7) kvm_run "$SCRIPT_DIR/5-kvm_snapshot.sh" delete "$domain"; kvm_brief_pause ;;
            8) kvm_run "$SCRIPT_DIR/2-kvm_disk.sh" migrate --move "$domain"; kvm_brief_pause ;;
            9) kvm_run "$SCRIPT_DIR/2-kvm_disk.sh" migrate --copy "$domain"; kvm_brief_pause ;;
            10) kvm_vm_add_share "$domain"; kvm_brief_pause ;;
            11) kvm_vm_remove_share "$domain"; kvm_brief_pause ;;
            f) kvm_run "$SCRIPT_DIR/3-kvm_vm.sh" destroy "$domain"; kvm_brief_pause ;;
            a) kvm_vm_toggle_autostart "$domain"; kvm_brief_pause ;;
            n)
                kvm_run "$SCRIPT_DIR/1-kvm_net.sh" show "$domain"
                kvm_run "$SCRIPT_DIR/1-kvm_net.sh" switch "$domain"
                kvm_brief_pause
                ;;
            e) kvm_run "$SCRIPT_DIR/3-kvm_vm.sh" config "$domain"; kvm_brief_pause ;;
            u)
                kvm_run "$SCRIPT_DIR/4-kvm_share.sh" status "$domain"
                echo
                kvm_run "$SCRIPT_DIR/4-kvm_share.sh" setup "$domain"
                kvm_brief_pause
                ;;
            v) kvm_run "$SCRIPT_DIR/3-kvm_vm.sh" console "$domain"; kvm_brief_pause ;;
            g)
                kvm_run "$SCRIPT_DIR/4-kvm_share.sh" status "$domain"
                echo
                kvm_run "$SCRIPT_DIR/4-kvm_share.sh" guide "$domain"
                kvm_brief_pause
                ;;
            s) kvm_run "$SCRIPT_DIR/4-kvm_share.sh" spice "$domain"; kvm_brief_pause ;;
            ""|q) return 0 ;;
            *)
                kvm_warn "无效选择: $choice"
                sleep 1
                ;;
        esac
    done
}

kvm_ensure_root "$@"
kvm_main_menu
