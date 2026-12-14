#!/usr/bin/env bash
# netswitch —— 每块网卡一个开关，并可指定主网卡。无线网卡可以扫描并连接。
#
# 直接打开自带窗口。窗口标题栏的「GNOME 设置」才去开 GNOME 网络页。
# 没装 gnome-control-center 时先询问，同意了才安装。安装失败会把原因说出来。
# 命令行要只开 GNOME：netswitch --ui gnome
#
# 自带窗口只动有线和无线。有线开关是自动连接。
# 无线有两个开关：硬件是机身物理开关（内核只许看），软件是系统 Wi-Fi。
# 主网卡：把它的路由优先级写成主优先级，其它有线/无线写成另一个数字（数字越小越优先）。
# 默认是 100 和 900。窗口和命令可以改这两个数。和 routeedit 写的是同一个字段。
# 其它网卡保持连接。网段不同时，各自网段仍走各自的网卡；网段相同时，流量偏向主网卡。
# VPN、隧道、回环不动。主网卡断开后，下一块有线/无线会顶上。
#
# 用法：
#   netswitch                         有图形就开窗口，没有就进终端菜单
#   netswitch --tui                   强制终端菜单
#   netswitch --ui gnome              只打开 GNOME 网络设置
#   netswitch --status                看主路由、每块网卡
#   netswitch --dump                  打印网卡表
#   netswitch --switch 网卡 on|off    开或关一块网卡
#   netswitch --primary 网卡 [主优先级] [其它优先级]
#   netswitch --wifi-list 网卡        列出扫到的无线网络
#   netswitch --wifi-rescan 网卡      重新扫描再列出
#   netswitch --wifi-connect 网卡 SSID [--hidden]
#                                     连接。密码放环境变量 NETSWITCH_WIFI_PASSWORD
#   netswitch --undo                  撤销最近一次开关或设主网卡
#   netswitch --install               装到 ~/.local/bin/netswitch，终端可直接运行
#   netswitch --uninstall             卸掉这条命令
#   netswitch --help
#
# 依赖：network-manager。自带窗口优先 python3-gi（GTK3），没有则用 zenity。
# 一个文件拷走即可跑。
set -uo pipefail

NAME="netswitch"
BACKUP_DIR="${SYSTWEAK_BACKUP:-$HOME/.systweak-backup}/${NAME}"
LAST="$BACKUP_DIR/last.tsv"
SELF=$(readlink -f "$0")

if [[ -z "${DBUS_SESSION_BUS_ADDRESS:-}" && -S "/run/user/$(id -u)/bus" ]]; then
	export DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$(id -u)/bus"
fi

die() { echo "$*" >&2; exit 1; }

have() { command -v "$1" >/dev/null 2>&1; }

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

  netswitch                         打开自带窗口
  netswitch --ui gnome              只打开 GNOME 网络设置
  netswitch --status                看主路由、每块网卡
  netswitch --dump                  打印网卡表
  netswitch --switch 网卡 on|off    打开或关掉一块网卡
  netswitch --primary 网卡 [主优先级] [其它优先级]
                                    把这块网卡设为上网用的主网卡。数字越小越优先
  netswitch --wifi-list 网卡        列出扫到的无线网络
  netswitch --wifi-rescan 网卡      重新扫描再列出
  netswitch --wifi-connect 网卡 SSID [--hidden]
                                    连接。密码用环境变量 NETSWITCH_WIFI_PASSWORD
  netswitch --undo                  撤销最近一次开关或设主网卡
  netswitch --install               装到 ~/.local/bin，之后终端执行 netswitch
  netswitch --uninstall             卸掉这条命令
  netswitch --help

