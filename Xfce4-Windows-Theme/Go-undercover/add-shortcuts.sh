#!/bin/bash
# 把 config.sh 里打开的快捷键写进当前用户的 XFCE。可由 deploy.sh 调用，也可单独运行。
# 单击 Win 不写成快捷键。xcape 在松开 Win 且没有别的键时，送出菜单快捷键。
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
# shellcheck disable=SC1091
source "$HERE/config.sh"

CHANNEL="xfce4-keyboard-shortcuts"
STAMP="${HOME}/.local/share/go-undercover/managed-shortcuts.txt"
EASY_STAMP="${HOME}/.local/share/go-undercover/easy-click.txt"
OLD_XCAPE_DESKTOP="${HOME}/.config/autostart/xcape-whisker.desktop"

if [[ "$(id -u)" -eq 0 ]]; then
	echo "快捷键要写到桌面用户。请不要用 root 运行本脚本。" >&2
	echo "用桌面用户执行：sudo ./deploy.sh" >&2
	exit 1
fi

if [[ -z "${DISPLAY:-}" ]]; then
	export DISPLAY=:0
fi
if [[ -z "${DBUS_SESSION_BUS_ADDRESS:-}" ]]; then
	uid=$(id -u)
	if [[ -S "/run/user/${uid}/bus" ]]; then
		export DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/${uid}/bus"
	fi
fi
if ! command -v xfconf-query >/dev/null 2>&1; then
	echo "没有 xfconf-query，跳过快捷键。" >&2
	exit 0
fi
bus="${DBUS_SESSION_BUS_ADDRESS:-}"
bus="${bus#unix:path=}"
if [[ -z "$bus" || ! -S "$bus" ]]; then
	echo "没有 XFCE 会话，跳过快捷键。登录图形界面后再运行一次。" >&2
	exit 0
fi

mkdir -p "$(dirname "$STAMP")" "${HOME}/.config/autostart"

# 按住修饰键拖窗口。和快捷键总开关分开。
apply_easy_click() {
	local choice cur
	choice="${EASY_CLICK:-Alt}"
	case "$choice" in
		off|0|"")
			echo "窗口键  不改（EASY_CLICK=${choice:-off}）"
			return 0
			;;
		Super|Alt|Hyper) ;;
		*)
			echo "窗口键  EASY_CLICK 只能是 Super、Alt、Hyper、off（当前 ${choice}）" >&2
			return 0
			;;
	esac
	cur=$(xfconf-query -c xfwm4 -p /general/easy_click 2>/dev/null || true)
	if [[ "$cur" == "$choice" ]]; then
		echo "已正确  窗口键 ${choice}"
	elif [[ -z "$cur" ]]; then
		xfconf-query -c xfwm4 -p /general/easy_click -n -t string -s "$choice" >/dev/null
		echo "已添加  窗口键 ${choice}"
	else
		xfconf-query -c xfwm4 -p /general/easy_click -t string -s "$choice" >/dev/null
		echo "已设置  窗口键 ${choice}  （原来是 ${cur}）"
	fi
	printf '%s\n' "$choice" >"$EASY_STAMP"
	if [[ "$choice" == "Super" && "${SHORTCUT_WIN:-0}" == "1" ]]; then
		echo "提示    xcape 不看鼠标。按住 Super 拖完窗口再松手，仍会弹出 Whisker。"
	fi
}

apply_easy_click

if [[ "${ADD_SHORTCUTS:-1}" != "1" ]]; then
	echo "快捷键总开关是关的，跳过。"
	exit 0
fi

: >"$STAMP"

have_cmd() {
	command -v "$1" >/dev/null 2>&1
}

