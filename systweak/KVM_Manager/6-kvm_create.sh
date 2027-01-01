#!/bin/bash
# 交互式新建 KVM 虚拟机（存储池 / 位置 / ISO / 资源）

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=kvm_lib.sh
source "$SCRIPT_DIR/kvm_lib.sh"
# shellcheck source=kvm_hw.sh
source "$SCRIPT_DIR/kvm_hw.sh"

CREATE_SCRIPT_NAME="$(basename "$0")"

usage() {
    cat <<EOF
用法: ${CREATE_SCRIPT_NAME} [选项]

交互式新建虚拟机（不依赖 virt-manager GUI）。
磁盘创建在 libvirt 存储池中（如 home 的 KVM、外置的 KVM_W）。
已有 qcow2 用 register 按原路径登记，不复制，内部快照会保留。

选项:
  -h, --help     显示帮助
  pool list      列出存储池及容量
  virtio-help    查看 virtio-win.iso 下载和用法
  register [选项] <qcow2路径>
                 把已有硬盘登记成虚拟机
                 --name NAME   虚拟机名（默认用文件名）
                 --mem GiB     内存，默认 4
                 --cpu N       CPU，默认 2
                 --os linux|win10|win11   系统类型，默认 linux

示例:
  ${CREATE_SCRIPT_NAME}              # 启动向导
  ${CREATE_SCRIPT_NAME} pool list
  ${CREATE_SCRIPT_NAME} register /media/jessie/TOSHIBA3T/KVM_W/debian13.qcow2

创建或登记后:
  sudo ./3-kvm_vm.sh start --view <名称>
  ./0-kvm_info.sh -d <名称>

EOF
}

cmd_pool_list() {
    kvm_heading "libvirt 存储池"
    echo
    kvm_virsh pool-list --all
    echo
    local p path cap avail
    printf "  "
    kvm_label "$(printf '%-12s' "池名")"
    printf "  "
    kvm_label "$(printf '%-32s' "路径")"
    printf "  "
    kvm_label "$(printf '%10s' "总容量GiB")"
    printf "  "
    kvm_label "$(printf '%10s' "可用GiB")"
    printf "\n"
    printf "  %s\n" "$(printf '%.0s-' {1..72})"
    while IFS= read -r p; do
        [ -n "$p" ] || continue
        path=$(kvm_pool_path "$p")
        cap=$(kvm_pool_capacity_gib "$p" cap)
        avail=$(kvm_pool_capacity_gib "$p" avail)
        kvm_print_pool_row "$p" "$path" "$cap" "$avail"
    done < <(kvm_pool_names)
}

kvm_validate_vm_name() {
    local name="$1"
    [[ "$name" =~ ^[a-zA-Z0-9][a-zA-Z0-9._-]*$ ]] || \
        kvm_die "VM 名称以字母数字开头，仅允许字母数字及 ._-"
    if kvm_domain_exists "$name"; then
        kvm_die "虚拟机已存在: $name"
    fi
}

kvm_hw_prepare_create() {
    local os_id="${1:-linux}"
    [ -n "${KVM_HW_OS:-}" ] || kvm_hw_defaults "$os_id"
    KVM_HW_MACHINE="${KVM_HW_MACHINE:-$(kvm_q35_machine)}"
    KVM_HW_LOADER=""
    KVM_HW_NVRAM_TEMPLATE=""
    KVM_HW_NVRAM=""
    if [ "${KVM_HW_FIRMWARE:-bios}" != "bios" ]; then
        kvm_require_ovmf "$KVM_HW_FIRMWARE"
        local found
        found=$(kvm_find_ovmf "$KVM_HW_FIRMWARE")
        KVM_HW_LOADER=$(printf '%s\n' "$found" | sed -n '1p')
        KVM_HW_NVRAM_TEMPLATE=$(printf '%s\n' "$found" | sed -n '2p')
        [ -n "$KVM_HW_NVRAM_TEMPLATE" ] || KVM_HW_NVRAM_TEMPLATE="$KVM_HW_LOADER"
    fi
    if [ "${KVM_HW_TPM:-0}" = "1" ]; then
        kvm_require_swtpm
    fi
}

