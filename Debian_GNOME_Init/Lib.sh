#!/bin/bash
: <<!说明
这里是函数库
依赖 GlobalVariables.sh
2025年 02月 12日 星期三 09:49:37 CST
!说明

#### 脚本内置函数调用

## 控制台颜色输出
# 红色：警告、重点
# 黄色：警告、一般打印
# 绿色：执行日志
# 蓝色、白色：常规信息
# 颜色colors
CDEF=" \033[0m"      # default color
CCIN=" \033[0;36m"   # info color
CGSC=" \033[0;32m"   # success color
CRER=" \033[0;31m"   # error color
CWAR=" \033[0;33m"   # warning color
b_CDEF=" \033[1;37m" # bold default color
b_CCIN=" \033[1;36m" # bold info color
b_CGSC=" \033[1;32m" # bold success color
b_CRER=" \033[1;31m" # bold error color
b_CWAR=" \033[1;33m"
# echo like ...  with  flag type  and display message  colors
# -s 绿
# -e 红
# -w 黄
# -i 蓝
prompt() {
	case ${1} in
	"-s" | "--success")
		echo -e "${b_CGSC}${@/-s/}${CDEF}"
		;; # print success message
	"-x" | "--exec")
		echo -e "日志：${b_CGSC}${@/-x/}${CDEF}"
		;; # print exec message
	"-e" | "--error")
		echo -e "${b_CRER}${@/-e/}${CDEF}"
		;; # print error message
	"-w" | "--warning")
		echo -e "${b_CWAR}${@/-w/}${CDEF}"
		;; # print warning message
	"-i" | "--info")
		echo -e "${b_CCIN}${@/-i/}${CDEF}"
		;; # print info message
	"-m" | "--msg")
		echo -e "信息：${b_CCIN}${@/-m/}${CDEF}"
		;;                                                 # print iinfo message
	"-k" | "--kv")                                      # 三个参数
		echo -e "${b_CCIN} ${2} ${b_CWAR} ${3} ${CDEF}" ;; # print success message
	*)
		echo -e "$@"
		;;
	esac
}

# 如果用户按下Ctrl+c
trap "onSigint" SIGINT
# 正常结束、失败退出都要撤掉息屏抑制。函数未启动时是空操作
trap "deploy_keep_awake_restore" EXIT

# 程序中断处理方法,包含正常退出该执行的代码
onSigint() {
	prompt -w "捕获到 Ctrl + C 中断信号..."
	onExit # TODO:中断后恢复正常退出的方法
	exit 1
}

# 部署期间抑制空闲息屏。后台包装进程盯着主脚本，主脚本没了抑制也会停。
DEPLOY_KEEP_AWAKE_PID=""

deploy_keep_awake_on() {
	[ "${SET_DEPLOY_KEEP_AWAKE:-1}" -eq 1 ]
}

deploy_keep_awake_restore() {
	local pid="${DEPLOY_KEEP_AWAKE_PID:-}"
	[ -n "$pid" ] || return 0
	DEPLOY_KEEP_AWAKE_PID=""
	if kill -0 "$pid" 2>/dev/null; then
		kill "$pid" 2>/dev/null || true
		wait "$pid" 2>/dev/null || true
	fi
}

deploy_keep_awake_begin() {
	local parent inhibitor_cmd

	if ! deploy_keep_awake_on; then
		prompt -m "部署期间不抑制息屏，按系统原来的空闲设置"
		return 0
	fi
	if [ -n "${DEPLOY_KEEP_AWAKE_PID:-}" ] && kill -0 "$DEPLOY_KEEP_AWAKE_PID" 2>/dev/null; then
		prompt -m "部署期间已抑制息屏"
		return 0
	fi
	if [ -z "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]; then
		prompt -w "没有图形会话，跳过抑制息屏"
		return 0
	fi
	if command -v gnome-session-inhibit >/dev/null 2>&1; then
		inhibitor_cmd=gnome
	elif command -v systemd-inhibit >/dev/null 2>&1; then
		inhibitor_cmd=systemd
	else
		prompt -w "没有 gnome-session-inhibit / systemd-inhibit，无法抑制息屏"
		return 0
	fi

	parent=$$
	prompt -x "部署期间保持屏幕不熄灭。结束或 Ctrl+C 后恢复"
	(
		ipid=""
		cleanup_inhibitor() {
			if [ -n "$ipid" ]; then
				kill "$ipid" 2>/dev/null || true
				wait "$ipid" 2>/dev/null || true
			fi
		}
		trap cleanup_inhibitor EXIT INT TERM
		if [ "$inhibitor_cmd" = gnome ]; then
			gnome-session-inhibit --app-id debian-gnome-init \
				--reason "Debian GNOME 部署进行中" \
				--inhibit idle --inhibit-only &
		else
			systemd-inhibit --what=idle --who="Debian GNOME Init" \
				--why="部署进行中，保持屏幕不熄灭" \
				--mode=block sleep infinity &
		fi
		ipid=$!
		while kill -0 "$parent" 2>/dev/null; do
			kill -0 "$ipid" 2>/dev/null || exit 0
			sleep 2
		done
	) >/dev/null 2>&1 &
	DEPLOY_KEEP_AWAKE_PID=$!
}

# 正常退出需要执行的
onExit() {
	deploy_keep_awake_restore
	# 先恢复 policy-rc.d，再撤掉临时免密 sudo，否则中断后 ClamAV 服务会一直被拦住
	deploy_clamav_defer_restore
	cancelTempSudoer
}

# 中途异常退出脚本要执行的 注意，检查点一后才能使用这个方法
quitThis() {
	onExit
	exit 1
}

beTempSudoer() {
	prompt -x "临时成为免密码sudoer……"
	# 临时加入sudoer所使用的语句
	TEMPORARILY_SUDOER_STRING="$USER ALL=(ALL)NOPASSWD:ALL"
	# 临时成为sudo用户
	# doAsRoot "echo '$TEMPORARILY_SUDOER_STRING' >> /etc/sudoers"
	doAsRoot "echo '$TEMPORARILY_SUDOER_STRING' > /etc/sudoers.d/temp_sudo"
}

cancelTempSudoer() {
	# 临时加入sudoer，退出时清除
	if [ $TEMPORARILY_SUDOER -eq 1 ]; then
		prompt -x "清除临时sudoer免密权限。"
		doAsRoot "rm /etc/sudoers.d/temp_sudo"
		if [ "$?" -ne 0 ]; then
			prompt -e "警告：未知错误，请手动删除 /etc/sudoers.d/temp_sudo "
		fi
		# # 获取最后一行
		# tail_sudo=$(sudo tail -n 1 /etc/sudoers)
		# if [ "$tail_sudo" = "$TEMPORARILY_SUDOER_STRING" ] >/dev/null; then
		#   # 删除最后一行
		#   sudo sed -i '$d' /etc/sudoers
		# else
		#   # 一般不会出现这个情况吧。。
		#   prompt -e "警告：未知错误，请手动删除 $TEMPORARILY_SUDOER_STRING "
		#   exit 1
		# fi
	fi
}

# 以root身份运行
# 工作目录:/root
doAsRoot() {
	# 如果当前是 root 用户，直接执行命令
	if [ "$(whoami)" == "root" ]; then
		eval "$1"
		return
	fi
	# 如果没有定义 root 密码且当前用户不是 sudo 用户，提示输入密码
	if [ -z "$ROOT_PASSWD" ] && [ "$IS_SUDOER" -ne 1 ]; then
		prompt -w "未在脚本里定义root用户密码，请输入root用户密码: "
		read -r input
		ROOT_PASSWD=$input
	fi
	# 检查 root 密码的有效性
	checkRootPasswd
	# 如果当前用户不是 root，切换为 root 用户执行命令
	echo "当前不是 root，正在切换为 root 用户..."
	echo "$ROOT_PASSWD" | su -c "$1" -l
}

# 检查root密码是否正确
checkRootPasswd() {
	# 下面不能有缩进！
	su - root <<! >/dev/null 2>/dev/null
$ROOT_PASSWD
pwd
!
	# echo $?
	if [ "$?" -ne 0 ]; then
		prompt -e "Root 用户密码不正确！"
		exit 1
	fi
}

## 询问函数 Yes:1 No:2 ???:5
: <<!询问函数
函数调用请使用：
comfirm "\e[1;33m? [y/N]\e[0m"
choice=$?
if [ $choice == 1 ];then
  yes
elif [ $choice == 2 ];then
  prompt -i "——————————  下一项  ——————————"
else
  prompt -e "ERROR:未知返回值!"
  exit 5
fi
!询问函数
comfirm() {
	flag=true
	ask=$1
	while $flag; do
		echo -e "$ask"
		read -r input
		if [ -z "${input}" ]; then
			# 默认选择N
			input='n'
		fi
		case $input in [yY][eE][sS] | [yY])
			return 1
			flag=false
			;;
		[nN][oO] | [nN])
			return 2
			flag=false
			;;
		*)
			prompt -w "Invalid option..."
			;;
		esac
	done
}

