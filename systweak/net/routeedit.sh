#!/usr/bin/env bash
# routeedit —— 决定流量从哪块网卡出去。
#
# 默认走哪块网卡、某个网段走哪块，这两件事 GNOME 设置和 nm-connection-editor 能做。
# 两块网卡的网关是同一个 IP 时，它们决定不了「这个 IP 发给谁」。
# 同一个目的地址不能同时从两块网卡出去，这里用策略路由指定其中一块。
# 临时设置只改当前这次，重启后策略路由消失。
# 持久设置写入配置文件，并在开机、网卡热插拔时再读这个文件套用。
# 配置文件可以直接打开修改。脚本认 default / to / pin / prefer usb-phone，以 # 开头的行会忽略。
# 选了 default（或手机优先）时自动抢第一：其它网卡已配置最小 metric - 1；旧 metric 行忽略。
#
#   sudo routeedit                    打开窗口或终端菜单（要管理员）
#   sudo routeedit --tui              强制终端菜单
#   routeedit --plan 配置文件         只打印将要执行的命令（可不用 sudo）
#   sudo routeedit --apply 配置文件   临时改路由
#   sudo routeedit --persist 配置文件 持久设置
#   sudo routeedit --undo             撤销
#   routeedit --install               装到 ~/.local/bin（用桌面用户）
#
# 请用：sudo routeedit
# 普通权限不能打开窗口。用 sudo 时配置仍写回原用户目录。
# 策略路由只用优先级 18100–18179、路由表 201–240。不改防火墙，也不动其它优先级。
set -euo pipefail

SELF=$(readlink -f "$0")
PREF_LO=18100
PREF_HI=18179
TABLE_LO=201
TABLE_HI=240

die() {
	echo "$*" >&2
	exit 1
}

have() { command -v "$1" >/dev/null 2>&1; }

state_home() {
	local home=""
	if [[ -n "${ROUTEEDIT_HOME:-}" ]]; then
		home=$ROUTEEDIT_HOME
	elif [[ -n "${PKEXEC_UID:-}" ]]; then
		home=$(getent passwd "$PKEXEC_UID" | cut -d: -f6)
	elif [[ -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]]; then
		home=$(getent passwd "$SUDO_USER" | cut -d: -f6)
	else
		home=$HOME
	fi
	[[ -n "$home" && "$home" != / ]] || die "找不到用来保存路由选择的用户目录"
	printf '%s\n' "$home"
}

# sudo routeedit 时，HOME/配置回到原用户，并接上他的桌面会话。
if [[ "$(id -u)" -eq 0 ]]; then
	ROUTEEDIT_HOME="$(state_home)"
	export ROUTEEDIT_HOME
	if [[ -n "$ROUTEEDIT_HOME" && "$ROUTEEDIT_HOME" != / && -d "$ROUTEEDIT_HOME" ]]; then
		export HOME="$ROUTEEDIT_HOME"
		if [[ -z "${XAUTHORITY:-}" && -f "$ROUTEEDIT_HOME/.Xauthority" ]]; then
			export XAUTHORITY="$ROUTEEDIT_HOME/.Xauthority"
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

# 打开窗口/改路由必须是管理员。没有 root 就自动 sudo 再起一次。
# 已是 root，或 sudo 免密/缓存期内 → 自动提权；否则直接要求 sudo routeedit，不弹密码框。
ensure_root() {
	[[ "$(id -u)" -eq 0 ]] && return 0
	[[ "${ROUTEEDIT_REEXEC:-}" == 1 ]] && die "需要管理员权限。请执行：sudo routeedit $*"
	local home
	home="$(state_home)"
	export ROUTEEDIT_REEXEC=1
	export ROUTEEDIT_HOME="$home"
	if have sudo && sudo -n true 2>/dev/null; then
		exec sudo -n -E \
			env ROUTEEDIT_HOME="$home" ROUTEEDIT_REEXEC=1 \
			DISPLAY="${DISPLAY:-}" WAYLAND_DISPLAY="${WAYLAND_DISPLAY:-}" \
			XAUTHORITY="${XAUTHORITY:-}" \
			DBUS_SESSION_BUS_ADDRESS="${DBUS_SESSION_BUS_ADDRESS:-}" \
			XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-}" \
			"$SELF" "$@"
	fi
	die "需要管理员权限。请执行：sudo routeedit $*"
}

saved_path() {
	printf '%s\n' "$(state_home)/.config/systweak/routeedit.tsv"
}

backup_path() {
	printf '%s\n' "$(state_home)/.config/systweak/routeedit.backup"
}

install_path() {
	printf '%s\n' "${HOME}/.local/bin/routeedit"
}

cmd_install() {
	local dest
	[[ "$(id -u)" -eq 0 ]] && die "请用桌面用户执行：routeedit --install"
	dest=$(install_path)
	mkdir -p "$(dirname "$dest")"
	cp -f "$SELF" "$dest"
	chmod 755 "$dest"
	echo "已安装  $dest"
	echo "终端里执行：routeedit"
}

cmd_uninstall() {
	local dest
	[[ "$(id -u)" -eq 0 ]] && die "请用桌面用户执行：routeedit --uninstall"
	dest=$(install_path)
	rm -f "$dest"
	echo "已卸掉  $dest"
	echo "已保存的选择还在：$(saved_path)"
}

cmd_install_hook() {
	local home bin dest cfg
	[[ "$(id -u)" -eq 0 ]] || die "请用 sudo routeedit --install-hook"
	[[ -z "${ROUTEEDIT_FACTS:-}" ]] || die "测试模式不能安装开机套用"
	home=$(state_home)
	bin=$SELF
	cfg=$home/.config/systweak/routeedit.tsv
	dest=/etc/NetworkManager/dispatcher.d/90-routeedit
	[[ -d /etc/NetworkManager/dispatcher.d ]] || die "没有 NetworkManager 的 dispatcher 目录"
	cat >"$dest" <<EOF
#!/bin/bash
# 由 routeedit 写入。开机和网卡热插拔时读取同一份配置。
# 没插上的网卡先跳过，插上后下一次事件再套用。
case "\$2" in
	up|down|dhcp4-change) ;;
	*) exit 0 ;;
esac
[[ -f $(printf '%q' "$cfg") ]] || exit 0
export ROUTEEDIT_HOME=$(printf '%q' "$home")
export ROUTEEDIT_HOTPLUG=1
exec $(printf '%q' "$bin") --apply $(printf '%q' "$cfg")
EOF
	chmod 755 "$dest"
	echo "已接上开机和热插拔：$dest"
	echo "读取：$cfg"
}

cmd_remove_hook() {
	[[ "$(id -u)" -eq 0 ]] || die "请用 sudo routeedit --remove-hook"
	rm -f /etc/NetworkManager/dispatcher.d/90-routeedit
	echo "已去掉开机套用。"
}

valid_ifname() {
	[[ "$1" =~ ^[A-Za-z0-9_.:-]{1,15}$ ]]
}

valid_cidr() {
	[[ "$1" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}/[0-9]{1,2}$ ]]
}

