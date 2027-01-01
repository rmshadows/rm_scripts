#!/bin/bash
# 虚拟机电源与生命周期管理

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=kvm_lib.sh
source "$SCRIPT_DIR/kvm_lib.sh"
# shellcheck source=kvm_hw.sh
source "$SCRIPT_DIR/kvm_hw.sh"

VM_SCRIPT_NAME="$(basename "$0")"

usage() {
    cat <<EOF
用法: ${VM_SCRIPT_NAME} [命令] [选项] [虚拟机名称]

电源与生命周期。无参数时进入交互菜单；命令后省略 VM 名时会列出可选虚拟机。

命令:
  start [--view|-v]    启动（--view 启动后打开 virt-viewer）
  console              打开图形界面（Spice/VNC，VM 需已运行）
  shutdown [--force|-f]  优雅关机（无系统盘时建议 --force）
  reboot               重启（运行中 VM）
  destroy              强制断电（需确认）
  status               显示状态
  autostart on|off     设置开机自启
  config [VM]          查看并修改内存、CPU、固件、磁盘、网卡、显卡、TPM（需关机）
  memory [VM] <GiB>    改内存
  cpu [VM] <数量>      改 CPU
  hardware [VM]        查看并修改固件、磁盘总线、网卡、显卡、TPM

示例:
  ${VM_SCRIPT_NAME}                          # 交互菜单
  ${VM_SCRIPT_NAME} start --view test_disk     # 启动并打开界面
  ${VM_SCRIPT_NAME} console debian13           # 仅打开界面
  ${VM_SCRIPT_NAME} start test                 # 前缀匹配

依赖: sudo apt install virt-viewer

EOF
}

cmd_start() {
    local domain="$1"
    local with_view="${2:-0}"
    local state
    state=$(kvm_domain_state "$domain")
    if kvm_domain_state_is "$state" running; then
        kvm_warn "虚拟机已在运行: $domain"
        [ "$with_view" -eq 1 ] && kvm_open_console "$domain"
        return 0
    fi
    kvm_info "启动: $domain"
    kvm_ensure_domain_networks "$domain"
    kvm_preflight_start_storage "$domain"
    kvm_preflight_start_env "$domain"
    kvm_virsh start "$domain"
    if kvm_wait_state "$domain" running 30; then
        kvm_ok "已启动: $domain"
    else
        kvm_warn "已发送启动命令，但 30 秒内未进入 running 状态"
    fi
    if [ "$with_view" -eq 1 ]; then
        sleep 1
        kvm_open_console "$domain"
    fi
}

cmd_console() {
    local domain="$1"
    kvm_open_console "$domain"
}

cmd_shutdown() {
    local domain="$1"
    local force="${2:-0}"

    kvm_domain_is_running "$domain" || kvm_die "虚拟机未运行: $domain"

    if [ "$force" -eq 1 ]; then
        kvm_warn "强制断电: $domain"
        kvm_domain_force_stop "$domain"
        return
    fi

    if ! kvm_domain_has_guest_os "$domain"; then
        kvm_warn "该 VM 无系统盘，ACPI 优雅关机通常无效（无操作系统响应）"
        if [ -t 0 ]; then
            if kvm_confirm "改用强制断电 (destroy)?"; then
                kvm_domain_force_stop "$domain"
                return
            fi
        else
            kvm_die "请使用: ${VM_SCRIPT_NAME} shutdown --force $domain"
        fi
    fi

    kvm_info "优雅关机: $domain"
    kvm_virsh shutdown "$domain"
    if kvm_wait_state "$domain" "shut off" 60; then
        kvm_ok "已关机: $domain"
        return
    fi

    kvm_warn "60 秒内未能优雅关机（Guest 未响应 ACPI 时常见）"
    if [ -t 0 ] && kvm_confirm "强制断电 (destroy)?"; then
        kvm_domain_force_stop "$domain"
    else
        kvm_info "可执行: ${VM_SCRIPT_NAME} shutdown --force $domain"
    fi
}

cmd_reboot() {
    local domain="$1"
    kvm_domain_is_running "$domain" || kvm_die "虚拟机未运行，无法重启: $domain"
    kvm_info "重启: $domain"
    kvm_virsh reboot "$domain"
    kvm_ok "已发送重启信号: $domain"
}

