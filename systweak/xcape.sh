#!/usr/bin/env bash
# 控制 xcape：现在开没开、登录后开不开、松开修饰键时送出什么。
# 不绑某一个桌面。配置里写了哪些桌面，就只在那些桌面启动。
# 用法：
#   ./xcape.sh                         查看
#   ./xcape.sh on                      按配置打开，并写入登录自启动
#   ./xcape.sh off                     停掉，登录后也不再启动
#   ./xcape.sh config                  查看配置
#   ./xcape.sh set timeout 500         松开时限，毫秒。已经是这个值就跳过
#   ./xcape.sh set map 'Super_L=Alt_L|F1;Super_R=Alt_L|F1'
#   ./xcape.sh set desktops XFCE       只在这些桌面启动。all 表示全部
#   ./xcape.sh apply 映射 超时 桌面    一次写好。已经一致并且在运行就跳过
# 配置在 ~/.config/systweak/xcape.conf
# 一个文件拷走即可跑，不依赖本仓库其它文件。
set -euo pipefail

CONF="${HOME}/.config/systweak/xcape.conf"
LAUNCHER="${HOME}/.local/bin/systweak-xcape"
DESKTOP="${HOME}/.config/autostart/systweak-xcape.desktop"
LEGACY_DESKTOP="${HOME}/.config/autostart/xcape-whisker.desktop"
LEGACY_LAUNCHER="${HOME}/.local/bin/go-undercover-xcape"

timeout=500
map=""
desktops="XFCE"
installed_by=""

log() { echo "$*"; }
die() { echo "$*" >&2; exit 1; }

load_conf() {
	timeout=500
	map=""
	desktops="XFCE"
	installed_by=""
	[[ -f "$CONF" ]] || return 0
	local line key val
	while IFS= read -r line || [[ -n "$line" ]]; do
		[[ "$line" =~ ^[[:space:]]*# ]] && continue
		[[ "$line" == *=* ]] || continue
		key="${line%%=*}"
		val="${line#*=}"
		case "$key" in
			timeout) timeout="$val" ;;
			map) map="$val" ;;
			desktops) desktops="$val" ;;
			installed_by) installed_by="$val" ;;
		esac
	done <"$CONF"
}

save_conf() {
	mkdir -p "$(dirname "$CONF")"
	cat >"$CONF" <<EOF
timeout=${timeout}
map=${map}
desktops=${desktops}
installed_by=${installed_by}
EOF
}

current_desktop() {
	local d="${XDG_CURRENT_DESKTOP:-}${XDG_SESSION_DESKTOP:+:${XDG_SESSION_DESKTOP}}"
	if [[ -n "$d" ]]; then
		printf '%s' "$d"
	else
		printf '%s' "未知"
	fi
}

# 参数是桌面名列表（逗号或分号）。当前会话在其中则返回 0。all 或空表示全部。
desktop_matches() {
	local want="$1" cur token part
	[[ "$want" == "all" || -z "$want" ]] && return 0
	cur=":$(current_desktop):"
	want="${want//;/,}"
	IFS=',' read -ra token <<<"$want"
	for part in "${token[@]}"; do
		part="${part#"${part%%[![:space:]]*}"}"
		part="${part%"${part##*[![:space:]]}"}"
		[[ -n "$part" ]] || continue
		case "$cur" in
			*":${part}:"*) return 0 ;;
		esac
	done
	return 1
}

gnome_wanted() {
	local want="$1"
	[[ "$want" == "all" || -z "$want" ]] && return 0
	want="${want//;/,}"
	case ",${want}," in
		*,GNOME,*) return 0 ;;
	esac
	return 1
}

validate() {
	[[ "$timeout" =~ ^[0-9]+$ ]] || die "超时要是毫秒数，现在是：${timeout}"
	[[ -n "$map" ]] || die "还没有映射。先执行： ./xcape.sh set map 'Super_L=Alt_L|F1'"
	case "$map" in
		*\'*) die "映射里不能有单引号。" ;;
	esac
}

write_launcher() {
	local names name
	mkdir -p "$(dirname "$LAUNCHER")"
	{
		echo '#!/bin/sh'
		echo '# managed-by-systweak-xcape'
		echo '# 配置里没有的桌面直接退出，不改按键。'
		if [[ "$desktops" != "all" && -n "$desktops" ]]; then
			echo 'ok=0'
			echo 'cur=":${XDG_CURRENT_DESKTOP:-}:${XDG_SESSION_DESKTOP:-}:"'
			names="${desktops//;/,}"
			IFS=',' read -ra names <<<"$names"
			for name in "${names[@]}"; do
				name="${name#"${name%%[![:space:]]*}"}"
				name="${name%"${name##*[![:space:]]}"}"
				[[ -n "$name" ]] || continue
				case "$name" in
					*[^A-Za-z0-9_-]*) die "桌面名只能是字母、数字、减号：${name}" ;;
				esac
				printf 'case "$cur" in *":%s:"*) ok=1 ;; esac\n' "$name"
			done
			echo '[ "$ok" = 1 ] || exit 0'
		fi
		printf "exec xcape -t %s -e '%s'\n" "$timeout" "$map"
	} >"$LAUNCHER"
	chmod +x "$LAUNCHER"
}

