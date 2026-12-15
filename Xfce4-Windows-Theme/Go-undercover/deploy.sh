#!/bin/bash
# 一次部署：装缺少的包、拷贝主题、在当前 XFCE 会话里套用并加快捷键。
# 用法：在本目录执行 sudo ./deploy.sh
# 必须从桌面用户 sudo 上来。直接用 root 跑会把面板主目录写成 /root。
# 开关在 config.sh。已经装过的机器再跑一次，会把仓库里改过的系统文件更新到 /usr，并改正会话配置。
# 每条快捷键的做法和 xfconf 路径写在 ../XFCE4-INIT.md，下面是同一份清单。
# ASK_WINDOWS_DESKTOP=1 时先问要不要换成 Windows 桌面，回车就是换。
#
# 频道 xfce4-keyboard-shortcuts，属性都在 /commands/custom/ 下，除非另外注明。
# 已经绑了别的命令时保留，不覆盖。
#   <Alt>q                 gnome-terminal
#   <Alt><Shift>q          xfce4-terminal
#   <Alt><Shift>e          nautilus
#   <Alt><Shift>w          gnome-system-monitor
#   <Alt><Shift>r          firefox
#   <Alt><Shift>s          flameshot gui（银河麒麟改为 kylin-screenshot）
#   <Super>l               i3lock-fancy
#   <Super>a               xfce4-appfinder
#   <Alt>F1                xfce4-popup-whiskermenu
#   <Super>d               wmctrl 切换显示桌面（窗口管理器的 show_desktop_key 收不到 Win+D）
#   <Super>Up              ~/.local/bin/go-undercover-window toggle 最大化与原来的大小切换
#   <Super>Down            ~/.local/bin/go-undercover-window min    最小化
#   <Shift><Super>Left     ~/.local/bin/go-undercover-window left   左半屏
#   <Shift><Super>Right    ~/.local/bin/go-undercover-window right  右半屏
#   <Shift><Super>Up       ~/.local/bin/go-undercover-window up     上半屏
#   <Shift><Super>Down     ~/.local/bin/go-undercover-window down   下半屏
# 单击 Win 不写快捷键。xcape 在松开且半秒内没有别的键时送出 Alt+F1。
#   只在 XFCE 启动。GNOME 的登录不会跑这份映射。
#   控制器 systweak/xcape.sh status|on|off|config|set
#   程序 ~/.local/bin/systweak-xcape
#   自启动 ~/.config/autostart/systweak-xcape.desktop（OnlyShowIn=XFCE）
# 工作区：xfwm4 /general/workspace_count = 4。
#   Ctrl+Alt+左 /xfwm4/custom/<Primary><Alt>Left = left_workspace_key
#   Ctrl+Alt+右 /xfwm4/custom/<Primary><Alt>Right = right_workspace_key
#   面板托盘左边是工作区切换器，数字标出当前第几个。开关 WORKSPACES、WORKSPACE_PAGER。
# Alt+Space：/xfwm4/custom/<Alt>space 清空，不再是 popup_menu_key。开关 RELEASE_ALT_SPACE。
# 托盘折叠：状态托盘 hidden-items / hidden-legacy-items，新图标 hide-new-items。
#   名单在 config.sh 的 TRAY_HIDDEN、TRAY_HIDDEN_LEGACY。开关 TRAY_FOLD、TRAY_HIDE_NEW。
# 按住 Win 拖窗口：频道 xfwm4，属性 /general/easy_click = Super。
#   左键移动，右键缩放。和上面的快捷键无关，ADD_SHORTCUTS=0 也会写。
# Ctrl+Alt+D 仍是窗口管理器原来的显示桌面：
#   /xfwm4/custom/<Primary><Alt>d = show_desktop_key
# 小键盘 Super+方向是 XFCE 自带的贴边，挂在 /xfwm4/custom/<Super>KP_*，按下去不会动。
# 半屏用主键盘的 Win+Shift+方向键。
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
# shellcheck disable=SC1091
source "$HERE/config.sh"

STATE_NAME=".local/share/go-undercover/deploy.state"

pkg_installed() {
	dpkg-query -W -f '${Status}' "$1" 2>/dev/null | grep -q 'install ok installed'
}