# 生成并 define 域 XML。硬件取当前 KVM_HW_*。
kvm_create_define_xml() {
    local name="$1" disk_path="$2" mem_kib="$3" vcpus="$4" iso_path="${5:-}"
    local tmp
    kvm_hw_prepare_create "${KVM_HW_OS:-linux}"
    if [ "${KVM_HW_FIRMWARE:-bios}" != "bios" ]; then
        KVM_HW_NVRAM=$(kvm_nvram_path "$name")
    fi

    tmp=$(mktemp)
    local -a gen=(
        generate
        --name "$name"
        --disk "$disk_path"
        --mem-kib "$mem_kib"
        --vcpus "$vcpus"
        --machine "$KVM_HW_MACHINE"
        --os-id "${KVM_HW_OS:-linux}"
        --firmware "${KVM_HW_FIRMWARE:-bios}"
        --disk-bus "${KVM_HW_DISK_BUS:-virtio}"
        --nic "${KVM_HW_NIC:-virtio}"
        --video "${KVM_HW_VIDEO:-virtio}"
    )
    [ -n "$iso_path" ] && gen+=(--iso "$iso_path")
    [ -n "${KVM_HW_VIRTIO_ISO:-}" ] && gen+=(--virtio-iso "$KVM_HW_VIRTIO_ISO")
    [ "${KVM_HW_TPM:-0}" = "1" ] && gen+=(--tpm)
    if [ "${KVM_HW_FIRMWARE:-bios}" != "bios" ]; then
        gen+=(--loader "$KVM_HW_LOADER" --nvram-template "$KVM_HW_NVRAM_TEMPLATE" --nvram "$KVM_HW_NVRAM")
    fi
    if ! kvm_xml_py "${gen[@]}" > "$tmp"; then
        rm -f "$tmp"
        return 1
    fi

    local rc=0
    kvm_define_xml_file "$tmp" || rc=$?
    rm -f "$tmp"
    return "$rc"
}

# 按已填好的参数创建磁盘并注册。成功时打印虚拟机名。
# $1 名称  $2 存储池  $3 磁盘GiB  $4 内存GiB  $5 CPU
# $6 ISO（可空）  $7 要导入的 qcow2（可空；有则忽略磁盘大小，改为转换）
kvm_materialize_vm() {
    local vm_name="$1" pool="$2" disk_gb="$3" mem_gb="$4" vcpus="$5"
    local iso_path="${6:-}" import_src="${7:-}"
    local pool_dir disk_path mem_kib

    kvm_require_libvirt_write
    kvm_validate_vm_name "$vm_name"
    [[ "$mem_gb" =~ ^[0-9]+$ ]] && [ "$mem_gb" -ge 1 ] || { kvm_warn "内存须为正整数 GiB"; return 1; }
    [[ "$vcpus" =~ ^[0-9]+$ ]] && [ "$vcpus" -ge 1 ] || { kvm_warn "CPU 数量须为正整数"; return 1; }
    kvm_pool_ensure_active "$pool"
    pool_dir=$(kvm_pool_path "$pool")
    [ -n "$pool_dir" ] || { kvm_warn "读不到存储池目录: $pool"; return 1; }
    disk_path="${pool_dir}/${vm_name}.qcow2"
    [ ! -e "$disk_path" ] || { kvm_warn "磁盘文件已存在: $disk_path"; return 1; }
    command -v qemu-img >/dev/null 2>&1 || kvm_die "需要 qemu-img：sudo apt install qemu-utils"

    if [ -n "$import_src" ]; then
        [ -f "$import_src" ] || { kvm_warn "导入文件不存在: $import_src"; return 1; }
        kvm_info "导入磁盘…"
        qemu-img convert -O qcow2 "$import_src" "$disk_path"
    else
        [[ "$disk_gb" =~ ^[0-9]+$ ]] && [ "$disk_gb" -ge 1 ] || { kvm_warn "磁盘大小须为正整数 GiB"; return 1; }
        kvm_info "创建磁盘: $disk_path (${disk_gb}G)"
        qemu-img create -f qcow2 "$disk_path" "${disk_gb}G"
    fi
    kvm_disk_fix_permissions "$disk_path"
    if ! kvm_path_access_report "$disk_path" 1; then
        kvm_warn "磁盘已经建好，但 libvirt-qemu 现在还访问不到。启动前需要按上面的命令授权。"
    fi
    [ -n "$iso_path" ] && kvm_path_access_report "$iso_path" 0 || true
    [ -n "${KVM_HW_VIRTIO_ISO:-}" ] && kvm_path_access_report "$KVM_HW_VIRTIO_ISO" 0 || true

    mem_kib=$((mem_gb * 1024 * 1024))
    kvm_info "注册虚拟机…"
    if ! kvm_create_define_xml "$vm_name" "$disk_path" "$mem_kib" "$vcpus" "$iso_path"; then
        kvm_warn "磁盘文件已创建，但没有注册成功: $disk_path"
        return 1
    fi
    kvm_domain_exists "$vm_name" || {
        kvm_warn "注册后找不到虚拟机: $vm_name。磁盘还在: $disk_path"
        return 1
    }
    printf '%s\n' "$vm_name"
}

