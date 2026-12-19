#!/usr/bin/env bash
# netswitch —— 每块网卡一个开关，并可指定主网卡。无线网卡可以扫描并连接。
#
# 直接打开自带窗口。窗口标题栏的「GNOME 设置」才去开 GNOME 网络页。
# 没装 gnome-control-center 时先询问，同意了才安装。安装失败会把原因说出来。
# 命令行要只开 GNOME：netswitch --ui gnome
#
# 自带窗口只动有线和无线。有线开关是自动连接。
# 无线有两个开关：硬件是机身物理开关（内核只许看），软件是系统 Wi-Fi。
# 优先级：每块网卡各自一个数字（越小越优先）。可排成 100 / 200 / 300 …
# 「设置优先级」只改当前这块，不会把其它网卡一律改成 900。
# routeedit 选「默认上网」时自动抢第一（其它最小 metric - 1）；两边共用配置文件记 default。
# 界面显示配置值；内核若多出约 +20000 是 NM 连通性惩罚，不是写错。
# 其它网卡保持连接。VPN、隧道、回环不动。
#
# 用法：
#   sudo netswitch                    打开窗口或终端菜单（要管理员）
#   sudo netswitch --tui              强制终端菜单
#   netswitch --ui gnome              只打开 GNOME 网络设置
#   netswitch --status                看主路由、每块网卡（不用 sudo）
#   netswitch --dump                  打印网卡表
#   sudo netswitch --switch 网卡 on|off
#   sudo netswitch --primary 网卡 [优先级]
#   netswitch --wifi-list 网卡
#   netswitch --wifi-rescan 网卡
#   netswitch --wifi-connect 网卡 SSID [--hidden]
#                                     连接。密码放环境变量 NETSWITCH_WIFI_PASSWORD
#   sudo netswitch --undo
#   sudo netswitch --limit 网卡 [速率 [下行]] [-y]  限速；off 取消。-y 不再询问
#   netswitch --install               装到 ~/.local/bin/netswitch
#   netswitch --uninstall
#   netswitch --help
#
# 打开窗口请用：sudo netswitch
# 用 sudo 时配置仍写回原用户目录（~/.config/systweak/）。
# 依赖：network-manager。自带窗口优先 python3-gi（GTK3），没有则用 zenity。
# 限速用 tc（iproute2）。默认 mbps=MB/s 真网速；mbit/mb=运营商带宽。
# 一个文件拷走即可跑。
set -uo pipefail

NAME="netswitch"
SELF=$(readlink -f "$0")

die() { echo "$*" >&2; exit 1; }

owner_home() {
	if [[ -n "${NETSWITCH_HOME:-}" ]]; then
		printf '%s' "$NETSWITCH_HOME"
	elif [[ -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]]; then
		getent passwd "$SUDO_USER" | cut -d: -f6
	elif [[ -n "${PKEXEC_UID:-}" ]]; then
		getent passwd "$PKEXEC_UID" | cut -d: -f6
	else
		printf '%s' "$HOME"
	fi
}

# sudo netswitch 时，HOME/配置回到原用户，并接上他的桌面会话。
if [[ "$(id -u)" -eq 0 ]]; then
	NETSWITCH_HOME="$(owner_home)"
	export NETSWITCH_HOME
	if [[ -n "$NETSWITCH_HOME" && "$NETSWITCH_HOME" != / && -d "$NETSWITCH_HOME" ]]; then
		export HOME="$NETSWITCH_HOME"
		if [[ -z "${XAUTHORITY:-}" && -f "$NETSWITCH_HOME/.Xauthority" ]]; then
			export XAUTHORITY="$NETSWITCH_HOME/.Xauthority"
		fi
		_uid=""
		if [[ -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]]; then
			_uid="$(id -u "$SUDO_USER" 2>/dev/null || true)"
		elif [[ -n "${PKEXEC_UID:-}" ]]; then
			_uid="$PKEXEC_UID"
		fi
		if [[ -n "${_uid:-}" ]]; then
			if [[ -z "${DBUS_SESSION_BUS_ADDRESS:-}" && -S "/run/user/${_uid}/bus" ]]; then
				export DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/${_uid}/bus"
			fi
			if [[ -z "${XDG_RUNTIME_DIR:-}" && -d "/run/user/${_uid}" ]]; then
				export XDG_RUNTIME_DIR="/run/user/${_uid}"
			fi
		fi
	fi
fi

BACKUP_DIR="${SYSTWEAK_BACKUP:-$HOME/.systweak-backup}/${NAME}"
LAST="$BACKUP_DIR/last.tsv"
LIMIT_DIR_SHARED="/run/systweak-net-limit"
LIMIT_DIR_USER="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/systweak-net-limit"
LIMIT_DIR="$LIMIT_DIR_SHARED"

if [[ -z "${DBUS_SESSION_BUS_ADDRESS:-}" && -S "/run/user/$(id -u)/bus" ]]; then
	export DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$(id -u)/bus"
fi

# 打开窗口/菜单必须是管理员。没有 root 就自动 sudo 再起一次。
# 已是 root，或 sudo 免密/缓存期内 → 自动提权；否则直接要求 sudo netswitch，不弹密码框。
ensure_root() {
	[[ "$(id -u)" -eq 0 ]] && return 0
	[[ "${NETSWITCH_REEXEC:-}" == 1 ]] && die "需要管理员权限。请执行：sudo netswitch $*"
	local home
	home="$(owner_home)"
	export NETSWITCH_REEXEC=1
	export NETSWITCH_HOME="$home"
	if have sudo && sudo -n true 2>/dev/null; then
		exec sudo -n -E \
			env NETSWITCH_HOME="$home" NETSWITCH_REEXEC=1 \
			NETSWITCH_ASSUME_YES="${NETSWITCH_ASSUME_YES:-0}" \
			DISPLAY="${DISPLAY:-}" WAYLAND_DISPLAY="${WAYLAND_DISPLAY:-}" \
			XAUTHORITY="${XAUTHORITY:-}" \
			DBUS_SESSION_BUS_ADDRESS="${DBUS_SESSION_BUS_ADDRESS:-}" \
			XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-}" \
			"$SELF" "$@"
	fi
	die "需要管理员权限。请执行：sudo netswitch $*"
}

have() { command -v "$1" >/dev/null 2>&1; }

# Docker veth、网桥等在 virtual/net 下，不当成可开关的有线/无线。
is_physical_nic() {
	local name=$1 target
	target=$(readlink -f "/sys/class/net/$name" 2>/dev/null) || return 1
	[[ "$target" != *"/devices/virtual/net/"* ]]
}

have_gnome() { have gnome-control-center; }

ask_install_gnome() {
	local ans prompt
	prompt="没有 GNOME 设置（gnome-control-center）。要现在安装吗？"
	if [[ -t 0 ]]; then
		read -r -p "$prompt 输入 y 安装，其它键跳过: " ans || return 1
		[[ "$ans" == y || "$ans" == Y || "$ans" == yes || "$ans" == YES || "$ans" == 是 ]]
		return
	fi
	if [[ -n "${DISPLAY:-}" ]] && have zenity; then
		zenity --question --title="网络" --width=460 --text="$prompt" \
			--ok-label="安装" --cancel-label="不安装"
		return
	fi
	echo "没有 GNOME 设置，当前没法询问。软件包名是 gnome-control-center。" >&2
	return 1
}

install_gnome_pkg() {
	local err
	have apt-get || {
		echo "没有 apt-get，装不上。软件包名是 gnome-control-center。" >&2
		return 1
	}
	if [[ "$(id -u)" -eq 0 ]]; then
		err=$(DEBIAN_FRONTEND=noninteractive apt-get install -y gnome-control-center 2>&1) || {
			printf '%s\n' "$err" >&2
			return 1
		}
	elif [[ -n "${DISPLAY:-}" ]] && have pkexec; then
		err=$(pkexec env DEBIAN_FRONTEND=noninteractive apt-get install -y gnome-control-center 2>&1) || {
			printf '%s\n' "$err" >&2
			return 1
		}
	elif have sudo; then
		err=$(sudo DEBIAN_FRONTEND=noninteractive apt-get install -y gnome-control-center 2>&1) || {
			printf '%s\n' "$err" >&2
			return 1
		}
	else
		echo "没有 pkexec 或 sudo，不能安装。软件包名是 gnome-control-center。" >&2
		return 1
	fi
	hash -r
	if ! have_gnome; then
		echo "安装命令结束了，但还是找不到 gnome-control-center。" >&2
		[[ -n "$err" ]] && printf '%s\n' "$err" >&2
		return 1
	fi
	echo "已安装 GNOME 设置。"
}

python_bin() {
	if [[ -x /usr/bin/python3 ]]; then
		printf '%s\n' /usr/bin/python3
	else
		command -v python3 2>/dev/null || true
	fi
}

have_gtk() {
	local py
	py=$(python_bin)
	[[ -n "$py" ]] || return 1
	"$py" -c 'import gi; gi.require_version("Gtk","3.0"); from gi.repository import Gtk' >/dev/null 2>&1
}

usage() {
	cat <<EOF
用法：netswitch [选项]

  sudo netswitch                    打开窗口（要管理员）
  sudo netswitch --tui              终端菜单
  netswitch --ui gnome              只打开 GNOME 网络设置
  netswitch --status                看主路由、每块网卡
  netswitch --dump                  打印网卡表
  sudo netswitch --switch 网卡 on|off
  sudo netswitch --switch all off   一键断网
  sudo netswitch --switch all on    一键恢复
  sudo netswitch --only 网卡
  sudo netswitch --primary 网卡 [优先级]   只改这一块；多块请分别设 100/200/300
  netswitch --wifi-list 网卡
  netswitch --wifi-rescan 网卡
  netswitch --wifi-connect 网卡 SSID [--hidden]
  sudo netswitch --undo
  sudo netswitch --factory-reset    清限速+优先级+routeedit
  sudo netswitch --limit 网卡 [速率 [下行] | off] [-y]
  netswitch --install               装到 ~/.local/bin
  netswitch --uninstall
  netswitch --help

请用：sudo netswitch
优先级只改当前网卡，不会把其它一律打成 900。
界面显示配置值；内核多出约 +20000 是 NM 连通性惩罚，不是写错。
窗口大小：~/.config/systweak/netswitch.geom
撤销记录：${LAST}
EOF
}

install_path() {
	printf '%s\n' "${HOME}/.local/bin/netswitch"
}

cmd_install() {
	local dest
	[[ "$(id -u)" -eq 0 ]] && die "请用桌面用户执行：./netswitch --install"
	dest=$(install_path)
	mkdir -p "$(dirname "$dest")"
	if [[ "$SELF" == "$dest" ]] || { [[ -f "$dest" ]] && cmp -s "$SELF" "$dest"; }; then
		echo "已安装  $dest"
	else
		local updated=0
		[[ -f "$dest" ]] && updated=1
		cp -f "$SELF" "$dest"
		chmod 755 "$dest"
		if [[ "$updated" -eq 1 ]]; then
			echo "已更新  $dest"
		else
			echo "已安装  $dest"
		fi
	fi
	echo "终端里执行：netswitch"
	echo "卸掉：netswitch --uninstall"
}

cmd_uninstall() {
	local dest
	[[ "$(id -u)" -eq 0 ]] && die "请用桌面用户执行：netswitch --uninstall"
	dest=$(install_path)
	if [[ ! -e "$dest" ]]; then
		echo "没有安装：$dest"
		return 0
	fi
	if ! grep -q 'netswitch ——' "$dest" 2>/dev/null; then
		die "$dest 不是 netswitch，没有删除"
	fi
	rm -f "$dest"
	echo "已卸载  $dest"
}

# 最低优先级（数字最小）的 IPv4 默认路由。输出「metric<TAB>dev」，没有则为空。
default_route() {
	have ip || return 0
	LC_ALL=C ip -4 route show default 2>/dev/null | awk '
		{
			dev = ""; met = ""
			for (i = 1; i <= NF; i++) {
				if ($i == "dev" && i < NF) dev = $(i + 1)
				if ($i == "metric" && i < NF) met = $(i + 1)
			}
			if (dev == "") next
			if (met == "") met = 0
			print met "\t" dev
		}
	' | sort -n | awk 'NR == 1 { print; exit }'
}

# 每块网卡当前默认路由的 metric（可能多块都有）。输出「dev<TAB>metric」。
live_default_metrics() {
	have ip || return 0
	LC_ALL=C ip -4 route show default 2>/dev/null | awk '
		{
			dev = ""; met = ""
			for (i = 1; i <= NF; i++) {
				if ($i == "dev" && i < NF) dev = $(i + 1)
				if ($i == "metric" && i < NF) met = $(i + 1)
			}
			if (dev == "") next
			if (met == "") met = 0
			print dev "\t" met
		}
	'
}

# 连接配置里的 ipv4.route-metric；空 / -- / -1 表示自动。
conn_route_metric() {
	local uuid=$1 val
	[[ -n "$uuid" && "$uuid" != - ]] || return 0
	val=$(LC_ALL=C nmcli -g ipv4.route-metric connection show "$uuid" 2>/dev/null || true)
	[[ "$val" == "--" || "$val" == "-1" ]] && val=
	printf '%s' "$val"
}

dev_field() {
	local dev=$1 field=$2 val
	val=$(LC_ALL=C nmcli -g "$field" device show "$dev" 2>/dev/null || true)
	[[ "$val" == "--" ]] && val=
	printf '%s\n' "$val"
}

# up=有载波，down=明确没有，unknown=读不到（无线未关联时常读失败）。
link_state() {
	local dev=$1 c
	[[ -e "/sys/class/net/$dev/carrier" ]] || { printf '%s\n' unknown; return 0; }
	c=$(cat "/sys/class/net/$dev/carrier" 2>/dev/null) || { printf '%s\n' unknown; return 0; }
	if [[ "$c" == 1 ]]; then
		printf '%s\n' up
	else
		printf '%s\n' down
	fi
}

# 有线/无线，一行一个：device type state autoconnect name uuid gateway primary metric
# metric 用连接配置里的 ipv4.route-metric（我们写的 100/900），不用内核实时值
# （NM 连通性失败时会给默认路由 +20000，看起来像 20100/29100，容易误会）。
# 一次 nmcli 读完。逐块 device show 会在 NetworkManager 忙的时候把界面卡住。
collect_tsv() {
	local dev="" type="" state="" ac="" name="" uuid="" gw=""
	local route met pdev primary metric key val wradio whw rowhw cfgm
	local -A bound_uuid=() bound_name=()
	local bdev buuid brest bname
	while IFS= read -r line; do
		bdev=${line%%:*}
		[[ -n "$bdev" ]] || continue
		brest=${line#*:}
		buuid=${brest%%:*}
		bname=${brest#*:}
		bname=${bname//\\:/:}
		[[ -n "$buuid" ]] || continue
		bound_uuid[$bdev]=$buuid
		bound_name[$bdev]=$bname
	done < <(LC_ALL=C nmcli -t -f DEVICE,UUID,NAME connection show 2>/dev/null)
	wradio=no
	[[ "$(LC_ALL=C nmcli -g WIFI radio 2>/dev/null || true)" == enabled ]] && wradio=yes
	whw=missing
	case "$(LC_ALL=C nmcli -g WIFI-HW radio 2>/dev/null || true)" in
		enabled) whw=yes ;;
		disabled) whw=no ;;
	esac
	route=$(default_route)
	met=${route%%$'\t'*}
	pdev=${route#*$'\t'}
	[[ "$route" == "$pdev" ]] && pdev=
	flush_dev() {
		[[ -n "$dev" ]] || return 0
		case "$type" in
			ethernet|wifi) ;;
			*) dev=""; return 0 ;;
		esac
		is_physical_nic "$dev" || { dev=""; return 0; }
		[[ -z "$ac" ]] && ac=no
		if [[ -z "$uuid" && -n "${bound_uuid[$dev]:-}" ]]; then
			uuid=${bound_uuid[$dev]}
			[[ -z "$name" ]] && name=${bound_name[$dev]}
		fi
		[[ -z "$name" ]] && name=-
		[[ -z "$uuid" ]] && uuid=-
		[[ -z "$gw" ]] && gw=-
		[[ -z "$state" ]] && state=unknown
		name=${name//$'\t'/ }
		if [[ -n "$pdev" && "$dev" == "$pdev" ]]; then
			primary=yes
		else
			primary=no
		fi
		metric=-
		cfgm=$(conn_route_metric "$uuid")
		[[ -n "$cfgm" ]] && metric=$cfgm
		rowhw=-
		[[ "$type" == wifi ]] && rowhw=$whw
		printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
			"$dev" "$type" "$state" "$ac" "$name" "$uuid" "$gw" "$primary" "$metric" "$wradio" "$rowhw"
		dev=""
	}
	while IFS= read -r line || [[ -n "$line" ]]; do
		if [[ -z "$line" ]]; then
			flush_dev
			continue
		fi
		key=${line%%:*}
		val=${line#*:}
		case "$key" in
			GENERAL.DEVICE)
				[[ -n "$dev" ]] && flush_dev
				dev=$val; type=""; state=""; ac=""; name=""; uuid=""; gw=""
				;;
			GENERAL.TYPE) type=$val ;;
			GENERAL.STATE)
				state=${val#* }
				state=${state#(}
				state=${state%)}
				;;
			GENERAL.AUTOCONNECT) ac=$val ;;
			GENERAL.CONNECTION) name=$val ;;
			GENERAL.CON-UUID) uuid=$val ;;
			IP4.GATEWAY) gw=$val ;;
		esac
	done < <(LC_ALL=C nmcli -t -f GENERAL.DEVICE,GENERAL.TYPE,GENERAL.STATE,GENERAL.AUTOCONNECT,GENERAL.CONNECTION,GENERAL.CON-UUID,IP4.GATEWAY device show 2>/dev/null)
	flush_dev
}

