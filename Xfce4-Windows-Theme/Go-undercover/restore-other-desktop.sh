#!/bin/bash
# Windows 外观只留在 XFCE。部署要留两份备份，不能混用：
#   lock                         XFCE 自己的 xfconf（主题、图标、字体、光标、按钮）。只给 XFCE 关闭伪装时写回。
#   other-desktop.tsv            其他桌面的 gsettings。只能在非 XFCE 上记。
# xfsettingsd 会把下面这些键从 XFCE 写进 GNOME，换桌面后还在。
# 文字缩放和窗口缩放不在它的同步表里，但 GNOME 上要单独记住，否则 1.25 还原不回去。
# XFCE 里的 gsettings 已经被 xfsettingsd 换成 XFCE 的样子，不能当作 GNOME 的原样。
#
#   ./restore-other-desktop.sh            非 XFCE：还原；XFCE：什么都不改
#   ./restore-other-desktop.sh --remember 只在非 XFCE 上记住；XFCE 上不覆盖已有记录
#   ./restore-other-desktop.sh --install  写入其他桌面的自动启动
#   ./restore-other-desktop.sh --xfce     是 XFCE 则退出码 0，否则 1
#   ./restore-other-desktop.sh --mark     XFCE 登录时做标记，下次其他桌面按备份写回
set -u

BACKUP="${HOME}/.local/share/go-undercover/other-desktop.tsv"
PENDING="${HOME}/.local/share/go-undercover/gnome-appearance.pending"
AUTOSTART="${HOME}/.config/autostart/go-undercover-restore.desktop"
MARK_AUTOSTART="${HOME}/.config/autostart/go-undercover-mark.desktop"

desktop_string() {
	printf '%s:%s:%s' \
		"${XDG_CURRENT_DESKTOP:-}" \
		"${XDG_SESSION_DESKTOP:-}" \
		"${DESKTOP_SESSION:-}"
}

desktop_is_xfce() {
	local desk uid
	desk="$(desktop_string)"
	# 新版通常是 XFCE；旧版可能只有 DESKTOP_SESSION=xfce，或写成 ubuntu:XFCE / Xfce / X-XFCE。
	desk="$(printf '%s' "$desk" | tr '[:upper:]' '[:lower:]')"
	case "$desk" in
		*xfce*) return 0 ;;
	esac
	# 三个变量都空才根据进程猜。已经写明是别的桌面时不再猜。
	case "$desk" in
		:::) ;;
		*) return 1 ;;
	esac
	command -v pgrep >/dev/null 2>&1 || return 1
	uid="$(id -u)"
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

gs_get() {
	gsettings get "$1" "$2" 2>/dev/null || true
}

looks_like_windows() {
	local theme icon
	theme=$(gs_get org.gnome.desktop.interface gtk-theme)
	icon=$(gs_get org.gnome.desktop.interface icon-theme)
	[[ "$theme" == "'Windows-10'" && "$icon" == "'Windows-10-Icons'" ]]
}

write_backup() {
	local tmp
	mkdir -p "$(dirname "$BACKUP")"
	tmp=$(mktemp)
	cat >"$tmp"
	mv "$tmp" "$BACKUP"
}

# 左列是 xfsettingsd 会写的键。最后两项缩放是 GNOME 自己的，同步表里没有。
other_desktop_keys() {
	cat <<'EOF'
org.gnome.desktop.interface gtk-theme
org.gnome.desktop.interface icon-theme
org.gnome.desktop.interface font-name
org.gnome.desktop.interface cursor-theme
org.gnome.desktop.interface cursor-size
org.gnome.desktop.interface gtk-key-theme
org.gnome.desktop.interface cursor-blink
org.gnome.desktop.interface cursor-blink-time
org.gnome.desktop.interface cursor-blink-timeout
org.gnome.desktop.interface gtk-im-module
org.gnome.desktop.interface enable-animations
org.gnome.desktop.interface gtk-enable-primary-paste
org.gnome.desktop.interface overlay-scrolling
org.gnome.desktop.interface font-antialiasing
org.gnome.desktop.interface font-hinting
org.gnome.desktop.interface font-rgba-order
org.gnome.desktop.interface text-scaling-factor
org.gnome.desktop.interface scaling-factor
org.gnome.desktop.peripherals.mouse double-click
org.gnome.desktop.peripherals.mouse drag-threshold
org.gnome.desktop.sound theme-name
org.gnome.desktop.sound event-sounds
org.gnome.desktop.sound input-feedback-sounds
org.gnome.desktop.privacy recent-files-max-age
org.gnome.desktop.privacy remember-recent-files
org.gnome.desktop.wm.preferences button-layout
org.gnome.desktop.wm.preferences action-double-click-titlebar
org.gnome.desktop.wm.preferences action-middle-click-titlebar
org.gnome.desktop.wm.preferences action-right-click-titlebar
org.gnome.desktop.a11y always-show-text-caret
EOF
}

remember_current() {
	local icon schema key value
	if looks_like_windows; then
		return 0
	fi
	if ! command -v gsettings >/dev/null 2>&1; then
		return 0
	fi
	icon=$(gs_get org.gnome.desktop.interface icon-theme)
	icon="${icon//\'/}"
	if [[ -n "$icon" ]] && [[ ! -d "/usr/share/icons/${icon}" && ! -d "${HOME}/.local/share/icons/${icon}" && ! -d "${HOME}/.icons/${icon}" ]]; then
		echo "当前图标主题不存在，不覆盖已记住的外观。" >&2
		return 0
	fi
	{
		while read -r schema key; do
			[[ -n "${schema:-}" && "$schema" != \#* ]] || continue
			value=$(gs_get "$schema" "$key")
			[[ -n "$value" ]] || continue
			printf '%s\t%s\t%s\n' "$schema" "$key" "$value"
		done < <(other_desktop_keys)
	} | write_backup
	echo "已记住这个桌面原来的外观。"
}

# 没有记下 GNOME 的原样时，只把 xfsettingsd 改过的主题项回到系统默认。
# 不改 text-scaling-factor：默认是 1.0，用户的 1.25 不在这张表里，不能顺手清掉。
reset_synced_defaults() {
	local button
	gsettings reset org.gnome.desktop.interface gtk-theme
	gsettings reset org.gnome.desktop.interface icon-theme
	gsettings reset org.gnome.desktop.interface font-name
	gsettings reset org.gnome.desktop.interface cursor-theme
	button=$(gs_get org.gnome.desktop.wm.preferences button-layout)
	if [[ "$button" == "':minimize,maximize,close'" ]]; then
		gsettings reset org.gnome.desktop.wm.preferences button-layout
	fi
	echo "没有这份桌面的外观记录。主题和图标已回到系统默认，文字缩放没有改。"
}

apply_backup() {
	local schema key value
	[[ -f "$BACKUP" ]] || return 1
	while IFS=$'\t' read -r schema key value; do
		[[ -n "${schema:-}" && "$schema" != \#* ]] || continue
		if [[ "$value" == "RESET" ]]; then
			gsettings reset "$schema" "$key"
			echo "已恢复默认  ${key}"
			continue
		fi
		[[ -n "$value" ]] || continue
		case "$value" in
			uint32\ *|int32\ *|uint16\ *|int16\ *) value="${value#* }" ;;
		esac
		gsettings set "$schema" "$key" "$value"
		echo "已恢复  ${key}=${value}"
	done <"$BACKUP"
}

restore_exec_path() {
	local exec_path
	mkdir -p "$(dirname "$AUTOSTART")" "${HOME}/.local/bin" "$(dirname "$PENDING")"
	if [[ -x /usr/bin/go-undercover-restore ]]; then
		exec_path=/usr/bin/go-undercover-restore
	else
		exec_path="${HOME}/.local/bin/go-undercover-restore"
		if [[ "$(readlink -f "$0")" != "$(readlink -f "$exec_path")" ]]; then
			install -m 755 "$0" "$exec_path"
		fi
	fi
	printf '%s' "$exec_path"
}

install_autostart() {
	local exec_path
	exec_path=$(restore_exec_path)
	cat >"$AUTOSTART" <<EOF
[Desktop Entry]
Type=Application
Version=1.0
Name=恢复非 XFCE 桌面外观
Comment=Windows 主题只留在 XFCE
Exec=${exec_path}
NotShowIn=XFCE;
X-GNOME-Autostart-enabled=true
NoDisplay=true
EOF
	cat >"$MARK_AUTOSTART" <<EOF
[Desktop Entry]
Type=Application
Version=1.0
Name=标记 XFCE 改过共享外观
Comment=下次登录其他桌面时按备份写回
Exec=${exec_path} --mark
OnlyShowIn=XFCE;
NoDisplay=true
EOF
	echo "已安装自动恢复：${AUTOSTART}"
	echo "已安装 XFCE 标记：${MARK_AUTOSTART}"
}

mark_pending() {
	mkdir -p "$(dirname "$PENDING")"
	: >"$PENDING"
}

cmd_restore() {
	if desktop_is_xfce; then
		return 0
	fi
	# 认不出桌面时不要重置。旧部署在这里把没有备份的图标改回了 Adwaita。
	if [[ -z "${XDG_CURRENT_DESKTOP:-}${XDG_SESSION_DESKTOP:-}${DESKTOP_SESSION:-}" ]]; then
		echo "桌面类型未识别，跳过外观还原。"
		return 0
	fi
	if ! command -v gsettings >/dev/null 2>&1; then
		echo "没有 gsettings，跳过外观恢复。"
		return 0
	fi
	if [[ -f "$PENDING" ]] || looks_like_windows; then
		if [[ -f "$BACKUP" ]]; then
			apply_backup
			echo "已把这个桌面的外观改回记下的备份。"
		else
			reset_synced_defaults
		fi
		rm -f "$PENDING"
		return 0
	fi
	remember_current
	echo "这个桌面不是从 XFCE 带出来的外观，保持现状。"
}

main() {
	case "${1:-}" in
		--xfce)
			desktop_is_xfce
			;;
		--remember)
			if desktop_is_xfce; then
				if [[ -f "$BACKUP" ]]; then
					echo "已有其他桌面的外观记录，XFCE 上不覆盖。"
				else
					echo "当前是 XFCE，记下来的会是 XFCE 的主题，不是 GNOME 的，先不记。"
				fi
				exit 0
			fi
			remember_current
			;;
		--install)
			install_autostart
			;;
		--mark)
			mark_pending
			;;
		-h|--help)
			sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'
			;;
		"")
			cmd_restore
			;;
		*)
			echo "未知参数: $1" >&2
			exit 1
			;;
	esac
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
	main "$@"
fi