kvm_register_require_qcow2() {
    local disk="$1" fmt
    [ -f "$disk" ] || { kvm_warn "磁盘不存在: $disk"; return 1; }
    command -v qemu-img >/dev/null 2>&1 || kvm_die "需要 qemu-img：sudo apt install qemu-utils"
    fmt=$(qemu-img info "$disk" 2>/dev/null | awk -F': ' '/^file format:/{print $2; exit}')
    [ "$fmt" = "qcow2" ] || { kvm_warn "需要 qcow2 磁盘，当前是 ${fmt:-未知}: $disk"; return 1; }
    if qemu-img info "$disk" | grep -q '^backing file:'; then
        kvm_warn "存在外部 backing file，请先合成完整盘再登记: $disk"
        return 1
    fi
}

# 把已有 qcow2 登记成虚拟机。不复制、不改文件名。成功时打印虚拟机名。
kvm_register_existing_disk() {
    local vm_name="$1" disk_path="$2" mem_gb="$3" vcpus="$4"
    local mem_kib owner used

    kvm_require_libvirt_write
    kvm_validate_vm_name "$vm_name"
    [[ "$mem_gb" =~ ^[0-9]+$ ]] && [ "$mem_gb" -ge 1 ] || { kvm_warn "内存须为正整数 GiB"; return 1; }
    [[ "$vcpus" =~ ^[0-9]+$ ]] && [ "$vcpus" -ge 1 ] || { kvm_warn "CPU 数量须为正整数"; return 1; }
    disk_path=$(kvm_realpath "$disk_path")
    kvm_register_require_qcow2 "$disk_path"
    kvm_disk_require_native_fs "$disk_path"

    used=$(kvm_domain_using_disk "$disk_path" || true)
    if [ -n "$used" ]; then
        kvm_warn "这块盘已经属于虚拟机 $used。请回列表选它打开"
        return 1
    fi

    kvm_disk_fix_permissions "$disk_path"
    kvm_path_access_report "$disk_path" 1 || kvm_warn "这块盘现在可能还不能启动，先按上面的命令授权。"
    mem_kib=$((mem_gb * 1024 * 1024))
    kvm_info "按原路径登记: $disk_path"
    if ! kvm_create_define_xml "$vm_name" "$disk_path" "$mem_kib" "$vcpus" ""; then
        kvm_warn "登记失败。磁盘文件未改动: $disk_path"
        return 1
    fi
    kvm_domain_exists "$vm_name" || kvm_die "登记后找不到虚拟机: $vm_name"
    owner=$(stat -c '%U:%G %a' "$disk_path" 2>/dev/null || true)
    [ -n "$owner" ] && kvm_info "磁盘权限: $owner"
    printf '%s\n' "$vm_name"
}

kvm_register_default_name() {
    local disk="$1" base
    base=$(basename "$disk")
    base="${base%.qcow2}"
    printf '%s\n' "$base"
}