cmd_destroy() {
    local domain="$1"
    kvm_domain_is_running "$domain" || kvm_die "虚拟机未运行: $domain"
    kvm_warn "destroy 相当于强制断电，可能导致数据丢失"
    kvm_confirm "确认强制关闭 $domain?" || kvm_die "已取消"
    kvm_domain_force_stop "$domain"
}

cmd_status() {
    local domain="$1"
    local state autostart display_uri
    state=$(kvm_domain_state "$domain")
    autostart=$(kvm_virsh dominfo "$domain" 2>/dev/null | awk '
        /Autostart|自动启动/ {
            if (match($0, /(enable|disable|启用|禁用)/)) print substr($0, RSTART, RLENGTH)
        }
    ')
    display_uri=$(kvm_virsh domdisplay "$domain" 2>/dev/null || echo "-")
    kvm_heading "虚拟机: $domain"
    kvm_kv "状态:" "$state" state
    kvm_kv "自启动:" "${autostart:-?}" onoff
    kvm_kv "显示:" "${display_uri}" path
    kvm_kv "连接:" "${KVM_VIRSH_URI:-默认}" path
}

cmd_autostart() {
    local domain="$1"
    local mode="$2"
    case "$mode" in
        on|enable|yes|1)
            kvm_virsh autostart "$domain"
            kvm_ok "已启用自启动: $domain"
            ;;
        off|disable|no|0)
            kvm_virsh autostart --disable "$domain"
            kvm_ok "已禁用自启动: $domain"
            ;;
        *)
            kvm_die "autostart 参数应为 on 或 off，收到: $mode"
            ;;
    esac
}

kvm_vm_current_cpu() {
    kvm_virsh dominfo "$1" 2>/dev/null | awk '
        /CPU/ && !/时间/ && !/time/ && !done {
            if (match($0, /[0-9]+/)) {
                print substr($0, RSTART, RLENGTH)
                done=1
            }
        }
    ' || true
}

kvm_vm_current_mem_kib() {
    kvm_virsh dominfo "$1" 2>/dev/null | awk '
        /Max memory|最大内存/ && !done {
            if (match($0, /[0-9]+/)) {
                print substr($0, RSTART, RLENGTH)
                done=1
            }
        }
    ' || true
}

cmd_config_show() {
    local domain="$1" cpu mem blob
    cpu=$(kvm_vm_current_cpu "$domain")
    mem=$(kvm_vm_current_mem_kib "$domain")
    blob=$(kvm_hw_inspect "$domain" 2>/dev/null || true)
    kvm_heading "虚拟机配置: $domain"
    kvm_kv "系统:" "$(kvm_os_label "$(kvm_hw_field "$blob" os)")"
    kvm_kv "CPU:" "${cpu:-?}" value
    kvm_kv "内存:" "$(kvm_format_kib "${mem:-0}")" value
    kvm_kv "固件:" "$(kvm_firmware_label "$(kvm_hw_field "$blob" firmware)")"
    kvm_kv "系统盘:" "$(kvm_hw_field "$blob" disk_target) / $(kvm_hw_field "$blob" disk_bus)"
    kvm_kv "网卡:" "$(kvm_hw_field "$blob" nic)"
    kvm_kv "显卡:" "$(kvm_hw_field "$blob" video)"
    kvm_kv "TPM:" "$([ "$(kvm_hw_field "$blob" tpm)" = 1 ] && echo 2.0 || echo 无)"
    kvm_kv "virtio-win:" "$(kvm_hw_field "$blob" virtio_iso)" path
    kvm_kv "自启:" "$(kvm_virsh dominfo "$domain" 2>/dev/null | awk '/Autostart|自动启动/ && !done { print $NF; done=1 }' || true)" onoff
    echo
    kvm_info "上网方式（NAT/桥接）仍用该机菜单 n；共享: 10/11；开关机自启: a"
}

kvm_hw_define_firmware() {
    local domain="$1" mode="$2"
    local loader="" tmpl="" nvram="" found=""
    if [ "$mode" != "bios" ]; then
        kvm_require_ovmf "$mode"
        found=$(kvm_find_ovmf "$mode")
        loader=$(printf '%s\n' "$found" | sed -n '1p')
        tmpl=$(printf '%s\n' "$found" | sed -n '2p')
        [ -n "$tmpl" ] || tmpl="$loader"
        nvram=$(kvm_nvram_path "$domain")
        kvm_hw_apply_dump "$domain" set-firmware --mode "$mode" --loader "$loader" --nvram-template "$tmpl" --nvram "$nvram"
    else
        kvm_hw_apply_dump "$domain" set-firmware --mode bios
    fi
}