require_device() {
	local dev=$1
	collect_tsv | awk -F '\t' -v d="$dev" '$1 == d { found = 1 } END { exit !found }' \
		|| die "没有这块有线/无线网卡：$dev"
}

require_wifi() {
	local dev=$1 type
	require_device "$dev"
	type=$(collect_tsv | awk -F '\t' -v d="$dev" '$1 == d { print $2; exit }')
	[[ "$type" == wifi ]] || die "$dev 不是无线网卡"
}

wifi_known_ssids() {
	local uuid type ssid
	while IFS=: read -r uuid type; do
		[[ "$type" == "802-11-wireless" ]] || continue
		ssid=$(LC_ALL=C nmcli -g 802-11-wireless.ssid connection show "$uuid" 2>/dev/null || true)
		[[ -n "$ssid" ]] && printf '%s\n' "$ssid"
	done < <(LC_ALL=C nmcli -t -f UUID,TYPE connection show 2>/dev/null)
}

# 输出：in_use<TAB>ssid<TAB>signal<TAB>security<TAB>known
# 同名网络只留信号最强的一条。空 SSID（隐藏网络）不列出。
wifi_list_tsv() {
	local dev=$1 ssid inuse signal security known
	local -A seen=()
	require_wifi "$dev"
	while IFS= read -r ssid; do
		[[ -n "$ssid" ]] && seen["$ssid"]=1
	done < <(wifi_known_ssids)
	while IFS=$'\t' read -r inuse ssid signal security; do
		[[ -z "$ssid" ]] && continue
		known=no
		[[ -n "${seen[$ssid]:-}" ]] && known=yes
		printf '%s\t%s\t%s\t%s\t%s\n' "$inuse" "$ssid" "$signal" "$security" "$known"
	done < <(LC_ALL=C nmcli -t -f IN-USE,SSID,SIGNAL,SECURITY device wifi list ifname "$dev" 2>/dev/null | awk '
		function take(line, a,    i, c, field, n) {
			n = 0
			field = ""
			for (i = 1; i <= length(line); i++) {
				c = substr(line, i, 1)
				if (c == "\\" && i < length(line)) {
					i++
					field = field substr(line, i, 1)
				} else if (c == ":") {
					n++
					a[n] = field
					field = ""
				} else {
					field = field c
				}
			}
			n++
			a[n] = field
			return n
		}
		{
			n = take($0, a)
			if (n < 2) next
			ssid = a[2]
			if (ssid == "") next
			gsub(/\t/, " ", ssid)
			sig = a[3] + 0
			sec = (n >= 4) ? a[4] : ""
			inuse = (a[1] ~ /\*/) ? 1 : 0
			if (!(ssid in best) || sig > sigs[ssid]) {
				best[ssid] = 1
				sigs[ssid] = sig
				secs[ssid] = sec
			}
			if (inuse) uses[ssid] = 1
		}
		END {
			for (ssid in best) {
				printf "%s\t%s\t%d\t%s\n", (uses[ssid] ? "yes" : "no"), ssid, sigs[ssid], secs[ssid]
			}
		}
	')
}

wifi_connect() {
	local dev=$1 ssid=$2 hidden=${3:-no} pass err
	local -a args=()
	require_wifi "$dev"
	[[ -n "$ssid" ]] || die "缺少无线网络名称"
	LC_ALL=C nmcli radio wifi on >/dev/null 2>&1 || die "没能打开无线"
	pass="${NETSWITCH_WIFI_PASSWORD-}"
	unset NETSWITCH_WIFI_PASSWORD
	LC_ALL=C nmcli device set "$dev" autoconnect yes >/dev/null 2>&1 || true
	args=(device wifi connect "$ssid" ifname "$dev")
	[[ -n "$pass" ]] && args+=(password "$pass")
	[[ "$hidden" == yes ]] && args+=(hidden yes)
	if ! err=$(LC_ALL=C nmcli --wait 20 "${args[@]}" 2>&1); then
		echo "$err" >&2
		die "没能连上 $ssid"
	fi
	echo "已连接 $ssid"
}

dev_uuid() {
	local uuid
	uuid=$(dev_field "$1" GENERAL.CON-UUID)
	printf '%s\n' "$uuid"
}

dev_state() {
	local dev=$1 state
	state=$(LC_ALL=C nmcli -t -f DEVICE,STATE device status 2>/dev/null | awk -F: -v d="$dev" '$1 == d { print substr($0, length(d) + 2); exit }')
	printf '%s\n' "$state"
}

list_lan_uuids() {
	local uuid type
	while IFS=: read -r uuid type; do
		case "$type" in
			802-3-ethernet|802-11-wireless) printf '%s\n' "$uuid" ;;
		esac
	done < <(LC_ALL=C nmcli -t -f UUID,TYPE connection show 2>/dev/null)
}

backup_begin() {
	mkdir -p "$BACKUP_DIR"
	printf 'kind\t%s\n' "$1" >"$LAST"
}

backup_device() {
	local dev=$1 ac state
	ac=$(dev_field "$dev" GENERAL.AUTOCONNECT)
	[[ -z "$ac" ]] && ac=no
	state=$(dev_state "$dev")
	printf 'device\t%s\t%s\t%s\n' "$dev" "$ac" "$state" >>"$LAST"
}

backup_radio() {
	local v
	v=$(LC_ALL=C nmcli -g WIFI radio 2>/dev/null || true)
	[[ "$v" == enabled ]] || v=disabled
	printf 'radio\t%s\n' "$v" >>"$LAST"
}

backup_conn() {
	local uuid=$1 m4 m6 d4 d6 n4 n6 ac
	mapfile -t vals < <(LC_ALL=C nmcli -g ipv4.route-metric,ipv6.route-metric,ipv4.dns-priority,ipv6.dns-priority,ipv4.never-default,ipv6.never-default,connection.autoconnect connection show "$uuid" 2>/dev/null || true)
	m4=${vals[0]:--1}
	m6=${vals[1]:--1}
	d4=${vals[2]:-0}
	d6=${vals[3]:-0}
	n4=${vals[4]:-no}
	n6=${vals[5]:-no}
	ac=${vals[6]:-yes}
	printf 'conn\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
		"$uuid" "$m4" "$m6" "$d4" "$d6" "$n4" "$n6" "$ac" >>"$LAST"
}

set_prop() {
	local uuid=$1 key=$2 val=$3
	if [[ "$val" == "-1" || -z "$val" ]]; then
		LC_ALL=C nmcli connection modify "$uuid" "$key" ""
	else
		LC_ALL=C nmcli connection modify "$uuid" "$key" "$val"
	fi
}

modify_metrics() {
	local uuid=$1 metric=$2 dns=$3 err
	if err=$(LC_ALL=C nmcli connection modify "$uuid" \
		ipv4.route-metric "$metric" \
		ipv6.route-metric "$metric" \
		ipv4.never-default no \
		ipv6.never-default no \
		ipv4.dns-priority "$dns" \
		ipv6.dns-priority "$dns" 2>&1); then
		return 0
	fi
	echo "$err" >&2
	LC_ALL=C nmcli connection modify "$uuid" \
		ipv4.route-metric "$metric" \
		ipv4.never-default no \
		ipv4.dns-priority "$dns"
}

switch_device() {
	local dev=$1 mode=$2 uuid state err dtype
	require_device "$dev"
	state=$(dev_state "$dev")
	[[ "$state" == unmanaged ]] && die "$dev 未由 NetworkManager 托管，没有开关。"
	dtype=$(dev_field "$dev" GENERAL.TYPE)
	uuid=$(dev_uuid "$dev")
	if [[ "${NETSWITCH_BATCH:-0}" != 1 ]]; then
		backup_begin switch
	fi
	if [[ "$dtype" == wifi ]]; then
		backup_radio
		if [[ "$mode" == off ]]; then
			LC_ALL=C nmcli radio wifi off >/dev/null 2>&1 || die "没能关闭无线"
			echo "无线已关闭。" >&2
			return 0
		fi
		LC_ALL=C nmcli radio wifi on >/dev/null 2>&1 || die "没能打开无线"
		echo "无线已打开。已保存的网络会自己连。" >&2
		return 0
	fi
	backup_device "$dev"
	[[ -n "$uuid" ]] && backup_conn "$uuid"
	if [[ "$mode" == off ]]; then
		if ! err=$(LC_ALL=C nmcli device set "$dev" autoconnect no 2>&1); then
			echo "$err" >&2
			die "没能关掉 $dev 的自动连接"
		fi
		if [[ -n "$uuid" ]]; then
			LC_ALL=C nmcli connection modify "$uuid" connection.autoconnect no \
				|| die "没能关掉 $dev 上配置的自动连接"
		fi
		if [[ "$state" == connected* || "$state" == connecting* ]]; then
			if ! err=$(LC_ALL=C nmcli --wait 8 device disconnect "$dev" 2>&1); then
				echo "$err" >&2
				die "没能断开 $dev"
			fi
		fi
		return 0
	fi
	if ! err=$(LC_ALL=C nmcli device set "$dev" autoconnect yes 2>&1); then
		echo "$err" >&2
		die "没能打开 $dev 的自动连接"
	fi
	if [[ -n "$uuid" ]]; then
		LC_ALL=C nmcli connection modify "$uuid" connection.autoconnect yes \
			|| die "没能打开 $dev 上配置的自动连接"
	fi
	if [[ "$state" == connected* ]]; then
		return 0
	fi
	# 没插网线时 device connect 会干等最多 90 秒。有线开关只表示允许自动连接，插上后再连。
	if [[ "$dtype" == ethernet && "$(link_state "$dev")" == down ]]; then
		echo "$dev 已设为自动连接。现在没插网线，插上后会自己连。" >&2
		return 0
	fi
	if [[ "$state" == unavailable* && "$dtype" != wifi ]]; then
		echo "$dev 已设为自动连接。现在没有链路，就绪后会自己连。" >&2
		return 0
	fi
	if ! LC_ALL=C nmcli --wait 8 device connect "$dev" >/dev/null 2>&1; then
		echo "$dev 已设为自动连接。现在没连上，就绪后会自己连。" >&2
		return 0
	fi
}

# 有线/无线网卡名，一行一个。
list_lan_devices() {
	local dev type
	while IFS=: read -r dev type; do
		case "$type" in
			ethernet|wifi) printf '%s\n' "$dev" ;;
		esac
	done < <(LC_ALL=C nmcli -t -f DEVICE,TYPE device status 2>/dev/null)
}

# 一键：关掉或打开全部有线/无线。无线 off 是关系统 Wi-Fi 无线电。
switch_all() {
	local mode=$1 dev type wifi_done=0
	[[ "$mode" == on || "$mode" == off ]] || die "只能是 on 或 off"
	backup_begin switch-all
	while IFS=: read -r dev type; do
		case "$type" in
			ethernet)
				# 避免每块网卡都覆盖撤销记录；批量时已在上面 backup_begin。
				NETSWITCH_BATCH=1 switch_device "$dev" "$mode" || true
				echo "$dev → $mode" >&2
				;;
			wifi)
				[[ "$wifi_done" -eq 0 ]] || continue
				wifi_done=1
				NETSWITCH_BATCH=1 switch_device "$dev" "$mode" || true
				echo "无线无线电 → $mode" >&2
				;;
		esac
	done < <(LC_ALL=C nmcli -t -f DEVICE,TYPE device status 2>/dev/null)
	if [[ "$mode" == off ]]; then
		echo "已一键断网（全部有线断开，无线关闭）。撤销：netswitch --undo" >&2
	else
		echo "已打开全部网卡自动连接 / 无线。撤销：netswitch --undo" >&2
	fi
}

# 一键：只用这块网卡，其它有线断开、无线按需关。
only_device() {
	local keep=$1 dev type keep_type wifi_done=0
	require_device "$keep"
	keep_type=$(dev_field "$keep" GENERAL.TYPE)
	backup_begin only
	# 先开目标
	NETSWITCH_BATCH=1 switch_device "$keep" on || true
	echo "$keep → on（保留）" >&2
	while IFS=: read -r dev type; do
		[[ "$dev" == "$keep" ]] && continue
		case "$type" in
			ethernet)
				NETSWITCH_BATCH=1 switch_device "$dev" off || true
				echo "$dev → off" >&2
				;;
			wifi)
				# 保留的是无线：其它无线设备一并跟系统无线电走，不必逐块关。
				# 保留的是有线：关无线无线电。
				if [[ "$keep_type" != wifi && "$wifi_done" -eq 0 ]]; then
					wifi_done=1
					NETSWITCH_BATCH=1 switch_device "$dev" off || true
					echo "无线无线电 → off" >&2
				fi
				;;
		esac
	done < <(LC_ALL=C nmcli -t -f DEVICE,TYPE device status 2>/dev/null)
	echo "已只用 $keep。撤销：netswitch --undo" >&2
}

# 全部有线/无线限速或解除。
limit_all() {
	local a=${1:-} b=${2:-} dev type n=0
	[[ -n "$a" ]] || die "用法：netswitch --limit all 速率|off"
	while IFS=: read -r dev type; do
		case "$type" in
			ethernet|wifi) ;;
			*) continue ;;
		esac
		n=$((n + 1))
		case "$a" in
			off|clear|0|OFF|CLEAR)
				NETSWITCH_ASSUME_YES=1 limit_clear "$dev" || true
				;;
			*)
				NETSWITCH_ASSUME_YES=1 limit_set "$dev" "$a" "$b" || true
				;;
		esac
	done < <(LC_ALL=C nmcli -t -f DEVICE,TYPE device status 2>/dev/null)
	[[ "$n" -gt 0 ]] || die "没有有线/无线网卡"
	echo "已处理 $n 块网卡。" >&2
}

reapply_lan() {
	local dev type state
	while IFS=: read -r dev type state; do
		case "$type" in
			ethernet|wifi) ;;
			*) continue ;;
		esac
		[[ "$state" == connected* ]] || continue
		LC_ALL=C nmcli device reapply "$dev" >/dev/null 2>&1 || true
	done < <(LC_ALL=C nmcli -t -f DEVICE,TYPE,STATE device status 2>/dev/null)
}

routeedit_cfg() {
	printf '%s\n' "${HOME}/.config/systweak/routeedit.tsv"
}

