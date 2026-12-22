#!/usr/bin/env bash
# 剪贴板：按会话自动选工具，失败再试下一个。
# Wayland 优先 wl-copy / wl-paste；X11 优先 xsel / xclip。
# 用法：source 本文件后调用 office_clip_copy / office_clip_copy_file / office_clip_paste。
# office_clip_copy_file：文本按文本，图片按图片。其它二进制返回 2。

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

office_file_mime() {
  file -b --mime-type "$1" 2>/dev/null || printf '%s\n' "application/octet-stream"
}

# 文件里有 0 字节就是二进制。按块扫，不把整个文件读进内存。
office_file_has_nul() {
  /usr/bin/python3 - "$1" <<'PY'
import sys
with open(sys.argv[1], "rb") as handle:
    while True:
        chunk = handle.read(1024 * 1024)
        if not chunk:
            raise SystemExit(1)
        if b"\0" in chunk:
            raise SystemExit(0)
PY
}

# 文本返回 text，图片返回 image，其余二进制返回 binary。
office_file_content_kind() {
  local f="$1" mime
  mime="$(office_file_mime "$f")"
  case "$mime" in
    image/svg+xml|text/*|application/json|application/xml|application/javascript|application/x-javascript|application/x-sh|application/sql)
      printf '%s\n' text
      return 0
      ;;
    image/*)
      printf '%s\n' image
      return 0
      ;;
  esac
  if office_file_has_nul "$f"; then
    printf '%s\n' binary
    return 0
  fi
  case "$mime" in
    application/octet-stream|application/csv|inode/x-empty)
      printf '%s\n' text
      ;;
    *)
      printf '%s\n' binary
      ;;
  esac
}

# 按指定类型把文件送进剪贴板。
office_clip_copy_typed() {
  local f="$1" mime="$2"
  [[ -f "$f" ]] || return 1

  if office_is_wayland && command -v wl-copy >/dev/null 2>&1; then
    wl-copy --type "$mime" <"$f" 2>/dev/null && return 0
  fi
  if command -v xclip >/dev/null 2>&1; then
    xclip -selection clipboard -t "$mime" -in <"$f" 2>/dev/null && return 0
  fi
  if ! office_is_wayland && command -v wl-copy >/dev/null 2>&1; then
    wl-copy --type "$mime" <"$f" 2>/dev/null && return 0
  fi
  return 1
}

# 文件内容 → 剪贴板（大文件不进变量）。
# 文本按文本复制。图片按图片复制。其它二进制返回 2，不往剪贴板里塞残缺字节。
office_clip_copy_file() {
  local f="$1" kind mime
  [[ -f "$f" ]] || return 1
  kind="$(office_file_content_kind "$f")"
  case "$kind" in
    image)
      mime="$(office_file_mime "$f")"
      office_clip_copy_typed "$f" "$mime" && return 0
      return 1
      ;;
    binary)
      return 2
      ;;
  esac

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