cmd_hardware() {
    local domain="$1"
    local choice blob firmware disk_bus nic video tpm virtio iso mode
    kvm_require_shutoff "$domain"
    while true; do
        blob=$(kvm_hw_inspect "$domain")
        firmware=$(kvm_hw_field "$blob" firmware)
        disk_bus=$(kvm_hw_field "$blob" disk_bus)
        nic=$(kvm_hw_field "$blob" nic)
        video=$(kvm_hw_field "$blob" video)
        tpm=$(kvm_hw_field "$blob" tpm)
        virtio=$(kvm_hw_field "$blob" virtio_iso)
        echo
        cmd_config_show "$domain"
        echo
        kvm_print_menu_1col \
            "1) 改内存" \
            "2) 改 CPU" \
            "3) 改固件" \
            "4) 改系统盘总线" \
            "5) 改网卡型号" \
            "6) 改显卡" \
            "7) TPM 2.0 开/关" \
            "8) 挂上或卸下 virtio-win.iso" \
            "h) virtio-win 帮助" \
            "q) 返回"
        echo -n "请选择: "
        kvm_read_choice choice
        case "$choice" in
            1)
                echo -n "内存 GiB: "
                read -r mode || true
                cmd_set_memory "$domain" "$mode"
                ;;
            2)
                echo -n "CPU 数量: "
                read -r mode || true
                cmd_set_cpu "$domain" "$mode"
                ;;
            3)
                echo "当前固件: $(kvm_firmware_label "$firmware")"
                kvm_print_menu_1col "1) BIOS" "2) UEFI" "3) UEFI + Secure Boot"
                echo -n "请选择: "
                kvm_read_choice mode
                case "$mode" in
                    1) mode="bios" ;;
                    2) mode="uefi" ;;
                    3) mode="uefi-sb" ;;
                    *) kvm_warn "无效选择"; continue ;;
                esac
                if [ "$firmware" = "bios" ] && [ "$mode" != "bios" ]; then
                    kvm_warn "从 BIOS 改到 UEFI 后，已经装好的系统可能要重装或修复引导。"
                    kvm_confirm "继续改固件?" || continue
                fi
                kvm_hw_define_firmware "$domain" "$mode"
                kvm_ok "固件已改为 $(kvm_firmware_label "$mode")，下次启动生效"
                ;;
            4)
                echo "当前系统盘: $disk_bus"
                kvm_print_menu_1col "1) VirtIO" "2) SATA"
                echo -n "请选择: "
                kvm_read_choice mode
                case "$mode" in
                    1) mode="virtio" ;;
                    2) mode="sata" ;;
                    *) kvm_warn "无效选择"; continue ;;
                esac
                if [ "$mode" = "virtio" ]; then
                    kvm_warn "Windows 若还没装 VirtIO 驱动，改完后可能开不了机或看不见磁盘。"
                fi
                kvm_hw_apply_dump "$domain" set-disk-bus --bus "$mode"
                kvm_ok "系统盘总线已改为 $mode，下次启动生效"
                ;;
            5)
                echo "当前网卡: $nic"
                kvm_print_menu_1col "1) virtio" "2) e1000e"
                echo -n "请选择: "
                kvm_read_choice mode
                case "$mode" in
                    1) mode="virtio" ;;
                    2) mode="e1000e" ;;
                    *) kvm_warn "无效选择"; continue ;;
                esac
                kvm_hw_apply_dump "$domain" set-nic --model "$mode"
                kvm_ok "网卡已改为 $mode，下次启动生效"
                ;;
            6)
                echo "当前显卡: $video"
                kvm_print_menu_1col "1) virtio" "2) qxl"
                echo -n "请选择: "
                kvm_read_choice mode
                case "$mode" in
                    1) mode="virtio" ;;
                    2) mode="qxl" ;;
                    *) kvm_warn "无效选择"; continue ;;
                esac
                kvm_hw_apply_dump "$domain" set-video --model "$mode"
                kvm_ok "显卡已改为 $mode，下次启动生效"
                ;;
            7)
                if [ "$tpm" = "1" ]; then
                    kvm_hw_apply_dump "$domain" set-tpm --enabled 0
                    kvm_ok "已关闭 TPM，下次启动生效"
                else
                    kvm_require_swtpm
                    kvm_hw_apply_dump "$domain" set-tpm --enabled 1
                    kvm_ok "已打开 TPM 2.0，下次启动生效"
                fi
                ;;
            8)
                if [ -n "$virtio" ]; then
                    kvm_info "当前已挂: $virtio"
                    kvm_confirm "卸下 virtio-win.iso?" || continue
                    kvm_hw_apply_dump "$domain" detach-virtio-iso
                    kvm_ok "已卸下 virtio-win.iso"
                else
                    iso=$(kvm_find_virtio_win || true)
                    echo -n "virtio-win.iso 路径${iso:+ [$iso]}: "
                    read -r mode || true
                    mode="${mode:-$iso}"
                    [ -n "$mode" ] || { kvm_virtio_win_help; continue; }
                    mode=$(kvm_realpath "$mode")
                    [ -f "$mode" ] || { kvm_warn "文件不存在: $mode"; continue; }
                    kvm_path_access_report "$mode" 0 || true
                    kvm_hw_apply_dump "$domain" attach-virtio-iso --path "$mode"
                    kvm_ok "已挂上: $mode"
                fi
                ;;
            h)
                kvm_virtio_win_help
                ;;
            ""|q|Q) return 0 ;;
            *) kvm_warn "无效选择: $choice" ;;
        esac
    done
}