直接打开自带窗口。GNOME 网络设置从窗口标题栏的按钮打开。
没装时会先询问，同意后才安装 gnome-control-center。安装失败会显示原因。
有线开关管自动连接。无线开关与系统 Wi-Fi 相同，关掉就是关闭无线。
主网卡只决定默认路由（上网走哪块）。其它网卡保持连接。
窗口大小记在 ~/.config/systweak/netswitch.geom ，删掉这个文件就恢复默认大小。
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
# 一次 nmcli 读完。逐块 device show 会在 NetworkManager 忙的时候把界面卡住。
collect_tsv() {
	local dev="" type="" state="" ac="" name="" uuid="" gw=""
	local route met pdev primary metric key val wradio whw rowhw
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
			metric=$met
		else
			primary=no
			metric=-
		fi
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
	backup_begin switch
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

check_priority_numbers() {
	local pri=$1 other=$2
	[[ "$pri" =~ ^[0-9]+$ && "$other" =~ ^[0-9]+$ ]] || die "优先级要填数字"
	[[ "$pri" -le 99999 && "$other" -le 99999 ]] || die "优先级要在 0 到 99999 之间。"
	[[ "$pri" -lt "$other" ]] || die "主网卡的数字要小于其它网卡。数字越小越优先。"
}

sync_routeedit_choice() {
	local dev=$1 pri=$2 other=$3 cfg py
	cfg=$(routeedit_cfg)
	py=$(python_bin)
	[[ -n "$py" ]] || die "没有 python3，没能写回路由配置。"
	mkdir -p "$(dirname "$cfg")"
	"$py" - "$cfg" "$dev" "$pri" "$other" <<'PY'
import pathlib, sys
path, dev, pri, other = sys.argv[1:]
file = pathlib.Path(path)
file.parent.mkdir(parents=True, exist_ok=True)
text = file.read_text(encoding="utf-8") if file.is_file() else ""
lines = text.splitlines()
out = []
saw_default = False
saw_metric = False
for line in lines:
    body = line.split("#", 1)[0].strip()
    parts = body.split()
    if parts[:1] == ["default"]:
        if not saw_default:
            out.append("default " + dev)
            saw_default = True
        continue
    if parts[:1] == ["metric"]:
        if not saw_metric:
            out.append("metric " + pri + " " + other)
            saw_metric = True
        continue
    out.append(line)
if not saw_default:
    out.append("default " + dev)
if not saw_metric:
    out.append("metric " + pri + " " + other)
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

primary_device() {
	local dev=$1 pri=${2:-} other=${3:-} uuid u state route now err dtype cfg target phone prefer=0
	require_device "$dev"
	if [[ -z "$pri" || -z "$other" ]]; then
		read_route_metrics
		[[ -n "$pri" ]] || pri=$ROUTE_PRI
		[[ -n "$other" ]] || other=$ROUTE_OTHER
	fi
	check_priority_numbers "$pri" "$other"
	state=$(dev_state "$dev")
	[[ "$state" == unmanaged ]] && die "$dev 未由 NetworkManager 托管，不能设为主网卡。"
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
	backup_begin primary
	snapshot_routeedit
	while read -r u; do
		[[ -n "$u" ]] && backup_conn "$u"
	done < <(list_lan_uuids)
	while IFS=: read -r u state; do
		case "$state" in
			ethernet|wifi) backup_device "$u" ;;
		esac
	done < <(LC_ALL=C nmcli -t -f DEVICE,TYPE device status 2>/dev/null)
	while read -r u; do
		[[ -n "$u" ]] || continue
		if [[ "$u" == "$(dev_uuid "$target")" ]]; then
			modify_metrics "$u" "$pri" 0 || die "没能写下 $target 的路由优先级"
		else
			modify_metrics "$u" "$other" 100 || die "没能写下其它网卡的路由优先级"
		fi
	done < <(list_lan_uuids)
	sync_routeedit_choice "$dev" "$pri" "$other"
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
	reapply_lan
	route=$(default_route)
	now=${route#*$'\t'}
	[[ "$route" == "$now" ]] && now=
	if [[ "$now" != "$target" ]]; then
		echo "正在重新连接 $target，让主路由生效。" >&2
		if ! err=$(LC_ALL=C nmcli --wait 8 connection up "$(dev_uuid "$target")" 2>&1); then
			echo "$err" >&2
			die "优先级已写上，但重新连接 $target 失败。"
		fi
		reapply_lan
		route=$(default_route)
		now=${route#*$'\t'}
		[[ "$route" == "$now" ]] && now=
	fi
	if [[ "$now" != "$target" ]]; then
		die "优先级已写上，但默认路由现在仍是 ${now:-没有}。可能有 VPN 的优先级更高。"
	fi
	if [[ "$target" != "$dev" ]]; then
		echo "已记下 $dev 为主网卡，优先级 $pri，其它 $other。"
		echo "手机 USB 共享 $target 正插着，现在上网走它。拔掉后才是 $dev。"
	else
		echo "已把 $dev 设为主网卡。优先级 $pri，其它有线/无线 $other。"
		if [[ "$prefer" -eq 1 ]]; then
			echo "手机 USB 共享优先仍开着。手机插上时用主优先级 $pri，拔掉后才是 $dev。"
		fi
	fi
	echo "routeedit 使用同一份配置：$(routeedit_cfg)"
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
		if [[ "$type" == 无线 ]]; then
			case "$hw" in
				yes) hwlabel=硬件开 ;;
				no) hwlabel=硬件关 ;;
				*) hwlabel=无硬件开关 ;;
			esac
			if [[ "$radio" == yes ]]; then swlabel=软件开; else swlabel=软件关; fi
			if [[ "$hw" == yes && "$radio" == yes ]]; then
				echo "$d  $type  $hwlabel  $swlabel  $state  $name"
			else
				echo "$d  $type  $hwlabel  $swlabel"
			fi
			continue
		fi
		if [[ "$primary" == yes ]]; then
			echo "$d  $type  $state  $ac  主路由  $name"
		else
			echo "$d  $type  $state  $ac  $name"
		fi
	done < <(collect_tsv)
}

