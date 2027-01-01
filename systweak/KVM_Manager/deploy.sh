#!/usr/bin/env bash
# 安装 / 更新 / 卸掉 KVM Manager。
#
# 用法：
#   sudo ./deploy.sh              默认安装；缺的补上，旧的更新
#   sudo ./deploy.sh install      同上
#   sudo ./deploy.sh upgrade      同上
#   sudo ./deploy.sh uninstall    卸掉命令，不碰虚拟机
#
# 统一装到系统目录，sudo 和普通 PATH 都能找到：
#   脚本  /usr/local/lib/systweak-kvm/
#   命令  /usr/local/bin/kvm-manager 、 /usr/local/bin/kvm-guide
# 不用「kvm」：系统里 /usr/bin/kvm 是 qemu-system-x86_64 的别名，不能挡住。
set -euo pipefail

HERE=$(dirname "$(readlink -f "$0")")
MARK='systweak-kvm'
LIB_DIR=/usr/local/lib/systweak-kvm
BIN_DIR=/usr/local/bin

FILES=(
	kvm.sh
	kvm-guide.sh
	kvm_lib.sh
	kvm_hw.sh
	kvm_xml.py
	kvm_snapshot.sh
	kvm_completion.bash
	kvm.conf.example
	0-kvm_info.sh
	1-kvm_net.sh
	2-kvm_disk.sh
	3-kvm_vm.sh
	4-kvm_share.sh
	5-kvm_snapshot.sh
	6-kvm_create.sh
)

die() {
	echo "$*" >&2
	exit 1
}

require_sudo_install() {
	[[ "$(id -u)" -eq 0 ]] || die "请用管理员安装：sudo $0 ${1:-install}"
	[[ -n "${SUDO_USER:-}" && "$SUDO_USER" != root ]] \
		|| die "请用桌面用户执行：sudo $0 ${1:-install}"
}

target_user() {
	printf '%s' "$SUDO_USER"
}

target_home() {
	getent passwd "$(target_user)" | cut -d: -f6
}

install_paths() {
	HOME_DIR=$(target_home)
	COMP_DIR="${HOME_DIR}/.local/share/bash-completion/completions"
	OLD_BIN_DIR="${HOME_DIR}/.local/bin"
	OLD_LIB_DIR="${HOME_DIR}/.local/lib/systweak-kvm"
}

COMP_CMDS=(
	2-kvm_disk.sh
	0-kvm_info.sh
	1-kvm_net.sh
	3-kvm_vm.sh
	4-kvm_share.sh
	5-kvm_snapshot.sh
	kvm_snapshot.sh
	deploy.sh
)

own_user() {
	local path=$1
	chown "$(target_user):" "$path" 2>/dev/null || true
}

COUNT_NEW=0
COUNT_UPD=0
COUNT_OK=0

install_one() {
	local src=$1 dest=$2 updated=0
	[[ -f "$src" ]] || die "没有文件 $src"
	mkdir -p "$(dirname "$dest")"
	if [[ -f "$dest" ]] && cmp -s "$src" "$dest"; then
		echo "已是最新  $dest"
		COUNT_OK=$((COUNT_OK + 1))
		return 0
	fi
	[[ -f "$dest" ]] && updated=1
	cp -f "$src" "$dest"
	case "$dest" in
		*.sh) chmod 755 "$dest" ;;
		*) chmod 644 "$dest" ;;
	esac
	if [[ "$updated" -eq 1 ]]; then
		echo "已更新  $dest"
		COUNT_UPD=$((COUNT_UPD + 1))
	else
		echo "已补齐  $dest"
		COUNT_NEW=$((COUNT_NEW + 1))
	fi
}

write_wrapper() {
	local dest=$1 target=$2
	local tmp
	tmp=$(mktemp)
	cat >"$tmp" <<EOF
#!/bin/sh
# $MARK
exec "$target" "\$@"
EOF
	if [[ -f "$dest" ]] && cmp -s "$tmp" "$dest"; then
		rm -f "$tmp"
		echo "已是最新  $dest"
		COUNT_OK=$((COUNT_OK + 1))
		return 0
	fi
	local updated=0
	[[ -e "$dest" ]] && updated=1
	mv -f "$tmp" "$dest"
	chmod 755 "$dest"
	if [[ "$updated" -eq 1 ]]; then
		echo "已更新  $dest"
		COUNT_UPD=$((COUNT_UPD + 1))
	else
		echo "已补齐  $dest"
		COUNT_NEW=$((COUNT_NEW + 1))
	fi
}