cmd_register() {
    local disk="" name="" mem_gb="" vcpus="" os_id="linux"
    while [ $# -gt 0 ]; do
        case "$1" in
            --name) name="$2"; shift 2 ;;
            --mem) mem_gb="$2"; shift 2 ;;
            --cpu) vcpus="$2"; shift 2 ;;
            --os) os_id="$2"; shift 2 ;;
            -*) kvm_die "未知选项: $1" ;;
            *)
                [ -z "$disk" ] || kvm_die "多余参数: $1"
                disk="$1"
                shift
                ;;
        esac
    done
    case "$os_id" in
        linux|win10|win11) ;;
        *) kvm_die "系统类型只能是 linux、win10 或 win11" ;;
    esac
    kvm_hw_defaults "$os_id"
    mem_gb="${mem_gb:-$KVM_HW_MEM}"
    vcpus="${vcpus:-$KVM_HW_CPU}"
    [ -n "$disk" ] || kvm_die "请指定 qcow2 路径"
    disk=$(kvm_realpath "$disk")
    [ -n "$name" ] || name=$(kvm_register_default_name "$disk")
    kvm_register_existing_disk "$name" "$disk" "$mem_gb" "$vcpus"
}

kvm_wizard_summary() {
    local text=""
    [ -n "${1:-}" ] && text+="  系统: $1"$'\n'
    [ -n "${2:-}" ] && text+="  名称: $2"$'\n'
    [ -n "${3:-}" ] && text+="  方式: $3"$'\n'
    [ -n "${4:-}" ] && text+="  存储池: $4"$'\n'
    printf '%s' "$text"
}

kvm_ask_windows_disk() {
    local os_id="$1"
    local bus iso choice
    echo
    kvm_heading "Windows 系统盘"
    kvm_print_menu_1col \
        "1) SATA。安装盘能直接看到硬盘，不需要额外驱动" \
        "2) VirtIO。性能更好，安装时要挂 virtio-win.iso" \
        "h) 查看 virtio-win 下载和用法"
    while true; do
        echo -n "请选择 [1/2/h]（默认 1）: "
        kvm_read_choice choice
        choice="${choice:-1}"
        case "$choice" in
            h)
                echo
                kvm_virtio_win_help
                echo
                ;;
            1)
                KVM_HW_DISK_BUS="sata"
                KVM_HW_VIRTIO_ISO=""
                return 0
                ;;
            2)
                KVM_HW_DISK_BUS="virtio"
                iso=$(kvm_find_virtio_win || true)
                if [ -n "$iso" ]; then
                    echo -n "virtio-win.iso [$iso]: "
                    read -r choice || true
                    iso="${choice:-$iso}"
                else
                    echo
                    kvm_warn "还没有找到 virtio-win.iso"
                    kvm_virtio_win_help
                    echo
                    echo -n "本地 virtio-win.iso 路径（空回车改回 SATA）: "
                    read -r iso || true
                    if [ -z "$iso" ]; then
                        kvm_info "已改用 SATA"
                        KVM_HW_DISK_BUS="sata"
                        KVM_HW_VIRTIO_ISO=""
                        return 0
                    fi
                fi
                iso=$(kvm_realpath "$iso")
                if [ ! -f "$iso" ]; then
                    kvm_warn "文件不存在: $iso"
                    continue
                fi
                KVM_HW_VIRTIO_ISO="$iso"
                return 0
                ;;
            *)
                kvm_warn "无效选择: ${choice:-（空）}"
                ;;
        esac
    done
}

kvm_ask_win10_firmware() {
    local choice
    echo
    kvm_print_menu_1col \
        "1) BIOS（默认）" \
        "2) UEFI" \
        "3) UEFI + Secure Boot"
    echo -n "固件 [1]: "
    kvm_read_choice choice
    case "${choice:-1}" in
        2) KVM_HW_FIRMWARE="uefi" ;;
        3) KVM_HW_FIRMWARE="uefi-sb" ;;
        *) KVM_HW_FIRMWARE="bios" ;;
    esac
}

kvm_pick_os_or_abort() {
    local os_id=""
    while true; do
        if os_id=$(kvm_pick_os); then
            printf '%s\n' "$os_id"
            return 0
        fi
        kvm_warn "已取消选择系统"
        return 1
    done
}

