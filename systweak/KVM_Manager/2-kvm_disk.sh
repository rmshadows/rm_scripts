#!/bin/bash
# 单独创建 / 查看 / 挂载 qcow2 磁盘（稀疏分配，用多少占多少）

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=kvm_lib.sh
source "$SCRIPT_DIR/kvm_lib.sh"

DISK_SCRIPT_NAME="$(basename "$0")"

usage() {
    cat <<EOF
用法: ${DISK_SCRIPT_NAME} <命令> [参数...]

仅管理 qcow2 磁盘文件（不创建完整 VM）。qcow2 稀疏分配：虚拟大小固定，实际占用随写入增长。

命令:
  create [选项] [名称] [大小GiB]   创建空 qcow2（无参数=向导）
  info <路径>                      查看虚拟大小 / 实际占用
  attach [VM] <路径> [设备]        挂载到已有 VM（需关机，默认 vdb）
  migrate [选项] [VM]              磁盘迁移（需关机）。分两种：
                                     --move  移动：复制到目标池、改原 VM 路径、删源文件
                                     --copy  复制成副本：目标池生成新盘和新 VM，原 VM 不动
  pool list                        列出存储池
  pool create                      把一个目录注册成新存储池
  pool delete [池名]               取消登记存储池，不删目录和磁盘

create / migrate 选项:
  -p, --pool POOL    存储池（如 KVM、KVM_W）；省略则交互选择
  --move             移动（源盘会删）
  --copy             复制成副本（原 VM、原盘都保留）
  --name NAME        仅 --copy：新虚拟机名称（默认 原名-copy）

示例:
  ${DISK_SCRIPT_NAME} create                         # 向导
  ${DISK_SCRIPT_NAME} create -p KVM_W data 64        # 64GiB 到外置池
  ${DISK_SCRIPT_NAME} info /media/jessie/data.qcow2
  ${DISK_SCRIPT_NAME} attach debian11 /path/disk.qcow2 vdb
  ${DISK_SCRIPT_NAME} migrate --move -p KVM_W debian13
  ${DISK_SCRIPT_NAME} migrate --copy -p KVM_W debian13 --name debian13-bak

migrate 按文件稀疏复制，内部快照留在 qcow2 里一起带走。
移动和复制都会显示进度，按 Ctrl+C 可中途取消；取消后源文件不动，未完成的目标文件会删掉。
不使用 qemu-img convert（那会丢掉内部快照）。
目标目录须是 ext4、xfs 或 btrfs，不能是 NTFS。
未写 --move/--copy 时，交互里会再问你选哪一种。

创建完整 VM 请用: ./6-kvm_create.sh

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

cmd_pool_create() {
    local dir p
    echo -n "目录路径（如 /media/jessie/KVM）: "
    read -r dir || true
    [ -n "$dir" ] || kvm_die "路径不能为空"
    mkdir -p "$dir" 2>/dev/null || kvm_die "无法创建目录: $dir"
    echo -n "存储池名称 [$(basename "$dir")]: "
    read -r p || true
    p="${p:-$(basename "$dir")}"
    kvm_pool_register_dir "$p" "$dir"
}

kvm_pool_using_domains() {
    local pool="$1" dir domain path rp
    dir=$(kvm_pool_path "$pool")
    [ -n "$dir" ] || return 0
    dir=$(kvm_realpath "$dir")
    while IFS= read -r domain; do
        [ -n "$domain" ] || continue
        while IFS= read -r path; do
            [ -n "$path" ] || continue
            [[ "$path" == \[volume:* ]] && continue
            rp=$(kvm_realpath "$path")
            case "$rp" in
                "$dir"|"$dir"/*)
                    printf '%s\n' "$domain"
                    break
                    ;;
            esac
        done < <(kvm_domain_disk_paths "$domain")
    done < <(kvm_list_domains)
}

cmd_pool_delete() {
    local pool="${1:-}" dir
    local -a users=()
    kvm_require_libvirt_write
    if [ -z "$pool" ]; then
        [ -t 0 ] || kvm_die "请指定存储池名称"
        pool=$(kvm_pool_pick) || return 0
    fi
    kvm_virsh pool-info "$pool" &>/dev/null || kvm_die "存储池不存在: $pool"
    dir=$(kvm_pool_path "$pool")
    mapfile -t users < <(kvm_pool_using_domains "$pool")
    if [ "${#users[@]}" -gt 0 ]; then
        kvm_warn "还有虚拟机在用这个存储池里的磁盘，先停下来："
        local d
        for d in "${users[@]}"; do
            printf '  %s\n' "$d"
        done
        kvm_die "请先把这些虚拟机移走或删除后再取消登记"
    fi
    echo
    kvm_heading "取消登记存储池"
    kvm_kv "池名:" "$pool"
    kvm_kv "目录:" "${dir:-?}" path
    kvm_info "只取消 libvirt 登记。目录和里面的 qcow2、ISO 都会留下。"
    echo
    if [ "$pool" = "default" ]; then
        kvm_warn "这是名为 default 的存储池。"
        kvm_confirm "仍要取消登记 default?" || { kvm_warn "已取消"; return 0; }
    fi
    kvm_confirm "确认取消登记存储池 $pool?" || { kvm_warn "已取消"; return 0; }

    kvm_virsh pool-autostart "$pool" --disable >/dev/null 2>&1 || true
    if kvm_pool_is_active "$pool"; then
        kvm_virsh pool-destroy "$pool"
    fi
    kvm_virsh pool-undefine "$pool"
    kvm_ok "已取消登记: $pool"
    [ -n "$dir" ] && kvm_info "目录还在: $dir"
}

kvm_disk_normalize_name() {
    local name="$1"
    [[ "$name" =~ ^[a-zA-Z0-9][a-zA-Z0-9._-]*$ ]] || \
        kvm_die "名称以字母数字开头，仅允许字母数字及 ._-"
    [[ "$name" == *.qcow2 ]] || name="${name}.qcow2"
    echo "$name"
}

cmd_info() {
    local path="$1"
    [ -f "$path" ] || kvm_die "文件不存在: $path"
    command -v qemu-img &>/dev/null || kvm_die "需要 qemu-img: sudo apt install qemu-utils"
    kvm_heading "qcow2: $path"
    echo
    qemu-img info "$path"
    echo
    kvm_info "virtual size = VM 看到的容量；disk size = 宿主机实际占用"
}

cmd_create() {
    local pool="" name="" size_gb=""
    while [ $# -gt 0 ]; do
        case "$1" in
            -p|--pool) pool="$2"; shift 2 ;;
            -*) kvm_die "未知选项: $1" ;;
            *)
                if [ -z "$name" ]; then name="$1"
                elif [ -z "$size_gb" ]; then size_gb="$1"
                else kvm_die "多余参数: $1"
                fi
                shift
                ;;
        esac
    done

    if [ -z "$pool" ]; then
        [ -t 0 ] || kvm_die "请指定 -p 存储池，或交互运行"
        pool=$(kvm_pool_pick) || return 0
    fi
    kvm_pool_ensure_active "$pool"
    local pool_dir
    pool_dir=$(kvm_pool_path "$pool")

    if [ -z "$name" ]; then
        echo -n "磁盘文件名（如 data，自动加 .qcow2）: " >&2
        read -r name
    fi
    [ -n "$name" ] || kvm_die "名称不能为空"
    name=$(kvm_disk_normalize_name "$name")

    if [ -z "$size_gb" ]; then
        echo -n "虚拟大小 GiB [32]: " >&2
        read -r size_gb
        size_gb="${size_gb:-32}"
    fi
    [[ "$size_gb" =~ ^[0-9]+$ ]] && [ "$size_gb" -ge 1 ] || kvm_die "大小须为正整数 GiB"

    local disk_path="${pool_dir}/${name}"
    [ ! -e "$disk_path" ] || kvm_die "已存在: $disk_path"

    command -v qemu-img &>/dev/null || kvm_die "需要 qemu-img: sudo apt install qemu-utils"

    kvm_heading "创建 qcow2"
    kvm_kv "存储池:" "$pool"
    kvm_kv "路径:" "$disk_path" path
    kvm_kv "虚拟大小:" "${size_gb} GiB（稀疏，初始占用很小）" value
    echo
    if [ -t 0 ]; then
        kvm_confirm "确认创建?" || kvm_die "已取消"
    fi

    kvm_info "qemu-img create -f qcow2 ..."
    qemu-img create -f qcow2 "$disk_path" "${size_gb}G"
    kvm_disk_fix_permissions "$disk_path"
    kvm_ok "已创建: $disk_path"
    echo
    cmd_info "$disk_path"

    if [ -t 0 ]; then
        echo
        echo -n "挂载到已有虚拟机? [y/N]: " >&2
        read -r ans
        if [[ "$ans" =~ ^[Yy]$ ]]; then
            local domain target
            domain=$(kvm_resolve_domain "") || return 0
            echo -n "设备名 [vdb]: " >&2
            read -r target
            target="${target:-vdb}"
            cmd_attach "$domain" "$disk_path" "$target"
        fi
    fi
}

cmd_attach() {
    local domain="$1" disk_path="$2" target="${3:-}"
    local bus="virtio" blob

    [ -f "$disk_path" ] || kvm_die "磁盘不存在: $disk_path"
    kvm_require_shutoff "$domain"
    if [ -f "$SCRIPT_DIR/kvm_hw.sh" ]; then
        # shellcheck source=kvm_hw.sh
        source "$SCRIPT_DIR/kvm_hw.sh"
        blob=$(kvm_hw_inspect "$domain" 2>/dev/null || true)
        bus=$(kvm_hw_field "$blob" disk_bus)
        [ -n "$bus" ] || bus="virtio"
    fi
    if [ -z "$target" ]; then
        if [ "$bus" = "sata" ]; then
            target="sdc"
        else
            target="vdb"
        fi
    fi

    kvm_info "挂载: $disk_path -> $domain ($target, $bus)"
    kvm_virsh attach-disk "$domain" "$disk_path" "$target" \
        --driver qemu --subdriver qcow2 --targetbus "$bus" --persistent --config
    kvm_ok "已挂载（下次启动生效）: $target <- $disk_path"
}

kvm_disk_has_backing() {
    local path="$1"
    qemu-img info "$path" | grep -q '^backing file:'
}

kvm_disk_pick_migrate_mode() {
    local choice
    [ -t 0 ] || kvm_die "请指定 --move 或 --copy，或交互运行"
    echo "迁移方式：" >&2
    kvm_menu_item "1) 移动        盘到新位置，原 VM 改用新路径，删源文件" >&2
    kvm_menu_item "2) 复制成副本  新位置生成副本和新 VM，原 VM、原盘不动" >&2
    echo -n "请选择 [1/2]（空回车取消）: " >&2
    kvm_read_choice choice
    case "$choice" in
        1) echo move ;;
        2) echo copy ;;
        *) kvm_warn "已取消" >&2; return 1 ;;
    esac
}

kvm_disk_validate_clone_name() {
    local name="$1"
    [[ "$name" =~ ^[A-Za-z0-9._-]+$ ]] || kvm_die "虚拟机名仅允许字母、数字及 ._- ：$name"
    if kvm_domain_exists "$name"; then
        kvm_die "虚拟机名已存在: $name"
    fi
}

# 把 dumpxml 里的磁盘路径改成新路径；move 只改路径，copy 还改名/UUID/MAC。
kvm_disk_rewrite_xml() {
    local xml_file="$1" mode="$2" new_name="${3:-}"
    shift 3 || true
    python3 - "$xml_file" "$mode" "$new_name" "$@" <<'PY'
import random, re, sys, uuid
from pathlib import Path

path, mode, new_name, *pairs = sys.argv[1:]
file = Path(path)
text = file.read_text()
if len(pairs) % 2:
    raise SystemExit("路径参数不成对")
for i in range(0, len(pairs), 2):
    old, new = pairs[i], pairs[i + 1]
    replaced = False
    for quote in ("'", '"'):
        needle = f"<source file={quote}{old}{quote}/>"
        if needle in text:
            text = text.replace(needle, f"<source file={quote}{new}{quote}/>")
            replaced = True
            break
    if not replaced:
        raise SystemExit(f"XML 中找不到磁盘: {old}")

if mode == "copy":
    if not new_name:
        raise SystemExit("复制成副本需要新虚拟机名")
    text2, n = re.subn(r"<name>[^<]*</name>", f"<name>{new_name}</name>", text, count=1)
    if n != 1:
        raise SystemExit("XML 中找不到 <name>")
    text = text2
    text2, n = re.subn(r"<uuid>[^<]*</uuid>", f"<uuid>{uuid.uuid4()}</uuid>", text, count=1)
    if n != 1:
        raise SystemExit("XML 中找不到 <uuid>")
    text = text2

    def fresh_mac(_m):
        return "52:54:00:%02x:%02x:%02x" % (
            random.randint(0, 255),
            random.randint(0, 255),
            random.randint(0, 255),
        )

    text = re.sub(r"<mac address='[^']+'/>", lambda m: f"<mac address='{fresh_mac(m)}'/>", text)
    text = re.sub(r'<mac address="[^"]+"/>', lambda m: f'<mac address="{fresh_mac(m)}"/>', text)

file.write_text(text)
PY
}

# 稀疏复制并显示进度。成功 0；Ctrl+C 为 130。
kvm_disk_sparse_copy() {
    local src="$1" dst="$2" index="$3" total="$4"
    python3 - "$src" "$dst" "$index" "$total" <<'PY'
import errno, os, sys, time

src, dst, index, total = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
bufsize = 8 * 1024 * 1024

def fmt_size(n):
    n = float(n)
    for unit in ("B", "KiB", "MiB", "GiB", "TiB"):
        if n < 1024 or unit == "TiB":
            if unit == "B":
                return f"{int(n)} {unit}"
            return f"{n:.1f} {unit}"
        n /= 1024

def fmt_eta(seconds):
    if seconds < 0 or seconds > 99 * 3600:
        return "--:--"
    seconds = int(seconds)
    h, rem = divmod(seconds, 3600)
    m, s = divmod(rem, 60)
    if h:
        return f"{h:d}:{m:02d}:{s:02d}"
    return f"{m:02d}:{s:02d}"

def bar(pct, width=28):
    filled = int(width * pct / 100)
    if filled >= width:
        return "[" + "=" * width + "]"
    return "[" + "=" * filled + ">" + " " * (width - filled - 1) + "]"

size = os.path.getsize(src)
started = time.time()
last_draw = 0.0
tty = sys.stderr.isatty()

def draw(done, final=False):
    global last_draw
    now = time.time()
    if not final and now - last_draw < 0.15:
        return
    last_draw = now
    elapsed = max(now - started, 0.001)
    speed = done / elapsed
    pct = 100.0 if size == 0 else min(100.0, done * 100.0 / size)
    remain = 0 if speed <= 0 else (size - done) / speed
    line = (
        f"\r  磁盘 {index}/{total}  {bar(pct)} {pct:5.1f}%  "
        f"{fmt_size(done)}/{fmt_size(size)}  {fmt_size(speed)}/s  剩余 {fmt_eta(remain)}"
    )
    if tty:
        sys.stderr.write(line)
        if final:
            sys.stderr.write("\n")
        sys.stderr.flush()
    elif final or now - started < 0.2 or int(pct) % 10 == 0:
        sys.stderr.write(line.lstrip("\r") + "\n")
        sys.stderr.flush()

def copy_sparse():
    fd_in = os.open(src, os.O_RDONLY)
    fd_out = os.open(dst, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o644)
    copied = 0
    try:
        offset = 0
        seek_ok = hasattr(os, "SEEK_DATA") and hasattr(os, "SEEK_HOLE")
        while offset < size:
            data = offset
            hole = size
            if seek_ok:
                try:
                    data = os.lseek(fd_in, offset, os.SEEK_DATA)
                except OSError as exc:
                    if exc.errno == errno.ENXIO:
                        break
                    seek_ok = False
                    data = offset
                    hole = size
                else:
                    hole = os.lseek(fd_in, data, os.SEEK_HOLE)
            os.lseek(fd_in, data, os.SEEK_SET)
            os.lseek(fd_out, data, os.SEEK_SET)
            remaining = hole - data
            while remaining > 0:
                chunk = os.read(fd_in, min(bufsize, remaining))
                if not chunk:
                    break
                if not seek_ok and chunk == b"\0" * len(chunk):
                    os.lseek(fd_out, len(chunk), os.SEEK_CUR)
                else:
                    view = memoryview(chunk)
                    while view:
                        written = os.write(fd_out, view)
                        view = view[written:]
                remaining -= len(chunk)
                copied = data + (hole - data - remaining)
                draw(copied)
            offset = hole if seek_ok else size
            if not seek_ok:
                break
        os.ftruncate(fd_out, size)
        os.fsync(fd_out)
        draw(size, final=True)
    finally:
        os.close(fd_in)
        os.close(fd_out)

try:
    sys.stderr.write(f"  正在复制: {src}\n")
    sys.stderr.write(f"         -> {dst}\n")
    sys.stderr.write("  按 Ctrl+C 取消\n")
    sys.stderr.flush()
    copy_sparse()
except KeyboardInterrupt:
    sys.stderr.write("\n")
    sys.stderr.flush()
    sys.exit(130)
PY
}

cmd_migrate() {
    local pool="" domain="" mode="" clone_name=""
    while [ $# -gt 0 ]; do
        case "$1" in
            -p|--pool) pool="$2"; shift 2 ;;
            --move) mode=move; shift ;;
            --copy) mode=copy; shift ;;
            --name) clone_name="$2"; shift 2 ;;
            -*) kvm_die "未知选项: $1" ;;
            *)
                [ -z "$domain" ] || kvm_die "多余参数: $1"
                domain="$1"
                shift
                ;;
        esac
    done

    if [ -z "$mode" ]; then
        mode=$(kvm_disk_pick_migrate_mode) || return 0
    fi
    [[ "$mode" == move || "$mode" == copy ]] || kvm_die "迁移方式只能是 --move 或 --copy"
    if [ "$mode" = move ] && [ -n "$clone_name" ]; then
        kvm_die "--name 只用于 --copy"
    fi

    domain=$(kvm_resolve_domain "$domain")
    kvm_require_shutoff "$domain"

    if [ -z "$pool" ]; then
        [ -t 0 ] || kvm_die "请指定 -p 存储池，或交互运行"
        pool=$(kvm_pool_pick) || return 0
    fi
    kvm_pool_ensure_active "$pool"
    local pool_dir
    pool_dir=$(kvm_pool_path "$pool")
    [ -d "$pool_dir" ] || kvm_die "存储池目录不存在: $pool_dir"
    kvm_disk_require_native_fs "$pool_dir"
    command -v qemu-img &>/dev/null || kvm_die "需要 qemu-img: sudo apt install qemu-utils"
    command -v python3 &>/dev/null || kvm_die "需要 python3"

    if [ "$mode" = copy ]; then
        if [ -z "$clone_name" ]; then
            if [ -t 0 ]; then
                echo -n "新虚拟机名称 [${domain}-copy]: " >&2
                read -r clone_name || true
                clone_name="${clone_name:-${domain}-copy}"
            else
                clone_name="${domain}-copy"
            fi
        fi
        kvm_disk_validate_clone_name "$clone_name"
    fi

    local -a srcs=()
    mapfile -t srcs < <(kvm_domain_disk_paths "$domain")
    [ "${#srcs[@]}" -gt 0 ] || kvm_die "虚拟机没有可迁移的硬盘: $domain"

    local -a dsts=()
    local src base dst ext stem i
    for i in "${!srcs[@]}"; do
        src="${srcs[$i]}"
        if [[ "$src" == \[volume:* ]]; then
            kvm_die "磁盘是存储卷引用，请先改成文件路径: $src"
        fi
        [ -f "$src" ] || kvm_die "磁盘不存在: $src"
        if kvm_disk_has_backing "$src"; then
            kvm_die "存在外部 backing file，单文件复制会丢增量: $src"
        fi
        base=$(basename "$src")
        if [ "$mode" = move ]; then
            dst="${pool_dir}/${base}"
        else
            # 副本用新虚拟机名，避免和原盘文件名撞车
            if [ "${#srcs[@]}" -eq 1 ]; then
                dst="${pool_dir}/${clone_name}.qcow2"
            else
                ext="${base##*.}"
                stem="${base%.*}"
                if [[ "$base" == *.* ]]; then
                    dst="${pool_dir}/${clone_name}-${stem}.${ext}"
                else
                    dst="${pool_dir}/${clone_name}-${base}"
                fi
            fi
        fi
        if [ "$src" = "$dst" ]; then
            kvm_die "磁盘已在目标位置: $src"
        fi
        [ ! -e "$dst" ] || kvm_die "目标已存在，未覆盖: $dst"
        dsts+=("$dst")
    done

    if [ "$mode" = move ]; then
        kvm_heading "移动磁盘: $domain -> $pool"
        kvm_kv "结果:" "原虚拟机改用新路径，源文件删除" warn
    else
        kvm_heading "复制成副本: $domain -> $clone_name @$pool"
        kvm_kv "结果:" "新建虚拟机 $clone_name，原虚拟机和原盘不动"
    fi
    kvm_kv "目标目录:" "$pool_dir" path
    kvm_kv "方式:" "稀疏复制（内部快照在 qcow2 内，随文件一起复制）" value
    kvm_kv "取消:" "复制过程中按 Ctrl+C，源文件不动" hint
    for i in "${!srcs[@]}"; do
        printf "  "; kvm_path "${srcs[$i]}"; printf "\n"
        printf "    -> "; kvm_path "${dsts[$i]}"; printf "\n"
    done
    echo
    if [ "$mode" = move ]; then
        kvm_confirm "开始移动？成功后会删除源 qcow2" || kvm_die "已取消"
    else
        kvm_confirm "开始复制成副本?" || kvm_die "已取消"
    fi

    kvm_disk_migrate_cleanup() {
        rm -f -- "${dsts[@]}"
    }
    kvm_disk_migrate_cancel() {
        echo
        kvm_warn "已取消。正在删除未完成的目标文件…"
        kvm_disk_migrate_cleanup
        trap - INT TERM
        kvm_die "已取消。源文件未动"
    }
    trap 'kvm_disk_migrate_cancel' INT TERM

    local copy_rc=0
    for i in "${!srcs[@]}"; do
        set +e
        kvm_disk_sparse_copy "${srcs[$i]}" "${dsts[$i]}" "$((i + 1))" "${#srcs[@]}"
        copy_rc=$?
        set -e
        if [ "$copy_rc" -eq 130 ] || [ "$copy_rc" -eq 143 ]; then
            kvm_disk_migrate_cancel
        fi
        if [ "$copy_rc" -ne 0 ]; then
            kvm_disk_migrate_cleanup
            trap - INT TERM
            kvm_die "复制失败: ${srcs[$i]}"
        fi
        kvm_disk_fix_permissions "${dsts[$i]}"
    done
    trap - INT TERM

    local xml tmp
    local -a rewrite_args=()
    xml=$(kvm_virsh dumpxml "$domain")
    tmp=$(mktemp)
    printf '%s\n' "$xml" > "$tmp"
    for i in "${!srcs[@]}"; do
        rewrite_args+=("${srcs[$i]}" "${dsts[$i]}")
    done

    if [ "$mode" = move ]; then
        if ! kvm_disk_rewrite_xml "$tmp" move "" "${rewrite_args[@]}" \
            || ! kvm_virsh define "$tmp"; then
            rm -f -- "$tmp" "${dsts[@]}"
            kvm_die "改路径失败，已删除刚复制的目标文件。源文件未动"
        fi
        rm -f -- "$tmp"
        kvm_virsh pool-refresh "$pool" >/dev/null || true
        for src in "${srcs[@]}"; do
            if rm -f -- "$src"; then
                kvm_info "已删除源文件: $src"
            else
                kvm_warn "源文件没删掉，请手动检查: $src"
            fi
        done
        kvm_ok "已移动。请启动确认：$domain"
        kvm_domain_disk_paths "$domain" | sed 's/^/  /'
    else
        if ! kvm_disk_rewrite_xml "$tmp" copy "$clone_name" "${rewrite_args[@]}" \
            || ! kvm_virsh define "$tmp"; then
            rm -f -- "$tmp" "${dsts[@]}"
            kvm_die "注册副本失败，已删除刚复制的目标文件。原虚拟机未动"
        fi
        rm -f -- "$tmp"
        kvm_virsh pool-refresh "$pool" >/dev/null || true
        kvm_ok "已生成副本虚拟机: $clone_name"
        kvm_info "原虚拟机仍是: $domain"
        kvm_domain_disk_paths "$clone_name" | sed 's/^/  /'
    fi
}

menu_interactive() {
    kvm_require_tty
    while true; do
        clear 2>/dev/null || true
        kvm_heading "qcow2 磁盘"
        echo
        kvm_print_menu_1col \
            "1) 创建空 qcow2（选存储池 / 外置盘）" \
            "2) 查看磁盘占用（virtual vs disk size）" \
            "3) 挂载到已有 VM" \
            "4) 列出存储池" \
            "5) 取消登记存储池（不删文件）" \
            "6) 移动 VM 磁盘到其他存储池（删源文件）" \
            "7) 复制成副本到其他存储池（原 VM 不动）" \
            "q) 返回上级"
        echo
        echo -n "请选择（空回车返回上级）: "
        kvm_read_choice choice
        echo

        case "$choice" in
            1)
                cmd_create
                kvm_menu_pause || break
                ;;
            2)
                echo -n "qcow2 路径: "
                read -r path || true
                cmd_info "$path"
                kvm_menu_pause || break
                ;;
            3)
                local domain disk target
                domain=$(kvm_resolve_domain "") || continue
                echo -n "qcow2 路径: "
                read -r disk || true
                echo -n "设备名（空回车按系统盘总线自动选）: "
                read -r target || true
                cmd_attach "$domain" "$disk" "$target"
                kvm_menu_pause || break
                ;;
            4)
                cmd_pool_list
                kvm_menu_pause || break
                ;;
            5)
                cmd_pool_delete
                kvm_menu_pause || break
                ;;
            6)
                cmd_migrate --move
                kvm_menu_pause || break
                ;;
            7)
                cmd_migrate --copy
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

    case "$cmd" in
        create)
            cmd_create "$@"
            ;;
        info)
            [ $# -ge 1 ] || kvm_die "用法: ${DISK_SCRIPT_NAME} info <路径>"
            cmd_info "$1"
            ;;
        attach)
            local domain disk target="vdb"
            case $# in
                0)
                    domain=$(kvm_resolve_domain "")
                    echo -n "qcow2 路径: " >&2
                    read -r disk
                    [ -n "$disk" ] || kvm_die "路径不能为空"
                    ;;
                1)
                    if kvm_domain_exists "$1"; then
                        domain="$1"
                        echo -n "qcow2 路径: " >&2
                        read -r disk
                    else
                        domain=$(kvm_resolve_domain "")
                        disk="$1"
                    fi
                    ;;
                *)
                    domain=$(kvm_resolve_domain "$1")
                    disk="$2"
                    target="${3:-vdb}"
                    ;;
            esac
            cmd_attach "$domain" "$disk" "$target"
            ;;
        pool)
            case "${1:-list}" in
                list) cmd_pool_list ;;
                create) cmd_pool_create ;;
                delete|undefine) shift; cmd_pool_delete "${1:-}" ;;
                *) kvm_die "用法: ${DISK_SCRIPT_NAME} pool list|create|delete" ;;
            esac
            ;;
        migrate)
            cmd_migrate "$@"
            ;;
        *)
            usage
            kvm_die "未知命令: $cmd"
            ;;
    esac
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi
