#!/bin/sh

if [ "$(id -u)" -eq 0 ]; then
	echo "请用桌面用户运行，不要用 root，也不要 sudo go-undercover。" >&2
	echo "面板里目录菜单的主目录会写成当前用户的家目录。用 root 会写成 /root。" >&2
	exit 1
fi

DIR=~/.local/share/go-undercover/
SHARE_DIR=/usr/share/go-undercover/
CONF_FILES=$SHARE_DIR/config/
XFCE4_PANEL_PROFILES=$SHARE_DIR/scripts/xfce4-desktop-profiles.py
GO_UNDERCOVER_PANEL_PROFILE=$SHARE_DIR/go-undercover-panel-profile.tar.bz
USER_PANEL_PROFILE=$DIR/user-panel-profile.tar.bz

mkdir -p $DIR

WALLPAPER=/usr/share/go-undercover/backgrounds/Windows-10.jpg

# Windows 外观只在 XFCE 上套。其他桌面把被写进 GNOME 的图标和字体改回去。
# 新版环境变量是 XFCE。旧版可能只设 DESKTOP_SESSION=xfce，或写成 ubuntu:XFCE。
# 三个变量都空时才看进程：sudo 旧逻辑没把变量传进来，或发行版根本不设。
desktop_is_xfce() {
	desk="${XDG_CURRENT_DESKTOP:-}:${XDG_SESSION_DESKTOP:-}:${DESKTOP_SESSION:-}"
	# 有的发行版写成 XFCE，有的写成 Xfce。先折成小写再认。
	desk=$(printf '%s' "$desk" | tr '[:upper:]' '[:lower:]')
	case "$desk" in
		*xfce*) return 0 ;;
	esac
	case "$desk" in
		:::) ;;
		*) return 1 ;;
	esac
	command -v pgrep >/dev/null 2>&1 || return 1
	uid=$(id -u)
	if pgrep -u "$uid" -x xfce4-session >/dev/null 2>&1; then
		return 0
	fi
	if pgrep -u "$uid" -x xfwm4 >/dev/null 2>&1 \
		&& ! pgrep -u "$uid" -x gnome-shell >/dev/null 2>&1 \
		&& ! pgrep -u "$uid" -x plasmashell >/dev/null 2>&1 \
		&& ! pgrep -u "$uid" -x ukui-session >/dev/null 2>&1; then
		return 0
	fi
	return 1
}

# 旧安装的 lock 还在，但 gsettings 可能已被重置成 Adwaita。
# xfconf 已是 Windows-10 时，xfsettingsd 不会因为原值没变而再同步一次。
sync_windows_gsettings() {
	command -v gsettings >/dev/null 2>&1 || return 0
	gtk=$(gsettings get org.gnome.desktop.interface gtk-theme 2>/dev/null || true)
	icon=$(gsettings get org.gnome.desktop.interface icon-theme 2>/dev/null || true)
	gtk=$(printf '%s' "$gtk" | sed "s/^'//;s/'\$//")
	icon=$(printf '%s' "$icon" | sed "s/^'//;s/'\$//")
	if [ "$gtk" = "Windows-10" ] && [ "$icon" = "Windows-10-Icons" ]; then
		return 0
	fi
	echo "gsettings 还是 ${gtk:-空}/${icon:-空}，对齐到 Windows-10 / Windows-10-Icons。"
	gsettings set org.gnome.desktop.interface gtk-theme 'Windows-10' || true
	gsettings set org.gnome.desktop.interface icon-theme 'Windows-10-Icons' || true
	gsettings set org.gnome.desktop.interface cursor-theme 'Windows-10-Icons' || true
	gsettings set org.gnome.desktop.interface font-name 'Liberation Sans 11' || true
	if command -v xfconf-query >/dev/null 2>&1; then
		xfconf-query -c xsettings -p /Net/ThemeName -n -t string -s 'Windows-10' 2>/dev/null || true
		xfconf-query -c xsettings -p /Net/IconThemeName -n -t string -s 'Windows-10-Icons' 2>/dev/null || true
		xfconf-query -c xsettings -p /Gtk/CursorThemeName -n -t string -s 'Windows-10-Icons' 2>/dev/null || true
		xfconf-query -c xsettings -p /Gtk/FontName -n -t string -s 'Liberation Sans 11' 2>/dev/null || true
	fi
}

