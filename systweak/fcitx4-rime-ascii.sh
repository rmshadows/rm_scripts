#!/usr/bin/env bash
# 银河麒麟 fcitx 4 + rime：打字时左 Shift 误触切到英文。
#
# 只改 rime 原生配置，不挂 Lua。这套系统上的 librime-lua 是坏的，
# lua_processor / force_chinese.lua 不会生效。
#
# 改三处：
#   ~/.config/fcitx/rime/default.yaml
#     Shift_L 等从 commit_code 改成 noop，左 Shift 只出大写
#     另挂中英切换：Shift+空格、Ctrl+Shift+2 / at / J / K
#   ~/.config/fcitx/rime/*.schema.yaml 里 ascii_mode 的 reset 改成 0（重新部署回中文）
#   ~/.config/fcitx/config 的 ShareStateAmongWindow=All（各窗口共用状态）
# 并安装 ~/.local/bin/zh（已有同名且不是本脚本写的则跳过）。
#
# 用法: ./fcitx4-rime-ascii.sh --status
#       ./fcitx4-rime-ascii.sh --apply
#       ./fcitx4-rime-ascii.sh --undo
# 环境变量: SYSTWEAK_BACKUP  FCITX_DIR
# 无参数只查看，不改文件。请在出问题的那台机器上 --apply。
set -euo pipefail

NAME="fcitx4-rime-ascii"
BACKUP_DIR="${SYSTWEAK_BACKUP:-$HOME/.systweak-backup}/${NAME}"
FCITX_DIR="${FCITX_DIR:-$HOME/.config/fcitx}"
RIME_DIR="${FCITX_DIR}/rime"
ZH_BIN="${HOME}/.local/bin/zh"
ZH_MARK="systweak: fcitx4-rime-ascii"

log()  { echo "[+] $*"; }
warn() { echo "[!] $*" >&2; }
die()  { echo "[x] $*" >&2; exit 1; }

need_python() {
	command -v python3 >/dev/null 2>&1 || die "需要 python3"
}

backup_file() {
	local src="$1" dest
	[[ -f "$src" ]] || return 0
	mkdir -p "$BACKUP_DIR"
	dest="${BACKUP_DIR}/$(basename "$src").bak"
	# 方案文件可能同名不同目录，用相对路径避免覆盖
	if [[ "$src" == "$RIME_DIR/"* ]]; then
		dest="${BACKUP_DIR}/rime-$(basename "$src").bak"
	elif [[ "$src" == "$FCITX_DIR/config" ]]; then
		dest="${BACKUP_DIR}/fcitx-config.bak"
	fi
	if [[ ! -f "$dest" ]]; then
		cp -a "$src" "$dest"
		log "已备份: $src -> $dest"
	fi
}