valid_ip() {
	[[ "$1" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]
}

valid_uuid() {
	[[ "$1" =~ ^[0-9a-fA-F-]{8,}$ ]]
}

apply_stream() {
	local home=$1 line verb a b c d spec table pref dest key val old
	local sysctl_bin=/usr/sbin/sysctl
	[[ -x "$sysctl_bin" ]] || sysctl_bin=sysctl
	local -a tables=()
	home=$1
	mkdir -p "$home/.config/systweak"
	: >"$(backup_path).tmp"
	while IFS= read -r line || [[ -n "$line" ]]; do
		[[ -z "$line" || "$line" == \#* ]] && continue
		verb=${line%% *}
		rest=${line#"$verb"}
		rest=${rest# }
		case "$verb" in
			backup-metric)
				read -r a b c <<<"$rest"
				valid_uuid "$a" || die "拒绝的配置标识：$a"
				[[ "$b" =~ ^-?[0-9]+$ ]] || die "拒绝的优先级：$b"
				[[ -z "${c:-}" || "$c" =~ ^[0-9]+$ ]] || die "拒绝的 DNS 优先级：$c"
				printf 'metric\t%s\t%s\t%s\n' "$a" "$b" "${c:-}" >>"$(backup_path).tmp"
				;;
			backup-sysctl)
				read -r a b c <<<"$rest"
				valid_ifname "$a" || die "拒绝的网卡：$a"
				case "$b" in
					rp_filter|arp_filter|arp_ignore|arp_announce) ;;
					*) die "拒绝的内核参数：$b" ;;
				esac
				[[ "$c" =~ ^[0-9]+$ ]] || die "拒绝的参数值：$c"
				printf 'sysctl\t%s\t%s\t%s\n' "$a" "$b" "$c" >>"$(backup_path).tmp"
				;;
			clear-rules)
				pref=$PREF_LO
				while [[ "$pref" -le "$PREF_HI" ]]; do
					ip rule del pref "$pref" 2>/dev/null || true
					pref=$((pref + 1))
				done
				;;
			flush-table)
				table=$rest
				[[ "$table" =~ ^[0-9]+$ && "$table" -ge "$TABLE_LO" && "$table" -le "$TABLE_HI" ]] \
					|| die "拒绝的路由表：$table"
				ip route flush table "$table"
				printf 'table\t%s\n' "$table" >>"$(backup_path).tmp"
				;;
			route)
				table=${rest%% *}
				spec=${rest#"$table "}
				[[ "$table" =~ ^[0-9]+$ && "$table" -ge "$TABLE_LO" && "$table" -le "$TABLE_HI" ]] \
					|| die "拒绝的路由表：$table"
				[[ "$spec" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}/[0-9]{1,2}\ dev\ [A-Za-z0-9_.:-]{1,15}\ scope\ link$ \
					|| "$spec" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}/[0-9]{1,2}\ via\ ([0-9]{1,3}\.){3}[0-9]{1,3}\ dev\ [A-Za-z0-9_.:-]{1,15}\ onlink$ ]] \
					|| die "拒绝的路由：$spec"
				# shellcheck disable=SC2086
				ip route replace $spec table "$table"
				;;
			rule)
				# 行格式：rule 优先级 网段 表号
				read -r pref dest table <<<"$rest"
				[[ "$pref" =~ ^[0-9]+$ && "$pref" -ge "$PREF_LO" && "$pref" -le "$PREF_HI" ]] \
					|| die "拒绝的优先级：$pref"
				valid_cidr "$dest" || die "拒绝的网段：$dest"
				[[ "$table" =~ ^[0-9]+$ && "$table" -ge "$TABLE_LO" && "$table" -le "$TABLE_HI" ]] \
					|| die "拒绝的路由表：$table"
				ip rule del pref "$pref" 2>/dev/null || true
				ip rule add pref "$pref" to "$dest" lookup "$table"
				;;
			sysctl)
				read -r a b c <<<"$rest"
				valid_ifname "$a" || die "拒绝的网卡：$a"
				case "$b" in
					rp_filter|arp_filter|arp_ignore|arp_announce) ;;
					*) die "拒绝的内核参数：$b" ;;
				esac
				[[ "$c" =~ ^[0-2]$ ]] || die "拒绝的参数值：$c"
				"$sysctl_bin" -w "net.ipv4.conf.${a//./\/}.$b=$c" >/dev/null
				;;
			metric)
				read -r a b c <<<"$rest"
				valid_uuid "$a" || die "拒绝的配置标识：$a"
				[[ "$b" =~ ^-?[0-9]+$ ]] || die "拒绝的优先级：$b"
				[[ -z "${c:-}" || "$c" =~ ^[0-9]+$ ]] || die "拒绝的 DNS 优先级：$c"
				# 第三个数字是 DNS 优先级，和 netswitch 设主网卡用的是同一套：选中的连接写 0，其它写 100。
				if [[ -n "${c:-}" ]]; then
					nmcli connection modify "$a" \
						ipv4.route-metric "$b" ipv6.route-metric "$b" \
						ipv4.never-default no ipv6.never-default no \
						ipv4.dns-priority "$c" ipv6.dns-priority "$c" \
						|| nmcli connection modify "$a" \
							ipv4.route-metric "$b" \
							ipv4.never-default no \
							ipv4.dns-priority "$c"
				else
					nmcli connection modify "$a" \
						ipv4.route-metric "$b" ipv6.route-metric "$b" \
						ipv4.never-default no ipv6.never-default no
				fi
				# 只改配置不会立刻进内核，记下来最后统一 reapply。
				printf '%s\n' "$a" >>"${home}/.config/systweak/.routeedit-reapply-uuids"
				;;
			*)
				die "拒绝的操作：$line"
				;;
		esac
	done
	mv -f "$(backup_path).tmp" "$(backup_path)"
}

# nmcli 改完 route-metric 后，必须 reapply/up 才会反映到 ip route。
reapply_metric_uuids() {
	local home=$1 f uuid dev
	f="${home}/.config/systweak/.routeedit-reapply-uuids"
	[[ -f "$f" ]] || return 0
	while read -r uuid; do
		[[ -n "$uuid" ]] || continue
		dev=$(nmcli -g GENERAL.DEVICES connection show "$uuid" 2>/dev/null | head -1 || true)
		dev=${dev%%|*}
		if [[ -n "$dev" && -d "/sys/class/net/$dev" ]]; then
			nmcli device reapply "$dev" >/dev/null 2>&1 \
				|| nmcli --wait 8 connection up "$uuid" >/dev/null 2>&1 \
				|| true
		else
			nmcli --wait 8 connection up "$uuid" >/dev/null 2>&1 || true
		fi
	done < <(sort -u "$f")
	rm -f "$f"
}

cmd_apply() {
	local cfg=$1 home
	[[ -n "$cfg" && -f "$cfg" ]] || die "用法：sudo routeedit --apply 配置文件"
	[[ -z "${ROUTEEDIT_FACTS:-}" ]] || die "测试模式不能改路由"
	[[ "$(id -u)" -eq 0 ]] || die "请用 sudo routeedit --apply 配置文件"
	home=$(state_home)
	rm -f "${home}/.config/systweak/.routeedit-reapply-uuids"
	mkdir -p /run/lock
	exec 9>/run/lock/routeedit.lock
	flock -w 30 9 || die "另一轮路由设置还在进行"
	py --actions "$cfg" | apply_stream "$home"
	reapply_metric_uuids "$home"
	if [[ "${ROUTEEDIT_HOTPLUG:-}" == 1 ]]; then
		echo "已按配置套用（已 reapply，ip route 的 metric 应已更新）。没插上的网卡先跳过，插上后会再套用。"
	else
		echo "已按这次的配置改路由（已 reapply）。临时设置：重启后策略路由会消失。"
	fi
	echo "查看：ip -4 route show default    # 主路由 metric"
	echo "      ip rule show               # 网段/单 IP 策略（18100–18179）"
	echo "      ip route show table 201    # 举例：自定义表（有 to/pin 时才有）"
}

cmd_persist() {
	local cfg=$1
	[[ -n "$cfg" && -f "$cfg" ]] || die "用法：sudo routeedit --persist 配置文件"
	[[ -z "${ROUTEEDIT_FACTS:-}" ]] || die "测试模式不能改路由"
	[[ "$(id -u)" -eq 0 ]] || die "请用 sudo routeedit --persist 配置文件"
	cmd_install_hook
	ROUTEEDIT_HOTPLUG=1 cmd_apply "$cfg"
	echo "持久已打开。重启和热插拔都会读取：$cfg"
}

cmd_undo() {
	local pref line kind a b c home sysctl_bin
	[[ -z "${ROUTEEDIT_FACTS:-}" ]] || die "测试模式不能改路由"
	[[ "$(id -u)" -eq 0 ]] || die "请用 sudo routeedit --undo"
	home=$(state_home)
	pref=$PREF_LO
	while [[ "$pref" -le "$PREF_HI" ]]; do
		ip rule del pref "$pref" 2>/dev/null || true
		pref=$((pref + 1))
	done
	if [[ -f "$(backup_path)" ]]; then
		while IFS=$'\t' read -r kind a b c; do
			case "$kind" in
				table) ip route flush table "$a" 2>/dev/null || true ;;
				metric)
					nmcli connection modify "$a" \
						ipv4.route-metric "$b" ipv6.route-metric "$b" >/dev/null 2>&1 || true
					if [[ -n "${c:-}" ]]; then
						nmcli connection modify "$a" \
							ipv4.dns-priority "$c" ipv6.dns-priority "$c" >/dev/null 2>&1 \
							|| nmcli connection modify "$a" \
								ipv4.dns-priority "$c" >/dev/null 2>&1 || true
					fi
					;;
				sysctl)
					sysctl_bin=/usr/sbin/sysctl
					[[ -x "$sysctl_bin" ]] || sysctl_bin=sysctl
					"$sysctl_bin" -w "net.ipv4.conf.${a//./\/}.$b=$c" >/dev/null 2>&1 || true
					;;
			esac
		done <"$(backup_path)"
		rm -f "$(backup_path)"
	fi
	echo "已去掉本工具的策略路由，并恢复改过的优先级和内核参数。"
}

cmd_reset() {
	[[ -z "${ROUTEEDIT_FACTS:-}" ]] || die "测试模式不能改路由"
	[[ "$(id -u)" -eq 0 ]] || die "请用 sudo routeedit --reset"
	cmd_undo
	cmd_remove_hook
	echo "已恢复。策略路由已去掉，开机和热插拔不再套用。"
}

py() {
	/usr/bin/python3 - "$SELF" "$@" <<'PY'
import ipaddress
import os
import shlex
import subprocess
import sys
import tempfile

SELF = sys.argv[1]
ARGS = sys.argv[2:]
PREF_PIN = 18100
PREF_NET = 18130
TABLE_LO = 201
TABLE_HI = 240


class PlanError(Exception):
    pass


def die(text):
    print(text, file=sys.stderr)
    raise PlanError(text)


def sh_quote(text):
    return "'" + text.replace("'", "'\"'\"'") + "'"


def physical_nic(name):
    # Docker 的 veth、网桥、lo 等都在 virtual/net 下。手机 USB / 普通有线不在这里。
    try:
        target = os.path.realpath(os.path.join("/sys/class/net", name))
    except OSError:
        return False
    return "/devices/virtual/net/" not in target


def parse_net(text):
    try:
        return ipaddress.ip_network(text, strict=False)
    except ValueError:
        die("网段写得不对：" + text)


def parse_ip(text):
    try:
        return ipaddress.ip_address(text)
    except ValueError:
        die("IP 写得不对：" + text)


def phone_usb(name):
    # iPhone 用 ipheth，安卓 USB 共享多半用 rndis_host。普通 USB 网卡是别的驱动，不算这一类。
    link = os.path.join("/sys/class/net", name, "device", "driver")
    driver = os.path.basename(os.path.realpath(link))
    if driver in ("ipheth", "rndis_host"):
        return True
    if driver not in ("cdc_ether", "cdc_ncm"):
        return False
    blobs = []
    base = os.path.join("/sys/class/net", name, "device")
    for rel in ("interface", "manufacturer", "product", "../manufacturer", "../product"):
        path = os.path.normpath(os.path.join(base, rel))
        try:
            with open(path, encoding="utf-8", errors="replace") as handle:
                blobs.append(handle.read())
        except OSError:
            continue
    text = " ".join(blobs).lower()
    return any(word in text for word in ("android", "iphone", "ipad", "rndis"))


def configured_metric(dev):
    text = (dev.get("metric") or "").strip()
    if text.isdigit():
        return int(text)
    return None


def pick_auto_metric(devices, chosen):
    """选中块自动抢第一：比其它网卡已配置最小 metric 再小 1。
    并列最小也会 -1 拉开。返回 (target_or_None, 说明)。None = 已严格最优先。"""
    others = []
    for dev in devices:
        if not dev.get("uuid"):
            continue
        if dev.get("name") == chosen.get("name"):
            continue
        value = configured_metric(dev)
        if value is not None:
            others.append(value)
    chosen_m = configured_metric(chosen)
    if not others and chosen_m is not None:
        return None, "这块已是唯一写了优先级的网卡（配置 " + str(chosen_m) + "），不改数字。"
    if not others and chosen_m is None:
        return 100, "各网卡尚未写死优先级，给这块设为 100。"
    beat = min(others)
    if chosen_m is not None and chosen_m < beat:
        return None, "这块已是最优先（配置 " + str(chosen_m) + "，其它最小 " + str(beat) + "），不改数字。"
    if beat <= 0:
        die(
            "其它网卡优先级已是 0，没法再自动抢第一。"
            "请用 netswitch 先把其它网卡调高（例如 100/200/300）。"
        )
    target = beat - 1
    return target, "自动设为 " + str(target) + "（其它最小 " + str(beat) + " - 1）。其它网卡不动。"


def load_config(path):
    default = ""
    nets = []
    pins = []
    prefer_phone = False
    with open(path, encoding="utf-8") as handle:
        for raw in handle:
            line = raw.strip()
            if not line or line.startswith("#"):
                continue
            line = line.split("#", 1)[0].strip()
            if not line:
                continue
            parts = line.split()
            kind = parts[0]
            if kind == "default" and len(parts) == 2:
                default = "" if parts[1] == "-" else parts[1]
            elif kind == "to" and len(parts) == 3:
                nets.append((parts[1], parts[2]))
            elif kind == "pin" and len(parts) == 3:
                pins.append((parts[1], parts[2]))
            elif kind == "prefer" and len(parts) == 2 and parts[1] == "usb-phone":
                prefer_phone = True
            elif kind == "metric" and len(parts) in (2, 3):
                # 旧格式忽略：默认上网优先级改为每次自动算。
                continue
            else:
                die("配置里有无法识别的一行：" + line)
    return default, nets, pins, prefer_phone


def dump_live():
    facts = os.environ.get("ROUTEEDIT_FACTS", "")
    if facts:
        devices = []
        with open(facts, encoding="utf-8") as handle:
            for raw in handle:
                line = raw.strip()
                if not line or line.startswith("#"):
                    continue
                bits = line.split()
                if len(bits) < 5:
                    die("测试数据列数不对：" + line)
                name, kind, gw, addr, uuid = bits[:5]
                devices.append({
                    "name": name,
                    "type": kind,
                    "gw": "" if gw == "-" else gw,
                    "addr": "" if addr == "-" else addr,
                    "uuid": "" if uuid == "-" else uuid,
                    "metric": "",
                    "dns": "0",
                    "default": False,
                    "phone": len(bits) > 5 and bits[5] == "usb-phone",
                })
        return devices
    proc = subprocess.run(
        ["nmcli", "-t", "-f", "DEVICE,TYPE", "device", "status"],
        text=True, capture_output=True, check=False,
    )
    if proc.returncode != 0:
        die((proc.stderr or "读网卡失败").strip())
    devices = []
    for line in proc.stdout.splitlines():
        name, _, kind = line.partition(":")
        if kind not in ("ethernet", "wifi") or not name:
            continue
        if not physical_nic(name):
            continue
        show = subprocess.run(
            ["nmcli", "-g", "IP4.GATEWAY,IP4.ADDRESS,GENERAL.CON-UUID", "device", "show", name],
            text=True, capture_output=True, check=False,
        )
        fields = (show.stdout or "").splitlines()
        while len(fields) < 3:
            fields.append("")
        gw, addr, uuid = fields[0], fields[1], fields[2]
        if gw in ("", "--"):
            gw = ""
        if addr in ("", "--"):
            addr = ""
        addr = addr.splitlines()[0].strip() if addr else ""
        # nmcli -g 多个地址时用 | 接在一行。只要第一个。
        addr = addr.split("|", 1)[0].strip()
        if uuid in ("", "--"):
            uuid = ""
        metric = ""
        dns = "0"
        if uuid:
            shown = subprocess.run(
                ["nmcli", "-g", "ipv4.route-metric,ipv4.dns-priority", "connection", "show", uuid],
                text=True, capture_output=True, check=False,
            )
            shown_lines = (shown.stdout or "").splitlines()
            metric = shown_lines[0].strip() if shown_lines else ""
            dns = shown_lines[1].strip() if len(shown_lines) > 1 else "0"
            if metric in ("", "--"):
                metric = ""
            if dns in ("", "--"):
                dns = "0"
        devices.append({
            "name": name,
            "type": kind,
            "gw": gw,
            "addr": addr,
            "uuid": uuid,
            "metric": metric,
            "dns": dns,
            "default": False,
            "phone": phone_usb(name),
        })
    best = None
    route = subprocess.run(["ip", "-4", "route", "show", "default"], text=True, capture_output=True, check=False)
    for line in (route.stdout or "").splitlines():
        parts = line.split()
        if "dev" not in parts or "metric" not in parts:
            continue
        dev = parts[parts.index("dev") + 1]
        metric = int(parts[parts.index("metric") + 1])
        if best is None or metric < best[0]:
            best = (metric, dev)
    if best:
        for dev in devices:
            if dev["name"] == best[1]:
                dev["default"] = True
                # 不把内核实时 metric（NM 连通性惩罚可能 +20000）当成配置值
    return devices


def device_map(devices):
    return {dev["name"]: dev for dev in devices}


def need_dev(devices, name):
    dev = device_map(devices).get(name)
    if dev is None:
        if os.environ.get("ROUTEEDIT_HOTPLUG") == "1":
            return None
        die("没有网卡 " + name + "。名字以 ip link 里的为准。没插上的网卡可以写进配置，持久设置会等它插上。")
    return dev


def build(devices, default, nets, pins, prefer_phone=False):
    comments = []
    actions = ["clear-rules"]
    # 只给配置里真正用到的网卡分表。不要按名字哈希，也不要把 Docker veth 算进来。
    names = sorted({nic for _dest, nic in (nets + pins)})
    limit = TABLE_HI - TABLE_LO + 1
    if len(names) > limit:
        die("用到的网卡超过 " + str(limit) + " 块，路由表不够分。")
    used_tables = {name: TABLE_LO + i for i, name in enumerate(names)}

    chosen = None
    if default:
        chosen = need_dev(devices, default)
        if chosen is None:
            comments.append(default + " 还没插上，默认路由这次先不改。")
            chosen = None
        elif not chosen["uuid"]:
            if os.environ.get("ROUTEEDIT_HOTPLUG") == "1":
                comments.append(chosen["name"] + " 还没有连接配置，默认路由这次先不改。")
                chosen = None
            else:
                die(chosen["name"] + " 还没有连接配置，不能把它设成默认。")
    phone_now = False
    if prefer_phone:
        phones = [dev for dev in devices if dev.get("phone")]
        phone = next((dev for dev in phones if dev.get("addr")), None)
        if phone is None and phones:
            phone = phones[0]
        if phone is None:
            comments.append("手机 USB 共享优先已打开。现在没有这类网卡，默认上网仍按所选网卡。")
        elif not phone.get("uuid"):
            if os.environ.get("ROUTEEDIT_HOTPLUG") == "1":
                comments.append(phone["name"] + " 是手机 USB 共享，还没有连接配置，这次先不把它设成默认。")
            else:
                die(phone["name"] + " 是手机 USB 共享，还没有连接配置，不能把它设成默认。")
        else:
            phone_now = True
            chosen = phone
    if chosen is not None:
        target, metric_note = pick_auto_metric(devices, chosen)
        if phone_now:
            comments.append(
                "手机 USB 共享 " + chosen["name"] + " 已插上，默认上网走它。"
                + metric_note
                + "拔掉后回到所选的默认网卡。长期多块排序请用 netswitch。"
            )
        else:
            comments.append(
                "默认上网走 " + chosen["name"] + "。" + metric_note
                + "长期多块排序请用 netswitch 分别设 100/200/300。"
            )
        if chosen.get("uuid") and target is not None:
            old = chosen.get("metric") or str(target)
            old_dns = chosen.get("dns") or "0"
            actions.append("backup-metric " + chosen["uuid"] + " " + old + " " + old_dns)
            actions.append("metric " + chosen["uuid"] + " " + str(target) + " 0")

    touched = set()
    pref = PREF_PIN
    for ip_text, nic in pins:
        dest = parse_ip(ip_text)
        dev = need_dev(devices, nic)
        if dev is None:
            comments.append(nic + " 还没插上，" + ip_text + " 这次先不发给它。")
            continue
        if not dev["addr"]:
            if os.environ.get("ROUTEEDIT_HOTPLUG") == "1":
                comments.append(dev["name"] + " 还没有 IPv4 地址，" + ip_text + " 这次先不发给它。")
                continue
            die(dev["name"] + " 还没有 IPv4 地址，不能把 " + ip_text + " 发给它。")
        if pref > PREF_NET - 1:
            die("指定的 IP 太多了。")
        table = used_tables[dev["name"]]
        comments.append("目的地 " + ip_text + " 发给 " + dev["name"] + "。同一个目的 IP 不能同时从两块网卡出去。")
        actions.append("flush-table " + str(table))
        actions.append("route " + str(table) + " " + ip_text + "/32 dev " + dev["name"] + " scope link")
        actions.append("rule " + str(pref) + " " + ip_text + "/32 " + str(table))
        touched.add(dev["name"])
        pref += 1
        for other in devices:
            if other["name"] != dev["name"] and other["gw"] == ip_text:
                touched.add(other["name"])

    pref = PREF_NET
    for cidr, nic in nets:
        network = parse_net(cidr)
        dev = need_dev(devices, nic)
        if dev is None:
            comments.append(nic + " 还没插上，" + cidr + " 这次先不走它。")
            continue
        if pref > 18179:
            die("网段太多了。")
        table = used_tables[dev["name"]]
        local = None
        if dev["addr"]:
            local = ipaddress.ip_network(dev["addr"], strict=False)
        actions.append("flush-table " + str(table))
        if local is not None and network.subnet_of(local):
            comments.append(cidr + " 走 " + dev["name"] + "（这是它自己的网段）。")
            actions.append("route " + str(table) + " " + str(network) + " dev " + dev["name"] + " scope link")
        else:
            if not dev["gw"]:
                if os.environ.get("ROUTEEDIT_HOTPLUG") == "1":
                    comments.append(dev["name"] + " 还没有网关，" + cidr + " 这次先不走它。")
                    continue
                die(dev["name"] + " 没有网关，不能把 " + cidr + " 交给它。")
            comments.append(cidr + " 走 " + dev["name"] + "，下一跳 " + dev["gw"] + "（只在这块网卡上找）。")
            actions.append(
                "route " + str(table) + " " + str(network)
                + " via " + dev["gw"] + " dev " + dev["name"] + " onlink"
            )
        actions.append("rule " + str(pref) + " " + str(network) + " " + str(table))
        touched.add(dev["name"])
        pref += 1

    pinned = {ip_text for ip_text, _nic in pins}
    shared = {}
    for dev in devices:
        if dev["gw"]:
            shared.setdefault(dev["gw"], []).append(dev["name"])
    for gw, names in shared.items():
        if len(names) > 1 and gw not in pinned:
            comments.append(
                gw + " 同时是 " + "、".join(names) + " 的网关。没有指定这个地址发给谁，内核会自己选。"
            )

    for name in sorted(touched):
        dev = need_dev(devices, name)
        for key in ("rp_filter", "arp_filter", "arp_ignore", "arp_announce"):
            if os.environ.get("ROUTEEDIT_FACTS"):
                old = "1" if key == "rp_filter" else "0"
            else:
                proc = subprocess.run(
                    ["/usr/sbin/sysctl", "-n", "net.ipv4.conf." + name.replace(".", "/") + "." + key],
                    text=True, capture_output=True, check=False,
                )
                old = (proc.stdout or "").strip() or "0"
            actions.append("backup-sysctl " + name + " " + key + " " + old)
        actions.append("sysctl " + name + " rp_filter 2")
        actions.append("sysctl " + name + " arp_filter 1")
        actions.append("sysctl " + name + " arp_ignore 1")
        actions.append("sysctl " + name + " arp_announce 2")

    # flush 每个表只留一次，放在路由前面。
    flushed = []
    ordered = []
    for line in actions:
        if line.startswith("flush-table "):
            if line in flushed:
                continue
            flushed.append(line)
        ordered.append(line)
    # 把 flush 挪到对应 route 之前已经满足；重复的跳过即可。
    if not comments:
        comments.append("没有要改的默认网卡、网段或指定 IP。仍会清掉这个工具以前加的策略路由。")
    return comments, ordered


def print_plan(comments, actions):
    for line in comments:
        print("# " + line)
    for line in actions:
        print(line)


def cmd_dump():
    for dev in dump_live():
        print("\t".join([
            dev["name"], dev["type"], dev["gw"] or "-", dev["addr"] or "-",
            dev["uuid"] or "-", dev["metric"] or "-", "yes" if dev["default"] else "no",
        ]))


def cmd_plan(path, actions_only):
    devices = dump_live()
    default, nets, pins, prefer_phone = load_config(path)
    comments, actions = build(devices, default, nets, pins, prefer_phone)
    if actions_only:
        for line in actions:
            print(line)
    else:
        print_plan(comments, actions)


def saved_file():
    home = os.environ.get("ROUTEEDIT_HOME") or os.path.expanduser("~")
    return os.path.join(home, ".config", "systweak", "routeedit.tsv")


def editor_file():
    return os.path.join(os.path.dirname(saved_file()), "routeedit.editor")


OPENERS = (
    ("xdg-open", "系统默认程序"),
    ("gnome-text-editor", "GNOME 文本编辑器"),
    ("gedit", "gedit"),
    ("mousepad", "Mousepad"),
    ("kate", "Kate"),
    ("pluma", "Pluma"),
    ("xed", "Xed"),
)


CONFIG_HEADER = """# routeedit 的配置文件。可以直接改，改完脚本按这里的内容读。
# 字段用空格或 Tab 分开，连续空白算一个。不要用逗号。
# 以 # 开头的整行会忽略，一行里 # 后面的字也会忽略。
# 窗口点「重新读取」立刻按文件刷新。做过持久设置后，重启和网卡热插拔也会读这个文件。
#
# default 网卡名
#     默认上网走这块。default - 表示不改默认路由。
# to 网段 网卡名
#     例如：to 10.0.0.0/8 enp2s0
# pin IP 网卡名
#     例如：pin 192.168.1.1 enp2s0
#     同一个目的 IP 只能发给一块网卡。没插上的网卡可以先写上，插上后再生效。
# prefer usb-phone
#     手机 USB 共享插上后默认上网走它，不看网卡名字。拔掉后回到 default 那一块。
# 优先级：选了 default（或手机优先）时自动设为「当前已配置最小 metric - 1」。
#     不写 metric 行。旧配置里的 metric 行会被忽略。多块长期排序用 netswitch。
"""


def write_config(path, default, nets, pins, prefer_phone=False):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    lines = [CONFIG_HEADER.rstrip("\n"), "default " + (default or "-")]
    if prefer_phone:
        lines.append("prefer usb-phone")
    for cidr, nic in nets:
        lines.append("to " + cidr + " " + nic)
    for ip_text, nic in pins:
        lines.append("pin " + ip_text + " " + nic)
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as handle:
        handle.write("\n".join(lines) + "\n")
    os.replace(tmp, path)


def shutil_which(name):
    import shutil
    return shutil.which(name)


def make_askpass():
    # 给 sudo -A 用的图形密码框。麒麟上 pkexec 常失败，这条路更稳。
    import shutil
    zenity = shutil.which("zenity")
    kdialog = shutil.which("kdialog")
    if zenity:
        body = (
            "#!/bin/sh\n"
            "exec %s --password --title=%s --text=%s\n"
            % (
                sh_quote(zenity),
                sh_quote("路由设置"),
                sh_quote("改路由需要管理员密码"),
            )
        )
    elif kdialog:
        body = (
            "#!/bin/sh\n"
            "exec %s --title %s --password %s\n"
            % (
                sh_quote(kdialog),
                sh_quote("路由设置"),
                sh_quote("改路由需要管理员密码"),
            )
        )
    else:
        return None
    fd, path = tempfile.mkstemp(prefix="routeedit-askpass-", suffix=".sh")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            handle.write(body)
        os.chmod(path, 0o700)
    except Exception:
        try:
            os.unlink(path)
        except OSError:
            pass
        return None
    return path


def run_root(*args):
    if os.environ.get("ROUTEEDIT_FACTS"):
        die("测试模式不能改路由")
    home = os.environ.get("ROUTEEDIT_HOME") or os.path.expanduser("~")
    env = os.environ.copy()
    env["ROUTEEDIT_HOME"] = home
    root_cmd = [SELF, *args]
    if os.geteuid() == 0:
        proc = subprocess.run(root_cmd, text=True, capture_output=True, env=env)
        if proc.returncode != 0:
            die((proc.stderr or proc.stdout or "没有改成").strip())
        return (proc.stdout or "").strip()

    if not shutil_which("sudo"):
        die("没有 sudo，不能改路由。")

    elev = ["sudo", "-n", "env", "ROUTEEDIT_HOME=" + home, SELF, *args]
    # 1) 免密（deploy 已放行 routeedit）：直接改，不弹窗、不卡界面
    proc = subprocess.run(elev, text=True, capture_output=True)
    out = ((proc.stdout or "") + "\n" + (proc.stderr or "")).strip()
    if proc.returncode == 0:
        return (proc.stdout or "").strip()
    need_pw = (
        "password is required" in out
        or "a password is required" in out
        or "a terminal is required" in out
        or "需要密码" in out
    )
    if not need_pw and out:
        # 命令本身失败（不是缺密码）
        die(out)

    texts = []
    if out:
        texts.append(out)

    # 2) 图形密码框：sudo -A
    askpass = make_askpass()
    if askpass:
        try:
            ask_env = env.copy()
            ask_env["SUDO_ASKPASS"] = askpass
            proc = subprocess.run(
                ["sudo", "-A", "env", "ROUTEEDIT_HOME=" + home, SELF, *args],
                text=True, capture_output=True, env=ask_env,
            )
            if proc.returncode == 0:
                return (proc.stdout or "").strip()
            texts.append((proc.stderr or proc.stdout or "").strip())
        finally:
            try:
                os.unlink(askpass)
            except OSError:
                pass

    # 3) pkexec
    if shutil_which("pkexec"):
        proc = subprocess.run(
            ["pkexec", "/usr/bin/env", "ROUTEEDIT_HOME=" + home, SELF, *args],
            text=True, capture_output=True,
        )
        if proc.returncode == 0:
            return (proc.stdout or "").strip()
        texts.append((proc.stderr or proc.stdout or "").strip())

    detail = "\n".join(t for t in texts if t)
    die(
        "没能取得管理员权限，路由没有改。\n"
        "请先：sudo systweak/net/deploy.sh install\n"
        "或终端执行：sudo routeedit " + " ".join(args) + "\n"
        + (("\n" + detail) if detail else "")
    )


def run_apply(path):
    return run_root("--apply", path)


def gui():
    import shutil
    import time
    import gi
    gi.require_version("Gtk", "3.0")
    from gi.repository import GLib, Gtk

    devices = dump_live()
    if not devices:
        die("没有找到有线或无线网卡。")

    geom_path = os.path.join(os.path.expanduser("~"), ".config", "systweak", "routeedit.geom")

    def load_window_size(default_w, default_h):
        try:
            text = open(geom_path, encoding="utf-8").read().split()
            width, height = int(text[0]), int(text[1])
        except (OSError, ValueError, IndexError):
            return default_w, default_h
        if width < 480 or height < 360:
            return default_w, default_h
        return width, height

    def save_window_size(width, height):
        if width < 480 or height < 360:
            return
        os.makedirs(os.path.dirname(geom_path), exist_ok=True)
        tmp = geom_path + ".tmp"
        with open(tmp, "w", encoding="utf-8") as handle:
            handle.write("%d %d\n" % (width, height))
        os.replace(tmp, geom_path)

    class Editor(Gtk.Window):
        def __init__(self):
            super().__init__(title="路由")
            self.devices = devices
            self.nets = []
            self.pins = []
            self._geom_timer = None
            self._last_size = None
            self._closing = False
            self._saved_size = load_window_size(640, 520)
            self.set_default_size(*self._saved_size)
            self.set_position(Gtk.WindowPosition.CENTER)
            self.connect("configure-event", self.on_configure)
            self.connect("delete-event", self.on_delete)
            self.connect("destroy", self.on_destroy)
            header = Gtk.HeaderBar()
            header.set_show_close_button(True)
            header.set_title("路由")
            header.set_subtitle("请用 sudo routeedit 打开。改完马上生效")
            self.set_titlebar(header)
            self.set_resizable(True)
            self.set_size_request(480, 360)

            outer = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=0)
            self._banner_timer = None
            scroll = Gtk.ScrolledWindow()
            scroll.set_policy(Gtk.PolicyType.AUTOMATIC, Gtk.PolicyType.AUTOMATIC)
            scroll.set_hexpand(True)
            scroll.set_vexpand(True)
            try:
                scroll.set_propagate_natural_width(True)
            except AttributeError:
                pass

            root = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=8)
            root.set_margin_top(8)
            root.set_margin_bottom(8)
            root.set_margin_start(8)
            root.set_margin_end(8)
            hint = Gtk.Label(xalign=0)
            hint.set_line_wrap(True)
            hint.set_text(
                "要改主路由：先选「默认上网」再点临时/持久设置。"
                "网段和单个 IP 写在策略路由里，用 ip rule / ip route show table N 看，"
                "不一定出现在普通的 ip route 里。"
                "临时设置重启后策略路由消失；持久设置会写配置文件并在开机/热插拔时再套用。"
            )
            hint.get_style_context().add_class("dim-label")
            root.pack_start(hint, False, False, 0)

            current_row = Gtk.Box(spacing=8)
            current_title = Gtk.Label(label="目前默认网卡", xalign=0)
            current_title.get_style_context().add_class("heading")
            self.current_value = Gtk.Label(xalign=0)
            self.current_value.set_selectable(True)
            self.current_value.set_hexpand(True)
            current_row.pack_start(current_title, False, False, 0)
            current_row.pack_start(self.current_value, True, True, 0)
            root.pack_start(current_row, False, False, 0)
            self.refresh_current()

            default_row = Gtk.Box(spacing=8)
            default_row.pack_start(Gtk.Label(label="默认上网", xalign=0), False, False, 0)
            self.default_combo = Gtk.ComboBoxText()
            self.default_combo.append("", "不修改")
            for dev in devices:
                self.default_combo.append(dev["name"], self.label_of(dev))
            self.default_combo.set_active_id("")
            self.default_combo.connect("changed", lambda *_: self.update_metric_preview())
            default_row.pack_start(self.default_combo, True, True, 0)
            root.pack_start(default_row, False, False, 0)
            self.metric_preview = Gtk.Label(xalign=0)
            self.metric_preview.set_line_wrap(True)
            self.metric_preview.get_style_context().add_class("dim-label")
            root.pack_start(self.metric_preview, False, False, 0)
            metric_hint = Gtk.Label(xalign=0)
            metric_hint.set_line_wrap(True)
            metric_hint.set_text(
                "选了「默认上网」会自动抢第一：已配置最小优先级 - 1，其它网卡不动。"
                "「不修改」则完全不碰优先级。长期多块排序用 netswitch。"
                "内核若多出约 +20000 是 NM 连通性惩罚，不是写错。"
            )
            metric_hint.get_style_context().add_class("dim-label")
            root.pack_start(metric_hint, False, False, 0)
            self.phone_check = Gtk.CheckButton(label="手机 USB 共享优先")
            self.phone_check.connect("toggled", lambda *_: self.update_metric_preview())
            root.pack_start(self.phone_check, False, False, 0)
            phone_hint = Gtk.Label(xalign=0)
            phone_hint.set_line_wrap(True)
            phone_hint.set_text("这类网卡插上就作为默认上网，同样自动抢第一。拔掉后回到上面选的那块。普通 USB 网卡不算。")
            phone_hint.get_style_context().add_class("dim-label")
            root.pack_start(phone_hint, False, False, 0)
            self.update_metric_preview()

            root.pack_start(self.heading("网段走哪块网卡"), False, False, 0)
            net_hint = Gtk.Label(xalign=0)
            net_hint.set_line_wrap(True)
            net_hint.set_text("按网段（CIDR，如 10.0.0.0/8）指定出口网卡。")
            net_hint.get_style_context().add_class("dim-label")
            root.pack_start(net_hint, False, False, 0)
            self.net_box = Gtk.ListBox()
            self.net_box.set_selection_mode(Gtk.SelectionMode.NONE)
            root.pack_start(self.net_box, False, False, 0)
            add_net = Gtk.Button.new_with_label("添加网段")
            add_net.set_halign(Gtk.Align.START)
            add_net.connect("clicked", lambda *_: self.add_net("", ""))
            root.pack_start(add_net, False, False, 0)

            root.pack_start(self.heading("这个 IP 发给哪块网卡"), False, False, 0)
            pin_hint = Gtk.Label(xalign=0)
            pin_hint.set_line_wrap(True)
            pin_hint.set_text("个别 IP 的特殊指定（如两块网卡同网关时，把网关 IP 钉到其中一块）。")
            pin_hint.get_style_context().add_class("dim-label")
            root.pack_start(pin_hint, False, False, 0)
            self.pin_box = Gtk.ListBox()
            self.pin_box.set_selection_mode(Gtk.SelectionMode.NONE)
            root.pack_start(self.pin_box, False, False, 0)
            add_pin = Gtk.Button.new_with_label("添加一个 IP")
            add_pin.set_halign(Gtk.Align.START)
            add_pin.connect("clicked", lambda *_: self.add_pin("", ""))
            root.pack_start(add_pin, False, False, 0)

            self.note = Gtk.Label(xalign=0)
            self.note.set_line_wrap(True)
            self.note.set_selectable(True)
            root.pack_start(self.note, False, False, 0)
            path_label = Gtk.Label(xalign=0)
            path_label.set_line_wrap(True)
            path_label.set_selectable(True)
            path_label.set_text("配置文件：" + saved_file())
            path_label.get_style_context().add_class("dim-label")
            root.pack_start(path_label, False, False, 0)
            self.always_check = Gtk.CheckButton(label="以后用这个打开配置文件")
            self._syncing_always = False
            self.always_check.connect("toggled", self.on_always_toggled)
            root.pack_start(self.always_check, False, False, 0)
            self.sync_always_check()

            viewport = Gtk.Viewport()
            viewport.add(root)
            scroll.add(viewport)
            outer.pack_start(scroll, True, True, 0)

            buttons = Gtk.Box(spacing=8)
            buttons.set_margin_top(6)
            buttons.set_margin_bottom(8)
            buttons.set_margin_start(8)
            buttons.set_margin_end(8)
            for text, handler in (
                ("预览", self.on_preview),
                ("临时设置", self.on_once),
                ("持久设置", self.on_persist),
                ("打开配置文件", self.on_open_file),
                ("重新读取", self.on_reload),
                ("恢复默认", self.on_reset),
            ):
                button = Gtk.Button.new_with_label(text)
                button.connect("clicked", handler)
                buttons.pack_start(button, False, False, 0)
            outer.pack_start(buttons, False, False, 0)
            self.add(outer)
            self.load_saved()
            self.prefill_shared()

        def banner(self, text, ok=True):
            """彩色横幅只显示短结果，禁止弹窗。"""
            head = "设置成功" if ok else "设置失败"
            bg = "#1b5e20" if ok else "#b71c1c"
            self.note.set_markup(
                '<span background="%s" foreground="#ffffff" size="x-large" weight="bold">'
                "&#160;%s&#160;</span>"
                % (bg, head)
            )
            if self._banner_timer:
                GLib.source_remove(self._banner_timer)
            self._banner_timer = GLib.timeout_add(8000, self._banner_clear)
            if shutil.which("notify-send"):
                args = [
                    "notify-send", "-a", "routeedit", "-t", "5000",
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
            self.note.set_use_markup(False)
            self.note.set_text("")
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

        def refresh_current(self):
            name = ""
            for dev in dump_live():
                if dev["default"]:
                    name = dev["name"]
                    break
            self.current_value.set_text(name)

        def heading(self, text):
            label = Gtk.Label(label=text, xalign=0)
            label.get_style_context().add_class("heading")
            return label

        def label_of(self, dev):
            if dev.get("phone"):
                kind = "手机USB"
            elif dev["type"] == "ethernet":
                kind = "有线"
            else:
                kind = "无线"
            gw = dev["gw"] or "无网关"
            return kind + " " + dev["name"] + "  网关 " + gw

        def names(self):
            return [dev["name"] for dev in self.devices]

        def add_net(self, cidr, nic):
            self._add_row(self.net_box, cidr or "", nic, "例如 10.0.0.0/8")

        def add_pin(self, ip_text, nic):
            self._add_row(self.pin_box, ip_text or "", nic, "例如 192.168.1.1")

        def _add_row(self, box, text, nic, placeholder):
            row = Gtk.ListBoxRow()
            line = Gtk.Box(spacing=8)
            line.set_margin_top(4)
            line.set_margin_bottom(4)
            entry = Gtk.Entry()
            entry.set_text(text)
            entry.set_placeholder_text(placeholder)
            entry.set_width_chars(18)
            combo = Gtk.ComboBoxText()
            if box is self.pin_box:
                combo.append("", "不指定")
            for name in self.names():
                combo.append(name, name)
            if nic and nic in self.names():
                combo.set_active_id(nic)
            elif box is self.pin_box:
                combo.set_active_id("")
            elif self.names():
                combo.set_active(0)
            remove = Gtk.Button.new_with_label("去掉")
            remove.connect("clicked", lambda *_: box.remove(row))
            line.pack_start(entry, False, False, 0)
            line.pack_start(combo, True, True, 0)
            line.pack_end(remove, False, False, 0)
            row.add(line)
            row.entry = entry
            row.combo = combo
            box.add(row)
            box.show_all()

        def collect(self, box, allow_empty):
            rows = []
            for row in box.get_children():
                text = row.entry.get_text().strip()
                nic = row.combo.get_active_id() or ""
                if not text:
                    continue
                if not nic:
                    if allow_empty:
                        continue
                    die(text + " 还没有选择网卡。")
                rows.append((text, nic))
            return rows

        def load_saved(self):
            path = saved_file()
            if not os.path.isfile(path):
                return
            default, nets, pins, prefer_phone = load_config(path)
            self.phone_check.set_active(prefer_phone)
            if default:
                self.default_combo.set_active_id(default)
            for cidr, nic in nets:
                self.add_net(cidr, nic)
            for ip_text, nic in pins:
                self.add_pin(ip_text, nic)
            self.update_metric_preview()

        def prefill_shared(self):
            existing = set()
            for row in self.pin_box.get_children():
                text = row.entry.get_text().strip()
                if text:
                    existing.add(text)
            groups = {}
            for dev in self.devices:
                if dev["gw"]:
                    groups.setdefault(dev["gw"], []).append(dev["name"])
            for gw, names in groups.items():
                if len(names) > 1 and gw not in existing:
                    self.add_pin(gw, "")

        def preview_chosen(self):
            """预览当前会抢第一的那块网卡（与 build 一致）。"""
            if self.phone_check.get_active():
                phones = [dev for dev in self.devices if dev.get("phone")]
                phone = next((dev for dev in phones if dev.get("addr")), None)
                if phone is None and phones:
                    phone = phones[0]
                if phone is not None and phone.get("uuid"):
                    return phone
            default = self.default_combo.get_active_id() or ""
            if not default:
                return None
            return device_map(self.devices).get(default)

        def update_metric_preview(self):
            chosen = self.preview_chosen()
            if chosen is None:
                self.metric_preview.set_text("优先级：不修改默认上网时不动；选中后自动抢第一（最小 - 1）。")
                return
            try:
                target, note = pick_auto_metric(self.devices, chosen)
            except PlanError as exc:
                self.metric_preview.set_text(str(exc))
                return
            if target is None:
                self.metric_preview.set_text("优先级：" + note)
            else:
                self.metric_preview.set_text("优先级：将给 " + chosen["name"] + " " + note)

        def form(self):
            default = self.default_combo.get_active_id() or ""
            return (
                default,
                self.collect(self.net_box, False),
                self.collect(self.pin_box, True),
                self.phone_check.get_active(),
            )

        def plan_text(self):
            self.devices = dump_live()
            default, nets, pins, prefer_phone = self.form()
            comments, actions = build(self.devices, default, nets, pins, prefer_phone)
            lines = ["# " + line for line in comments]
            lines.extend(actions)
            return "\n".join(lines)

        def on_preview(self, *_args):
            try:
                text = self.plan_text()
            except PlanError as exc:
                self.note.set_text(str(exc))
                return
            self.show_text("预览", text)

        def confirm(self, text):
            dialog = Gtk.MessageDialog(
                parent=self,
                modal=True,
                message_type=Gtk.MessageType.QUESTION,
                buttons=Gtk.ButtonsType.OK_CANCEL,
                text=text,
            )
            response = dialog.run()
            dialog.destroy()
            return response == Gtk.ResponseType.OK

        def on_once(self, *_args):
            if not self.confirm("只改这一次。重启后策略路由消失。已经持久的配置文件不会被改掉。"):
                return
            self.apply_form(save=False)

        def on_persist(self, *_args):
            if not self.confirm("写入配置文件，现在就套用，并在重启和网卡热插拔时再读这个文件。"):
                return
            self.apply_form(save=True, persist=True)

        def clear_rows(self):
            for box in (self.net_box, self.pin_box):
                for row in list(box.get_children()):
                    box.remove(row)

        def on_reload(self, *_args):
            path = saved_file()
            self.clear_rows()
            self.default_combo.set_active_id("")
            self.phone_check.set_active(False)
            self.update_metric_preview()
            if not os.path.isfile(path):
                self.note.set_text("还没有配置文件。")
                return
            try:
                self.load_saved()
            except PlanError as exc:
                self.note.set_text(str(exc))
                return
            self.note.set_text("已按文件重新读取：" + path)

        def remember_opener(self, command, always):
            path = editor_file()
            os.makedirs(os.path.dirname(path), exist_ok=True)
            text = command + "\n" + ("always\n" if always else "ask\n")
            with open(path, "w", encoding="utf-8") as handle:
                handle.write(text)
            self.sync_always_check()

        def saved_opener(self):
            path = editor_file()
            if not os.path.isfile(path):
                return "", False
            lines = []
            with open(path, encoding="utf-8") as handle:
                lines = [line.strip() for line in handle.readlines()]
            command = lines[0] if lines else ""
            always = len(lines) > 1 and lines[1] == "always"
            return command, always

        def sync_always_check(self):
            command, always = self.saved_opener()
            program = shlex.split(command)[0] if command else ""
            if always and program:
                self.always_check.set_label("以后用 " + program + " 打开配置文件")
            else:
                self.always_check.set_label("以后用这个打开配置文件")
            self._syncing_always = True
            self.always_check.set_active(bool(always and command))
            self._syncing_always = False

        def on_always_toggled(self, button):
            if self._syncing_always:
                return
            command, _always = self.saved_opener()
            if not button.get_active():
                if command:
                    self.remember_opener(command, False)
                return
            if not command:
                self._syncing_always = True
                button.set_active(False)
                self._syncing_always = False
                self.choose_opener(force_always=True)
                return
            self.remember_opener(command, True)

        def _choose_opener_dialog(self):
            dialog = Gtk.Dialog(title="用什么打开", transient_for=self, flags=Gtk.DialogFlags.MODAL)
            dialog.add_button("取消", Gtk.ResponseType.CANCEL)
            dialog.add_button("打开", Gtk.ResponseType.OK)
            dialog.set_default_size(420, 220)
            box = dialog.get_content_area()
            box.set_spacing(8)
            box.set_margin_top(8)
            box.set_margin_bottom(8)
            box.set_margin_start(8)
            box.set_margin_end(8)
            combo = Gtk.ComboBoxText()
            available = []
            for command, label in OPENERS:
                if shutil.which(shlex.split(command)[0]):
                    combo.append(command, label)
                    available.append(command)
            combo.append("__custom__", "自己填命令")
            remembered, remembered_always = self.saved_opener()
            if remembered in available:
                combo.set_active_id(remembered)
            elif remembered:
                combo.set_active_id("__custom__")
            elif available:
                combo.set_active(0)
            else:
                combo.set_active_id("__custom__")
            entry = Gtk.Entry()
            entry.set_placeholder_text("命令，例如 gedit")
            if remembered and remembered not in available:
                entry.set_text(remembered)

            def toggle_entry(*_args):
                entry.set_sensitive(combo.get_active_id() == "__custom__")

            combo.connect("changed", toggle_entry)
            toggle_entry()
            always_box = Gtk.CheckButton(label="以后用这个打开配置文件")
            always_box.set_active(remembered_always or getattr(self, "_force_always", False))
            box.pack_start(combo, False, False, 0)
            box.pack_start(entry, False, False, 0)
            box.pack_start(always_box, False, False, 0)
            dialog.show_all()
            response = dialog.run()
            chosen = combo.get_active_id() or ""
            custom = entry.get_text().strip()
            keep = always_box.get_active()
            dialog.destroy()
            if response != Gtk.ResponseType.OK:
                return ""
            command = custom if chosen == "__custom__" else chosen
            if not command:
                self.note.set_text("没有填写用什么打开。")
                return ""
            program = shlex.split(command)[0]
            if program != "xdg-open" and shutil.which(program) is None:
                self.note.set_text("找不到程序：" + program)
                return ""
            self.remember_opener(command, keep)
            return command

        def choose_opener(self, force_always=False):
            self._force_always = force_always
            try:
                return self._choose_opener_dialog()
            finally:
                self._force_always = False

        def on_open_file(self, *_args):
            path = saved_file()
            if not os.path.isfile(path):
                write_config(path, "", [], [])
            command, always = self.saved_opener()
            program = shlex.split(command)[0] if command else ""
            usable = bool(program) and (program == "xdg-open" or shutil.which(program) is not None)
            if not (always and usable):
                command = self.choose_opener()
            if not command:
                return
            try:
                subprocess.Popen(shlex.split(command) + [path], start_new_session=True)
            except OSError as exc:
                self.note.set_text("没能打开文件。路径是 " + path + "\n" + str(exc))
                return
            self.note.set_text("已用 " + command + " 打开 " + path + "。改完后点重新读取。")

        def apply_form(self, save, persist=False):
            import threading
            try:
                self.devices = dump_live()
                default, nets, pins, prefer_phone = self.form()
                previous = os.environ.get("ROUTEEDIT_HOTPLUG")
                if persist:
                    os.environ["ROUTEEDIT_HOTPLUG"] = "1"
                try:
                    _comments, actions = build(
                        self.devices, default, nets, pins, prefer_phone
                    )
                finally:
                    if persist:
                        if previous is None:
                            os.environ.pop("ROUTEEDIT_HOTPLUG", None)
                        else:
                            os.environ["ROUTEEDIT_HOTPLUG"] = previous
            except PlanError as exc:
                self.note.set_text(str(exc))
                self.banner(str(exc), ok=False)
                return
            meaningful = [a for a in actions if a != "clear-rules"]
            if not meaningful:
                msg = (
                    "请先在「默认上网」里选一块网卡（才会自动抢第一），"
                    "或添加网段/单个 IP。默认仍是「不修改」且已是最优先时，ip route 可能不变。"
                )
                self.note.set_text(msg)
                self.banner(msg, ok=False)
                return
            path = saved_file() if save else tempfile.mkstemp(prefix="routeedit-", suffix=".tsv")[1]
            write_config(path, default, nets, pins, prefer_phone)
            self.set_sensitive(False)
            self.note.set_text("正在设置路由…")

            def work():
                err = None
                note = ""
                try:
                    if persist:
                        note = run_root("--persist", path)
                    else:
                        note = run_apply(path)
                except PlanError as exc:
                    err = str(exc)
                if not save:
                    try:
                        os.unlink(path)
                    except OSError:
                        pass

                def done():
                    self.set_sensitive(True)
                    if err:
                        self.banner(err, ok=False)
                    else:
                        msg = note or "已改好。"
                        self.banner(msg, ok=True)
                        self.devices = dump_live()
                        self.refresh_current()
                        self.update_metric_preview()
                    return False

                GLib.idle_add(done)

            threading.Thread(target=work, daemon=True).start()

        def on_reset(self, *_args):
            import threading
            if not self.confirm(
                "去掉这个工具加的策略路由，恢复改过的优先级，并停止开机和热插拔时再套用。"
                "配置文件会清空默认网卡与规则。"
            ):
                return
            if os.environ.get("ROUTEEDIT_FACTS"):
                self.banner("测试模式不能改路由。", ok=False)
                return
            self.set_sensitive(False)
            self.note.set_use_markup(False)
            self.note.set_text("正在恢复…")

            def work():
                err = None
                note = ""
                try:
                    note = run_root("--reset")
                except PlanError as exc:
                    err = str(exc)

                def done():
                    self.set_sensitive(True)
                    if err:
                        self.banner(err, ok=False)
                        return False
                    write_config(saved_file(), "", [], [], False)
                    self.clear_rows()
                    self.default_combo.set_active_id("")
                    self.phone_check.set_active(False)
                    self.devices = dump_live()
                    self.refresh_current()
                    self.update_metric_preview()
                    self.banner(note or "已恢复。", ok=True)
                    return False

                GLib.idle_add(done)

            threading.Thread(target=work, daemon=True).start()

        def show_text(self, title, text):
            dialog = Gtk.Dialog(title=title, parent=self, flags=Gtk.DialogFlags.MODAL)
            dialog.add_button("关闭", Gtk.ResponseType.CLOSE)
            dialog.set_default_size(620, 420)
            buf = Gtk.TextBuffer()
            buf.set_text(text)
            view = Gtk.TextView.new_with_buffer(buf)
            view.set_editable(False)
            view.set_monospace(True)
            scroll = Gtk.ScrolledWindow()
            scroll.add(view)
            dialog.get_content_area().pack_start(scroll, True, True, 0)
            dialog.show_all()
            dialog.run()
            dialog.destroy()

    win = Editor()
    win.show_all()
    Gtk.main()


def main():
    if not ARGS or ARGS[0] in ("-h", "--help"):
        print("用法：sudo routeedit              打开窗口（要管理员）")
        print("      routeedit --plan 文件       只预览")
        print("      sudo routeedit --apply 文件     临时")
        print("      sudo routeedit --persist 文件   持久")
        print("      sudo routeedit --undo")
        print("请用：sudo routeedit")
        print("窗口大小记在 ~/.config/systweak/routeedit.geom ，删掉这个文件就恢复默认大小。")
        return
    cmd = ARGS[0]
    if cmd == "--dump":
        cmd_dump()
    elif cmd == "--plan" and len(ARGS) == 2:
        cmd_plan(ARGS[1], False)
    elif cmd == "--actions" and len(ARGS) == 2:
        cmd_plan(ARGS[1], True)
    elif cmd == "--gui":
        gui()
    else:
        die("用法：routeedit [--plan 文件 | --dump]")


if __name__ == "__main__":
    try:
        main()
    except PlanError:
        raise SystemExit(1)
    except BrokenPipeError:
        raise SystemExit(0)
PY
}

choose_tui() {
	local choice file conf text
	conf="$(saved_path)"
	while true; do
		if command -v whiptail >/dev/null 2>&1; then
			choice=$(whiptail --title "routeedit" --menu "配置：$conf
方向键选择，回车确认。" 18 72 8 \
				dump "看当前计划" \
				plan "预览配置文件" \
				apply "临时套用" \
				persist "持久套用" \
				undo "撤销本工具改过的路由" \
				quit "退出" 3>&1 1>&2 2>&3 </dev/tty) || return 0
		else
			printf '\n======== routeedit ========\n'
			printf '配置：%s\n' "$conf"
			printf '  1) 看当前计划\n'
			printf '  2) 预览配置文件\n'
			printf '  3) 临时套用\n'
			printf '  4) 持久套用\n'
			printf '  5) 撤销本工具改过的路由\n'
			printf '  q) 退出\n'
			printf '请选择: '
			read -r choice </dev/tty || true
			case "$choice" in
			1) choice=dump ;;
			2) choice=plan ;;
			3) choice=apply ;;
			4) choice=persist ;;
			5) choice=undo ;;
			''|q|Q) choice=quit ;;
			*) echo "无效选择" >&2; continue ;;
			esac
		fi
		case "$choice" in
		dump)
			text="$(py --dump 2>&1)"
			if command -v whiptail >/dev/null 2>&1; then
				whiptail --title "routeedit" --msgbox "$text" 20 72 </dev/tty
			else
				printf '%s\n\n回车继续… ' "$text"
				read -r _ </dev/tty || true
			fi
			;;
		plan)
			if command -v whiptail >/dev/null 2>&1; then
				file=$(whiptail --title "routeedit" --inputbox "配置文件" 10 60 "$conf" 3>&1 1>&2 2>&3 </dev/tty) || continue
			else
				printf '配置文件 [%s]: ' "$conf"
				read -r file </dev/tty || true
				file="${file:-$conf}"
			fi
			text="$(py --plan "$file" 2>&1)" || true
			if command -v whiptail >/dev/null 2>&1; then
				whiptail --title "routeedit" --msgbox "$text" 20 72 </dev/tty
			else
				printf '%s\n\n回车继续… ' "$text"
				read -r _ </dev/tty || true
			fi
			;;
		apply)
			if command -v whiptail >/dev/null 2>&1; then
				file=$(whiptail --title "routeedit" --inputbox "配置文件" 10 60 "$conf" 3>&1 1>&2 2>&3 </dev/tty) || continue
			else
				printf '配置文件 [%s]: ' "$conf"
				read -r file </dev/tty || true
				file="${file:-$conf}"
			fi
			sudo "$SELF" --apply "$file" || true
			;;
		persist)
			if command -v whiptail >/dev/null 2>&1; then
				file=$(whiptail --title "routeedit" --inputbox "配置文件" 10 60 "$conf" 3>&1 1>&2 2>&3 </dev/tty) || continue
			else
				printf '配置文件 [%s]: ' "$conf"
				read -r file </dev/tty || true
				file="${file:-$conf}"
			fi
			sudo "$SELF" --persist "$file" || true
			;;
		undo)
			sudo "$SELF" --undo || true
			;;
		quit|"") return 0 ;;
		esac
	done
}

case "${1:-}" in
	--apply)
		ensure_root "$@"
		cmd_apply "${2:-}"
		;;
	--persist)
		ensure_root "$@"
		cmd_persist "${2:-}"
		;;
	--undo)
		ensure_root "$@"
		cmd_undo
		;;
	--reset)
		ensure_root "$@"
		cmd_reset
		;;
	--install)
		cmd_install
		;;
	--uninstall)
		cmd_uninstall
		;;
	--install-hook)
		ensure_root "$@"
		cmd_install_hook
		;;
	--remove-hook)
		ensure_root "$@"
		cmd_remove_hook
		;;
	--tui|tui)
		ensure_root "$@"
		choose_tui
		;;
	-h|--help|help)
		py --help
		;;
	--plan|--dump|--actions)
		py "$@"
		;;
	"")
		ensure_root
		if [[ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]]; then
			py --gui
		else
			choose_tui
		fi
		;;
	*)
		ensure_root "$@"
		py "$@"
		;;
esac