read_route_metrics() {
	local cfg line kind pri other
	ROUTE_PRI=100
	ROUTE_OTHER=900
	cfg=$(routeedit_cfg)
	[[ -f "$cfg" ]] || return 0
	while IFS= read -r line || [[ -n "$line" ]]; do
		line=${line%%#*}
		read -r kind pri other <<<"$line"
		[[ "${kind:-}" == metric ]] || continue
		[[ "${pri:-}" =~ ^[0-9]+$ && "${other:-}" =~ ^[0-9]+$ ]] || continue
		ROUTE_PRI=$pri
		ROUTE_OTHER=$other
	done <"$cfg"
}

check_priority_number() {
	local pri=$1
	[[ "$pri" =~ ^[0-9]+$ ]] || die "优先级要填数字"
	[[ "$pri" -le 99999 ]] || die "优先级要在 0 到 99999 之间。"
}

# 只记下 default（routeedit 优先级改为套用时自动算，不再写 metric 行）。
sync_routeedit_choice() {
	local dev=$1 pri=$2 cfg py
	cfg=$(routeedit_cfg)
	py=$(python_bin)
	[[ -n "$py" ]] || die "没有 python3，没能写回路由配置。"
	mkdir -p "$(dirname "$cfg")"
	"$py" - "$cfg" "$dev" <<'PY'
import pathlib, sys
path, dev = sys.argv[1:]
file = pathlib.Path(path)
file.parent.mkdir(parents=True, exist_ok=True)
text = file.read_text(encoding="utf-8") if file.is_file() else ""
lines = text.splitlines()
out = []
saw_default = False
for line in lines:
    body = line.split("#", 1)[0].strip()
    parts = body.split()
    if parts[:1] == ["default"]:
        if not saw_default:
            out.append("default " + dev)
            saw_default = True
        continue
    if parts[:1] == ["metric"]:
        # 旧格式丢掉：routeedit 已改为自动抢第一。
        continue
    out.append(line)
if not saw_default:
    out.append("default " + dev)
file.write_text("\n".join(out) + "\n", encoding="utf-8")
PY
}

phone_usb() {
	local name=$1 driver text blob path low
	driver=$(basename "$(readlink -f "/sys/class/net/$name/device/driver" 2>/dev/null)" 2>/dev/null || true)
	case "$driver" in
		ipheth|rndis_host) return 0 ;;
		cdc_ether|cdc_ncm) ;;
		*) return 1 ;;
	esac
	text=""
	for path in interface manufacturer product ../manufacturer ../product; do
		blob="/sys/class/net/$name/device/$path"
		[[ -f "$blob" ]] || continue
		text+=$(cat "$blob" 2>/dev/null || true)
		text+=$'\n'
	done
	low=$(printf '%s' "$text" | tr '[:upper:]' '[:lower:]')
	case "$low" in
		*android*|*iphone*|*ipad*|*rndis*) return 0 ;;
	esac
	return 1
}

active_phone() {
	local name type addr found=""
	while IFS=: read -r name type; do
		[[ "$type" == ethernet || "$type" == wifi ]] || continue
		phone_usb "$name" || continue
		[[ -n "$(dev_uuid "$name")" ]] || continue
		addr=$(dev_field "$name" IP4.ADDRESS)
		if [[ -n "$addr" && "$addr" != "--" ]]; then
			printf '%s\n' "$name"
			return 0
		fi
		[[ -z "$found" ]] && found=$name
	done < <(LC_ALL=C nmcli -t -f DEVICE,TYPE device status 2>/dev/null)
	[[ -n "$found" ]] || return 1
	printf '%s\n' "$found"
}

snapshot_routeedit() {
	local cfg
	cfg=$(routeedit_cfg)
	rm -f "$BACKUP_DIR/routeedit.tsv.snap" "$BACKUP_DIR/routeedit.absent"
	if [[ -f "$cfg" ]]; then
		cp -f "$cfg" "$BACKUP_DIR/routeedit.tsv.snap"
		printf 'routeedit\tfile\n' >>"$LAST"
	else
		: >"$BACKUP_DIR/routeedit.absent"
		printf 'routeedit\tabsent\n' >>"$LAST"
	fi
}

restore_routeedit_snapshot() {
	local cfg
	[[ -f "$LAST" ]] || return 0
	cfg=$(routeedit_cfg)
	if grep -q $'^routeedit\tfile$' "$LAST" && [[ -f "$BACKUP_DIR/routeedit.tsv.snap" ]]; then
		mkdir -p "$(dirname "$cfg")"
		cp -f "$BACKUP_DIR/routeedit.tsv.snap" "$cfg"
	elif grep -q $'^routeedit\tabsent$' "$LAST"; then
		rm -f "$cfg"
	fi
	rm -f "$BACKUP_DIR/routeedit.tsv.snap" "$BACKUP_DIR/routeedit.absent"
}

# 只改这一块网卡的优先级，其它网卡数字不动（才能排出 100/200/300）。
primary_device() {
	local dev=$1 pri=${2:-} uuid u state route now err dtype cfg target phone prefer=0 t_uuid cur warn=""
	require_device "$dev"
	# 兼容旧用法：第三个参数（其它=900）忽略，避免误伤多网卡排列。
	if [[ -n "${3:-}" ]]; then
		echo "提示：不再批量改其它网卡。请给每块网卡分别设优先级（如 100、200、300）。已忽略参数：${3}" >&2
	fi
	read_route_metrics
	[[ -n "$pri" ]] || pri=$ROUTE_PRI
	check_priority_number "$pri"
	state=$(dev_state "$dev")
	[[ "$state" == unmanaged ]] && die "$dev 未由 NetworkManager 托管，不能设优先级。"
	uuid=$(dev_uuid "$dev")
	[[ -n "$uuid" ]] || die "$dev 还没有连接配置。先连上一次，或在连接设置里新建。"
	cfg=$(routeedit_cfg)
	[[ -f "$cfg" ]] && grep -q '^prefer usb-phone$' "$cfg" && prefer=1
	target=$dev
	phone=""
	if [[ "$prefer" -eq 1 ]]; then
		phone=$(active_phone || true)
		if [[ -n "$phone" && -n "$(dev_uuid "$phone")" ]]; then
			target=$phone
		fi
	fi
	t_uuid=$(dev_uuid "$target")
	[[ -n "$t_uuid" ]] || die "$target 还没有连接配置。"
	# 提醒：其它已配置且数字更小或相同的网卡会并列/抢路由
	while read -r u; do
		[[ -n "$u" && "$u" != "$t_uuid" ]] || continue
		cur=$(conn_route_metric "$u")
		[[ -n "$cur" && "$cur" -le "$pri" ]] 2>/dev/null || continue
		warn+=" $u=$cur"
	done < <(list_lan_uuids)
	backup_begin primary
	snapshot_routeedit
	backup_conn "$t_uuid"
	[[ "$t_uuid" != "$uuid" ]] && backup_conn "$uuid"
	backup_device "$target"
	[[ "$target" != "$dev" ]] && backup_device "$dev"
	modify_metrics "$t_uuid" "$pri" 0 || die "没能写下 $target 的路由优先级"
	sync_routeedit_choice "$dev" "$pri"
	LC_ALL=C nmcli device set "$dev" autoconnect yes || die "没能打开 $dev 的自动连接"
	LC_ALL=C nmcli connection modify "$uuid" connection.autoconnect yes || true
	state=$(dev_state "$dev")
	if [[ "$target" == "$dev" && "$state" != connected* ]]; then
		dtype=$(dev_field "$dev" GENERAL.TYPE)
		if [[ "$dtype" == ethernet && "$(link_state "$dev")" == down ]]; then
			die "优先级已写上，但 $dev 没插网线，还不能当主路由。"
		fi
		if [[ "$dtype" == wifi ]]; then
			LC_ALL=C nmcli radio wifi on >/dev/null 2>&1 || die "没能打开无线"
		fi
		if ! err=$(LC_ALL=C nmcli --wait 8 device connect "$dev" 2>&1); then
			echo "$err" >&2
			die "优先级已写上，但 $dev 现在没连上，还不能当主路由。"
		fi
	fi
	LC_ALL=C nmcli device reapply "$target" >/dev/null 2>&1 || true
	route=$(default_route)
	now=${route#*$'\t'}
	[[ "$route" == "$now" ]] && now=
	if [[ "$now" != "$target" ]]; then
		echo "正在重新连接 $target，让优先级生效。" >&2
		if ! err=$(LC_ALL=C nmcli --wait 8 connection up "$t_uuid" 2>&1); then
			echo "$err" >&2
			die "优先级已写上，但重新连接 $target 失败。"
		fi
		LC_ALL=C nmcli device reapply "$target" >/dev/null 2>&1 || true
		route=$(default_route)
		now=${route#*$'\t'}
		[[ "$route" == "$now" ]] && now=
	fi
	if [[ -n "$warn" ]]; then
		echo "注意：以下网卡优先级 ≤ $pri，可能并列或仍更优先：$warn" >&2
		echo "若要排出先后，请分别设成例如 100、200、300。" >&2
	fi
	if [[ "$now" != "$target" ]]; then
		echo "已把 $target 优先级设为 $pri（其它网卡未改）。当前默认路由仍是 ${now:-没有}。" >&2
	elif [[ "$target" != "$dev" ]]; then
		echo "已记下 $dev；手机 USB $target 优先级 $pri（其它网卡未改）。"
	else
		echo "已把 $dev 优先级设为 $pri（只改这一块，其它网卡不动）。"
		if [[ "$prefer" -eq 1 ]]; then
			echo "手机 USB 共享优先仍开着。手机插上时会改走手机。"
		fi
	fi
	echo "已同步 default → $dev（$(routeedit_cfg)）"
}

cmd_undo() {
	local kind uuid m4 m6 d4 d6 n4 n6 ac dev state line
	[[ -f "$LAST" ]] || die "没有可撤销的操作。"
	restore_routeedit_snapshot
	kind=$(awk -F '\t' '$1 == "kind" { print $2; exit }' "$LAST")
	while IFS=$'\t' read -r line uuid m4 m6 d4 d6 n4 n6 ac; do
		[[ "$line" == conn ]] || continue
		set_prop "$uuid" ipv4.route-metric "$m4" || true
		set_prop "$uuid" ipv6.route-metric "$m6" || true
		set_prop "$uuid" ipv4.dns-priority "$d4" || true
		set_prop "$uuid" ipv6.dns-priority "$d6" || true
		set_prop "$uuid" ipv4.never-default "$n4" || true
		set_prop "$uuid" ipv6.never-default "$n6" || true
		set_prop "$uuid" connection.autoconnect "$ac" || true
	done <"$LAST"
	reapply_lan
	while IFS=$'\t' read -r line dev ac state; do
		[[ "$line" == device ]] || continue
		LC_ALL=C nmcli device set "$dev" autoconnect "$ac" >/dev/null 2>&1 || true
		if [[ "$state" == connected* || "$state" == connecting* ]]; then
			LC_ALL=C nmcli device connect "$dev" >/dev/null 2>&1 || true
		else
			LC_ALL=C nmcli device disconnect "$dev" >/dev/null 2>&1 || true
		fi
	done <"$LAST"
	while IFS=$'\t' read -r line state; do
		[[ "$line" == radio ]] || continue
		LC_ALL=C nmcli radio wifi "$state" >/dev/null 2>&1 || true
	done <"$LAST"
	rm -f "$LAST"
	echo "已撤销最近一次${kind:-操作}。"
}

routeedit_bin() {
	local b
	b="${HOME}/.local/bin/routeedit"
	if [[ -x "$b" ]]; then
		printf '%s' "$b"
		return 0
	fi
	b="$(dirname "$SELF")/routeedit.sh"
	[[ -x "$b" || -f "$b" ]] || return 1
	printf '%s' "$b"
}

# 恢复出厂：清限速、清网卡优先级（回自动）、清 routeedit 策略路由与配置。
cmd_factory_reset() {
	local u dev type re
	echo "正在恢复出厂设置（限速 / 优先级 / 策略路由）…" >&2
	# 1) 先清 routeedit（会 undo 备份的 metric；下面再统一清成自动）
	re=$(routeedit_bin || true)
	if [[ -n "$re" ]]; then
		if [[ "$(id -u)" -eq 0 ]]; then
			ROUTEEDIT_HOME="${NETSWITCH_HOME:-$HOME}" "$re" --reset >/dev/null 2>&1 || true
		elif have sudo; then
			sudo -n env ROUTEEDIT_HOME="${NETSWITCH_HOME:-$HOME}" "$re" --reset >/dev/null 2>&1 || true
		fi
	fi
	# 2) 全部限速去掉
	while IFS=: read -r dev type; do
		case "$type" in
			ethernet|wifi)
				NETSWITCH_ASSUME_YES=1 limit_clear "$dev" 2>/dev/null || true
				;;
		esac
	done < <(LC_ALL=C nmcli -t -f DEVICE,TYPE device status 2>/dev/null)
	# 3) 所有有线/无线连接的 metric / dns 优先级恢复自动（在 routeedit undo 之后）
	while read -r u; do
		[[ -n "$u" ]] || continue
		LC_ALL=C nmcli connection modify "$u" \
			ipv4.route-metric "" ipv6.route-metric "" \
			ipv4.dns-priority 0 ipv6.dns-priority 0 \
			ipv4.never-default no ipv6.never-default no >/dev/null 2>&1 \
			|| LC_ALL=C nmcli connection modify "$u" \
				ipv4.route-metric "" ipv4.dns-priority 0 ipv4.never-default no >/dev/null 2>&1 \
			|| true
	done < <(list_lan_uuids)
	mkdir -p "$(dirname "$(routeedit_cfg)")"
	cat >"$(routeedit_cfg)" <<'EOF'
# systweak routeedit — 出厂空配置（不改默认路由）
# 选了 default 时 routeedit 会自动抢第一（其它最小 metric - 1）
default -
EOF
	reapply_lan
	rm -f "$LAST"
	echo "已恢复出厂：限速已清，网卡优先级已回自动，routeedit 策略路由已去掉。"
	echo "配置模板：$(routeedit_cfg)（无 default）"
}

cmd_status() {
	local route met dev line d type state ac name uuid gw primary metric radio hw hwlabel swlabel
	route=$(default_route)
	if [[ -n "$route" ]]; then
		met=${route%%$'\t'*}
		dev=${route#*$'\t'}
		echo "主路由：$dev  优先级 $met（数字越小越优先）"
	else
		echo "主路由：没有 IPv4 默认路由"
	fi
	echo
	while IFS=$'\t' read -r d type state ac name uuid gw primary metric radio hw; do
		[[ "$type" == ethernet ]] && type=有线 || type=无线
		case "$state" in
			connected) state=已连接 ;;
			disconnected) state=未连接 ;;
			unavailable) state=未就绪 ;;
			unmanaged) state=未托管 ;;
			connecting) state=连接中 ;;
		esac
		[[ "$ac" == yes ]] && ac=自动连接 || ac=不自动连接
		[[ "$name" == - ]] && name=无配置
		[[ "$metric" == - || -z "$metric" ]] && metric=自动 || metric="优先级 $metric"
		if [[ "$type" == 无线 ]]; then
			case "$hw" in
				yes) hwlabel=硬件开 ;;
				no) hwlabel=硬件关 ;;
				*) hwlabel=无硬件开关 ;;
			esac
			if [[ "$radio" == yes ]]; then swlabel=软件开; else swlabel=软件关; fi
			if [[ "$hw" == yes && "$radio" == yes ]]; then
				line="$d  $type  $hwlabel  $swlabel  $state  $name  $metric"
			else
				line="$d  $type  $hwlabel  $swlabel  $metric"
			fi
		else
			line="$d  $type  $state  $ac  $name  $metric"
		fi
		[[ "$primary" == yes ]] && line+="  主路由"
		echo "$line"
	done < <(collect_tsv)
}

cmd_dump() {
	local d type state ac name uuid gw primary metric radio hw
	while IFS=$'\t' read -r d type state ac name uuid gw primary metric radio hw; do
		printf '%s  %s  %s  autoconnect=%s  primary=%s  metric=%s  %s\n' \
			"$d" "$type" "$state" "$ac" "$primary" "$metric" "$name"
	done < <(collect_tsv)
}

##################################### 限速（tc） ###################################

tc_bin() {
	if have tc; then command -v tc
	elif [[ -x /sbin/tc ]]; then printf '%s' /sbin/tc
	elif [[ -x /usr/sbin/tc ]]; then printf '%s' /usr/sbin/tc
	else return 1
	fi
}

ip_bin() {
	if have ip; then command -v ip
	elif [[ -x /sbin/ip ]]; then printf '%s' /sbin/ip
	elif [[ -x /usr/sbin/ip ]]; then printf '%s' /usr/sbin/ip
	else return 1
	fi
}

