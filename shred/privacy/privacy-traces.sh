#!/usr/bin/env bash
# 直接清办公、打印、登录、命令和设备插拔痕迹。不打开 BleachBit。
# 没有保密虚拟机、文件只能在本机处理时，这就是底线做法：处理完跑这份脚本。
#
# 第一页是文件、文档留下的痕迹：
#   系统/编辑器最近文档、回收站、缩略图
#   WPS / LibreOffice / Typora 的备份和最近名单（云文档、模板不动）
#   Cursor、Trae、VS Code、JetBrains 的本地历史副本
#   百度网盘的最近文件记录（已下载的文件不动）
#   GNOME 文件名索引（tracker / localsearch）。清掉后搜索会重建
#   打印机队列和 CUPS 日志（要 root）
#
# 第二页是登录、命令和设备插拔记录：
#   bash / zsh / fish / less 的命令记录
#   SSH 连过的主机（known_hosts）。私钥和 authorized_keys 不动
#   成功登录、失败登录、最后一次登录（要 root，只清当前用户）
#   USB 插拔、磁盘挂载、当前内核缓冲、开机日志里的设备记录（要 root）
# 命令记录只有在文件里真有逐条时间时才能按天。没有时间的，选了日期也不会整份删。
# 设备插拔写在 systemd 日志里，日志不能按条删。清插拔会清掉系统日志。
#
# 第三页是交给下一位同事时还会留下的个人痕迹，默认都不勾：
#   vim、wget、最近访问位置、剪贴板、系统已存密码
#   Chrome / Firefox 的浏览和登录痕迹（Chrome 书签文件不动）
#   微信、Telegram、QQ、Thunderbird、Evolution 的聊天或邮件本体
# 文件管理器的最近访问位置里会有 U 盘卷名和手机型号。没有虚拟机时这一项也要看。
#
# 用法:
#   sudo ./privacy-traces.sh                 # 交互：先列出，再勾选，再问怎么删
#   sudo ./privacy-traces.sh --check         # 只看，不删
#   sudo ./privacy-traces.sh --shred         # 预先选中「先覆盖再删除」，默认 30 遍
#   sudo ./privacy-traces.sh --shred --passes 30
#   ./privacy-traces.sh                      # 没有 sudo 也能跑，但只能清当前用户，功能受限
#   sudo ./privacy-traces.sh --open 路径     # 用文件管理器打开这个路径
#   ./privacy-traces.sh --undo               # 去掉以前塞进 BleachBit 的清洁器，不删痕迹
#
# 最近文件名是改配置，不覆盖文件。粉碎只作用于要删掉的那些内容。
set -u

CLEANER_NAME="systweak-privacy.xml"
MODE=""
SCOPE="all"
PASSES="${SHRED_PASSES:-30}"
PASSES_SET=0
ASK_SHRED=0
ASK_DELETE=0
if [[ -n "${SHRED_PASSES:-}" ]]; then
	PASSES_SET=1
fi

WPS_DIR=""
LO_DIR=""
OFFICE_CONF=""
WPS_N=0
WPS_B=0
LO_N=0
LO_B=0
RECENT_N=0
CUPS_N=0
CUPS_B=0
LOG_N=0
LOG_B=0
CAN_CUPS=0
SUDO_MODE=""
WPS_RUNNING=0
LO_RUNNING=0
LO_XCU=""
LO_HIST=0
EXTRA_LABEL=()
EXTRA_KIND=()
EXTRA_PATH=()
EXTRA_N=()
EXTRA_B=()
EXTRA_SKIP=()
SESSION_ID=()
SESSION_LABEL=()
SESSION_DETAIL=()
SESSION_PATH=()
SESSION_SKIP=()
SESSION_WHY=()
SESSION_BYTES=()
SESSION_KIND=()
SESSION_TIMED=()
SESSION_TAB=()
JOURNAL_CLEANED=0
OPEN_PATH=""

log()  { echo "[+] $*"; }
warn() { echo "[!] $*" >&2; }
die()  { echo "[x] $*" >&2; exit 1; }

owner_home() {
	if [[ -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]]; then
		getent passwd "$SUDO_USER" | cut -d: -f6
	else
		printf '%s' "$HOME"
	fi
}

trace_user() {
	if [[ -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]]; then
		printf '%s' "$SUDO_USER"
	else
		id -un
	fi
}

human_bytes() {
	local n="${1:-0}"
	if [[ ! "$n" =~ ^[0-9]+$ ]]; then
		printf '?'
		return
	fi
	if (( n >= 1073741824 )); then
		printf '%sG' "$((n / 1073741824))"
	elif (( n >= 1048576 )); then
		printf '%sM' "$((n / 1048576))"
	elif (( n >= 1024 )); then
		printf '%sK' "$((n / 1024))"
	else
		printf '%sB' "$n"
	fi
}

sum_files() {
	# 只统计普通文件。输出两行：个数、字节。
	local dir="$1"
	[[ -d "$dir" ]] || { printf '0\n0\n'; return; }
	find -P "$dir" -type f -printf '%s\n' 2>/dev/null | awk 'BEGIN{n=0;b=0} {n++; b+=$1} END{print n; print b+0}'
}

have_root() {
	[[ "${EUID:-$(id -u)}" -eq 0 ]]
}

announce_mode() {
	if have_root; then
		SUDO_MODE="direct"
		CAN_CUPS=1
		echo "完整模式：检查用户 $(trace_user) 和系统痕迹。"
		return
	fi
	SUDO_MODE=""
	CAN_CUPS=0
	warn "没有用 sudo 运行，功能受限。"
	warn "打印机、登录记录、设备插拔看不了，也清不了。"
	warn "有 sudo 时请用: sudo $0 $*"
	warn "这台机器如果只能普通用户，仍可清理当前用户自己的痕迹。"
}

run_sudo() {
	case "$SUDO_MODE" in
	direct) "$@" ;;
	*) return 1 ;;
	esac
}

desktop_user() {
	if have_root && [[ -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]]; then
		printf '%s' "$SUDO_USER"
	else
		id -un
	fi
}

run_as_desktop() {
	local user uid
	user="$(desktop_user)"
	if have_root && [[ "$user" != "root" ]]; then
		uid="$(id -u "$user")"
		sudo -u "$user" -H \
			DISPLAY="${DISPLAY:-:0}" \
			XDG_RUNTIME_DIR="/run/user/$uid" \
			DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" \
			"$@"
	else
		"$@"
	fi
}

resolve_open_target() {
	local path="$1"
	case "$path" in
	"systemd 内核日志"|"udisks2 日志"|"systemd 日志")
		path="/var/log/journal"
		;;
	dmesg)
		return 1
		;;
	esac
	[[ "$path" == /* ]] || return 1
	[[ -e "$path" ]] || return 1
	printf '%s' "$path"
}

need_admin_open() {
	local path="$1" user
	user="$(desktop_user)"
	case "$path" in
	/var/*|/etc/*|/root/*|/usr/*|/opt/*)
		return 0
		;;
	esac
	if have_root && [[ "$user" != "root" ]]; then
		if [[ -d "$path" ]]; then
			sudo -u "$user" test -r "$path" && sudo -u "$user" test -x "$path" && return 1
		else
			sudo -u "$user" test -r "$path" && return 1
		fi
		return 0
	fi
	[[ -r "$path" ]] || return 0
	if [[ -d "$path" && ! -x "$path" ]]; then
		return 0
	fi
	return 1
}

open_in_file_manager() {
	local raw="$1" path uri
	path="$(resolve_open_target "$raw")" || {
		warn "这个路径打不开：$raw"
		return 1
	}
	if [[ -z "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]]; then
		warn "没有图形界面，没法打开文件管理器。路径是：$path"
		return 1
	fi
	if need_admin_open "$path"; then
		uri="admin://$path"
		echo "用管理员权限打开：$path"
	elif [[ -d "$path" ]]; then
		uri="$path"
		echo "打开目录：$path"
	else
		echo "打开文件所在目录：$path"
		if command -v nautilus >/dev/null 2>&1; then
			run_as_desktop nautilus --select "$path" >/dev/null 2>&1 &
			return 0
		fi
		uri="$(dirname "$path")"
	fi
	if command -v nautilus >/dev/null 2>&1; then
		run_as_desktop nautilus --new-window "$uri" >/dev/null 2>&1 &
	elif command -v gio >/dev/null 2>&1; then
		run_as_desktop gio open "$uri" >/dev/null 2>&1 &
	elif command -v xdg-open >/dev/null 2>&1; then
		run_as_desktop xdg-open "$uri" >/dev/null 2>&1 &
	else
		warn "找不到文件管理器。路径是：$path"
		return 1
	fi
}

collect_open_paths() {
	local p
	OPEN_LIST=()
	for p in "$WPS_DIR" "$LO_DIR" "$OFFICE_CONF" /var/spool/cups /var/log/cups \
		"${EXTRA_PATH[@]}" "${SESSION_PATH[@]}"; do
		[[ -n "$p" ]] || continue
		resolve_open_target "$p" >/dev/null || continue
		local seen=0 x
		for x in "${OPEN_LIST[@]+"${OPEN_LIST[@]}"}"; do
			[[ "$x" == "$p" ]] && seen=1 && break
		done
		[[ "$seen" -eq 1 ]] && continue
		OPEN_LIST+=("$p")
	done
}

prompt_open_paths() {
	local i pick path
	[[ -t 0 ]] || return 0
	collect_open_paths
	[[ ${#OPEN_LIST[@]} -gt 0 ]] || return 0
	echo
	echo "要查看某个路径，输入编号，用文件管理器打开。直接回车结束。"
	echo "系统目录会用管理员权限打开。"
	for i in "${!OPEN_LIST[@]}"; do
		printf '%2d  %s\n' "$((i + 1))" "${OPEN_LIST[i]}"
	done
	while true; do
		read -r -p "打开编号: " pick || return 0
		[[ -n "$pick" ]] || return 0
		[[ "$pick" =~ ^[1-9][0-9]*$ ]] || { warn "请输入编号。"; continue; }
		(( pick >= 1 && pick <= ${#OPEN_LIST[@]} )) || { warn "没有这个编号。"; continue; }
		path="${OPEN_LIST[$((pick - 1))]}"
		open_in_file_manager "$path" || true
	done
}

sum_files_root() {
	local dir="$1"
	if [[ "$SUDO_MODE" == "direct" ]]; then
		sum_files "$dir"
		return
	fi
	run_sudo find -P "$dir" -type f -printf '%s\n' 2>/dev/null | awk 'BEGIN{n=0;b=0} {n++; b+=$1} END{print n; print b+0}'
}

count_recent_keys() {
	local conf="$1"
	[[ -f "$conf" ]] || { printf '0\n'; return; }
	python3 - "$conf" <<'PY'
import sys
n = 0
data = open(sys.argv[1], "rb").read().split(b"\n")
for part in data:
    line = part[:-1] if part.endswith(b"\r") else part
    key, sep, _ = line.partition(b"=")
    if sep and b"\\RecentFiles\\" in key:
        n += 1
print(n)
PY
}

app_running() {
	local comm
	for comm in "$@"; do
		if pgrep -x "$comm" >/dev/null 2>&1; then
			return 0
		fi
	done
	return 1
}

wps_is_running() {
	app_running wpsoffice wps et wpp wpspdf
}

add_dir_trace() {
	local label="$1" path="$2" skip="${3:-0}" n b
	[[ -d "$path" ]] || return 0
	{ read -r n; read -r b; } < <(sum_files "$path")
	[[ "${n:-0}" -gt 0 ]] || return 0
	EXTRA_LABEL+=("$label")
	EXTRA_KIND+=("dir")
	EXTRA_PATH+=("$path")
	EXTRA_N+=("$n")
	EXTRA_B+=("$b")
	EXTRA_SKIP+=("$skip")
}

add_file_trace() {
	local label="$1" path="$2" skip="${3:-0}" n b
	[[ -f "$path" && ! -L "$path" ]] || return 0
	b="$(stat -c '%s' -- "$path" 2>/dev/null || echo 0)"
	n=1
	if [[ "$path" == *.xbel ]]; then
		n="$(python3 - "$path" <<'PY'
import sys
print(open(sys.argv[1], errors="replace").read().count("<bookmark"))
PY
)"
		[[ "$n" =~ ^[0-9]+$ && "$n" -gt 0 ]] || return 0
	fi
	EXTRA_LABEL+=("$label")
	EXTRA_KIND+=("file")
	EXTRA_PATH+=("$path")
	EXTRA_N+=("$n")
	EXTRA_B+=("$b")
	EXTRA_SKIP+=("$skip")
}

count_lo_history() {
	local xcu="$1"
	[[ -f "$xcu" ]] || { printf '0\n'; return; }
	python3 - "$xcu" <<'PY'
import sys, xml.etree.ElementTree as ET
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    print(0)
    raise SystemExit
prefix = "/org.openoffice.Office.Histories/Histories/"
ns = "{http://openoffice.org/2001/registry}path"
n = 0
for el in root.iter("item"):
    path = el.attrib.get(ns) or el.attrib.get("oor:path") or ""
    if path.startswith(prefix):
        n += 1
print(n)
PY
}

collect_doc_traces() {
	local home="$1" skip_wps=0 d f was_nullglob=1
	EXTRA_LABEL=()
	EXTRA_KIND=()
	EXTRA_PATH=()
	EXTRA_N=()
	EXTRA_B=()
	EXTRA_SKIP=()
	[[ "$WPS_RUNNING" -eq 1 ]] && skip_wps=1
	add_file_trace "系统最近文档" "$home/.local/share/recently-used.xbel"
	add_file_trace "文本编辑器最近文档" "$home/.local/share/org.gnome.TextEditor/recently-used.xbel"
	add_dir_trace "文本编辑器草稿" "$home/.local/share/org.gnome.TextEditor/drafts"
	add_file_trace "gedit 打开过的文件" "$home/.local/share/gedit/gedit-metadata.xml"
	add_dir_trace "回收站" "$home/.local/share/Trash"
	add_dir_trace "缩略图" "$home/.cache/thumbnails"
	add_dir_trace "缩略图" "$home/.cache/gnome-desktop-thumbnailer"
	add_dir_trace "缩略图" "$home/.thumbnails"
	add_dir_trace "Typora 未保存稿" "$home/.config/Typora/draftsRecover"
	add_dir_trace "Typora 备份" "$home/.config/Typora/backups"
	add_file_trace "Typora 最近文件" "$home/.config/Typora/history.data"
	add_dir_trace "Cursor 本地历史" "$home/.config/Cursor/User/History"
	add_dir_trace "Trae 本地历史" "$home/.config/Trae CN/User/History"
	add_dir_trace "VS Code 本地历史" "$home/.config/Code/User/History"
	shopt -q nullglob || was_nullglob=0
	shopt -s nullglob
	for d in "$home"/.cache/JetBrains/*/LocalHistory "$home"/.cache/Google/AndroidStudio*/LocalHistory; do
		add_dir_trace "编辑器本地历史" "$d"
	done
	[[ "$was_nullglob" -eq 0 ]] && shopt -u nullglob
	if [[ -d "$home/.config/baidunetdisk" ]]; then
		while IFS= read -r -d '' f; do
			add_file_trace "百度网盘最近文件" "$f"
		done < <(find -P "$home/.config/baidunetdisk" \( -name 'recentcache.db' -o -name 'recentcache.db-wal' -o -name 'recentcache.db-shm' \) -print0 2>/dev/null)
	fi
	add_dir_trace "WPS 缓存" "$home/.local/share/Kingsoft/office6/cache" "$skip_wps"
	add_dir_trace "WPS 临时文件" "$home/.local/share/Kingsoft/tmp" "$skip_wps"
	add_dir_trace "文件名索引" "$home/.cache/tracker"
	add_dir_trace "文件名索引" "$home/.cache/tracker3"
	add_dir_trace "文件名索引" "$home/.cache/localsearch"
	add_dir_trace "文件名索引" "$home/.local/share/tracker"
	add_dir_trace "文件名索引" "$home/.local/share/tracker3"
	add_dir_trace "文件名索引" "$home/.local/share/localsearch"

	LO_XCU="$home/.config/libreoffice/4/user/registrymodifications.xcu"
	LO_HIST="$(count_lo_history "$LO_XCU")"
	[[ "$LO_HIST" =~ ^[0-9]+$ ]] || LO_HIST=0
	LO_RUNNING=0
	if app_running soffice.bin soffice; then
		LO_RUNNING=1
	fi
}

history_stats() {
	python3 - "$1" "$2" <<'PY'
import sys
path, kind = sys.argv[1], sys.argv[2]
try:
    lines = open(path, "rb").read().splitlines()
except OSError:
    print("0 0")
    raise SystemExit
timed = 0
if kind == "zsh":
    for raw in lines:
        if not raw.startswith(b":"):
            continue
        head = raw[1:].split(b":", 1)[0].strip()
        if head.isdigit() and len(head) >= 9:
            timed += 1
elif kind == "bash":
    for raw in lines:
        text = raw.strip()
        if text.startswith(b"#") and text[1:].isdigit() and len(text) >= 11:
            timed += 1
elif kind == "fish":
    for raw in lines:
        if raw.strip().startswith(b"when:"):
            timed += 1
print(len(lines), timed)
PY
}

session_detail() {
	local lines="$1" timed="$2" kind="$3"
	case "$kind" in
	hosts)
		printf '%s' "没有日期，只能整份清。下次连接会再确认主机。私钥不动。"
		;;
	utmp)
		printf '%s 条，有时间，可按天。只清当前用户。' "$lines"
		;;
	lastlog)
		printf '%s' "只有最后一次，有时间。只清当前用户这一格。"
		;;
	journal)
		printf '%s 条。写在 systemd 日志里，不能按条删，清这一项会清掉系统日志。' "$lines"
		;;
	dmesg)
		printf '%s 条。这是当前这次开机的内核缓冲。' "$lines"
		;;
	devlog)
		printf '%s 条。只能整份去掉这些行。' "$lines"
		;;
	*)
		if [[ "$timed" -gt 0 && "$timed" -eq "$lines" ]]; then
			printf '%s 条，有逐条时间，可按今天、24 小时或 7 天。' "$lines"
		elif [[ "$timed" -gt 0 ]]; then
			printf '%s 条，其中 %s 条有时间。按天只动有时间的。' "$lines" "$timed"
		else
			printf '%s 条，没有逐条时间，只能整份清。' "$lines"
		fi
		;;
	esac
}

