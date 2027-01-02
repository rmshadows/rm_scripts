#!/bin/bash
# 给不写命令的办公人员用的图形窗口（zenity）。
# 只能：打开、关闭、从光盘新建、把一个文件夹共享给虚拟机。
# 快照、网桥、加硬盘、迁移、改连接，由管理员用 ./kvm.sh。
#
#   ./kvm-guide.sh
# 没有写入权限时：sudo -E ./kvm-guide.sh   （必须带上 -E，窗口才找得到桌面）

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=kvm_lib.sh
source "$SCRIPT_DIR/kvm_lib.sh"
# shellcheck source=6-kvm_create.sh
source "$SCRIPT_DIR/6-kvm_create.sh"
# shellcheck source=kvm_hw.sh
source "$SCRIPT_DIR/kvm_hw.sh"

gui_err() {
    zenity --error --title="虚拟机" --width=420 --text="$1" || true
}

gui_info() {
    zenity --info --title="虚拟机" --width=420 --text="$1" || true
}

gui_state() {
    local state="$1"
    if kvm_domain_state_is "$state" running; then
        printf '正在使用'
    elif kvm_domain_state_is "$state" "shut off"; then
        printf '已关闭'
    elif kvm_domain_state_is "$state" paused; then
        printf '已暂停'
    else
        printf '%s' "$state"
    fi
}

# 取消返回 1。没有虚拟机时弹出说明并返回 1。
gui_pick() {
    local -a args=()
    local name state
    while IFS= read -r name; do
        [ -n "$name" ] || continue
        state=$(kvm_domain_state "$name")
        args+=("$name" "$(gui_state "$state")")
    done < <(kvm_list_domains)
    if [ "${#args[@]}" -eq 0 ]; then
        gui_info "还没有虚拟机。请先选「新建」。"
        return 1
    fi
    zenity --list --title="选择虚拟机" --width=420 --height=320 \
        --text="选一台，然后点确定。" \
        --column="名称" --column="状态" \
        "${args[@]}"
}

gui_ensure_uri() {
    kvm_config_load
    if [ -n "${KVM_VIRSH_URI:-}" ]; then
        return 0
    fi
    local sys session choice uri
    sys=$(kvm_probe_uri "qemu:///system" || true)
    session=$(kvm_probe_uri "qemu:///session" || true)
    choice=$(zenity --list --title="虚拟机" --width=520 --height=280 \
        --text="这台电脑上的虚拟机放在哪个位置？一般选第一项。" \
        --column="位置" --column="情况" \
        "这台电脑上安装的" "${sys:-还没检测到}" \
        "只属于当前登录用户的" "${session:-还没检测到}") || return 1
    case "$choice" in
        这台电脑上安装的) uri="qemu:///system" ;;
        只属于当前登录用户的) uri="qemu:///session" ;;
        *) return 1 ;;
    esac
    if ! virsh -c "$uri" uri >/dev/null 2>&1; then
        gui_err "连不上。请管理员确认虚拟机服务已启动，或把你的账号加入 libvirt 组后重新登录。"
        return 1
    fi
    kvm_config_save "$uri"
}

gui_check_desktop() {
    local -a missing=()
    command -v virsh >/dev/null 2>&1 || missing+=(libvirt-clients)
    command -v qemu-img >/dev/null 2>&1 || missing+=(qemu-utils)
    if ! command -v virt-viewer >/dev/null 2>&1 && ! command -v remote-viewer >/dev/null 2>&1; then
        missing+=(virt-viewer)
    fi
    if [ "${#missing[@]}" -gt 0 ]; then
        if zenity --question --title="虚拟机" --width=460 \
            --text="还缺一些组件，装上才能打开虚拟机窗口。\n\n将执行：\nsudo apt install ${missing[*]}"; then
            sudo apt install "${missing[@]}" || gui_err "安装没有完成。请把上面的命令交给管理员。"
        fi
    fi
    if ! command -v virsh >/dev/null 2>&1; then
        gui_err "还不能管理虚拟机。请管理员装好 libvirt-clients 后再打开本窗口。"
        exit 1
    fi
    if ! systemctl is-active --quiet libvirtd 2>/dev/null; then
        if zenity --question --title="虚拟机" --width=420 \
            --text="虚拟机服务还没开。现在打开吗？"; then
            sudo systemctl enable --now libvirtd || gui_err "服务没有打开。请管理员执行：sudo systemctl enable --now libvirtd"
        fi
    fi
}