# 优先用已安装的 netswitch（与 sudoers 路径一致）；开发态则用当前脚本。
limit_elev_bin() {
	local b="${HOME}/.local/bin/netswitch"
	if [[ -x "$b" ]]; then
		printf '%s' "$b"
	else
		printf '%s' "$SELF"
	fi
}

# 限速提权：优先免密 sudo -n（sudo ./deploy.sh install 已写入 sudoers）。
run_limit_root() {
	local bin probe
	bin=$(limit_elev_bin)
	if [[ "$(id -u)" -eq 0 ]]; then
		"$SELF" --limit-root "$@"
		return
	fi
	if have sudo; then
		# sudoers 只放行 --limit-root，不放行 true；用探针看免密是否通。
		probe=$(sudo -n "$bin" --limit-root 2>&1) || true
		if [[ "$probe" != *"password is required"* && "$probe" != *"a password is required"* && "$probe" != *"a terminal is required"* ]]; then
			sudo -n "$bin" --limit-root "$@"
			return
		fi
	fi
	if [[ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]] && have pkexec; then
		pkexec "$bin" --limit-root "$@"
	elif have sudo; then
		sudo "$bin" --limit-root "$@"
	else
		die "限速需要管理员权限。请先：sudo $(dirname "$SELF")/deploy.sh install"
	fi
}

limit_ifb_name() { printf '%.15s' "i$1"; }

limit_state_basename() {
	printf '%s' "$(printf '%s' "$1" | tr '/ ' '__')"
}

limit_state_file() {
	printf '%s/%s' "$LIMIT_DIR_SHARED" "$(limit_state_basename "$1")"
}

limit_state_file_user() {
	printf '%s/%s' "$LIMIT_DIR_USER" "$(limit_state_basename "$1")"
}

# 结果：LIMIT_TC / LIMIT_KBIT / LIMIT_HUMAN
LIMIT_TC=""; LIMIT_KBIT=0; LIMIT_HUMAN=""
parse_rate() {
	local raw num unit
	LIMIT_TC=""; LIMIT_KBIT=0; LIMIT_HUMAN=""
	raw=$(printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')
	[[ -n "$raw" ]] || return 1
	[[ "$raw" =~ ^([0-9]+(\.[0-9]+)?)([a-z]+)$ ]] || return 1
	num="${BASH_REMATCH[1]}"
	unit="${BASH_REMATCH[3]}"
	case "$unit" in
		kb|k|kbit)
			LIMIT_TC="${num}kbit"
			LIMIT_KBIT=$(awk -v n="$num" 'BEGIN{printf "%d", n+0.5}')
			LIMIT_HUMAN="${num} Kbit/s（带宽）"
			;;
		mb|m|mbit)
			LIMIT_TC="${num}mbit"
			LIMIT_KBIT=$(awk -v n="$num" 'BEGIN{printf "%d", n*1000+0.5}')
			LIMIT_HUMAN="${num} Mbit/s（带宽）"
			;;
		kbps)
			LIMIT_TC="${num}kbps"
			LIMIT_KBIT=$(awk -v n="$num" 'BEGIN{printf "%d", n*8+0.5}')
			LIMIT_HUMAN="${num} KB/s（真网速）"
			;;
		mbps)
			LIMIT_TC="${num}mbps"
			LIMIT_KBIT=$(awk -v n="$num" 'BEGIN{printf "%d", n*8000+0.5}')
			LIMIT_HUMAN="${num} MB/s（真网速）"
			;;
		*) return 1 ;;
	esac
	[[ "$LIMIT_KBIT" -ge 1 ]] 2>/dev/null || return 1
	return 0
}

limit_burst() {
	local kbit=$1 b
	b=$((kbit / 8))
	[[ "$b" -lt 32 ]] && b=32
	[[ "$b" -gt 2048 ]] && b=2048
	printf '%skbit' "$b"
}

limit_parse_tc_rate() {
	local line=$1 num unit
	LIMIT_TC_RATE=""
	[[ "$line" =~ rate[[:space:]]+([0-9]+(\.[0-9]+)?)([KMGkmg]?[Bb]it|[KkMm]bps) ]] || return 1
	num="${BASH_REMATCH[1]}"
	unit=$(printf '%s' "${BASH_REMATCH[3]}" | tr '[:upper:]' '[:lower:]')
	case "$unit" in
		bit) LIMIT_TC_RATE="${num}bit" ;;
		kbit) LIMIT_TC_RATE="${num}kbit" ;;
		mbit) LIMIT_TC_RATE="${num}mbit" ;;
		gbit) LIMIT_TC_RATE=$(awk -v n="$num" 'BEGIN{printf "%gmbit", n*1000}') ;;
		kbps) LIMIT_TC_RATE="${num}kbps" ;;
		mbps) LIMIT_TC_RATE="${num}mbps" ;;
		*) return 1 ;;
	esac
	return 0
}

# 取某块网卡的 root 或 ingress qdisc 那一行。
# 旧版 iproute2（如麒麟 ss200127）的 `tc qdisc show` 不接受 root 子参数
# （报 What is "root"?），只能整体列出后再按字段挑。
limit_tc_qdisc_line() {
	local dev=$1 kind=${2:-root} tcbin
	tcbin=$(tc_bin) || return 1
	"$tcbin" qdisc show dev "$dev" 2>/dev/null | awk -v k="$kind" '
		$1 != "qdisc" { next }
		k == "root" {
			for (i = 1; i <= NF; i++) if ($i == "root") { print; exit }
		}
		k == "ingress" {
			if ($2 == "ingress") { print; exit }
		}
	'
}

# 无 ifb 时下行在 ingress police 过滤器里，从 filter 抠 rate。
limit_probe_police_rate() {
	local dev=$1 tcbin blob
	tcbin=$(tc_bin) || return 1
	blob=$("$tcbin" filter show dev "$dev" parent ffff: 2>/dev/null | tr '\n' ' ')
	[[ "$blob" =~ police[[:space:]].*rate[[:space:]]+([0-9]+(\.[0-9]+)?)([KMGkmg]?[Bb]it|[KkMm]bps) ]] || return 1
	limit_parse_tc_rate "rate ${BASH_REMATCH[1]}${BASH_REMATCH[3]}"
}

limit_probe_tc() {
	local dev=$1 tcbin ifb root_line ifb_line
	LIMIT_UP=""; LIMIT_DOWN=""; LIMIT_IFB=""; LIMIT_SOURCE=""
	tcbin=$(tc_bin) || return 1
	root_line=$(limit_tc_qdisc_line "$dev" root || true)
	[[ "$root_line" == *tbf* ]] || return 1
	limit_parse_tc_rate "$root_line" || return 1
	LIMIT_UP="$LIMIT_TC_RATE"
	ifb=$(limit_ifb_name "$dev")
	if [[ -d "/sys/class/net/$ifb" ]]; then
		ifb_line=$(limit_tc_qdisc_line "$ifb" root || true)
		if [[ "$ifb_line" == *tbf* ]] && limit_parse_tc_rate "$ifb_line"; then
			LIMIT_DOWN="$LIMIT_TC_RATE"
			LIMIT_IFB="$ifb"
		fi
	fi
	if [[ -z "$LIMIT_DOWN" ]]; then
		if [[ -n "$(limit_tc_qdisc_line "$dev" ingress || true)" ]]; then
			if limit_probe_police_rate "$dev"; then
				LIMIT_DOWN="$LIMIT_TC_RATE"
			else
				LIMIT_DOWN="$LIMIT_UP"
			fi
		fi
	fi
	LIMIT_SOURCE=tc
	return 0
}

limit_read_state() {
	local f
	LIMIT_UP=""; LIMIT_DOWN=""; LIMIT_IFB=""
	NET_LIMIT_UP=""; NET_LIMIT_DOWN=""; NET_LIMIT_IFB=""
	LIMIT_SOURCE=""
	for f in "$(limit_state_file "$1")" "$(limit_state_file_user "$1")"; do
		[[ -f "$f" ]] || continue
		# shellcheck disable=SC1090
		. "$f"
		LIMIT_UP="${LIMIT_UP:-${NET_LIMIT_UP:-}}"
		LIMIT_DOWN="${LIMIT_DOWN:-${NET_LIMIT_DOWN:-}}"
		LIMIT_IFB="${LIMIT_IFB:-${NET_LIMIT_IFB:-}}"
		if [[ -n "$LIMIT_UP" || -n "$LIMIT_DOWN" ]]; then
			LIMIT_SOURCE=state
			return 0
		fi
	done
	return 1
}

limit_live_tbf() {
	limit_tc_qdisc_line "$1" root | grep -q tbf
}

limit_current() {
	local up down ifb
	if limit_read_state "$1"; then
		up=$LIMIT_UP; down=$LIMIT_DOWN; ifb=$LIMIT_IFB
		if limit_live_tbf "$1"; then
			LIMIT_UP=$up; LIMIT_DOWN=$down; LIMIT_IFB=$ifb; LIMIT_SOURCE=state
			return 0
		fi
		# 状态文件过期（限速已不在内核里）
		LIMIT_UP=""; LIMIT_DOWN=""; LIMIT_IFB=""; LIMIT_SOURCE=""
	fi
	limit_probe_tc "$1"
}

limit_write_state_files() {
	local dev=$1 up=$2 down=$3 ifb=$4 body
	body=$(cat <<EOF
LIMIT_UP='$up'
LIMIT_DOWN='$down'
LIMIT_IFB='$ifb'
NET_LIMIT_UP='$up'
NET_LIMIT_DOWN='$down'
NET_LIMIT_IFB='$ifb'
EOF
)
	mkdir -p "$LIMIT_DIR_SHARED"
	chmod 755 "$LIMIT_DIR_SHARED" 2>/dev/null || true
	printf '%s\n' "$body" >"$(limit_state_file "$dev")"
	chmod 644 "$(limit_state_file "$dev")" 2>/dev/null || true
	# 顺带写用户目录（root 时可能写到 /root，无妨；用户侧还有共享目录可读）
	if [[ -n "${SUDO_USER:-}" ]]; then
		local uh
		uh=$(getent passwd "$SUDO_USER" 2>/dev/null | cut -d: -f6 || true)
		if [[ -n "$uh" ]]; then
			mkdir -p "$uh/.cache/systweak-net-limit" 2>/dev/null || true
		fi
	fi
}

limit_clear_state_files() {
	local dev=$1
	rm -f "$(limit_state_file "$dev")" 2>/dev/null || true
	rm -f "$(limit_state_file_user "$dev")" 2>/dev/null || true
}

limit_status_text() {
	local up down
	if limit_current "$1"; then
		up="${LIMIT_UP:-}"
		down="${LIMIT_DOWN:-}"
		if [[ -n "$up" && -n "$down" && "$up" != "$down" ]]; then
			printf '上行 %s · 下行 %s' "$up" "$down"
		elif [[ -n "$up" ]]; then
			printf '%s' "$up"
		elif [[ -n "$down" ]]; then
			printf '下行 %s' "$down"
		fi
	fi
}

# 给 GUI：可解析的当前限速。up=… down=… source=state|tc
limit_query() {
	local dev=$1
	if limit_current "$dev"; then
		printf 'up=%s\n' "${LIMIT_UP:-}"
		printf 'down=%s\n' "${LIMIT_DOWN:-}"
		printf 'ifb=%s\n' "${LIMIT_IFB:-}"
		printf 'source=%s\n' "${LIMIT_SOURCE:-}"
		return 0
	fi
	printf 'up=\n'
	printf 'down=\n'
	printf 'ifb=\n'
	printf 'source=\n'
	return 0
}

limit_show() {
	local dev=$1 root_line ingress_line cur
	tc_bin >/dev/null || die "没有 tc（请安装 iproute2）"
	cur=$(limit_status_text "$dev")
	root_line=$(limit_tc_qdisc_line "$dev" root || true)
	ingress_line=$(limit_tc_qdisc_line "$dev" ingress || true)
	echo "限速（$dev）：${cur:-无}"
	[[ -n "${LIMIT_SOURCE:-}" ]] && echo "  来源    : $LIMIT_SOURCE"
	echo "  tc root   : ${root_line:-（无）}"
	echo "  tc ingress: ${ingress_line:-（无）}"
	echo "  说明：重启后失效。mbps=MB/s 真网速；mbit=运营商带宽"
}

# 仅 root：真正改 tc + 写共享状态。由 run_limit_root 调用。
cmd_limit_root() {
	local op=${1:-} dev=${2:-}
	local tcbin ipbin ifb
	[[ "$(id -u)" -eq 0 ]] || die "内部命令 --limit-root 需要 root"
	tcbin=$(tc_bin) || die "没有 tc（请安装 iproute2）"
	ipbin=$(ip_bin) || die "没有 ip（请安装 iproute2）"
	case "$op" in
		clear)
			[[ -n "$dev" ]] || die "用法：--limit-root clear 网卡 [ifb]"
			ifb=${3:-$(limit_ifb_name "$dev")}
			"$tcbin" filter del dev "$dev" parent ffff: 2>/dev/null || true
			"$tcbin" qdisc del dev "$dev" ingress 2>/dev/null || true
			"$tcbin" qdisc del dev "$dev" root 2>/dev/null || true
			if [[ -d "/sys/class/net/$ifb" ]]; then
				"$tcbin" qdisc del dev "$ifb" root 2>/dev/null || true
				"$ipbin" link set "$ifb" down 2>/dev/null || true
				"$ipbin" link delete "$ifb" type ifb 2>/dev/null || true
			fi
			limit_clear_state_files "$dev"
			;;
		set)
			local up_tc=$3 down_tc=$4 burst_up=$5 burst_down=$6
			[[ -n "$dev" && -n "$up_tc" && -n "$down_tc" && -n "$burst_up" && -n "$burst_down" ]] \
				|| die "用法：--limit-root set 网卡 上行 下行 burst上 burst下"
			[[ "$dev" =~ ^[a-zA-Z0-9._-]+$ ]] || die "网卡名不合法"
			[[ "$up_tc" =~ ^[0-9.]+[a-z]+$ && "$down_tc" =~ ^[0-9.]+[a-z]+$ ]] || die "速率不合法"
			ifb=$(limit_ifb_name "$dev")
			"$tcbin" filter del dev "$dev" parent ffff: 2>/dev/null || true
			"$tcbin" qdisc del dev "$dev" ingress 2>/dev/null || true
			"$tcbin" qdisc del dev "$dev" root 2>/dev/null || true
			if [[ -d "/sys/class/net/$ifb" ]]; then
				"$tcbin" qdisc del dev "$ifb" root 2>/dev/null || true
				"$ipbin" link set "$ifb" down 2>/dev/null || true
				"$ipbin" link delete "$ifb" type ifb 2>/dev/null || true
			fi
			"$tcbin" qdisc replace dev "$dev" root handle 1: tbf rate "$up_tc" burst "$burst_up" latency 400ms
			modprobe ifb 2>/dev/null || true
			local down_ok=0 ifb_used=""
			if "$ipbin" link add "$ifb" type ifb 2>/dev/null || [[ -d "/sys/class/net/$ifb" ]]; then
				"$ipbin" link set "$ifb" up
				if "$tcbin" qdisc replace dev "$dev" handle ffff: ingress \
					&& "$tcbin" filter add dev "$dev" parent ffff: protocol all u32 match u32 0 0 action mirred egress redirect dev "$ifb" \
					&& "$tcbin" qdisc replace dev "$ifb" root handle 1: tbf rate "$down_tc" burst "$burst_down" latency 400ms; then
					down_ok=1
					ifb_used=$ifb
				else
					"$tcbin" filter del dev "$dev" parent ffff: 2>/dev/null || true
					"$tcbin" qdisc del dev "$dev" ingress 2>/dev/null || true
					"$tcbin" qdisc del dev "$ifb" root 2>/dev/null || true
					"$ipbin" link set "$ifb" down 2>/dev/null || true
					"$ipbin" link delete "$ifb" type ifb 2>/dev/null || true
				fi
			fi
			if [[ "$down_ok" -ne 1 ]]; then
				if "$tcbin" qdisc replace dev "$dev" handle ffff: ingress \
					&& "$tcbin" filter add dev "$dev" parent ffff: protocol all u32 match u32 0 0 police rate "$down_tc" burst "$burst_down" drop flowid :1; then
					down_ok=1
				fi
			fi
			if [[ "$down_ok" -ne 1 ]]; then
				limit_write_state_files "$dev" "$up_tc" "" ""
				printf 'down_ok=0\n'
			else
				limit_write_state_files "$dev" "$up_tc" "$down_tc" "$ifb_used"
				printf 'down_ok=1\n'
			fi
			printf 'ifb=%s\n' "$ifb_used"
			;;
		*)
			die "用法：--limit-root set|clear …"
			;;
	esac
}

limit_clear() {
	local dev=$1 ifb=""
	tc_bin >/dev/null || die "没有 tc（请安装 iproute2）"
	[[ -d "/sys/class/net/$dev" ]] || die "没有网卡 $dev"
	if limit_read_state "$dev"; then
		ifb="${LIMIT_IFB:-}"
	fi
	[[ -z "$ifb" ]] && ifb=$(limit_ifb_name "$dev")
	run_limit_root clear "$dev" "$ifb" || die "清除限速失败"
	# 用户目录残留也清掉（无 root 权限时）
	rm -f "$(limit_state_file_user "$dev")" 2>/dev/null || true
	echo "已清除 $dev 的限速。" >&2
}

limit_set() {
	local dev=$1 up_raw=$2 down_raw=${3:-}
	local up_tc down_tc up_kbit down_kbit up_human down_human
	local burst_up burst_down out

	tc_bin >/dev/null || die "没有 tc（请安装 iproute2）"
	[[ -d "/sys/class/net/$dev" ]] || die "没有网卡 $dev"
	parse_rate "$up_raw" || die "上行速率不合法：$up_raw（例：1mbps、500kbps、8mbit）"
	up_tc=$LIMIT_TC; up_kbit=$LIMIT_KBIT; up_human=$LIMIT_HUMAN
	[[ -z "$down_raw" ]] && down_raw=$up_raw
	parse_rate "$down_raw" || die "下行速率不合法：$down_raw"
	down_tc=$LIMIT_TC; down_kbit=$LIMIT_KBIT; down_human=$LIMIT_HUMAN
	burst_up=$(limit_burst "$up_kbit")
	burst_down=$(limit_burst "$down_kbit")

	if [[ "${NETSWITCH_ASSUME_YES:-0}" != 1 && -t 0 ]]; then
		local ans
		printf '对 %s 限速：上行 %s，下行 %s。确认？ [y/N]: ' "$dev" "$up_human" "$down_human" >&2
		read -r ans || true
		case "$ans" in y|Y|yes|YES) ;; *) echo "已取消。" >&2; return 1 ;; esac
	fi

	out=$(run_limit_root set "$dev" "$up_tc" "$down_tc" "$burst_up" "$burst_down") || die "设置限速失败"
	# 再写一份用户可见状态（共享目录已由 root 写好）
	mkdir -p "$LIMIT_DIR_USER" 2>/dev/null || true
	cat >"$(limit_state_file_user "$dev")" 2>/dev/null <<EOF || true
LIMIT_UP='$up_tc'
LIMIT_DOWN='$down_tc'
LIMIT_IFB='$(printf '%s\n' "$out" | sed -n 's/^ifb=//p' | tail -1)'
NET_LIMIT_UP='$up_tc'
NET_LIMIT_DOWN='$down_tc'
NET_LIMIT_IFB='$(printf '%s\n' "$out" | sed -n 's/^ifb=//p' | tail -1)'
EOF
	if printf '%s\n' "$out" | grep -q '^down_ok=0$'; then
		echo "已限速 $dev：上行 $up_human（下行未设置成功）" >&2
	else
		echo "已限速 $dev：上行 $up_human，下行 $down_human" >&2
	fi
}

cmd_limit() {
	local dev=${1:-} a=${2:-} b=${3:-}
	[[ -n "$dev" ]] || die "用法：netswitch --limit 网卡|all [速率 [下行] | off]"
	if [[ "$dev" == all || "$dev" == ALL ]]; then
		limit_all "$a" "$b"
		return 0
	fi
	require_device "$dev"
	if [[ -z "$a" ]]; then
		limit_show "$dev"
		return 0
	fi
	case "$a" in
		off|clear|0|OFF|CLEAR)
			limit_clear "$dev"
			;;
		*)
			limit_set "$dev" "$a" "$b"
			;;
	esac
}

zenity_pick_unit() {
	local title=$1
	zenity --list --title="$title" --text="选单位（只填数字）。默认真网速 MB/s，不是运营商 Mbit。" \
		--column="单位" --column="含义" --print-column=1 --width=460 --height=280 \
		mbps "MB/s（真网速，如下载 1MB/s）" \
		kbps "KB/s（真网速）" \
		mbit "Mbit/s（运营商带宽）" \
		kbit "Kbit/s（运营商带宽）" \
		2>/dev/null
}

zenity_ask_rate() {
	local title=$1 def_num=${2:-1} num unit
	num=$(zenity --entry --title="$title" --text="只填数字（默认再选 MB/s 真网速）：" --entry-text="$def_num" 2>/dev/null) || return 1
	num=$(printf '%s' "$num" | tr -d '[:space:]')
	[[ "$num" =~ ^[0-9]+([.][0-9]+)?$ ]] || {
		zenity --error --title="$title" --text="要填数字，例如 1。" 2>/dev/null || true
		return 1
	}
	unit=$(zenity_pick_unit "$title") || return 1
	[[ -n "$unit" ]] || return 1
	printf '%s%s\n' "$num" "$unit"
}

zenity_limit() {
	local dev=$1 choice up down cur
	cur=$(limit_status_text "$dev")
	[[ -z "$cur" ]] && cur=无
	choice=$(zenity --list --title="限速 - $dev" \
		--text="当前：<b>$cur</b>\n只填数字，单位用下拉/列表选。重启后失效。" \
		--column="操作" --width=460 --height=260 \
		"设置限速（上下行相同）" \
		"分别设置上行 / 下行" \
		"取消限速" \
		2>/dev/null) || return 0
	case "$choice" in
		"设置限速（上下行相同）")
			up=$(zenity_ask_rate "限速 - $dev" 1) || return 0
			NETSWITCH_ASSUME_YES=1 limit_set "$dev" "$up" || true
			;;
		"分别设置上行 / 下行")
			up=$(zenity_ask_rate "上行 - $dev" 1) || return 0
			down=$(zenity_ask_rate "下行 - $dev" 1) || return 0
			NETSWITCH_ASSUME_YES=1 limit_set "$dev" "$up" "$down" || true
			;;
		"取消限速")
			zenity --question --title="限速" --text="取消 $dev 的限速？" \
				--ok-label="取消限速" --cancel-label="返回" 2>/dev/null || return 0
			limit_clear "$dev" || true
			;;
	esac
}

open_gnome() {
	if ! have_gnome; then
		if ! ask_install_gnome; then
			echo "没有安装 GNOME 设置。" >&2
			return 1
		fi
		install_gnome_pkg || return 1
	fi
	# 不等窗口出现。以前会把 /proc 扫好几遍，按钮要等到设置窗口出来才恢复。
	XDG_CURRENT_DESKTOP=GNOME setsid -f gnome-control-center network >/dev/null 2>&1 \
		|| die "没能启动 GNOME 网络设置。"
	echo "已打开 GNOME 网络设置。"
}

state_cn() {
	case "$1" in
		connected) echo "已连接" ;;
		disconnected) echo "未连接" ;;
		unavailable) echo "未就绪" ;;
		unmanaged) echo "未托管" ;;
		connecting) echo "连接中" ;;
		deactivating) echo "断开中" ;;
		*) echo "$1" ;;
	esac
}

zenity_wifi() {
	local dev=$1 rows=() inuse ssid signal security known sel pass= hidden=no
	rows=()
	while IFS=$'\t' read -r inuse ssid signal security known; do
		[[ -z "$ssid" ]] && continue
		[[ "$inuse" == yes ]] && inuse=已连接 || inuse=
		[[ "$known" == yes ]] && known=已保存 || known=
		rows+=("$ssid" "$signal" "$security" "$known" "$inuse")
	done < <(wifi_list_tsv "$dev")
	if [[ ${#rows[@]} -eq 0 ]]; then
		zenity --error --title="无线网络" --width=420 --text="没有扫到无线网络。" 2>/dev/null || true
		return 1
	fi
	rows+=("（隐藏网络）" "" "" "" "")
	sel=$(zenity --list --title="无线网络 - $dev" \
		--text="选择要连接的网络。" \
		--column="名称" --column="信号" --column="加密" --column="已保存" --column="状态" \
		--width=640 --height=420 --print-column=1 \
		"${rows[@]}" 2>/dev/null) || return 0
	[[ -z "${sel:-}" ]] && return 0
	if [[ "$sel" == "（隐藏网络）" ]]; then
		ssid=$(zenity --entry --title="隐藏网络" --text="网络名称：" 2>/dev/null) || return 0
		[[ -z "${ssid:-}" ]] && return 0
		hidden=yes
		sel=$ssid
	fi
	security=$(wifi_list_tsv "$dev" | awk -F '\t' -v s="$sel" '$2 == s { print $4; exit }')
	known=$(wifi_list_tsv "$dev" | awk -F '\t' -v s="$sel" '$2 == s { print $5; exit }')
	if [[ "$hidden" == yes || ( "$known" != yes && "$security" != "" && "$security" != "--" && "$security" != none && "$security" != open ) ]]; then
		pass=$(zenity --entry --title="连接到 $sel" --text="密码：" --hide-text 2>/dev/null) || return 0
		NETSWITCH_WIFI_PASSWORD=$pass
	fi
	wifi_connect "$dev" "$sel" "$hidden"
	unset NETSWITCH_WIFI_PASSWORD
}

ask_primary_metrics() {
	local dev=$1 text pri cur
	cur=$(conn_route_metric "$(dev_uuid "$dev")")
	[[ -n "$cur" ]] || { read_route_metrics; cur=$ROUTE_PRI; }
	if [[ -n "${DISPLAY:-}" ]] && have zenity; then
		text=$(zenity --entry --title="优先级 - $dev" \
			--text="只改 $dev，其它网卡不动。数字越小越优先。多块请分别设 100、200、300。" \
			--entry-text="$cur" 2>/dev/null) || return 0
		pri=$(printf '%s' "$text" | tr -d '[:space:]')
		if [[ ! "$pri" =~ ^[0-9]+$ ]]; then
			zenity --error --title="优先级" --text="要填数字，例如 100" 2>/dev/null || true
			return 0
		fi
		primary_device "$dev" "$pri"
		return 0
	fi
	primary_device "$dev" "$cur"
}

zenity_loop() {
	local rows=() dev type state ac name uuid gw primary metric sel choice
	while true; do
		rows=()
		while IFS=$'\t' read -r dev type state ac name uuid gw primary metric; do
			[[ "$type" == ethernet ]] && type=有线 || type=无线
			[[ "$primary" == yes ]] && primary=主 || primary=
			[[ "$name" == - ]] && name=
			[[ "$metric" == - || -z "$metric" ]] && metric=自动
			rows+=("$([[ ${#rows[@]} -eq 0 ]] && echo TRUE || echo FALSE)" \
				"$dev" "$type" "$(state_cn "$state")" "$primary" "$metric" "$name")
		done < <(collect_tsv)
		if [[ ${#rows[@]} -eq 0 ]]; then
			zenity --error --title="网卡" --width=420 --text="没有找到有线或无线网卡。" 2>/dev/null || true
			return 1
		fi
		sel=$(zenity --list --radiolist --title="网卡" \
			--text="选择网卡。数字越小越优先；设优先级只改这一块。" \
			--column="" --column="网卡" --column="类型" --column="状态" --column="主" --column="优先级" --column="配置" \
			--width=780 --height=320 --print-column=2 \
			"${rows[@]}" 2>/dev/null) || return 0
		[[ -z "${sel:-}" ]] && return 0
		choice=$(zenity --list --title="网卡 - $sel" --text="对 <b>$sel</b>：" \
			--column="操作" --width=420 --height=320 \
			"打开（允许自动连接）" \
			"关掉（不再自动连接）" \
			"设置优先级" \
			"限速" \
			"扫描并连接无线网络" \
			"连接设置" \
			2>/dev/null) || return 0
		case "$choice" in
			"打开（允许自动连接）") switch_device "$sel" on || true ;;
			"关掉（不再自动连接）") switch_device "$sel" off || true ;;
			"设置优先级") ask_primary_metrics "$sel" || true ;;
			"限速") zenity_limit "$sel" || true ;;
			"扫描并连接无线网络") zenity_wifi "$sel" || true ;;
			"连接设置")
				uuid=$(dev_uuid "$sel")
				if have nm-connection-editor && [[ -n "$uuid" ]]; then
					nm-connection-editor "--edit=$uuid" >/dev/null 2>&1 &
				elif have nm-connection-editor; then
					nm-connection-editor >/dev/null 2>&1 &
				else
					zenity --error --title="网卡" --text="没有 nm-connection-editor。" 2>/dev/null || true
				fi
				;;
			*) return 0 ;;
		esac
	done
}