wizard_register() {
    local -a disks=()
    local disk="" choice vm_name mem_gb vcpus i size do_start=0 do_view=0 used

    [ -t 0 ] || kvm_die "请在本机终端交互运行: ${CREATE_SCRIPT_NAME} register"
    kvm_require_libvirt_write

    kvm_heading "登记已有硬盘"
    echo
    kvm_info "直接使用这块 qcow2，不复制。原来的内部快照会保留。"
    echo
    local os_id
    os_id=$(kvm_pick_os_or_abort) || return 0
    kvm_hw_defaults "$os_id"
    kvm_ok "系统: $(kvm_os_label "$os_id")"
    if [[ "$os_id" == win* ]]; then
        [ "$os_id" = "win10" ] && kvm_ask_win10_firmware
        kvm_ask_windows_disk "$os_id"
    fi
    echo

    mapfile -t disks < <(kvm_list_unregistered_qcow2)
    if [ "${#disks[@]}" -gt 0 ]; then
        kvm_warn "存储池里尚未登记的硬盘:"
        i=1
        for disk in "${disks[@]}"; do
            size=$(du -h "$disk" 2>/dev/null | awk '{print $1}')
            printf "  %s) " "$(kvm_idx "$(printf '%2d' "$i")")"
            kvm_name "$(printf '%-22s' "$(basename "$disk")")"
            printf "  "
            kvm_paint "$_C_GREEN" "$(printf '%5s' "${size:-?}")"
            printf "  "
            kvm_path "$disk"
            printf "\n"
            ((i++)) || true
        done
        echo
        echo -n "选序号，或输入完整路径（空回车取消）: "
        kvm_read_choice choice
        if [ -z "$choice" ]; then
            kvm_warn "已取消"
            return 0
        fi
        if [[ "$choice" =~ ^[0-9]+$ ]] && [ "$choice" -ge 1 ] && [ "$choice" -le "${#disks[@]}" ]; then
            disk="${disks[$((choice - 1))]}"
        else
            disk="$choice"
        fi
    else
        echo -n "qcow2 路径（空回车取消）: "
        read -r disk || true
        if [ -z "$disk" ]; then
            kvm_warn "已取消"
            return 0
        fi
    fi

    disk=$(kvm_realpath "$disk")
    if [ ! -f "$disk" ]; then
        kvm_warn "文件不存在: $disk"
        return 1
    fi

    used=$(kvm_domain_using_disk "$disk" || true)
    if [ -n "$used" ]; then
        kvm_ok "这块盘已经是虚拟机 $used"
        kvm_info "回首页选 $used，再按 1 打开"
        return 0
    fi

    kvm_register_require_qcow2 "$disk"

    vm_name=$(kvm_register_default_name "$disk")
    while true; do
        echo -n "虚拟机名称 [$vm_name]: "
        kvm_read_choice choice
        choice="${choice:-$vm_name}"
        if ! [[ "$choice" =~ ^[a-zA-Z0-9][a-zA-Z0-9._-]*$ ]]; then
            kvm_warn "名称须以字母数字开头，仅允许字母数字及 ._-"
            continue
        fi
        if kvm_domain_exists "$choice"; then
            kvm_warn "名称已被占用: $choice"
            kvm_print_domain_location "$choice"
            continue
        fi
        vm_name="$choice"
        break
    done

    local mem_default="${KVM_HW_MEM:-4}" cpu_default="${KVM_HW_CPU:-2}"
    while true; do
        echo -n "内存 GiB [$mem_default]: "
        read -r mem_gb || true
        mem_gb="${mem_gb:-$mem_default}"
        if [[ "$mem_gb" =~ ^[0-9]+$ ]] && [ "$mem_gb" -ge 1 ]; then
            if [ "$os_id" = "win11" ] && [ "$mem_gb" -lt 4 ]; then
                kvm_warn "Windows 11 至少需要 4 GiB 内存"
                continue
            fi
            break
        fi
        kvm_warn "内存须为正整数 GiB"
    done
    while true; do
        echo -n "CPU 数量 [$cpu_default]: "
        read -r vcpus || true
        vcpus="${vcpus:-$cpu_default}"
        if [[ "$vcpus" =~ ^[0-9]+$ ]] && [ "$vcpus" -ge 1 ]; then
            if [ "$os_id" = "win11" ] && [ "$vcpus" -lt 2 ]; then
                kvm_warn "Windows 11 至少需要 2 个 CPU"
                continue
            fi
            break
        fi
        kvm_warn "CPU 数量须为正整数"
    done

    echo
    kvm_heading "确认登记"
    kvm_kv "系统:" "$(kvm_os_label "$os_id")"
    kvm_kv "名称:" "$vm_name"
    kvm_kv "磁盘:" "$disk" path
    kvm_kv "固件:" "$(kvm_firmware_label "$KVM_HW_FIRMWARE")"
    kvm_kv "磁盘总线:" "$KVM_HW_DISK_BUS"
    kvm_kv "内存:" "${mem_gb} GiB" value
    kvm_kv "CPU:" "$vcpus" value
    kvm_kv "网络:" "default (NAT)" value
    kvm_kv "方式:" "原路径登记，不复制" hint
    echo
    kvm_confirm "确认登记?" || { kvm_warn "已取消"; return 0; }

    while true; do
        if kvm_register_existing_disk "$vm_name" "$disk" "$mem_gb" "$vcpus" >/dev/null; then
            break
        fi
        kvm_wizard_keep_or_abort "$(kvm_wizard_summary "$(kvm_os_label "$os_id")" "$vm_name" "登记" "")" || return 1
    done

    echo
    kvm_ok "已登记: $vm_name"
    kvm_print_domain_location "$vm_name"
    echo
    echo -n "现在打开这台虚拟机? [Y/n]: "
    kvm_read_choice choice
    if [[ ! "$choice" =~ ^[Nn]$ ]]; then
        do_start=1
        echo -n "启动后打开 virt-viewer? [Y/n]: "
        kvm_read_choice choice
        [[ ! "$choice" =~ ^[Nn]$ ]] && do_view=1
    fi
    if [ "$do_start" -eq 1 ]; then
        if [ "$do_view" -eq 1 ]; then
            "$SCRIPT_DIR/3-kvm_vm.sh" start --view "$vm_name"
        else
            "$SCRIPT_DIR/3-kvm_vm.sh" start "$vm_name"
        fi
    else
        kvm_info "稍后打开: sudo kvm-manager → 选 $vm_name → 1"
    fi
}