patch_py() {
	need_python
	python3 - "$@" <<'PY'
import pathlib, re, sys

cmd, path = sys.argv[1], sys.argv[2]
file = pathlib.Path(path)

SWITCH_KEYS = ("Caps_Lock", "Shift_L", "Shift_R", "Control_L", "Control_R")
BINDS = (
    "Control+Shift+2",
    "Control+Shift+at",
    "Shift+space",
    "Control+Shift+J",
    "Control+Shift+K",
)

def indent_of(line):
    return len(line) - len(line.lstrip(" "))

def top_key(line):
    if line.startswith(" ") or line.startswith("\t") or line.startswith("#"):
        return None
    m = re.match(r"^([A-Za-z0-9_]+):\s*(?:#.*)?$", line.rstrip("\n"))
    return m.group(1) if m else None

def patch_default(text):
    lines = text.splitlines(keepends=True)
    changed = False
    # 定位 ascii_composer -> switch_key，没有则用顶层 switch_key
    ascii_at = None
    switch_at = None
    ascii_indent = 0
    for i, line in enumerate(lines):
        key = top_key(line) if ascii_at is None else None
        if key == "ascii_composer":
            ascii_at = i
            ascii_indent = indent_of(line)
            continue
        if ascii_at is not None and switch_at is None:
            if top_key(line) is not None and i != ascii_at:
                break
            m = re.match(r"^(\s*)switch_key:\s*(?:#.*)?$", line.rstrip("\n"))
            if m and len(m.group(1)) > ascii_indent:
                switch_at = i
                break
    if switch_at is None:
        for i, line in enumerate(lines):
            if top_key(line) == "switch_key":
                switch_at = i
                break
    if switch_at is None:
        block = (
            "\nascii_composer:\n"
            "  switch_key:\n"
            "    Caps_Lock: noop\n"
            "    Shift_L: noop\n"
            "    Shift_R: noop\n"
            "    Control_L: noop\n"
            "    Control_R: noop\n"
        )
        if text and not text.endswith("\n"):
            text += "\n"
        text += block
        changed = True
        lines = text.splitlines(keepends=True)
        for i, line in enumerate(lines):
            if re.match(r"^\s*switch_key:\s*(?:#.*)?$", line.rstrip("\n")):
                switch_at = i
    switch_indent = indent_of(lines[switch_at])
    end = len(lines)
    child_indent = None
    for j in range(switch_at + 1, len(lines)):
        raw = lines[j]
        if not raw.strip() or raw.lstrip().startswith("#"):
            continue
        ind = indent_of(raw)
        if ind <= switch_indent:
            end = j
            break
        if child_indent is None:
            child_indent = ind
    if child_indent is None:
        child_indent = switch_indent + 2
    found = {}
    for j in range(switch_at + 1, end):
        m = re.match(r"^(\s*)([A-Za-z0-9_]+):\s*(\S+)(.*)$", lines[j].rstrip("\n"))
        if not m:
            continue
        if len(m.group(1)) < child_indent:
            continue
        name, val, tail = m.group(2), m.group(3), m.group(4)
        if name in SWITCH_KEYS:
            found[name] = j
            if val != "noop":
                nl = "\n" if lines[j].endswith("\n") else ""
                lines[j] = f"{m.group(1)}{name}: noop{tail}{nl}"
                changed = True
    insert_at = end
    missing = [k for k in SWITCH_KEYS if k not in found]
    if missing:
        pad = " " * child_indent
        extra = "".join(f"{pad}{k}: noop\n" for k in missing)
        lines.insert(insert_at, extra if extra.endswith("\n") else extra + "\n")
        # insert of a multi-line string is one element; split it
        chunk = lines.pop(insert_at)
        for n, part in enumerate(chunk.splitlines(keepends=True)):
            if part and not part.endswith("\n"):
                part += "\n"
            lines.insert(insert_at + n, part)
        changed = True

    text = "".join(lines)
    # 绑定：文件里已有同名 accept 就不再加
    present = set()
    for accept in BINDS:
        if re.search(r"accept:\s*['\"]?" + re.escape(accept) + r"['\"]?", text):
            present.add(accept)
    need = [a for a in BINDS if a not in present]
    if need:
        lines = text.splitlines(keepends=True)
        bind_at = None
        bind_indent = 0
        for i, line in enumerate(lines):
            m = re.match(r"^(\s*)bindings:\s*(?:#.*)?$", line.rstrip("\n"))
            if m and bind_at is None and "key_binder" in "".join(lines[max(0, i - 40):i]):
                bind_at = i
                bind_indent = len(m.group(1))
        item_indent = bind_indent + 2
        if bind_at is not None:
            for j in range(bind_at + 1, len(lines)):
                raw = lines[j]
                if not raw.strip() or raw.lstrip().startswith("#"):
                    continue
                if indent_of(raw) <= bind_indent:
                    break
                if raw.lstrip().startswith("-"):
                    item_indent = indent_of(raw)
                    break
            pad = " " * item_indent
            extra = "".join(
                f"{pad}- {{ when: always, toggle: ascii_mode, accept: {a} }}\n" for a in need
            )
            # 插在 bindings: 的下一块之前，紧跟在该键的现有条目后
            insert = bind_at + 1
            j = bind_at + 1
            while j < len(lines):
                raw = lines[j]
                if not raw.strip() or raw.lstrip().startswith("#"):
                    j += 1
                    continue
                if indent_of(raw) <= bind_indent:
                    break
                insert = j + 1
                j += 1
            lines.insert(insert, extra)
            chunk = lines.pop(insert)
            for n, part in enumerate(chunk.splitlines(keepends=True)):
                lines.insert(insert + n, part if part.endswith("\n") else part + "\n")
            text = "".join(lines)
            changed = True
        else:
            if text and not text.endswith("\n"):
                text += "\n"
            text += "\nkey_binder:\n  bindings:\n"
            text += "".join(
                f"    - {{ when: always, toggle: ascii_mode, accept: {a} }}\n" for a in need
            )
            changed = True
    return text, changed

def patch_schema(text):
    lines = text.splitlines(keepends=True)
    changed = False
    idx = None
    base = 0
    for i, line in enumerate(lines):
        m = re.match(r"^(\s*)-\s*name:\s*ascii_mode\s*(?:#.*)?$", line.rstrip("\n"))
        if m:
            idx = i
            base = len(m.group(1))
            break
        m = re.match(r"^(\s*)name:\s*ascii_mode\s*(?:#.*)?$", line.rstrip("\n"))
        if m:
            idx = i
            base = len(m.group(1))
            break
    if idx is None:
        if text and not text.endswith("\n"):
            text += "\n"
        text += (
            "\nswitches:\n"
            "  - name: ascii_mode\n"
            "    reset: 0\n"
            "    states: [ 中, Ａ ]\n"
        )
        return text, True
    end = len(lines)
    for j in range(idx + 1, len(lines)):
        raw = lines[j]
        if not raw.strip() or raw.lstrip().startswith("#"):
            continue
        ind = indent_of(raw)
        if ind < base or (ind == base and raw.lstrip().startswith("-")):
            end = j
            break
    reset_at = None
    for j in range(idx + 1, end):
        m = re.match(r"^(\s*)reset:\s*(\d+)(.*)$", lines[j].rstrip("\n"))
        if m:
            reset_at = j
            if m.group(2) != "0":
                nl = "\n" if lines[j].endswith("\n") else ""
                lines[j] = f"{m.group(1)}reset: 0{m.group(3)}{nl}"
                changed = True
            break
    if reset_at is None:
        # 跟 name 对齐；「- name」那行的值缩进是 base+2
        pad = " " * (base + 2)
        if lines[idx].lstrip().startswith("-"):
            pad = " " * (base + 2)
        nl = "\n" if lines[idx].endswith("\n") else ""
        if not lines[idx].endswith("\n"):
            lines[idx] = lines[idx] + "\n"
        lines.insert(idx + 1, f"{pad}reset: 0\n")
        changed = True
    return "".join(lines), changed

def patch_fcitx(text):
    changed = False
    if re.search(r"(?m)^[ \t]*ShareStateAmongWindow[ \t]*=[ \t]*All[ \t]*(?:#.*)?$", text):
        return text, False
    if re.search(r"(?m)^[ \t]*ShareStateAmongWindow[ \t]*=", text):
        text2, n = re.subn(
            r"(?m)^([ \t]*ShareStateAmongWindow[ \t]*=[ \t]*)\S+",
            r"\1All",
            text,
            count=1,
        )
        return text2, n > 0
    if re.search(r"(?m)^\[Program\][ \t]*$", text):
        text2, n = re.subn(
            r"(?m)^(\[Program\][ \t]*\n)",
            r"\1ShareStateAmongWindow=All\n",
            text,
            count=1,
        )
        return text2, n > 0
    if text and not text.endswith("\n"):
        text += "\n"
    text += "\n[Program]\nShareStateAmongWindow=All\n"
    return text, True

def main():
    if not file.is_file():
        print("missing")
        return
    original = file.read_text(encoding="utf-8")
    if cmd == "default":
        updated, changed = patch_default(original)
    elif cmd == "schema":
        updated, changed = patch_schema(original)
    elif cmd == "fcitx":
        updated, changed = patch_fcitx(original)
    else:
        sys.exit(2)
    if changed and updated != original:
        file.write_text(updated, encoding="utf-8")
        print("changed")
    else:
        print("same")

if __name__ == "__main__":
    main()
PY
}

cmd_status() {
	local f
	echo "目录: $FCITX_DIR"
	echo "备份: $BACKUP_DIR"
	if [[ ! -d "$RIME_DIR" ]]; then
		echo "没有 $RIME_DIR 。这台不像是要修的 fcitx4 + rime。"
		return 0
	fi
	if [[ -f "$RIME_DIR/default.yaml" ]]; then
		echo "-- default.yaml 的 switch_key --"
		awk '
			/^ascii_composer:/ { a=1; next }
			a && /^[^ #]/ { a=0 }
			a && /switch_key:/ { s=1; next }
			s && /^[^ #]/ && $0 !~ /^[[:space:]]/ { s=0 }
			s && /^[[:space:]]*(Caps_Lock|Shift_L|Shift_R|Control_L|Control_R):/ { print }
		' "$RIME_DIR/default.yaml" || true
	else
		echo "没有 default.yaml"
	fi
	if [[ -f "$FCITX_DIR/config" ]]; then
		grep -n 'ShareStateAmongWindow' "$FCITX_DIR/config" || echo "config 里没有 ShareStateAmongWindow"
	else
		echo "没有 $FCITX_DIR/config"
	fi
	local schema hit=0
	for schema in "$RIME_DIR"/*.schema.yaml; do
		[[ -f "$schema" ]] || continue
		if grep -q 'name:[[:space:]]*ascii_mode' "$schema"; then
			hit=1
			echo "-- $(basename "$schema") ascii_mode --"
			awk '
				/name:[[:space:]]*ascii_mode/ { p=1 }
				p && /reset:/ { print; p=0 }
			' "$schema" || true
		fi
	done
	[[ "$hit" -eq 1 ]] || echo "没有带 ascii_mode 的方案文件"
	if [[ -x "$ZH_BIN" ]] && grep -q "$ZH_MARK" "$ZH_BIN"; then
		echo "zh: 已安装 $ZH_BIN"
	elif [[ -e "$ZH_BIN" ]]; then
		echo "zh: $ZH_BIN 已存在，但不是本脚本写的"
	else
		echo "zh: 未安装"
	fi
}

install_zh() {
	if [[ -e "$ZH_BIN" ]] && ! grep -q "$ZH_MARK" "$ZH_BIN" 2>/dev/null; then
		warn "已有 $ZH_BIN ，不是本脚本写的，没有覆盖"
		return 0
	fi
	if [[ -f "$ZH_BIN" ]] && grep -q "$ZH_MARK" "$ZH_BIN" 2>/dev/null; then
		log "已正确  $ZH_BIN"
		return 0
	fi
	mkdir -p "$(dirname "$ZH_BIN")"
	cat >"$ZH_BIN" <<EOF
#!/bin/bash
# ${ZH_MARK}
# 切到 rime 再按一次 Shift+空格。这是切换，不确定当前中英时再执行一次。
fcitx-remote -o
fcitx-remote -s rime
sleep 0.2
if command -v xdotool >/dev/null 2>&1; then
	xdotool key --clearmodifiers shift+space
else
	echo "没有 xdotool，已打开 rime，请再按一次 Shift+空格" >&2
fi
EOF
	chmod 755 "$ZH_BIN"
	log "已安装 $ZH_BIN"
}

reload_fcitx() {
	if ! command -v fcitx-remote >/dev/null 2>&1; then
		warn "没有 fcitx-remote。配置已写入，登录后在托盘里对 rime 重新部署。"
		return 0
	fi
	if ! pgrep -x fcitx >/dev/null 2>&1; then
		warn "fcitx 没在跑。配置已写入，下次启动会读到。也可稍后执行: fcitx-remote -r"
		return 0
	fi
	fcitx-remote -r >/dev/null 2>&1 || true
	log "已让 fcitx 重新读配置（fcitx-remote -r）"
	log "若候选还是旧的，右键托盘里的 rime，选重新部署。"
}

cmd_apply() {
	[[ -d "$RIME_DIR" ]] || die "没有 $RIME_DIR 。请在装了 fcitx4 + rime 的那台机器上运行。"
	[[ -f "$RIME_DIR/default.yaml" ]] || die "没有 $RIME_DIR/default.yaml"
	local schema result changed=0
	backup_file "$RIME_DIR/default.yaml"
	result=$(patch_py default "$RIME_DIR/default.yaml")
	if [[ "$result" == changed ]]; then
		log "已改 default.yaml：Shift 不再切英文，并加上中英切换键"
		changed=1
	else
		log "已正确  default.yaml"
	fi
	local any_schema=0
	for schema in "$RIME_DIR"/*.schema.yaml; do
		[[ -f "$schema" ]] || continue
		grep -q 'name:[[:space:]]*ascii_mode' "$schema" || continue
		any_schema=1
		backup_file "$schema"
		result=$(patch_py schema "$schema")
		if [[ "$result" == changed ]]; then
			log "已改 $(basename "$schema")：ascii_mode reset=0（重新部署回中文）"
			changed=1
		else
			log "已正确  $(basename "$schema")"
		fi
	done
	if [[ "$any_schema" -eq 0 ]]; then
		warn "没有找到带 ascii_mode 的方案。白霜一般是 rime_frost.schema.yaml。"
	fi
	if [[ -f "$FCITX_DIR/config" ]]; then
		backup_file "$FCITX_DIR/config"
		result=$(patch_py fcitx "$FCITX_DIR/config")
		if [[ "$result" == changed ]]; then
			log "已改 fcitx config：ShareStateAmongWindow=All"
			changed=1
		else
			log "已正确  ShareStateAmongWindow=All"
		fi
	else
		warn "没有 $FCITX_DIR/config ，窗口共享状态没改"
	fi
	install_zh
	reload_fcitx
	if [[ "$changed" -eq 0 ]]; then
		log "配置本来就是这一套，没有新的改动"
	fi
}

cmd_undo() {
	[[ -d "$BACKUP_DIR" ]] || die "没有备份，无法还原: $BACKUP_DIR"
	local bak dest
	if [[ -f "$BACKUP_DIR/rime-default.yaml.bak" ]]; then
		cp -a "$BACKUP_DIR/rime-default.yaml.bak" "$RIME_DIR/default.yaml"
		log "已还原 default.yaml"
	fi
	if [[ -f "$BACKUP_DIR/fcitx-config.bak" ]]; then
		cp -a "$BACKUP_DIR/fcitx-config.bak" "$FCITX_DIR/config"
		log "已还原 fcitx config"
	fi
	for bak in "$BACKUP_DIR"/rime-*.schema.yaml.bak; do
		[[ -f "$bak" ]] || continue
		dest="$RIME_DIR/$(basename "$bak" | sed 's/^rime-//; s/\.bak$//')"
		cp -a "$bak" "$dest"
		log "已还原 $(basename "$dest")"
	done
	if [[ -f "$ZH_BIN" ]] && grep -q "$ZH_MARK" "$ZH_BIN"; then
		rm -f "$ZH_BIN"
		log "已删除 $ZH_BIN"
	fi
	reload_fcitx
}

usage() {
	cat <<EOF
用法: $(basename "$0") [--status|--apply|--undo|--help]

  --status  查看现在的 Shift 键和窗口共享（默认，不改文件）
  --apply   备份后改配置。备份在 $BACKUP_DIR
  --undo    按备份还原

修的是银河麒麟上 fcitx4 + rime 打字跳英文：
  左 Shift 不再切到英文，只出大写。
  中英切换用 Shift+空格，或 Ctrl+Shift+2 / J / K。
  各窗口共用同一种中/英状态。
不使用 Lua。
EOF
}

case "${1:---status}" in
	--apply|apply) cmd_apply ;;
	--undo|undo) cmd_undo ;;
	--status|status) cmd_status ;;
	-h|--help|help) usage ;;
	*) die "未知参数: $1（见 --help）" ;;
esac