run_own() {
	local py
	if have_gtk; then
		py=$(python_bin)
		export NETSWITCH_SELF="$SELF"
		exec "$py" - <<'PY'
import os
import re
import shutil
import subprocess
import sys
import threading

import gi
gi.require_version("Gtk", "3.0")
gi.require_version("Gdk", "3.0")
from gi.repository import Gdk, GLib, Gtk

SELF = os.environ["NETSWITCH_SELF"]
_HOME = os.environ.get("NETSWITCH_HOME") or os.path.expanduser("~")
GEOM = os.path.join(_HOME, ".config", "systweak", "netswitch.geom")
SORT_FILE = os.path.join(_HOME, ".config", "systweak", "netswitch.sort")

def load_window_size(default_w, default_h):
    try:
        text = open(GEOM, encoding="utf-8").read().split()
        width, height = int(text[0]), int(text[1])
    except (OSError, ValueError, IndexError):
        return default_w, default_h
    if width < 360 or height < 280:
        return default_w, default_h
    return width, height


def save_window_size(width, height):
    if width < 360 or height < 280:
        return
    os.makedirs(os.path.dirname(GEOM), exist_ok=True)
    tmp = GEOM + ".tmp"
    with open(tmp, "w", encoding="utf-8") as handle:
        handle.write("%d %d\n" % (width, height))
    os.replace(tmp, GEOM)


def call_self(*args):
    env = os.environ.copy()
    env["NETSWITCH_ASSUME_YES"] = "1"
    return subprocess.run([SELF, *args], text=True, capture_output=True, env=env)


def limit_info(dev_name):
    """Read current limit from shared state or live tc (via --limit-query)."""
    proc = call_self("--limit-query", str(dev_name))
    info = {"up": "", "down": "", "source": ""}
    if proc.returncode != 0:
        return info
    for raw in (proc.stdout or "").splitlines():
        if "=" not in raw:
            continue
        key, val = raw.split("=", 1)
        if key in info:
            info[key] = val.strip()
    return info


def limit_text(dev_name):
    info = limit_info(dev_name)
    up = info.get("up") or ""
    down = info.get("down") or ""
    if up and down and up != down:
        return "限速 上%s 下%s" % (up, down)
    if up:
        return "限速 " + up
    if down:
        return "限速 下" + down
    return ""


def split_rate_token(token):
    """'1mbps' -> ('1', 'mbps'); unknown -> (None, None)."""
    if not token:
        return None, None
    match = re.fullmatch(r"([0-9]+(?:\.[0-9]+)?)(mbps|kbps|mbit|kbit|mb|kb|m|k)", token.strip().lower())
    if not match:
        return None, None
    num, unit = match.group(1), match.group(2)
    if unit in ("mb", "m"):
        unit = "mbit"
    elif unit in ("kb", "k"):
        unit = "kbit"
    return num, unit


def load_devices():
    proc = call_self("--devices")
    if proc.returncode != 0:
        raise RuntimeError((proc.stderr or proc.stdout or "读网卡失败").strip())
    rows = []
    for line in proc.stdout.splitlines():
        parts = line.split("\t")
        if len(parts) < 9:
            continue
        rows.append({
            "device": parts[0],
            "type": parts[1],
            "state": parts[2],
            "autoconnect": parts[3] == "yes",
            "name": "" if parts[4] in ("", "-") else parts[4],
            "uuid": "" if parts[5] in ("", "-") else parts[5],
            "gateway": "" if parts[6] in ("", "-") else parts[6],
            "primary": parts[7] == "yes",
            "metric": parts[8],
            "radio": parts[9] == "yes" if len(parts) > 9 else parts[1] != "wifi",
            "hw": parts[10] if len(parts) > 10 else "missing",
        })
    return rows


def status_line(dev):
    if dev["type"] == "wifi":
        hw = {"yes": "硬件开", "no": "硬件关"}.get(dev.get("hw"), "无硬件开关")
        sw = "软件开" if dev.get("radio") else "软件关"
        if dev.get("hw") == "no" or not dev.get("radio"):
            return hw + " · " + sw
        head = hw + " · " + sw
    else:
        head = ""
    labels = {
        "connected": "已连接",
        "connecting": "连接中",
        "disconnected": "未连接",
        "unavailable": "未插网线" if dev["type"] == "ethernet" else "未就绪",
        "unmanaged": "未托管",
        "deactivating": "断开中",
        "failed": "失败",
    }
    state = dev["state"]
    text = labels.get(state)
    if text is None:
        text = "已连接" if state.startswith("connected") else state
    name = dev["name"] or ("未选择网络" if dev["type"] == "wifi" else "无配置")
    bits = [text, name]
    if dev["gateway"]:
        bits.append("网关 " + dev["gateway"])
    metric = dev.get("metric") or ""
    if metric and metric != "-":
        bits.append("优先级 " + metric)
    else:
        bits.append("优先级 自动")
    if dev["primary"]:
        bits.append("主路由")
    lim = limit_text(dev["device"])
    if lim:
        bits.append(lim)
    text = " · ".join(bits)
    if head:
        return head + " · " + text
    return text


def needs_password(net):
    if net["known"] or net["in_use"]:
        return False
    sec = (net["security"] or "").strip().lower()
    return sec not in ("", "--", "none", "open", "owe")


def ask_secret(parent, title, fields):
    dialog = Gtk.Dialog(title=title, transient_for=parent, modal=True)
    dialog.add_button("取消", Gtk.ResponseType.CANCEL)
    dialog.add_button("连接", Gtk.ResponseType.OK)
    dialog.set_default_response(Gtk.ResponseType.OK)
    box = dialog.get_content_area()
    box.set_spacing(8)
    box.set_margin_top(8)
    box.set_margin_bottom(8)
    box.set_margin_start(8)
    box.set_margin_end(8)
    entries = []
    for label, hidden in fields:
        box.add(Gtk.Label(label=label, xalign=0))
        entry = Gtk.Entry()
        entry.set_visibility(not hidden)
        if hidden:
            entry.set_invisible_char("•")
        entry.set_activates_default(True)
        box.add(entry)
        entries.append(entry)
    dialog.show_all()
    if entries:
        entries[0].grab_focus()
    response = dialog.run()
    values = [entry.get_text() for entry in entries]
    dialog.destroy()
    if response != Gtk.ResponseType.OK:
        return None
    return values


class WifiDialog(Gtk.Dialog):
    def __init__(self, app, device):
        super().__init__(title="无线网络", transient_for=app, modal=True)
        self.app = app
        self.device = device
        self.set_default_size(460, 480)
        self.add_button("关闭", Gtk.ResponseType.CLOSE)
        rescan = Gtk.Button.new_with_label("重新扫描")
        rescan.connect("clicked", lambda *_: self.load(True))
        header = Gtk.HeaderBar()
        header.set_show_close_button(False)
        header.set_title(device)
        header.set_subtitle("选择要连接的网络")
        header.pack_end(rescan)
        self.set_titlebar(header)

        root = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=8)
        root.set_margin_top(8)
        root.set_margin_bottom(8)
        root.set_margin_start(8)
        root.set_margin_end(8)
        self.note = Gtk.Label(xalign=0)
        self.note.set_line_wrap(True)
        self.note.get_style_context().add_class("dim-label")
        root.pack_start(self.note, False, False, 0)

        scroll = Gtk.ScrolledWindow()
        scroll.set_policy(Gtk.PolicyType.NEVER, Gtk.PolicyType.AUTOMATIC)
        scroll.set_min_content_height(280)
        self.listbox = Gtk.ListBox()
        self.listbox.set_selection_mode(Gtk.SelectionMode.NONE)
        self.listbox.connect("row-activated", self.on_activate)
        scroll.add(self.listbox)
        root.pack_start(scroll, True, True, 0)

        hidden = Gtk.Button.new_with_label("连接隐藏网络…")
        hidden.set_halign(Gtk.Align.START)
        hidden.connect("clicked", self.on_hidden)
        root.pack_start(hidden, False, False, 0)
        self.get_content_area().add(root)
        self.show_all()

        def start_load():
            self.load(False)
            return False

        GLib.idle_add(start_load)

    def load(self, rescan):
        if getattr(self, "working", False):
            return
        self.working = True
        for row in self.listbox.get_children():
            self.listbox.remove(row)
        self.note.set_text("正在扫描…" if rescan else "正在读取…")
        args = ["--wifi-rescan" if rescan else "--wifi-list", self.device]

        def work():
            proc = call_self(*args)

            def done():
                self.working = False
                self._show_nets(proc)
                return False

            GLib.idle_add(done)

        threading.Thread(target=work, daemon=True).start()

    def _show_nets(self, proc):
        for row in self.listbox.get_children():
            self.listbox.remove(row)
        if proc.returncode != 0:
            self.note.set_text((proc.stderr or proc.stdout or "扫描失败").strip())
            return
        nets = []
        for line in proc.stdout.splitlines():
            parts = line.split("\t")
            if len(parts) < 5 or not parts[1]:
                continue
            nets.append({
                "in_use": parts[0] == "yes",
                "ssid": parts[1],
                "signal": parts[2],
                "security": parts[3],
                "known": parts[4] == "yes",
            })
        nets.sort(key=lambda net: (not net["in_use"], -int(net["signal"] or 0)))
        if not nets:
            self.note.set_text("没有扫到网络。点右上角重新扫描。")
            return
        self.note.set_text("点一个网络即可连接。已保存的网络不用再输密码。")
        for net in nets:
            row = Gtk.ListBoxRow()
            row.net = net
            box = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=8)
            box.set_margin_top(6)
            box.set_margin_bottom(6)
            box.set_margin_start(8)
            box.set_margin_end(8)
            text = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=2)
            text.set_hexpand(True)
            title = net["ssid"]
            if net["in_use"]:
                title += "  ·  已连接"
            name = Gtk.Label(label=title, xalign=0)
            sec = net["security"] if net["security"] not in ("", "--") else "无密码"
            extra = "信号 " + net["signal"] + "%  ·  " + sec
            if net["known"]:
                extra += "  ·  已保存"
            sub = Gtk.Label(label=extra, xalign=0)
            sub.get_style_context().add_class("dim-label")
            text.pack_start(name, False, False, 0)
            text.pack_start(sub, False, False, 0)
            box.pack_start(text, True, True, 0)
            row.add(box)
            self.listbox.add(row)
        self.listbox.show_all()

    def connect_net(self, ssid, password, hidden):
        env = os.environ.copy()
        env.pop("NETSWITCH_WIFI_PASSWORD", None)
        args = ["--wifi-connect", self.device, ssid]
        if hidden:
            args.append("--hidden")
        if password:
            env["NETSWITCH_WIFI_PASSWORD"] = password
        self.app.busy = True
        self.working = True
        self.note.set_text("正在连接 " + ssid + "…")

        def work():
            proc = subprocess.run([SELF, *args], text=True, capture_output=True, env=env)

            def done():
                self.app.busy = False
                self.working = False
                if proc.returncode != 0:
                    err = (proc.stderr or proc.stdout or "没能连上").strip()
                    self.note.set_text(err)
                    self.app.toast_msg(err, ok=False)
                    return False
                self.note.set_text("已连接 " + ssid)
                self.app.toast_msg("已连接 " + ssid, ok=True)
                self.load(False)
                return False

            GLib.idle_add(done)

        threading.Thread(target=work, daemon=True).start()
        return True

    def on_activate(self, _box, row):
        net = row.net
        if net["in_use"]:
            return
        password = None
        if needs_password(net):
            got = ask_secret(self, "连接到 " + net["ssid"], [("密码", True)])
            if got is None:
                return
            password = got[0]
        self.connect_net(net["ssid"], password, False)

    def on_hidden(self, *_args):
        got = ask_secret(self, "隐藏网络", [("网络名称", False), ("密码，开放网络留空", True)])
        if got is None or not got[0].strip():
            return
        self.connect_net(got[0].strip(), got[1], True)


class DeviceRow(Gtk.ListBoxRow):
    def __init__(self, app, dev):
        super().__init__()
        self.app = app
        self.dev = dev
        self.updating = False
        kind = "有线" if dev["type"] == "ethernet" else "无线"
        icon_name = "network-wired-symbolic" if dev["type"] == "ethernet" else "network-wireless-symbolic"

        outer = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=6)
        outer.set_margin_top(8)
        outer.set_margin_bottom(8)
        outer.set_margin_start(10)
        outer.set_margin_end(10)

        line = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=10)
        image = Gtk.Image.new_from_icon_name(icon_name, Gtk.IconSize.LARGE_TOOLBAR)
        image.set_pixel_size(24)
        titles = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=2)
        titles.set_hexpand(True)
        self.title = Gtk.Label(label=kind + "  " + dev["device"], xalign=0)
        self.title.get_style_context().add_class("heading")
        self.sub = Gtk.Label(label="", xalign=0)
        self.sub.set_line_wrap(True)
        self.sub.set_max_width_chars(42)
        self.sub.get_style_context().add_class("dim-label")
        titles.pack_start(self.title, False, False, 0)
        titles.pack_start(self.sub, False, False, 0)

        self.settings_btn = Gtk.Button.new_from_icon_name("emblem-system-symbolic", Gtk.IconSize.BUTTON)
        self.settings_btn.set_relief(Gtk.ReliefStyle.NONE)
        self.settings_btn.set_tooltip_text("连接设置")
        self.settings_btn.set_no_show_all(True)
        self.settings_btn.connect("clicked", self.on_settings)

        self.switch = Gtk.Switch()
        self.switch.set_valign(Gtk.Align.CENTER)
        self.switch.set_tooltip_text("有线的软件开关：打开才会自动连接。关掉后不会自己再连。")
        self.switch.connect("notify::active", self.on_switch)

        self.hw_box, self.hw_switch = self._labeled_switch("硬件")
        self.sw_box, self.sw_switch = self._labeled_switch("软件")
        self.hw_switch.set_tooltip_text("机身物理开关。内核不允许软件修改，这里只显示真实状态。")
        self.hw_switch.connect("notify::active", self.on_hardware)
        self.sw_switch.set_tooltip_text("软件开关，与 GNOME 面板里的 Wi-Fi 相同。")
        self.sw_switch.connect("notify::active", self.on_switch)
        self.hw_box.set_no_show_all(True)
        self.sw_box.set_no_show_all(True)

        line.pack_start(image, False, False, 0)
        line.pack_start(titles, True, True, 0)
        line.pack_end(self.settings_btn, False, False, 0)
        line.pack_end(self.sw_box, False, False, 0)
        line.pack_end(self.hw_box, False, False, 0)
        line.pack_end(self.switch, False, False, 0)

        self.primary_btn = Gtk.Button.new_with_label("设置优先级")
        self.primary_btn.set_halign(Gtk.Align.START)
        self.primary_btn.set_no_show_all(True)
        self.primary_btn.set_tooltip_text("只改这块网卡的优先级。多块请分别设 100/200/300。")
        self.primary_btn.connect("clicked", self.on_primary)

        self.limit_btn = Gtk.Button.new_with_label("Limit")
        self.limit_btn.set_halign(Gtk.Align.START)
        self.limit_btn.set_no_show_all(True)
        self.limit_btn.set_tooltip_text("Limit bandwidth. Default MB/s = real speed.")
        self.limit_btn.connect("clicked", self.on_limit)

        self.wifi_btn = Gtk.Button.new_with_label("无线网络")
        self.wifi_btn.set_halign(Gtk.Align.START)
        self.wifi_btn.set_no_show_all(True)
        self.wifi_btn.set_tooltip_text("扫描并连接无线网络")
        self.wifi_btn.connect("clicked", self.on_wifi)

        actions = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=8)
        actions.pack_start(self.primary_btn, False, False, 0)
        actions.pack_start(self.limit_btn, False, False, 0)
        actions.pack_start(self.wifi_btn, False, False, 0)

        outer.pack_start(line, False, False, 0)
        outer.pack_start(actions, False, False, 0)
        self.add(outer)
        self.apply(dev)

    def _labeled_switch(self, caption):
        box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=1)
        box.set_valign(Gtk.Align.CENTER)
        box.set_margin_start(6)
        label = Gtk.Label(label=caption)
        label.get_style_context().add_class("dim-label")
        switch = Gtk.Switch()
        switch.set_halign(Gtk.Align.CENTER)
        box.pack_start(label, False, False, 0)
        box.pack_start(switch, False, False, 0)
        return box, switch

    def apply(self, dev):
        self.dev = dev
        self.sub.set_text(status_line(dev))
        wifi = dev["type"] == "wifi"
        self.switch.set_no_show_all(wifi)
        self.switch.set_visible(not wifi)
        self.hw_box.set_no_show_all(not wifi)
        self.hw_box.set_visible(wifi)
        self.sw_box.set_no_show_all(not wifi)
        self.sw_box.set_visible(wifi)
        self.updating = True
        if wifi:
            self.hw_switch.set_active(dev.get("hw") == "yes")
            self.hw_switch.set_sensitive(True)
            self.sw_switch.set_active(bool(dev.get("radio")))
            self.sw_switch.set_sensitive(dev["state"] != "unmanaged")
        else:
            self.switch.set_active(dev["autoconnect"])
            self.switch.set_sensitive(dev["state"] != "unmanaged")
        self.updating = False
        self.settings_btn.set_visible(self.app.have_editor)
        if dev["uuid"]:
            self.settings_btn.set_tooltip_text("连接设置")
        else:
            self.settings_btn.set_tooltip_text("打开连接设置。这块网卡还没有保存的配置。")
        self.primary_btn.set_visible(dev["state"] != "unmanaged")
        self.limit_btn.set_visible(dev["state"] != "unmanaged")
        lim = limit_text(dev["device"])
        if lim:
            self.limit_btn.set_label("Limit*")
            self.limit_btn.set_tooltip_text("Limit bandwidth. Current: " + lim)
        else:
            self.limit_btn.set_label("Limit")
            self.limit_btn.set_tooltip_text("Limit bandwidth. Default MB/s = real speed.")
        self.wifi_btn.set_visible(dev["type"] == "wifi" and dev["state"] != "unmanaged")

    def on_switch(self, widget, _param):
        if self.updating:
            return
        if self.app.busy:
            self.updating = True
            widget.set_active(not widget.get_active())
            self.updating = False
            return
        mode = "on" if widget.get_active() else "off"
        self.app.run_action(["--switch", self.dev["device"], mode])

    def on_hardware(self, widget, _param):
        if self.updating:
            return
        self.updating = True
        widget.set_active(self.dev.get("hw") == "yes")
        self.updating = False
        self.app.status_note = "硬件开关是机身上的物理开关，软件写不进去。"
        self.app.set_notice(self.app.status_note)

    def on_primary(self, *_args):
        cur = self.current_metric()
        dialog = Gtk.Dialog(title="优先级 - " + self.dev["device"], transient_for=self.app, modal=True)
        dialog.add_button("取消", Gtk.ResponseType.CANCEL)
        dialog.add_button("应用", Gtk.ResponseType.OK)
        box = dialog.get_content_area()
        box.set_spacing(8)
        box.set_margin_top(8)
        box.set_margin_bottom(8)
        box.set_margin_start(8)
        box.set_margin_end(8)
        hint = Gtk.Label(xalign=0)
        hint.set_line_wrap(True)
        hint.set_width_chars(40)
        hint.set_text(
            "只改 " + self.dev["device"] + "，其它网卡数字不动。"
            "数字越小越优先。多块网卡请分别设成 100、200、300 排出先后，"
            "不要指望一次把「其它」全打成同一个数。"
            "内核若多出约 +20000 是 NM 连通性惩罚，不是写错。"
        )
        box.pack_start(hint, False, False, 0)
        row = Gtk.Box(spacing=8)
        row.pack_start(Gtk.Label(label="优先级"), False, False, 0)
        spin_pri = Gtk.SpinButton.new_with_range(0, 99999, 1)
        spin_pri.set_value(cur)
        row.pack_start(spin_pri, False, False, 0)
        box.pack_start(row, False, False, 0)
        dialog.show_all()
        response = dialog.run()
        chosen_pri = spin_pri.get_value_as_int()
        dialog.destroy()
        if response != Gtk.ResponseType.OK:
            return
        self.app.run_action(["--primary", self.dev["device"], str(chosen_pri)])

    def current_metric(self):
        raw = (self.dev.get("metric") or "").strip()
        if raw.isdigit():
            return int(raw)
        return 100

    def on_settings(self, *_args):
        cmd = ["nm-connection-editor"]
        if self.dev["uuid"]:
            cmd.append("--edit=" + self.dev["uuid"])
        subprocess.Popen(cmd, start_new_session=True)

    def on_wifi(self, *_args):
        dialog = WifiDialog(self.app, self.dev["device"])
        dialog.run()
        dialog.destroy()
        self.app.reload()

    def on_limit(self, *_args):
        dialog = LimitDialog(self.app, self.dev["device"])
        dialog.run()
        dialog.destroy()
        self.app.reload()