cmd_set_memory() {
    local domain="$1" mem_gb="$2" mem_kib
    kvm_require_shutoff "$domain"
    [[ "$mem_gb" =~ ^[0-9]+$ ]] && [ "$mem_gb" -ge 1 ] || kvm_die "内存须为正整数 GiB"
    mem_kib=$((mem_gb * 1024 * 1024))
    local old_kib
    old_kib=$(kvm_vm_current_mem_kib "$domain")
    if [ "${old_kib:-0}" -lt "$mem_kib" ]; then
        kvm_virsh setmaxmem "$domain" "$mem_kib" --config
        kvm_virsh setmem "$domain" "$mem_kib" --config
    else
        kvm_virsh setmem "$domain" "$mem_kib" --config
        kvm_virsh setmaxmem "$domain" "$mem_kib" --config
    fi
    kvm_ok "内存已改为 ${mem_gb} GiB，下次启动生效"
}

cmd_set_cpu() {
    local domain="$1" vcpus="$2" old
    kvm_require_shutoff "$domain"
    [[ "$vcpus" =~ ^[0-9]+$ ]] && [ "$vcpus" -ge 1 ] || kvm_die "CPU 数量须为正整数"
    old=$(kvm_vm_current_cpu "$domain")
    if [ "${old:-0}" -lt "$vcpus" ]; then
        kvm_virsh setvcpus "$domain" "$vcpus" --maximum --config
        kvm_virsh setvcpus "$domain" "$vcpus" --config
    else
        kvm_virsh setvcpus "$domain" "$vcpus" --config
        kvm_virsh setvcpus "$domain" "$vcpus" --maximum --config
    fi
    kvm_ok "CPU 已改为 ${vcpus}，下次启动生效"
}

cmd_config() {
    local domain="$1"
    cmd_config_show "$domain"
    [ -t 0 ] || return 0
    if kvm_domain_is_running "$domain"; then
        kvm_warn "虚拟机正在运行。关机后才能改内存、CPU 和硬件。"
        return 0
    fi
    cmd_hardware "$domain"
}

kvm_vm_run() {
    local cmd="$1"
    local domain="$2"
    local with_view="${3:-0}"
    case "$cmd" in
        start)    cmd_start "$domain" "$with_view" ;;
        console)  cmd_console "$domain" ;;
        shutdown) cmd_shutdown "$domain" ;;
        reboot)   cmd_reboot "$domain" ;;
        destroy)  cmd_destroy "$domain" ;;
        status)   cmd_status "$domain" ;;
        *)        kvm_die "未知命令: $cmd" ;;
    esac
}

