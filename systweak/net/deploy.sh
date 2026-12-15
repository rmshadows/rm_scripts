#!/usr/bin/env bash
# 安装 / 更新 / 卸掉 netswitch、routeedit、netaid、hostdns 和命令行网卡工具。
#
# 用法：
#   sudo ./deploy.sh              默认安装；已装过的文件自动更新
#   sudo ./deploy.sh install      同上
#   sudo ./deploy.sh upgrade      同上
#   sudo ./deploy.sh uninstall    卸掉命令和免密规则
#
# 用 sudo 装一次即可：命令装到桌面用户的 ~/.local/bin，并写入限速免密规则。
set -euo pipefail

HERE=$(dirname "$(readlink -f "$0")")
SUDOERS_FILE=/etc/sudoers.d/systweak-net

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

install_sudoers() {
	local user home netswitch tmp
	user=$(target_user)
	home=$(target_home)
	netswitch="${home}/.local/bin/netswitch"
	[[ -x "$netswitch" ]] || die "没有 $netswitch"
	tmp=$(mktemp)
	cat >"$tmp" <<EOF
# systweak-net — 由 deploy.sh 生成。限速免密。
Cmnd_Alias SYSTWEAK_NET_LIMIT = $netswitch --limit-root *
Cmnd_Alias SYSTWEAK_NET_TC = /sbin/tc, /usr/sbin/tc, /bin/tc, /usr/bin/tc, \\
    /sbin/ip, /usr/sbin/ip, /bin/ip, /usr/bin/ip, \\
    /sbin/modprobe, /usr/sbin/modprobe
$user ALL=(root) NOPASSWD: SYSTWEAK_NET_LIMIT, SYSTWEAK_NET_TC
EOF
	if ! visudo -cf "$tmp" >/dev/null; then
		rm -f "$tmp"
		die "sudoers 语法检查失败，没有写入"
	fi
	install -m 440 "$tmp" "$SUDOERS_FILE"
	rm -f "$tmp"
	echo "已写入免密规则  $SUDOERS_FILE（$user）— 限速默认不再要密码"
}

uninstall_sudoers() {
	if [[ -f "$SUDOERS_FILE" ]]; then
		rm -f "$SUDOERS_FILE"
		echo "已卸掉  $SUDOERS_FILE"
	fi
}

install_one() {
	local src=$1 dest=$2 home bin updated=0
	home=$(target_home)
	bin="${home}/.local/bin"
	[[ -f "$src" ]] || die "没有文件 $src"
	mkdir -p "$bin"
	chown "$SUDO_USER:" "$home/.local" "$bin" 2>/dev/null || true
	if [[ -f "$dest" ]] && cmp -s "$src" "$dest"; then
		echo "已是最新  $dest"
		return 0
	fi
	[[ -f "$dest" ]] && updated=1
	cp -f "$src" "$dest"
	chmod 755 "$dest"
	chown "$SUDO_USER:" "$dest"
	if [[ "$updated" -eq 1 ]]; then
		echo "已更新  $dest"
	else
		echo "已安装  $dest"
	fi
}

install_cli() {
	local home lib name bin
	home=$(target_home)
	bin="${home}/.local/bin"
	lib="${home}/.local/lib/systweak-net/cli"
	mkdir -p "$lib" "$bin"
	for name in net.sh net_lib.sh eth-cfg.sh eth-ctrl.sh wifi-cfg.sh wifi-ctrl.sh; do
		cp -f "$HERE/cli/$name" "$lib/$name"
		chmod 755 "$lib/$name"
	done
	chown -R "$SUDO_USER:" "${home}/.local/lib/systweak-net"
	for name in netcli:net.sh eth-cfg:eth-cfg.sh eth-ctrl:eth-ctrl.sh wifi-cfg:wifi-cfg.sh wifi-ctrl:wifi-ctrl.sh; do
		cat >"$bin/${name%%:*}" <<EOF
#!/bin/sh
exec "$lib/${name#*:}" "\$@"
EOF
		chmod 755 "$bin/${name%%:*}"
		chown "$SUDO_USER:" "$bin/${name%%:*}"
	done
	echo "已安装命令行网卡工具  $lib"
}

uninstall_cli() {
	local home lib name dest bin
	home=$(target_home)
	bin="${home}/.local/bin"
	lib="${home}/.local/lib/systweak-net/cli"
	for name in netcli eth-cfg eth-ctrl wifi-cfg wifi-ctrl; do
		dest="$bin/$name"
		if [[ -f "$dest" ]] && grep -q 'systweak-net/cli' "$dest" 2>/dev/null; then
			rm -f "$dest"
			echo "已卸掉  $dest"
		fi
	done
	if [[ -d "${home}/.local/lib/systweak-net" ]]; then
		rm -rf "${home}/.local/lib/systweak-net"
		echo "已卸掉  ${home}/.local/lib/systweak-net"
	fi
}

uninstall_one() {
	local dest=$1 mark=$2
	if [[ ! -e "$dest" ]]; then
		echo "没有安装：$dest"
		return 0
	fi
	if ! grep -q "$mark" "$dest" 2>/dev/null; then
		die "$dest 不是这个工具，没有删除"
	fi
	rm -f "$dest"
	echo "已卸掉  $dest"
}

do_install() {
	local home bin
	require_sudo_install install
	home=$(target_home)
	bin="${home}/.local/bin"
	mkdir -p "$bin"
	chown "$SUDO_USER:" "$home/.local" 2>/dev/null || true
	install_one "$HERE/netswitch.sh" "$bin/netswitch"
	install_one "$HERE/routeedit.sh" "$bin/routeedit"
	install_one "$HERE/netaid.sh" "$bin/netaid"
	install_one "$HERE/hostdns.sh" "$bin/hostdns"
	install_cli
	install_sudoers
	echo
	echo "已装好。日常这样用："
	echo "  sudo netswitch"
	echo "  sudo routeedit"
	echo "  netaid"
	echo "  hostdns"
	echo "  netcli"
}

do_uninstall() {
	local home bin
	require_sudo_install uninstall
	home=$(target_home)
	bin="${home}/.local/bin"
	uninstall_one "$bin/netswitch" "netswitch ——"
	uninstall_one "$bin/netaid" "netaid ——"
	uninstall_one "$bin/hostdns" "hostdns ——"
	uninstall_cli
	if [[ -f /etc/NetworkManager/dispatcher.d/90-routeedit ]]; then
		echo "routeedit 的开机套用还在，没有卸掉 routeedit 命令。"
		echo "先执行：sudo routeedit --remove-hook"
		echo "再运行：$0 uninstall"
	else
		uninstall_one "$bin/routeedit" "routeedit ——"
	fi
	uninstall_sudoers
	echo "配置文件还在 ~/.config/systweak/ ，这次没有删，也没有改当前路由。"
}

case "${1:-install}" in
	install|upgrade)
		do_install
		;;
	uninstall)
		do_uninstall
		;;
	-h|--help|help)
		echo "用法：sudo $0              安装；已有则更新"
		echo "      sudo $0 install      同上"
		echo "      sudo $0 upgrade      同上"
		echo "      sudo $0 uninstall    卸掉命令和免密规则"
		;;
	*)
		echo "未知参数：$1"
		echo "用法：sudo $0              安装；已有则更新"
		echo "      sudo $0 uninstall    卸掉"
		exit 1
		;;
esac