cmd_dump() {
	local d type state ac name uuid gw primary metric radio hw
	while IFS=$'\t' read -r d type state ac name uuid gw primary metric radio hw; do
		printf '%s  %s  %s  autoconnect=%s  primary=%s  %s\n' \
			"$d" "$type" "$state" "$ac" "$primary" "$name"
	done < <(collect_tsv)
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
	local dev=$1 text pri other extra
	read_route_metrics
	if [[ -n "${DISPLAY:-}" ]] && have zenity; then
		text=$(zenity --entry --title="主网卡" \
			--text="两个数字，空格分开。前面是 $dev 的优先级，后面是其它有线/无线。数字越小越优先。" \
			--entry-text="$ROUTE_PRI $ROUTE_OTHER" 2>/dev/null) || return 0
		read -r pri other extra <<<"$text"
		if [[ -n "${extra:-}" || -z "${pri:-}" || -z "${other:-}" ]]; then
			zenity --error --title="主网卡" --text="要填两个数字，例如 100 900" 2>/dev/null || true
			return 0
		fi
		primary_device "$dev" "$pri" "$other"
		return 0
	fi
	primary_device "$dev"
}

zenity_loop() {
	local rows=() dev type state ac name uuid gw primary metric sel choice
	while true; do
		rows=()
		while IFS=$'\t' read -r dev type state ac name uuid gw primary metric; do
			[[ "$type" == ethernet ]] && type=有线 || type=无线
			[[ "$primary" == yes ]] && primary=主 || primary=
			[[ "$name" == - ]] && name=
			rows+=("$([[ ${#rows[@]} -eq 0 ]] && echo TRUE || echo FALSE)" \
				"$dev" "$type" "$(state_cn "$state")" "$primary" "$name")
		done < <(collect_tsv)
		if [[ ${#rows[@]} -eq 0 ]]; then
			zenity --error --title="网卡" --width=420 --text="没有找到有线或无线网卡。" 2>/dev/null || true
			return 1
		fi
		sel=$(zenity --list --radiolist --title="网卡" \
			--text="选择网卡。主路由那块负责上网。" \
			--column="" --column="网卡" --column="类型" --column="状态" --column="主" --column="配置" \
			--width=720 --height=320 --print-column=2 \
			"${rows[@]}" 2>/dev/null) || return 0
		[[ -z "${sel:-}" ]] && return 0
		choice=$(zenity --list --title="网卡 - $sel" --text="对 <b>$sel</b>：" \
			--column="操作" --width=420 --height=280 \
			"打开（允许自动连接）" \
			"关掉（不再自动连接）" \
			"设为主网卡" \
			"扫描并连接无线网络" \
			"连接设置" \
			2>/dev/null) || return 0
		case "$choice" in
			"打开（允许自动连接）") switch_device "$sel" on || true ;;
			"关掉（不再自动连接）") switch_device "$sel" off || true ;;
			"设为主网卡") ask_primary_metrics "$sel" || true ;;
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
import shutil
import subprocess
import sys
import threading

import gi
gi.require_version("Gtk", "3.0")
from gi.repository import GLib, Gtk

SELF = os.environ["NETSWITCH_SELF"]
GEOM = os.path.join(os.path.expanduser("~"), ".config", "systweak", "netswitch.geom")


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
    return subprocess.run([SELF, *args], text=True, capture_output=True)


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
    if dev["primary"]:
        metric = dev["metric"]
        if metric and metric != "-":
            bits.append("主路由，优先级 " + metric)
        else:
            bits.append("主路由")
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
                    self.note.set_text((proc.stderr or proc.stdout or "没能连上").strip())
                    return False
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

        self.primary_btn = Gtk.Button.new_with_label("设为主网卡")
        self.primary_btn.set_halign(Gtk.Align.START)
        self.primary_btn.set_no_show_all(True)
        self.primary_btn.set_tooltip_text("上网改走这块网卡。其它网卡保持连接。")
        self.primary_btn.connect("clicked", self.on_primary)

        self.wifi_btn = Gtk.Button.new_with_label("无线网络")
        self.wifi_btn.set_halign(Gtk.Align.START)
        self.wifi_btn.set_no_show_all(True)
        self.wifi_btn.set_tooltip_text("扫描并连接无线网络")
        self.wifi_btn.connect("clicked", self.on_wifi)

        actions = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=8)
        actions.pack_start(self.primary_btn, False, False, 0)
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
        show_primary = (not dev["primary"]) and dev["state"] != "unmanaged"
        self.primary_btn.set_visible(show_primary)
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
        pri, other = self.read_saved_metrics()
        dialog = Gtk.Dialog(title="主网卡", transient_for=self.app, flags=Gtk.DialogFlags.MODAL)
        dialog.add_button("取消", Gtk.ResponseType.CANCEL)
        dialog.add_button("设为主网卡", Gtk.ResponseType.OK)
        box = dialog.get_content_area()
        box.set_spacing(8)
        box.set_margin_top(8)
        box.set_margin_bottom(8)
        box.set_margin_start(8)
        box.set_margin_end(8)
        hint = Gtk.Label(xalign=0)
        hint.set_line_wrap(True)
        hint.set_width_chars(36)
        hint.set_text(
            "数字越小越优先。" + self.dev["device"] + " 用第一个数，其它有线/无线用第二个。"
            "如果已经有 routeedit 的配置文件，默认上网会写成这块网卡。"
        )
        box.pack_start(hint, False, False, 0)
        row = Gtk.Box(spacing=8)
        row.pack_start(Gtk.Label(label="主优先级"), False, False, 0)
        spin_pri = Gtk.SpinButton.new_with_range(0, 99999, 1)
        spin_pri.set_value(pri)
        row.pack_start(spin_pri, False, False, 0)
        row.pack_start(Gtk.Label(label="其它网卡"), False, False, 0)
        spin_other = Gtk.SpinButton.new_with_range(0, 99999, 1)
        spin_other.set_value(other)
        row.pack_start(spin_other, False, False, 0)
        box.pack_start(row, False, False, 0)
        dialog.show_all()
        response = dialog.run()
        chosen_pri = spin_pri.get_value_as_int()
        chosen_other = spin_other.get_value_as_int()
        dialog.destroy()
        if response != Gtk.ResponseType.OK:
            return
        if chosen_pri >= chosen_other:
            self.app.set_notice("主网卡的数字要小于其它网卡。数字越小越优先。")
            return
        self.app.run_action(["--primary", self.dev["device"], str(chosen_pri), str(chosen_other)])

    def read_saved_metrics(self):
        pri, other = 100, 900
        path = os.path.expanduser("~/.config/systweak/routeedit.tsv")
        if not os.path.isfile(path):
            return pri, other
        with open(path, encoding="utf-8") as handle:
            for raw in handle:
                body = raw.split("#", 1)[0].strip()
                parts = body.split()
                if len(parts) == 3 and parts[0] == "metric" and parts[1].isdigit() and parts[2].isdigit():
                    pri, other = int(parts[1]), int(parts[2])
        return pri, other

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
        self.set_titlebar(header)

        root = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=8)
        root.set_margin_top(8)
        root.set_margin_bottom(8)
        root.set_margin_start(8)
        root.set_margin_end(8)

        hint = Gtk.Label(xalign=0)
        hint.set_line_wrap(True)
        hint.set_text("无线的硬件开关是机身物理开关，软件改不了。软件开关与 GNOME 的 Wi-Fi 相同。有线开关管自动连接。")
        hint.get_style_context().add_class("dim-label")
        root.pack_start(hint, False, False, 0)

        self.err = Gtk.Label(xalign=0)
        self.err.set_line_wrap(True)
        self.err.set_no_show_all(True)
        self.err.set_visible(False)
        root.pack_start(self.err, False, False, 0)

        frame = Gtk.Frame()
        self.listbox = Gtk.ListBox()
        self.listbox.set_selection_mode(Gtk.SelectionMode.NONE)
        frame.add(self.listbox)
        root.pack_start(frame, True, True, 0)

        self.add(root)
        self.reload()
        GLib.timeout_add_seconds(3, self.on_tick)

    def set_notice(self, text):
        self.err.set_text(text or "")
        self.err.set_visible(bool(text))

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

    def _fill(self, devices):
        self.set_notice("")
        seen = set()
        for dev in devices:
            name = dev["device"]
            seen.add(name)
            row = self.rows.get(name)
            if row is None:
                row = DeviceRow(self, dev)
                self.rows[name] = row
                self.listbox.add(row)
                row.show_all()
                row.apply(dev)
            else:
                row.apply(dev)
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
                    self.alert((proc.stderr or proc.stdout or "操作失败").strip())
                else:
                    self.status_note = note
                    self.set_notice(note)
                self.reload()
                return False

            GLib.idle_add(done)

        threading.Thread(target=work, daemon=True).start()

    def alert(self, text):
        dialog = Gtk.MessageDialog(
            parent=self,
            flags=Gtk.DialogFlags.MODAL,
            message_type=Gtk.MessageType.WARNING,
            buttons=Gtk.ButtonsType.OK,
            text="没有完成",
        )
        dialog.format_secondary_text(text)
        dialog.run()
        dialog.destroy()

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
            parent=self,
            flags=Gtk.DialogFlags.MODAL,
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

