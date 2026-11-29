#!/usr/bin/env bash
# 右键脚本用这份文件找到 Python。
# 文件管理器跑右键时不读 .bashrc / .zshrc，所以不能靠终端里的激活命令。
# 换 Python 只改 ~/.config/office/python-venv，里面写一行目录，例如 /home/你/.PythonVenv。
# 新开的终端也会读这一行，和右键用的是同一个目录。
# 脚本里要拿到 python 的路径时，调用 office_resolve_python。

# ${var#~/} 里的 ~ 会被展开成家目录，裁不掉字面的 ~/ 。这里按字符砍掉前缀。
office_expand_path() {
  local line="$1" prefix
  line="${line#"${line%%[![:space:]]*}"}"
  line="${line%"${line##*[![:space:]]}"}"
  line="${line%$'\r'}"
  case "$line" in
    \~) line="$HOME" ;;
    \~/*) line="$HOME/${line#??}" ;;
  esac
  prefix='$HOME'
  if [[ "$line" == "$prefix" ]]; then
    line="$HOME"
  elif [[ "$line" == "$prefix"/* ]]; then
    line="$HOME/${line#"$prefix"/}"
  fi
  printf '%s\n' "$line"
}

# 这一次要用的环境目录。PYTHON_VENV_DIR 只影响当前这次运行。
office_config_dir() {
  local cfg="${OFFICE_VENV_FILE:-$HOME/.config/office/python-venv}" dir=""
  if [[ -n "${PYTHON_VENV_DIR:-}" ]]; then
    dir="$PYTHON_VENV_DIR"
  elif [[ -f "$cfg" ]]; then
    IFS= read -r dir <"$cfg" || true
  fi
  dir="$(office_expand_path "$dir")"
  case "$dir" in
    ""|\#*) printf '\n' ;;
    *) printf '%s\n' "$dir" ;;
  esac
}

office_python_bin() {
  local dir="$1"
  [[ -n "$dir" ]] || return 1
  if [[ -x "$dir/bin/python" ]]; then
    printf '%s\n' "$dir/bin/python"
  elif [[ -x "$dir/bin/python3" ]]; then
    printf '%s\n' "$dir/bin/python3"
  else
    return 1
  fi
}

# 老版本 venv 的 activate 会读 $PS1。右键和 set -u 下面 PS1 是空的，这里先关掉 nounset。
office_source_file() {
  local f="$1" nounset=0 rc=0
  [[ -f "$f" ]] || return 1
  case $- in
    *u*) nounset=1 ;;
  esac
  set +u
  PS1="${PS1-}"
  # shellcheck disable=SC1090
  . "$f" || rc=$?
  if [[ "$nounset" -eq 1 ]]; then
    set -u
  fi
  return "$rc"
}

office_use_dir() {
  local dir="$1"
  office_python_bin "$dir" >/dev/null || return 1
  # conda 自带的 activate 离开 conda 初始化就会失败，直接把 bin 放到 PATH 前面。
  if [[ -d "$dir/conda-meta" ]]; then
    PATH="$dir/bin${PATH:+:$PATH}"
    export PATH
    export VIRTUAL_ENV="$dir"
    return 0
  fi
  if [[ -f "$dir/bin/activate" ]]; then
    office_source_file "$dir/bin/activate" || true
  fi
  # activate 成功时它自己会设置 VIRTUAL_ENV。没设上就直接用这个目录，避免激活脚本一失败就退回系统 Python。
  if [[ "${VIRTUAL_ENV:-}" == "$dir" ]] && office_python_bin "$dir" >/dev/null; then
    return 0
  fi
  PATH="$dir/bin${PATH:+:$PATH}"
  export PATH
  export VIRTUAL_ENV="$dir"
  return 0
}

office_load_venv() {
  [[ "${OFFICE_VENV_LOADED:-0}" -eq 1 ]] && return 0
  OFFICE_VENV_LOADED=1
  local dir=""
  dir="$(office_config_dir)"
  if office_use_dir "$dir"; then
    return 0
  fi
  office_use_dir "$HOME/.PythonVenv" || true
  return 0
}

office_resolve_python() {
  local bin=""
  office_load_venv || true
  if [[ -n "${VIRTUAL_ENV:-}" ]]; then
    bin="$(office_python_bin "$VIRTUAL_ENV" 2>/dev/null || true)"
    if [[ -n "$bin" ]]; then
      printf '%s\n' "$bin"
      return 0
    fi
  fi
  command -v python3 || true
}

office_load_venv || true
