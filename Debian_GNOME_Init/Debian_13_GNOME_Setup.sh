#!/bin/bash
# https://github.com/rmshadows/rm_scripts

export DEPLOY_SCRIPT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$DEPLOY_SCRIPT_ROOT" || exit 1

:<<!说明
Version：0.1.8
预设参数（在这里修改预设参数, 谢谢）
注意：如果没有注释，默认0 为否 1 为是。
if [ "$" -eq 1 ];then
    
fi
!说明


#### 初始化脚本
# 加载全局变量
source "GlobalVariables.sh"
# 加载全局函数
source "Lib.sh"
# 加载配置(在全局变量之后)
source "Config.sh"

# 各检查点会 cd 到 1/ 2/ …，日志路径必须是绝对路径，否则会写成 1/setup.log、2/setup.log
if [[ "$ELOG_FILE" != /* ]]; then
	ELOG_FILE="$DEPLOY_SCRIPT_ROOT/$ELOG_FILE"
fi

# 默认直连真实终端。全文录像会套一层 PTY，黑名单 pager / 缺答案补问可能画不出或按键延迟。
if [ "${SET_DEPLOY_FULL_LOG:-0}" -eq 1 ] && [ -z "${DEPLOY_UNDER_SCRIPT:-}" ] && deploy_tty_ok && command -v script >/dev/null 2>&1; then
	export DEPLOY_UNDER_SCRIPT=1
	exec script -q -e -a -f -c "bash \"$DEPLOY_SCRIPT_ROOT/Debian_13_GNOME_Setup.sh\"" "$DEPLOY_SCRIPT_ROOT/${ELOG_FILE:-setup.log}"
fi
deploy_prepare_interactive || true

if [ "${SET_DEPLOY_RESET:-0}" -eq 1 ]; then
	deploy_reset_state
	prompt -m "已清除部署进度，将从头运行"
fi

# 脚本开始
source "0/0_start.sh"

# 预执行
source "0/init.sh"

# 续跑会跳过已完成的检查点三。Office 依赖若上次没装好，这里再检查并补装。
repair_office_deps() {
	local office_init="" check_rc=0 install_rc=0
	[ "${SET_NAUTILUS_MENU:-0}" -eq 1 ] || return 0
	[ "${SET_NAUTILUS_OFFICE:-0}" -eq 1 ] || return 0
	[ "${SET_DEPLOY_RESUME:-1}" -eq 1 ] || return 0
	deploy_is_job_done "3/setup.sh" || return 0

	office_init="${DEPLOY_SCRIPT_ROOT}/../Office/0-Off-init.sh"
	if [ ! -f "$office_init" ]; then
		office_init="/home/$CURRENT_USER/.local/share/nautilus/lib/Office/0-Off-init.sh"
	fi
	[ -f "$office_init" ] || return 0

	prompt -x "检查 Office 依赖是否装好"
	if [ "$(id -un)" = "$CURRENT_USER" ]; then
		bash "$office_init" --check || check_rc=$?
	else
		sudo -H -u "$CURRENT_USER" bash "$office_init" --check || check_rc=$?
	fi
	if [ "$check_rc" -eq 0 ]; then
		prompt -s "Office 依赖已就绪"
		return 0
	fi

	prompt -w "Office 依赖没装好，现在补装"
	if [ "$(id -un)" = "$CURRENT_USER" ]; then
		SYSTWEAK_CLAMAV_DEFER="${SYSTWEAK_CLAMAV_DEFER:-0}" bash "$office_init" --yes || install_rc=$?
	else
		sudo -H -u "$CURRENT_USER" env SYSTWEAK_CLAMAV_DEFER="${SYSTWEAK_CLAMAV_DEFER:-0}" bash "$office_init" --yes || install_rc=$?
	fi
	if [ "$install_rc" -ne 0 ]; then
		prompt -w "Office 依赖仍未装好，部署继续。下次运行会再检查。"
	fi
}
repair_office_deps

#### 正文开始


cd 1
do_job "setup.sh" "$ELOG_FILE"
cd ..

cd 2
do_job "setup.sh" "$ELOG_FILE"
cd ..

cd 3
do_job "setup.sh" "$ELOG_FILE"
cd ..

cd 4
do_job "setup.sh" "$ELOG_FILE"
cd ..

cd 5
do_job "setup.sh" "$ELOG_FILE"
cd ..

cd 6
do_job "setup.sh" "$ELOG_FILE"
cd ..

cd 7
do_job "setup.sh" "$ELOG_FILE"
cd ..

cd 8
do_job "setup.sh" "$ELOG_FILE"
cd ..

cd 0
do_job "install_later.sh" "$ELOG_FILE"
do_job "the_end.sh" "$ELOG_FILE"
cd ..

#### 脚本结束
source "0/1_end.sh"