class LimitDialog(Gtk.Dialog):
    # tc: mbps/kbps = 字节每秒（下载器那种真网速）；mbit/kbit = 比特每秒（运营商带宽）。
    UNITS = (
        ("mbps", "MB/s  (real speed)"),
        ("kbps", "KB/s  (real speed)"),
        ("mbit", "Mbit/s  (ISP bandwidth)"),
        ("kbit", "Kbit/s  (ISP bandwidth)"),
    )

    def __init__(self, app, device):
        super().__init__(title="Limit - " + device, transient_for=app, modal=True)
        self.app = app
        self.device = device
        self.add_button("Close", Gtk.ResponseType.CLOSE)
        self.set_default_size(440, 280)
        box = self.get_content_area()
        box.set_spacing(8)
        box.set_margin_top(10)
        box.set_margin_bottom(10)
        box.set_margin_start(12)
        box.set_margin_end(12)

        info = limit_info(device)
        cur = limit_text(device) or "none"
        src = info.get("source") or ""
        src_note = (" (from %s)" % src) if src else ""
        self.status = Gtk.Label(xalign=0)
        self.status.set_line_wrap(True)
        self.status.set_markup(
            "Current: <b>%s</b>%s\nNumber only + unit. Default <b>MB/s</b> is real transfer speed "
            "(like a download at 1 MB/s), not ISP Mbit bandwidth. Cleared after reboot."
            % (GLib.markup_escape_text(cur), GLib.markup_escape_text(src_note))
        )
        box.pack_start(self.status, False, False, 0)

        up_num, up_unit = split_rate_token(info.get("up") or "")
        down_num, down_unit = split_rate_token(info.get("down") or "")

        row_up = Gtk.Box(spacing=8)
        row_up.pack_start(Gtk.Label(label="Up", xalign=0), False, False, 0)
        self.up_entry = Gtk.Entry()
        self.up_entry.set_placeholder_text("number")
        self.up_entry.set_text(up_num or "1")
        self.up_entry.set_width_chars(8)
        self.up_entry.set_input_purpose(Gtk.InputPurpose.NUMBER)
        row_up.pack_start(self.up_entry, False, False, 0)
        self.up_unit = self._unit_combo(up_unit or "mbps")
        row_up.pack_start(self.up_unit, True, True, 0)
        box.pack_start(row_up, False, False, 0)

        row_down = Gtk.Box(spacing=8)
        row_down.pack_start(Gtk.Label(label="Down", xalign=0), False, False, 0)
        self.down_entry = Gtk.Entry()
        self.down_entry.set_placeholder_text("empty = same")
        if down_num and (not up_num or down_num != up_num or down_unit != up_unit):
            self.down_entry.set_text(down_num)
        self.down_entry.set_width_chars(8)
        self.down_entry.set_input_purpose(Gtk.InputPurpose.NUMBER)
        row_down.pack_start(self.down_entry, False, False, 0)
        self.down_unit = self._unit_combo(down_unit or up_unit or "mbps")
        row_down.pack_start(self.down_unit, True, True, 0)
        box.pack_start(row_down, False, False, 0)

        hint = Gtk.Label(xalign=0)
        hint.set_line_wrap(True)
        hint.get_style_context().add_class("dim-label")
        hint.set_text("Example: 1 + MB/s ≈ download speed 1 MB/s. Up = send, Down = receive.")
        box.pack_start(hint, False, False, 0)

        actions = Gtk.Box(spacing=8)
        apply_btn = Gtk.Button.new_with_label("Apply")
        apply_btn.connect("clicked", self.on_apply)
        clear_btn = Gtk.Button.new_with_label("Clear")
        clear_btn.connect("clicked", self.on_clear)
        actions.pack_start(apply_btn, False, False, 0)
        actions.pack_start(clear_btn, False, False, 0)
        box.pack_start(actions, False, False, 0)
        self.show_all()

    def _unit_combo(self, active="mbps"):
        combo = Gtk.ComboBoxText()
        for value, label in self.UNITS:
            combo.append(value, label)
        combo.set_active_id(active or "mbps")
        if combo.get_active_id() is None:
            combo.set_active_id("mbps")
        combo.set_hexpand(True)
        return combo

    def _rate_from(self, entry, combo):
        raw = entry.get_text().strip()
        if not raw:
            return ""
        if not re.fullmatch(r"[0-9]+(\.[0-9]+)?", raw):
            return None
        unit = combo.get_active_id() or "mbps"
        return raw + unit

    def on_apply(self, *_args):
        up = self._rate_from(self.up_entry, self.up_unit)
        down = self._rate_from(self.down_entry, self.down_unit)
        if up is None or down is None:
            self.app.alert("Rate must be a number, e.g. 1.")
            return
        if not up:
            self.app.alert("Enter an Up number, e.g. 1.")
            return
        args = ["--limit", self.device, up]
        if down:
            args.append(down)
        self.app.run_action(args)
        self.response(Gtk.ResponseType.CLOSE)

    def on_clear(self, *_args):
        self.app.run_action(["--limit", self.device, "off"])
        self.response(Gtk.ResponseType.CLOSE)


class App(Gtk.Window):
    def __init__(self):
        super().__init__(title="网络")
        self.busy = False
        self._loading = False
        self._load_gen = 0
        self.status_note = ""
        self.rows = {}
        self.have_editor = shutil.which("nm-connection-editor") is not None
        self.have_gnome = shutil.which("gnome-control-center") is not None
        self._geom_timer = None
        self._last_size = None
        self._closing = False
        self._saved_size = load_window_size(460, 420)
        self.set_default_size(*self._saved_size)
        self.set_resizable(True)
        self.set_size_request(360, 280)
        self.set_position(Gtk.WindowPosition.CENTER)
        self.connect("configure-event", self.on_configure)
        self.connect("delete-event", self.on_delete)
        self.connect("destroy", self.on_destroy)

        header = Gtk.HeaderBar()
        header.set_show_close_button(True)
        header.set_title("网络")
        header.set_subtitle("无线分硬件开关和软件开关")
        self.gnome_btn = Gtk.Button.new_with_label("GNOME 设置")
        self.gnome_btn.set_tooltip_text("打开 GNOME 网络设置。没安装时会先询问。")
        self.gnome_btn.connect("clicked", self.on_gnome)
        header.pack_start(self.gnome_btn)
        self.clear_limit_btn = Gtk.Button.new_with_label("Clear Limits")
        self.clear_limit_btn.set_tooltip_text("Clear bandwidth limits on all wired/Wi-Fi interfaces.")
        self.clear_limit_btn.connect("clicked", self.on_clear_all_limits)
        header.pack_end(self.clear_limit_btn)
        self.reset_btn = Gtk.Button.new_with_label("恢复出厂")
        self.reset_btn.set_tooltip_text("清限速、清优先级（回自动）、清 routeedit 策略路由。")
        self.reset_btn.connect("clicked", self.on_factory_reset)
        header.pack_end(self.reset_btn)
        self.set_titlebar(header)

        root = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=8)
        root.set_margin_top(8)
        root.set_margin_bottom(8)
        root.set_margin_start(8)
        root.set_margin_end(8)
        self._banner_until = 0.0
        self._banner_timer = None

        # 横幅：就用这条已验证能显示的 Label，上色；不再另挂一套藏起来的控件
        self.err = Gtk.Label(xalign=0)
        self.err.set_line_wrap(True)
        self.err.set_selectable(True)
        self.err.set_no_show_all(True)
        self.err.set_visible(False)
        root.pack_start(self.err, False, False, 0)

        hint = Gtk.Label(xalign=0)
        hint.set_line_wrap(True)
        hint.set_text("无线的硬件开关是机身物理开关，软件改不了。软件开关与 GNOME 的 Wi-Fi 相同。有线开关管自动连接。")
        hint.get_style_context().add_class("dim-label")
        root.pack_start(hint, False, False, 0)

        sort_row = Gtk.Box(spacing=8)
        sort_row.pack_start(Gtk.Label(label="排序", xalign=0), False, False, 0)
        self.sort_combo = Gtk.ComboBoxText()
        self.sort_combo.append("name", "按网卡名")
        self.sort_combo.append("metric", "按优先级（小的在前）")
        self.sort_combo.set_active_id(self.load_sort_mode())
        self.sort_combo.connect("changed", self.on_sort_changed)
        sort_row.pack_start(self.sort_combo, False, False, 0)
        root.pack_start(sort_row, False, False, 0)

        scroll = Gtk.ScrolledWindow()
        scroll.set_policy(Gtk.PolicyType.AUTOMATIC, Gtk.PolicyType.AUTOMATIC)
        scroll.set_hexpand(True)
        scroll.set_vexpand(True)
        self.listbox = Gtk.ListBox()
        self.listbox.set_selection_mode(Gtk.SelectionMode.NONE)
        scroll.add(self.listbox)
        root.pack_start(scroll, True, True, 0)

        self.add(root)
        self.reload()
        GLib.timeout_add_seconds(3, self.on_tick)

    def set_notice(self, text, ok=None):
        import time
        # reload / 定时刷新会 set_notice("")，横幅锁定期内不许清掉
        if not text and ok is None and time.time() < self._banner_until:
            return
        if not text:
            self.err.set_use_markup(False)
            self.err.set_text("")
            self.err.set_visible(False)
            return
        if ok is True or ok is False:
            head = "设置成功" if ok else "设置失败"
            bg = "#1b5e20" if ok else "#b71c1c"
            self.err.set_markup(
                '<span background="%s" foreground="#ffffff" size="x-large" weight="bold">'
                "&#160;%s&#160;</span>"
                % (bg, head)
            )
            self.err.set_visible(True)
            return
        self.err.set_use_markup(False)
        self.err.set_text(text)
        self.err.set_visible(True)

    def toast_msg(self, text, ok=True):
        import time
        head = "设置成功" if ok else "设置失败"
        self._banner_until = time.time() + 8
        self.set_notice(head, ok=ok)
        if self._banner_timer:
            GLib.source_remove(self._banner_timer)
        self._banner_timer = GLib.timeout_add(8000, self._banner_clear)
        # 桌面气泡（有则发，没有也不影响横幅）
        if shutil.which("notify-send"):
            args = [
                "notify-send", "-a", "netswitch", "-t", "5000",
                "-u", "normal" if ok else "critical",
                "--", head, head,
            ]
            user = os.environ.get("SUDO_USER") or ""
            cmd = args
            if os.geteuid() == 0 and user and user != "root":
                cmd = ["sudo", "-u", user, "env",
                       "DISPLAY=" + (os.environ.get("DISPLAY") or ":0"), *args]
            try:
                subprocess.Popen(
                    cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL
                )
            except OSError:
                pass

    def _banner_clear(self):
        self._banner_timer = None
        self._banner_until = 0.0
        self.err.set_use_markup(False)
        self.err.set_text("")
        self.err.set_visible(False)
        return False

    def on_delete(self, *_args):
        self._closing = True
        return False

    def on_configure(self, _widget, _event):
        if self._closing:
            return False
        if self._geom_timer:
            GLib.source_remove(self._geom_timer)
        self._geom_timer = GLib.timeout_add(300, self.store_size)
        return False

    def store_size(self):
        self._geom_timer = None
        if self._closing:
            return False
        width, height = self.get_size()
        self._last_size = (width, height)
        save_window_size(width, height)
        return False

    def on_destroy(self, *_args):
        if self._geom_timer:
            GLib.source_remove(self._geom_timer)
            self._geom_timer = None
        if self._last_size:
            save_window_size(*self._last_size)
        Gtk.main_quit()

    def on_tick(self):
        if not self.busy and not self._loading:
            self.reload()
        return True

    def reload(self):
        self._load_gen += 1
        gen = self._load_gen
        self._loading = True

        def work():
            try:
                devices = load_devices()
                err = ""
            except RuntimeError as exc:
                devices = None
                err = str(exc)

            def apply():
                if gen != self._load_gen:
                    return False
                self._loading = False
                if self.busy:
                    return False
                if err:
                    self.set_notice(err)
                    return False
                self._fill(devices)
                if self.status_note:
                    self.set_notice(self.status_note)
                return False

            GLib.idle_add(apply)

        threading.Thread(target=work, daemon=True).start()

    def load_sort_mode(self):
        try:
            mode = open(SORT_FILE, encoding="utf-8").read().strip()
        except OSError:
            return "name"
        return mode if mode in ("name", "metric") else "name"

    def save_sort_mode(self, mode):
        os.makedirs(os.path.dirname(SORT_FILE), exist_ok=True)
        with open(SORT_FILE, "w", encoding="utf-8") as handle:
            handle.write(mode + "\n")

    def on_sort_changed(self, combo):
        mode = combo.get_active_id() or "name"
        self.save_sort_mode(mode)
        self.reload()

    def sort_devices(self, devices):
        mode = self.sort_combo.get_active_id() if hasattr(self, "sort_combo") else "name"

        def metric_key(dev):
            raw = (dev.get("metric") or "").strip()
            if raw.isdigit():
                return (0, int(raw), dev["device"])
            # 自动 / 空：排后面；主路由仍靠 name 次序
            return (1, 0, dev["device"])

        if mode == "metric":
            return sorted(devices, key=metric_key)
        return sorted(devices, key=lambda d: d["device"])

    def _fill(self, devices):
        self.set_notice("")
        devices = self.sort_devices(devices or [])
        seen = set()
        for index, dev in enumerate(devices):
            name = dev["device"]
            seen.add(name)
            row = self.rows.get(name)
            if row is None:
                row = DeviceRow(self, dev)
                self.rows[name] = row
                self.listbox.insert(row, index)
                row.show_all()
                row.apply(dev)
            else:
                row.apply(dev)
                # 已存在则挪到正确位置
                self.listbox.remove(row)
                self.listbox.insert(row, index)
        for name in list(self.rows):
            if name not in seen:
                self.listbox.remove(self.rows.pop(name))
        if not devices:
            self.set_notice("没有找到有线或无线网卡。")

    def run_action(self, args):
        if self.busy:
            return
        self.busy = True
        self.set_notice("正在处理…")

        def work():
            proc = call_self(*args)

            def done():
                self.busy = False
                note = (proc.stderr or "").strip()
                if proc.returncode != 0:
                    self.status_note = ""
                    err = (proc.stderr or proc.stdout or "操作失败").strip()
                    self.alert(err)
                else:
                    # 成功只走彩色横幅；勿写入 status_note，否则 reload 又变成灰黑小字
                    self.status_note = ""
                    self.set_notice("")
                    self.toast_msg(note or "设置成功", ok=True)
                self.reload()
                return False

            GLib.idle_add(done)

        threading.Thread(target=work, daemon=True).start()

    def alert(self, text):
        # 失败也只横幅/气泡，不弹窗挡操作
        self.set_notice("")
        self.toast_msg(text or "操作失败", ok=False)

    def on_clear_all_limits(self, *_args):
        self.run_action(["--limit", "all", "off"])

    def on_factory_reset(self, *_args):
        dialog = Gtk.MessageDialog(
            transient_for=self,
            modal=True,
            message_type=Gtk.MessageType.WARNING,
            buttons=Gtk.ButtonsType.OK_CANCEL,
            text="恢复出厂设置？",
        )
        dialog.format_secondary_text(
            "会清除：全部限速、所有网卡自定义优先级（回自动）、"
            "routeedit 策略路由与开机套用。网卡开关本身不动。"
        )
        response = dialog.run()
        dialog.destroy()
        if response != Gtk.ResponseType.OK:
            return
        self.run_action(["--factory-reset"])

    def launch_gnome(self):
        env = os.environ.copy()
        env["XDG_CURRENT_DESKTOP"] = "GNOME"
        try:
            subprocess.Popen(
                ["gnome-control-center", "network"],
                start_new_session=True,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                env=env,
            )
        except OSError as exc:
            self.alert("没能启动 GNOME 网络设置。\n" + str(exc))

    def ask_install_gnome(self):
        dialog = Gtk.MessageDialog(
            transient_for=self,
            modal=True,
            message_type=Gtk.MessageType.QUESTION,
            buttons=Gtk.ButtonsType.OK_CANCEL,
            text="要安装 GNOME 设置吗？",
        )
        dialog.format_secondary_text(
            "现在没有 gnome-control-center。同意后才会安装，需要管理员权限。失败会把原因显示出来。"
        )
        dialog.set_default_response(Gtk.ResponseType.CANCEL)
        ok = dialog.get_widget_for_response(Gtk.ResponseType.OK)
        if ok is not None:
            ok.set_label("安装")
        cancel = dialog.get_widget_for_response(Gtk.ResponseType.CANCEL)
        if cancel is not None:
            cancel.set_label("不安装")
        response = dialog.run()
        dialog.destroy()
        return response == Gtk.ResponseType.OK

    def on_gnome(self, *_args):
        if shutil.which("gnome-control-center"):
            self.launch_gnome()
            return
        if not self.ask_install_gnome():
            self.status_note = ""
            self.set_notice("没有安装 GNOME 设置。")
            return
        self.gnome_btn.set_sensitive(False)
        self.status_note = "正在安装 GNOME 设置…"
        self.set_notice(self.status_note)

        def work():
            env = os.environ.copy()
            env["NETSWITCH_INSTALL_GNOME"] = "yes"
            proc = subprocess.run(
                [SELF, "--install-gnome-pkg"],
                text=True,
                capture_output=True,
                env=env,
            )

            def done():
                self.gnome_btn.set_sensitive(True)
                self.status_note = ""
                if proc.returncode != 0 or shutil.which("gnome-control-center") is None:
                    text = (proc.stderr or proc.stdout or "安装没有完成。").strip()
                    self.set_notice("安装没有完成。")
                    self.alert(text)
                    return False
                self.set_notice("")
                self.launch_gnome()
                return False

            GLib.idle_add(done)

        threading.Thread(target=work, daemon=True).start()


