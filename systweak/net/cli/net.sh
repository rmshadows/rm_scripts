#!/usr/bin/env bash
# 交互式网络管理（NetworkManager / nmcli）
# 给没有网络设置界面的环境用，例如 Fluxbox。先选网卡，再选要做的事。
#
#   ./net.sh            进入菜单
#   ./net.sh -h         帮助
#
# 写操作会再问一次确认。通过正在使用的那块网卡 SSH 时，必须输入网卡名才能继续。
# 带参数的单次命令仍在 eth-ctrl.sh / eth-cfg.sh / wifi-ctrl.sh / wifi-cfg.sh。
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=net_lib.sh
. "$SCRIPT_DIR/net_lib.sh"

usage() {
	sed -n '2,9p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

# 在子 shell 里加载某一支脚本并调用它的函数，避免四支脚本的同名函数互相覆盖。
# 子 shell 里的 exit（例如 SSH 强制确认被取消）不会关掉这个菜单。
run_in() {
	local script="$1"
	shift
	(
		# shellcheck source=/dev/null
		. "$SCRIPT_DIR/$script"
		"$@"
	)
}

state_text() {
	case "$1" in
		*unavailable*) printf '不可用' ;;
		*disconnected*) printf '已断开' ;;
		*connecting*) printf '连接中' ;;
		*connected*) printf '已连接' ;;
		*) printf '%s' "$1" ;;
	esac
}

kind_text() {
	case "$1" in
		ethernet) printf '有线' ;;
		wifi) printf '无线' ;;
		*) printf '%s' "$1" ;;
	esac
}

dev_autoconnect() {
	nmcli -g GENERAL.AUTOCONNECT dev show "$1" 2>/dev/null || true
}

# 已保存、SSID 正好是 $1 的连接名，每行一个
wifi_saved_names() {
	local want="$1" name uuid type dev ssid
	while IFS=$'\t' read -r name uuid type dev; do
		ssid=$(nmcli -g 802-11-wireless.ssid con show "$uuid" 2>/dev/null) || continue
		[ "$ssid" = "$want" ] && printf '%s\n' "$name"
	done < <(net_con_rows wifi)
}

ensure_radio() {
	if [ "$(nmcli -t -f WIFI general 2>/dev/null)" = "enabled" ]; then
		return 0
	fi
	net_ask_yes "WiFi 无线电当前关闭，是否立即开启？" "y" || return 1
	net_run_root nmcli radio wifi on
}

##################################### 连接 / 断开 ##################################

bring_up() {
	local kind="$1" dev="$2" ac
	ac=$(dev_autoconnect "$dev")
	if [ "$ac" = "no" ]; then
		net_run_root nmcli device set ifname "$dev" autoconnect yes || return 1
		net_info "已取消「保持关闭」。若这份配置的自动连接仍是关的，拔插不会自己连，需要的话再打开「自动连接」。"
	fi
	if [ "$kind" = wifi ]; then
		run_in wifi-ctrl.sh do_up "$dev"
	else
		run_in eth-ctrl.sh do_up "$dev"
	fi
}

# 只断开这一次，或断开并关掉自动连接（插回也不会自己连）
bring_down() {
	local kind="$1" dev="$2" script choice
	if [ "$kind" = wifi ]; then
		script=wifi-ctrl.sh
	else
		script=eth-ctrl.sh
	fi
	printf '\n  1) 只断开这一次（自动连接还开着的话，可能会自己连回来）\n'
	printf '  2) 断开并保持关闭（插回网线、无线重试都不会自己连）\n'
	read -r -p "请选择（回车取消）: " choice </dev/tty || true
	case "$choice" in
		1) run_in "$script" do_down "$dev" ;;
		2) stay_off "$dev" ;;
		*) net_info "已取消" ;;
	esac
}

stay_off() {
	local dev="$1" uuid state
	uuid=$(nmcli -g GENERAL.CON-UUID dev show "$dev" 2>/dev/null || true)
	case "$uuid" in
		""|"/"|"--") uuid="" ;;
	esac
	state=$(nmcli -g GENERAL.STATE dev show "$dev" 2>/dev/null || true)
	(
		net_ssh_guard "$dev"
		net_confirm "断开 $dev，并保持关闭？之后要再用，先选「连接」。" || exit 0
		if [ -n "$uuid" ]; then
			net_run_root nmcli con mod "$uuid" connection.autoconnect no || exit 1
		fi
		net_run_root nmcli device set ifname "$dev" autoconnect no || exit 1
		case "$state" in
			*disconnected*|*unavailable*) ;;
			*) net_run_root nmcli dev disconnect "$dev" || exit 1 ;;
		esac
		net_ok "已保持关闭。要再用，选「连接」。"
	)
}

##################################### WiFi 扫描后连接 ##############################

# 已保存的直接连；没保存的问密码。0 用来填隐藏网络。
scan_and_connect() {
	local dev="$1" sel ssid security _selrow name
	ensure_radio || return 1
	net_wifi_scan "$dev" || return 1
	[ "${#_NET_SCAN[@]}" -eq 0 ] && return 0
	read -r -p "输入序号连接（已保存直接连，新网络会问密码）；0 手动填写 SSID；回车返回: " sel </dev/tty || true
	[ -z "$sel" ] && return 0
	if [ "$sel" = "0" ]; then
		run_in wifi-cfg.sh connect_hidden "$dev"
		return $?
	fi
	case "$sel" in
		*[!0-9]*) net_warn "无效序号"; return 1 ;;
	esac
	if [ "$sel" -lt 1 ] || [ "$sel" -gt "${#_NET_SCAN[@]}" ]; then
		net_warn "序号超出范围"
		return 1
	fi
	mapfile -t -d $'\t' _selrow <<<"${_NET_SCAN[$((sel-1))]}"
	ssid=${_selrow[0]}
	security=${_selrow[1]}
	if [ "$ssid" = "（隐藏网络）" ]; then
		net_warn "这个热点没有广播名字，请选 0 自己填写 SSID"
		return 1
	fi
	if net_wifi_is_saved "$ssid"; then
		local -a names=()
		mapfile -t names < <(wifi_saved_names "$ssid")
		if [ "${#names[@]}" -eq 0 ]; then
			net_err "「$ssid」标记为已保存，但没有找到对应配置"
			return 1
		fi
		name="${names[0]}"
		if [ "${#names[@]}" -gt 1 ]; then
			local i=1 n pick
			net_section "「$ssid」有多份已保存配置"
			for n in "${names[@]}"; do
				printf '  %d) %s\n' "$i" "$n"
				i=$((i+1))
			done
			read -r -p "请输入序号: " pick </dev/tty || true
			case "$pick" in
				''|*[!0-9]*) net_warn "无效序号"; return 1 ;;
			esac
			if [ "$pick" -lt 1 ] || [ "$pick" -gt "${#names[@]}" ]; then
				net_warn "序号超出范围"
				return 1
			fi
			name="${names[$((pick-1))]}"
		fi
		run_in wifi-ctrl.sh do_up "$dev" "$name"
		return $?
	fi
	local auth
	case "$security" in
		*WPA*) auth=wpa ;;
		*WEP*) auth=wep ;;
		*) auth=open ;;
	esac
	run_in wifi-cfg.sh wifi_finish_connect "$dev" "$ssid" "$auth" no
}

##################################### 网卡菜单 #####################################

menu_ethernet() {
	local dev="$1" choice
	while true; do
		printf '\n======== %s  有线 ========\n' "$dev"
		printf '  1) 状态\n'
		printf '  2) 连接\n'
		printf '  3) 断开\n'
		printf '  4) 重新连接\n'
		printf '  5) 让已改的配置立刻生效\n'
		printf '  6) 连通性测试\n'
		printf '  7) 限速（默认 MB/s 真网速）\n'
		printf '  8) 手动 IP / 网关 / DNS\n'
		printf '  9) 改回 DHCP\n'
		printf '  a) 只改 DNS\n'
		printf '  b) 自动连接 开 / 关\n'
		printf '  c) 同一网卡上多份配置，谁先连\n'
		printf '  d) 新建连接\n'
		printf '  e) 删除连接\n'
		printf '  q) 返回\n'
		read -r -p "请选择（空回车返回）: " choice </dev/tty || true
		case "$choice" in
			1) run_in eth-ctrl.sh do_status "$dev" ;;
			2) bring_up ethernet "$dev" ;;
			3) bring_down ethernet "$dev" ;;
			4) run_in eth-ctrl.sh do_reconnect "$dev" ;;
			5) run_in eth-ctrl.sh do_reapply "$dev" ;;
			6) run_in eth-ctrl.sh do_test "$dev" ;;
			7) run_in eth-ctrl.sh do_limit "$dev" ;;
			8) run_in eth-cfg.sh menu_static "$dev" ;;
			9) run_in eth-cfg.sh menu_dhcp "$dev" ;;
			a|A) run_in eth-cfg.sh menu_dns "$dev" ;;
			b|B) run_in eth-cfg.sh menu_autoconnect ;;
			c|C) run_in eth-cfg.sh menu_priority ;;
			d|D) run_in eth-cfg.sh do_add "$dev" ;;
			e|E) run_in eth-cfg.sh do_delete ;;
			''|q|Q) return 0 ;;
			*) net_warn "无效选择: $choice" ;;
		esac
		net_pause
	done
}

menu_wifi() {
	local dev="$1" choice
	while true; do
		printf '\n======== %s  无线 ========\n' "$dev"
		printf '  WiFi 无线电: %s\n' "$(nmcli -t -f WIFI general 2>/dev/null)"
		printf '  1) 状态\n'
		printf '  2) 扫描并连接\n'
		printf '  3) 连接已保存的 WiFi\n'
		printf '  4) 断开\n'
		printf '  5) 重新连接\n'
		printf '  6) 让已改的配置立刻生效\n'
		printf '  7) 连通性测试\n'
		printf '  8) 限速（默认 MB/s 真网速）\n'
		printf '  9) 改密码 / IP / DHCP / DNS\n'
		printf '  a) 自动连接 开 / 关\n'
		printf '  b) 同一网卡上多份配置，谁先连\n'
		printf '  c) 忘记这个网络\n'
		printf '  q) 返回\n'
		read -r -p "请选择（空回车返回）: " choice </dev/tty || true
		case "$choice" in
			1) run_in wifi-ctrl.sh do_status "$dev" ;;
			2) scan_and_connect "$dev" ;;
			3) run_in wifi-ctrl.sh do_up "$dev" ;;
			4) bring_down wifi "$dev" ;;
			5) run_in wifi-ctrl.sh do_reconnect "$dev" ;;
			6) run_in wifi-ctrl.sh do_reapply "$dev" ;;
			7) run_in wifi-ctrl.sh do_test "$dev" ;;
			8) run_in wifi-ctrl.sh do_limit "$dev" ;;
			9) run_in wifi-cfg.sh menu_modify ;;
			a|A) run_in wifi-cfg.sh menu_autoconnect ;;
			b|B) run_in wifi-cfg.sh menu_priority ;;
			c|C) run_in wifi-cfg.sh do_delete ;;
			''|q|Q) return 0 ;;
			*) net_warn "无效选择: $choice" ;;
		esac
		net_pause
	done
}

menu_device() {
	local dev="$1" kind="$2"
	if [ "$kind" = wifi ]; then
		menu_wifi "$dev"
	else
		menu_ethernet "$dev"
	fi
}

##################################### 总菜单 #######################################

load_devices() {
	_NET_ALL=()
	local line
	while IFS= read -r line; do
		[ -n "$line" ] && _NET_ALL+=("ethernet"$'\t'"$line")
	done < <(net_dev_rows ethernet)
	while IFS= read -r line; do
		[ -n "$line" ] && _NET_ALL+=("wifi"$'\t'"$line")
	done < <(net_dev_rows wifi)
}

menu_radio() {
	local now
	now=$(nmcli -t -f WIFI general 2>/dev/null)
	if [ "$now" = "enabled" ]; then
		run_in wifi-ctrl.sh do_radio off
	else
		run_in wifi-ctrl.sh do_radio on
	fi
}

menu() {
	net_require_tty
	local choice i line kind dev state con ac mark
	while true; do
		load_devices
		printf '\n======== 网络 ========\n'
		if [ "${#_NET_ALL[@]}" -eq 0 ]; then
			net_err "NetworkManager 没有识别到有线或无线网卡"
		else
			i=1
			for line in "${_NET_ALL[@]}"; do
				IFS=$'\t' read -r kind dev state con <<<"$line"
				mark=""
				ac=$(dev_autoconnect "$dev")
				[ "$ac" = "no" ] && mark="保持关闭"
				printf '  %d) %-18s %-4s %-6s  %s %s\n' \
					"$i" "$dev" "$(kind_text "$kind")" "$(state_text "$state")" \
					"${con:-（无连接）}" "$mark"
				i=$((i+1))
			done
		fi
		printf '  r) WiFi 无线电 开 / 关（当前 %s）\n' "$(nmcli -t -f WIFI general 2>/dev/null)"
		printf '  h) 主机名 / DNS / hosts（hostdns）\n'
		printf '  s) 网卡开关 / 主网卡（netswitch）\n'
		printf '  e) 路由编辑（routeedit）\n'
		printf '  a) 断网急救箱（netaid）\n'
		printf '  q) 退出\n'
		read -r -p "请选择网卡（空回车退出）: " choice </dev/tty || true
		case "$choice" in
			''|q|Q) exit 0 ;;
			r|R) menu_radio; net_pause; continue ;;
			h|H)
				if command -v hostdns >/dev/null 2>&1; then
					hostdns --tui
				elif [ -x "$SCRIPT_DIR/../hostdns.sh" ]; then
					"$SCRIPT_DIR/../hostdns.sh" --tui
				else
					net_err "没有 hostdns。先运行 systweak/net/deploy.sh upgrade"
				fi
				net_pause
				continue
				;;
			s|S)
				if command -v netswitch >/dev/null 2>&1; then
					netswitch --tui
				elif [ -x "$SCRIPT_DIR/../netswitch.sh" ]; then
					"$SCRIPT_DIR/../netswitch.sh" --tui
				else
					net_err "没有 netswitch。先运行 systweak/net/deploy.sh upgrade"
				fi
				net_pause
				continue
				;;
			e|E)
				if command -v routeedit >/dev/null 2>&1; then
					routeedit --tui
				elif [ -x "$SCRIPT_DIR/../routeedit.sh" ]; then
					"$SCRIPT_DIR/../routeedit.sh" --tui
				else
					net_err "没有 routeedit。先运行 systweak/net/deploy.sh upgrade"
				fi
				net_pause
				continue
				;;
			a|A)
				if command -v netaid >/dev/null 2>&1; then
					netaid --tui
				elif [ -x "$SCRIPT_DIR/../netaid.sh" ]; then
					"$SCRIPT_DIR/../netaid.sh" --tui
				else
					net_err "没有 netaid。先运行 systweak/net/deploy.sh upgrade"
				fi
				net_pause
				continue
				;;
			*[!0-9]*) net_warn "无效选择: $choice"; net_pause; continue ;;
		esac
		if [ "$choice" -lt 1 ] || [ "$choice" -gt "${#_NET_ALL[@]}" ]; then
			net_warn "序号超出范围"
			net_pause
			continue
		fi
		IFS=$'\t' read -r kind dev state con <<<"${_NET_ALL[$((choice-1))]}"
		menu_device "$dev" "$kind"
	done
}

main() {
	net_require_nm
	case "${1:-}" in
		"" ) menu ;;
		-h|--help|help) usage ;;
		*)
			net_err "这个入口只有交互菜单。带参数的命令请用 eth-ctrl.sh / wifi-ctrl.sh / eth-cfg.sh / wifi-cfg.sh"
			echo
			usage
			exit 1
			;;
	esac
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
	main "$@"
fi