is_bad_cmd() {
	case "$1" in
		*"/home/ryan/"* | */home/ryan/* | i3lock)
			return 0
			;;
	esac
	return 1
}

# 银河麒麟：ID=kylin，或名称里有 Kylin / 麒麟。
is_kylin() {
	local blob
	[[ -r /etc/os-release ]] || return 1
	blob=$(grep -E '^(ID|ID_LIKE|NAME|PRETTY_NAME)=' /etc/os-release || true)
	printf '%s' "$blob" | grep -Eqi 'kylin|麒麟'
}

remember() {
	printf '%s\t%s\t%s\n' "$1" "$2" "$3" >>"$STAMP"
}

# <Alt>F1 这种写法换成 xcape 的 Alt_L|F1。
xfce_key_to_xcape() {
	local key="$1" mods="" name
	while [[ "$key" =~ ^\<([^\>]+)\>(.*)$ ]]; do
		name="${BASH_REMATCH[1]}"
		key="${BASH_REMATCH[2]}"
		case "$name" in
			Alt) mods+="Alt_L|" ;;
			Shift) mods+="Shift_L|" ;;
			Super) mods+="Super_L|" ;;
			Primary|Control|Ctrl) mods+="Control_L|" ;;
			*)
				echo "不能把 ${1} 交给 xcape" >&2
				return 1
				;;
		esac
	done
	[[ -n "$key" ]] || return 1
	printf '%s%s' "$mods" "$key"
}

# Super 上如果还写着开始菜单，组合键会被抢走。
# 写成空字符串，避免删掉之后系统默认又把 Whisker 绑回来。
clear_super_menu() {
	local key cur prop
	for key in Super_L Super_R; do
		prop="/commands/custom/${key}"
		cur=$(xfconf-query -c "$CHANNEL" -p "$prop" 2>/dev/null || true)
		if [[ -z "$cur" || "$cur" == "xfce4-popup-whiskermenu" || "$cur" == "xfdesktop --menu" ]]; then
			if [[ -z "$cur" ]]; then
				xfconf-query -c "$CHANNEL" -p "$prop" -n -t string -s "" >/dev/null
			else
				xfconf-query -c "$CHANNEL" -p "$prop" -t string -s "" >/dev/null
			fi
			echo "已空出  ${key}（单击交给 xcape）"
			remember commands "$prop" ""
		else
			echo "保留    ${key}  （当前是 ${cur}）"
		fi
	done
}

# 松开 Win 且中间没有别的键时，送出菜单快捷键。
setup_xcape() {
	local expr="" one menu_key
	if [[ "${SHORTCUT_WIN:-0}" != "1" ]]; then
		if [[ -f "$OLD_XCAPE_DESKTOP" ]] && grep -q "managed-by-go-undercover\|xcape" "$OLD_XCAPE_DESKTOP"; then
			rm -f "$OLD_XCAPE_DESKTOP"
			echo "已去掉  xcape 自启动"
		fi
		if pgrep -x xcape >/dev/null 2>&1; then
			pkill -x xcape 2>/dev/null || true
		fi
		return 0
	fi
	if ! have_cmd xcape; then
		echo "跳过    单击 Win  （没有 xcape）"
		return 0
	fi
	if [[ "${SHORTCUT_MENU:-0}" != "1" ]]; then
		echo "跳过    xcape  （菜单快捷键是关的，没有键可送）"
		return 0
	fi
	menu_key="$(xfce_key_to_xcape "${SHORTCUT_MENU_KEY:-<Alt>F1}")" || return 0
	one="Super_L=${menu_key}"
	expr="$one"
	if [[ "${SHORTCUT_WIN_RIGHT:-0}" == "1" ]]; then
		expr="${expr};Super_R=${menu_key}"
	fi
	clear_super_menu
	mkdir -p "${HOME}/.config/autostart"
	cat >"$OLD_XCAPE_DESKTOP" <<EOF
[Desktop Entry]
Type=Application
Name=xcape-whisker
Comment=managed-by-go-undercover
Exec=/bin/sh -c "xcape -e '${expr}'"
Terminal=false
X-GNOME-Autostart-enabled=true
EOF
	if pgrep -x xcape >/dev/null 2>&1; then
		pkill -x xcape 2>/dev/null || true
		sleep 0.2
	fi
	xcape -e "$expr" >/dev/null 2>&1 &
	echo "已设置  单击 Win -> ${menu_key}（xcape，按住期间有别的键则不弹出）"
	remember xcape autostart "$expr"
}

# $4 可选：当前命令若匹配其中一项（| 分开，可带通配），也改成新命令。
matches_any() {
	local cur="$1" alts="$2" one
	[[ -n "$alts" ]] || return 1
	local IFS='|'
	for one in $alts; do
		# shellcheck disable=SC2254
		[[ "$cur" == $one ]] && return 0
	done
	return 1
}

# 应用命令。$1 开关 $2 按键 $3 命令 $4 可选的旧命令
apply_command() {
	local on="$1" key="$2" cmd="$3" also="${4:-}" bin prop cur
	prop="/commands/custom/${key}"
	cur=$(xfconf-query -c "$CHANNEL" -p "$prop" 2>/dev/null || true)
	if [[ "$on" != "1" ]]; then
		if [[ -n "$cur" && "$cur" == "$cmd" ]]; then
			xfconf-query -c "$CHANNEL" -p "$prop" -r >/dev/null
			echo "已关闭  ${key}"
		fi
		return 0
	fi
	bin=${cmd%% *}
	if ! have_cmd "$bin"; then
		echo "跳过    ${key}  （没有 ${bin}）"
		return 0
	fi
	if [[ -z "$cur" ]]; then
		xfconf-query -c "$CHANNEL" -p "$prop" -n -t string -s "$cmd" >/dev/null
		echo "已添加  ${key}  ->  ${cmd}"
		remember commands "$prop" "$cmd"
	elif [[ "$cur" == "$cmd" ]]; then
		echo "已正确  ${key}  ->  ${cmd}"
		remember commands "$prop" "$cmd"
	elif is_bad_cmd "$cur" || matches_any "$cur" "$also"; then
		xfconf-query -c "$CHANNEL" -p "$prop" -t string -s "$cmd" >/dev/null
		echo "已改正  ${key}  ->  ${cmd}  （原来是 ${cur}）"
		remember commands "$prop" "$cmd"
	else
		echo "保留    ${key}  （当前是 ${cur}）"
	fi
}

# xfwm4 动作。$1 开关 $2 按键 $3 动作名
apply_action() {
	local on="$1" key="$2" action="$3" prop cur
	prop="/xfwm4/custom/${key}"
	cur=$(xfconf-query -c "$CHANNEL" -p "$prop" 2>/dev/null || true)
	if [[ "$on" != "1" ]]; then
		if [[ -n "$cur" && "$cur" == "$action" ]]; then
			xfconf-query -c "$CHANNEL" -p "$prop" -r >/dev/null
			echo "已关闭  ${key}"
		fi
		return 0
	fi
	if [[ -z "$cur" ]]; then
		xfconf-query -c "$CHANNEL" -p "$prop" -n -t string -s "$action" >/dev/null
		echo "已添加  ${key}  ->  ${action}"
		remember xfwm4 "$prop" "$action"
	elif [[ "$cur" == "$action" ]]; then
		echo "已正确  ${key}  ->  ${action}"
		remember xfwm4 "$prop" "$action"
	else
		echo "保留    ${key}  （当前是 ${cur}）"
	fi
}

# 旧版把 Whisker 写在 Ctrl+Esc 上。菜单已经是 Alt+F1，这条还在就清掉。
old_esc=$(xfconf-query -c "$CHANNEL" -p "/commands/custom/<Primary>Escape" 2>/dev/null || true)
if [[ "$old_esc" == "xfce4-popup-whiskermenu" ]]; then
	xfconf-query -c "$CHANNEL" -p "/commands/custom/<Primary>Escape" -r >/dev/null
	echo "已去掉  Ctrl+Esc 上的旧 Whisker 绑定"
fi

apply_command "${SHORTCUT_TERMINAL:-0}" "${SHORTCUT_TERMINAL_KEY}" "${SHORTCUT_TERMINAL_CMD}"
apply_command "${SHORTCUT_TERMINAL2:-0}" "${SHORTCUT_TERMINAL2_KEY}" "${SHORTCUT_TERMINAL2_CMD}"
apply_command "${SHORTCUT_FILES:-0}" "${SHORTCUT_FILES_KEY}" "${SHORTCUT_FILES_CMD}"
apply_command "${SHORTCUT_MONITOR:-0}" "${SHORTCUT_MONITOR_KEY}" "${SHORTCUT_MONITOR_CMD}"
apply_command "${SHORTCUT_BROWSER:-0}" "${SHORTCUT_BROWSER_KEY}" "${SHORTCUT_BROWSER_CMD}"
shot_cmd="${SHORTCUT_SHOT_CMD}"
shot_also='kylin-screenshot|kylin-screenshot *|kylinscreenshot|kylinscreenshot *'
if is_kylin; then
	if have_cmd kylinscreenshot; then
		shot_cmd='kylinscreenshot'
	else
		shot_cmd='kylin-screenshot'
	fi
	shot_also='flameshot|flameshot *'
	echo "银河麒麟  截图用 ${shot_cmd}"
fi
apply_command "${SHORTCUT_SHOT:-0}" "${SHORTCUT_SHOT_KEY}" "$shot_cmd" "$shot_also"
apply_command "${SHORTCUT_LOCK:-0}" "${SHORTCUT_LOCK_KEY}" "${SHORTCUT_LOCK_CMD}"
apply_command "${SHORTCUT_FINDER:-0}" "${SHORTCUT_FINDER_KEY}" "${SHORTCUT_FINDER_CMD}"
apply_command "${SHORTCUT_MENU:-0}" "${SHORTCUT_MENU_KEY}" "${SHORTCUT_MENU_CMD}"
apply_action "${SHORTCUT_DESKTOP:-0}" "${SHORTCUT_DESKTOP_KEY}" "${SHORTCUT_DESKTOP_ACTION}"
setup_xcape