wizard_create() {
    [ -t 0 ] || kvm_die "请在本机终端交互运行: ${CREATE_SCRIPT_NAME}"
    kvm_require_libvirt_write

    kvm_heading "新建 KVM 虚拟机"
    echo
    kvm_info "向导步骤: 系统 → 名称 → 安装方式 → 存储位置 → 资源 → 确认"
    echo

    local os_id="" vm_name="" mode="" iso_path="" import_src=""
    local pool="" disk_path="" pool_dir="" disk_gb="" mem_gb="" vcpus=""
    local do_start=0 do_view=0 ans="" disk_gb_in=""

    os_id=$(kvm_pick_os_or_abort) || return 0
    kvm_hw_defaults "$os_id"
    kvm_ok "系统: $(kvm_os_label "$os_id")"
    if [[ "$os_id" == win* ]]; then
        [ "$os_id" = "win10" ] && kvm_ask_win10_firmware
        kvm_ask_windows_disk "$os_id"
    fi

    while true; do
        echo -n "虚拟机名称（如 my-debian）: "
        read -r vm_name || true
        if [ -z "$vm_name" ]; then
            kvm_warn "名称不能为空"
            continue
        fi
        if ! [[ "$vm_name" =~ ^[a-zA-Z0-9][a-zA-Z0-9._-]*$ ]]; then
            kvm_warn "名称须以字母数字开头，仅允许字母数字及 ._-"
            continue
        fi
        if kvm_domain_exists "$vm_name"; then
            kvm_warn "名称已被占用: $vm_name（不会覆盖，请换名）"
            kvm_print_domain_location "$vm_name"
            echo
            continue
        fi
        break
    done

    echo
    echo "创建方式:"
    kvm_print_menu_1col \
        "1) 从光盘安装（选一个 ISO 文件，最常见）" \
        "2) 先做一块空硬盘，光盘以后再挂" \
        "3) 用已经下载好的硬盘文件（例如云镜像）"
    while true; do
        echo -n "请选择 [1/2/3]: "
        kvm_read_choice mode
        case "$mode" in
            1)
                echo -n "ISO 路径: "
                read -r iso_path || true
                if [ -f "$iso_path" ]; then
                    break
                fi
                kvm_warn "ISO 不存在: ${iso_path:-（空）}"
                ;;
            2)
                iso_path=""
                import_src=""
                break
                ;;
            3)
                echo -n "qcow2 源文件路径: "
                read -r import_src || true
                if [ -f "$import_src" ]; then
                    break
                fi
                kvm_warn "文件不存在: ${import_src:-（空）}"
                ;;
            *)
                kvm_warn "无效选择: ${mode:-（空）}"
                ;;
        esac
    done

    echo
    kvm_heading "磁盘存放位置"
    kvm_info "qcow2 将保存为: <存储池目录>/${vm_name}.qcow2"
    echo
    while true; do
        if ! pool=$(kvm_pool_pick); then
            kvm_wizard_keep_or_abort "$(kvm_wizard_summary "$(kvm_os_label "$os_id")" "$vm_name" "$mode" "")" || return 1
            continue
        fi
        kvm_pool_ensure_active "$pool"
        pool_dir=$(kvm_pool_path "$pool")
        disk_path="${pool_dir}/${vm_name}.qcow2"
        if [ -e "$disk_path" ]; then
            kvm_warn "磁盘文件已存在: $disk_path"
            kvm_wizard_keep_or_abort "$(kvm_wizard_summary "$(kvm_os_label "$os_id")" "$vm_name" "$mode" "$pool")" || return 1
            continue
        fi
        break
    done
    kvm_ok "已选存储池 [$pool]"
    kvm_kv "目录:" "$pool_dir" path
    kvm_kv "将创建:" "$disk_path" path
    echo

    disk_gb="${KVM_HW_DISK:-32}"
    if [ "$mode" = "3" ]; then
        kvm_info "将导入: $import_src -> $disk_path"
    else
        while true; do
            echo -n "磁盘大小 GiB [$disk_gb]: "
            read -r disk_gb_in || true
            disk_gb_in="${disk_gb_in:-$disk_gb}"
            if [[ "$disk_gb_in" =~ ^[0-9]+$ ]] && [ "$disk_gb_in" -ge 1 ]; then
                if [ "$os_id" = "win11" ] && [ "$disk_gb_in" -lt 64 ]; then
                    kvm_warn "Windows 11 至少需要 64 GiB 磁盘"
                    continue
                fi
                disk_gb="$disk_gb_in"
                break
            fi
            kvm_warn "磁盘大小须为正整数 GiB"
        done
    fi

    while true; do
        echo -n "内存 GiB [${KVM_HW_MEM}]: "
        read -r mem_gb || true
        mem_gb="${mem_gb:-$KVM_HW_MEM}"
        if [[ "$mem_gb" =~ ^[0-9]+$ ]] && [ "$mem_gb" -ge 1 ]; then
            if [ "$os_id" = "win11" ] && [ "$mem_gb" -lt 4 ]; then
                kvm_warn "Windows 11 至少需要 4 GiB 内存"
                continue
            fi
            break
        fi
        kvm_warn "内存须为正整数 GiB"
    done
    while true; do
        echo -n "CPU 数量 [${KVM_HW_CPU}]: "
        read -r vcpus || true
        vcpus="${vcpus:-$KVM_HW_CPU}"
        if [[ "$vcpus" =~ ^[0-9]+$ ]] && [ "$vcpus" -ge 1 ]; then
            if [ "$os_id" = "win11" ] && [ "$vcpus" -lt 2 ]; then
                kvm_warn "Windows 11 至少需要 2 个 CPU"
                continue
            fi
            break
        fi
        kvm_warn "CPU 数量须为正整数"
    done

    echo -n "创建后立即启动? [y/N]: "
    read -r ans || true
    [[ "$ans" =~ ^[Yy]$ ]] && do_start=1
    if [ "$do_start" -eq 1 ]; then
        echo -n "启动后打开 virt-viewer? [Y/n]: "
        read -r ans || true
        [[ ! "$ans" =~ ^[Nn]$ ]] && do_view=1
    fi

    echo
    kvm_heading "确认"
    kvm_kv "系统:" "$(kvm_os_label "$os_id")"
    kvm_kv "名称:" "$vm_name"
    kvm_kv "存储池:" "$pool  ($pool_dir)"
    kvm_kv "磁盘:" "$disk_path" path
    [ "$mode" != "3" ] && kvm_kv "大小:" "${disk_gb} GiB" value
    [ -n "$iso_path" ] && kvm_kv "ISO:" "$iso_path" path
    [ -n "$import_src" ] && kvm_kv "导入自:" "$import_src" path
    kvm_kv "固件:" "$(kvm_firmware_label "$KVM_HW_FIRMWARE")"
    kvm_kv "磁盘总线:" "$KVM_HW_DISK_BUS"
    kvm_kv "网卡:" "$KVM_HW_NIC"
    kvm_kv "显卡:" "$KVM_HW_VIDEO"
    kvm_kv "TPM:" "$([ "${KVM_HW_TPM}" = 1 ] && echo 2.0 || echo 无)"
    [ -n "${KVM_HW_VIRTIO_ISO:-}" ] && kvm_kv "virtio-win:" "$KVM_HW_VIRTIO_ISO" path
    kvm_kv "内存:" "${mem_gb} GiB" value
    kvm_kv "CPU:" "$vcpus" value
    kvm_kv "网络:" "default (NAT)" value
    echo
    while true; do
        kvm_confirm "确认创建?" || { kvm_warn "已取消"; return; }
        if kvm_materialize_vm "$vm_name" "$pool" "$disk_gb" "$mem_gb" "$vcpus" "$iso_path" "$import_src" >/dev/null; then
            break
        fi
        if [ -e "$disk_path" ] && ! kvm_domain_exists "$vm_name"; then
            kvm_warn "磁盘文件还在: $disk_path"
        fi
        kvm_wizard_keep_or_abort "$(kvm_wizard_summary "$(kvm_os_label "$os_id")" "$vm_name" "$mode" "$pool")" || return 1
    done

    echo
    kvm_heading "创建完成"
    kvm_ok "虚拟机: $vm_name"
    kvm_print_domain_location "$vm_name"
    echo
    kvm_info "查看列表: sudo kvm-manager"
    kvm_info "查看详情: ./0-kvm_info.sh -d $vm_name"
    kvm_info "启动安装: sudo kvm-manager → 选 $vm_name → 1) 打开虚拟机"

    if [ "$do_start" -eq 1 ]; then
        echo
        if [ "$do_view" -eq 1 ]; then
            "$SCRIPT_DIR/3-kvm_vm.sh" start --view "$vm_name"
        else
            "$SCRIPT_DIR/3-kvm_vm.sh" start "$vm_name"
        fi
    fi
}