gui_prepare_net() {
    "$SCRIPT_DIR/1-kvm_net.sh" start default >/dev/null 2>&1 || true
}

gui_open() {
    local name
    name=$(gui_pick) || return 0
    [ -n "$name" ] || return 0
    gui_prepare_net
    if "$SCRIPT_DIR/3-kvm_vm.sh" start --view "$name"; then
        gui_info "「${name}」的窗口已打开。用完后点「关闭」，不要直接拔掉。"
    else
        gui_err "没能打开「${name}」。请管理员用 kvm.sh 查看。"
    fi
}

gui_close() {
    local name
    name=$(gui_pick) || return 0
    [ -n "$name" ] || return 0
    if ! kvm_domain_state_is "$(kvm_domain_state "$name")" running; then
        gui_info "「${name}」已经是关闭的。"
        return 0
    fi
    zenity --question --title="关闭虚拟机" --width=420 \
        --text="关闭「${name}」？\n请先在虚拟机里面保存文件。" || return 0
    if "$SCRIPT_DIR/3-kvm_vm.sh" shutdown "$name"; then
        gui_info "已发送关机。「${name}」可能还要几十秒才会完全关掉。"
    else
        gui_err "没能关掉「${name}」。若画面已经卡住，请管理员用 kvm.sh 强制断电。"
    fi
}

