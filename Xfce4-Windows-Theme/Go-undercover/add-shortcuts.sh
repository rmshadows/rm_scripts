#!/bin/bash
# 把 config.sh 里打开的快捷键写进当前用户的 XFCE。可由 deploy.sh 调用，也可单独运行。
# 单击 Win 直接绑 Super_L -> xfce4-popup-whiskermenu，不用 xcape。
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
# shellcheck disable=SC1091
source "$HERE/config.sh"

CHANNEL="xfce4-keyboard-shortcuts"
STAMP="${HOME}/.local/share/go-undercover/managed-shortcuts.txt"
EASY_STAMP="${HOME}/.local/share/go-undercover/easy-click.txt"
# 旧版用 xcape 时留下的自启动，部署时清掉。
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
	if [[ "$choice" == "Super" && ( "${SHORTCUT_WIN:-0}" == "1" || "${SHORTCUT_WIN_RIGHT:-0}" == "1" ) ]]; then
		echo "提示    按住 Super 拖动窗口可以用。松手会再弹出 Whisker。"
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
		*kylin-screenshot* | *"/home/ryan/"* | */home/ryan/* | i3lock)
			return 0
			;;
	esac
	return 1
}

remember() {
	printf '%s\t%s\t%s\n' "$1" "$2" "$3" >>"$STAMP"
}

# 清掉旧版 xcape 自启动，避免和直接绑 Super 抢键。
clear_old_xcape() {
	local removed=0
	if [[ -f "$OLD_XCAPE_DESKTOP" ]]; then
		if grep -q "managed-by-go-undercover\|xcape" "$OLD_XCAPE_DESKTOP"; then
			rm -f "$OLD_XCAPE_DESKTOP"
			removed=1
		fi
	fi
	if pgrep -x xcape >/dev/null 2>&1; then
		pkill -x xcape 2>/dev/null || true
		removed=1
	fi
	if [[ "$removed" -eq 1 ]]; then
		echo "已去掉  旧的 xcape（改成直接绑 Win）"
	fi
}

# 应用命令。$1 开关 $2 按键 $3 命令
apply_command() {
	local on="$1" key="$2" cmd="$3" bin prop cur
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
	elif is_bad_cmd "$cur"; then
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

# 单击 Win -> Whisker。直接写 Super_L，不经 xcape。
apply_win_key() {
	local on="$1" key="$2" cmd="$3" prop cur
	prop="/commands/custom/${key}"
	cur=$(xfconf-query -c "$CHANNEL" -p "$prop" 2>/dev/null || true)
	if [[ "$on" != "1" ]]; then
		if [[ -n "$cur" && "$cur" == "$cmd" ]]; then
			xfconf-query -c "$CHANNEL" -p "$prop" -r >/dev/null
			echo "已关闭  ${key}"
		fi
		return 0
	fi
	if ! have_cmd "$cmd"; then
		echo "跳过    ${key}  （没有 ${cmd}）"
		return 0
	fi
	# 旧版曾经占着 Ctrl+Esc；现在改绑 Super，空着的 Ctrl+Esc 留给用户。
	if [[ -z "$cur" ]]; then
		xfconf-query -c "$CHANNEL" -p "$prop" -n -t string -s "$cmd" >/dev/null
		echo "已添加  ${key}  ->  ${cmd}"
		remember commands "$prop" "$cmd"
	elif [[ "$cur" == "$cmd" ]]; then
		echo "已正确  ${key}  ->  ${cmd}"
		remember commands "$prop" "$cmd"
	elif is_bad_cmd "$cur" || [[ "$cur" == "xfdesktop --menu" ]]; then
		xfconf-query -c "$CHANNEL" -p "$prop" -t string -s "$cmd" >/dev/null
		echo "已改正  ${key}  ->  ${cmd}  （原来是 ${cur}）"
		remember commands "$prop" "$cmd"
	else
		echo "保留    ${key}  （当前是 ${cur}）"
	fi
}

clear_old_xcape

# 旧版把 Whisker 写在 Ctrl+Esc 上，并靠 xcape 把 Win 映射过去。
# 现在改绑 Super 后，若 Ctrl+Esc 仍是我们写过的菜单命令，就清掉，避免两套入口抢。
old_esc=$(xfconf-query -c "$CHANNEL" -p "/commands/custom/<Primary>Escape" 2>/dev/null || true)
if [[ "$old_esc" == "xfce4-popup-whiskermenu" ]]; then
	xfconf-query -c "$CHANNEL" -p "/commands/custom/<Primary>Escape" -r >/dev/null
	echo "已去掉  Ctrl+Esc 上的旧 Whisker 绑定（改用 Win）"
fi

apply_command "${SHORTCUT_TERMINAL:-0}" "${SHORTCUT_TERMINAL_KEY}" "${SHORTCUT_TERMINAL_CMD}"
apply_command "${SHORTCUT_TERMINAL2:-0}" "${SHORTCUT_TERMINAL2_KEY}" "${SHORTCUT_TERMINAL2_CMD}"
apply_command "${SHORTCUT_FILES:-0}" "${SHORTCUT_FILES_KEY}" "${SHORTCUT_FILES_CMD}"
apply_command "${SHORTCUT_MONITOR:-0}" "${SHORTCUT_MONITOR_KEY}" "${SHORTCUT_MONITOR_CMD}"
apply_command "${SHORTCUT_BROWSER:-0}" "${SHORTCUT_BROWSER_KEY}" "${SHORTCUT_BROWSER_CMD}"
apply_command "${SHORTCUT_SHOT:-0}" "${SHORTCUT_SHOT_KEY}" "${SHORTCUT_SHOT_CMD}"
apply_command "${SHORTCUT_LOCK:-0}" "${SHORTCUT_LOCK_KEY}" "${SHORTCUT_LOCK_CMD}"
apply_command "${SHORTCUT_FINDER:-0}" "${SHORTCUT_FINDER_KEY}" "${SHORTCUT_FINDER_CMD}"
apply_command "${SHORTCUT_MENU:-0}" "${SHORTCUT_MENU_KEY}" "${SHORTCUT_MENU_CMD}"
apply_action "${SHORTCUT_DESKTOP:-0}" "${SHORTCUT_DESKTOP_KEY}" "${SHORTCUT_DESKTOP_ACTION}"
apply_win_key "${SHORTCUT_WIN:-0}" "${SHORTCUT_WIN_KEY:-Super_L}" "${SHORTCUT_WIN_CMD:-xfce4-popup-whiskermenu}"
apply_win_key "${SHORTCUT_WIN_RIGHT:-0}" "${SHORTCUT_WIN_RIGHT_KEY:-Super_R}" "${SHORTCUT_WIN_CMD:-xfce4-popup-whiskermenu}"