# 只检查，不擅自 apt。缺了就提示用户自己装。
check_runtime_deps() {
	local miss=0
	command -v virsh >/dev/null 2>&1 || { echo "缺命令：virsh（软件包 libvirt-clients）"; miss=1; }
	command -v qemu-img >/dev/null 2>&1 || { echo "缺命令：qemu-img（软件包 qemu-utils）"; miss=1; }
	command -v virt-viewer >/dev/null 2>&1 || echo "提示：没有 virt-viewer，图形界面可能打不开（软件包 virt-viewer）"
	command -v python3 >/dev/null 2>&1 || { echo "缺命令：python3（移动/复制改 XML 需要）"; miss=1; }
	if [[ "$miss" -eq 1 ]]; then
		echo "依赖未齐。可自行：sudo apt install libvirt-clients qemu-utils virt-viewer python3"
	else
		echo "运行依赖：virsh / qemu-img / python3 已在"
	fi
}

install_bash_completion() {
	local cmd dest tmp
	mkdir -p "$COMP_DIR"
	own_user "${HOME_DIR}/.local/share"
	own_user "${HOME_DIR}/.local/share/bash-completion"
	own_user "$COMP_DIR"
	for cmd in "${COMP_CMDS[@]}"; do
		dest="$COMP_DIR/$cmd"
		tmp=$(mktemp)
		cat >"$tmp" <<EOF
# $MARK
_kvm_src="$LIB_DIR/kvm_completion.bash"
[ -f "\$_kvm_src" ] && . "\$_kvm_src"
EOF
		if [[ -f "$dest" ]] && cmp -s "$tmp" "$dest"; then
			rm -f "$tmp"
			echo "已是最新  $dest"
			COUNT_OK=$((COUNT_OK + 1))
			continue
		fi
		local updated=0
		[[ -e "$dest" ]] && updated=1
		mv -f "$tmp" "$dest"
		chmod 644 "$dest"
		own_user "$dest"
		if [[ "$updated" -eq 1 ]]; then
			echo "已更新  $dest"
			COUNT_UPD=$((COUNT_UPD + 1))
		else
			echo "已补齐  $dest"
			COUNT_NEW=$((COUNT_NEW + 1))
		fi
	done
	echo "Bash 补全已挂上（新开 bash 后，对上述脚本名按 Tab）"
}

uninstall_bash_completion() {
	local cmd dest
	for cmd in "${COMP_CMDS[@]}"; do
		dest="$COMP_DIR/$cmd"
		if [[ -f "$dest" ]] && grep -q "$MARK" "$dest" 2>/dev/null; then
			rm -f "$dest"
			echo "已卸掉  $dest"
		fi
	done
}

uninstall_wrapper() {
	local dest=$1
	if [[ ! -e "$dest" ]]; then
		echo "没有安装：$dest"
		return 0
	fi
	if ! grep -q "$MARK" "$dest" 2>/dev/null; then
		die "$dest 不是这个工具，没有删除"
	fi
	rm -f "$dest"
	echo "已卸掉  $dest"
}

migrate_old_user_install() {
	local conf_src=""
	if [[ -f "$LIB_DIR/kvm.local.conf" ]]; then
		:
	elif [[ -f "$OLD_LIB_DIR/kvm.local.conf" ]]; then
		conf_src="$OLD_LIB_DIR/kvm.local.conf"
	elif [[ -f "$HERE/kvm.local.conf" ]]; then
		conf_src="$HERE/kvm.local.conf"
	elif [[ -f "${HOME_DIR}/.config/systweak/kvm.local.conf" ]]; then
		conf_src="${HOME_DIR}/.config/systweak/kvm.local.conf"
	fi
	if [[ -n "$conf_src" ]]; then
		cp -f "$conf_src" "$LIB_DIR/kvm.local.conf"
		chmod 644 "$LIB_DIR/kvm.local.conf"
		echo "已带上配置  $LIB_DIR/kvm.local.conf"
	elif [[ -f "$LIB_DIR/kvm.local.conf" ]]; then
		echo "保留配置  $LIB_DIR/kvm.local.conf"
	fi

	local old
	for old in "$OLD_BIN_DIR/kvm-manager" "$OLD_BIN_DIR/kvm-guide" "$OLD_BIN_DIR/kvm"; do
		if [[ -e "$old" ]] && grep -q "$MARK" "$old" 2>/dev/null; then
			rm -f "$old"
			echo "已去掉旧命令  $old"
		fi
	done
	if [[ -d "$OLD_LIB_DIR" ]]; then
		rm -rf "$OLD_LIB_DIR"
		echo "已去掉旧脚本目录  $OLD_LIB_DIR"
	fi
}