gui_create() {
    local line vm_name="" mem="" cpu="" disk="" iso="" pool="" os_id="" bus="" virtio=""
    local -a pools=() pool_args=()
    local p path err disk_path pool_dir

    os_id=$(zenity --list --title="新建虚拟机" --width=480 --height=260 \
        --text="先选要安装的系统。" \
        --column="系统" --column="说明" \
        "Linux" "默认 VirtIO，适合 Debian、Ubuntu 等" \
        "Windows 10" "默认 SATA，安装盘能直接看到硬盘" \
        "Windows 11" "UEFI、Secure Boot 和 TPM 2.0") || return 0
    case "$os_id" in
        Linux) os_id="linux" ;;
        "Windows 10") os_id="win10" ;;
        "Windows 11") os_id="win11" ;;
        *) return 0 ;;
    esac
    kvm_hw_defaults "$os_id"

    if [[ "$os_id" == win* ]]; then
        bus=$(zenity --list --title="Windows 系统盘" --width=560 --height=240 \
            --text="安装盘能不能直接看到硬盘，取决于这一项。" \
            --column="方式" --column="说明" \
            "SATA" "安装盘能直接看到硬盘，不需要额外驱动" \
            "VirtIO" "性能更好，安装时要再挂 virtio-win.iso") || return 0
        if [ "$bus" = "VirtIO" ]; then
            KVM_HW_DISK_BUS="virtio"
            virtio=$(kvm_find_virtio_win || true)
            if [ -z "$virtio" ] || ! zenity --question --title="virtio-win.iso" --width=520 \
                --text="将使用这份驱动光盘：\n${virtio}\n\n如果不是这份，点取消后另选。"; then
                zenity --info --title="virtio-win.iso" --width=560 --text="$(kvm_virtio_win_help | sed 's/\x1b\[[0-9;]*m//g')" || true
                virtio=$(zenity --file-selection --title="选择 virtio-win.iso" \
                    --file-filter="光盘镜像 (ISO) | *.iso *.ISO") || {
                    gui_err "没有选到 virtio-win.iso。可以改用 SATA，或先按说明下载。"
                    return 0
                }
            fi
            if [ ! -f "$virtio" ]; then
                gui_err "没有选到 virtio-win.iso。"
                return 0
            fi
            KVM_HW_VIRTIO_ISO="$virtio"
        else
            KVM_HW_DISK_BUS="sata"
            KVM_HW_VIRTIO_ISO=""
        fi
    fi

    while true; do
        line=$(zenity --forms --title="新建虚拟机" --width=460 \
            --text="名字用英文和数字，不要空格。\n上次填写：名字 ${vm_name:-（空）}，内存 ${mem:-$KVM_HW_MEM}，处理器 ${cpu:-$KVM_HW_CPU}，硬盘 ${disk:-$KVM_HW_DISK}。" \
            --add-entry="名字" \
            --add-entry="内存（GB）" \
            --add-entry="处理器数量" \
            --add-entry="硬盘（GB）" \
            --separator="|") || return 0
        IFS='|' read -r vm_name mem cpu disk <<<"$line"
        mem="${mem:-$KVM_HW_MEM}"
        cpu="${cpu:-$KVM_HW_CPU}"
        disk="${disk:-$KVM_HW_DISK}"
        if ! [[ "$vm_name" =~ ^[a-zA-Z0-9][a-zA-Z0-9._-]*$ ]]; then
            gui_err "名字要以英文字母或数字开头，只能含字母、数字、点、下划线和短横线。"
            continue
        fi
        if kvm_domain_exists "$vm_name"; then
            gui_err "已经有一台叫「${vm_name}」的虚拟机。请换一个名字。"
            continue
        fi
        if ! [[ "$mem" =~ ^[0-9]+$ && "$cpu" =~ ^[0-9]+$ && "$disk" =~ ^[0-9]+$ ]]; then
            gui_err "内存、处理器数量、硬盘大小都要填正整数。"
            continue
        fi
        if [ "$os_id" = "win11" ] && { [ "$mem" -lt 4 ] || [ "$cpu" -lt 2 ] || [ "$disk" -lt 64 ]; }; then
            gui_err "Windows 11 至少需要 4 GB 内存、2 个处理器、64 GB 硬盘。"
            continue
        fi
        break
    done

    while true; do
        iso=$(zenity --file-selection --title="选择安装光盘" \
            --file-filter="光盘镜像 (ISO) | *.iso *.ISO" \
            --file-filter="所有文件 | *") || return 0
        if [ -f "$iso" ]; then
            break
        fi
        gui_err "没有选到光盘文件。"
    done

    mapfile -t pools < <(kvm_pool_names)
    if [ "${#pools[@]}" -eq 0 ]; then
        gui_err "还没有存放硬盘的位置。请管理员在 kvm.sh 的磁盘菜单里先准备好。"
        return 0
    fi
    for p in "${pools[@]}"; do
        path=$(kvm_pool_path "$p")
        pool_args+=("$p" "${path:-?}")
    done
    pool=$(zenity --list --title="硬盘放在哪里" --width=560 --height=320 \
        --text="选一个位置。不确定就选空间更大的那个。" \
        --column="名称" --column="目录" \
        "${pool_args[@]}") || return 0
    [ -n "$pool" ] || return 0
    pool_dir=$(kvm_pool_path "$pool")
    disk_path="${pool_dir}/${vm_name}.qcow2"
    if [ -e "$disk_path" ]; then
        gui_err "这个位置已经有同名硬盘：\n${disk_path}\n请换名字或换存放位置后重新新建。"
        return 0
    fi

    zenity --question --title="确认新建" --width=500 \
        --text="系统：$(kvm_os_label "$os_id")\n名字：${vm_name}\n内存：${mem} GB\n处理器：${cpu}\n硬盘：${disk} GB\n系统盘：${KVM_HW_DISK_BUS}\n固件：$(kvm_firmware_label "$KVM_HW_FIRMWARE")\n光盘：${iso}\n位置：${pool}\n\n建好后会跟着这台电脑上网。" || return 0

    err=$(mktemp)
    if (
        kvm_materialize_vm "$vm_name" "$pool" "$disk" "$mem" "$cpu" "$iso" ""
    ) >"$err" 2>&1; then
        rm -f "$err"
        gui_prepare_net
        if zenity --question --title="已经建好" --width=420 \
            --text="「${vm_name}」已经建好。\n现在打开窗口，用光盘安装系统吗？"; then
            "$SCRIPT_DIR/3-kvm_vm.sh" start --view "$vm_name" || \
                gui_err "虚拟机已建好，但窗口没有打开。可以回到主窗口点「打开」。"
        fi
    else
        local msg
        msg=$(sed 's/\x1b\[[0-9;]*m//g' "$err")
        rm -f "$err"
        if [ -e "$disk_path" ] && ! kvm_domain_exists "$vm_name"; then
            msg="${msg}\n\n硬盘文件还在：\n${disk_path}"
        fi
        gui_err "$msg"
        if zenity --question --title="新建虚拟机" --width=420 \
            --text="要保留刚才填的内容，重新新建吗？"; then
            gui_create
        fi
    fi
}