menu_interactive() {
    kvm_require_tty
    while true; do
        clear 2>/dev/null || true
        kvm_heading "新建虚拟机"
        echo
        kvm_print_menu_1col \
            "1) 启动创建向导" \
            "2) 查看存储池容量" \
            "3) 登记已有硬盘（其他路径的 qcow2）" \
            "h) virtio-win 下载和用法" \
            "q) 返回上级"
        echo
        echo -n "请选择（空回车返回上级）: "
        kvm_read_choice choice
        echo

        case "$choice" in
            1)
                wizard_create || true
                kvm_menu_pause || break
                ;;
            2)
                cmd_pool_list
                kvm_menu_pause || break
                ;;
            3)
                wizard_register || true
                kvm_menu_pause || break
                ;;
            h)
                kvm_virtio_win_help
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
    case "${1:-}" in
        -h|--help|help)
            usage
            exit 0
            ;;
        virtio-help|virtio)
            kvm_virtio_win_help
            ;;
        pool)
            shift
            kvm_ensure_config
            kvm_require_virsh
            case "${1:-list}" in
                list) cmd_pool_list ;;
                *) kvm_die "用法: ${CREATE_SCRIPT_NAME} pool list" ;;
            esac
            ;;
        register)
            shift
            kvm_ensure_config
            kvm_require_virsh
            if [ $# -eq 0 ] && [ -t 0 ]; then
                wizard_register
            else
                cmd_register "$@"
            fi
            ;;
        wizard)
            kvm_ensure_config
            kvm_require_virsh
            wizard_create
            ;;
        "")
            kvm_ensure_config
            kvm_require_virsh
            menu_interactive
            ;;
        *)
            usage
            kvm_die "未知参数: $1"
            ;;
    esac
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi
