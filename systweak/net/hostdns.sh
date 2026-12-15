#!/usr/bin/env bash
# hostdns —— 改主机名和 DNS，并马上生效。
#
# 不改 IP，不改路由，不断开网卡。
# 主机名：hostnamectl 同时改静态名、当前名和漂亮名，改 /etc/hosts 里的 127.0.1.1，再告诉 NetworkManager。
# DNS：只改这块网卡正在用的连接，然后 nmcli device reapply。reapply 失败就停，不重新连接。
# /etc/hosts：改完域名后写入文件，并清掉本机解析缓存，让新的名字马上按文件来。
#
# 用法：
#   hostdns                              打开窗口
#   hostdns --status
#   sudo hostdns --hostname 新名字
#   sudo hostdns --apply 新名字          和上一行一样
#   sudo hostdns 新名字
#   sudo hostdns --undo                  还原本工具备份过的主机名
#   sudo hostdns --dns 网卡 1.1.1.1,8.8.8.8
#   sudo hostdns --dns 网卡 1.1.1.1 --keep-auto
#   sudo hostdns --dns 网卡 --auto       清掉手动 DNS，改回自动下发
#   sudo hostdns --hosts-set 域名 IP     改一条本机解析并马上生效
#   sudo hostdns --hosts-del 域名
#   sudo hostdns --hosts-apply           从标准输入读完整 hosts，写入并生效
#   sudo hostdns --hosts-undo            还原上一份 hosts
#
# 没有图形界面时进终端菜单。也可以 hostdns --tui。
# 窗口大小记在 ~/.config/systweak/hostdns.geom
set -euo pipefail

SELF=$(readlink -f "$0")
NAME="set-hostname"
BACKUP_DIR=""
KEEP_AUTO=0

log() { echo "[+] $*"; }
warn() { echo "[!] $*" >&2; }
die() { echo "[x] $*" >&2; exit 1; }

backup_home() {
	local home=""
	if [[ -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]]; then
		home="$(getent passwd "$SUDO_USER" | cut -d: -f6)"
	elif [[ -n "${PKEXEC_UID:-}" ]]; then
		home="$(getent passwd "$PKEXEC_UID" | cut -d: -f6)"
	fi
	if [[ -n "$home" ]]; then
		printf '%s' "$home"
	else
		printf '%s' "$HOME"
	fi
}

require_root() {
	[[ "${EUID:-$(id -u)}" -eq 0 ]] || die "请用 sudo 运行"
}

valid_hostname() {
	local h="$1"
	[[ "$h" =~ ^[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?$ ]]
}

valid_dns_list() {
	local raw="${1//，/,}" item o
	raw="${raw// /,}"
	raw="$(printf '%s' "$raw" | sed 's/,\+/,/g; s/^,//; s/,$//')"
	[[ -n "$raw" ]] || return 1
	IFS=',' read -ra item <<<"$raw"
	[[ ${#item[@]} -gt 0 ]] || return 1
	for item in "${item[@]}"; do
		[[ "$item" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || return 1
		IFS='.' read -ra o <<<"$item"
		for o in "${o[@]}"; do
			[[ "$((10#$o))" -le 255 ]] || return 1
		done
	done
	printf '%s' "$raw"
}

current_hostname() {
	if command -v hostnamectl >/dev/null 2>&1; then
		hostnamectl --static 2>/dev/null || hostname -s 2>/dev/null || cat /etc/hostname 2>/dev/null
	else
		cat /etc/hostname 2>/dev/null || hostname -s
	fi
}

backup_once() {
	mkdir -p "$BACKUP_DIR"
	if [[ ! -f "$BACKUP_DIR/hostname.prev" ]]; then
		current_hostname | tr -d '\r\n' >"$BACKUP_DIR/hostname.prev"
		log "已记录原主机名: $(cat "$BACKUP_DIR/hostname.prev")"
	fi
	if [[ -f /etc/hostname && ! -f "$BACKUP_DIR/etc-hostname.bak" ]]; then
		cp -a /etc/hostname "$BACKUP_DIR/etc-hostname.bak"
	fi
	if [[ -f /etc/hosts && ! -f "$BACKUP_DIR/etc-hosts.bak" ]]; then
		cp -a /etc/hosts "$BACKUP_DIR/etc-hosts.bak"
	fi
}

update_hosts() {
	local new="$1" old="$2"
	[[ -f /etc/hosts ]] || return 0
	if grep -qE '^[[:space:]]*127\.0\.1\.1[[:space:]]' /etc/hosts; then
		sed -i -E "s|^([[:space:]]*127\.0\.1\.1[[:space:]]+).*|\1${new}|" /etc/hosts
	else
		printf '127.0.1.1\t%s\n' "$new" >>/etc/hosts
	fi
	if [[ -n "$old" && "$old" != "$new" ]]; then
		sed -i -E "s/([[:space:]])${old}([[:space:]]|$)/\1${new}\2/g" /etc/hosts || true
	fi
	reload_hosts
}

reload_hosts() {
	local flushed=0
	if command -v resolvectl >/dev/null 2>&1 && systemctl is-active systemd-resolved >/dev/null 2>&1; then
		resolvectl flush-caches >/dev/null 2>&1 || true
		flushed=1
	fi
	if systemctl is-active nscd >/dev/null 2>&1 && command -v nscd >/dev/null 2>&1; then
		nscd -i hosts >/dev/null 2>&1 || true
		flushed=1
	fi
	if [[ "$flushed" -eq 1 ]]; then
		log "已清掉本机名字缓存。新的查询按 /etc/hosts 来。"
	else
		log "本机名字解析直接读 /etc/hosts，新的查询马上按文件来。"
	fi
	log "已经记住旧地址的程序要重新查询，浏览器通常要重开那个页面。"
}

validate_hosts_text() {
	# 正文从标准输入来。不要用 <<heredoc，会把管道内容吃掉。
	python3 -c '
import ipaddress, re, sys
text = sys.stdin.read()
if not text.strip():
    print("hosts 不能是空的。", file=sys.stderr)
    raise SystemExit(1)
name_re = re.compile(r"^[A-Za-z0-9]([A-Za-z0-9._-]{0,251}[A-Za-z0-9])?$")
saw_localhost = False
out = []
for n, line in enumerate(text.splitlines(), 1):
    raw = line.split("#", 1)[0].strip()
    if not raw:
        out.append(line.rstrip())
        continue
    parts = raw.split()
    if len(parts) < 2:
        print("第 %d 行要有地址和至少一个名字。" % n, file=sys.stderr)
        raise SystemExit(1)
    try:
        ipaddress.ip_address(parts[0])
    except ValueError:
        print("第 %d 行不是 IP 地址。" % n, file=sys.stderr)
        raise SystemExit(1)
    for name in parts[1:]:
        if not name_re.match(name) or ".." in name:
            print("第 %d 行的名字不合法。" % n, file=sys.stderr)
            raise SystemExit(1)
        if parts[0] == "127.0.0.1" and name == "localhost":
            saw_localhost = True
    out.append(line.rstrip())
if not saw_localhost:
    print("要保留一行 127.0.0.1 localhost。", file=sys.stderr)
    raise SystemExit(1)
sys.stdout.write("\n".join(out) + "\n")
'
}

apply_hosts_text() {
	local text="$1" err normalized tmp msg
	require_root
	[[ -f /etc/hosts ]] || die "没有 /etc/hosts"
	err="$(mktemp)"
	if ! normalized="$(printf '%s' "$text" | validate_hosts_text 2>"$err")"; then
		msg="$(cat "$err" 2>/dev/null || true)"
		rm -f -- "$err"
		die "${msg:-hosts 内容不合法}"
	fi
	rm -f -- "$err"
	mkdir -p "$BACKUP_DIR"
	cp -a /etc/hosts "$BACKUP_DIR/hosts-edit.bak"
	tmp="$(mktemp /etc/hosts.XXXXXX)"
	printf '%s' "$normalized" >"$tmp"
	chmod 644 "$tmp"
	mv -f "$tmp" /etc/hosts
	log "已写入 /etc/hosts"
	reload_hosts
}

hosts_set_name() {
	local name="$1" ip="$2" current="" line="" found=0
	require_root
	[[ "$name" =~ ^[A-Za-z0-9]([A-Za-z0-9._-]{0,251}[A-Za-z0-9])?$ ]] || die "名字不合法：$name"
	python3 -c 'import ipaddress,sys; ipaddress.ip_address(sys.argv[1])' "$ip" || die "不是 IP 地址：$ip"
	[[ -f /etc/hosts ]] || die "没有 /etc/hosts"
	current="$(cat /etc/hosts)"
	local out="" rest name_token
	while IFS= read -r line || [[ -n "$line" ]]; do
		local raw="${line%%#*}"
		raw="${raw#"${raw%%[![:space:]]*}"}"
		if [[ -z "${raw//[[:space:]]/}" ]]; then
			out+="$line"$'\n'
			continue
		fi
		local -a parts=()
		read -ra parts <<<"$raw"
		local kept=("${parts[0]}")
		local drop=0
		for name_token in "${parts[@]:1}"; do
			if [[ "$name_token" == "$name" ]]; then
				drop=1
				found=1
			else
				kept+=("$name_token")
			fi
		done
		if [[ "$drop" -eq 1 && ${#kept[@]} -eq 1 ]]; then
			continue
		fi
		if [[ "$drop" -eq 1 ]]; then
			out+="${kept[*]}"$'\n'
		else
			out+="$line"$'\n'
		fi
	done <<<"$current"
	out+="$ip"$'\t'"$name"$'\n'
	apply_hosts_text "$out"
	if [[ "$found" -eq 1 ]]; then
		log "已把 $name 改成 $ip"
	else
		log "已加上 $name -> $ip"
	fi
}

hosts_del_name() {
	local name="$1" current line found=0
	require_root
	[[ -f /etc/hosts ]] || die "没有 /etc/hosts"
	current="$(cat /etc/hosts)"
	local out="" name_token
	while IFS= read -r line || [[ -n "$line" ]]; do
		local raw="${line%%#*}"
		if [[ -z "${raw//[[:space:]]/}" ]]; then
			out+="$line"$'\n'
			continue
		fi
		local -a parts=()
		read -ra parts <<<"$raw"
		[[ ${#parts[@]} -gt 0 ]] || { out+="$line"$'\n'; continue; }
		local kept=("${parts[0]}")
		local drop=0
		for name_token in "${parts[@]:1}"; do
			if [[ "$name_token" == "$name" ]]; then
				drop=1
				found=1
			else
				kept+=("$name_token")
			fi
		done
		if [[ "$drop" -eq 0 ]]; then
			out+="$line"$'\n'
		elif [[ ${#kept[@]} -gt 1 ]]; then
			out+="${kept[*]}"$'\n'
		fi
	done <<<"$current"
	[[ "$found" -eq 1 ]] || die "hosts 里没有 $name"
	apply_hosts_text "$out"
	log "已去掉 $name"
}

cmd_hosts_undo() {
	require_root
	[[ -f "$BACKUP_DIR/hosts-edit.bak" ]] || die "没有上一份 hosts，不能还原"
	cp -a "$BACKUP_DIR/hosts-edit.bak" /etc/hosts
	log "已还原上一份 /etc/hosts"
	reload_hosts
}

apply_hostname() {
	local new="$1" old
	require_root
	valid_hostname "$new" || die "非法主机名: $new（只许字母、数字和连字符，不能以连字符开头或结尾）"
	backup_once
	old="$(current_hostname | tr -d '\r\n')"
	if [[ "$old" == "$new" ]]; then
		log "主机名已是 $new"
		cmd_status
		return 0
	fi
	if command -v hostnamectl >/dev/null 2>&1; then
		hostnamectl set-hostname "$new"
	else
		printf '%s\n' "$new" >/etc/hostname
		hostname "$new"
	fi
	update_hosts "$new" "$old"
	if command -v nmcli >/dev/null 2>&1; then
		nmcli general hostname "$new" >/dev/null || warn "系统主机名已经改了，NetworkManager 没有接上。"
	fi
	log "主机名已换成 $new。现在的 hostname 就是新名字。已经开着的终端提示符要新开一个窗口才变。"
	cmd_status
}

cmd_undo() {
	require_root
	[[ -f "$BACKUP_DIR/hostname.prev" ]] || die "没有备份主机名，不能还原"
	local old
	old="$(tr -d '\r\n' <"$BACKUP_DIR/hostname.prev")"
	[[ -n "$old" ]] || die "备份是空的"
	if [[ -f "$BACKUP_DIR/etc-hostname.bak" ]]; then
		cp -a "$BACKUP_DIR/etc-hostname.bak" /etc/hostname
	else
		printf '%s\n' "$old" >/etc/hostname
	fi
	if [[ -f "$BACKUP_DIR/etc-hosts.bak" ]]; then
		cp -a "$BACKUP_DIR/etc-hosts.bak" /etc/hosts
	fi
	if command -v hostnamectl >/dev/null 2>&1; then
		hostnamectl set-hostname "$old"
	else
		hostname "$old"
	fi
	if command -v nmcli >/dev/null 2>&1; then
		nmcli general hostname "$old" >/dev/null || true
	fi
	reload_hosts
	log "主机名已还原为 $old"
	cmd_status
}

active_uuid() {
	local dev="$1" uuid
	uuid="$(nmcli -g GENERAL.CON-UUID dev show "$dev" 2>/dev/null || true)"
	uuid="${uuid//$'\n'/}"
	case "$uuid" in
	""|"--"|"/") return 1 ;;
	esac
	printf '%s' "$uuid"
}

apply_dns() {
	local dev="$1" mode="$2" dns="${3:-}" uuid ignore="yes"
	require_root
	command -v nmcli >/dev/null 2>&1 || die "没有 nmcli"
	uuid="$(active_uuid "$dev")" || die "网卡 $dev 没有正在使用的连接，改了也不会马上生效"
	if [[ "$mode" == "auto" ]]; then
		nmcli connection modify "$uuid" ipv4.dns "" ipv4.ignore-auto-dns no
		log "已清掉 $dev 的手动 DNS，改回自动下发"
	else
		dns="$(valid_dns_list "$dns")" || die "DNS 要写成 IPv4，多个用逗号隔开"
		[[ "$KEEP_AUTO" -eq 1 ]] && ignore="no"
		nmcli connection modify "$uuid" ipv4.dns "$dns" ipv4.ignore-auto-dns "$ignore"
		log "已把 $dev 的 DNS 写成 $dns"
	fi
	if nmcli -w 12 device reapply "$dev"; then
		log "DNS 已在 $dev 上生效，没有断开网卡"
		return 0
	fi
	warn "DNS 已经写入连接，但没有马上套用。网卡没有断开。"
	return 1
}

cmd_status() {
	echo "主机名: $(current_hostname | tr -d '\r\n')"
	if command -v hostname >/dev/null 2>&1; then
		echo "当前进程看到的: $(hostname)"
	fi
	[[ -f /etc/hostname ]] && echo "/etc/hostname: $(tr -d '\r\n' </etc/hostname)"
	if [[ -f "$BACKUP_DIR/hostname.prev" ]]; then
		echo "备份中的原名: $(tr -d '\r\n' <"$BACKUP_DIR/hostname.prev")"
	fi
	grep -E '^[[:space:]]*127\.0\.1\.1[[:space:]]' /etc/hosts 2>/dev/null || true
	command -v nmcli >/dev/null 2>&1 || return 0
	echo
	echo "正在使用的连接的 DNS"
	local line dev kind state uuid dns
	while IFS=: read -r dev kind state; do
		[[ "$kind" == "ethernet" || "$kind" == "wifi" ]] || continue
		target="$(readlink -f "/sys/class/net/$dev" 2>/dev/null || true)"
		[[ "$target" != *"/devices/virtual/net/"* ]] || continue
		uuid="$(active_uuid "$dev" 2>/dev/null || true)"
		[[ -n "$uuid" ]] || continue
		dns="$(nmcli -g IP4.DNS dev show "$dev" 2>/dev/null | paste -sd' ' -)"
		printf '%s  %s  %s  DNS: %s\n' "$dev" "$kind" "$state" "${dns:-（没有）}"
	done < <(nmcli -t -f DEVICE,TYPE,STATE device 2>/dev/null || true)
}

usage() {
	cat <<EOF
用法: $(basename "$0")                         有图形就开窗口，没有就进终端菜单
      $(basename "$0") --tui                   强制终端菜单
      $(basename "$0") --status
      sudo $(basename "$0") --hostname <新主机名>
      sudo $(basename "$0") --undo
      sudo $(basename "$0") --dns <网卡> <DNS列表>
      sudo $(basename "$0") --dns <网卡> --auto
      sudo $(basename "$0") --hosts-set <域名> <IP>
      sudo $(basename "$0") --hosts-del <域名>
      sudo $(basename "$0") --hosts-apply       从标准输入读完整 hosts 并生效
      sudo $(basename "$0") --hosts-undo

DNS 多个地址用逗号隔开。默认不再用路由器下发的 DNS。
加上 --keep-auto 则两套一起用。
改 /etc/hosts 里的域名后会马上按新的解析。不改 IP，不改路由，不断开网卡。
EOF
}

ask_line() {
	local prompt="$1" ans=""
	printf '%s' "$prompt" >&2
	read -r ans </dev/tty || true
	printf '%s' "$ans"
}

tui_menu() {
	local title=$1 text=$2
	shift 2
	[[ $# -ge 2 ]] || return 1
	if command -v whiptail >/dev/null 2>&1; then
		whiptail --title "$title" --menu "$text" 22 76 12 "$@" 3>&1 1>&2 2>&3 </dev/tty
		return $?
	fi
	local -a tags=() labels=()
	local i pick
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
	if command -v whiptail >/dev/null 2>&1; then
		whiptail --title "hostdns" --msgbox "$text" 16 72 </dev/tty
	else
		printf '%s\n' "$text" >&2
		ask_line "回车继续…" >/dev/null
	fi
}

tui_input() {
	local text=$1 def=${2:-} out
	if command -v whiptail >/dev/null 2>&1; then
		out=$(whiptail --title "hostdns" --inputbox "$text" 10 60 "$def" 3>&1 1>&2 2>&3 </dev/tty) || return 1
		printf '%s' "$out"
		return 0
	fi
	out="$(ask_line "$text${def:+ [$def]}: ")"
	printf '%s' "${out:-$def}"
}

tui_yesno() {
	local text=$1 ans
	if command -v whiptail >/dev/null 2>&1; then
		whiptail --title "hostdns" --yesno "$text" 10 60 </dev/tty
		return $?
	fi
	ans="$(ask_line "$text [y/N]: ")"
	case "$ans" in y|Y|yes|YES) return 0 ;; *) return 1 ;; esac
}

pick_active_dev() {
	local -a items=()
	local line dev kind state uuid dns label
	while IFS=: read -r dev kind state; do
		[[ "$kind" == "ethernet" || "$kind" == "wifi" ]] || continue
		target="$(readlink -f "/sys/class/net/$dev" 2>/dev/null || true)"
		[[ "$target" != *"/devices/virtual/net/"* ]] || continue
		uuid="$(active_uuid "$dev" 2>/dev/null || true)"
		[[ -n "$uuid" ]] || continue
		dns="$(nmcli -g IP4.DNS dev show "$dev" 2>/dev/null | paste -sd' ' -)"
		if [[ "$kind" == ethernet ]]; then label="有线  $state"; else label="无线  $state"; fi
		label+="  DNS ${dns:-（没有）}"
		items+=("$dev" "$label")
	done < <(nmcli -t -f DEVICE,TYPE,STATE device 2>/dev/null || true)
	if [[ ${#items[@]} -eq 0 ]]; then
		tui_msg "没有正在使用的有线或无线连接。"
		return 1
	fi
	tui_menu "选网卡" "方向键选择，回车确认。" "${items[@]}"
}

choose_tui() {
	local choice name ip dns keep dev
	while true; do
		choice=$(tui_menu "hostdns" "$(cmd_status 2>/dev/null | head -n 14)
方向键选择，回车确认。" \
			hostname "改主机名" \
			undo "还原主机名" \
			dns "改某块网卡的 DNS" \
			dnsauto "恢复自动 DNS" \
			hostsset "加或改一条 hosts" \
			hostsdel "删一条 hosts" \
			hostsedit "用编辑器改完整 hosts" \
			hostsundo "还原上一份 hosts" \
			quit "退出") || return 0
		case "$choice" in
		hostname)
			name=$(tui_input "主机名（可直接改）" "$(current_hostname | tr -d '\r\n')") || continue
			[[ -n "$name" ]] || continue
			sudo "$SELF" --hostname "$name" || true
			;;
		undo)
			sudo "$SELF" --undo || true
			;;
		dns)
			dev=$(pick_active_dev) || continue
			dns=$(tui_input "DNS（逗号分隔）" "") || continue
			[[ -n "$dns" ]] || continue
			keep=()
			if tui_yesno "还用路由器下发的 DNS 吗？"; then
				keep=(--keep-auto)
			fi
			if tui_yesno "其它已连接网卡也用这个 DNS？"; then
				while IFS=: read -r d k _s; do
					[[ "$k" == ethernet || "$k" == wifi ]] || continue
					active_uuid "$d" >/dev/null 2>&1 || continue
					sudo "$SELF" --dns "$d" "$dns" "${keep[@]}" || true
				done < <(nmcli -t -f DEVICE,TYPE,STATE device 2>/dev/null)
			else
				sudo "$SELF" --dns "$dev" "$dns" "${keep[@]}" || true
			fi
			;;
		dnsauto)
			dev=$(pick_active_dev) || continue
			if tui_yesno "其它已连接网卡也恢复自动 DNS？"; then
				while IFS=: read -r d k _s; do
					[[ "$k" == ethernet || "$k" == wifi ]] || continue
					active_uuid "$d" >/dev/null 2>&1 || continue
					sudo "$SELF" --dns "$d" --auto || true
				done < <(nmcli -t -f DEVICE,TYPE,STATE device 2>/dev/null)
			else
				sudo "$SELF" --dns "$dev" --auto || true
			fi
			;;
		hostsset)
			name=$(tui_input "域名" "") || continue
			ip=$(tui_input "IP" "") || continue
			[[ -n "$name" && -n "$ip" ]] || continue
			sudo "$SELF" --hosts-set "$name" "$ip" || true
			;;
		hostsdel)
			name=$(tui_input "要删的域名" "") || continue
			[[ -n "$name" ]] || continue
			sudo "$SELF" --hosts-del "$name" || true
			;;
		hostsedit)
			tui_edit_hosts || true
			;;
		hostsundo)
			sudo "$SELF" --hosts-undo || true
			;;
		quit|"")
			return 0
			;;
		esac
	done
}

tui_edit_hosts() {
	local tmp edited
	tmp="$(mktemp)"
	cat /etc/hosts >"$tmp"
	if [[ -n "${EDITOR:-}" ]]; then
		${EDITOR} "$tmp" </dev/tty >/dev/tty 2>/dev/tty || {
			rm -f -- "$tmp"
			return 1
		}
	elif command -v nano >/dev/null 2>&1; then
		nano "$tmp" </dev/tty >/dev/tty 2>/dev/tty || {
			rm -f -- "$tmp"
			return 1
		}
	elif command -v vi >/dev/null 2>&1; then
		vi "$tmp" </dev/tty >/dev/tty 2>/dev/tty || {
			rm -f -- "$tmp"
			return 1
		}
	else
		rm -f -- "$tmp"
		die "没有可用编辑器。设置 EDITOR，或用 --hosts-set。"
	fi
	edited="$(cat "$tmp")"
	rm -f -- "$tmp"
	printf '%s' "$edited" | sudo "$SELF" --hosts-apply
}

choose_gui() {
	local bin
	if [[ -x /usr/bin/python3 ]]; then
		bin=/usr/bin/python3
	else
		bin="$(command -v python3 || true)"
	fi
	[[ -n "$bin" ]] || die "没有 python3"
	"$bin" - "$SELF" <<'PY'
import os, shutil, subprocess, sys
SELF = sys.argv[1]
GEOM = os.path.join(os.path.expanduser("~"), ".config", "systweak", "hostdns.geom")

def run(args, timeout=8):
    try:
        proc = subprocess.run(args, text=True, capture_output=True, timeout=timeout, check=False)
        return proc.returncode, proc.stdout or "", proc.stderr or ""
    except (OSError, subprocess.TimeoutExpired) as exc:
        return 1, "", str(exc)

def load_size():
    try:
        width, height = [int(x) for x in open(GEOM, encoding="utf-8").read().split()[:2]]
    except (OSError, ValueError, IndexError):
        return 720, 560
    if width < 520 or height < 400:
        return 720, 560
    return width, height

def save_size(width, height):
    if width < 520 or height < 400:
        return
    os.makedirs(os.path.dirname(GEOM), exist_ok=True)
    tmp = GEOM + ".tmp"
    with open(tmp, "w", encoding="utf-8") as handle:
        handle.write("%d %d\n" % (width, height))
    os.replace(tmp, GEOM)

def hostname_now():
    code, out, _err = run(["hostnamectl", "--static"])
    if code == 0 and out.strip():
        return out.strip().splitlines()[0]
    code, out, _err = run(["hostname"])
    return out.strip() or "（读不到）"

def devices():
    code, out, _err = run(["nmcli", "-t", "-f", "DEVICE,TYPE,STATE", "device"])
    rows = []
    if code != 0:
        return rows
    for line in out.splitlines():
        parts = line.split(":")
        if len(parts) < 3:
            continue
        dev, kind, state = parts[0], parts[1], parts[2]
        if kind not in ("ethernet", "wifi") or not dev or dev == "lo":
            continue
        try:
            target = os.path.realpath(os.path.join("/sys/class/net", dev))
        except OSError:
            continue
        if "/devices/virtual/net/" in target:
            continue
        _c, uuid, _e = run(["nmcli", "-g", "GENERAL.CON-UUID", "dev", "show", dev])
        uuid = uuid.strip()
        if uuid in ("", "--", "/"):
            continue
        _c, dns, _e = run(["nmcli", "-g", "IP4.DNS", "dev", "show", dev])
        servers = []
        for token in dns.replace("|", " ").replace(",", " ").split():
            if token.count(".") == 3:
                servers.append(token)
        rows.append((dev, kind, state, " ".join(servers) or "（没有）"))
    return rows

try:
    import gi
    gi.require_version("Gtk", "3.0")
    gi.require_version("Gdk", "3.0")
    from gi.repository import Gdk, GLib, Gtk
except Exception as exc:
    print("图形界面不可用：%s" % exc, file=sys.stderr)
    sys.exit(1)

def root_cmd(args, stdin_text=None):
    if os.geteuid() == 0:
        cmd = [SELF] + args
    elif run(["sudo", "-n", "true"])[0] == 0:
        cmd = ["sudo", "-n", SELF] + args
    elif shutil.which("pkexec"):
        cmd = ["pkexec", SELF] + args
    else:
        cmd = ["sudo", SELF] + args
    try:
        proc = subprocess.run(cmd, input=stdin_text, text=True, capture_output=True, timeout=30, check=False)
        text = ((proc.stdout or "") + "\n" + (proc.stderr or "")).strip()
        return proc.returncode, text
    except (OSError, subprocess.TimeoutExpired) as exc:
        return 1, str(exc)

def read_hosts():
    try:
        return open("/etc/hosts", encoding="utf-8", errors="replace").read()
    except OSError as exc:
        return "读不到 /etc/hosts：%s" % exc

class Window(Gtk.Window):
    def __init__(self):
        super().__init__(title="主机名和 DNS")
        self._geom_timer = None
        self._last_size = None
        self._closing = False
        self.set_default_size(*load_size())
        self.set_position(Gtk.WindowPosition.CENTER)
        self.connect("configure-event", self.on_configure)
        self.connect("delete-event", self.on_delete)
        self.connect("destroy", self.on_destroy)
        header = Gtk.HeaderBar()
        header.set_show_close_button(True)
        header.set_title("主机名和 DNS")
        header.set_subtitle("主机名、DNS、hosts 里的域名都马上生效")
        self.set_titlebar(header)
        root = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=8)
        root.set_margin_top(8)
        root.set_margin_bottom(8)
        root.set_margin_start(8)
        root.set_margin_end(8)
        self._banner_timer = None
        self.banner_label = Gtk.Label(xalign=0)
        self.banner_label.set_line_wrap(True)
        self.banner_label.set_selectable(True)
        self.banner_label.set_no_show_all(True)
        self.banner_label.set_visible(False)
        root.pack_start(self.banner_label, False, False, 0)
        host_title = Gtk.Label(xalign=0)
        host_title.set_markup("<b>主机名</b>")
        host_row = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=8)
        self.host_entry = Gtk.Entry()
        self.host_entry.set_text(hostname_now())
        self.host_entry.set_placeholder_text("主机名")
        host_btn = Gtk.Button.new_with_label("马上改主机名")
        host_btn.connect("clicked", self.on_hostname)
        undo_btn = Gtk.Button.new_with_label("还原主机名")
        undo_btn.connect("clicked", self.on_undo)
        host_row.pack_start(self.host_entry, True, True, 0)
        host_row.pack_start(host_btn, False, False, 0)
        host_row.pack_start(undo_btn, False, False, 0)
        root.pack_start(host_title, False, False, 0)
        root.pack_start(host_row, False, False, 0)
        note = Gtk.Label(xalign=0)
        note.set_line_wrap(True)
        note.set_text("输入框里是当前主机名，改完点按钮立刻生效。已经开着的终端，提示符要新开一个窗口才变。")
        note.get_style_context().add_class("dim-label")
        root.pack_start(note, False, False, 0)
        hosts_title = Gtk.Label(xalign=0)
        hosts_title.set_markup("<b>本机域名（/etc/hosts）</b>")
        self.hosts_buf = Gtk.TextBuffer()
        self.hosts_buf.set_text(read_hosts())
        hosts_view = Gtk.TextView.new_with_buffer(self.hosts_buf)
        hosts_view.set_monospace(True)
        hosts_scroll = Gtk.ScrolledWindow()
        hosts_scroll.set_min_content_height(150)
        hosts_scroll.set_policy(Gtk.PolicyType.AUTOMATIC, Gtk.PolicyType.AUTOMATIC)
        hosts_scroll.add(hosts_view)
        hosts_row = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=8)
        hosts_btn = Gtk.Button.new_with_label("写入并生效")
        hosts_undo = Gtk.Button.new_with_label("还原上一份")
        hosts_btn.connect("clicked", self.on_hosts)
        hosts_undo.connect("clicked", self.on_hosts_undo)
        hosts_row.pack_end(hosts_undo, False, False, 0)
        hosts_row.pack_end(hosts_btn, False, False, 0)
        hosts_note = Gtk.Label(xalign=0)
        hosts_note.set_line_wrap(True)
        hosts_note.set_text("改完里面的域名，点写入并生效。新的查询马上按这一份来。已经打开的浏览器页面要重新打开。")
        hosts_note.get_style_context().add_class("dim-label")
        root.pack_start(hosts_title, False, False, 0)
        root.pack_start(hosts_scroll, False, False, 0)
        root.pack_start(hosts_row, False, False, 0)
        root.pack_start(hosts_note, False, False, 0)

        dns_title = Gtk.Label(xalign=0)
        dns_title.set_markup("<b>DNS</b>")
        root.pack_start(dns_title, False, False, 0)
        nic_row = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=8)
        nic_row.pack_start(Gtk.Label(label="网卡", xalign=0), False, False, 0)
        self.dns_combo = Gtk.ComboBoxText()
        self.dns_combo.connect("changed", self.on_dns_nic_changed)
        nic_row.pack_start(self.dns_combo, True, True, 0)
        refresh_btn = Gtk.Button.new_with_label("刷新")
        refresh_btn.connect("clicked", lambda *_: self.fill_devices())
        nic_row.pack_start(refresh_btn, False, False, 0)
        root.pack_start(nic_row, False, False, 0)
        self.dns_now = Gtk.Label(xalign=0)
        self.dns_now.set_line_wrap(True)
        self.dns_now.get_style_context().add_class("dim-label")
        root.pack_start(self.dns_now, False, False, 0)
        dns_row = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=8)
        self.dns_entry = Gtk.Entry()
        self.dns_entry.set_placeholder_text("1.1.1.1,8.8.8.8")
        self.dns_ignore = Gtk.CheckButton.new_with_label("不用路由器下发的")
        self.dns_ignore.set_active(True)
        apply_btn = Gtk.Button.new_with_label("马上改 DNS")
        apply_btn.connect("clicked", self.on_dns)
        auto_btn = Gtk.Button.new_with_label("恢复自动")
        auto_btn.connect("clicked", self.on_auto)
        dns_row.pack_start(self.dns_entry, True, True, 0)
        dns_row.pack_start(self.dns_ignore, False, False, 0)
        dns_row.pack_start(apply_btn, False, False, 0)
        dns_row.pack_start(auto_btn, False, False, 0)
        root.pack_start(dns_row, False, False, 0)
        self.dns_all = Gtk.CheckButton.new_with_label("其它网卡也用这个 DNS")
        root.pack_start(self.dns_all, False, False, 0)
        dns_hint = Gtk.Label(xalign=0)
        dns_hint.set_line_wrap(True)
        dns_hint.set_text(
            "先选网卡再改。勾选「其它网卡也用这个」会给当前已连接的有线/无线一并写入。"
            "没连上的网卡改了也不会马上生效。"
        )
        dns_hint.get_style_context().add_class("dim-label")
        root.pack_start(dns_hint, False, False, 0)
        self.dns_status = Gtk.Label(xalign=0)
        self.dns_status.set_line_wrap(True)
        self.dns_status.get_style_context().add_class("dim-label")
        root.pack_start(self.dns_status, True, True, 0)
        self._dns_rows = []
        self.add(root)
        self.fill_devices()

    def fill_devices(self):
        prev = self.dns_combo.get_active_id() or ""
        self._dns_rows = devices()
        self.dns_combo.remove_all()
        for dev, kind, state, dns in self._dns_rows:
            kind_text = "有线" if kind == "ethernet" else "无线"
            self.dns_combo.append(dev, "%s  %s  %s" % (dev, kind_text, state))
        if not self._dns_rows:
            self.dns_now.set_text("没有正在使用的有线或无线连接。")
            self.dns_entry.set_text("")
            self.dns_status.set_text("")
            return
        if prev and any(dev == prev for dev, *_ in self._dns_rows):
            self.dns_combo.set_active_id(prev)
        else:
            self.dns_combo.set_active(0)
        self.on_dns_nic_changed()
        lines = []
        for dev, kind, state, dns in self._dns_rows:
            kind_text = "有线" if kind == "ethernet" else "无线"
            lines.append("%s（%s）正在用：%s" % (dev, kind_text, dns))
        self.dns_status.set_text("各网卡现状：\n" + "\n".join(lines))

    def on_dns_nic_changed(self, *_args):
        dev = self.dns_combo.get_active_id() or ""
        for name, _kind, _state, dns in self._dns_rows:
            if name == dev:
                self.dns_now.set_text("正在用的 DNS：" + dns)
                # 输入框预填当前值，方便改；「没有」则清空
                if dns and dns != "（没有）":
                    self.dns_entry.set_text(dns.replace(" ", ","))
                else:
                    self.dns_entry.set_text("")
                return
        self.dns_now.set_text("正在用的 DNS：（未选网卡）")

    def dns_targets(self, primary):
        if not self.dns_all.get_active():
            return [primary]
        names = [dev for dev, *_ in self._dns_rows]
        if primary in names:
            names = [primary] + [n for n in names if n != primary]
        return names

    def tell(self, text, error=False):
        ok = not error
        head = "设置成功" if ok else "设置失败"
        bg = "#1b5e20" if ok else "#b71c1c"
        self.banner_label.set_markup(
            '<span background="%s" foreground="#ffffff" size="x-large" weight="bold">'
            "&#160;%s&#160;</span>"
            % (bg, head)
        )
        self.banner_label.set_visible(True)
        if self._banner_timer:
            GLib.source_remove(self._banner_timer)
        self._banner_timer = GLib.timeout_add(8000, self._banner_clear)
        if shutil.which("notify-send"):
            args = [
                "notify-send", "-a", "hostdns", "-t", "5000",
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
        self.banner_label.set_use_markup(False)
        self.banner_label.set_text("")
        self.banner_label.set_visible(False)
        return False

    def on_hostname(self, *_args):
        name = self.host_entry.get_text().strip()
        if not name:
            self.tell("先填写主机名。", True)
            return
        code, text = root_cmd(["--hostname", name])
        self.tell(text, code != 0)
        if code == 0:
            self.host_entry.set_text(hostname_now())
            self.hosts_buf.set_text(read_hosts())

    def on_undo(self, *_args):
        code, text = root_cmd(["--undo"])
        self.tell(text, code != 0)
        if code == 0:
            self.host_entry.set_text(hostname_now())
            self.hosts_buf.set_text(read_hosts())

    def hosts_text(self):
        start, end = self.hosts_buf.get_bounds()
        return self.hosts_buf.get_text(start, end, True)

    def on_hosts(self, *_args):
        code, text = root_cmd(["--hosts-apply"], self.hosts_text())
        self.tell(text, code != 0)
        if code == 0:
            self.hosts_buf.set_text(read_hosts())

    def on_hosts_undo(self, *_args):
        code, text = root_cmd(["--hosts-undo"])
        self.tell(text, code != 0)
        if code == 0:
            self.hosts_buf.set_text(read_hosts())

    def on_dns(self, *_args):
        dev = self.dns_combo.get_active_id() or ""
        if not dev:
            self.tell("先选择网卡。", True)
            return
        dns = self.dns_entry.get_text().strip()
        if not dns:
            self.tell("先填写 DNS。", True)
            return
        texts = []
        failed = False
        for name in self.dns_targets(dev):
            args = ["--dns", name, dns]
            if not self.dns_ignore.get_active():
                args.append("--keep-auto")
            code, text = root_cmd(args)
            texts.append(text or name)
            if code != 0:
                failed = True
        self.tell("\n".join(texts), failed)
        self.fill_devices()

    def on_auto(self, *_args):
        dev = self.dns_combo.get_active_id() or ""
        if not dev:
            self.tell("先选择网卡。", True)
            return
        texts = []
        failed = False
        for name in self.dns_targets(dev):
            code, text = root_cmd(["--dns", name, "--auto"])
            texts.append(text or name)
            if code != 0:
                failed = True
        self.tell("\n".join(texts), failed)
        self.fill_devices()

    def on_delete(self, *_args):
        self._closing = True
        return False

    def on_configure(self, *_args):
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
        save_size(width, height)
        return False

    def on_destroy(self, *_args):
        if self._geom_timer:
            GLib.source_remove(self._geom_timer)
        if self._last_size:
            save_size(*self._last_size)
        Gtk.main_quit()

win = Window()
win.show_all()
Gtk.main()
PY
}

parse_args() {
	case "${1:---gui}" in
	-h|--help|help)
		usage
		exit 0
		;;
	--status|status|--check|check)
		cmd_status
		exit 0
		;;
	--gui|gui|"")
		if [[ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]]; then
			choose_gui
		else
			choose_tui
		fi
		;;
	--tui|tui)
		choose_tui
		;;
	--undo|undo)
		cmd_undo
		;;
	--hosts-apply)
		apply_hosts_text "$(cat)"
		;;
	--hosts-undo)
		cmd_hosts_undo
		;;
	--hosts-set)
		shift
		[[ -n "${1:-}" && -n "${2:-}" ]] || die "用法：--hosts-set <域名> <IP>"
		hosts_set_name "$1" "$2"
		;;
	--hosts-del)
		shift
		[[ -n "${1:-}" ]] || die "用法：--hosts-del <域名>"
		hosts_del_name "$1"
		;;
	--hostname|--apply|apply)
		shift
		[[ -n "${1:-}" ]] || die "后面要跟新主机名"
		apply_hostname "$1"
		;;
	--dns)
		shift
		local dev="${1:-}"
		[[ -n "$dev" ]] || die "用法：--dns <网卡> <DNS列表>|--auto"
		shift || true
		local mode="manual" dns=""
		while [[ $# -gt 0 ]]; do
			case "$1" in
			--auto) mode="auto" ;;
			--keep-auto) KEEP_AUTO=1 ;;
			-*) die "未知参数: $1" ;;
			*)
				[[ -z "$dns" ]] || die "DNS 只能写一组"
				dns="$1"
				;;
			esac
			shift
		done
		if [[ "$mode" == "auto" ]]; then
			apply_dns "$dev" auto
		else
			[[ -n "$dns" ]] || die "用法：--dns <网卡> <DNS列表>|--auto"
			apply_dns "$dev" manual "$dns"
		fi
		;;
	*)
		if valid_hostname "$1"; then
			apply_hostname "$1"
		else
			die "未知参数: $1（见 --help）"
		fi
		;;
	esac
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
	BACKUP_DIR="${SYSTWEAK_BACKUP:-$(backup_home)/.systweak-backup}/${NAME}"
	parse_args "$@"
fi