add_session() {
	SESSION_ID+=("$1")
	SESSION_LABEL+=("$2")
	SESSION_DETAIL+=("$3")
	SESSION_PATH+=("$4")
	SESSION_SKIP+=("$5")
	SESSION_WHY+=("$6")
	SESSION_BYTES+=("$7")
	SESSION_KIND+=("$8")
	SESSION_TIMED+=("$9")
	SESSION_TAB+=("${10:-session}")
}

add_hist_item() {
	local id="$1" label="$2" path="$3" kind="$4"
	local lines timed bytes flag=0
	[[ -f "$path" && ! -L "$path" && -s "$path" ]] || return 0
	read -r lines timed < <(history_stats "$path" "$kind") || return 0
	[[ "$lines" =~ ^[0-9]+$ ]] || return 0
	[[ "$timed" =~ ^[0-9]+$ ]] || timed=0
	[[ "$lines" -gt 0 ]] || return 0
	bytes="$(stat -c '%s' -- "$path" 2>/dev/null || echo 0)"
	[[ "$timed" -gt 0 ]] && flag=1
	add_session "$id" "$label" "$(session_detail "$lines" "$timed" "$kind")" "$path" 0 "" "$bytes" "$kind" "$flag"
}

collect_session() {
	local home="$1" bytes n skip why size
	SESSION_ID=()
	SESSION_LABEL=()
	SESSION_DETAIL=()
	SESSION_PATH=()
	SESSION_SKIP=()
	SESSION_WHY=()
	SESSION_BYTES=()
	SESSION_KIND=()
	SESSION_TIMED=()
	SESSION_TAB=()
	add_hist_item zsh-history "zsh 命令记录" "$home/.zsh_history" zsh
	if [[ ! -e "$home/.zsh_history" || ! -e "$home/.zhistory" || ! "$home/.zhistory" -ef "$home/.zsh_history" ]]; then
		add_hist_item zsh-history2 "zsh 另一份记录" "$home/.zhistory" zsh
	fi
	add_hist_item bash-history "bash 命令记录" "$home/.bash_history" bash
	add_hist_item fish-history "fish 命令记录" "$home/.local/share/fish/fish_history" fish
	add_hist_item less-history "less 命令记录" "$home/.lesshst" less
	if [[ -f "$home/.ssh/known_hosts" && ! -L "$home/.ssh/known_hosts" && -s "$home/.ssh/known_hosts" ]]; then
		bytes="$(stat -c '%s' -- "$home/.ssh/known_hosts")"
		add_session known-hosts "SSH 连过的主机" "$(session_detail 0 0 hosts)" \
			"$home/.ssh/known_hosts" 0 "" "$bytes" hosts 0
	fi
	if [[ -f "$home/.ssh/known_hosts.old" && ! -L "$home/.ssh/known_hosts.old" && -s "$home/.ssh/known_hosts.old" ]]; then
		bytes="$(stat -c '%s' -- "$home/.ssh/known_hosts.old")"
		add_session known-hosts-old "SSH 旧主机名单" "$(session_detail 0 0 hosts)" \
			"$home/.ssh/known_hosts.old" 0 "" "$bytes" hosts 0
	fi
	if [[ "$CAN_CUPS" -eq 1 ]]; then
		skip=0
		why=""
	else
		skip=1
		why="没有 sudo，清不了"
	fi
	if [[ -f /var/log/wtmp && ! -L /var/log/wtmp ]]; then
		size="$(stat -c '%s' -- /var/log/wtmp 2>/dev/null || echo 0)"
		n=$((size / 384))
		if [[ "$n" -gt 0 ]]; then
			add_session wtmp "成功登录记录" "$(session_detail "$n" 1 utmp)" \
				/var/log/wtmp "$skip" "$why" "$size" utmp 1
		fi
	fi
	if [[ -f /var/log/btmp && ! -L /var/log/btmp ]]; then
		size="$(stat -c '%s' -- /var/log/btmp 2>/dev/null || echo 0)"
		n=$((size / 384))
		if [[ "$n" -gt 0 ]]; then
			add_session btmp "失败登录记录" "$(session_detail "$n" 1 utmp)" \
				/var/log/btmp "$skip" "$why" "$size" utmp 1
		fi
	fi
	if [[ -f /var/log/lastlog && ! -L /var/log/lastlog ]]; then
		size="$(stat -c '%s' -- /var/log/lastlog 2>/dev/null || echo 0)"
		if [[ "$size" -gt 0 ]]; then
			bytes=292
			[[ "$size" -lt 292 ]] && bytes="$size"
			add_session lastlog "最后一次登录" "$(session_detail 1 1 lastlog)" \
				/var/log/lastlog "$skip" "$why" "$bytes" lastlog 1
		fi
	fi
	collect_devices
}

count_lines_sudo() {
	local n
	n="$(run_sudo "$@" 2>/dev/null | wc -l)"
	n="${n// /}"
	[[ "$n" =~ ^[0-9]+$ ]] || n=0
	printf '%s' "$n"
}

usb_product_summary() {
	local text
	text="$(run_sudo journalctl -k --no-pager -q -o cat -g 'Product:' 2>/dev/null \
		| sed 's/.*Product: //' \
		| awk 'NF && !seen[$0]++ { if (n++) printf "、"; printf "%s", $0; if (n>=16) exit }')"
	printf '%s' "$text"
}

journal_disk_bytes() {
	local n
	n="$(run_sudo du -sb /var/log/journal /run/log/journal 2>/dev/null | awk '{s+=$1} END{print s+0}')"
	[[ "$n" =~ ^[0-9]+$ ]] || n=0
	printf '%s' "$n"
}

count_text_device_lines() {
	local n=0 f c
	for f in "$@"; do
		[[ -e "$f" ]] || continue
		c="$(run_sudo grep -c -iE 'usb|udisks|Mass Storage|/media/' -- "$f" 2>/dev/null || true)"
		[[ "$c" =~ ^[0-9]+$ ]] || c=0
		n=$((n + c))
	done
	printf '%s' "$n"
}