do_install() {
	local name
	require_sudo_install "${1:-install}"
	COUNT_NEW=0
	COUNT_UPD=0
	COUNT_OK=0
	install_paths
	mkdir -p "$LIB_DIR" "$BIN_DIR"

	echo "对照仓库，缺的补上，旧的更新："
	for name in "${FILES[@]}"; do
		install_one "$HERE/$name" "$LIB_DIR/$name"
	done

	migrate_old_user_install

	write_wrapper "$BIN_DIR/kvm-manager" "$LIB_DIR/kvm.sh"
	write_wrapper "$BIN_DIR/kvm-guide" "$LIB_DIR/kvm-guide.sh"
	install_bash_completion

	echo
	echo "补齐 $COUNT_NEW  更新 $COUNT_UPD  已是最新 $COUNT_OK"
	check_runtime_deps
	echo
	echo "已装好。日常这样用："
	echo "  sudo kvm-manager      管理员终端菜单"
	echo "  kvm-guide             办公桌面窗口"
	echo "  脚本目录              $LIB_DIR"
	echo "可选补全：source $LIB_DIR/kvm_completion.bash"
}

do_uninstall() {
	require_sudo_install uninstall
	install_paths
	uninstall_wrapper "$BIN_DIR/kvm-manager"
	uninstall_wrapper "$BIN_DIR/kvm-guide"
	[[ -e "$OLD_BIN_DIR/kvm-manager" ]] && uninstall_wrapper "$OLD_BIN_DIR/kvm-manager"
	[[ -e "$OLD_BIN_DIR/kvm-guide" ]] && uninstall_wrapper "$OLD_BIN_DIR/kvm-guide"
	if [[ -f "$OLD_BIN_DIR/kvm" ]] && grep -q "$MARK" "$OLD_BIN_DIR/kvm" 2>/dev/null; then
		rm -f "$OLD_BIN_DIR/kvm"
		echo "已卸掉旧命令  $OLD_BIN_DIR/kvm"
	fi
	uninstall_bash_completion

	local conf=""
	if [[ -f "$LIB_DIR/kvm.local.conf" ]]; then
		conf="$LIB_DIR/kvm.local.conf"
	elif [[ -f "$OLD_LIB_DIR/kvm.local.conf" ]]; then
		conf="$OLD_LIB_DIR/kvm.local.conf"
	fi
	if [[ -n "$conf" ]]; then
		mkdir -p "${HOME_DIR}/.config/systweak"
		cp -f "$conf" "${HOME_DIR}/.config/systweak/kvm.local.conf"
		own_user "${HOME_DIR}/.config/systweak"
		own_user "${HOME_DIR}/.config/systweak/kvm.local.conf"
		echo "配置已留在  ${HOME_DIR}/.config/systweak/kvm.local.conf"
	fi
	if [[ -d "$LIB_DIR" ]]; then
		rm -rf "$LIB_DIR"
		echo "已卸掉  $LIB_DIR"
	else
		echo "没有安装：$LIB_DIR"
	fi
	if [[ -d "$OLD_LIB_DIR" ]]; then
		rm -rf "$OLD_LIB_DIR"
		echo "已卸掉旧目录  $OLD_LIB_DIR"
	fi
	echo "虚拟机、磁盘、快照都没有动。"
}

case "${1:-install}" in
	install|upgrade)
		do_install "${1:-install}"
		;;
	uninstall)
		do_uninstall
		;;
	-h|--help|help)
		echo "用法：sudo $0              安装；缺的补上，旧的更新"
		echo "      sudo $0 install      同上"
		echo "      sudo $0 upgrade      同上"
		echo "      sudo $0 uninstall    卸掉命令，不碰虚拟机"
		;;
	*)
		echo "未知参数：$1"
		echo "用法：sudo $0              安装；已有则更新"
		echo "      sudo $0 uninstall    卸掉"
		exit 1
		;;
esac