kvm_vm_interactive() {
    kvm_require_tty
    while true; do
        clear 2>/dev/null || true
        kvm_heading "电源与控制台"
        echo
        kvm_print_menu_1col \
            "1) 启动并打开界面" \
            "2) 启动" \
            "3) 打开界面（VM 已运行时）" \
            "4) 优雅关机" \
            "5) 强制关机（无系统盘时用）" \
            "6) 重启" \
            "7) 查看状态" \
            "8) 强制断电 destroy" \
            "9) 开机自启动 on/off" \
            "q) 返回上级"
        echo
        echo -n "请选择（空回车返回上级）: "
        kvm_read_choice choice
        echo

        local cmd domain autostart_mode with_view=0 force=0
        case "$choice" in
            1) cmd=start; with_view=1 ;;
            2) cmd=start ;;
            3) cmd=console ;;
            4) cmd=shutdown ;;
            5) cmd=shutdown; force=1 ;;
            6) cmd=reboot ;;
            7) cmd=status ;;
            8) cmd=destroy ;;
            9) cmd=autostart ;;
            ""|q|Q) break ;;
            *)
                kvm_warn "无效选择: $choice"
                sleep 1
                continue
                ;;
        esac

        if [ "$cmd" = "autostart" ]; then
            echo -n "自启动 on 还是 off? [on/off]: "
            read -r autostart_mode || true
            domain=$(kvm_resolve_domain "") || continue
            cmd_autostart "$domain" "$autostart_mode"
        else
            domain=$(kvm_resolve_domain "") || continue
            if [ "$cmd" = "shutdown" ] && [ "$force" -eq 1 ]; then
                cmd_shutdown "$domain" 1
            else
                kvm_vm_run "$cmd" "$domain" "$with_view"
            fi
        fi
        kvm_menu_pause || break
    done
}

main() {
    if [ $# -lt 1 ]; then
        kvm_ensure_config
        kvm_require_virsh
        kvm_vm_interactive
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

    local domain=""
    local autostart_mode=""
    local with_view=0

    case "$cmd" in
        autostart)
            [ $# -ge 1 ] || kvm_die "用法: ${VM_SCRIPT_NAME} autostart on|off [虚拟机]"
            autostart_mode="$1"
            shift
            domain=$(kvm_resolve_domain "${1:-}")
            cmd_autostart "$domain" "$autostart_mode"
            ;;
        start)
            while [ $# -gt 0 ] && [[ "$1" == -* ]]; do
                case "$1" in
                    --view|-v) with_view=1; shift ;;
                    *) kvm_die "未知选项: $1（start 支持 --view / -v）" ;;
                esac
            done
            domain=$(kvm_resolve_domain "${1:-}")
            cmd_start "$domain" "$with_view"
            ;;
        shutdown)
            local force=0
            while [ $# -gt 0 ] && [[ "$1" == -* ]]; do
                case "$1" in
                    --force|-f) force=1; shift ;;
                    *) kvm_die "未知选项: $1（shutdown 支持 --force / -f）" ;;
                esac
            done
            domain=$(kvm_resolve_domain "${1:-}")
            cmd_shutdown "$domain" "$force"
            ;;
        console|view)
            domain=$(kvm_resolve_domain "${1:-}")
            cmd_console "$domain"
            ;;
        reboot|destroy|status)
            domain=$(kvm_resolve_domain "${1:-}")
            kvm_vm_run "$cmd" "$domain"
            ;;
        config|hardware)
            domain=$(kvm_resolve_domain "${1:-}")
            cmd_config "$domain"
            ;;
        memory)
            if [ $# -ge 2 ]; then
                domain=$(kvm_resolve_domain "$1")
                cmd_set_memory "$domain" "$2"
            else
                domain=$(kvm_resolve_domain "")
                cmd_set_memory "$domain" "${1:-}"
            fi
            ;;
        cpu)
            if [ $# -ge 2 ]; then
                domain=$(kvm_resolve_domain "$1")
                cmd_set_cpu "$domain" "$2"
            else
                domain=$(kvm_resolve_domain "")
                cmd_set_cpu "$domain" "${1:-}"
            fi
            ;;
        *)
            kvm_die "未知命令: $cmd（使用 -h 查看帮助）"
            ;;
    esac
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi
