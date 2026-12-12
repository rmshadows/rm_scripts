#!/bin/sh
# managed-by-go-undercover
# toggle  最大化与原来的大小切换
# min     最小化
# left/right/up/down  左半、右半、上半、下半屏
# 部署：Win+上 toggle，Win+下 min，Win+Shift+方向键贴边。
set -u

action=${1:-}
wid=$(xprop -root _NET_ACTIVE_WINDOW 2>/dev/null | sed -n 's/.*# \(0x[0-9a-fA-F]*\).*/\1/p')
case "$wid" in
	""|0x0|0x00000000) exit 0 ;;
esac

is_max() {
	xprop -id "$wid" _NET_WM_STATE 2>/dev/null | grep -q MAXIMIZED
}

unmax() {
	i=0
	while [ "$i" -lt 20 ]; do
		wmctrl -i -r "$wid" -b remove,maximized_vert
		wmctrl -i -r "$wid" -b remove,maximized_horz
		wmctrl -i -r "$wid" -b remove,fullscreen
		if ! is_max; then
			return 0
		fi
		sleep 0.05
		i=$((i + 1))
	done
}

workarea() {
	wmctrl -d | awk '
		$2 == "*" {
			for (i = 1; i <= NF; i++) {
				if ($i == "WA:") {
					split($(i + 1), p, ",")
					split($(i + 2), s, "x")
					printf "%s %s %s %s\n", p[1], p[2], s[1], s[2]
					exit
				}
			}
		}
	'
}

place() {
	unmax
	wmctrl -i -r "$wid" -e "0,$1,$2,$3,$4"
}

case "$action" in
	toggle)
		wmctrl -i -r "$wid" -b remove,hidden
		if is_max; then
			unmax
		else
			wmctrl -i -r "$wid" -b add,maximized_vert,maximized_horz
		fi
		;;
	min)
		wmctrl -i -r "$wid" -b add,hidden
		;;
	left|right|up|down)
		set -- $(workarea)
		[ "$#" -eq 4 ] || exit 1
		wa_x=$1
		wa_y=$2
		wa_w=$3
		wa_h=$4
		half_w=$((wa_w / 2))
		half_h=$((wa_h / 2))
		case "$action" in
			left) place "$wa_x" "$wa_y" "$half_w" "$wa_h" ;;
			right) place $((wa_x + half_w)) "$wa_y" $((wa_w - half_w)) "$wa_h" ;;
			up) place "$wa_x" "$wa_y" "$wa_w" "$half_h" ;;
			down) place "$wa_x" $((wa_y + half_h)) "$wa_w" $((wa_h - half_h)) ;;
		esac
		;;
	*)
		echo "用法: $0 toggle|min|left|right|up|down" >&2
		exit 1
		;;
esac