only_show_line() {
	local want="$1" names name out=""
	[[ "$want" == "all" || -z "$want" ]] && return 0
	names="${want//;/,}"
	IFS=',' read -ra names <<<"$names"
	for name in "${names[@]}"; do
		name="${name#"${name%%[![:space:]]*}"}"
		name="${name%"${name##*[![:space:]]}"}"
		[[ -n "$name" ]] || continue
		out+="${name};"
	done
	[[ -n "$out" ]] && printf 'OnlyShowIn=%s\n' "$out"
}

write_autostart() {
	local hidden="$1" gnome="false" show
	mkdir -p "$(dirname "$DESKTOP")"
	if [[ "$hidden" != "true" ]] && gnome_wanted "$desktops"; then
		gnome="true"
	fi
	show="$(only_show_line "$desktops")"
	cat >"$DESKTOP" <<EOF
[Desktop Entry]
Type=Application
Name=xcape
Comment=managed-by-systweak-xcape
Exec=${LAUNCHER}
Terminal=false
Hidden=${hidden}
X-GNOME-Autostart-enabled=${gnome}
X-Installed-By=${installed_by:-user}
${show}
EOF
}

autostart_on() {
	[[ -f "$DESKTOP" ]] || return 1
	grep -q '^Hidden=true' "$DESKTOP" && return 1
	return 0
}

launcher_matches() {
	[[ -f "$LAUNCHER" ]] || return 1
	grep -q "exec xcape -t ${timeout} -e '${map}'" "$LAUNCHER"
}

desktop_file_matches() {
	local show
	[[ -f "$DESKTOP" ]] || return 1
	grep -q '^Hidden=false$' "$DESKTOP" || return 1
	if gnome_wanted "$desktops"; then
		grep -q '^X-GNOME-Autostart-enabled=true$' "$DESKTOP" || return 1
	else
		grep -q '^X-GNOME-Autostart-enabled=false$' "$DESKTOP" || return 1
	fi
	show="$(only_show_line "$desktops")"
	if [[ -z "$show" ]]; then
		grep -q '^OnlyShowIn=' "$DESKTOP" && return 1
		return 0
	fi
	grep -qx "${show}" "$DESKTOP"
}

stop_xcape() {
	if pgrep -x xcape >/dev/null 2>&1; then
		pkill -x xcape 2>/dev/null || true
		sleep 0.2
	fi
}

# 旧的 Whisker 自启动没有限定桌面，GNOME 也会执行。这里关掉。
disable_legacy() {
	if [[ -f "$LEGACY_DESKTOP" ]]; then
		cat >"$LEGACY_DESKTOP" <<EOF
[Desktop Entry]
Type=Application
Name=xcape-whisker
Comment=managed-by-go-undercover
Exec=${LEGACY_LAUNCHER}
Terminal=false
Hidden=true
OnlyShowIn=XFCE;
X-GNOME-Autostart-enabled=false
EOF
	fi
	if [[ -f "$LEGACY_LAUNCHER" ]]; then
		cat >"$LEGACY_LAUNCHER" <<EOF
#!/bin/sh
# managed-by-go-undercover
# 只在 XFCE 把控制权交给 systweak 的启动脚本。GNOME 里直接退出。
case ":\${XDG_CURRENT_DESKTOP:-}:\${XDG_SESSION_DESKTOP:-}:" in
	*:XFCE:*) ;;
	*) exit 0 ;;
esac
exec ${LAUNCHER}
EOF
		chmod +x "$LEGACY_LAUNCHER"
	fi
}

start_if_here() {
	command -v xcape >/dev/null 2>&1 || die "没有 xcape。先安装，再执行 ./xcape.sh on"
	stop_xcape
	if desktop_matches "$desktops"; then
		"$LAUNCHER" >/dev/null 2>&1 &
		sleep 0.2
		pgrep -x xcape >/dev/null 2>&1 || die "启动失败。"
		log "已在当前桌面打开。"
	else
		log "当前是 $(current_desktop)，这份配置不在这里启动。登录到指定桌面后才会运行。"
	fi
}

cmd_status() {
	load_conf
	local here="不会"
	log "当前桌面：$(current_desktop)"
	if pgrep -x xcape >/dev/null 2>&1; then
		log "xcape：正在运行"
		pgrep -a xcape | sed 's/^/  /'
	else
		log "xcape：没有运行"
	fi
	if [[ -f "$CONF" ]]; then
		log "配置：${CONF}"
		log "  超时：${timeout} 毫秒"
		if [[ -n "$map" ]]; then
			log "  映射：${map}"
		else
			log "  映射：还没有"
		fi
		if [[ "$desktops" == "all" || -z "$desktops" ]]; then
			log "  生效桌面：全部"
		else
			log "  生效桌面：${desktops}"
		fi
	else
		log "配置：还没有。先 set map，再 on。"
	fi
	if autostart_on; then
		log "登录自启动：开"
		log "  ${DESKTOP}"
	elif [[ -f "$DESKTOP" ]]; then
		log "登录自启动：关"
	else
		log "登录自启动：没有这项"
	fi
	if [[ -f "$CONF" ]]; then
		if desktop_matches "$desktops"; then
			here="会"
		fi
		log "换到当前这种桌面再登录：${here}启动"
		if gnome_wanted "$desktops"; then
			log "GNOME：登录后会启动 xcape。"
		else
			log "GNOME：不会启动，单击 Win 不会送出这份映射。"
		fi
	fi
	if [[ -f "$LEGACY_DESKTOP" ]] && ! grep -q '^Hidden=true' "$LEGACY_DESKTOP"; then
		if grep -q '^X-GNOME-Autostart-enabled=true' "$LEGACY_DESKTOP" && ! grep -q '^OnlyShowIn=' "$LEGACY_DESKTOP"; then
			log "注意：旧自启动 ${LEGACY_DESKTOP} 仍会在 GNOME 里启动。执行 ./xcape.sh on 或 off 会关掉它。"
		fi
	fi
}

cmd_on() {
	load_conf
	validate
	write_launcher
	write_autostart false
	disable_legacy
	save_conf
	start_if_here
	if gnome_wanted "$desktops"; then
		log "登录自启动已打开，包含 GNOME。"
	else
		log "登录自启动已打开，只在这些桌面：${desktops}。"
	fi
}

cmd_off() {
	load_conf
	stop_xcape
	if [[ -f "$CONF" ]]; then
		write_autostart true
	elif [[ -f "$DESKTOP" ]]; then
		write_autostart true
	fi
	disable_legacy
	log "已停止。登录后也不会再启动。"
}

cmd_apply() {
	local new_map="$1" new_timeout="$2" new_desktops="$3" new_by="${4:-}"
	load_conf
	if [[ "$map" == "$new_map" && "$timeout" == "$new_timeout" && "$desktops" == "$new_desktops" && "$installed_by" == "$new_by" ]] \
		&& autostart_on && launcher_matches && desktop_file_matches; then
		if desktop_matches "$desktops" && ! pgrep -x xcape >/dev/null 2>&1; then
			start_if_here
			return 0
		fi
		log "已正确  xcape ${new_map}"
		return 0
	fi
	map="$new_map"
	timeout="$new_timeout"
	desktops="$new_desktops"
	installed_by="$new_by"
	validate
	write_launcher
	write_autostart false
	disable_legacy
	save_conf
	start_if_here
	if gnome_wanted "$desktops"; then
		log "已设置  xcape，登录自启动包含 GNOME。"
	else
		log "已设置  xcape，只在这些桌面：${desktops}。"
	fi
}

apply_set() {
	local key="$1" val="$2"
	load_conf
	case "$key" in
		timeout)
			[[ "$val" =~ ^[0-9]+$ ]] || die "超时要是毫秒数。"
			if [[ "$timeout" == "$val" ]]; then
				log "已正确  timeout"
				return 0
			fi
			timeout="$val"
			;;
		map)
			[[ -n "$val" ]] || die "映射不能是空的。"
			case "$val" in
				*\'*) die "映射里不能有单引号。" ;;
			esac
			if [[ "$map" == "$val" ]]; then
				log "已正确  map"
				return 0
			fi
			map="$val"
			installed_by="user"
			;;
		desktops)
			[[ -n "$val" ]] || die "桌面不能是空的。全部桌面请写 all。"
			if [[ "$desktops" == "$val" ]]; then
				log "已正确  desktops"
				return 0
			fi
			desktops="$val"
			installed_by="user"
			;;
		installed-by)
			if [[ "$installed_by" == "$val" ]]; then
				log "已正确  installed-by"
				return 0
			fi
			installed_by="$val"
			;;
		*)
			die "没有这项：${key}。可以改 timeout、map、desktops。"
			;;
	esac
	save_conf
	log "已写入 ${key}。"
	if autostart_on && [[ -n "$map" ]]; then
		validate
		write_launcher
		write_autostart false
		disable_legacy
		start_if_here
	fi
}

case "${1:-status}" in
	status|"") cmd_status ;;
	on|start) cmd_on ;;
	off|stop) cmd_off ;;
	config|show)
		load_conf
		if [[ ! -f "$CONF" ]]; then
			log "还没有配置：${CONF}"
			exit 0
		fi
		log "超时：${timeout} 毫秒"
		log "映射：${map:-还没有}"
		log "桌面：${desktops}"
		;;
	set)
		[[ $# -ge 3 ]] || die "用法: $0 set timeout|map|desktops 值"
		apply_set "$2" "$3"
		;;
	apply)
		[[ $# -ge 4 ]] || die "用法: $0 apply 映射 超时毫秒 桌面 [installed-by]"
		cmd_apply "$2" "$3" "$4" "${5:-}"
		;;
	-h|--help|help)
		sed -n '2,12p' "$0"
		;;
	*)
		die "用法: $0 [status|on|off|config|set timeout|map|desktops 值]"
		;;
esac
