#!/bin/bash
# 交互式新建 KVM 虚拟机（存储池 / 位置 / ISO / 资源）

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=kvm_lib.sh
source "$SCRIPT_DIR/kvm_lib.sh"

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
  register [选项] <qcow2路径>
                 把已有硬盘登记成虚拟机
                 --name NAME   虚拟机名（默认用文件名）
                 --mem GiB     内存，默认 4
                 --cpu N       CPU，默认 2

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

# 生成并 define 域 XML
kvm_create_define_xml() {
    local name="$1" disk_path="$2" mem_kib="$3" vcpus="$4" iso_path="${5:-}"

    local uuid
    uuid=$(uuidgen)

    local -a boot_lines=( "<boot dev='hd'/>" )
    local cdrom_xml=""
    if [ -n "$iso_path" ]; then
        boot_lines=( "<boot dev='cdrom'/>" "<boot dev='hd'/>" )
        cdrom_xml="
    <disk type='file' device='cdrom'>
      <driver name='qemu' type='raw'/>
      <source file='${iso_path}'/>
      <target dev='sda' bus='sata'/>
      <readonly/>
    </disk>"
    fi

    local xml tmp
    tmp=$(mktemp)
    cat > "$tmp" <<EOF
<domain type='kvm'>
  <name>${name}</name>
  <uuid>${uuid}</uuid>
  <memory unit='KiB'>${mem_kib}</memory>
  <currentMemory unit='KiB'>${mem_kib}</currentMemory>
  <vcpu placement='static'>${vcpus}</vcpu>
  <os>
    <type arch='x86_64' machine='pc-q35-10.0'>hvm</type>
    $(printf '%s\n' "${boot_lines[@]}")
  </os>
  <features>
    <acpi/>
    <apic/>
    <vmport state='off'/>
  </features>
  <cpu mode='host-passthrough' check='none' migratable='on'/>
  <clock offset='utc'/>
  <on_poweroff>destroy</on_poweroff>
  <on_reboot>restart</on_reboot>
  <on_crash>destroy</on_crash>
  <devices>
    <emulator>/usr/bin/qemu-system-x86_64</emulator>
    <disk type='file' device='disk'>
      <driver name='qemu' type='qcow2'/>
      <source file='${disk_path}'/>
      <target dev='vda' bus='virtio'/>
    </disk>${cdrom_xml}
    <interface type='network'>
      <source network='default'/>
      <model type='virtio'/>
    </interface>
    <graphics type='spice' autoport='yes' listen='127.0.0.1'>
      <listen type='address' address='127.0.0.1'/>
    </graphics>
    <video>
      <model type='virtio' heads='1' primary='yes'/>
    </video>
    <channel type='unix'>
      <target type='virtio' name='org.qemu.guest_agent.0'/>
    </channel>
    <channel type='spicevmc'>
      <target type='virtio' name='com.redhat.spice.0'/>
    </channel>
    <input type='tablet' bus='usb'/>
    <input type='keyboard' bus='ps2'/>
    <memballoon model='virtio'/>
    <rng model='virtio'>
      <backend model='random'>/dev/urandom</backend>
    </rng>
  </devices>
</domain>
EOF

    local out rc=0
    if out=$(kvm_virsh define "$tmp" 2>&1); then
        kvm_ok "$out"
    else
        rc=$?
        rm -f "$tmp"
        echo "$out" >&2
        return "$rc"
    fi
    rm -f "$tmp"
    return 0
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
    [[ "$mem_gb" =~ ^[0-9]+$ ]] && [ "$mem_gb" -ge 1 ] || kvm_die "内存须为正整数 GiB"
    [[ "$vcpus" =~ ^[0-9]+$ ]] && [ "$vcpus" -ge 1 ] || kvm_die "CPU 数量须为正整数"
    kvm_pool_ensure_active "$pool"
    pool_dir=$(kvm_pool_path "$pool")
    [ -n "$pool_dir" ] || kvm_die "读不到存储池目录: $pool"
    disk_path="${pool_dir}/${vm_name}.qcow2"
    [ ! -e "$disk_path" ] || kvm_die "磁盘文件已存在: $disk_path"
    command -v qemu-img >/dev/null 2>&1 || kvm_die "需要 qemu-img：sudo apt install qemu-utils"

    if [ -n "$import_src" ]; then
        [ -f "$import_src" ] || kvm_die "导入文件不存在: $import_src"
        kvm_info "导入磁盘…"
        qemu-img convert -O qcow2 "$import_src" "$disk_path"
    else
        [[ "$disk_gb" =~ ^[0-9]+$ ]] && [ "$disk_gb" -ge 1 ] || kvm_die "磁盘大小须为正整数 GiB"
        kvm_info "创建磁盘: $disk_path (${disk_gb}G)"
        qemu-img create -f qcow2 "$disk_path" "${disk_gb}G"
    fi
    kvm_disk_fix_permissions "$disk_path"

    mem_kib=$((mem_gb * 1024 * 1024))
    kvm_info "注册虚拟机…"
    if ! kvm_create_define_xml "$vm_name" "$disk_path" "$mem_kib" "$vcpus" "$iso_path"; then
        kvm_die "磁盘文件已创建，但没有注册成功: $disk_path"
    fi
    kvm_domain_exists "$vm_name" || kvm_die "注册后找不到虚拟机: $vm_name"
    printf '%s\n' "$vm_name"
}

