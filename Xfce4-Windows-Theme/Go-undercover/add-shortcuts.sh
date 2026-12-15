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
if ! bash "$HERE/restore-other-desktop.sh" --xfce; then
	echo "当前不是 XFCE，不写快捷键和窗口管理。"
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
		echo "提示    单击 Win 打开 Whisker。按住拖窗口、或按住再按别的键，不会弹出。"
	fi
}

# 把属性写成 want。已经是就返回 1，改过返回 0。
set_xfconf() {
	local channel="$1" prop="$2" type="$3" want="$4" cur
	cur=$(xfconf-query -c "$channel" -p "$prop" 2>/dev/null || true)
	[[ "$cur" == "$want" ]] && return 1
	if [[ -z "$cur" ]]; then
		xfconf-query -c "$channel" -p "$prop" -n -t "$type" -s "$want" >/dev/null
	else
		xfconf-query -c "$channel" -p "$prop" -t "$type" -s "$want" >/dev/null
	fi
	return 0
}

plugin_value() {
	local id="$1"
	xfconf-query -c xfce4-panel -p "/plugins/plugin-${id}" 2>/dev/null || true
}

# 4 个工作区，Ctrl+Alt+左/右切换，托盘左边用数字标出当前第几个。
setup_workspaces() {
	local count prev next prop cur pager_id="" id systray_id panel ids=() new_ids=() args=() changed=0 already=0 one
	if [[ "${WORKSPACES:-0}" != "1" ]]; then
		echo "工作区  不改（WORKSPACES=${WORKSPACES:-0}）"
		return 0
	fi
	count="${WORKSPACE_COUNT:-4}"
	if [[ ! "$count" =~ ^[0-9]+$ || "$count" -lt 1 ]]; then
		echo "工作区  WORKSPACE_COUNT 要是正整数（当前 ${count}）" >&2
		return 0
	fi
	cur=$(xfconf-query -c xfwm4 -p /general/workspace_count 2>/dev/null || true)
	if [[ "$cur" == "$count" ]]; then
		echo "已正确  工作区数量 ${count}"
	else
		set_xfconf xfwm4 /general/workspace_count int "$count" || true
		echo "已设置  工作区数量 ${count}  （原来是 ${cur:-没有}）"
	fi
	prev="${WORKSPACE_PREV_KEY:-<Primary><Alt>Left}"
	next="${WORKSPACE_NEXT_KEY:-<Primary><Alt>Right}"
	for pair in "${prev}|left_workspace_key" "${next}|right_workspace_key"; do
		prop="/xfwm4/custom/${pair%%|*}"
		cur=$(xfconf-query -c "$CHANNEL" -p "$prop" 2>/dev/null || true)
		if [[ "$cur" == "${pair#*|}" ]]; then
			echo "已正确  ${pair%%|*} -> ${pair#*|}"
			remember xfwm4 "$prop" "${pair#*|}"
		elif [[ -z "$cur" ]]; then
			xfconf-query -c "$CHANNEL" -p "$prop" -n -t string -s "${pair#*|}" >/dev/null
			echo "已添加  ${pair%%|*} -> ${pair#*|}"
			remember xfwm4 "$prop" "${pair#*|}"
		else
			echo "保留    ${pair%%|*}  （当前是 ${cur}）"
		fi
	done
	if [[ "${WORKSPACE_PAGER:-1}" != "1" ]]; then
		echo "工作区指示  不改（WORKSPACE_PAGER=${WORKSPACE_PAGER}）"
		return 0
	fi
	while read -r id; do
		[[ "$id" =~ ^[0-9]+$ ]] || continue
		if [[ "$(plugin_value "$id")" == "pager" ]]; then
			pager_id="$id"
			break
		fi
	done < <(xfconf-query -c xfce4-panel -l 2>/dev/null | sed -n 's|^/plugins/plugin-\([0-9][0-9]*\)$|\1|p')
	if [[ -z "$pager_id" ]]; then
		pager_id=1
		while [[ -n "$(plugin_value "$pager_id")" ]]; do
			pager_id=$((pager_id + 1))
		done
		xfconf-query -c xfce4-panel -p "/plugins/plugin-${pager_id}" -n -t string -s pager >/dev/null
		changed=1
	fi
	set_xfconf xfce4-panel "/plugins/plugin-${pager_id}/miniature-view" bool false && changed=1
	set_xfconf xfce4-panel "/plugins/plugin-${pager_id}/numbering" bool true && changed=1
	set_xfconf xfce4-panel "/plugins/plugin-${pager_id}/rows" uint 1 && changed=1
	set_xfconf xfce4-panel "/plugins/plugin-${pager_id}/workspace-scrolling" bool true && changed=1
	panel=$(xfconf-query -c xfce4-panel -p /panels 2>/dev/null | awk '/^[0-9]+$/{print; exit}')
	panel="${panel:-1}"
	mapfile -t ids < <(xfconf-query -c xfce4-panel -p "/panels/panel-${panel}/plugin-ids" 2>/dev/null | awk '/^[0-9]+$/')
	for one in "${ids[@]}"; do
		[[ "$one" == "$pager_id" ]] && already=1
	done
	if [[ "$already" == "0" ]]; then
		systray_id=""
		for one in "${ids[@]}"; do
			[[ "$(plugin_value "$one")" == "systray" ]] && systray_id="$one"
		done
		for one in "${ids[@]}"; do
			if [[ -n "$systray_id" && "$one" == "$systray_id" ]]; then
				new_ids+=("$pager_id")
			fi
			new_ids+=("$one")
		done
		if [[ -z "$systray_id" ]]; then
			new_ids+=("$pager_id")
		fi
		for one in "${new_ids[@]}"; do
			args+=(-t int -s "$one")
		done
		xfconf-query -c xfce4-panel -p "/panels/panel-${panel}/plugin-ids" -r >/dev/null
		xfconf-query -c xfce4-panel -p "/panels/panel-${panel}/plugin-ids" --create "${args[@]}" >/dev/null
		changed=1
	fi
	if [[ "$changed" == "0" ]]; then
		echo "已正确  工作区指示（托盘左边，数字 1 到 ${count}）"
	else
		echo "已设置  工作区指示（托盘左边，数字 1 到 ${count}）"
	fi
}

# 放开 Alt+Space。空字符串才能压过默认的 popup_menu_key，删掉属性会退回窗口菜单。
release_alt_space() {
	local prop="/xfwm4/custom/<Alt>space" cur="" exists=0
	if [[ "${RELEASE_ALT_SPACE:-0}" != "1" ]]; then
		echo "Alt+Space  不改（RELEASE_ALT_SPACE=${RELEASE_ALT_SPACE:-0}）"
		return 0
	fi
	if cur=$(xfconf-query -c "$CHANNEL" -p "$prop" 2>/dev/null); then
		exists=1
	fi
	if [[ "$exists" == "1" && -z "$cur" ]]; then
		echo "已正确  Alt+Space 已放开"
		remember xfwm4 "$prop" ""
		return 0
	fi
	if [[ "$exists" == "1" && "$cur" != "popup_menu_key" ]]; then
		echo "保留    Alt+Space  （当前是 ${cur}）"
		return 0
	fi
	if [[ "$exists" == "1" ]]; then
		xfconf-query -c "$CHANNEL" -p "$prop" -t string -s '' >/dev/null
	else
		xfconf-query -c "$CHANNEL" -p "$prop" -n -t string -s '' >/dev/null
	fi
	echo "已放开  Alt+Space（原来是窗口菜单）"
	remember xfwm4 "$prop" ""
	if pgrep -x utools >/dev/null 2>&1; then
		pkill -x utools 2>/dev/null || true
		sleep 0.4
		if command -v utools >/dev/null 2>&1; then
			nohup utools >/dev/null 2>&1 &
			echo "已重启  uTools，让它重新登记 Alt+Space"
		fi
	fi
}

# 读字符串数组。跳过 xfconf 的「值是一个数组」标题。属性不存在时为空。
read_xfconf_strings() {
	local channel="$1" prop="$2"
	xfconf-query -c "$channel" -p "$prop" 2>/dev/null | awk '
		NF == 0 { next }
		/数组|array with/ { next }
		{ print }
	' || true
}

# 把名单写成托盘的隐藏列表。顺序和内容都一致才跳过。
apply_hidden_list() {
	local prop="$1" label="$2"
	shift 2
	local -a wanted=("$@") current=() args=()
	local item same=1 i
	mapfile -t current < <(read_xfconf_strings xfce4-panel "$prop")
	if [[ ${#current[@]} -ne ${#wanted[@]} ]]; then
		same=0
	else
		for i in "${!wanted[@]}"; do
			[[ "${current[$i]}" == "${wanted[$i]}" ]] || same=0
		done
	fi
	if [[ "$same" == "1" ]]; then
		if [[ ${#wanted[@]} -eq 0 ]]; then
			echo "已正确  ${label} 不折叠"
		else
			echo "已正确  ${label} 折叠 ${#wanted[@]} 个"
		fi
		return 0
	fi
	xfconf-query -c xfce4-panel -p "$prop" -r >/dev/null 2>&1 || true
	if [[ ${#wanted[@]} -eq 0 ]]; then
		echo "已设置  ${label} 不折叠"
		return 0
	fi
	for item in "${wanted[@]}"; do
		args+=(-t string -s "$item")
	done
	xfconf-query -c xfce4-panel -p "$prop" --create "${args[@]}" >/dev/null
	echo "已设置  ${label} 折叠：$(IFS='、'; echo "${wanted[*]}")"
}

# 按 config.sh 把多余托盘图标收进箭头。
setup_tray_fold() {
	local id="" one prop cur hide_new new_word
	if [[ "${TRAY_FOLD:-0}" != "1" ]]; then
		echo "托盘折叠  不改（TRAY_FOLD=${TRAY_FOLD:-0}）"
		return 0
	fi
	while read -r one; do
		[[ "$one" =~ ^[0-9]+$ ]] || continue
		if [[ "$(plugin_value "$one")" == "systray" ]]; then
			id="$one"
			break
		fi
	done < <(xfconf-query -c xfce4-panel -l 2>/dev/null | sed -n 's|^/plugins/plugin-\([0-9][0-9]*\)$|\1|p')
	if [[ -z "$id" ]]; then
		echo "托盘折叠  没有状态托盘，跳过" >&2
		return 0
	fi
	hide_new=false
	new_word="留在外面"
	if [[ "${TRAY_HIDE_NEW:-1}" == "1" ]]; then
		hide_new=true
		new_word="收起"
	fi
	prop="/plugins/plugin-${id}/hide-new-items"
	cur=$(xfconf-query -c xfce4-panel -p "$prop" 2>/dev/null || true)
	if [[ "$cur" == "$hide_new" ]]; then
		echo "已正确  新图标默认${new_word}"
	elif [[ -z "$cur" ]]; then
		xfconf-query -c xfce4-panel -p "$prop" -n -t bool -s "$hide_new" >/dev/null
		echo "已设置  新图标默认${new_word}"
	else
		xfconf-query -c xfce4-panel -p "$prop" -t bool -s "$hide_new" >/dev/null
		echo "已设置  新图标默认${new_word}"
	fi
	apply_hidden_list "/plugins/plugin-${id}/hidden-items" "状态通知" ${TRAY_HIDDEN[@]+"${TRAY_HIDDEN[@]}"}
	apply_hidden_list "/plugins/plugin-${id}/hidden-legacy-items" "旧式托盘" ${TRAY_HIDDEN_LEGACY[@]+"${TRAY_HIDDEN_LEGACY[@]}"}
}

apply_easy_click

if [[ "${ADD_SHORTCUTS:-1}" != "1" ]]; then
	echo "快捷键总开关是关的，跳过。"
	setup_workspaces
	release_alt_space
	setup_tray_fold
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

# 只要带横杠的 kylin-screenshot；没有就从 apt 仓库装，不回退 kylinscreenshot。
ensure_kylin_screenshot() {
	local pkg cand
	if have_cmd kylin-screenshot; then
		return 0
	fi
	if ! command -v apt-get >/dev/null 2>&1; then
		echo "跳过    没有 apt-get，装不了 kylin-screenshot" >&2
		return 1
	fi
	echo "银河麒麟  没有 kylin-screenshot，在 apt 仓库里找…"
	pkg=""
	if apt-cache show kylin-screenshot >/dev/null 2>&1; then
		pkg=kylin-screenshot
	else
		cand=$(apt-cache search --names-only '^kylin-screenshot$' 2>/dev/null | awk '{print $1; exit}')
		[[ -n "$cand" ]] || cand=$(apt-cache search kylin-screenshot 2>/dev/null | awk '$1 ~ /kylin-screenshot/{print $1; exit}')
		pkg=$cand
	fi
	if [[ -z "$pkg" ]]; then
		echo "跳过    apt 仓库里找不到 kylin-screenshot 相关包" >&2
		return 1
	fi
	echo "正在安装  ${pkg}"
	if [[ "$(id -u)" -eq 0 ]]; then
		apt-get update -qq
		apt-get install -y "$pkg"
	elif command -v sudo >/dev/null 2>&1; then
		sudo apt-get update -qq
		sudo apt-get install -y "$pkg"
	else
		echo "跳过    需要 sudo 才能安装 ${pkg}" >&2
		return 1
	fi
	have_cmd kylin-screenshot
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

# Super 上如果还绑着菜单，按下就会直接弹出，xcape 抢不到这个键。
# 桌面右键菜单是 xfdesktop --menu。删掉它，单击才由 xcape 送去 Whisker。
clear_super_menu() {
	local key cur prop
	for key in Super_L Super_R "<Super>"; do
		prop="/commands/custom/${key}"
		if ! cur=$(xfconf-query -c "$CHANNEL" -p "$prop" 2>/dev/null); then
			continue
		fi
		case "$cur" in
			""|xfce4-popup-whiskermenu|"xfdesktop --menu"|xfce4-popup-applicationsmenu)
				xfconf-query -c "$CHANNEL" -p "$prop" -r >/dev/null
				echo "已去掉  ${key} 上的菜单（单击交给 xcape）"
				remember commands "$prop" ""
				;;
			*)
				echo "保留    ${key}  （当前是 ${cur}）"
				;;
		esac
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
		local tool="${HERE}/../../systweak/xcape.sh"
		local xcape_conf="${HOME}/.config/systweak/xcape.conf"
		if [[ -f "$tool" && -f "$xcape_conf" ]] && grep -q '^installed_by=go-undercover$' "$xcape_conf"; then
			bash "$tool" off
		elif pgrep -x xcape >/dev/null 2>&1; then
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
	# 映射交给各桌面通用的控制器，并限定只在 XFCE 启动。
	# GNOME 不会执行，单击 Win 不会在那边送出 Whisker 的键。
	local tool="${HERE}/../../systweak/xcape.sh"
	if [[ ! -f "$tool" ]]; then
		echo "跳过    单击 Win  （没有 systweak/xcape.sh）"
		return 0
	fi
	bash "$tool" apply "$expr" 500 XFCE go-undercover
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

# Win+D。窗口管理器那条收不到这个键，改由快捷键服务执行。
setup_show_desktop() {
	local key="${SHORTCUT_DESKTOP_KEY:-<Super>d}"
	local cmd wm_prop wm_cur
	cmd="sh -c 'xprop -root _NET_SHOWING_DESKTOP | grep -q \"= 1\" && wmctrl -k off || wmctrl -k on'"
	wm_prop="/xfwm4/custom/${key}"
	wm_cur=$(xfconf-query -c "$CHANNEL" -p "$wm_prop" 2>/dev/null || true)
	if [[ "${SHORTCUT_DESKTOP:-0}" != "1" ]]; then
		if [[ "$wm_cur" == "show_desktop_key" ]]; then
			xfconf-query -c "$CHANNEL" -p "$wm_prop" -r >/dev/null
			echo "已去掉  ${key} 的窗口管理器显示桌面"
		fi
		apply_command 0 "$key" "$cmd"
		return 0
	fi
	if [[ -n "$wm_cur" && "$wm_cur" != "show_desktop_key" ]]; then
		echo "保留    窗口管理器 ${key}  （当前是 ${wm_cur}）"
		return 0
	fi
	if ! have_cmd wmctrl || ! have_cmd xprop; then
		echo "跳过    ${key} 显示桌面（没有 wmctrl 或 xprop）"
		return 0
	fi
	if [[ "$wm_cur" == "show_desktop_key" ]]; then
		xfconf-query -c "$CHANNEL" -p "$wm_prop" -r >/dev/null
		echo "已去掉  窗口管理器 ${key}（按下去窗口不会藏起来）"
	fi
	apply_command 1 "$key" "$cmd"
}

# Win+上切换最大化，Win+下最小化，Win+Shift+方向键贴边。
setup_window_place() {
	local launcher="${HOME}/.local/bin/go-undercover-window"
	local src="${HERE}/window.sh"
	local need=0 key cmd ours='*go-undercover-window *'
	if [[ "${SHORTCUT_MAX:-0}" == "1" || "${SHORTCUT_MIN:-0}" == "1" || "${SHORTCUT_PLACE:-0}" == "1" ]]; then
		need=1
	fi
	if [[ "$need" == "1" ]]; then
		if [[ ! -f "$src" ]]; then
			echo "跳过    窗口命令（没有 window.sh）"
			return 0
		fi
		if ! have_cmd wmctrl || ! have_cmd xprop; then
			echo "跳过    窗口命令（没有 wmctrl 或 xprop）"
			return 0
		fi
		mkdir -p "${HOME}/.local/bin"
		cp -f "$src" "$launcher"
		chmod +x "$launcher"
	fi
	# 上一版把贴边写在没有 Shift 的方向键上，那是我们自己的命令，改掉。
	apply_command 0 '<Super>Left' "${launcher} left"
	apply_command 0 '<Super>Right' "${launcher} right"
	apply_command "${SHORTCUT_MAX:-0}" "${SHORTCUT_MAX_KEY:-<Super>Up}" "${launcher} toggle" "$ours"
	apply_command "${SHORTCUT_MIN:-0}" "${SHORTCUT_MIN_KEY:-<Super>Down}" "${launcher} min" "$ours"
	for key in \
		"${SHORTCUT_PLACE_UP:-<Shift><Super>Up}:up" \
		"${SHORTCUT_PLACE_DOWN:-<Shift><Super>Down}:down" \
		"${SHORTCUT_PLACE_LEFT:-<Shift><Super>Left}:left" \
		"${SHORTCUT_PLACE_RIGHT:-<Shift><Super>Right}:right"
	do
		cmd="${launcher} ${key##*:}"
		key="${key%%:*}"
		apply_command "${SHORTCUT_PLACE:-0}" "$key" "$cmd" "$ours"
	done
	if [[ "$need" != "1" && -f "$launcher" ]] && grep -q "managed-by-go-undercover" "$launcher"; then
		rm -f "$launcher"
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
	# 只要带横杠的 kylin-screenshot，不回退
	ensure_kylin_screenshot || true
	shot_cmd='kylin-screenshot'
	shot_also='flameshot|flameshot *|kylinscreenshot|kylinscreenshot *'
	echo "银河麒麟  截图用 kylin-screenshot"
fi
apply_command "${SHORTCUT_SHOT:-0}" "${SHORTCUT_SHOT_KEY}" "$shot_cmd" "$shot_also"
apply_command "${SHORTCUT_LOCK:-0}" "${SHORTCUT_LOCK_KEY}" "${SHORTCUT_LOCK_CMD}"
apply_command "${SHORTCUT_FINDER:-0}" "${SHORTCUT_FINDER_KEY}" "${SHORTCUT_FINDER_CMD}"
apply_command "${SHORTCUT_MENU:-0}" "${SHORTCUT_MENU_KEY}" "${SHORTCUT_MENU_CMD}" 'xfce4-popup-applicationsmenu'
setup_show_desktop
setup_window_place
setup_xcape
setup_workspaces
release_alt_space
setup_tray_fold