is_kylin() {
	local blob
	[[ -r /etc/os-release ]] || return 1
	blob=$(grep -E '^(ID|ID_LIKE|NAME|PRETTY_NAME)=' /etc/os-release || true)
	printf '%s' "$blob" | grep -Eqi 'kylin|麒麟'
}

install_packages() {
	local missing=() pkg list
	if [[ "${INSTALL_PACKAGES}" != "1" ]]; then
		echo "软件包开关是关的，跳过。"
		return 0
	fi
	list=$PACKAGES
	# 银河麒麟截图只要 kylin-screenshot（带横杠），没有就装仓库里的包
	if is_kylin; then
		list="$list kylin-screenshot"
	fi
	for pkg in $list; do
		if pkg_installed "$pkg"; then
			echo "已安装  ${pkg}"
		else
			missing+=("$pkg")
		fi
	done
	if [[ ${#missing[@]} -eq 0 ]]; then
		echo "软件包都在，跳过安装。"
		return 0
	fi
	echo "正在安装：${missing[*]}"
	apt-get update
	# 麒麟上若包名偶有差异，先试装；失败再 apt-cache 搜一次
	if ! apt-get install -y "${missing[@]}"; then
		local retry=() name cand
		for name in "${missing[@]}"; do
			if pkg_installed "$name"; then
				continue
			fi
			if [[ "$name" == "kylin-screenshot" ]]; then
				cand=$(apt-cache search --names-only '^kylin-screenshot$' 2>/dev/null | awk '{print $1; exit}')
				[[ -n "$cand" ]] || cand=$(apt-cache search kylin-screenshot 2>/dev/null | awk '$1 ~ /kylin-screenshot/{print $1; exit}')
				if [[ -n "$cand" ]]; then
					retry+=("$cand")
					continue
				fi
			fi
			retry+=("$name")
		done
		if [[ ${#retry[@]} -gt 0 ]]; then
			apt-get install -y "${retry[@]}"
		fi
	fi
}

# 已安装的文件和仓库内容不一致时返回 0。只比内容，权限不同不算。
# icon-theme.cache 是拷贝后 gtk-update-icon-cache 生成的，仓库里没有。
installed_differs() {
	local src="$1" dest="$2"
	if [[ -d "$src" ]]; then
		[[ -d "$dest" ]] || return 0
		if diff -qr -x icon-theme.cache "$src" "$dest" >/dev/null 2>&1; then
			return 1
		fi
		return 0
	fi
	[[ -f "$dest" ]] || return 0
	if cmp -s "$src" "$dest"; then
		return 1
	fi
	return 0
}

files_need_copy() {
	local reasons=() profile py script
	profile=/usr/share/go-undercover/go-undercover-panel-profile.tar.bz
	py=/usr/share/go-undercover/scripts/desktopconfig.py
	script=/usr/bin/go-undercover
	if [[ "${FORCE_FILES}" == "1" ]]; then
		reasons+=("配置要求强制覆盖")
	fi
	if [[ ! -x "$script" || ! -d /usr/share/themes/Windows-10 || ! -d /usr/share/icons/Windows-10-Icons || ! -f "$profile" ]]; then
		reasons+=("尚未安装完整")
	fi
	if installed_differs "$HERE/go-undercover.sh" "$script" \
		|| installed_differs "$HERE/restore-other-desktop.sh" /usr/bin/go-undercover-restore \
		|| installed_differs "$HERE/go-undercover.svg" /usr/share/icons/go-undercover.svg \
		|| installed_differs "$HERE/go-undercover.desktop" /usr/share/applications/go-undercover.desktop \
		|| installed_differs "$HERE/Windows-10" /usr/share/themes/Windows-10 \
		|| installed_differs "$HERE/Windows-10-Icons" /usr/share/icons/Windows-10-Icons \
		|| installed_differs "$HERE/go-undercover" /usr/share/go-undercover; then
		reasons+=("仓库文件和已安装的不一致")
	fi
	if [[ -f "$py" ]] && ! grep -q "endswith('.bz')" "$py"; then
		reasons+=("面板备份不认 .tar.bz")
	fi
	if [[ -f "$script" ]] && ! grep -q -- '--repair' "$script"; then
		reasons+=("已安装的切换脚本没有修复逻辑")
	fi
	if [[ -f "$profile" ]]; then
		if ! tar -tjf "$profile" >/dev/null 2>&1; then
			reasons+=("面板备份不是 bzip2")
		elif tar -xjf "$profile" -O panel.txt 2>/dev/null | grep -q "'/root'"; then
			reasons+=("目录菜单指向 /root")
		fi
		if tar -xjf "$profile" -O desktop.txt 2>/dev/null | grep -q 'kali-undercover'; then
			reasons+=("壁纸仍指向 kali-undercover")
		fi
	fi
	if [[ ${#reasons[@]} -eq 0 ]]; then
		return 1
	fi
	COPY_REASONS="${reasons[*]}"
	return 0
}

# 没装过就直接写入。已经装过、但和仓库不一致时先问。回车更新，n 保持。
offer_copy() {
	local answer=""
	if ! files_need_copy; then
		echo "系统文件与仓库一致，跳过拷贝。"
		return 0
	fi
	if [[ "${FORCE_FILES}" == "1" || ! -x /usr/bin/go-undercover ]]; then
		echo "写入系统文件：${COPY_REASONS}"
		copy_files
		return 0
	fi
	echo "已安装的文件和仓库不一致：${COPY_REASONS}"
	if [[ -r /dev/tty && -w /dev/tty ]]; then
		printf '要更新成仓库里的这一版吗？回车更新，n 保持现在的: ' >/dev/tty
		IFS= read -r answer </dev/tty || answer=""
	else
		echo "没有终端可询问，按默认更新。"
		answer=""
	fi
	case "$answer" in
		n|N|no|NO)
			echo "保持已安装的文件。"
			;;
		*)
			copy_files
			;;
	esac
}

copy_files() {
	mkdir -p /usr/share/themes /usr/share/icons /usr/share/applications
	rsync -a --delete "$HERE/Windows-10/" /usr/share/themes/Windows-10/
	rsync -a --delete "$HERE/Windows-10-Icons/" /usr/share/icons/Windows-10-Icons/
	rsync -a --delete "$HERE/go-undercover/" /usr/share/go-undercover/
	install -m 755 "$HERE/go-undercover.sh" /usr/bin/go-undercover
	install -m 755 "$HERE/restore-other-desktop.sh" /usr/bin/go-undercover-restore
	install -m 644 "$HERE/go-undercover.svg" /usr/share/icons/go-undercover.svg
	install -m 644 "$HERE/go-undercover.desktop" /usr/share/applications/go-undercover.desktop
	find /usr/share/themes/Windows-10 /usr/share/icons/Windows-10-Icons /usr/share/go-undercover -type d -exec chmod 755 {} +
	find /usr/share/themes/Windows-10 /usr/share/icons/Windows-10-Icons /usr/share/go-undercover -type f -exec chmod 644 {} +
	chmod 755 /usr/share/go-undercover/scripts/*.py
	if command -v gtk-update-icon-cache >/dev/null 2>&1; then
		gtk-update-icon-cache -f /usr/share/icons/Windows-10-Icons >/dev/null 2>&1 || true
	fi
	if command -v update-desktop-database >/dev/null 2>&1; then
		update-desktop-database /usr/share/applications >/dev/null 2>&1 || true
	fi
	echo "系统文件已写入 /usr。"
}

# gsettings get 在新版带单引号（'Windows-10'），个别旧版不带。两边都认。
gsettings_plain() {
	local v="$1"
	v="${v#\'}"
	v="${v%\'}"
	printf '%s' "$v"
}

# lock 只说明曾经 enable 过，不代表现在的图标还是 Windows。
# 旧部署在认错桌面时会把 gsettings 重置成 Adwaita，xfconf 仍是 Windows-10。
# 没有 _XSETTINGS_SETTINGS 的机器，GTK 只读 gsettings，图标就还是 Adwaita。
appearance_matches_windows() {
	local gtk icon
	if ! command -v gsettings >/dev/null 2>&1; then
		return 0
	fi
	gtk=$(gsettings_plain "$(gsettings get org.gnome.desktop.interface gtk-theme 2>/dev/null || true)")
	icon=$(gsettings_plain "$(gsettings get org.gnome.desktop.interface icon-theme 2>/dev/null || true)")
	[[ "$gtk" == "Windows-10" && "$icon" == "Windows-10-Icons" ]]
}

refresh_windows_appearance() {
	if ! command -v gsettings >/dev/null 2>&1; then
		return 0
	fi
	gsettings set org.gnome.desktop.interface gtk-theme 'Windows-10'
	gsettings set org.gnome.desktop.interface icon-theme 'Windows-10-Icons'
	gsettings set org.gnome.desktop.interface cursor-theme 'Windows-10-Icons'
	gsettings set org.gnome.desktop.interface font-name 'Liberation Sans 11'
	# 再写一遍 xfconf，让 xfsettingsd 按 Windows 主题重新同步，而不是把 gsettings 改回去。
	if command -v xfconf-query >/dev/null 2>&1; then
		xfconf-query -c xsettings -p /Net/ThemeName -n -t string -s 'Windows-10' 2>/dev/null || true
		xfconf-query -c xsettings -p /Net/IconThemeName -n -t string -s 'Windows-10-Icons' 2>/dev/null || true
		xfconf-query -c xsettings -p /Gtk/CursorThemeName -n -t string -s 'Windows-10-Icons' 2>/dev/null || true
		xfconf-query -c xsettings -p /Gtk/FontName -n -t string -s 'Liberation Sans 11' 2>/dev/null || true
	fi
	echo "已把 gsettings / xfconf 外观对齐到 Windows-10 / Windows-10-Icons。"
}

# 旧机器上 ~/.xsession=ukui-session、~/.dmrc=Session=xfce 会让 greeter 进错桌面。
# 只在两边冲突时询问。回车才改，并先备份。没有终端时只提示，不改。
offer_fix_xsession() {
	local xs="${target_home}/.xsession" dmrc="${target_home}/.dmrc"
	local cur="" sess="" answer=""
	[[ -f "$xs" && -r "$dmrc" ]] || return 0
	cur=$(tr -d '[:space:]' <"$xs" || true)
	[[ -n "$cur" && "$cur" != "startxfce4" ]] || return 0
	sess=$(sed -n 's/^Session=//p' "$dmrc" | head -1 || true)
	case "$sess" in
		xfce|xfce4|XFCE) ;;
		*) return 0 ;;
	esac
	echo "旧的登录配置不一致：${xs} 是 ${cur}，${dmrc} 是 Session=${sess}。"
	echo "greeter 走默认会话时会进 ${cur}，桌面会突变，下一次部署也可能认错桌面。"
	if [[ ! -r /dev/tty || ! -w /dev/tty ]]; then
		echo "没有终端可询问，这次不改登录配置。需要的话执行："
		echo "  sudo -u ${target} bash ${HERE}/fix-xfce4-session.sh"
		return 0
	fi
	printf '回车改成 startxfce4 并关掉 LaunchGNOME，n 保持: ' >/dev/tty
	IFS= read -r answer </dev/tty || answer=""
	case "$answer" in
		n|N|no|NO)
			echo "保持原来的登录配置。"
			;;
		*)
			sudo -u "$target" env HOME="$target_home" USER="$target" LOGNAME="$target" \
				bash "$HERE/fix-xfce4-session.sh"
			;;
	esac
}

# 问要不要换成 Windows 桌面。回车按配置默认：换。
# 外观锁已经在时不再问。结果放在 APPLY_WINDOWS_DESKTOP，问过则 WINDOWS_DESKTOP_ASKED=1。
ask_windows_desktop() {
	local answer="" home="${1:-$HOME}"
	if [[ -f "${home}/.local/share/go-undercover/lock" ]]; then
		APPLY_WINDOWS_DESKTOP=1
		WINDOWS_DESKTOP_ASKED=1
		echo "Windows 桌面已经开着，跳过询问。"
		return 0
	fi
	if [[ "${ASK_WINDOWS_DESKTOP:-1}" != "1" ]]; then
		WINDOWS_DESKTOP_ASKED=0
		if [[ "${APPLY_THEME:-1}" == "1" ]]; then
			APPLY_WINDOWS_DESKTOP=1
		else
			APPLY_WINDOWS_DESKTOP=0
		fi
		return 0
	fi
	if [[ "${WINDOWS_DESKTOP_ASKED:-0}" == "1" ]]; then
		return 0
	fi
	if [[ -r /dev/tty && -w /dev/tty ]]; then
		printf '要换成 Windows 桌面吗？回车更换，n 保持现在的: ' >/dev/tty
		IFS= read -r answer </dev/tty || answer=""
	else
		echo "没有终端可询问，按默认换成 Windows 桌面。"
		answer=""
	fi
	WINDOWS_DESKTOP_ASKED=1
	case "$answer" in
		n|N|no|NO) APPLY_WINDOWS_DESKTOP=0 ;;
		*) APPLY_WINDOWS_DESKTOP=1 ;;
	esac
	if [[ "$APPLY_WINDOWS_DESKTOP" == "1" ]]; then
		echo "将换成 Windows 桌面。"
	else
		echo "保持现在的桌面。"
	fi
}

session_apply() {
	local state="${HOME}/${STATE_NAME}" home_dir
	home_dir=$(dirname "$state")
	mkdir -p "$home_dir"
	if [[ ! -S "/run/user/$(id -u)/bus" ]]; then
		echo "当前没有图形会话。登录 XFCE 后再运行一次 ./deploy.sh，会补上外观和快捷键。"
		return 0
	fi
	if [[ -z "${DBUS_SESSION_BUS_ADDRESS:-}" ]]; then
		export DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$(id -u)/bus"
	fi
	if [[ -z "${DISPLAY:-}" ]]; then
		export DISPLAY=:0
	fi
	bash "$HERE/restore-other-desktop.sh" --install
	if ! bash "$HERE/restore-other-desktop.sh" --xfce; then
		echo "当前不是 XFCE，不套用 Windows 主题、壁纸和快捷键。"
		# 变量全空是识别失败，不是另一个桌面。这时还原会在没有备份时把图标重置成 Adwaita。
		if [[ -n "${XDG_CURRENT_DESKTOP:-}${XDG_SESSION_DESKTOP:-}${DESKTOP_SESSION:-}" ]]; then
			bash "$HERE/restore-other-desktop.sh"
		else
			echo "桌面类型未识别，跳过外观还原，避免误重置图标主题。"
		fi
		return 0
	fi
	bash "$HERE/restore-other-desktop.sh" --remember
	if [[ "${FIX_PANEL}" == "1" && -x /usr/bin/go-undercover ]]; then
		/usr/bin/go-undercover --repair
	fi
	if [[ -z "${APPLY_WINDOWS_DESKTOP:-}" ]]; then
		ask_windows_desktop
	fi
	if [[ "${APPLY_WINDOWS_DESKTOP}" == "1" && -x /usr/bin/go-undercover ]]; then
		# 旧安装：lock 还在，但 gsettings 已被重置成 Adwaita。先对齐，再走原来的壁纸/面板路径。
		if ! appearance_matches_windows; then
			echo "外观没对齐（gsettings 不是 Windows 主题），重新套用一次。"
			refresh_windows_appearance
		fi
		if [[ -f "${HOME}/.local/share/go-undercover/lock" ]]; then
			touch "$state"
			/usr/bin/go-undercover --wallpaper
		elif [[ "${WINDOWS_DESKTOP_ASKED:-0}" != "1" && -f "$state" ]]; then
			echo "之前套用过，后来已关掉，这次不再自动打开。需要的话执行：go-undercover --enable"
		else
			/usr/bin/go-undercover --enable
			touch "$state"
			/usr/bin/go-undercover --wallpaper
			echo "已换成 Windows 桌面。"
		fi
	fi
	# 里面先写窗口键（EASY_CLICK），再按 ADD_SHORTCUTS 决定要不要快捷键。
	bash "$HERE/add-shortcuts.sh"
}

if [[ "${1:-}" == "--session" ]]; then
	session_apply
	exit 0
fi

if [[ "$(id -u)" -ne 0 ]]; then
	echo "请用 sudo 运行：" >&2
	echo "  sudo ./deploy.sh" >&2
	exit 1
fi

target="${SUDO_USER:-}"
if [[ -z "$target" || "$target" == "root" ]]; then
	echo "请从桌面用户执行：sudo ./deploy.sh" >&2
	echo "直接用 root 跑会把面板主目录写成 /root。" >&2
	exit 1
fi

install_packages
offer_copy

target_home=$(getent passwd "$target" | cut -d: -f6)
target_uid=$(id -u "$target")
if [[ ! -S "/run/user/${target_uid}/bus" ]]; then
	echo "系统文件已写好。登录 XFCE 后再执行一次 sudo ./deploy.sh，会询问要不要换成 Windows 桌面，并补上快捷键。"
	exit 0
fi

ask_windows_desktop "$target_home"
offer_fix_xsession

# sudo 不会带上桌面环境变量。从当前图形会话进程读，避免在 GNOME 里误套 XFCE 主题。
# xfce4-session 优先，避免残留的 gnome-shell 抢先命中。
# 读不到 /proc/<pid>/environ（ptrace_scope、hidepid）时按进程名、xfconf、~/.dmrc 兜底。
SESSION_DESKTOP_CURRENT=""
SESSION_DESKTOP_SESSION=""
SESSION_DESKTOP_NAME=""
SESSION_PID=""
SESSION_PROC=""
DESKTOP_EVIDENCE=""

# environ 是 NUL 分隔的。重定向放进子 shell，打不开时只返回 1，不让 set -e 中断部署。
read_proc_environ() {
	local pid="$1" ent
	[[ -n "$pid" && -r "/proc/${pid}/environ" ]] || return 1
	(
		while IFS= read -r -d '' ent || [[ -n "$ent" ]]; do
			case "$ent" in
				XDG_CURRENT_DESKTOP=*) printf 'CURRENT=%s\n' "${ent#*=}" ;;
				XDG_SESSION_DESKTOP=*) printf 'SESSION=%s\n' "${ent#*=}" ;;
				DESKTOP_SESSION=*) printf 'NAME=%s\n' "${ent#*=}" ;;
			esac
		done <"/proc/${pid}/environ"
	) 2>/dev/null || return 1
}

SESSION_CANDIDATES=(xfce4-session gnome-shell plasmashell ukui-session fluxbox startfluxbox xfwm4)
for proc in "${SESSION_CANDIDATES[@]}"; do
	pid=$(pgrep -u "$target_uid" -x "$proc" 2>/dev/null | head -1 || true)
	[[ -n "$pid" ]] || continue
	SESSION_PID="$pid"
	SESSION_PROC="$proc"
	break
done

env_lines=()
if [[ -n "$SESSION_PID" ]]; then
	mapfile -t env_lines < <(read_proc_environ "$SESSION_PID" || true)
	if [[ ${#env_lines[@]} -gt 0 ]]; then
		for line in "${env_lines[@]}"; do
			case "$line" in
				CURRENT=*) SESSION_DESKTOP_CURRENT="${line#CURRENT=}" ;;
				SESSION=*) SESSION_DESKTOP_SESSION="${line#SESSION=}" ;;
				NAME=*) SESSION_DESKTOP_NAME="${line#NAME=}" ;;
			esac
		done
	fi
	DESKTOP_EVIDENCE="进程 ${SESSION_PROC}(pid ${SESSION_PID})"
fi

# environ 三个变量全空时按进程名兜底。新版能读到变量时不会走到这里。
if [[ -z "$SESSION_DESKTOP_CURRENT$SESSION_DESKTOP_SESSION$SESSION_DESKTOP_NAME" ]]; then
	case "$SESSION_PROC" in
		xfce4-session|xfwm4|startxfce4)
			SESSION_DESKTOP_CURRENT=XFCE
			SESSION_DESKTOP_SESSION=xfce
			SESSION_DESKTOP_NAME=xfce
			DESKTOP_EVIDENCE="${DESKTOP_EVIDENCE:-进程 ${SESSION_PROC}}（environ 不可读，按进程名兜底）"
			;;
		gnome-shell)
			SESSION_DESKTOP_CURRENT=GNOME
			DESKTOP_EVIDENCE="${DESKTOP_EVIDENCE}（environ 不可读，按进程名兜底）"
			;;
		ukui-session)
			SESSION_DESKTOP_CURRENT=UKUI
			DESKTOP_EVIDENCE="${DESKTOP_EVIDENCE}（environ 不可读，按进程名兜底）"
			;;
		fluxbox|startfluxbox)
			SESSION_DESKTOP_NAME=fluxbox
			DESKTOP_EVIDENCE="${DESKTOP_EVIDENCE}（environ 不可读，按进程名兜底）"
			;;
	esac
fi

# 桌面用户能查到 xsettings，说明当前会话是 XFCE。只在上面都没认出桌面时用。
if [[ -z "$SESSION_DESKTOP_CURRENT" ]] && command -v xfconf-query >/dev/null 2>&1; then
	if sudo -u "$target" env \
		DISPLAY="${DISPLAY:-:0}" \
		XDG_RUNTIME_DIR="/run/user/${target_uid}" \
		DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/${target_uid}/bus" \
		xfconf-query -c xsettings -p /Net/ThemeName >/dev/null 2>&1; then
		SESSION_DESKTOP_CURRENT=XFCE
		SESSION_DESKTOP_SESSION="${SESSION_DESKTOP_SESSION:-xfce}"
		SESSION_DESKTOP_NAME="${SESSION_DESKTOP_NAME:-xfce}"
		DESKTOP_EVIDENCE="${DESKTOP_EVIDENCE:-无} + xfconf-query 可用"
	fi
fi

# 最后看 ~/.dmrc。旧 greeter 有时不设这三个变量，但 Session=xfce 已经写上。
if [[ -z "$SESSION_DESKTOP_CURRENT" && -r "${target_home}/.dmrc" ]]; then
	dmrc_session=$(sed -n 's/^Session=//p' "${target_home}/.dmrc" 2>/dev/null | head -1 || true)
	case "$dmrc_session" in
		xfce|xfce4|XFCE)
			SESSION_DESKTOP_CURRENT=XFCE
			SESSION_DESKTOP_SESSION="${SESSION_DESKTOP_SESSION:-xfce}"
			SESSION_DESKTOP_NAME="${SESSION_DESKTOP_NAME:-xfce}"
			DESKTOP_EVIDENCE="${DESKTOP_EVIDENCE:-无} + ~/.dmrc Session=${dmrc_session}"
			;;
	esac
fi

echo "会话识别：${DESKTOP_EVIDENCE:-没有找到图形会话进程}；XDG_CURRENT_DESKTOP=${SESSION_DESKTOP_CURRENT:-<空>} XDG_SESSION_DESKTOP=${SESSION_DESKTOP_SESSION:-<空>} DESKTOP_SESSION=${SESSION_DESKTOP_NAME:-<空>}"

# 三个变量仍全空时不要传空值。空值会让 --xfce 失败，并可能把图标重置掉。
if [[ -z "$SESSION_DESKTOP_CURRENT$SESSION_DESKTOP_SESSION$SESSION_DESKTOP_NAME" ]]; then
	echo "拿不到桌面类型，跳过会话内套用。系统文件已写好；登录 XFCE 后再执行一次 sudo ./deploy.sh。"
	exit 0
fi

sudo -u "$target" env \
	HOME="$target_home" \
	USER="$target" \
	LOGNAME="$target" \
	DISPLAY="${DISPLAY:-:0}" \
	XAUTHORITY="${target_home}/.Xauthority" \
	XDG_RUNTIME_DIR="/run/user/${target_uid}" \
	DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/${target_uid}/bus" \
	XDG_CURRENT_DESKTOP="$SESSION_DESKTOP_CURRENT" \
	XDG_SESSION_DESKTOP="$SESSION_DESKTOP_SESSION" \
	DESKTOP_SESSION="$SESSION_DESKTOP_NAME" \
	APPLY_WINDOWS_DESKTOP="$APPLY_WINDOWS_DESKTOP" \
	WINDOWS_DESKTOP_ASKED="$WINDOWS_DESKTOP_ASKED" \
	bash "$HERE/deploy.sh" --session

echo "部署完成。"