kvm_register_require_qcow2() {
    local disk="$1" fmt
    [ -f "$disk" ] || kvm_die "磁盘不存在: $disk"
    command -v qemu-img >/dev/null 2>&1 || kvm_die "需要 qemu-img：sudo apt install qemu-utils"
    fmt=$(qemu-img info "$disk" 2>/dev/null | awk -F': ' '/^file format:/{print $2; exit}')
    [ "$fmt" = "qcow2" ] || kvm_die "需要 qcow2 磁盘，当前是 ${fmt:-未知}: $disk"
    if qemu-img info "$disk" | grep -q '^backing file:'; then
        kvm_die "存在外部 backing file，请先合成完整盘再登记: $disk"
    fi
}

# 把已有 qcow2 登记成虚拟机。不复制、不改文件名。成功时打印虚拟机名。
kvm_register_existing_disk() {
    local vm_name="$1" disk_path="$2" mem_gb="$3" vcpus="$4"
    local mem_kib owner used

    kvm_require_libvirt_write
    kvm_validate_vm_name "$vm_name"
    [[ "$mem_gb" =~ ^[0-9]+$ ]] && [ "$mem_gb" -ge 1 ] || kvm_die "内存须为正整数 GiB"
    [[ "$vcpus" =~ ^[0-9]+$ ]] && [ "$vcpus" -ge 1 ] || kvm_die "CPU 数量须为正整数"
    disk_path=$(kvm_realpath "$disk_path")
    kvm_register_require_qcow2 "$disk_path"
    kvm_disk_require_native_fs "$disk_path"

    used=$(kvm_domain_using_disk "$disk_path" || true)
    if [ -n "$used" ]; then
        kvm_die "这块盘已经属于虚拟机 $used。请回列表选它打开"
    fi

    kvm_disk_fix_permissions "$disk_path"
    mem_kib=$((mem_gb * 1024 * 1024))
    kvm_info "按原路径登记: $disk_path"
    if ! kvm_create_define_xml "$vm_name" "$disk_path" "$mem_kib" "$vcpus" ""; then
        kvm_die "登记失败。磁盘文件未改动: $disk_path"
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
    local disk="" name="" mem_gb=4 vcpus=2
    while [ $# -gt 0 ]; do
        case "$1" in
            --name) name="$2"; shift 2 ;;
            --mem) mem_gb="$2"; shift 2 ;;
            --cpu) vcpus="$2"; shift 2 ;;
            -*) kvm_die "未知选项: $1" ;;
            *)
                [ -z "$disk" ] || kvm_die "多余参数: $1"
                disk="$1"
                shift
                ;;
        esac
    done
    [ -n "$disk" ] || kvm_die "请指定 qcow2 路径"
    disk=$(kvm_realpath "$disk")
    [ -n "$name" ] || name=$(kvm_register_default_name "$disk")
    kvm_register_existing_disk "$name" "$disk" "$mem_gb" "$vcpus"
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

    echo -n "内存 GiB [4]: "
    read -r mem_gb || true
    mem_gb="${mem_gb:-4}"
    echo -n "CPU 数量 [2]: "
    read -r vcpus || true
    vcpus="${vcpus:-2}"

    echo
    kvm_heading "确认登记"
    kvm_kv "名称:" "$vm_name"
    kvm_kv "磁盘:" "$disk" path
    kvm_kv "内存:" "${mem_gb} GiB" value
    kvm_kv "CPU:" "$vcpus" value
    kvm_kv "网络:" "default (NAT)" value
    kvm_kv "方式:" "原路径登记，不复制" hint
    echo
    kvm_confirm "确认登记?" || { kvm_warn "已取消"; return 0; }

    kvm_register_existing_disk "$vm_name" "$disk" "$mem_gb" "$vcpus" >/dev/null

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
        kvm_ensure_domain_networks "$vm_name"
        kvm_virsh start "$vm_name"
        if [ "$do_view" -eq 1 ]; then
            sleep 1
            kvm_open_console "$vm_name"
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
    kvm_info "向导步骤: 名称 → 安装方式 → 存储位置 → 资源 → 确认"
    echo

    # 1. 名称（已存在则显示位置并重新输入）
    local vm_name=""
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

    # 2. 创建方式
    echo
    echo "创建方式:"
    kvm_print_menu_1col \
        "1) 从光盘安装（选一个 ISO 文件，最常见）" \
        "2) 先做一块空硬盘，光盘以后再挂" \
        "3) 用已经下载好的硬盘文件（例如云镜像）"
    local mode="" iso_path="" import_src=""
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

    # 3. 存储位置
    echo
    kvm_heading "磁盘存放位置"
    kvm_info "qcow2 将保存为: <存储池目录>/${vm_name}.qcow2"
    echo
    local pool disk_path pool_dir
    pool=$(kvm_pool_pick) || return
    kvm_pool_ensure_active "$pool"
    pool_dir=$(kvm_pool_path "$pool")
    disk_path="${pool_dir}/${vm_name}.qcow2"
    if [ -e "$disk_path" ]; then
        kvm_warn "磁盘文件已存在，无法继续: $disk_path"
        return
    fi
    kvm_ok "已选存储池 [$pool]"
    kvm_kv "目录:" "$pool_dir" path
    kvm_kv "将创建:" "$disk_path" path
    echo

    # 4. 磁盘大小（导入模式可跳过或覆盖）
    local disk_gb=32
    if [ "$mode" = "3" ]; then
        kvm_info "将导入: $import_src -> $disk_path"
    else
        echo -n "磁盘大小 GiB [32]: "
        read -r disk_gb_in || true
        disk_gb="${disk_gb_in:-32}"
        if ! [[ "$disk_gb" =~ ^[0-9]+$ ]] || [ "$disk_gb" -lt 1 ]; then
            kvm_warn "磁盘大小须为正整数 GiB"
            return
        fi
    fi

    # 5. 内存 / CPU
    local mem_gb vcpus
    echo -n "内存 GiB [4]: "
    read -r mem_gb || true
    mem_gb="${mem_gb:-4}"
    echo -n "CPU 数量 [2]: "
    read -r vcpus || true
    vcpus="${vcpus:-2}"
    local mem_kib=$((mem_gb * 1024 * 1024))

    # 6. 创建后启动
    local do_start=0 do_view=0
    echo -n "创建后立即启动? [y/N]: "
    read -r ans || true
    [[ "$ans" =~ ^[Yy]$ ]] && do_start=1
    if [ "$do_start" -eq 1 ]; then
        echo -n "启动后打开 virt-viewer? [Y/n]: "
        read -r ans || true
        [[ ! "$ans" =~ ^[Nn]$ ]] && do_view=1
    fi

    # 7. 确认
    echo
    kvm_heading "确认"
    kvm_kv "名称:" "$vm_name"
    kvm_kv "存储池:" "$pool  ($pool_dir)"
    kvm_kv "磁盘:" "$disk_path" path
    [ "$mode" != "3" ] && kvm_kv "大小:" "${disk_gb} GiB" value
    [ -n "$iso_path" ] && kvm_kv "ISO:" "$iso_path" path
    [ -n "$import_src" ] && kvm_kv "导入自:" "$import_src" path
    kvm_kv "内存:" "${mem_gb} GiB" value
    kvm_kv "CPU:" "$vcpus" value
    kvm_kv "网络:" "default (NAT)" value
    echo
    kvm_confirm "确认创建?" || { kvm_warn "已取消"; return; }

    kvm_materialize_vm "$vm_name" "$pool" "$disk_gb" "$mem_gb" "$vcpus" "$iso_path" "$import_src" >/dev/null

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
        kvm_ensure_domain_networks "$vm_name"
        kvm_virsh start "$vm_name"
        if [ "$do_view" -eq 1 ]; then
            sleep 1
            kvm_open_console "$vm_name"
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