# 备份配置文件。先检查是否有bak结尾的备份文件，没有则创建，有则另外覆盖一个newbak文件。$1 :文件名
backupFile() {
	if [ -e "$1" ]; then
		# 如果是文件或目录，判断备份情况
		if [ -e "$1.bak" ]; then
			# 如果存在.bak备份，创建.newbak覆盖备份
			prompt -x "(sudo)正在备份 $1 到 $1.newbak (覆盖)"
			sudo cp -r "$1" "$1.newbak"
		else
			# 如果没有.bak备份，创建.bak备份
			prompt -x "(sudo)正在备份 $1 到 $1.bak"
			sudo cp -r "$1" "$1.bak"
		fi
	else
		# 如果目标文件或目录不存在
		prompt -e "没有 $1，不做备份"
	fi
}

# 检查点一改完源后的保留清单（modernize / 写入的官方源）。之后多出来的当第三方。
deploy_apt_keep_file() {
	printf '%s' "${DEPLOY_APT_KEEP_FILE:-${DEPLOY_SCRIPT_ROOT:-.}/.deploy_apt_keep}"
}

deploy_apt_snapshot_keep() {
	local keep f base
	keep=$(deploy_apt_keep_file)
	: >"$keep"
	for f in /etc/apt/sources.list.d/*; do
		[ -f "$f" ] || continue
		base=$(basename "$f")
		printf '%s\n' "$base" >>"$keep"
		prompt -k "保留源" "$base"
	done
	prompt -s "已记录检查点一之后的 APT 源: $keep"
}

deploy_apt_disable_third_party() {
	local keep f base
	keep=$(deploy_apt_keep_file)
	if [ ! -s "$keep" ]; then
		prompt -w "没有检查点一的源清单（$keep），不挪 sources.list.d，以免误删主库。"
		return 0
	fi
	addFolder /etc/apt/sources.list.d/backup
	for f in /etc/apt/sources.list.d/*; do
		[ -e "$f" ] || continue
		[ -d "$f" ] && continue
		base=$(basename "$f")
		if grep -qxF "$base" "$keep"; then
			continue
		fi
		prompt -x "挪走检查点一之后新增的源: $base"
		sudo mv "$f" /etc/apt/sources.list.d/backup/
	done
}

# 交互式安装（显示管理器 / apt-listchanges 等）必须连真实 TTY。
# 管道、tee、未 flush 的 script 都会让界面画不出来、按键进不去。
deploy_tty_ok() {
	[ -t 0 ] && [ -t 1 ] && [ -t 2 ]
}

deploy_is_resume_skip_confirm() {
	[ "${SET_DEPLOY_RESUME:-1}" -eq 1 ] && deploy_has_completed_jobs && [ "${SET_DEPLOY_SKIP_CONFIRM:-1}" -eq 1 ]
}

# 首次必须在终端输入 y；直接回车 = 取消。仅续跑可跳过。
deploy_confirm_start() {
	if deploy_is_resume_skip_confirm; then
		deploy_print_completed_jobs
		prompt -m "续跑：跳过「是否开始部署」确认"
		return 0
	fi
	if ! deploy_tty_ok; then
		prompt -e "首次部署必须在真实终端里确认（输入 y）。请在 GNOME 终端直接运行："
		prompt -w "bash Debian_13_GNOME_Setup.sh"
		exit 1
	fi
	comfirm "${1:-$'\e[1;31m输入 y 开始部署，直接回车取消 [y/N]\e[0m'}"
	local choice=$?
	if [ "$choice" -eq 1 ]; then
		prompt -m "开始部署……"
		return 0
	fi
	prompt -w "已取消。没看过 Config.sh 就先看再跑。"
	exit 0
}

deploy_print_preflight() {
	echo
	prompt -e "==================== 部署前确认（GNOME） ===================="
	prompt -w "这是 Debian 13 GNOME 一键部署，会改 APT、sudo、zsh、输入法、扩展等。"
	prompt -e "请用普通用户跑，不要 root。当前用户：$CURRENT_USER"
	prompt -k "桌面会话：" "${DESKTOP_SESSION:-未知}"
	prompt -k "是否 sudo 组成员：" "${is_sudoer:--}"
	prompt -k "当前 sudo 是否免密：" "${is_sudo_nopasswd:--}"
	if [ "${SET_SUDOER_NOPASSWD:-0}" -eq 1 ]; then
		prompt -w "Config：SET_SUDOER_NOPASSWD=1，将把当前用户设为 sudo 免密。"
	fi
	if [ "${SET_DEBCONF_PRESEED:-1}" -eq 1 ]; then
		prompt -w "Config：debconf 预填开启。答案清单：${SET_DEBCONF_PRESEED_FILE:-debconf.preseed}"
		if [ "${SET_DEBCONF_SILENT_DEFAULT:-0}" -eq 1 ]; then
			prompt -w "清单没有的题：用软件包默认值静默。"
		else
			prompt -w "清单没有的题：安装时继续弹出询问。"
		fi
	fi
	if [ "${SET_BASH_TO_ZSH:-0}" -eq 1 ]; then
		prompt -w "Config：会把 Bash 换成 Zsh（含 root）。"
	fi
	if [ "${SET_TRIM_L10N:-1}" -eq 1 ]; then
		prompt -w "Config：语言包只留英文和当前 locale，其余卸载，避免以后升级反复解压。"
	fi
	if dpkg-query -W -f='${Status}' raspi-firmware 2>/dev/null | grep -q "install ok installed"; then
		prompt -e "检测到 raspi-firmware。Debian 12+ 系统升级经常被它搞挂。"
		prompt -w "建议先另开终端执行： sudo apt purge raspi-firmware"
	fi
	if [ "${IS_SUDOER:-0}" -ne 1 ] && [ -z "${ROOT_PASSWD:-}" ]; then
		prompt -w "你不在 sudo 组，且未设置 ROOT_PASSWD。确认后会要 root 密码。"
	fi
	prompt -w "直接跑本脚本可以，但请确认已经看过 Config.sh。"
	prompt -e "=============================================================="
	echo
}

# 确认前做能做的检查：TTY、root 密码（若需要）
deploy_gnome_prepare() {
	if ! deploy_tty_ok && ! deploy_is_resume_skip_confirm; then
		prompt -e "没有交互终端。确认部署、缺答案补问、黑名单稍后安装都会卡住。"
		prompt -w "请在 GNOME 终端运行： bash Debian_13_GNOME_Setup.sh"
		exit 1
	fi
	if [ "${IS_SUDOER:-0}" -ne 1 ] && [ -z "${ROOT_PASSWD:-}" ]; then
		if ! deploy_tty_ok; then
			prompt -e "需要 root 密码，但当前无终端。"
			exit 1
		fi
		prompt -w "未在 Config.sh / 环境变量里设置 ROOT_PASSWD，请输入 root 密码: "
		read -r ROOT_PASSWD
		checkRootPasswd
		prompt -s "root 密码可用"
	fi
}

deploy_prepare_interactive() {
	if ! deploy_tty_ok; then
		prompt -e "stdin/stdout/stderr 不是终端。debconf / pager / ncurses 无法显示，也无法接收按键。"
		prompt -w "请直接在终端运行：bash Debian_13_GNOME_Setup.sh（不要再套一层管道或无 -t 的 ssh）"
		return 1
	fi
	# 只有 Config 打开「默认选项静默」时，主流程才 noninteractive
	if deploy_debconf_silent_default && [ "${DEPLOY_APT_FORCE_INTERACTIVE:-0}" -eq 0 ]; then
		export DEBIAN_FRONTEND=noninteractive
		export DEBIAN_PRIORITY="${DEBIAN_PRIORITY:-high}"
		export APT_LISTCHANGES_FRONTEND=none
		export APT_LISTBUGS_FRONTEND=none
		export TERM="${TERM:-xterm-256color}"
		return 0
	fi
	# 有 TTY 时禁止 noninteractive，否则显示管理器、黑名单 pager 等会静默卡住或乱选
	if [ -z "${DEBIAN_FRONTEND:-}" ] || [ "${DEBIAN_FRONTEND}" = "noninteractive" ]; then
		if command -v whiptail >/dev/null 2>&1 || command -v dialog >/dev/null 2>&1; then
			export DEBIAN_FRONTEND=dialog
		else
			export DEBIAN_FRONTEND=readline
		fi
	fi
	unset APT_LISTCHANGES_FRONTEND APT_LISTBUGS_FRONTEND
	export TERM="${TERM:-xterm-256color}"
	return 0
}

deploy_debconf_preseed_on() {
	[ "${SET_DEBCONF_PRESEED:-1}" -eq 1 ]
}

deploy_debconf_silent_default() {
	deploy_debconf_preseed_on && [ "${SET_DEBCONF_SILENT_DEFAULT:-0}" -eq 1 ]
}

# 读 debconf 当前值。包未装或从未回答时返回空。
deploy_debconf_value() {
	local owner="$1"
	local question="$2"
	sudo debconf-show "$owner" 2>/dev/null | awk -v q="$question" '
		{
			line = $0
			sub(/^[*[:space:]]+/, "", line)
			n = index(line, ":")
			if (n == 0) next
			name = substr(line, 1, n - 1)
			if (name == q) {
				print substr(line, n + 2)
				exit
			}
		}
	'
}

deploy_debconf_set() {
	local owner="$1"
	local question="$2"
	local type="$3"
	local value="$4"
	printf '%s %s %s %s\n' "$owner" "$question" "$type" "$value" | sudo debconf-set-selections
}

deploy_pkg_installed() {
	local status
	status=$(dpkg-query -W -f='${Status}' "$1" 2>/dev/null || true)
	[[ "$status" == *"install ok installed"* ]]
}

# locales 的 config 会用 /etc/locale.gen 里未注释的行覆盖预填。
# 装了 locales-all 时 locale.gen 常常整份注释，只预填 zh_CN 不会真正改系统语言，
# 重新配置时还可能把 LANG 清掉，GNOME 会话就退回 C.UTF-8。
deploy_locale_available() {
	local want="$1"
	local name enc
	name="${want%%.*}"
	enc="${want#*.}"
	enc="$(printf '%s' "$enc" | tr '[:upper:]' '[:lower:]' | tr -d '-')"
	locale -a 2>/dev/null | grep -qiE "^${name}\.${enc}$"
}

deploy_locale_gen_enable() {
	local line="$1"
	local name esc
	name="${line%%[[:space:]]*}"
	esc="${name//./\\.}"
	[ -f /etc/locale.gen ] || return 0
	# locales-all 时 locale.gen 可能是指向 SUPPORTED 的符号链接，不要改它
	if [ -L /etc/locale.gen ]; then
		return 0
	fi
	if sudo grep -qE "^[#[:space:]]*${esc}([[:space:]]|$)" /etc/locale.gen; then
		sudo sed -i -E "s|^#[[:space:]]*(${esc}[[:space:]])|\1|" /etc/locale.gen
	elif ! sudo grep -qE "^${esc}([[:space:]]|$)" /etc/locale.gen; then
		printf '%s\n' "$line" | sudo tee -a /etc/locale.gen >/dev/null
	fi
}

deploy_locale_language_list() {
	local lang="$1"
	local base="${lang%%.*}"
	base="${base%%@*}"
	case "$base" in
		zh_CN|zh_SG) printf 'zh_CN:zh' ;;
		zh_TW) printf 'zh_TW:zh' ;;
		zh_HK) printf 'zh_HK:zh' ;;
		*) printf '%s' "$base" ;;
	esac
}

deploy_accounts_set_language() {
	local user="$1"
	local lang="$2"
	local f="/var/lib/AccountsService/users/$user"
	sudo mkdir -p /var/lib/AccountsService/users
	if [ -f "$f" ]; then
		if sudo grep -q '^Languages=' "$f"; then
			sudo sed -i "s|^Languages=.*|Languages=${lang};|" "$f"
		elif sudo grep -q '^\[User\]' "$f"; then
			sudo sed -i "/^\[User\]/a Languages=${lang};" "$f"
		else
			printf '\n[User]\nLanguages=%s;\n' "$lang" | sudo tee -a "$f" >/dev/null
		fi
	else
		printf '[User]\nLanguages=%s;\nSystemAccount=false\n' "$lang" | sudo tee "$f" >/dev/null
		sudo chmod 600 "$f"
	fi
}

# 真正生成 locale、写入系统默认语言，并让当前用户下次登录进入该语言。
deploy_apply_locale() {
	local lang extra item line generated=""
	local language_list uid bus
	lang="${SET_SYSTEM_LOCALE:-zh_CN.UTF-8}"
	extra="${SET_SYSTEM_LOCALE_EXTRA:-en_US.UTF-8}"
	language_list="$(deploy_locale_language_list "$lang")"

	if [ "${SET_APPLY_LOCALE:-1}" -ne 1 ]; then
		prompt -m "SET_APPLY_LOCALE=0：不改系统语言。"
		return 0
	fi

	prompt -x "设置系统语言为 ${lang}"

	if ! deploy_pkg_installed locales; then
		prompt -w "未安装 locales，跳过语言设置"
		return 0
	fi

	for item in $extra "$lang"; do
		[ -n "$item" ] || continue
		case " $generated " in
			*" $item "*) continue ;;
		esac
		generated="$generated $item"
		case "$item" in
			*.*) line="$item ${item#*.}" ;;
			*) line="$item UTF-8" ;;
		esac
		deploy_locale_gen_enable "$line"
	done

	if deploy_pkg_installed locales-all; then
		prompt -m "已安装 locales-all，跳过 locale-gen"
	else
		sudo locale-gen || prompt -w "locale-gen 未完全成功"
	fi

	if ! deploy_locale_available "$lang"; then
		prompt -w "系统里还没有 ${lang}，桌面可能仍是英文或 C.UTF-8"
	fi

	# 先改 locale.gen，再写 debconf，避免下次 locales 重新配置又读到空选择
	generated="$(printf '%s\n' $extra "$lang" | awk 'NF && !seen[$0]++ {
		enc = ($0 ~ /\./) ? substr($0, index($0, ".") + 1) : "UTF-8"
		printf "%s%s %s", (n++ ? ", " : ""), $0, enc
	}')"
	deploy_debconf_set locales locales/locales_to_be_generated multiselect "$generated"
	deploy_debconf_set locales locales/default_environment_locale select "$lang"

	if command -v update-locale >/dev/null 2>&1; then
		sudo update-locale "LANG=$lang" "LANGUAGE=$language_list" || \
			sudo update-locale "LANG=$lang" || prompt -w "update-locale 失败"
	fi
	if command -v localectl >/dev/null 2>&1; then
		sudo localectl set-locale "LANG=$lang" "LANGUAGE=$language_list" || \
			sudo localectl set-locale "LANG=$lang" || prompt -w "localectl 设置语言失败"
	fi

	if [ -n "${CURRENT_USER:-}" ] && [ "$CURRENT_USER" != "root" ]; then
		deploy_accounts_set_language "$CURRENT_USER" "$lang"
		uid="$(id -u "$CURRENT_USER" 2>/dev/null || true)"
		bus="/run/user/${uid}/bus"
		if [ -n "$uid" ] && [ -S "$bus" ] && command -v gsettings >/dev/null 2>&1; then
			sudo -u "$CURRENT_USER" env \
				XDG_RUNTIME_DIR="/run/user/$uid" \
				DBUS_SESSION_BUS_ADDRESS="unix:path=$bus" \
				gsettings set org.gnome.system.locale region "$lang" >/dev/null 2>&1 || true
		fi
		if [ -d "/home/$CURRENT_USER/.config" ]; then
			printf '%s\n' "${lang%%.*}" | sudo tee "/home/$CURRENT_USER/.config/user-dirs.locale" >/dev/null
			sudo chown "$CURRENT_USER:$CURRENT_USER" "/home/$CURRENT_USER/.config/user-dirs.locale"
		fi
	fi

	prompt -s "系统语言已设为 ${lang}。已经登录的桌面要注销再登录才会切换。"
}

# ---------- 多语言包：只留英文和当前 locale ----------
DEPLOY_L10N_PIN="/etc/apt/preferences.d/debian-gnome-init-l10n"

deploy_l10n_norm() {
	local s="${1,,}"
	s="${s%%.*}"
	s="${s%%@*}"
	s="${s//_/-}"
	case "$s" in
		zh|zh-cn|zh-sg|zh-hans|zhcn) s="zh-cn" ;;
		zh-tw|zhtw|zh-hant) s="zh-tw" ;;
		zh-hk|zhhk) s="zh-hk" ;;
		c|posix|c-utf-8) s="" ;;
	esac
	printf '%s' "$s"
}

# 当前要保留的 locale 语言代码（不含英文；英文一律保留）
deploy_l10n_keep_codes() {
	local raw="" line key val code
	local -a raws=()
	raws+=("${LC_ALL:-}" "${LC_MESSAGES:-}" "${LANG:-}")
	if [ -n "${LANGUAGE:-}" ]; then
		IFS=': ' read -ra _l10n_langs <<<"$LANGUAGE"
		raws+=("${_l10n_langs[@]}")
	fi
	if [ -r /etc/default/locale ]; then
		while IFS= read -r line || [ -n "$line" ]; do
			case "$line" in
				\#*|"") continue ;;
			esac
			key="${line%%=*}"
			val="${line#*=}"
			val="${val%\"}"
			val="${val#\"}"
			case "$key" in
				LANG|LANGUAGE|LC_ALL|LC_MESSAGES)
					IFS=': ' read -ra _l10n_langs <<<"$val"
					raws+=("${_l10n_langs[@]}")
					;;
			esac
		done </etc/default/locale
	fi
	if [ -n "${SET_TRIM_L10N_EXTRA:-}" ]; then
		# shellcheck disable=SC2086
		raws+=(${SET_TRIM_L10N_EXTRA})
	fi
	for raw in "${raws[@]+"${raws[@]}"}"; do
		code=$(deploy_l10n_norm "$raw")
		[ -n "$code" ] || continue
		case "$code" in
			en|en-*) continue ;;
		esac
		printf '%s\n' "$code"
		# zh-cn 同时认 manpages-zh 这种短代码；其它语言也认主码，如 de-de -> de
		case "$code" in
			zh-cn) printf '%s\n' "zh" "zh-hans" ;;
			zh-tw|zh-hk) ;;
			*-*) printf '%s\n' "${code%%-*}" ;;
		esac
	done | awk 'NF && !seen[$0]++'
}

deploy_l10n_lang_kept() {
	local lang="$1" code
	lang=$(deploy_l10n_norm "$lang")
	[ -n "$lang" ] || return 1
	case "$lang" in
		en|en-*) return 0 ;;
	esac
	if [ -z "${DEPLOY_L10N_KEEP_CACHE+x}" ]; then
		DEPLOY_L10N_KEEP_CACHE=$(deploy_l10n_keep_codes)
	fi
	while IFS= read -r code; do
		[ -n "$code" ] || continue
		# 短代码 zh 只匹配自身，避免把 zh-tw 算进简体
		if [ "$lang" = "$code" ]; then
			return 0
		fi
		if [ "${#code}" -gt 2 ] && [[ "$lang" == "$code"-* ]]; then
			return 0
		fi
		# de 匹配 de-at / de-de-frami；zh 不走这条，免得繁体被留下
		if [ "$code" != "zh" ] && [ "${#code}" -le 3 ] && [[ "$lang" == "$code"-* ]]; then
			return 0
		fi
	done <<<"$DEPLOY_L10N_KEEP_CACHE"
	return 1
}

# 若是语言包，打印其语言代码；否则失败
deploy_l10n_pkg_lang() {
	local pkg="$1" lang=""
	case "$pkg" in
		hunspell|hunspell-dictionary|hyphen-show|mythes|aspell|aspell-doc|\
		manpages|manpages-dev|manpages-posix|manpages-posix-dev|\
		libreoffice-help-common|*-l10n-common)
			return 1
			;;
		*-l10n-all)
			printf '%s' "all"
			return 0
			;;
		*-l10n-*)
			lang="${pkg##*-l10n-}"
			;;
		libreoffice-help-*)
			lang="${pkg#libreoffice-help-}"
			;;
		gimp-help-*)
			lang="${pkg#gimp-help-}"
			;;
		hunspell-dictionary-*)
			lang="${pkg#hunspell-dictionary-}"
			;;
		hunspell-*)
			lang="${pkg#hunspell-}"
			;;
		hyphen-*)
			lang="${pkg#hyphen-}"
			;;
		mythes-*)
			lang="${pkg#mythes-}"
			;;
		aspell-*)
			lang="${pkg#aspell-}"
			;;
		manpages-*-dev)
			lang="${pkg#manpages-}"
			lang="${lang%-dev}"
			;;
		manpages-*)
			lang="${pkg#manpages-}"
			;;
		*)
			return 1
			;;
	esac
	[ -n "$lang" ] || return 1
	# 语言代码一般是 en / zh-cn / de-de-frami 这种
	[[ "$lang" =~ ^[a-z]{2,3}([+-][a-z0-9]+)*$ ]] || return 1
	printf '%s' "$lang"
}

deploy_l10n_list_unwanted() {
	local pkg lang
	while IFS= read -r pkg; do
		[ -n "$pkg" ] || continue
		lang=$(deploy_l10n_pkg_lang "$pkg") || continue
		if [ "$lang" = "all" ] || ! deploy_l10n_lang_kept "$lang"; then
			printf '%s\n' "$pkg"
		fi
	done
}

deploy_l10n_write_pin() {
	local tmp pkg
	tmp=$(mktemp)
	{
		echo "# Generated by Debian_GNOME_Init. Keep English + locale language packs."
		echo "# Disable with SET_TRIM_L10N=0 and remove this file."
		apt-cache pkgnames 2>/dev/null | deploy_l10n_list_unwanted | sort -u | while IFS= read -r pkg; do
			[ -n "$pkg" ] || continue
			printf 'Package: %s\nPin: release *\nPin-Priority: -1\n\n' "$pkg"
		done
	} >"$tmp"
	sudo install -m 644 "$tmp" "$DEPLOY_L10N_PIN"
	rm -f "$tmp"
}

deploy_l10n_clear_pin() {
	if [ -f "$DEPLOY_L10N_PIN" ]; then
		sudo rm -f "$DEPLOY_L10N_PIN"
		prompt -m "已去掉语言包 apt pin：$DEPLOY_L10N_PIN"
	fi
}

# 卸载非英文、非当前 locale 的语言包，并 pin 住避免下次升级装回来
deploy_trim_l10n() {
	local pkg lang
	local -a remove=()
	local -a batch=()
	local keep_show n i

	if [ "${SET_TRIM_L10N:-1}" -ne 1 ]; then
		prompt -m "SET_TRIM_L10N=0：不精简语言包。"
		deploy_l10n_clear_pin
		return 0
	fi

	unset DEPLOY_L10N_KEEP_CACHE
	keep_show=$(deploy_l10n_keep_codes | tr '\n' ' ')
	DEPLOY_L10N_KEEP_CACHE=$(deploy_l10n_keep_codes)
	prompt -x "精简语言包：保留英文 + ${keep_show:-当前 locale}"

	while IFS= read -r pkg; do
		[ -n "$pkg" ] || continue
		deploy_pkg_installed "$pkg" || continue
		remove+=("$pkg")
	done < <(dpkg-query -W -f='${Package}\n' 2>/dev/null | deploy_l10n_list_unwanted | sort -u)

	deploy_l10n_write_pin
	prompt -m "已写入 apt pin，以后升级不会再拉回这些语言包。"

	n=${#remove[@]}
	if [ "$n" -eq 0 ]; then
		prompt -m "没有需要卸载的多余语言包。"
		return 0
	fi

	prompt -m "将卸载 ${n} 个多余语言包（保留英文和 locale）。"
	i=0
	while [ "$i" -lt "$n" ]; do
		batch=("${remove[@]:i:80}")
		doApt purge "${batch[@]}"
		i=$((i + 80))
	done
	prompt -s "语言包已精简。"
}

deploy_debconf_preseed_path() {
	local f="${SET_DEBCONF_PRESEED_FILE:-debconf.preseed}"
	if [[ "$f" != /* ]]; then
		f="${DEPLOY_SCRIPT_ROOT:-.}/$f"
	fi
	printf '%s' "$f"
}

deploy_debconf_preseed_files() {
	local main localf
	main=$(deploy_debconf_preseed_path)
	printf '%s\n' "$main"
	localf="${main}.local"
	if [ -f "$localf" ]; then
		printf '%s\n' "$localf"
	fi
}

# 清单里点名的软件包
deploy_debconf_preseed_owners() {
	local f
	while IFS= read -r f; do
		[ -f "$f" ] || continue
		awk '!/^[[:space:]]*#/ && NF >= 4 { print $1 }' "$f"
	done < <(deploy_debconf_preseed_files) | awk 'NF && !seen[$0]++'
}

deploy_debconf_apply_file() {
	local f="$1"
	if [ ! -f "$f" ]; then
		prompt -e "找不到 debconf 预填清单：$f"
		return 1
	fi
	if ! debconf-set-selections -c "$f"; then
		prompt -e "预填清单格式不对：$f"
		prompt -w "每行应为：软件包名 问题名 类型 答案"
		return 1
	fi
	prompt -x "读取预填清单：$f"
	awk '!/^[[:space:]]*#/ && NF >= 4 { print }' "$f" | while IFS= read -r line; do
		prompt -k "  " "$line"
	done
	sudo debconf-set-selections "$f"
}

# 已有答案但还没标成已回答的，保持原值并标 seen，避免升级再问。
deploy_debconf_keep_existing_seen() {
	local line owner question type value
	while IFS=$'\t' read -r owner question type value; do
		[ -n "$question" ] || continue
		deploy_debconf_set "$owner" "$question" "$type" "$value"
	done < <(python3 - <<'PY'
from pathlib import Path

def blocks(path):
    text = Path(path).read_text(errors="replace")
    cur = []
    for line in text.splitlines():
        if line.strip() == "":
            if cur:
                yield cur
                cur = []
        else:
            cur.append(line)
    if cur:
        yield cur

types = {}
owners = {}
for b in blocks("/var/cache/debconf/templates.dat"):
    name = typ = owner = None
    for ln in b:
        if ln.startswith("Name: "):
            name = ln[6:]
        elif ln.startswith("Type: "):
            typ = ln[6:]
        elif ln.startswith("Owners: "):
            owner = ln[8:].split(",")[0].strip()
            if "/" in owner:
                owner = owner.split("/", 1)[0]
    if name and typ:
        types[name] = typ
        if owner:
            owners[name] = owner

for b in blocks("/var/cache/debconf/config.dat"):
    name = value = flags = owner = None
    for ln in b:
        if ln.startswith("Name: "):
            name = ln[6:]
        elif ln.startswith("Value: "):
            value = ln[7:]
        elif ln.startswith("Flags: "):
            flags = ln[7:]
        elif ln.startswith("Owners: "):
            owner = ln[8:].split(",")[0].strip()
    if not name or value is None:
        continue
    if flags and "seen" in flags.split():
        continue
    typ = types.get(name)
    if not typ or typ in ("error", "title", "text", "note"):
        continue
    own = owners.get(name) or owner
    if not own:
        continue
    print(f"{own}\t{name}\t{typ}\t{value}")
PY
)
}

# 第一次 apt 之前调用。读取预填清单写入 debconf。
# 清单里的题会被标成已回答，后面不再问。
# 清单没有的题：默认继续弹窗；只有 SET_DEBCONF_SILENT_DEFAULT=1 才静默用默认值。
deploy_preseed_debconf() {
	local f owner owners_file reconf_frontend

	if ! deploy_debconf_preseed_on; then
		prompt -m "debconf 预填已关闭，apt 保持交互问答"
		return 0
	fi

	prompt -x "预填 debconf：读取清单。清单里的题不再询问"
	while IFS= read -r f; do
		deploy_debconf_apply_file "$f" || return 1
	done < <(deploy_debconf_preseed_files)

	if deploy_debconf_silent_default; then
		prompt -x "已开启默认选项静默：清单没有的题也标成已回答，后面用软件包默认值"
		deploy_debconf_keep_existing_seen
		reconf_frontend=noninteractive
	else
		prompt -x "未开启默认选项静默：清单没有的题，安装时继续弹出询问"
		reconf_frontend=dialog
		if ! command -v whiptail >/dev/null 2>&1 && ! command -v dialog >/dev/null 2>&1; then
			reconf_frontend=readline
		fi
	fi

	owners_file=$(mktemp)
	deploy_debconf_preseed_owners >"$owners_file"
	while IFS= read -r owner; do
		[ -n "$owner" ] || continue
		if deploy_pkg_installed "$owner"; then
			prompt -x "按预填重新配置 $owner"
			# dpkg-reconfigure 默认会把已经回答过的题再问一遍。
			# --unseen-only：清单里已预填的题不再弹出；没预填的题仍按默认优先级询问。
			if deploy_debconf_silent_default; then
				sudo env DEBIAN_FRONTEND="$reconf_frontend" dpkg-reconfigure "$owner"
			else
				sudo env DEBIAN_FRONTEND="$reconf_frontend" \
					dpkg-reconfigure --unseen-only --default-priority "$owner"
			fi
		fi
	done <"$owners_file"
	rm -f "$owners_file"

	if deploy_debconf_silent_default; then
		export DEBIAN_FRONTEND=noninteractive
		prompt -s "debconf 预填完成，后续主流程 apt 将静默执行"
	else
		export DEBIAN_FRONTEND="$reconf_frontend"
		prompt -s "debconf 预填完成。清单没有的题，后续 apt 仍会询问"
	fi
}

# ClamAV 安装后 postinst 会同步跑 freshclam。病毒库很大，apt 会停在 Setting up。
# 部署期间用 policy-rc.d 拦住 clamav-freshclam / clamav-daemon 启动。
DEPLOY_CLAMAV_DEFER_DIR="/var/lib/systweak-clamav-defer"
DEPLOY_CLAMAV_POLICY="/usr/sbin/policy-rc.d"

deploy_clamav_defer_on() {
	[ "${SET_CLAMAV_DEFER_UPDATE:-1}" -eq 1 ]
}

deploy_clamav_policy_is_ours() {
	[ -f "$DEPLOY_CLAMAV_POLICY" ] && grep -q 'systweak-clamav-defer' "$DEPLOY_CLAMAV_POLICY" 2>/dev/null
}

deploy_clamav_write_policy() {
	sudo mkdir -p "$DEPLOY_CLAMAV_DEFER_DIR"
	sudo tee "$DEPLOY_CLAMAV_POLICY" >/dev/null <<'EOF'
#!/bin/sh
# systweak-clamav-defer
# 部署期间禁止启动 ClamAV 更新和守护进程，避免 apt 卡在病毒库下载。
unit="$1"
action="$2"
if [ "$1" = "--quiet" ] || [ "$1" = "-q" ]; then
	unit="$2"
	action="$3"
fi
case "$unit" in
	clamav-freshclam|clamav-freshclam.service|clamav-freshclam-once|clamav-freshclam-once.service|clamav-freshclam-once.timer|clamav-daemon|clamav-daemon.service|clamav-daemon.socket|clamav-milter|clamav-milter.service)
		case "$action" in
			status|stop|force-stop) ;;
			*) exit 101 ;;
		esac
		;;
esac
if [ -x /var/lib/systweak-clamav-defer/policy-rc.d.orig ]; then
	exec /var/lib/systweak-clamav-defer/policy-rc.d.orig "$@"
fi
exit 0
EOF
	sudo chmod 755 "$DEPLOY_CLAMAV_POLICY"
}

deploy_clamav_defer_begin() {
	if ! deploy_clamav_defer_on; then
		prompt -m "ClamAV 病毒库按软件包默认：安装时立刻下载"
		return 0
	fi
	if deploy_clamav_policy_is_ours; then
		export SYSTWEAK_CLAMAV_DEFER=1
		prompt -m "ClamAV 病毒库下载已暂缓"
		return 0
	fi
	if [ -e "$DEPLOY_CLAMAV_POLICY" ]; then
		prompt -x "备份已有 $DEPLOY_CLAMAV_POLICY"
		sudo mkdir -p "$DEPLOY_CLAMAV_DEFER_DIR"
		sudo cp -a "$DEPLOY_CLAMAV_POLICY" "$DEPLOY_CLAMAV_DEFER_DIR/policy-rc.d.orig"
	fi
	prompt -x "部署期间暂缓 ClamAV 病毒库下载，避免 apt 卡住"
	deploy_clamav_write_policy
	export SYSTWEAK_CLAMAV_DEFER=1
}

deploy_clamav_defer_restore() {
	if ! deploy_clamav_policy_is_ours && [ ! -e "$DEPLOY_CLAMAV_DEFER_DIR/policy-rc.d.orig" ]; then
		return 0
	fi
	if [ -e "$DEPLOY_CLAMAV_DEFER_DIR/policy-rc.d.orig" ]; then
		sudo mv "$DEPLOY_CLAMAV_DEFER_DIR/policy-rc.d.orig" "$DEPLOY_CLAMAV_POLICY"
		sudo chmod 755 "$DEPLOY_CLAMAV_POLICY" 2>/dev/null || true
	elif deploy_clamav_policy_is_ours; then
		sudo rm -f "$DEPLOY_CLAMAV_POLICY"
	fi
	sudo rm -rf "$DEPLOY_CLAMAV_DEFER_DIR"
	unset SYSTWEAK_CLAMAV_DEFER
}

deploy_clamav_update_bg() {
	if [ "${SET_CLAMAV_UPDATE_AT_END:-1}" -ne 1 ]; then
		prompt -m "本次不更新 ClamAV 病毒库。以后可运行：sudo freshclam"
		return 0
	fi
	if ! command -v freshclam >/dev/null 2>&1; then
		return 0
	fi
	prompt -x "后台更新 ClamAV 病毒库（不挡住部署结束）"
	sudo systemctl daemon-reload >/dev/null 2>&1 || true
	sudo systemctl start --no-block clamav-freshclam-once.timer >/dev/null 2>&1 || true
	sudo systemctl start --no-block clamav-freshclam-once.service >/dev/null 2>&1 || true
	sudo systemctl start --no-block clamav-freshclam.service >/dev/null 2>&1 || true
	sudo systemctl start --no-block clamav-daemon.service >/dev/null 2>&1 || true
}

deploy_clamav_defer_finish() {
	deploy_clamav_defer_restore
	deploy_clamav_update_bg
}

# 执行apt命令 注意，检查点一后才能使用这个方法
doApt() {
	prompt -x "doApt: $@"
	# 仅本机第一次跑部署时提示一次（unattended-upgrade 可能占锁）。续跑/再跑不再 sleep。
	if [ "${FIRST_DO_APT:-1}" -eq 1 ]; then
		FIRST_DO_APT=0
		_apt_hint="${DEPLOY_SCRIPT_ROOT:-.}/.deploy_apt_hint"
		if [ ! -f "$_apt_hint" ]; then
			prompt -w "如果APT显示被占用，『对此的通常建议是等待』（unattended-upgrade 等）。如果你没有耐心，请尝试根据报错决定是否运行下列所示的命令(删锁、dpkg重配置)，注意：后者是极不建议的！"
			prompt -e "sudo rm /var/lib/dpkg/lock-frontend && sudo rm /var/lib/dpkg/lock && sudo dpkg --configure -a"
			sleep 5
			echo 1 >"$_apt_hint" 2>/dev/null || true
		fi
	fi
	# 清单没有的题默认继续询问；只有打开静默默认时主流程才 noninteractive
	if [ "$1" = "install" ] || [ "$1" = "remove" ] || [ "$1" = "purge" ] || [ "$1" = "dist-upgrade" ] || [ "$1" = "upgrade" ] || [ "$1" = "full-upgrade" ]; then
		if deploy_debconf_silent_default && [ "${DEPLOY_APT_FORCE_INTERACTIVE:-0}" -eq 0 ]; then
			export DEBIAN_FRONTEND=noninteractive
			export APT_LISTCHANGES_FRONTEND=none
			export APT_LISTBUGS_FRONTEND=none
		else
			deploy_prepare_interactive || prompt -w "无 TTY，debconf 问答可能无法操作"
		fi
	fi
	# sudo 默认 env_reset，不把 DEBIAN_FRONTEND 传下去则对话框出不来
	local _sudo=(sudo --preserve-env=DEBIAN_FRONTEND,DEBCONF_FRONTEND,DEBIAN_PRIORITY,APT_LISTCHANGES_FRONTEND,APT_LISTBUGS_FRONTEND,TERM,LANG,LC_ALL,LANGUAGE,DISPLAY)
	if [ "$1" = "install" ] || [ "$1" = "remove" ] || [ "$1" = "purge" ] || [ "$1" = "dist-upgrade" ] || [ "$1" = "upgrade" ] || [ "$1" = "full-upgrade" ]; then
		if [ "$SET_APT_RUN_WITHOUT_ASKING" -eq 0 ]; then
			"${_sudo[@]}" apt "$@"
		elif [ "$SET_APT_RUN_WITHOUT_ASKING" -eq 1 ]; then
			"${_sudo[@]}" apt "$@" -y
		fi
	else
		"${_sudo[@]}" apt "$@"
	fi
}

# 新建文件夹 $1
addFolder() {
	if [ $# -ne 1 ]; then
		prompt -e "addFolder () 只能有一个参数"
		quitThis
	fi
	if ! [ -d "$1" ]; then
		prompt -x "新建文件夹 $1 "
		install -d "$1"
	fi
	if ! [ -d "$1" ]; then
		prompt -x "(sudo)新建文件夹 $1 "
		sudo install -d "$1"
	fi
}

# 后台记录日志 log_message_bg "信息" "日志文件"
log_message_bg() {
	local message="$1"
	local log_file="$2"
	# 检查日志路径是否为空或不可写
	if [ -z "$log_file" ]; then
		echo "Error: Log file path is not specified." >&2
		return 1
	fi
	# 写入日志，文件不存在时自动创建
	{
		echo "$(date '+%Y-%m-%d %H:%M:%S') - $message"
	} >>"$log_file" || {
		echo "Error: Failed to write to log file '$log_file'." >&2
		return 1
	}
}

# 记录日志(会显示再终端) log_message_bg "信息" "日志文件"
log_message() {
	local message="$1"
	local log_file="$2"
	# 检查日志路径是否为空或不可写
	if [ -z "$log_file" ]; then
		echo "Error: Log file path is not specified." >&2
		return 1
	fi
	# 写入日志，文件不存在时自动创建
	{
		local lmsg="【 $(date '+%Y-%m-%dT%H:%M:%S') 】- $message"
		# 输出在终端并写入日志文件
		echo "$lmsg" | tee -a "$log_file" # 使用 tee 输出到终端并写入文件
	} || {
		echo "Error: Failed to write to log file '$log_file'." >&2
		return 1
	}
}

# 执行脚本（日志+输出） do_job "setup.sh" "$ELOG_FILE"
: <<!说明
# 原本是这样:
cd 1
log_message "日志：任务开始 - setup.sh" "$ELOG_FILE"
# source "setup.sh" 2>&1 | tee -a "$ELOG_FILE"  # 将输出记录到日志文件
{
    # 通过进程替换处理标准错误，逐行读取并加上 [stderr]
    source "setup.sh" 2> >(while IFS= read -r line; do echo -e " \033[1;31;47m [stderr] \033[0m $line"; done) | 
    while IFS= read -r line; do
        echo "[stdout] $line"    # 处理标准输出，逐行加上 [stdout]
    done
} | tee -a "$ELOG_FILE"    # 将输出追加到日志文件
log_message "日志：任务结束 - 1/setup.sh" "$ELOG_FILE"
cd ..
!说明

# ---------- 部署进度（失败后续跑） ----------
deploy_job_key() {
	local script="$1"
	local current_dir
	current_dir=$(pwd)
	if [ -n "$DEPLOY_SCRIPT_ROOT" ] && [[ "$current_dir" == "$DEPLOY_SCRIPT_ROOT"* ]]; then
		echo "${current_dir#"$DEPLOY_SCRIPT_ROOT"/}/$(basename "$script")"
	else
		echo "$(basename "$current_dir")/$(basename "$script")"
	fi
}

deploy_is_job_done() {
	local job_key="$1"
	[ -f "$DEPLOY_STATE_FILE" ] && grep -Fxq "$job_key" "$DEPLOY_STATE_FILE"
}

deploy_mark_job_done() {
	local job_key="$1"
	mkdir -p "$(dirname "$DEPLOY_STATE_FILE")" 2>/dev/null || true
	if ! deploy_is_job_done "$job_key"; then
		echo "$job_key" >>"$DEPLOY_STATE_FILE"
	fi
}

deploy_reset_state() {
	rm -f "$DEPLOY_STATE_FILE"
}

deploy_has_completed_jobs() {
	[ -f "$DEPLOY_STATE_FILE" ] && [ -s "$DEPLOY_STATE_FILE" ]
}

deploy_print_completed_jobs() {
	if deploy_has_completed_jobs; then
		prompt -m "以下步骤已完成，续跑时将自动跳过："
		while IFS= read -r _line; do
			[ -n "$_line" ] && prompt -k "  ✓" "$_line"
		done <"$DEPLOY_STATE_FILE"
	fi
}

do_job() {
	local script="$1"
	local log_file="$2"
	local job_key
	local _job_rc=0

	job_key=$(deploy_job_key "$script")

	if [ "${SET_DEPLOY_RESUME:-1}" -eq 1 ] && deploy_is_job_done "$job_key"; then
		prompt -m "跳过已完成步骤: $job_key"
		log_message "日志：已跳过（续跑）- $job_key" "$log_file"
		return 0
	fi

	log_message "日志：任务开始 - $job_key" "$log_file"

	# 当前 shell + 真实 TTY 中 source，不经过管道/tee。
	# 黑名单 apt-listchanges 等仍靠 pager/ncurses，必须 isatty。
	source "$script"
	_job_rc=$?
	# 真正失败应走 quitThis（exit 1）。这里不把「脚本最后一条命令」的非零当成整步失败。
	if [ "$_job_rc" -ne 0 ]; then
		log_message "日志：任务结束（末条命令退出码 $_job_rc）- $job_key" "$log_file"
	fi

	if [ "${SET_DEPLOY_RESUME:-1}" -eq 1 ]; then
		deploy_mark_job_done "$job_key"
	fi
	log_message "日志：任务结束 - $job_key" "$log_file"
}

# 将"【$xxx】"复制为真实变量xxx的值
replace_placeholders_with_values() {
	local src_file="$1"
	local dest_file="$src_file"
	# 如果文件是 .src 结尾，生成去掉 .src 的文件
	if [[ "$src_file" == *.src ]]; then
		dest_file="${src_file%.src}"
	fi
	# 确认源文件是否存在
	if [[ ! -f "$src_file" ]]; then
		echo "文件不存在: $src_file"
		return 1
	fi
	# 复制文件内容到目标文件，如果需要新建
	cp "$src_file" "$dest_file"
	# 匹配占位符格式【$varName】，使用 sed 替换变量
	grep -oP '【\$\w+】' "$dest_file" | while read -r placeholder; do
		varName=$(echo "$placeholder" | sed -E 's/【\$(\w+)】/\1/')
		varValue=${!varName}
		if [[ -n "$varValue" ]]; then
			sed -i "s|${placeholder}|${varValue}|g" "$dest_file"
		else
			echo "警告: 变量 $varName 未设置，跳过替换 ${placeholder}"
		fi
	done
	echo "完成: 生成的文件为 $dest_file"
}

replace_placeholders_with_values_support_multiline() {
	local src_file="$1"
	local dest_file="$src_file"

	# 如果文件是 .src 结尾，生成去掉 .src 的文件
	if [[ "$src_file" == *.src ]]; then
		dest_file="${src_file%.src}"
	fi

	# 确认源文件是否存在
	if [[ ! -f "$src_file" ]]; then
		echo "文件不存在: $src_file"
		return 1
	fi

	# 复制文件内容到目标文件，如果需要新建
	cp "$src_file" "$dest_file"

	# 匹配占位符格式【$varName】，使用 sed 替换变量
	grep -oP '【\$\w+】' "$dest_file" | while read -r placeholder; do
		# 提取变量名
		varName=$(echo "$placeholder" | sed -E 's/【\$(\w+)】/\1/')

		# 获取变量值
		varValue=${!varName}

		if [[ -n "$varValue" ]]; then
			# 处理变量值中的换行符，替换为特殊字符（如 \n），避免被 sed 破坏
			varValue=$(echo "$varValue" | sed ':a;N;$!ba;s/\n/\\n/g')

			# 替换文件中的占位符为变量值
			sed -i "s|${placeholder}|${varValue}|g" "$dest_file"
		else
			echo "警告: 变量 $varName 未设置，跳过替换 ${placeholder}"
		fi
	done

	# 恢复特殊字符中的换行符
	sed -i 's/\\n/\n/g' "$dest_file"

	echo "完成: 生成的文件为 $dest_file"
}

### archive
# 新建文件夹 $1
addFolder251010() {
	if [ $# -ne 1 ]; then
		prompt -e "addFolder () 只能有一个参数"
		quitThis
	fi
	if ! [ -d $1 ]; then
		prompt -x "新建文件夹$1 "
		mkdir -p $1
	fi
	if ! [ -d $1 ]; then
		prompt -x "(sudo)新建文件夹$1 "
		sudo mkdir -p $1
	fi
}

# 替换用户名为使用已定义的 $CURRENT_USER replace_username "需要修改的文件"
replace_username() {
	local file="$1"
	# 检查文件是否有效
	if [[ -z "$file" || ! -f "$file" ]]; then
		prompt -e "Error: Please provide a valid file."
		quitThis
	fi
	# 使用已定义的 $CURRENT_USER
	local username="$CURRENT_USER"
	# 去掉 .src 扩展名生成新文件名
	local new_file="${file%.src}"
	# 复制文件并替换内容
	cp "$file" "$new_file"
	sed -i "s/changeUserName/$username/g" "$new_file"
	echo "Replaced 'changeUserName' with '$username' in $new_file."
}

backupFile_1.0() {
	if [ -f "$1" ]; then
		# 如果有bak备份文件 ，生成newbak
		if [ -f "$1.bak" ]; then
			# bak文件存在
			prompt -x "(sudo)正在备份 $1 文件到 $1.newbak (覆盖) "
			sudo cp $1 $1.newbak
		else
			# 没有bak文件，创建备份
			prompt -x "(sudo)正在备份 $1 文件到 $1.bak"
			sudo cp $1 $1.bak
		fi
	else
		# 如果不存在要备份的文件,不执行
		prompt -e "没有$1文件，不做备份"
	fi
}

doAsRoot2.0() {
	if [ "$ROOT_PASSWD" == "" ] && [ "$IS_SUDOER" -ne 1 ]; then
		prompt -w "未在脚本里定义root用户密码，请输入root用户密码: "
		read -r input
		ROOT_PASSWD=$input
	fi
	# 检查密码
	checkRootPasswd
	FIRST_DO_AS_ROOT=0
	if [ "$(whoami)" != "root" ]; then
		echo "Not root, switching to root user..."
		echo "$ROOT_PASSWD" | su -c "$1" -l
	else
		eval "$1"
	fi
}

doAsRoot1.0() {
	# 第一次运行需要询问root密码
	if [ "$FIRST_DO_AS_ROOT" -eq 1 ]; then
		if [ "$ROOT_PASSWD" == "" ] && [ "$IS_SUDOER" -ne 1 ]; then
			prompt -w "未在脚本里定义root用户密码，请输入root用户密码: "
			read -r input
			ROOT_PASSWD=$input
		fi
		# 检查密码
		checkRootPasswd
		FIRST_DO_AS_ROOT=0
	fi
	# 下面不能有缩进！
	su - root <<! >/dev/null 2>&1
$ROOT_PASSWD
echo " Exec $1 as root"
$1
!
}

# For debug code hightlight (需要代码高亮的时候取消注释,使用的时候注释掉)
# !>/dev/null 2>&1
