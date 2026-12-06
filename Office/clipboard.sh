#!/usr/bin/env bash
# 剪贴板：按会话自动选工具，失败再试下一个。
# Wayland 优先 wl-copy / wl-paste；X11 优先 xsel / xclip。
# 用法：source 本文件后调用 office_clip_copy / office_clip_copy_file / office_clip_paste。

office_is_wayland() {
  [[ -n "${WAYLAND_DISPLAY:-}" ]] || [[ "${XDG_SESSION_TYPE:-}" == "wayland" ]]
}

# 标准输入 → 剪贴板。
office_clip_copy() {
  local tmp rc=1
  tmp="$(mktemp)" || return 1
  cat >"$tmp" || { rm -f "$tmp"; return 1; }

  if office_is_wayland && command -v wl-copy >/dev/null 2>&1; then
    if wl-copy <"$tmp" 2>/dev/null; then
      rm -f "$tmp"
      return 0
    fi
  fi
  if command -v xsel >/dev/null 2>&1; then
    if xsel --clipboard --input <"$tmp" 2>/dev/null; then
      rm -f "$tmp"
      return 0
    fi
  fi
  if command -v xclip >/dev/null 2>&1; then
    if xclip -selection clipboard -in <"$tmp" 2>/dev/null; then
      rm -f "$tmp"
      return 0
    fi
  fi
  if ! office_is_wayland && command -v wl-copy >/dev/null 2>&1; then
    wl-copy <"$tmp" 2>/dev/null && rc=0
  fi
  rm -f "$tmp"
  return "$rc"
}

# 文件内容 → 剪贴板（大文件不进变量）。
office_clip_copy_file() {
  local f="$1"
  [[ -f "$f" ]] || return 1

  if office_is_wayland && command -v wl-copy >/dev/null 2>&1; then
    wl-copy <"$f" 2>/dev/null && return 0
  fi
  if command -v xsel >/dev/null 2>&1; then
    xsel --clipboard --input <"$f" 2>/dev/null && return 0
  fi
  if command -v xclip >/dev/null 2>&1; then
    xclip -selection clipboard -in <"$f" 2>/dev/null && return 0
  fi
  if ! office_is_wayland && command -v wl-copy >/dev/null 2>&1; then
    wl-copy <"$f" 2>/dev/null && return 0
  fi
  return 1
}

# 剪贴板文本 → 标准输出。
office_clip_paste() {
  if office_is_wayland && command -v wl-paste >/dev/null 2>&1; then
    wl-paste 2>/dev/null && return 0
  fi
  if command -v xsel >/dev/null 2>&1; then
    xsel --clipboard --output 2>/dev/null && return 0
  fi
  if command -v xclip >/dev/null 2>&1; then
    xclip -selection clipboard -o 2>/dev/null && return 0
  fi
  if ! office_is_wayland && command -v wl-paste >/dev/null 2>&1; then
    wl-paste 2>/dev/null && return 0
  fi
  return 1
}