collect_devices() {
	local skip why n bytes products detail f
	if [[ "$CAN_CUPS" -eq 1 ]]; then
		skip=0
		why=""
	else
		add_session device-need-sudo "设备插拔记录" "USB、磁盘挂载写在系统日志里，要 sudo 才能看和清。" \
			"systemd 日志" 1 "没有 sudo，清不了" 0 journal 0
		return
	fi

	n="$(count_lines_sudo journalctl -k --no-pager -q -o cat -g 'usb|USB|usb-storage|Mass Storage|USB disconnect|New USB device')"
	if [[ "$n" -gt 0 ]]; then
		products="$(usb_product_summary)"
		detail="$(session_detail "$n" 0 journal)"
		[[ -n "$products" ]] && detail="${detail} 出现过：${products}。"
		bytes="$(journal_disk_bytes)"
		add_session usb-journal "USB 插拔记录" "$detail" "systemd 内核日志" "$skip" "$why" "$bytes" journal 0
	fi

	n="$(count_lines_sudo journalctl -u udisks2 --no-pager -q -o cat -g 'Mounted |Unmounted |Cleaning up mount point|/media/')"
	if [[ "$n" -gt 0 ]]; then
		add_session mount-journal "磁盘挂载记录" "$(session_detail "$n" 0 journal)" \
			"udisks2 日志" "$skip" "$why" 0 journal 0
	fi

	n="$(run_sudo dmesg 2>/dev/null | grep -c -iE 'usb|udisks|Mass Storage|Attached SCSI' || true)"
	[[ "$n" =~ ^[0-9]+$ ]] || n=0
	if [[ "$n" -gt 0 ]]; then
		add_session dmesg-usb "当前内核缓冲里的插拔" "$(session_detail "$n" 0 dmesg)" \
			"dmesg" "$skip" "$why" 0 dmesg 0
	fi

	n="$(count_text_device_lines /var/log/boot.log /var/log/boot.log.1 /var/log/boot.log.2 /var/log/boot.log.3 /var/log/boot.log.4 /var/log/boot.log.5 /var/log/boot.log.6 /var/log/boot.log.7)"
	if [[ "$n" -gt 0 ]]; then
		bytes=0
		for f in /var/log/boot.log /var/log/boot.log.*; do
			[[ -f "$f" ]] || continue
			bytes=$((bytes + $(run_sudo stat -c '%s' -- "$f" 2>/dev/null || echo 0)))
		done
		add_session boot-device "开机日志里的设备记录" "$(session_detail "$n" 0 devlog)" \
			"/var/log/boot.log" "$skip" "$why" "$bytes" devlog 0
	fi

	n="$(count_text_device_lines /var/log/kern.log /var/log/kern.log.1 /var/log/syslog /var/log/syslog.1 /var/log/messages /var/log/daemon.log /var/log/user.log)"
	if [[ "$n" -gt 0 ]]; then
		add_session syslog-device "系统文本日志里的插拔" "$(session_detail "$n" 0 devlog)" \
			"/var/log/kern.log" "$skip" "$why" 0 devlog 0
	fi

	if [[ -d /var/log/usbguard ]]; then
		n="$(count_lines_sudo find /var/log/usbguard -type f)"
		if [[ "$n" -gt 0 ]]; then
			add_session usbguard-log "USBGuard 记录" "$(session_detail "$n" 0 devlog)" \
				"/var/log/usbguard" "$skip" "$why" 0 rootdir 0
		fi
	fi
}

add_handoff() {
	local id="$1" label="$2" path="$3" detail="$4" kind="$5"
	local n bytes
	if [[ "$kind" == "dir" ]]; then
		[[ -d "$path" && ! -L "$path" ]] || return 0
		{ read -r n; read -r bytes; } < <(sum_files "$path")
		[[ "${n:-0}" =~ ^[0-9]+$ && "$n" -gt 0 ]] || return 0
		detail="${n} 个文件。${detail}"
	else
		[[ -f "$path" && ! -L "$path" && -s "$path" ]] || return 0
		bytes="$(stat -c '%s' -- "$path" 2>/dev/null || echo 0)"
	fi
	add_session "$id" "$label" "$detail" "$path" 0 "" "$bytes" "$kind" 0 handoff
}