choose_tui() {
	local choice dev pri other ssid pass hidden
	have nmcli || die "没有 nmcli。请先安装 network-manager。"
	while true; do
		choice=$(tui_menu "netswitch" "$(cmd_status 2>/dev/null | head -n 12)
方向键选择，回车确认。" \
			status "看状态" \
			on "开网卡" \
			off "关网卡" \
			primary "设主网卡" \
			scan "扫描 WiFi" \
			connect "连 WiFi" \
			undo "撤销最近一次" \
			quit "退出") || return 0
		case "$choice" in
		status)
			tui_msg "$(cmd_status 2>/dev/null)"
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
			pri=$(tui_input "主优先级（空=默认）" "") || continue
			other=$(tui_input "其它优先级（空=默认；填了一个就要两个都填）" "") || continue
			if [[ -n "$pri" || -n "$other" ]]; then
				[[ -n "$pri" && -n "$other" ]] || { tui_msg "两个优先级要一起填"; continue; }
				primary_device "$dev" "$pri" "$other" || true
			else
				primary_device "$dev" || true
			fi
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
	local arg=${1:-}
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
			[[ -n "${2:-}" && -n "${3:-}" ]] || die "用法：netswitch --switch 网卡 on|off"
			case "$3" in
				on|off) ;;
				*) die "只能是 on 或 off" ;;
			esac
			switch_device "$2" "$3"
			;;
		--primary)
			[[ -n "${2:-}" ]] || die "用法：netswitch --primary 网卡 [主优先级] [其它优先级]"
			if [[ -n "${3:-}" || -n "${4:-}" ]]; then
				[[ -n "${3:-}" && -n "${4:-}" ]] || die "两个优先级要一起填"
			fi
			primary_device "$2" "${3:-}" "${4:-}"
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
			cmd_undo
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
			choose_tui
			;;
		"")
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
