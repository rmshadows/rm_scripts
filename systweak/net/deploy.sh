#!/usr/bin/env bash
# 一起安装、更新、卸掉 netswitch、routeedit、netaid、hostdns，以及命令行网卡工具。
# 只复制命令。不改路由，不安装开机套用，不删除配置文件。
set -euo pipefail

HERE=$(dirname "$(readlink -f "$0")")
BIN="${HOME}/.local/bin"

die() {
	echo "$*" >&2
	exit 1
}

install_one() {
	local src=$1 dest=$2
	local updated=0
	[[ -f "$src" ]] || die "没有文件 $src"
	mkdir -p "$BIN"
	if [[ -f "$dest" ]] && cmp -s "$src" "$dest"; then
		echo "已是最新  $dest"
		return 0
	fi
	[[ -f "$dest" ]] && updated=1
	cp -f "$src" "$dest"
	chmod 755 "$dest"
	if [[ "$updated" -eq 1 ]]; then
		echo "已更新  $dest"
	else
		echo "已安装  $dest"
	fi
}

install_cli() {
	local lib="${HOME}/.local/lib/systweak-net/cli"
	local name
	mkdir -p "$lib"
	for name in net.sh net_lib.sh eth-cfg.sh eth-ctrl.sh wifi-cfg.sh wifi-ctrl.sh; do
		cp -f "$HERE/cli/$name" "$lib/$name"
		chmod 755 "$lib/$name"
	done
	for name in netcli:net.sh eth-cfg:eth-cfg.sh eth-ctrl:eth-ctrl.sh wifi-cfg:wifi-cfg.sh wifi-ctrl:wifi-ctrl.sh; do
		cat >"$BIN/${name%%:*}" <<EOF
#!/bin/sh
exec "$lib/${name#*:}" "\$@"
EOF
		chmod 755 "$BIN/${name%%:*}"
	done
	echo "已安装命令行网卡工具  $lib"
}

uninstall_cli() {
	local lib="${HOME}/.local/lib/systweak-net/cli"
	local name dest
	for name in netcli eth-cfg eth-ctrl wifi-cfg wifi-ctrl; do
		dest="$BIN/$name"
		if [[ -f "$dest" ]] && grep -q 'systweak-net/cli' "$dest" 2>/dev/null; then
			rm -f "$dest"
			echo "已卸掉  $dest"
		fi
	done
	if [[ -d "$lib" ]]; then
		rm -rf "$lib"
		echo "已卸掉  $lib"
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

case "${1:-}" in
	install|upgrade)
		[[ "$(id -u)" -eq 0 ]] && die "请用桌面用户执行"
		install_one "$HERE/netswitch.sh" "$BIN/netswitch"
		install_one "$HERE/routeedit.sh" "$BIN/routeedit"
		install_one "$HERE/netaid.sh" "$BIN/netaid"
		install_one "$HERE/hostdns.sh" "$BIN/hostdns"
		install_cli
		echo "窗口：netswitch    routeedit    netaid    hostdns"
		echo "命令行网卡：netcli    eth-cfg    eth-ctrl    wifi-cfg    wifi-ctrl"
		;;
	uninstall)
		[[ "$(id -u)" -eq 0 ]] && die "请用桌面用户执行"
		uninstall_one "$BIN/netswitch" "netswitch ——"
		uninstall_one "$BIN/netaid" "netaid ——"
		uninstall_one "$BIN/hostdns" "hostdns ——"
		uninstall_cli
		if [[ -f /etc/NetworkManager/dispatcher.d/90-routeedit ]]; then
			echo "routeedit 的开机套用还在，没有卸掉 routeedit 命令。"
			echo "先执行：sudo routeedit --remove-hook"
			echo "那一行去掉之后，再运行一次：$0 uninstall"
		else
			uninstall_one "$BIN/routeedit" "routeedit ——"
		fi
		echo "配置文件还在 ~/.config/systweak/ ，这次没有删，也没有改当前路由。"
		;;
	*)
		echo "用法：$0 install     安装到 ~/.local/bin"
		echo "      $0 upgrade     用这个文件夹里的脚本覆盖已安装的命令"
		echo "      $0 uninstall   卸掉命令。不删配置，不改当前路由。"
		exit 1
		;;
esac
