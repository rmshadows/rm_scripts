#!/usr/bin/env bash
# 结果提示。每个右键脚本单独记住：
# 默认弹窗，窗上有「下次不再弹窗」。勾选并确定之后，以后改为气泡通知。
# 询问、选单、密码、进度不走这里。
#
# source 之后：
#   office_notice info|error|warning "标题" "正文"
# 要恢复弹窗：删掉 ~/.config/office/nautilus-notice/脚本名

office_notice_pref_file() {
  local id="$1"
  printf '%s/%s\n' "${XDG_CONFIG_HOME:-$HOME/.config}/office/nautilus-notice" "$id"
}

office_notice_wants_bubble() {
  local f
  f=$(office_notice_pref_file "$1")
  [[ -f "$f" && "$(cat "$f" 2>/dev/null || true)" == bubble ]]
}

office_notice_remember_bubble() {
  local f
  f=$(office_notice_pref_file "$1")
  mkdir -p "$(dirname "$f")"
  printf 'bubble\n' >"$f"
}

office_notice_plain() {
  local text="$1"
  text=${text//\\n/$'\n'}
  printf '%s' "$text"
}

office_notice_bubble() {
  local kind="$1" title="$2" text="$3"
  local urgency=normal icon=dialog-information
  case "$kind" in
    error) urgency=critical; icon=dialog-error ;;
    warning) urgency=normal; icon=dialog-warning ;;
  esac
  command -v notify-send >/dev/null 2>&1 || return 1
  notify-send -a "$title" -u "$urgency" -i "$icon" "$title" "$text" || true
}

# 正文里的 \n 会换成真正换行。勾选只在点「确定」且该项被选中时记住。
office_notice_dialog() {
  local kind="$1" title="$2" text="$3"
  local rc=0
  /usr/bin/python3 - "$kind" "$title" "$text" <<'PY' || rc=$?
import sys
import gi
gi.require_version("Gtk", "4.0")
gi.require_version("Adw", "1")
from gi.repository import Adw, Gio, Gtk

kind, title, text = sys.argv[1], sys.argv[2], sys.argv[3]
app = Adw.Application(
    application_id="local.office.nautilus.notice",
    flags=Gio.ApplicationFlags.NON_UNIQUE,
)
app.remember = False

def on_activate(application):
    application.hold()
    dialog = Adw.AlertDialog(heading=title, body=text)
    dialog.add_response("ok", "确定")
    dialog.set_default_response("ok")
    dialog.set_close_response("close")
    dialog.set_response_appearance("ok", Adw.ResponseAppearance.SUGGESTED)
    check = Gtk.CheckButton(label="下次不再弹窗")
    check.set_halign(Gtk.Align.CENTER)
    check.set_margin_top(6)
    dialog.set_extra_child(check)
    application.dialog = dialog

    def responded(_dialog, response):
        application.remember = response == "ok" and check.get_active()
        application.quit()

    dialog.connect("response", responded)
    dialog.present(None)

app.connect("activate", on_activate)
app.run(["office-notice"])
sys.exit(0 if app.remember else 10)
PY
  printf '%s' "$rc"
}

office_notice() {
  local kind="$1" title="$2" raw="$3"
  local text id rc=0
  text=$(office_notice_plain "$raw")
  id=$(basename -- "$0")
  if office_notice_wants_bubble "$id"; then
    office_notice_bubble "$kind" "$title" "$text" && return 0
  fi
  if [[ -x /usr/bin/python3 ]]; then
    rc=$(office_notice_dialog "$kind" "$title" "$text")
    case "$rc" in
      0) office_notice_remember_bubble "$id"; return 0 ;;
      10) return 0 ;;
    esac
  fi
  if command -v zenity >/dev/null 2>&1; then
    case "$kind" in
      error) zenity --error --title="$title" --text="$text" --ok-label="确定" ;;
      warning) zenity --warning --title="$title" --text="$text" --ok-label="确定" ;;
      *) zenity --info --title="$title" --text="$text" --ok-label="确定" ;;
    esac || true
    return 0
  fi
  office_notice_bubble "$kind" "$title" "$text" || printf '%s\n%s\n' "$title" "$text" >&2
  return 0
}