gui_share() {
    local name path tag out where
    name=$(gui_pick) || return 0
    [ -n "$name" ] || return 0
    if ! kvm_domain_state_is "$(kvm_domain_state "$name")" "shut off"; then
        gui_err "「${name}」还开着。请先在主窗口里关闭它，再共享文件夹。"
        return 0
    fi
    local default_dir status_text
    default_dir=$(kvm_default_share_dir)
    kvm_ensure_share_dir "$default_dir"
    status_text=$("$SCRIPT_DIR/4-kvm_share.sh" status "$name" 2>/dev/null | sed 's/\x1b\[[0-9;]*m//g')
    if ! zenity --question --title="当前配置" --width=560 \
        --ok-label="继续设置" --cancel-label="返回" \
        --text="${status_text}\n\n先看上面有没有配过。要继续添加共享文件夹吗？"; then
        return 0
    fi
    path=$(zenity --file-selection --directory --title="选择要共享的文件夹" --filename="${default_dir}/") || return 0
    if [ ! -d "$path" ]; then
        gui_err "没有选到文件夹。"
        return 0
    fi
    tag=$(zenity --entry --title="虚拟机里的名字" --width=420 \
        --text="虚拟机里用这个名字认出该文件夹。一般保持 Share。" \
        --entry-text="Share") || return 0
    tag="${tag:-Share}"
    local kind proxy
    kind=$("$SCRIPT_DIR/4-kvm_share.sh" guest-kind "$name" 2>/dev/null || echo unknown)
    if [ "$kind" = "windows" ]; then
        where=$(zenity --entry --title="Windows 盘符" --width=420 \
            --text="Windows 里会把这个文件夹挂成一个盘。默认 Z:。" \
            --entry-text="Z:") || return 0
        where="${where:-Z:}"
        proxy=$(zenity --entry --title="下载代理" --width=460 \
            --text="下载 VirtIO 和 WinFsp 时用的代理。\n可填 10808，或 http://127.0.0.1:10808。\n空着会自动用系统代理或本机 10808。填 none 表示直连。" \
            --entry-text="") || return 0
    else
        where=$(zenity --list --title="虚拟机里挂到哪里" --width=520 --height=240 \
            --radiolist --column="" --column="位置" --column="说明" \
            TRUE "media" "默认。挂到 /media/用户名/${tag}，文件管理器侧栏能看到" \
            FALSE "mnt" "挂到 /mnt/${tag}" \
            FALSE "Z:" "如果这是 Windows，挂成 Z: 盘") || return 0
        where="${where:-media}"
        proxy=""
        if [ "$where" = "Z:" ]; then
            proxy=$(zenity --entry --title="下载代理" --width=460 \
                --text="下载 VirtIO 和 WinFsp 时用的代理。\n可填 10808。空着会自动检测。填 none 表示直连。" \
                --entry-text="") || return 0
        fi
    fi
    out=$(mktemp)
    if [ "$kind" = "windows" ] || [ "$where" = "Z:" ]; then
        if [ "${proxy:-}" = "none" ] || [ "${proxy:-}" = "NONE" ]; then
            export KVM_DOWNLOAD_PROXY="none"
        elif [ -n "${proxy:-}" ]; then
            export KVM_DOWNLOAD_PROXY="$proxy"
        else
            export KVM_DOWNLOAD_PROXY="$(kvm_resolve_download_proxy || echo none)"
        fi
        zenity --info --title="Windows 共享" --width=460 \
            --text="接下来会准备 VirtIO 和 WinFsp。\n如果本机还没有这些文件，需要下载，virtio-win.iso 比较大，请稍等。" || true
    fi
    if "$SCRIPT_DIR/4-kvm_share.sh" add "$name" "$path" "$tag" "$where" >"$out" 2>&1; then
        zenity --text-info --title="请到虚拟机里面按这些步骤设置" \
            --width=680 --height=460 --filename="$out" || true
        if zenity --question --title="虚拟机" --width=480 \
            --text="要现在启动虚拟机，并尝试自动设置共享吗？\nLinux 需要 qemu-guest-agent。\nWindows 会尽量自动安装驱动并挂上盘符；若还没有来宾工具，会提示先从光盘安装。"; then
            local -a setup_args=(setup --start)
            case "$where" in
                mnt) setup_args+=(--mnt) ;;
                media) setup_args+=(--media) ;;
                *) setup_args+=(--letter "$where") ;;
            esac
            if [ -n "${proxy:-}" ]; then
                setup_args+=(--proxy "$proxy")
            fi
            "$SCRIPT_DIR/4-kvm_share.sh" "${setup_args[@]}" "$name" >>"$out" 2>&1 || true
            zenity --text-info --title="自动配置结果" --width=680 --height=360 --filename="$out" || true
        fi
    else
        gui_err "$(sed 's/\x1b\[[0-9;]*m//g' "$out")"
    fi
    rm -f "$out"
}

