#!/bin/bash
# 修复「登录 XFCE 后闪退回登录界面」的会话配置冲突（2026-12-14）
#
# 用法（用桌面用户跑，不要用 sudo）：
#   bash fix-xfce4-session.sh --check      只检查，不改任何文件
#   bash fix-xfce4-session.sh              应用修复，先自动备份
#   bash fix-xfce4-session.sh --rollback   回滚到最近一次备份
#
# 修复内容：
#   1. ~/.xsession 改成 startxfce4，和 ~/.dmrc 的 Session=xfce 一致。
#      原来是 ukui-session，greeter 走「默认 / Xsession」时会进 UKUI，
#      表现为桌面突变 / 会话重登，且 XDG_CURRENT_DESKTOP 不含 XFCE。
#   2. ~/.config/xfce4/xfconf/xfce-perchannel-xml/xfce4-session.xml
#      的 compat/LaunchGNOME 改成 false，不再拉起 GNOME 兼容服务
#      （日志里有多处 D-Bus 名称冲突 / 服务注册失败）。
#   3. /etc/lightdm/lightdm.conf.d/logout.conf 的 session-cleanup-script
#      只做提示，不自动改：需要 root，且改动影响登录流程，请人工确认。
#
# 所有改动都有备份，--rollback 可一键还原。
set -euo pipefail

HOME_DIR="${HOME}"
BACKUP_ROOT="${HOME_DIR}/.local/share/xfce4-session-fix/backups"
STAMP="$(date +%Y%m%d-%H%M%S)"
BACKUP_DIR="${BACKUP_ROOT}/${STAMP}"
LATEST="${BACKUP_ROOT}/latest"

XSESSION="${HOME_DIR}/.xsession"
DMRC="${HOME_DIR}/.dmrc"
SESSION_XML="${HOME_DIR}/.config/xfce4/xfconf/xfce-perchannel-xml/xfce4-session.xml"
LOGOUT_CONF="/etc/lightdm/lightdm.conf.d/logout.conf"
XFCE_DESKTOP="/usr/share/xsessions/xfce.desktop"

say() { printf '%s\n' "$*"; }
warn() { printf '警告: %s\n' "$*" >&2; }