win = App()
win.show_all()
for row in win.rows.values():
    row.apply(row.dev)
Gtk.main()
PY
	fi
	if have zenity; then
		echo "没有 GTK（python3-gi），改用简易窗口。" >&2
		zenity_loop
		return
	fi
	echo "没有图形界面，改用终端菜单。" >&2
	choose_tui
}

ask_line() {
	local prompt=$1 ans=""
	printf '%s' "$prompt" >&2
	read -r ans </dev/tty || true
	printf '%s' "$ans"
}

have_whiptail() {
	have whiptail
}

# 方向键菜单。标签和说明成对传入。取消返回非 0。
tui_menu() {
	local title=$1 text=$2
	shift 2
	[[ $# -ge 2 ]] || return 1
	if have_whiptail; then
		NEWT_COLORS="${NEWT_COLORS:-}" whiptail --title "$title" --menu "$text" 22 76 12 "$@" 3>&1 1>&2 2>&3 </dev/tty
		return $?
	fi
	# 没有 whiptail 时退回编号
	local -a tags=() labels=()
	local i=0 tag label pick
	while [[ $# -ge 2 ]]; do
		tags+=("$1")
		labels+=("$2")
		shift 2
	done
	printf '\n%s\n%s\n' "$title" "$text" >&2
	for i in "${!tags[@]}"; do
		printf '  %d) %s  %s\n' "$((i + 1))" "${tags[i]}" "${labels[i]}" >&2
	done
	printf '  q) 取消\n' >&2
	pick="$(ask_line "请输入序号: ")"
	case "$pick" in
	''|q|Q) return 1 ;;
	*[!0-9]*) return 1 ;;
	esac
	(( pick >= 1 && pick <= ${#tags[@]} )) || return 1
	printf '%s' "${tags[$((pick - 1))]}"
}

tui_msg() {
	local text=$1
	if have_whiptail; then
		whiptail --title "netswitch" --msgbox "$text" 16 72 </dev/tty
	else
		printf '%s\n' "$text" >&2
		ask_line "回车继续…" >/dev/null
	fi
}

tui_yesno() {
	local text=$1
	if have_whiptail; then
		whiptail --title "netswitch" --yesno "$text" 10 60 </dev/tty
		return $?
	fi
	local ans
	ans="$(ask_line "$text [y/N]: ")"
	case "$ans" in y|Y|yes|YES) return 0 ;; *) return 1 ;; esac
}

tui_input() {
	local text=$1 def=${2:-} out
	if have_whiptail; then
		out=$(whiptail --title "netswitch" --inputbox "$text" 10 60 "$def" 3>&1 1>&2 2>&3 </dev/tty) || return 1
		printf '%s' "$out"
		return 0
	fi
	out="$(ask_line "$text${def:+ [$def]}: ")"
	printf '%s' "${out:-$def}"
}

tui_password() {
	local text=$1 out
	if have_whiptail; then
		out=$(whiptail --title "netswitch" --passwordbox "$text" 10 60 3>&1 1>&2 2>&3 </dev/tty) || return 1
		printf '%s' "$out"
		return 0
	fi
	printf '%s' "$text" >&2
	read -r -s out </dev/tty || true
	printf '\n' >&2
	printf '%s' "$out"
}

# want=all|wifi  选中的网卡名打到标准输出
pick_device() {
	local want=${1:-all}
	local -a items=()
	local d type state ac name uuid gw primary metric radio hw label kind
	while IFS=$'\t' read -r d type state ac name uuid gw primary metric radio hw; do
		[[ -n "$d" ]] || continue
		if [[ "$want" == wifi && "$type" != wifi ]]; then
			continue
		fi
		if [[ "$type" == ethernet ]]; then kind=有线; else kind=无线; fi
		label="$kind  $(state_cn "$state")"
		[[ "$name" != - && -n "$name" ]] && label+="  $name"
		if [[ "$metric" != - && -n "$metric" ]]; then
			label+="  优先级 $metric"
		else
			label+="  优先级自动"
		fi
		[[ "$primary" == yes ]] && label+="  主路由"
		items+=("$d" "$label")
	done < <(collect_tsv)
	if [[ ${#items[@]} -eq 0 ]]; then
		tui_msg "没有可选的网卡。"
		return 1
	fi
	tui_menu "选网卡" "方向键移动，回车选定。也可以记序号对应的名字。" "${items[@]}"
}

pick_wifi_ssid() {
	local dev=$1
	local -a items=()
	local inuse ssid signal security known label
	while IFS=$'\t' read -r inuse ssid signal security known; do
		[[ -n "$ssid" ]] || continue
		label="信号 ${signal:-?}  ${security:-}"
		[[ "$known" == yes ]] && label+="  已保存"
		[[ "$inuse" == yes ]] && label+="  已连接"
		items+=("$ssid" "$label")
	done < <(wifi_list_tsv "$dev")
	items+=("__hidden__" "手动填写隐藏网络")
	tui_menu "无线网络 - $dev" "方向键选择要连接的网络。" "${items[@]}"
}

tui_ask_rate() {
	local title=$1 def_num=${2:-1} num unit
	num=$(tui_input "$title（只填数字）" "$def_num") || return 1
	num=$(printf '%s' "$num" | tr -d '[:space:]')
	[[ "$num" =~ ^[0-9]+([.][0-9]+)?$ ]] || { tui_msg "要填数字，例如 1。"; return 1; }
	unit=$(tui_menu "$title 单位" "默认真网速 MB/s（如下载 1MB/s），不是运营商 Mbit。" \
		mbps "MB/s（真网速）" \
		kbps "KB/s（真网速）" \
		mbit "Mbit/s（运营商带宽）" \
		kbit "Kbit/s（运营商带宽）") || return 1
	printf '%s%s\n' "$num" "$unit"
}

choose_tui() {
	local choice dev pri cur ssid pass hidden up down
	have nmcli || die "没有 nmcli。请先安装 network-manager。"
	while true; do
		choice=$(tui_menu "netswitch" "$(cmd_status 2>/dev/null | head -n 12)
方向键选择，回车确认。" \
			status "看状态" \
			on "开网卡" \
			off "关网卡" \
			primary "设置优先级" \
			limit "限速" \
			limitoff "一键去除限速" \
			scan "扫描 WiFi" \
			connect "连 WiFi" \
			undo "撤销最近一次" \
			factory "恢复出厂" \
			quit "退出") || return 0
		case "$choice" in
		status)
			tui_msg "$(cmd_status 2>/dev/null)"
			;;
		limitoff)
			cmd_limit all off || true
			;;
		on)
			dev=$(pick_device all) || continue
			switch_device "$dev" on || true
			;;
		off)
			dev=$(pick_device all) || continue
			switch_device "$dev" off || true
			;;
		primary)
			dev=$(pick_device all) || continue
			cur=$(conn_route_metric "$(dev_uuid "$dev")")
			[[ -n "$cur" ]] || { read_route_metrics; cur=$ROUTE_PRI; }
			pri=$(tui_input "优先级（只改 $dev；多块请分别设 100/200/300）" "$cur") || continue
			pri=$(printf '%s' "$pri" | tr -d '[:space:]')
			[[ "$pri" =~ ^[0-9]+$ ]] || { tui_msg "要填数字，例如 100"; continue; }
			primary_device "$dev" "$pri" || true
			;;
		factory)
			tui_yesno "恢复出厂？清限速、优先级、routeedit。" || continue
			cmd_factory_reset || true
			;;
		limit)
			dev=$(pick_device all) || continue
			choice=$(tui_menu "限速 - $dev" "当前：$(limit_status_text "$dev" || echo 无)
kb/mb 按比特。" \
				same "上下行相同" \
				split "分别设置上行/下行" \
				show "只看当前" \
				off "取消限速" \
				back "返回") || continue
			case "$choice" in
			same)
				up=$(tui_ask_rate "限速" 1) || continue
				NETSWITCH_ASSUME_YES=1 limit_set "$dev" "$up" || true
				;;
			split)
				up=$(tui_ask_rate "上行" 1) || continue
				down=$(tui_ask_rate "下行" 1) || continue
				NETSWITCH_ASSUME_YES=1 limit_set "$dev" "$up" "$down" || true
				;;
			show)
				tui_msg "$(limit_show "$dev" 2>/dev/null)"
				;;
			off)
				tui_yesno "取消 $dev 的限速？" || continue
				limit_clear "$dev" || true
				;;
			esac
			;;
		scan)
			dev=$(pick_device wifi) || continue
			tui_msg "$(wifi_list_tsv "$dev" | awk -F '\t' '{
				u=$1=="yes"?"已连接":""
				k=$5=="yes"?"已保存":""
				printf "%-24s  信号 %-4s  %s  %s %s\n", $2, $3, $4, k, u
			}')"
			;;
		connect)
			dev=$(pick_device wifi) || continue
			LC_ALL=C nmcli device wifi rescan ifname "$dev" >/dev/null 2>&1 || true
			sleep 1
			ssid=$(pick_wifi_ssid "$dev") || continue
			hidden=no
			if [[ "$ssid" == "__hidden__" ]]; then
				ssid=$(tui_input "隐藏网络的名称" "") || continue
				[[ -n "$ssid" ]] || continue
				hidden=yes
			fi
			if [[ -z "${NETSWITCH_WIFI_PASSWORD:-}" ]]; then
				pass=$(tui_password "密码（开放网络直接回车）") || continue
				export NETSWITCH_WIFI_PASSWORD="$pass"
			fi
			wifi_connect "$dev" "$ssid" "$hidden" || true
			unset NETSWITCH_WIFI_PASSWORD
			;;
		undo)
			cmd_undo || true
			;;
		quit|"")
			return 0
			;;
		esac
	done
}

dispatch_ui() {
	local mode=$1
	case "$mode" in
		gnome)
			open_gnome || exit 1
			;;
		own|auto|"")
			run_own
			;;
		*) die "ui 只能是 gnome 或 own" ;;
	esac
}

main() {
	local arg
	local -a kept=()
	local a
	for a in "$@"; do
		case "$a" in
			-y|--yes) NETSWITCH_ASSUME_YES=1; export NETSWITCH_ASSUME_YES ;;
			*) kept+=("$a") ;;
		esac
	done
	set -- "${kept[@]}"
	arg=${1:-}
	case "$arg" in
		-h|--help|help)
			usage
			exit 0
			;;
		--install)
			cmd_install
			exit 0
			;;
		--uninstall)
			cmd_uninstall
			exit 0
			;;
	esac
	have nmcli || die "没有 nmcli。请先安装 network-manager。"
	case "$arg" in
		--status)
			cmd_status
			;;
		--dump)
			cmd_dump
			;;
		--devices)
			collect_tsv
			;;
		--switch)
			ensure_root "$@"
			[[ -n "${2:-}" && -n "${3:-}" ]] || die "用法：netswitch --switch 网卡|all on|off"
			case "$3" in
				on|off) ;;
				*) die "只能是 on 或 off" ;;
			esac
			if [[ "$2" == all || "$2" == ALL ]]; then
				switch_all "$3"
			else
				switch_device "$2" "$3"
			fi
			;;
		--only)
			ensure_root "$@"
			[[ -n "${2:-}" ]] || die "用法：netswitch --only 网卡"
			only_device "$2"
			;;
		--primary)
			ensure_root "$@"
			[[ -n "${2:-}" ]] || die "用法：netswitch --primary 网卡 [优先级]"
			primary_device "$2" "${3:-}" "${4:-}"
			;;
		--factory-reset)
			ensure_root "$@"
			cmd_factory_reset
			;;
		--wifi-list)
			[[ -n "${2:-}" ]] || die "用法：netswitch --wifi-list 网卡"
			wifi_list_tsv "$2"
			;;
		--wifi-rescan)
			[[ -n "${2:-}" ]] || die "用法：netswitch --wifi-rescan 网卡"
			require_wifi "$2"
			LC_ALL=C nmcli device wifi rescan ifname "$2" >/dev/null 2>&1 || true
			sleep 1
			wifi_list_tsv "$2"
			;;
		--wifi-connect)
			[[ -n "${2:-}" && -n "${3:-}" ]] || die "用法：netswitch --wifi-connect 网卡 SSID [--hidden]"
			if [[ "${4:-}" == "--hidden" ]]; then
				wifi_connect "$2" "$3" yes
			else
				wifi_connect "$2" "$3" no
			fi
			;;
		--undo)
			ensure_root "$@"
			cmd_undo
			;;
		--limit)
			ensure_root "$@"
			[[ -n "${2:-}" ]] || die "用法：netswitch --limit 网卡 [速率 [下行] | off]"
			cmd_limit "$2" "${3:-}" "${4:-}"
			;;
		--limit-query)
			[[ -n "${2:-}" ]] || die "用法：netswitch --limit-query 网卡"
			limit_query "$2"
			;;
		--limit-root)
			shift
			cmd_limit_root "$@"
			;;
		--ui)
			[[ -n "${2:-}" ]] || die "用法：netswitch --ui gnome"
			dispatch_ui "$2"
			;;
		--install-gnome-pkg)
			[[ "${NETSWITCH_INSTALL_GNOME:-}" == yes ]] || die "请从窗口安装，或用 netswitch --ui gnome。都会先询问。"
			install_gnome_pkg
			exit $?
			;;
		--tui|tui)
			ensure_root "$@"
			choose_tui
			;;
		"")
			ensure_root
			if [[ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]]; then
				run_own
			else
				choose_tui
			fi
			;;
		*)
			die "不认识的参数：$arg    看 netswitch --help"
			;;
	esac
}

main "$@"