other_desktop_script() {
	here=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
	if [ -x /usr/bin/go-undercover-restore ]; then
		echo /usr/bin/go-undercover-restore
	elif [ -x "$HOME/.local/bin/go-undercover-restore" ]; then
		echo "$HOME/.local/bin/go-undercover-restore"
	elif [ -f "$here/restore-other-desktop.sh" ]; then
		echo "$here/restore-other-desktop.sh"
	fi
}

remember_other_desktop() {
	script=$(other_desktop_script)
	[ -n "$script" ] || return 0
	bash "$script" --remember
}

set_xconf_settings() {
	xfconf-query -c xsettings -p /Net/ThemeName -n -t string -s "$GTK_THEME"
	xfconf-query -c xfwm4 -p /general/theme -n -t string -s "$WM_THEME"
	xfconf-query -c xfwm4 -p /general/button_layout -n -t string -s "$WM_BUTTON_LAYOUT"
	xfconf-query -c xsettings -p /Net/IconThemeName -n -t string -s "$ICON_THEME"
	xfconf-query -c xsettings -p /Gtk/CursorThemeName -n -t string -s "$CURSOR_THEME"
	xfconf-query -c xsettings -p /Gtk/FontName -n -t string -s "$FONT"
}

enable_undercover() {
	cat <<-EOF > $DIR/lock
		GTK_THEME="$(xfconf-query -c xsettings -p /Net/ThemeName 2> /dev/null)"
		WM_THEME="$(xfconf-query -c xfwm4 -p /general/theme 2> /dev/null)"
		WM_BUTTON_LAYOUT="$(xfconf-query -c xfwm4 -p /general/button_layout 2> /dev/null)"
		ICON_THEME="$(xfconf-query -c xsettings -p /Net/IconThemeName 2> /dev/null)"
		CURSOR_THEME="$(xfconf-query -c xsettings -p /Gtk/CursorThemeName 2> /dev/null)"
		FONT="$(xfconf-query -c xsettings -p /Gtk/FontName 2> /dev/null)"
	EOF
	GTK_THEME='Windows-10'
	WM_THEME='Windows-10'
	WM_BUTTON_LAYOUT='|HMC'
	ICON_THEME='Windows-10-Icons'
	CURSOR_THEME='Windows-10-Icons'
	FONT='Liberation Sans 11'
	remember_other_desktop
	set_xconf_settings
	sync_windows_gsettings
	$XFCE4_PANEL_PROFILES save $USER_PANEL_PROFILE
	$XFCE4_PANEL_PROFILES load $GO_UNDERCOVER_PANEL_PROFILE
	(cd $CONF_FILES && \
		find . -type f -exec sh -c \
			'[ -f ~/.config/"$1" ] && mv ~/.config/"$1" ~/.config/"${1}.undercover"' _ {} \;)
	cp -r $CONF_FILES/* ~/.config/
	apply_windows_wallpaper
	[ -f ~/.face ] && mv ~/.face ~/.face.undercover
	# 不改 bashrc/zshrc 的提示符。假的 C:\ 提示符会盖掉 conda 写上的环境名。
	repair_session
}

disable_undercover() {
	. $DIR/lock
	set_xconf_settings
	$XFCE4_PANEL_PROFILES load $USER_PANEL_PROFILE
	(cd $CONF_FILES && \
		find . -type f -exec rm ~/.config/{} \;)
	find ~/.config -name '*.undercover' -exec sh -c \
		'mv "$1" "$(echo $1 | sed 's/.undercover//')"' _ {} \;
	[ -f ~/.face.undercover ] && mv ~/.face.undercover ~/.face
	rm $DIR/lock
	sed -i -e '/: undercover/d' ~/.bashrc ~/.zshrc
	# xfsettingsd 会把刚写回的 XFCE 外观再送进 gsettings。留下标记，下次登录 GNOME 时按备份写回。
	mkdir -p "$DIR"
	: > "$DIR/gnome-appearance.pending"
}

# 不切换主题。关掉自动隐藏，把目录菜单主目录写成当前用户的家目录，
# 把仍指向 kali-undercover 的壁纸改到本工具自带的图。
repair_session() {
	if ! command -v xfconf-query >/dev/null 2>&1; then
		echo "没有 xfconf-query，跳过面板检查"
		return 0
	fi
	changed=0
	panels=$(xfconf-query -c xfce4-panel -l 2>/dev/null \
		| sed -n 's|^/panels/\(panel-[0-9][0-9]*\)/.*|\1|p' | sort -u)
	for p in $panels; do
		cur=$(xfconf-query -c xfce4-panel -p "/panels/$p/autohide-behavior" 2>/dev/null || true)
		if [ "$cur" != "0" ]; then
			xfconf-query -c xfce4-panel -p "/panels/$p/autohide-behavior" -n -t uint -s 0
			echo "已关闭面板 $p 的自动隐藏"
			changed=1
		fi
	done
	# 早上那版把目录菜单主目录写成了 /root。这里一律写成当前用户的家目录。
	panel_list=$(xfconf-query -c xfce4-panel -l -v 2>/dev/null || true)
	while read -r prop val; do
		[ -n "$prop" ] || continue
		case "$prop" in
			/plugins/plugin-*) ;;
			*) continue ;;
		esac
		[ "$val" = "directorymenu" ] || continue
		plug=${prop#/plugins/}
		base=$(xfconf-query -c xfce4-panel -p "/plugins/$plug/base-directory" 2>/dev/null || true)
		if [ "$base" != "$HOME" ]; then
			xfconf-query -c xfce4-panel -p "/plugins/$plug/base-directory" -n -t string -s "$HOME"
			echo "目录菜单主目录：$HOME"
			changed=1
		fi
	done <<EOF
$panel_list
EOF
	# 插件名没列出来时，仍把值为 /root 的起始文件夹改掉。
	base_list=$(xfconf-query -c xfce4-panel -l 2>/dev/null | grep '/base-directory$' || true)
	while read -r prop; do
		[ -n "$prop" ] || continue
		base=$(xfconf-query -c xfce4-panel -p "$prop" 2>/dev/null || true)
		if [ "$base" = "/root" ]; then
			xfconf-query -c xfce4-panel -p "$prop" -n -t string -s "$HOME"
			echo "目录菜单主目录：$HOME"
			changed=1
		fi
	done <<EOF
$base_list
EOF
	if [ "$changed" = 0 ]; then
		echo "已正确  面板"
	fi
}

# 当前接上的屏幕、每个工作区的壁纸已经是 Windows-10.jpg 时返回 0。
wallpaper_matches() {
	monitors=$(xrandr --query 2>/dev/null | awk '/ connected/{print $1}')
	ws=$(xfconf-query -c xfwm4 -p /general/workspace_count 2>/dev/null || echo 1)
	case "$ws" in
		''|*[!0-9]*) ws=1 ;;
	esac
	[ "$ws" -ge 1 ] || ws=1
	names=$monitors
	[ -n "$names" ] || names=0
	n=0
	for mon in $names; do
		targets=$mon
		if [ -n "$monitors" ]; then
			targets="$mon $n"
			n=$((n + 1))
		fi
		for name in $targets; do
			i=0
			while [ "$i" -lt "$ws" ]; do
				cur=$(xfconf-query -c xfce4-desktop -p "/backdrop/screen0/monitor${name}/workspace${i}/last-image" 2>/dev/null || true)
				[ "$cur" = "$WALLPAPER" ] || return 1
				i=$((i + 1))
			done
			cur=$(xfconf-query -c xfce4-desktop -p "/backdrop/screen0/monitor${name}/last-image" 2>/dev/null || true)
			[ "$cur" = "$WALLPAPER" ] || return 1
		done
	done
	return 0
}

# 把当前接上的每块屏幕、每个工作区都换成 Windows-10.jpg。
# 屏幕名来自这台机器的 xrandr，不写死某一台的接口。
# XFCE 4.20 用 monitorHDMI-1、monitorDisplayPort-0 这种名字。
# 更老的 XFCE 用 monitor0、monitor1。两种都写。
set_wallpaper_monitor() {
	base="/backdrop/screen0/monitor$1"
	i=0
	while [ "$i" -lt "$ws" ]; do
		xfconf-query -c xfce4-desktop -p "$base/workspace$i/last-image" -n -t string -s "$WALLPAPER"
		xfconf-query -c xfce4-desktop -p "$base/workspace$i/image-style" -n -t int -s 5
		i=$((i + 1))
	done
	xfconf-query -c xfce4-desktop -p "$base/last-image" -n -t string -s "$WALLPAPER"
	xfconf-query -c xfce4-desktop -p "$base/last-single-image" -n -t string -s "$WALLPAPER"
	xfconf-query -c xfce4-desktop -p "$base/image-path" -n -t string -s "$WALLPAPER"
	xfconf-query -c xfce4-desktop -p "$base/image-style" -n -t int -s 5
	xfconf-query -c xfce4-desktop -p "$base/image-show" -n -t bool -s true
}

apply_windows_wallpaper() {
	monitors="" ws="" i="" mon="" n=""
	if [ ! -f "$WALLPAPER" ]; then
		echo "没有壁纸：$WALLPAPER"
		return 0
	fi
	if ! command -v xfconf-query >/dev/null 2>&1; then
		echo "没有 xfconf-query，跳过壁纸"
		return 0
	fi
	if wallpaper_matches; then
		echo "已正确  壁纸 ${WALLPAPER}"
		return 0
	fi
	monitors=$(xrandr --query 2>/dev/null | awk '/ connected/{print $1}')
	ws=$(xfconf-query -c xfwm4 -p /general/workspace_count 2>/dev/null || echo 1)
	case "$ws" in
		''|*[!0-9]*) ws=1 ;;
	esac
	[ "$ws" -ge 1 ] || ws=1
	if [ -z "$monitors" ]; then
		set_wallpaper_monitor 0
		echo "壁纸：没有查到屏幕，已写 monitor0 -> $WALLPAPER"
	else
		n=0
		for mon in $monitors; do
			set_wallpaper_monitor "$mon"
			set_wallpaper_monitor "$n"
			n=$((n + 1))
		done
		echo "壁纸：当前屏幕 ${monitors}，共 ${ws} 个工作区 -> $WALLPAPER"
	fi
	if command -v xfdesktop >/dev/null 2>&1; then
		xfdesktop --reload >/dev/null 2>&1 || true
	fi
}

usage() {
	echo "用法: go-undercover [--enable|--disable|--repair]" >&2
	echo "  不带参数    在 Windows 外观和原来的外观之间切换" >&2
	echo "  --enable    打开 Windows 外观；已经打开时只检查面板" >&2
	echo "  --disable   恢复打开前的外观" >&2
	echo "  --repair    只检查自动隐藏和目录菜单" >&2
	echo "  --refresh   只把 gsettings 对齐到 Windows 主题，不重载面板" >&2
	echo "  --wallpaper 把壁纸换成 Windows-10.jpg" >&2
}

if ! desktop_is_xfce; then
	echo "当前不是 XFCE。Windows 外观只在 XFCE 上使用。"
	script=$(other_desktop_script)
	if [ -n "$script" ]; then
		bash "$script"
	fi
	exit 0
fi

case "${1:-}" in
	--wallpaper)
		apply_windows_wallpaper
		;;
	--refresh)
		sync_windows_gsettings
		;;
	--enable)
		if [ -f "$DIR/lock" ]; then
			echo "已经是 Windows 外观，检查面板、壁纸和图标主题。"
			repair_session
			sync_windows_gsettings
			apply_windows_wallpaper
		else
			killall xfce4-notifyd 2>/dev/null || true
			enable_undercover
		fi
		;;
	--disable)
		if [ -f "$DIR/lock" ]; then
			killall xfce4-notifyd 2>/dev/null || true
			disable_undercover
			sleep 1
			notify-send -i dialog-information 'Desktop settings restored' 2>/dev/null || true
		else
			echo "当前不是 Windows 外观。"
		fi
		;;
	--repair)
		repair_session
		;;
	"")
		if [ -f "$DIR/lock" ]; then
			killall xfce4-notifyd 2>/dev/null || true
			disable_undercover
			sleep 1
			notify-send -i dialog-information 'Desktop settings restored' 2>/dev/null || true
		else
			killall xfce4-notifyd 2>/dev/null || true
			enable_undercover
		fi
		;;
	*)
		usage
		exit 1
		;;
esac