show_state() {
	say "== 当前状态 =="
	say "HOME              : ${HOME_DIR}"
	say "~/.dmrc           : $(sed -n 's/^Session=/Session=/p' "${DMRC}" 2>/dev/null || echo '<无此文件>')"
	say "~/.xsession       : $(cat "${XSESSION}" 2>/dev/null || echo '<无此文件>')"
	say "xfce.desktop Exec : $(sed -n 's/^Exec=/Exec=/p' "${XFCE_DESKTOP}" 2>/dev/null || echo '<无此文件>')"
	if [[ -f "${SESSION_XML}" ]]; then
		say "LaunchGNOME       : $(sed -n 's/.*name="LaunchGNOME" type="bool" value="\([^"]*\)".*/\1/p' "${SESSION_XML}" | head -1)"
		say "SaveOnExit        : $(sed -n 's/.*name="SaveOnExit" type="bool" value="\([^"]*\)".*/\1/p' "${SESSION_XML}" | head -1)"
	fi
	if [[ -r "${LOGOUT_CONF}" ]]; then
		say "logout.conf       : $(grep -v '^[[:space:]]*#' "${LOGOUT_CONF}" | grep -v '^[[:space:]]*$' | tr '\n' ' ')"
	else
		say "logout.conf       : <无权限读或不存在，请 sudo 查看>"
	fi
	say ""
	say "== 建议同时人工确认 =="
	say "  sudo tail -200 /var/log/lightdm/lightdm.log"
	say "  sudo tail -200 /var/log/lightdm/x-0.log"
	say "  sudo cat /var/log/hedron/logout.log"
	say "  loginctl list-sessions"
	say "  echo \"\$XDG_CURRENT_DESKTOP | \$XDG_SESSION_DESKTOP | \$DESKTOP_SESSION\""
	say ""
}

do_backup() {
	mkdir -p "${BACKUP_DIR}/config/xfce4/xfconf/xfce-perchannel-xml"
	local copied=0
	if [[ -f "${XSESSION}" ]]; then
		cp -p "${XSESSION}" "${BACKUP_DIR}/.xsession"
		copied=1
	fi
	if [[ -f "${DMRC}" ]]; then
		cp -p "${DMRC}" "${BACKUP_DIR}/.dmrc"
		copied=1
	fi
	if [[ -f "${SESSION_XML}" ]]; then
		cp -p "${SESSION_XML}" "${BACKUP_DIR}/config/xfce4/xfconf/xfce-perchannel-xml/xfce4-session.xml"
		copied=1
	fi
	printf '%s\n' "${STAMP}" >"${LATEST}"
	say "已备份到：${BACKUP_DIR}"
	[[ "${copied}" -eq 1 ]] || warn "没有找到需要备份的文件，仍继续。"
}

apply_fix() {
	local changed=0

	# 1. ~/.xsession 与 .dmrc 统一
	if [[ -f "${XSESSION}" ]]; then
		local cur
		cur="$(tr -d '[:space:]' <"${XSESSION}")"
		if [[ "${cur}" != "startxfce4" ]]; then
			printf 'startxfce4\n' >"${XSESSION}"
			say "已修 ~/.xsession: ${cur} -> startxfce4"
			changed=1
		else
			say "已正确 ~/.xsession: startxfce4"
		fi
	else
		say "~/.xsession 不存在，跳过（.dmrc 会生效）"
	fi

	# 2. 关掉 compat/LaunchGNOME
	if [[ -f "${SESSION_XML}" ]]; then
		if grep -q 'name="LaunchGNOME" type="bool" value="true"' "${SESSION_XML}"; then
			sed -i 's|name="LaunchGNOME" type="bool" value="true"|name="LaunchGNOME" type="bool" value="false"|' "${SESSION_XML}"
			say "已修 xfce4-session.xml: LaunchGNOME true -> false"
			changed=1
		else
			say "已正确 xfce4-session.xml: LaunchGNOME 非 true"
		fi
		if grep -q 'name="SaveOnExit" type="bool" value="true"' "${SESSION_XML}"; then
			warn "SaveOnExit=true（注销时保存会话）。若下次登录仍闪退，可考虑改成 false；本脚本不自动改。"
		fi
	else
		warn "没有 ${SESSION_XML}，跳过"
	fi

	say ""
	if [[ "${changed}" -eq 0 ]]; then
		say "没有需要修改的项。"
	else
		say "修复已写入。注销后重新登录 XFCE 生效（不需要重启）。"
		say "回滚：bash fix-xfce4-session.sh --rollback"
	fi
	say ""
	warn "未自动改动 ${LOGOUT_CONF}（需 root / 影响登录流程）。"
	say "  若 sudo tail /var/log/lightdm/lightdm.log 显示 session-cleanup-script 卡住或杀错进程，"
	say "  可临时注释掉 /etc/lightdm/lightdm.conf.d/logout.conf 里的 session-cleanup-script 行后再登录验证。"
}

do_rollback() {
	if [[ ! -f "${LATEST}" ]]; then
		warn "没有备份记录（${LATEST}），无法回滚。"
		exit 1
	fi
	local stamp dir
	stamp="$(tr -d '[:space:]' <"${LATEST}")"
	dir="${BACKUP_ROOT}/${stamp}"
	[[ -d "${dir}" ]] || { warn "备份目录不存在：${dir}"; exit 1; }
	if [[ -f "${dir}/.xsession" ]]; then
		cp -p "${dir}/.xsession" "${XSESSION}" && say "已还原 ~/.xsession"
	fi
	if [[ -f "${dir}/.dmrc" ]]; then
		cp -p "${dir}/.dmrc" "${DMRC}" && say "已还原 ~/.dmrc"
	fi
	if [[ -f "${dir}/config/xfce4/xfconf/xfce-perchannel-xml/xfce4-session.xml" ]]; then
		cp -p "${dir}/config/xfce4/xfconf/xfce-perchannel-xml/xfce4-session.xml" "${SESSION_XML}" && \
			say "已还原 xfce4-session.xml"
	fi
	rm -f "${LATEST}"
	say "回滚完成（备份 ${dir} 仍保留）。注销后重新登录生效。"
}

case "${1:-}" in
	--check)
		show_state
		;;
	--rollback)
		do_rollback
		;;
	--help|-h)
		sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'
		exit 0
		;;
	"")
		show_state
		do_backup
		apply_fix
		;;
	*)
		warn "未知参数: $1"
		exit 1
		;;
esac