gui_main() {
    local action
    while true; do
        action=$(zenity --list --title="虚拟机" --width=560 --height=380 \
            --text="日常使用选下面几项。\n快照、更换上网方式、加硬盘，请管理员打开 kvm.sh。" \
            --column="操作" --column="说明" \
            "打开" "启动虚拟机，并显示画面" \
            "关闭" "正常关机。请先在虚拟机里保存文件" \
            "新建" "用光盘安装一台新的虚拟机" \
            "共享文件夹" "把本机的一个文件夹给已关闭的虚拟机使用") || exit 0
        case "$action" in
            打开) gui_open ;;
            关闭) gui_close ;;
            新建) gui_create ;;
            共享文件夹) gui_share ;;
            *) gui_err "不认识的操作: $action" ;;
        esac
    done
}

main() {
    case "${1:-}" in
        -h|--help|help)
            sed -n '2,7p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
            exit 0
            ;;
        "") ;;
        *)
            echo "办公窗口没有子命令。直接运行 ./kvm-guide.sh" >&2
            echo "管理员功能菜单是 ./kvm.sh" >&2
            exit 1
            ;;
    esac
    if [ -z "${DISPLAY:-}" ]; then
        echo "这个窗口要在桌面里打开。" >&2
        echo "管理员请用 ./kvm.sh" >&2
        exit 1
    fi
    if ! command -v zenity >/dev/null 2>&1; then
        echo "需要 zenity 才能显示窗口：sudo apt install zenity" >&2
        echo "管理员请用 ./kvm.sh" >&2
        exit 1
    fi
    gui_check_desktop
    gui_ensure_uri || exit 1
    if ! kvm_virsh uri >/dev/null 2>&1; then
        gui_err "还是连不上虚拟机服务。请管理员检查后再打开本窗口。"
        exit 1
    fi
    gui_main
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi
