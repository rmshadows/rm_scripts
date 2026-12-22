#!/bin/bash
# 在 Linux 上打开 Windows 的 VHD。
#
#   sudo ./vhd.sh
#   sudo ./vhd.sh /path/to/disk.vhd
#   sudo ./vhd.sh /path/to/disk.vhd /挂载位置
#   sudo ./vhd.sh umount
#   ./vhd.sh status

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
# shellcheck source=vhd_lib.sh
source "$SCRIPT_DIR/vhd_lib.sh"

VHD_CLI_PATH=""
VHD_CLI_MOUNT=""

vhd_pause() {
    echo
    echo -n "回车返回: "
    read -r _ || true
}

vhd_menu() {
    local choice
    while true; do
        clear 2>/dev/null || true
        vhd_info "VHD 管理"
        echo
        vhd_print_status
        echo
        printf '  %s 挂载\n' "$(vhd_paint "$_C_CYAN" "1)")"
        printf '  %s 只读挂载\n' "$(vhd_paint "$_C_CYAN" "2)")"
        printf '  %s 只接入，用文件管理器解锁\n' "$(vhd_paint "$_C_CYAN" "3)")"
        printf '  %s 卸载\n' "$(vhd_paint "$_C_CYAN" "4)")"
        printf '  %s 打开文件夹\n' "$(vhd_paint "$_C_CYAN" "5)")"
        printf '  %s 更换文件\n' "$(vhd_paint "$_C_CYAN" "6)")"
        printf '  %s 退出\n' "$(vhd_paint "$_C_CYAN" "q)")"
        echo
        echo -n "选操作序号: "
        vhd_read_choice choice
        echo
        case "$choice" in
            1)
                vhd_ensure_file && vhd_mount 0 || true
                vhd_pause
                ;;
            2)
                vhd_ensure_file && vhd_mount 1 || true
                vhd_pause
                ;;
            3)
                vhd_ensure_file && vhd_attach 0 || true
                vhd_pause
                ;;
            4)
                vhd_umount || true
                vhd_pause
                ;;
            5)
                vhd_open_attached || true
                vhd_pause
                ;;
            6)
                vhd_choose_file || true
                vhd_pause
                ;;
            q|quit|exit)
                exit 0
                ;;
            "")
                ;;
            *)
                vhd_warn "无效选择: $choice"
                vhd_pause
                ;;
        esac
    done
}

usage() {
    cat <<'EOF'
在 Linux 上打开 Windows VHD，包括里面的 BitLocker 分区。

用法:
  sudo ./vhd.sh                         菜单。先列出脚本旁边的 .vhd
  sudo ./vhd.sh 磁盘.vhd                挂载，目录默认 /media/用户/卷标
  sudo ./vhd.sh 磁盘.vhd /挂载位置      挂载到指定目录
  sudo ./vhd.sh 磁盘.vhd --ro           只读挂载
  sudo ./vhd.sh attach                  只接入，BitLocker 留给文件管理器解锁
  sudo ./vhd.sh umount                  卸载
  ./vhd.sh status                       查看状态

把 vhd.sh 和 vhd_lib.sh 放到 VHD 同一目录即可。没给路径时先找同目录的 .vhd，找不到才读 vhd.conf。
配置文件可以没有。密码每次输入，不写进文件。
EOF
}

# 从参数里取出 --ro、VHD 路径和可选挂载位置。
vhd_choose_file() {
    local -a local_vhds=()
    local choice="" new_path=""
    mapfile -t local_vhds < <(vhd_list_local)
    if [[ ${#local_vhds[@]} -gt 0 ]]; then
        echo "同目录有多个 VHD，先选文件:"
        local i=1
        for new_path in "${local_vhds[@]}"; do
            printf '  %s) %s\n' "$i" "$(basename "$new_path")"
            i=$((i + 1))
        done
        echo "  0) 输入其他路径"
        echo -n "选文件序号: "
        vhd_read_choice choice
        if [[ "$choice" =~ ^[0-9]+$ ]] && (( choice >= 1 && choice <= ${#local_vhds[@]} )); then
            VHD_CLI_PATH="${local_vhds[$((choice - 1))]}"
            vhd_ok "已选择 $(basename "$VHD_CLI_PATH")"
            return 0
        fi
        if [[ "$choice" != 0 ]]; then
            vhd_fail "无效选择: $choice"
            return 1
        fi
    fi
    echo -n "VHD 路径: "
    vhd_read_line new_path
    if [[ -f "$new_path" ]]; then
        VHD_CLI_PATH="$new_path"
        vhd_ok "已选择 $new_path"
        return 0
    fi
    vhd_fail "文件不存在: $new_path"
    return 1
}

vhd_ensure_file() {
    vhd_load_conf
    if [[ -n "${VHD_PATH}" && -f "${VHD_PATH}" ]]; then
        return 0
    fi
    if [[ "${VHD_NEED_PICK:-0}" == 1 || -z "${VHD_PATH}" ]]; then
        if [[ -t 0 ]]; then
            vhd_choose_file
            return $?
        fi
        vhd_fail "同目录有多个或没有 VHD，请给出路径，或在终端里选择"
        vhd_list_local >&2 || true
        return 1
    fi
    vhd_fail "找不到 VHD: ${VHD_PATH}"
    return 1
}

vhd_parse_args() {
    local -a rest=()
    local arg
    VHD_READ_ONLY=0
    for arg in "$@"; do
        case "$arg" in
            --ro) VHD_READ_ONLY=1 ;;
            -h|--help|help|mount|attach|umount|unmount|status)
                rest+=("$arg")
                ;;
            *)
                rest+=("$arg")
                ;;
        esac
    done

    local cmd="${rest[0]:-}"
    local idx=0
    case "$cmd" in
        -h|--help|help|mount|attach|umount|unmount|status)
            VHD_CMD="$cmd"
            idx=1
            ;;
        "")
            VHD_CMD=""
            ;;
        *)
            VHD_CMD="mount"
            idx=0
            ;;
    esac

    if [[ "$VHD_CMD" == mount || "$VHD_CMD" == attach || -z "$VHD_CMD" || "$VHD_CMD" == status ]]; then
        if [[ -n "${rest[$idx]:-}" ]]; then
            VHD_CLI_PATH="${rest[$idx]}"
            idx=$((idx + 1))
        fi
        if [[ -n "${rest[$idx]:-}" ]]; then
            VHD_CLI_MOUNT="${rest[$idx]}"
            idx=$((idx + 1))
        fi
        if [[ -n "${rest[$idx]:-}" ]]; then
            vhd_fail "多余参数: ${rest[$idx]}"
            exit 1
        fi
    elif [[ -n "${rest[1]:-}" ]]; then
        vhd_fail "多余参数: ${rest[1]}"
        exit 1
    fi
}

vhd_parse_args "$@"

case "$VHD_CMD" in
    -h|--help|help)
        usage
        exit 0
        ;;
    status)
        vhd_print_status
        exit 0
        ;;
    mount)
        vhd_require_root "$@"
        vhd_ensure_file || exit 1
        vhd_mount "$VHD_READ_ONLY"
        ;;
    attach)
        vhd_require_root "$@"
        vhd_ensure_file || exit 1
        vhd_attach "$VHD_READ_ONLY"
        ;;
    umount|unmount)
        vhd_require_root "$@"
        vhd_umount
        ;;
    "")
        vhd_require_root "$@"
        vhd_ensure_file || true
        vhd_menu
        ;;
    *)
        usage >&2
        exit 1
        ;;
esac