collect_handoff() {
	local home="$1" n=0 dir base
	add_handoff viminfo "vim 打开记录" "$home/.viminfo" "打开过的文件和命令。记号也会一起没。" file
	add_handoff wget-hsts "wget 访问站点" "$home/.wget-hsts" "wget 连过的站点。没有逐条时间，只能整份清。" file
	add_handoff gvfs-metadata "最近访问位置" "$home/.local/share/gvfs-metadata" "文件管理器记过的本机和远程位置。" dir
	add_handoff copyq "剪贴板历史" "$home/.config/copyq" "复制过的内容。" dir
	add_handoff keyrings "系统已存密码" "$home/.local/share/keyrings" "清掉后，各账号要重新登录。" dir
	for dir in "$home"/.config/google-chrome/*; do
		[[ -d "$dir" ]] || continue
		base="$(basename "$dir")"
		[[ "$base" == "System Profile" || "$base" == "Guest Profile" ]] && continue
		add_handoff "chrome-history-$n" "Chrome 浏览记录" "$dir/History" "书签是另一个文件，这里不动。" file
		add_handoff "chrome-cookies-$n" "Chrome 网站登录" "$dir/Cookies" "网站记住的登录状态。" file
		add_handoff "chrome-logins-$n" "Chrome 已存密码" "$dir/Login Data" "浏览器里保存的密码。" file
		add_handoff "chrome-web-$n" "Chrome 自动填写" "$dir/Web Data" "表单里自动填过的内容。" file
		n=$((n + 1))
	done
	n=0
	for dir in "$home"/.mozilla/firefox/*; do
		[[ -d "$dir" ]] || continue
		add_handoff "ff-places-$n" "Firefox 历史和书签" "$dir/places.sqlite" "历史和书签在同一个库里，勾了书签也会没。" file
		add_handoff "ff-cookies-$n" "Firefox 网站登录" "$dir/cookies.sqlite" "网站记住的登录状态。" file
		add_handoff "ff-forms-$n" "Firefox 填过的表单" "$dir/formhistory.sqlite" "表单里填过的内容。" file
		add_handoff "ff-logins-$n" "Firefox 已存密码" "$dir/logins.json" "浏览器里保存的密码。" file
		add_handoff "ff-logins-bak-$n" "Firefox 已存密码备份" "$dir/logins-backup.json" "上面那份密码的备份。" file
		n=$((n + 1))
	done
	add_handoff wechat "微信" "$home/.xwechat" "这是聊天记录本身，不是最近列表。" dir
	add_handoff telegram "Telegram" "$home/.local/share/TelegramDesktop" "这是聊天记录本身，不是最近列表。" dir
	add_handoff qq "QQ" "$home/.config/QQ" "这是聊天记录本身，不是最近列表。" dir
	add_handoff thunderbird "Thunderbird 邮件" "$home/.thunderbird" "这是邮件和通讯录本身。" dir
	add_handoff evolution-cfg "Evolution 账号" "$home/.config/evolution" "邮件账号配置。" dir
	add_handoff evolution-mail "Evolution 本地邮件" "$home/.local/share/evolution" "本地邮件缓存。" dir
}

print_tab_items() {
	local want="$1" i any=0
	for i in "${!SESSION_ID[@]}"; do
		[[ "${SESSION_TAB[i]:-session}" == "$want" ]] || continue
		any=1
		echo "${SESSION_LABEL[i]}  ${SESSION_DETAIL[i]}"
		echo "  ${SESSION_PATH[i]}"
		if [[ "${SESSION_SKIP[i]}" -eq 1 ]]; then
			echo "  ${SESSION_WHY[i]}"
		fi
	done
	[[ "$any" -eq 1 ]]
}

print_session() {
	echo
	echo "登录和命令记录"
	if ! print_tab_items session; then
		echo "没有发现命令记录、SSH 主机名单或登录记录。"
	fi
	echo "命令记录按天，只在文件里真有逐条时间时才做。没有时间的，选了日期也不会整份删。"
	echo "不碰 SSH 私钥和 authorized_keys。"
	echo "设备插拔写在 systemd 日志里。日志不能按条删，清插拔会清掉系统日志。要 sudo。"
	echo "没有保密虚拟机时，本机处理完文件后清这些，是底线做法。"
	echo
	echo "部分使用记录"
	if ! print_tab_items handoff; then
		echo "没有发现浏览器、聊天、剪贴板或密码记录。"
	fi
	echo "这一页默认都不勾。聊天、邮件、密码勾了就是删掉本体。"
	echo "不碰文档、网盘里已经下载的文件、SSH 私钥、Chrome 书签文件。"
}

scan() {
	local home a b
	home="$(owner_home)"
	[[ -n "$home" ]] || die "找不到家目录"
	WPS_DIR="$home/.local/share/Kingsoft/office6/data/backup"
	if [[ ! -d "$WPS_DIR" && -d "$home/.local/share/kingsoft/office6/data/backup" ]]; then
		WPS_DIR="$home/.local/share/kingsoft/office6/data/backup"
	fi
	LO_DIR="$home/.config/libreoffice/4/user/backup"
	OFFICE_CONF="$home/.config/Kingsoft/Office.conf"

	{ read -r WPS_N; read -r WPS_B; } < <(sum_files "$WPS_DIR")
	{ read -r LO_N; read -r LO_B; } < <(sum_files "$LO_DIR")
	RECENT_N="$(count_recent_keys "$OFFICE_CONF")"
	[[ "$RECENT_N" =~ ^[0-9]+$ ]] || RECENT_N=0

	if [[ "$CAN_CUPS" -eq 1 ]]; then
		{ read -r CUPS_N; read -r CUPS_B; } < <(sum_files_root /var/spool/cups)
		{ read -r LOG_N; read -r LOG_B; } < <(sum_files_root /var/log/cups)
	fi

	if wps_is_running; then
		WPS_RUNNING=1
	fi
	collect_doc_traces "$home"
	collect_session "$home"
	collect_handoff "$home"
}

pending_work() {
	local n=0
	n=$((WPS_N + LO_N))
	if [[ "$WPS_RUNNING" -eq 0 ]]; then
		n=$((n + RECENT_N))
	fi
	if [[ "$CAN_CUPS" -eq 1 ]]; then
		n=$((n + CUPS_N + LOG_N))
	fi
	local i
	for i in "${!EXTRA_N[@]}"; do
		[[ "${EXTRA_SKIP[i]}" -eq 0 ]] && n=$((n + EXTRA_N[i]))
	done
	if [[ "$LO_RUNNING" -eq 0 ]]; then
		n=$((n + LO_HIST))
	fi
	[[ "$n" -gt 0 ]]
}

print_plan() {
	echo "文件和文档痕迹（确认后才删）"
	echo
	if [[ -d "$WPS_DIR" ]]; then
		echo "WPS 自动备份    ${WPS_N} 个文件，$(human_bytes "$WPS_B")"
		echo "  $WPS_DIR"
		echo "  只删里面的文件。云文档、模板不动。"
	else
		echo "WPS 自动备份    没有这个目录"
	fi
	if [[ -d "$LO_DIR" ]]; then
		echo "LibreOffice 备份  ${LO_N} 个文件，$(human_bytes "$LO_B")"
		echo "  $LO_DIR"
	else
		echo "LibreOffice 备份  没有这个目录"
	fi
	if [[ -f "$OFFICE_CONF" ]]; then
		echo "WPS 最近文件名  ${RECENT_N} 条"
		echo "  $OFFICE_CONF"
		echo "  只去掉带 RecentFiles 的键，其它设置留着，并先另存一份备份。"
	else
		echo "WPS 最近文件名  没有 Office.conf"
	fi
	if [[ "$WPS_RUNNING" -eq 1 ]]; then
		warn "WPS 还开着。这次不动最近文件名、缓存和临时文件，退出后再运行，否则会被写回去。"
	fi
	if [[ "$CAN_CUPS" -eq 1 ]]; then
		echo "打印机任务      ${CUPS_N} 个文件，$(human_bytes "$CUPS_B")"
		echo "打印机日志      ${LOG_N} 个文件，$(human_bytes "$LOG_B")"
	else
		echo "打印机任务      这次看不了"
		echo "打印机日志      这次看不了"
		echo "  要用 sudo 运行才能检查和清理系统痕迹。"
	fi
	print_doc_traces
	print_session
	echo
	echo "不碰这些：WPS 云文档、模板、百度网盘里已经下载的文件、打印成 PDF 的 ~/PDF、SSH 私钥、Chrome 书签文件。"
	echo "最近名单是改配置，不覆盖文件。要删的文件可选直接删除，或先覆盖再删除。"
	echo "文件名索引清掉后，桌面搜索会重建。里面记过的旧文件名会没。"
	echo "要查看某个路径，用文件管理器打开。系统目录会用管理员权限打开。"
}

print_doc_traces() {
	local i note
	for i in "${!EXTRA_LABEL[@]}"; do
		if [[ "${EXTRA_PATH[i]}" == *.xbel ]]; then
			note="${EXTRA_N[i]} 条，$(human_bytes "${EXTRA_B[i]}")"
		else
			note="${EXTRA_N[i]} 个文件，$(human_bytes "${EXTRA_B[i]}")"
		fi
		echo "${EXTRA_LABEL[i]}  ${note}"
		echo "  ${EXTRA_PATH[i]}"
		if [[ "${EXTRA_SKIP[i]}" -eq 1 ]]; then
			echo "  这次跳过。"
		fi
	done
	if [[ -f "$LO_XCU" && "$LO_HIST" -gt 0 ]]; then
		echo "LibreOffice 最近文档  ${LO_HIST} 条"
		echo "  $LO_XCU"
		echo "  只去掉历史名单，其它设置留着，并先另存一份备份。"
		if [[ "$LO_RUNNING" -eq 1 ]]; then
			warn "LibreOffice 还开着。这次不动最近文档，退出后再运行。"
		fi
	fi
}

confirm() {
	local reply
	read -r -p "$1 [y/N]: " reply || return 1
	[[ "$reply" == [yY] ]]
}

delete_file() {
	local f="$1" as_root="${2:-0}"
	if [[ "$as_root" -eq 1 && "$SUDO_MODE" != "direct" ]]; then
		if [[ "$MODE" == "shred" ]]; then
			run_sudo shred -n "$PASSES" -u -- "$f" || run_sudo rm -f -- "$f"
		else
			run_sudo rm -f -- "$f"
		fi
		return
	fi
	if [[ "$MODE" == "shred" ]]; then
		shred -n "$PASSES" -u -- "$f" || rm -f -- "$f"
	else
		rm -f -- "$f"
	fi
}

list_files0() {
	local dir="$1" as_root="${2:-0}"
	if [[ "$as_root" -eq 1 && "$SUDO_MODE" != "direct" ]]; then
		run_sudo find -P "$dir" -type f -print0
	else
		find -P "$dir" -type f -print0
	fi
}

remove_tree() {
	local dir="$1" label="$2" as_root="${3:-0}" fail=0 n=0 total f
	[[ -d "$dir" || "$as_root" -eq 1 ]] || return 0
	total="$(list_files0 "$dir" "$as_root" | tr -cd '\0' | wc -c)"
	total="${total// /}"
	[[ "$total" -eq 0 ]] && return 0
	while IFS= read -r -d '' f; do
		n=$((n + 1))
		printf '\r%s [%s/%s]\033[K' "$label" "$n" "$total"
		delete_file "$f" "$as_root" || fail=1
	done < <(list_files0 "$dir" "$as_root")
	printf '\n'
	return "$fail"
}

choose_mode() {
	local typed
	if [[ "$MODE" == "shred" ]]; then
		command -v shred >/dev/null 2>&1 || die "选了粉碎，但找不到 shred。"
		[[ "$PASSES" =~ ^[1-9][0-9]*$ ]] || die "覆盖遍数必须是正整数。"
		if [[ "$PASSES_SET" -eq 0 && -t 0 ]]; then
			read -r -p "覆盖几遍？直接回车是 30: " typed || return 1
			if [[ -n "$typed" ]]; then
				[[ "$typed" =~ ^[1-9][0-9]*$ ]] || die "覆盖遍数必须是正整数。"
				PASSES="$typed"
			fi
		fi
		echo "这次：先覆盖 ${PASSES} 遍再删除。"
		return 0
	fi
	if [[ "$MODE" == "delete" ]]; then
		echo "这次：直接删除，不覆盖。"
		return 0
	fi
	if [[ ! -t 0 ]]; then
		MODE="delete"
		echo "这次：直接删除，不覆盖。"
		return 0
	fi
	echo "这些文件可以只删除，也可以先覆盖再删除。最近文件名两种都一样。"
	if confirm "先覆盖再删除？"; then
		MODE="shred"
		choose_mode
		return
	fi
	MODE="delete"
	echo "这次：直接删除，不覆盖。"
}

strip_recent() {
	local conf="$1" n bak
	[[ -f "$conf" ]] || return 0
	[[ "$RECENT_N" -gt 0 ]] || return 0
	bak="${conf}.privacy-traces.bak"
	if [[ -e "$bak" ]]; then
		bak="${conf}.privacy-traces.bak.$(date +%Y%m%d%H%M%S)"
	fi
	n="$(python3 - "$conf" "$bak" <<'PY'
import os, sys, tempfile
src, bak = sys.argv[1], sys.argv[2]
data = open(src, "rb").read()
parts = data.split(b"\n")
kept = []
n = 0
for part in parts:
    line = part[:-1] if part.endswith(b"\r") else part
    key, sep, _ = line.partition(b"=")
    if sep and b"\\RecentFiles\\" in key:
        n += 1
        continue
    kept.append(part)
if n == 0:
    print(0)
    raise SystemExit
open(bak, "wb").write(data)
os.chmod(bak, os.stat(src).st_mode)
new = b"\n".join(kept)
fd, tmp = tempfile.mkstemp(dir=os.path.dirname(src) or ".", prefix=".office.conf.")
try:
    os.write(fd, new)
finally:
    os.close(fd)
os.chmod(tmp, os.stat(src).st_mode)
os.replace(tmp, src)
print(n)
PY
)" || return 1
	[[ "$n" =~ ^[0-9]+$ && "$n" -gt 0 ]] || return 1
	log "已去掉最近文件名 ${n} 条。备份在 ${bak}"
}

strip_lo_history() {
	local xcu="$1" n bak
	[[ -f "$xcu" ]] || return 0
	[[ "$LO_HIST" -gt 0 ]] || return 0
	bak="${xcu}.privacy-traces.bak"
	if [[ -e "$bak" ]]; then
		bak="${xcu}.privacy-traces.bak.$(date +%Y%m%d%H%M%S)"
	fi
	n="$(python3 - "$xcu" "$bak" <<'PY'
import os, sys, tempfile, xml.etree.ElementTree as ET
src, bak = sys.argv[1], sys.argv[2]
tree = ET.parse(src)
root = tree.getroot()
prefix = "/org.openoffice.Office.Histories/Histories/"
ns = "{http://openoffice.org/2001/registry}path"
n = 0
for parent in list(root.iter()):
    for child in list(parent):
        path = child.attrib.get(ns) or child.attrib.get("oor:path") or ""
        if path.startswith(prefix):
            parent.remove(child)
            n += 1
if n == 0:
    print(0)
    raise SystemExit
data = open(src, "rb").read()
open(bak, "wb").write(data)
os.chmod(bak, os.stat(src).st_mode)
fd, tmp = tempfile.mkstemp(dir=os.path.dirname(src) or ".", prefix=".lo-registry.")
os.close(fd)
try:
    tree.write(tmp, encoding="utf-8", xml_declaration=True)
except Exception:
    os.unlink(tmp)
    raise
os.chmod(tmp, os.stat(src).st_mode)
os.replace(tmp, src)
print(n)
PY
)" || return 1
	[[ "$n" =~ ^[0-9]+$ && "$n" -gt 0 ]] || return 1
	log "已去掉 LibreOffice 最近文档 ${n} 条。备份在 ${bak}"
}

remove_file() {
	local f="$1" label="$2"
	[[ -f "$f" && ! -L "$f" ]] || return 0
	printf '%s\n' "$label"
	if [[ "$MODE" == "shred" ]]; then
		shred -n "$PASSES" -u -- "$f" || { rm -f -- "$f" || return 1; }
	else
		rm -f -- "$f" || return 1
	fi
}

apply_clean() {
	local status=0
	if [[ "$WPS_N" -gt 0 ]]; then
		remove_tree "$WPS_DIR" "WPS 备份" || status=1
	fi
	if [[ "$LO_N" -gt 0 ]]; then
		remove_tree "$LO_DIR" "LibreOffice 备份" || status=1
	fi
	if [[ "$WPS_RUNNING" -eq 0 && "$RECENT_N" -gt 0 ]]; then
		strip_recent "$OFFICE_CONF" || status=1
	fi
	if [[ "$CAN_CUPS" -eq 1 ]]; then
		[[ "$CUPS_N" -gt 0 ]] && { remove_tree /var/spool/cups "打印机任务" || status=1; }
		[[ "$LOG_N" -gt 0 ]] && { remove_tree /var/log/cups "打印机日志" || status=1; }
	fi
	local i
	for i in "${!EXTRA_KIND[@]}"; do
		[[ "${EXTRA_SKIP[i]}" -eq 1 ]] && continue
		if [[ "${EXTRA_KIND[i]}" == "dir" ]]; then
			remove_tree "${EXTRA_PATH[i]}" "${EXTRA_LABEL[i]}" || status=1
		else
			remove_file "${EXTRA_PATH[i]}" "${EXTRA_LABEL[i]}" || status=1
		fi
	done
	if [[ "$LO_RUNNING" -eq 0 && "$LO_HIST" -gt 0 ]]; then
		strip_lo_history "$LO_XCU" || status=1
	fi
	return "$status"
}

remove_bleachbit_cleaner() {
	local home f removed=0
	home="$(owner_home)"
	for f in "$home/.config/bleachbit/cleaners/$CLEANER_NAME" /root/.config/bleachbit/cleaners/$CLEANER_NAME; do
		if [[ -f "$f" ]]; then
			rm -f -- "$f" || die "删不掉 $f"
			log "已去掉 $f"
			removed=1
		fi
	done
	if [[ "$removed" -eq 0 ]]; then
		log "没有装过 BleachBit 清洁器"
	fi
}

files_detail() {
	printf '%s 个文件，%s' "$1" "$(human_bytes "$2")"
}

add_item() {
	ITEM_ID+=("$1")
	ITEM_LABEL+=("$2")
	ITEM_DETAIL+=("$3")
	ITEM_PATH+=("$4")
	ITEM_SKIP+=("$5")
	ITEM_WHY+=("$6")
	ITEM_BYTES+=("$7")
	ITEM_TAB+=("${8:-office}")
	ITEM_TIMED+=("${9:-0}")
}

build_items() {
	local i detail skip why
	ITEM_ID=()
	ITEM_LABEL=()
	ITEM_DETAIL=()
	ITEM_PATH=()
	ITEM_SKIP=()
	ITEM_WHY=()
	ITEM_BYTES=()
	ITEM_TAB=()
	ITEM_TIMED=()
	if [[ "$WPS_N" -gt 0 ]]; then
		add_item wps-backup "WPS 自动备份" "$(files_detail "$WPS_N" "$WPS_B")" "$WPS_DIR" 0 "" "$WPS_B"
	fi
	if [[ "$RECENT_N" -gt 0 ]]; then
		skip=0
		why=""
		if [[ "$WPS_RUNNING" -eq 1 ]]; then
			skip=1
			why="WPS 还开着，退出后再清"
		fi
		add_item wps-recent "WPS 最近文件名" "${RECENT_N} 条" "$OFFICE_CONF" "$skip" "$why" "$(stat -c '%s' -- "$OFFICE_CONF" 2>/dev/null || echo 0)"
	fi
	if [[ "$LO_N" -gt 0 ]]; then
		add_item lo-backup "LibreOffice 备份" "$(files_detail "$LO_N" "$LO_B")" "$LO_DIR" 0 "" "$LO_B"
	fi
	if [[ "$LO_HIST" -gt 0 ]]; then
		skip=0
		why=""
		if [[ "$LO_RUNNING" -eq 1 ]]; then
			skip=1
			why="LibreOffice 还开着，退出后再清"
		fi
		add_item lo-recent "LibreOffice 最近文档" "${LO_HIST} 条" "$LO_XCU" "$skip" "$why" "$(stat -c '%s' -- "$LO_XCU" 2>/dev/null || echo 0)"
	fi
	for i in "${!EXTRA_LABEL[@]}"; do
		if [[ "${EXTRA_PATH[i]}" == *.xbel ]]; then
			detail="${EXTRA_N[i]} 条，$(human_bytes "${EXTRA_B[i]}")"
		else
			detail="$(files_detail "${EXTRA_N[i]}" "${EXTRA_B[i]}")"
		fi
		skip="${EXTRA_SKIP[i]}"
		why=""
		if [[ "$skip" -eq 1 ]]; then
			why="这次跳过"
		fi
		add_item "extra:$i" "${EXTRA_LABEL[i]}" "$detail" "${EXTRA_PATH[i]}" "$skip" "$why" "${EXTRA_B[i]}"
	done
	if [[ "$CUPS_N" -gt 0 ]]; then
		skip=0
		why=""
		if [[ "$CAN_CUPS" -ne 1 ]]; then
			skip=1
			why="没有 sudo，清不了"
		fi
		add_item cups-jobs "打印机任务" "$(files_detail "$CUPS_N" "$CUPS_B")" "/var/spool/cups" "$skip" "$why" "$CUPS_B"
	fi
	if [[ "$LOG_N" -gt 0 ]]; then
		skip=0
		why=""
		if [[ "$CAN_CUPS" -ne 1 ]]; then
			skip=1
			why="没有 sudo，清不了"
		fi
		add_item cups-logs "打印机日志" "$(files_detail "$LOG_N" "$LOG_B")" "/var/log/cups" "$skip" "$why" "$LOG_B"
	fi
	local s
	for s in "${!SESSION_ID[@]}"; do
		add_item "${SESSION_ID[s]}" "${SESSION_LABEL[s]}" "${SESSION_DETAIL[s]}" \
			"${SESSION_PATH[s]}" "${SESSION_SKIP[s]}" "${SESSION_WHY[s]}" \
			"${SESSION_BYTES[s]}" "${SESSION_TAB[s]:-session}" "${SESSION_TIMED[s]}"
	done
}

selectable_count() {
	local n=0 i
	for i in "${!ITEM_SKIP[@]}"; do
		[[ "${ITEM_SKIP[i]}" -eq 0 ]] && n=$((n + 1))
	done
	printf '%s' "$n"
}

write_items_tsv() {
	local out="$1" i
	: >"$out"
	for i in "${!ITEM_ID[@]}"; do
		printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
			"${ITEM_ID[i]}" "${ITEM_SKIP[i]}" "${ITEM_LABEL[i]}" \
			"${ITEM_DETAIL[i]}" "${ITEM_PATH[i]}" "${ITEM_WHY[i]}" \
			"${ITEM_BYTES[i]}" "${ITEM_TAB[i]}" "${ITEM_TIMED[i]}" >>"$out"
	done
}

id_is_selectable() {
	local id="$1" i
	for i in "${!ITEM_ID[@]}"; do
		if [[ "${ITEM_ID[i]}" == "$id" && "${ITEM_SKIP[i]}" -eq 0 ]]; then
			return 0
		fi
	done
	return 1
}

read_choice() {
	local file="$1" line n=0 id
	MODE=""
	SCOPE="all"
	SELECTED=()
	while IFS= read -r line || [[ -n "$line" ]]; do
		n=$((n + 1))
		if [[ "$n" -eq 1 ]]; then
			MODE="$line"
			continue
		fi
		if [[ "$n" -eq 2 ]]; then
			PASSES="$line"
			PASSES_SET=1
			continue
		fi
		if [[ "$n" -eq 3 ]]; then
			SCOPE="$line"
			case "$SCOPE" in
			all|today|24h|7d) ;;
			*) die "时间范围无效。" ;;
			esac
			continue
		fi
		id="$line"
		[[ -n "$id" ]] || continue
		id_is_selectable "$id" || die "选项无效：$id"
		SELECTED+=("$id")
	done <"$file"
	[[ "$MODE" == "delete" || "$MODE" == "shred" ]] || die "没有选好删除方式。"
	[[ "$PASSES" =~ ^[1-9][0-9]*$ ]] || die "覆盖遍数必须是正整数。"
	[[ ${#SELECTED[@]} -gt 0 ]] || die "没有勾选要清的项。"
}

choose_gui() {
	local items result geom st
	items="$(mktemp)"
	result="$(mktemp)"
	geom="$(owner_home)/.config/privacy-traces.geom"
	SCRIPT_PATH="$(readlink -f -- "$0")"
	write_items_tsv "$items"
	/usr/bin/python3 - "$items" "$result" "$geom" "$MODE" "$PASSES" "$SCRIPT_PATH" <<'PY'
import os, sys, subprocess
items_path, result_path, geom_path, preset_mode, preset_passes, script_path = sys.argv[1:7]

def open_trace_path(path):
    if not path:
        return
    subprocess.Popen([script_path, "--open", path], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

def load_rows():
    rows = []
    with open(items_path, encoding="utf-8") as handle:
        for line in handle:
            line = line.rstrip("\n")
            if not line:
                continue
            parts = line.split("\t")
            while len(parts) < 9:
                parts.append("")
            try:
                size = int(parts[6] or "0")
            except ValueError:
                size = 0
            rows.append({
                "id": parts[0],
                "skip": parts[1] == "1",
                "label": parts[2],
                "detail": parts[3],
                "path": parts[4],
                "why": parts[5],
                "bytes": size,
                "tab": parts[7] or "office",
                "timed": parts[8] == "1",
            })
    return rows

def screen_limit():
    screen = Gdk.Screen.get_default()
    if screen is None:
        return 1280, 800
    return max(480, screen.get_width() - 80), max(360, screen.get_height() - 80)

def load_window_size():
    max_w, max_h = screen_limit()
    try:
        text = open(geom_path, encoding="utf-8").read().split()
        width, height = int(text[0]), int(text[1])
    except (OSError, ValueError, IndexError):
        width, height = 720, 640
    if width < 480 or height < 360:
        width, height = 720, 640
    # 以前路径不换行，窗口会被撑得很宽。打开时不要沿用那种宽度。
    return min(width, max_w, 960), min(height, max_h)

def save_window_size(width, height):
    if width < 480 or height < 360:
        return
    os.makedirs(os.path.dirname(geom_path), exist_ok=True)
    tmp = geom_path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as handle:
        handle.write("%d %d\n" % (width, height))
    os.replace(tmp, geom_path)

try:
    import gi
    gi.require_version("Gtk", "3.0")
    gi.require_version("Gdk", "3.0")
    from gi.repository import Gdk, GLib, Gtk, Pango
except Exception as exc:
    print("图形界面不可用：%s" % exc, file=sys.stderr)
    sys.exit(1)

def human_bytes(n):
    n = int(n or 0)
    if n >= 1073741824:
        return "%dG" % (n // 1073741824)
    if n >= 1048576:
        return "%dM" % (n // 1048576)
    if n >= 1024:
        return "%dK" % (n // 1024)
    return "%dB" % n

def install_guide_style():
    css = b"""
    .trace-guide {
      border-left: 2px solid alpha(@theme_fg_color, 0.35);
      margin-left: 14px;
      padding-top: 2px;
      padding-bottom: 6px;
    }
    .trace-branch {
      border-top: 1px solid alpha(@theme_fg_color, 0.35);
      margin-left: 0;
      padding-left: 12px;
      padding-top: 4px;
    }
    """
    provider = Gtk.CssProvider()
    provider.load_from_data(css)
    Gtk.StyleContext.add_provider_for_screen(
        Gdk.Screen.get_default(),
        provider,
        Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION,
    )

def group_of(row):
    named = {
        "zsh-history": "命令记录",
        "zsh-history2": "命令记录",
        "bash-history": "命令记录",
        "fish-history": "命令记录",
        "less-history": "命令记录",
        "known-hosts": "SSH 连过的主机",
        "known-hosts-old": "SSH 连过的主机",
        "wtmp": "登录记录",
        "btmp": "登录记录",
        "lastlog": "登录记录",
        "usb-journal": "设备插拔",
        "mount-journal": "设备插拔",
        "dmesg-usb": "设备插拔",
        "boot-device": "设备插拔",
        "syslog-device": "设备插拔",
        "usbguard-log": "设备插拔",
        "device-need-sudo": "设备插拔",
    }
    if row["id"] in named:
        return named[row["id"]]
    label = row["label"]
    rules = (
        ("vim ", "本机编辑记录"),
        ("wget ", "下载记录"),
        ("最近访问位置", "打开过的位置"),
        ("剪贴板", "剪贴板"),
        ("系统已存密码", "已保存的密码"),
        ("Chrome", "浏览器"),
        ("Firefox", "浏览器"),
        ("微信", "聊天和邮件"),
        ("Telegram", "聊天和邮件"),
        ("QQ", "聊天和邮件"),
        ("Thunderbird", "聊天和邮件"),
        ("Evolution", "聊天和邮件"),
        ("WPS", "WPS"),
        ("LibreOffice", "LibreOffice"),
        ("Typora", "Typora"),
        ("百度", "百度网盘"),
        ("打印机", "打印机"),
        ("Cursor", "编辑器本地历史"),
        ("Trae", "编辑器本地历史"),
        ("VS Code", "编辑器本地历史"),
        ("编辑器本地历史", "编辑器本地历史"),
        ("系统最近", "最近打开"),
        ("文本编辑器", "最近打开"),
        ("gedit", "最近打开"),
        ("回收站", "回收站和缩略图"),
        ("缩略图", "回收站和缩略图"),
        ("文件名索引", "文件名索引"),
        ("USB", "设备插拔"),
        ("磁盘挂载", "设备插拔"),
        ("当前内核缓冲", "设备插拔"),
        ("开机日志", "设备插拔"),
        ("系统文本日志", "设备插拔"),
        ("USBGuard", "设备插拔"),
        ("设备插拔", "设备插拔"),
    )
    for prefix, name in rules:
        if label.startswith(prefix):
            return name
    return "其它"

def group_rows(rows):
    order = []
    buckets = {}
    for row in rows:
        name = group_of(row)
        if name not in buckets:
            order.append(name)
            buckets[name] = []
        buckets[name].append(row)
    return [(name, buckets[name]) for name in order]

rows = load_rows()

class Chooser(Gtk.Window):
    def __init__(self):
        super().__init__(title="痕迹清理")
        self.saved = False
        self._geom_timer = None
        self._last_size = None
        self._closing = False
        self.checks = []
        self.set_default_size(*load_window_size())
        self.set_resizable(True)
        self.set_position(Gtk.WindowPosition.CENTER)
        self.connect("configure-event", self.on_configure)
        self.connect("delete-event", self.on_delete)
        self.connect("destroy", self.on_destroy)

        header = Gtk.HeaderBar()
        header.set_show_close_button(True)
        header.set_title("痕迹清理")
        header.set_subtitle("点路径可打开。窗口可以缩小")
        pick_all = Gtk.Button.new_with_label("全选")
        pick_none = Gtk.Button.new_with_label("全不选")
        pick_all.set_tooltip_text("只选当前这一页里能清的")
        pick_none.set_tooltip_text("只取消当前这一页")
        pick_all.connect("clicked", lambda *_: self.set_all(True))
        pick_none.connect("clicked", lambda *_: self.set_all(False))
        header.pack_start(pick_all)
        header.pack_start(pick_none)
        self.set_titlebar(header)

        root = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=8)
        root.set_margin_top(8)
        root.set_margin_bottom(8)
        root.set_margin_start(8)
        root.set_margin_end(8)

        self._block = False
        self._anchor = None
        self.groups = []
        office_rows = [row for row in rows if row["tab"] not in ("session", "handoff")]
        session_rows = [row for row in rows if row["tab"] == "session"]
        handoff_rows = [row for row in rows if row["tab"] == "handoff"]
        book = Gtk.Notebook()
        self.book = book
        book.append_page(self.make_page(office_rows, 0), Gtk.Label(label="办公软件"))
        book.append_page(self.make_page(session_rows, 1), Gtk.Label(label="登录和命令"))
        book.append_page(self.make_page(handoff_rows, 2), Gtk.Label(label="部分使用记录"))
        root.pack_start(book, True, True, 0)

        mode_box = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=12)
        self.delete_mode = Gtk.RadioButton.new_with_label_from_widget(None, "直接删除")
        self.shred_mode = Gtk.RadioButton.new_with_label_from_widget(self.delete_mode, "先覆盖再删除")
        if preset_mode == "shred":
            self.shred_mode.set_active(True)
        self.passes = Gtk.SpinButton.new_with_range(1, 99, 1)
        try:
            self.passes.set_value(int(preset_passes or "30"))
        except ValueError:
            self.passes.set_value(30)
        self.passes.set_numeric(True)
        passes_label = Gtk.Label(label="覆盖遍数")
        mode_box.pack_start(self.delete_mode, False, False, 0)
        mode_box.pack_start(self.shred_mode, False, False, 0)
        mode_box.pack_start(passes_label, False, False, 0)
        mode_box.pack_start(self.passes, False, False, 0)
        root.pack_start(mode_box, False, False, 0)
        self.delete_mode.connect("toggled", self.on_mode)
        self.on_mode()

        buttons = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=8)
        cancel = Gtk.Button.new_with_label("取消")
        start = Gtk.Button.new_with_label("开始")
        start.get_style_context().add_class("destructive-action")
        cancel.connect("clicked", lambda *_: self.destroy())
        start.connect("clicked", self.on_start)
        buttons.pack_end(start, False, False, 0)
        buttons.pack_end(cancel, False, False, 0)
        root.pack_start(buttons, False, False, 0)
        self.add(root)
        install_guide_style()

    def make_page(self, page_rows, page):
        box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=8)
        box.set_margin_top(8)
        box.set_margin_bottom(4)
        box.set_margin_start(4)
        box.set_margin_end(4)
        if page == 1:
            scope = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=12)
            scope.pack_start(Gtk.Label(label="时间范围"), False, False, 0)
            self.scope_all = Gtk.RadioButton.new_with_label_from_widget(None, "全部")
            self.scope_today = Gtk.RadioButton.new_with_label_from_widget(self.scope_all, "今天")
            self.scope_day = Gtk.RadioButton.new_with_label_from_widget(self.scope_all, "最近 24 小时")
            self.scope_week = Gtk.RadioButton.new_with_label_from_widget(self.scope_all, "最近 7 天")
            for button in (self.scope_all, self.scope_today, self.scope_day, self.scope_week):
                button.connect("toggled", self.on_scope)
                scope.pack_start(button, False, False, 0)
            box.pack_start(scope, False, False, 0)
        scroll = Gtk.ScrolledWindow()
        scroll.set_policy(Gtk.PolicyType.NEVER, Gtk.PolicyType.AUTOMATIC)
        listing = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=4)
        scroll.add(listing)
        if page_rows:
            for name, members in group_rows(page_rows):
                self.add_group(listing, name, members, page)
        else:
            empty = Gtk.Label(xalign=0)
            empty.set_text("这一页没有发现记录。")
            listing.pack_start(empty, False, False, 0)
        box.pack_start(scroll, True, True, 0)
        note = Gtk.Label(xalign=0)
        note.set_line_wrap(True)
        note.set_max_width_chars(36)
        note.set_xalign(0)
        note.get_style_context().add_class("dim-label")
        if page == 0:
            note.set_text("滚轮放在三角形上：向上展开，向下收起。标题上的勾选这一组。展开后左边有引导线，可以单选；按住 Shift 再点，会连上两点之间。灰色的这次清不了。点路径可以用文件管理器打开。系统目录会用管理员权限打开。文件名索引清掉后，桌面搜索会重建。")
        elif page == 1:
            note.set_text("能不能按天，要看记录里有没有时间。zsh 开了扩展历史，一条才是「:时间:用时;命令」。bash 设了 HISTTIMEFORMAT，一条前面才有一行 #时间。没有时间的只能选「全部」整份清；选了今天或最近几天，这些项会变灰，避免把整份当成今天删掉。登录记录按条带时间，只清当前用户。known_hosts 没有日期。私钥和 authorized_keys 不动。开着的终端退出时可能把命令写回去。设备插拔写在 systemd 日志里，不能按条删；清插拔会清掉系统日志，要 sudo。没有保密虚拟机时，本机处理完文件后清这一页，是底线做法。")
        else:
            note.set_text("这一页是交给下一位同事时还会留下的个人痕迹。默认都不勾。聊天、邮件、剪贴板和密码勾了就是删掉本体。文档、网盘里已经下载的文件、SSH 私钥、Chrome 书签文件不在这里。Firefox 的历史和书签在同一个库里。最近访问位置里会有 U 盘卷名和手机型号。没有保密虚拟机时，这一项也要看。")
        box.pack_start(note, False, False, 0)
        return box

    def add_group(self, listing, name, members, page):
        total = sum(row["bytes"] for row in members)
        outer = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=0)
        head = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=6)
        group_check = Gtk.CheckButton()
        arrow = Gtk.Label(label="▸")
        title = Gtk.Button.new_with_label("%s    %d 项    %s" % (name, len(members), human_bytes(total)))
        title.set_relief(Gtk.ReliefStyle.NONE)
        title.set_halign(Gtk.Align.FILL)
        title.set_hexpand(True)
        title_label = title.get_child()
        if isinstance(title_label, Gtk.Label):
            title_label.set_ellipsize(Pango.EllipsizeMode.END)
            title_label.set_xalign(0)
        revealer = Gtk.Revealer()
        revealer.set_transition_type(Gtk.RevealerTransitionType.SLIDE_DOWN)
        revealer.set_reveal_child(False)
        title.connect("clicked", lambda *_: self.set_open(revealer, arrow, not revealer.get_reveal_child()))
        arrow_btn = Gtk.Button()
        arrow_btn.set_relief(Gtk.ReliefStyle.NONE)
        arrow_btn.add(arrow)
        arrow_btn.connect("clicked", lambda *_: self.set_open(revealer, arrow, not revealer.get_reveal_child()))
        head.pack_start(group_check, False, False, 0)
        head.pack_start(arrow_btn, False, False, 0)
        head.pack_start(title, True, True, 0)
        catch = Gtk.EventBox()
        catch.add(head)
        arrow_btn.add_events(Gdk.EventMask.SCROLL_MASK)
        arrow_btn.connect("scroll-event", lambda _w, event: self.on_head_scroll(event, revealer, arrow))
        body = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=2)
        body.get_style_context().add_class("trace-guide")
        group_check.kids = []
        for row in members:
            check = Gtk.CheckButton.new_with_label("%s    %s" % (row["label"], row["detail"]))
            check.set_halign(Gtk.Align.FILL)
            check.set_hexpand(True)
            check_label = check.get_child()
            if isinstance(check_label, Gtk.Label):
                check_label.set_line_wrap(True)
                check_label.set_xalign(0)
                check_label.set_max_width_chars(28)
            check.item_id = row["id"]
            check.item_label = row["label"]
            check.group_check = group_check
            check.page = page
            check.untimed = page == 1 and not row["timed"]
            check.base_ok = not row["skip"]
            check.base_tip = row["why"] or ""
            if row["skip"]:
                check.set_sensitive(False)
                check.set_tooltip_text(row["why"] or "这次不能清")
            check.connect("button-press-event", self.on_row_press)
            check.connect("toggled", self.on_row_toggled)
            branch = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=0)
            branch.get_style_context().add_class("trace-branch")
            branch.pack_start(check, False, False, 0)
            path = Gtk.Button.new_with_label(row["path"])
            path.set_relief(Gtk.ReliefStyle.NONE)
            path.set_halign(Gtk.Align.FILL)
            path.set_hexpand(True)
            path.set_margin_start(22)
            path.set_tooltip_text(row["path"] + "\n用文件管理器打开。系统目录会用管理员权限打开。")
            path_label = path.get_child()
            if isinstance(path_label, Gtk.Label):
                path_label.set_ellipsize(Pango.EllipsizeMode.MIDDLE)
                path_label.set_xalign(0)
                path_label.set_max_width_chars(24)
            path.connect("clicked", lambda _btn, p=row["path"]: open_trace_path(p))
            branch.pack_start(path, True, True, 0)
            if row["skip"] and row["why"]:
                why = Gtk.Label(xalign=0)
                why.set_margin_start(28)
                why.set_line_wrap(True)
                why.set_max_width_chars(28)
                why.set_text(row["why"])
                why.get_style_context().add_class("dim-label")
                branch.pack_start(why, False, False, 0)
            body.pack_start(branch, False, False, 0)
            self.checks.append(check)
            group_check.kids.append(check)
        revealer.add(body)
        outer.pack_start(catch, False, False, 0)
        outer.pack_start(revealer, False, False, 0)
        listing.pack_start(outer, False, False, 0)
        group_check.connect("toggled", self.on_group)
        self.groups.append(group_check)
        sensitive = [item for item in group_check.kids if item.get_sensitive()]
        if not sensitive:
            group_check.set_sensitive(False)
            group_check.set_tooltip_text("这一组这次都不能清")

    def set_open(self, revealer, arrow, opened):
        revealer.set_reveal_child(opened)
        arrow.set_text("▾" if opened else "▸")

    def on_head_scroll(self, event, revealer, arrow):
        direction = event.direction
        if direction == Gdk.ScrollDirection.SMOOTH:
            _ok, _dx, dy = event.get_scroll_deltas()
            if dy < 0:
                direction = Gdk.ScrollDirection.UP
            elif dy > 0:
                direction = Gdk.ScrollDirection.DOWN
            else:
                return False
        if direction == Gdk.ScrollDirection.UP:
            self.set_open(revealer, arrow, True)
            return True
        if direction == Gdk.ScrollDirection.DOWN:
            self.set_open(revealer, arrow, False)
            return True
        return False

    def on_group(self, group_check):
        if self._block:
            return
        want = group_check.get_active()
        self._block = True
        group_check.set_inconsistent(False)
        for check in group_check.kids:
            if check.get_sensitive():
                check.set_active(want)
        self._block = False

    def on_row_press(self, check, event):
        if event.button != 1 or not check.get_sensitive():
            return False
        shift = bool(event.state & Gdk.ModifierType.SHIFT_MASK)
        if not shift or self._anchor is None or self._anchor is check:
            self._anchor = check
            return False
        want = not check.get_active()
        start = self.checks.index(self._anchor)
        end = self.checks.index(check)
        lo, hi = min(start, end), max(start, end)
        self._block = True
        for item in self.checks[lo:hi + 1]:
            if item.get_sensitive():
                item.set_active(want)
        self._block = False
        self.refresh_groups()
        return True

    def on_row_toggled(self, check):
        if self._block:
            return
        self.refresh_group(check.group_check)

    def refresh_groups(self):
        for group_check in self.groups:
            self.refresh_group(group_check)

    def refresh_group(self, group_check):
        kids = [item for item in group_check.kids if item.get_sensitive()]
        if not kids:
            return
        on = sum(1 for item in kids if item.get_active())
        self._block = True
        group_check.set_inconsistent(False)
        group_check.set_active(on == len(kids))
        if 0 < on < len(kids):
            group_check.set_inconsistent(True)
        self._block = False

    def on_mode(self, *_args):
        self.passes.set_sensitive(self.shred_mode.get_active())

    def current_scope(self):
        if getattr(self, "scope_today", None) and self.scope_today.get_active():
            return "today"
        if getattr(self, "scope_day", None) and self.scope_day.get_active():
            return "24h"
        if getattr(self, "scope_week", None) and self.scope_week.get_active():
            return "7d"
        return "all"

    def on_scope(self, *_args):
        if self._block:
            return
        partial = self.current_scope() != "all"
        self._block = True
        for check in self.checks:
            if not check.untimed:
                continue
            if partial:
                check.set_active(False)
                check.set_sensitive(False)
                check.set_tooltip_text("这份没有逐条时间。选了日期不会整份删。要整份清，先选「全部」。")
            elif check.base_ok:
                check.set_sensitive(True)
                check.set_tooltip_text(check.base_tip)
        for group_check in self.groups:
            sensitive = [item for item in group_check.kids if item.get_sensitive()]
            group_check.set_sensitive(bool(sensitive))
            if not sensitive:
                group_check.set_inconsistent(False)
                group_check.set_active(False)
                group_check.set_tooltip_text("这一组这次都不能清")
            else:
                group_check.set_tooltip_text("")
        self._block = False
        self.refresh_groups()

    def set_all(self, on):
        page = self.book.get_current_page()
        self._block = True
        for check in self.checks:
            if check.page == page and check.get_sensitive():
                check.set_active(on)
        self._block = False
        self.refresh_groups()

    def on_start(self, *_args):
        chosen = [check for check in self.checks if check.get_active() and check.get_sensitive()]
        if not chosen:
            self.warn("先勾选要清的项。")
            return
        mode = "先覆盖再删除" if self.shred_mode.get_active() else "直接删除"
        names = "、".join(check.item_label for check in chosen[:8])
        if len(chosen) > 8:
            names += " 等"
        extra = ["此操作不可撤销。"]
        if any(check.page == 1 for check in chosen):
            scope_name = {
                "all": "全部时间",
                "today": "今天",
                "24h": "最近 24 小时",
                "7d": "最近 7 天",
            }[self.current_scope()]
            extra.insert(0, "登录和命令按「%s」。" % scope_name)
            hist = ("zsh-history", "zsh-history2", "bash-history", "fish-history", "less-history")
            if any(check.item_id in hist for check in chosen):
                extra.append("开着的终端退出时可能把命令写回去，清之前先关掉那些终端。")
            devices = ("usb-journal", "mount-journal", "dmesg-usb", "boot-device", "syslog-device", "usbguard-log")
            if any(check.item_id in devices for check in chosen):
                extra.append("设备插拔写在系统日志里，不能只删那几行。清这些项会清掉系统日志和当前内核缓冲。")
        if any(check.item_id in ("wps-recent", "lo-recent") for check in chosen):
            extra.append("最近名单会留下配置备份。")
        dialog = Gtk.MessageDialog(
            parent=self,
            modal=True,
            message_type=Gtk.MessageType.WARNING,
            buttons=Gtk.ButtonsType.OK_CANCEL,
            text="将%s %d 项。" % (mode, len(chosen)),
        )
        dialog.format_secondary_text(names + "\n" + "\n".join(extra))
        response = dialog.run()
        dialog.destroy()
        if response != Gtk.ResponseType.OK:
            return
        mode_key = "shred" if self.shred_mode.get_active() else "delete"
        passes = int(self.passes.get_value())
        with open(result_path, "w", encoding="utf-8") as handle:
            handle.write(mode_key + "\n")
            handle.write("%d\n" % passes)
            handle.write(self.current_scope() + "\n")
            for check in chosen:
                handle.write(check.item_id + "\n")
        self.saved = True
        self.destroy()

    def warn(self, text):
        dialog = Gtk.MessageDialog(
            parent=self,
            modal=True,
            message_type=Gtk.MessageType.INFO,
            buttons=Gtk.ButtonsType.OK,
            text=text,
        )
        dialog.run()
        dialog.destroy()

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

try:
    win = Chooser()
    win.show_all()
    Gtk.main()
except Exception as exc:
    print("图形界面不可用：%s" % exc, file=sys.stderr)
    sys.exit(1)
sys.exit(0 if win.saved else 2)
PY
	st=$?
	if [[ "$st" -eq 0 ]]; then
		read_choice "$result"
	fi
	rm -f -- "$items" "$result"
	return "$st"
}

choose_terminal() {
	local i n=0 pick typed idx
	local -a shown=()
	echo "图形窗口打不开。输入编号，空格或逗号分开。1-5 表示从 1 到 5。a 表示当前能清的全部。直接回车取消。"
	echo "登录和命令在同一份编号里。没有逐条时间的，选了日期也不会整份删。"
	echo "要先看路径，输入 o 再输入打开编号，例如 o 3。系统目录会用管理员权限打开。"
	echo
	for i in "${!ITEM_ID[@]}"; do
		if [[ "${ITEM_SKIP[i]}" -eq 1 ]]; then
			echo "    [跳过] ${ITEM_LABEL[i]}  ${ITEM_DETAIL[i]}  ${ITEM_WHY[i]}"
			continue
		fi
		n=$((n + 1))
		shown+=("${ITEM_ID[i]}")
		printf '%2d  %s  %s\n' "$n" "${ITEM_LABEL[i]}" "${ITEM_DETAIL[i]}"
		echo "    ${ITEM_PATH[i]}"
	done
	echo
	while true; do
		read -r -p "要清的编号: " pick || return 2
		[[ -n "$pick" ]] || return 2
		if [[ "$pick" == o\ * || "$pick" == O\ * ]]; then
			idx="${pick#* }"
			[[ "$idx" =~ ^[1-9][0-9]*$ ]] || { warn "打开编号写错了。"; continue; }
			(( idx >= 1 && idx <= ${#shown[@]} )) || { warn "没有这个编号。"; continue; }
			for i in "${!ITEM_ID[@]}"; do
				if [[ "${ITEM_ID[i]}" == "${shown[$((idx - 1))]}" ]]; then
					open_in_file_manager "${ITEM_PATH[i]}" || true
					break
				fi
			done
			continue
		fi
		break
	done
	SELECTED=()
	if [[ "$pick" == "a" || "$pick" == "A" ]]; then
		SELECTED=("${shown[@]}")
	else
		local token start end
		pick="${pick//,/ }"
		for token in $pick; do
			if [[ "$token" == *-* ]]; then
				start="${token%-*}"
				end="${token#*-}"
				[[ "$start" =~ ^[0-9]+$ && "$end" =~ ^[0-9]+$ ]] || die "区间写错了：$token"
				if (( start > end )); then
					local swap="$start"
					start="$end"
					end="$swap"
				fi
				(( start >= 1 && end <= ${#shown[@]} )) || die "没有这个区间：$token"
				while (( start <= end )); do
					SELECTED+=("${shown[$((start - 1))]}")
					start=$((start + 1))
				done
			else
				[[ "$token" =~ ^[0-9]+$ && "$token" -ge 1 && "$token" -le ${#shown[@]} ]] || die "没有这个编号：$token"
				SELECTED+=("${shown[$((token - 1))]}")
			fi
		done
	fi
	[[ ${#SELECTED[@]} -gt 0 ]] || return 2
	ask_scope || return 2
	if [[ -z "$MODE" ]]; then
		if confirm "先覆盖再删除？"; then
			MODE="shred"
			if [[ "$PASSES_SET" -eq 0 ]]; then
				read -r -p "覆盖几遍？直接回车是 30: " typed || return 2
				if [[ -n "$typed" ]]; then
					[[ "$typed" =~ ^[1-9][0-9]*$ ]] || die "覆盖遍数必须是正整数。"
					PASSES="$typed"
				fi
			fi
		else
			MODE="delete"
		fi
	fi
	echo "这次：$([[ "$MODE" == "shred" ]] && echo "先覆盖 ${PASSES} 遍再删除。" || echo "直接删除。")"
	confirm "确定清除刚选的 ${#SELECTED[@]} 项？" || return 2
}

ask_scope() {
	local id i need=0 typed
	for id in "${SELECTED[@]}"; do
		for i in "${!SESSION_ID[@]}"; do
			if [[ "${SESSION_ID[i]}" == "$id" ]]; then
				need=1
			fi
		done
	done
	if [[ "$need" -eq 0 ]]; then
		SCOPE="all"
		return 0
	fi
	echo "时间范围只作用于带逐条时间的记录。没有时间的不会被当成今天整份删掉。"
	echo "直接回车是全部。t 今天，d 最近 24 小时，w 最近 7 天。"
	read -r -p "时间范围: " typed || return 2
	case "$typed" in
	""|a|A|all) SCOPE="all" ;;
	t|T|today) SCOPE="today" ;;
	d|D|24h|24) SCOPE="24h" ;;
	w|W|7d|7) SCOPE="7d" ;;
	*) die "时间范围只能是回车、t、d、w。" ;;
	esac
}

filter_shell_history() {
	local path="$1" kind="$2" label="$3" removed kept st
	[[ -f "$path" && ! -L "$path" ]] || { warn "找不到 $label"; return 1; }
	if [[ "$SCOPE" == "all" ]]; then
		if [[ "$MODE" == "shred" ]]; then
			delete_file "$path" 0 || return 1
		else
			: >"$path" || { warn "清不掉 $label"; return 1; }
		fi
		log "已整份清掉 $label"
		return 0
	fi
	local out
	out="$(mktemp)"
	python3 - "$path" "$kind" "$SCOPE" "$MODE" "$PASSES" >"$out" <<'PY'
import os, sys, time
path, kind, scope, mode, passes = sys.argv[1:6]
passes = max(1, int(passes))
now = int(time.time())

def in_scope(ts):
    if ts <= 0:
        return False
    if scope == "24h":
        return now - 86400 <= ts <= now + 120
    if scope == "7d":
        return now - 7 * 86400 <= ts <= now + 120
    if scope == "today":
        lt = time.localtime(now)
        start = int(time.mktime((lt.tm_year, lt.tm_mon, lt.tm_mday, 0, 0, 0, lt.tm_wday, lt.tm_yday, lt.tm_isdst)))
        return start <= ts < start + 86400
    raise SystemExit(2)

def zsh_ts(raw):
    if not raw.startswith(b":"):
        return None
    head = raw[1:].split(b":", 1)[0].strip()
    if head.isdigit() and len(head) >= 9:
        return int(head)
    return None

def bash_ts(raw):
    text = raw.strip()
    if text.startswith(b"#") and text[1:].isdigit() and len(text) >= 11:
        return int(text[1:])
    return None

data = open(path, "rb").read()
lines = data.splitlines(keepends=True)
out = []
removed = 0
kept_n = 0

if kind == "zsh":
    if not any(zsh_ts(raw) is not None for raw in lines):
        raise SystemExit(3)
    for raw in lines:
        ts = zsh_ts(raw)
        if ts is not None and in_scope(ts):
            removed += 1
        else:
            out.append(raw)
            kept_n += 1
elif kind == "bash":
    if not any(bash_ts(raw) is not None for raw in lines):
        raise SystemExit(3)
    i = 0
    while i < len(lines):
        ts = bash_ts(lines[i])
        if ts is None:
            out.append(lines[i])
            kept_n += 1
            i += 1
            continue
        j = i + 1
        while j < len(lines) and bash_ts(lines[j]) is None:
            j += 1
        if in_scope(ts):
            removed += 1
        else:
            out.extend(lines[i:j])
            kept_n += 1
        i = j
elif kind == "fish":
    blocks = []
    cur = []
    for raw in lines:
        if raw.startswith(b"- cmd:") and cur:
            blocks.append(cur)
            cur = [raw]
        else:
            cur.append(raw)
    if cur:
        blocks.append(cur)
    saw = False
    for block in blocks:
        ts = None
        for raw in block:
            text = raw.strip()
            if text.startswith(b"when:"):
                num = text[5:].strip()
                if num.isdigit():
                    ts = int(num)
                    saw = True
        if ts is not None and in_scope(ts):
            removed += 1
        else:
            out.extend(block)
            kept_n += 1
    if not saw:
        raise SystemExit(3)
else:
    raise SystemExit(3)

if removed == 0:
    print("0 %d" % kept_n)
    raise SystemExit(0)

kept = b"".join(out)
with open(path, "r+b") as handle:
    if mode == "shred":
        for _ in range(passes):
            handle.seek(0)
            handle.write(os.urandom(len(data)))
            handle.flush()
            os.fsync(handle.fileno())
    handle.seek(0)
    handle.write(kept)
    handle.truncate(len(kept))
    handle.flush()
    os.fsync(handle.fileno())
print("%d %d" % (removed, kept_n))
PY
	st=$?
	if [[ "$st" -eq 3 ]]; then
		rm -f -- "$out"
		warn "$label 没有逐条时间，没有按天删。"
		return 1
	fi
	if [[ "$st" -ne 0 ]]; then
		rm -f -- "$out"
		warn "没能改 $label"
		return 1
	fi
	read -r removed kept <"$out" || true
	rm -f -- "$out"
	if [[ "${removed:-0}" -eq 0 ]]; then
		log "$label：这一档没有记录"
	else
		log "$label：去掉 ${removed} 条，留下 ${kept} 条"
	fi
}

filter_login() {
	local path="$1" kind="$2" label="$3" user removed st
	[[ "$CAN_CUPS" -eq 1 ]] || { warn "没有 sudo，清不了 $label"; return 1; }
	[[ -f "$path" && ! -L "$path" ]] || { warn "找不到 $label"; return 1; }
	user="$(trace_user)"
	removed="$(run_sudo python3 - "$path" "$kind" "$SCOPE" "$MODE" "$PASSES" "$user" <<'PY'
import os, sys, time, pwd
path, kind, scope, mode, passes, user = sys.argv[1:7]
passes = max(1, int(passes))
now = int(time.time())

def in_scope(ts):
    if scope == "all":
        return True
    if ts <= 0:
        return False
    if scope == "24h":
        return now - 86400 <= ts <= now + 120
    if scope == "7d":
        return now - 7 * 86400 <= ts <= now + 120
    if scope == "today":
        lt = time.localtime(now)
        start = int(time.mktime((lt.tm_year, lt.tm_mon, lt.tm_mday, 0, 0, 0, lt.tm_wday, lt.tm_yday, lt.tm_isdst)))
        return start <= ts < start + 86400
    raise SystemExit(2)

if kind == "lastlog":
    uid = pwd.getpwnam(user).pw_uid
    rec = 292
    off = uid * rec
    size = os.path.getsize(path)
    if off + rec > size:
        print(0)
        raise SystemExit(0)
    with open(path, "r+b") as handle:
        handle.seek(off)
        slot = handle.read(rec)
        ts = int.from_bytes(slot[:4], "little")
        if ts == 0 or not in_scope(ts):
            print(0)
            raise SystemExit(0)
        if mode == "shred":
            for _ in range(passes):
                handle.seek(off)
                handle.write(os.urandom(rec))
                handle.flush()
                os.fsync(handle.fileno())
        handle.seek(off)
        handle.write(b"\0" * rec)
        handle.flush()
        os.fsync(handle.fileno())
    print(1)
    raise SystemExit(0)

rec_size = 384
login_types = {6, 7, 8}
data = open(path, "rb").read()
if len(data) % rec_size:
    sys.stderr.write("登录记录长度对不上，没有改。\n")
    raise SystemExit(1)
out = bytearray()
removed = 0
for i in range(0, len(data), rec_size):
    rec = data[i:i + rec_size]
    ut_type = int.from_bytes(rec[0:2], "little")
    name = rec[44:76].split(b"\0", 1)[0].decode("utf-8", "replace")
    ts = int.from_bytes(rec[340:344], "little")
    if ut_type in login_types and name == user and in_scope(ts):
        removed += 1
    else:
        out += rec
if removed == 0:
    print(0)
    raise SystemExit(0)
with open(path, "r+b") as handle:
    if mode == "shred":
        for _ in range(passes):
            handle.seek(0)
            handle.write(os.urandom(len(data)))
            handle.flush()
            os.fsync(handle.fileno())
    handle.seek(0)
    handle.write(out)
    handle.truncate(len(out))
    handle.flush()
    os.fsync(handle.fileno())
print(removed)
PY
)"
	st=$?
	[[ "$st" -eq 0 ]] || { warn "没能改 $label"; return 1; }
	if [[ "${removed:-0}" -eq 0 ]]; then
		log "$label：这一档没有记录"
	else
		log "$label：去掉 ${removed} 条"
	fi
}

wipe_one_root_file() {
	local f="$1"
	[[ -f "$f" && ! -L "$f" ]] || return 0
	if [[ "$MODE" == "shred" ]]; then
		run_sudo shred -n "$PASSES" -u -- "$f" || run_sudo rm -f -- "$f" || return 1
	else
		run_sudo rm -f -- "$f" || return 1
	fi
}

clean_system_journal() {
	local label="$1" f
	[[ "$CAN_CUPS" -eq 1 ]] || { warn "没有 sudo，清不了 $label"; return 1; }
	if [[ "$SCOPE" != "all" ]]; then
		warn "$label 不能按天删。系统日志不能按条去掉插拔记录。"
		return 1
	fi
	if [[ "$JOURNAL_CLEANED" -eq 1 ]]; then
		log "$label：系统日志这次已经清过。"
		return 0
	fi
	run_sudo journalctl --rotate >/dev/null 2>&1 || true
	while IFS= read -r -d '' f; do
		wipe_one_root_file "$f" || { warn "没能清掉 $f"; return 1; }
	done < <(run_sudo find /var/log/journal /run/log/journal -type f \( -name '*.journal' -o -name '*.journal~' \) -print0 2>/dev/null)
	run_sudo systemctl restart systemd-journald >/dev/null 2>&1 || {
		warn "系统日志文件清了，但 journald 没能重新起来。"
		return 1
	}
	JOURNAL_CLEANED=1
	log "已清掉系统日志。$label 写在里面，不能只删那几行。"
}

clean_dmesg_usb() {
	local label="$1"
	[[ "$CAN_CUPS" -eq 1 ]] || { warn "没有 sudo，清不了 $label"; return 1; }
	if [[ "$SCOPE" != "all" ]]; then
		warn "$label 只能整份清。"
		return 1
	fi
	run_sudo dmesg -C >/dev/null 2>&1 || { warn "没能清 $label"; return 1; }
	log "已清掉 $label"
}

filter_device_text() {
	local label="$1"
	shift
	local f removed
	[[ "$CAN_CUPS" -eq 1 ]] || { warn "没有 sudo，清不了 $label"; return 1; }
	if [[ "$SCOPE" != "all" ]]; then
		warn "$label 只能整份去掉这些行。"
		return 1
	fi
	for f in "$@"; do
		[[ -f "$f" && ! -L "$f" ]] || continue
		removed="$(run_sudo python3 - "$f" "$MODE" "$PASSES" <<'PY'
import os, sys, re
path, mode, passes = sys.argv[1:4]
passes = max(1, int(passes))
pat = re.compile(rb"usb|udisks|Mass Storage|/media/", re.I)
data = open(path, "rb").read()
lines = data.splitlines(keepends=True)
kept = [raw for raw in lines if not pat.search(raw)]
removed = len(lines) - len(kept)
print(removed)
if removed == 0:
    raise SystemExit(0)
kept_b = b"".join(kept)
with open(path, "r+b") as handle:
    if mode == "shred":
        for _ in range(passes):
            handle.seek(0)
            handle.write(os.urandom(len(data)))
            handle.flush()
            os.fsync(handle.fileno())
    handle.seek(0)
    handle.write(kept_b)
    handle.truncate(len(kept_b))
    handle.flush()
    os.fsync(handle.fileno())
PY
)" || { warn "没能改 $f"; return 1; }
		if [[ "${removed:-0}" -gt 0 ]]; then
			log "$f：去掉 ${removed} 条设备记录"
		fi
	done
	log "已处理 $label"
}

apply_session() {
	local id="$1" i kind
	for i in "${!SESSION_ID[@]}"; do
		[[ "${SESSION_ID[i]}" == "$id" ]] || continue
		[[ "${SESSION_SKIP[i]}" -eq 0 ]] || return 0
		kind="${SESSION_KIND[i]}"
		case "$kind" in
		zsh|bash|fish|less)
			if [[ "$SCOPE" != "all" && "${SESSION_TIMED[i]}" -eq 0 ]]; then
				warn "${SESSION_LABEL[i]} 没有逐条时间，没有按天删。"
				return 1
			fi
			filter_shell_history "${SESSION_PATH[i]}" "$kind" "${SESSION_LABEL[i]}"
			return $?
			;;
		hosts)
			if [[ "$SCOPE" != "all" ]]; then
				warn "${SESSION_LABEL[i]} 没有日期，没有按天删。"
				return 1
			fi
			remove_file "${SESSION_PATH[i]}" "${SESSION_LABEL[i]}"
			return $?
			;;
		utmp|lastlog)
			filter_login "${SESSION_PATH[i]}" "$kind" "${SESSION_LABEL[i]}"
			return $?
			;;
		journal)
			clean_system_journal "${SESSION_LABEL[i]}"
			return $?
			;;
		dmesg)
			clean_dmesg_usb "${SESSION_LABEL[i]}"
			return $?
			;;
		devlog)
			if [[ "$id" == "boot-device" ]]; then
				filter_device_text "${SESSION_LABEL[i]}" /var/log/boot.log /var/log/boot.log.1 /var/log/boot.log.2 /var/log/boot.log.3 /var/log/boot.log.4 /var/log/boot.log.5 /var/log/boot.log.6 /var/log/boot.log.7
			else
				filter_device_text "${SESSION_LABEL[i]}" /var/log/kern.log /var/log/kern.log.1 /var/log/syslog /var/log/syslog.1 /var/log/messages /var/log/daemon.log /var/log/user.log
			fi
			return $?
			;;
		file)
			remove_file "${SESSION_PATH[i]}" "${SESSION_LABEL[i]}"
			return $?
			;;
		dir)
			remove_tree "${SESSION_PATH[i]}" "${SESSION_LABEL[i]}"
			return $?
			;;
		rootdir)
			remove_tree "${SESSION_PATH[i]}" "${SESSION_LABEL[i]}" 1
			return $?
			;;
		*)
			return 1
			;;
		esac
	done
	return 2
}

apply_selected() {
	local status=0 id i
	for id in "${SELECTED[@]}"; do
		local st=0
		case "$id" in
		wps-backup) remove_tree "$WPS_DIR" "WPS 自动备份" || status=1 ;;
		wps-recent) strip_recent "$OFFICE_CONF" || status=1 ;;
		lo-backup) remove_tree "$LO_DIR" "LibreOffice 备份" || status=1 ;;
		lo-recent) strip_lo_history "$LO_XCU" || status=1 ;;
		cups-jobs) remove_tree /var/spool/cups "打印机任务" 1 || status=1 ;;
		cups-logs) remove_tree /var/log/cups "打印机日志" 1 || status=1 ;;
		extra:*)
			i="${id#extra:}"
			[[ "$i" =~ ^[0-9]+$ ]] || status=1
			[[ "${EXTRA_SKIP[i]:-1}" -eq 0 ]] || continue
			if [[ "${EXTRA_KIND[i]}" == "dir" ]]; then
				remove_tree "${EXTRA_PATH[i]}" "${EXTRA_LABEL[i]}" || status=1
			else
				remove_file "${EXTRA_PATH[i]}" "${EXTRA_LABEL[i]}" || status=1
			fi
			;;
		*)
			apply_session "$id"
			st=$?
			if [[ "$st" -ne 0 ]]; then
				status=1
			fi
			;;
		esac
	done
	return "$status"
}

usage() {
	cat <<EOF
用法: sudo $(basename "$0") [--check] [--shred] [--passes 遍数] [--delete] [--open 路径] [--undo]

推荐用 sudo 运行。这时会同时检查当前用户和系统痕迹。
没有 sudo 也能运行，但只能清当前用户，打印机、登录记录、设备插拔会跳过。

直接运行是交互：先列出痕迹，再勾选，再问直接删除还是先覆盖再删除。
覆盖遍数直接回车是 30。
--check 只列出，不删。列出后可以输入编号，用文件管理器打开路径。
--open 路径：直接打开这个路径。系统目录会用管理员权限打开。
窗口里点路径也可以打开。

有图形界面时会打开窗口，有三页。同一软件折成一组，标题上的勾选这一组。
顶栏的全选只作用于当前这一页。
展开后可以单选；按住 Shift 再点，选中两点之间。
滚轮只在三角形上：向上展开，向下收起。
没有图形界面时，输入编号。1-5 表示从 1 到 5，a 表示全部。
选了登录或命令记录后，时间范围：回车是全部，t 今天，d 最近 24 小时，w 最近 7 天。

办公软件这一页：
  系统最近文档、文本编辑器最近文档和草稿、gedit 打开记录
  回收站、缩略图
  WPS 自动备份、最近文件名、缓存、临时文件（云文档和模板不动）
  LibreOffice 备份和最近文档
  Typora 未保存稿、备份、最近文件
  Cursor / Trae / VS Code / JetBrains 的本地历史
  百度网盘最近文件记录（已经下载的文件不动）
  GNOME 文件名索引（tracker / localsearch）。清掉后搜索会重建
  打印机任务和 CUPS 日志（要 root）

登录和命令这一页：
  bash、zsh、fish、less 的命令记录
  SSH 连过的主机（known_hosts）。没有日期，只能整份清
  成功登录、失败登录、最后一次登录（要 root，只清当前用户）
  USB 插拔、磁盘挂载、当前内核缓冲、开机日志里的设备记录（要 root）
命令记录只有文件里真有逐条时间才能按天。没有时间的，选了日期会变灰，不会整份删。
设备插拔写在 systemd 日志里，不能按条删。清插拔会清掉系统日志。

部分使用记录这一页（默认都不勾）：
  vim 打开记录、wget 访问过的站点、文件管理器记过的位置、剪贴板
  系统里保存的密码
  Chrome 的浏览记录、网站登录、已存密码、自动填写（书签文件不动）
  Firefox 的历史和书签（在同一个库里）、网站登录、表单、已存密码
  微信、Telegram、QQ、Thunderbird、Evolution 的聊天或邮件本体
  最近访问位置里会有 U 盘卷名和手机型号

不碰 WPS 云文档、模板、打印成 PDF 的 ~/PDF、SSH 私钥、authorized_keys、Chrome 书签文件。
没有保密虚拟机、文件只能在本机处理时，处理完跑这份脚本，是底线做法。
窗口大小记在 ~/.config/privacy-traces.geom，删掉这个文件就回到默认大小。
EOF
}

parse_args() {
	local check=0
	while [[ $# -gt 0 ]]; do
		case "$1" in
		-h|--help|help)
			usage
			exit 0
			;;
		--undo|undo)
			remove_bleachbit_cleaner
			exit 0
			;;
		--check|--status|status|check)
			check=1
			;;
		--shred|shred)
			ASK_SHRED=1
			MODE="shred"
			;;
		--delete|delete)
			ASK_DELETE=1
			MODE="delete"
			;;
		--passes)
			shift
			[[ -n "${1:-}" ]] || die "--passes 后面要跟正整数。"
			[[ "$ASK_DELETE" -eq 1 ]] && die "--delete 不用写遍数。"
			PASSES="$1"
			PASSES_SET=1
			ASK_SHRED=1
			MODE="shred"
			;;
		--open)
			shift
			[[ -n "${1:-}" ]] || die "--open 后面要跟路径。"
			OPEN_PATH="$1"
			;;
		--apply|apply)
			;;
		*)
			die "未知参数: $1（见 --help）"
			;;
		esac
		shift
	done
	if [[ "$ASK_SHRED" -eq 1 && "$ASK_DELETE" -eq 1 ]]; then
		die "--shred 和 --delete 不能一起用。"
	fi
	[[ "$PASSES" =~ ^[1-9][0-9]*$ ]] || die "覆盖遍数必须是正整数。"
	return "$check"
}

main() {
	local check=0
	parse_args "$@"
	check=$?
	command -v python3 >/dev/null 2>&1 || die "找不到 python3。"
	if [[ -n "$OPEN_PATH" ]]; then
		open_in_file_manager "$OPEN_PATH"
		exit $?
	fi
	announce_mode "$@"
	scan
	print_plan
	if [[ "$check" -eq 1 ]]; then
		prompt_open_paths
		exit 0
	fi
	build_items
	if [[ "$(selectable_count)" -eq 0 ]]; then
		if [[ "$WPS_RUNNING" -eq 1 && "$RECENT_N" -gt 0 ]]; then
			echo "WPS 的最近文件名还在。先退出 WPS，再运行一次。"
		fi
		if [[ "$LO_RUNNING" -eq 1 && "$LO_HIST" -gt 0 ]]; then
			echo "LibreOffice 的最近文档还在。先退出 LibreOffice，再运行一次。"
		fi
		if [[ "$CAN_CUPS" -eq 0 ]]; then
			echo "系统痕迹这次没查。有 sudo 时请用: sudo $0"
		fi
		if ! pending_work; then
			echo "没有要清的痕迹。"
		fi
		exit 0
	fi
	local st=0
	if [[ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]]; then
		choose_gui || st=$?
		if [[ "$st" -eq 1 ]]; then
			warn "图形窗口打不开，改用编号选择。"
			choose_terminal || st=$?
		fi
	else
		choose_terminal || st=$?
	fi
	if [[ "$st" -eq 2 ]]; then
		echo "已取消。"
		exit 0
	fi
	[[ "$st" -eq 0 ]] || exit "$st"
	if [[ "$MODE" == "shred" ]]; then
		command -v shred >/dev/null 2>&1 || die "选了先覆盖再删除，但找不到 shred。"
	fi
	if apply_selected; then
		log "清完了。"
	else
		die "有的文件没删掉，请再看一遍上面的路径。"
	fi
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
	main "$@"
fi
