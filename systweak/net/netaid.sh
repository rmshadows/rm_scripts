#!/usr/bin/env bash
# netaid —— 断网急救箱。查上不了网卡在哪一步。
#
# 只查看。不改网卡、不改路由、不改 DNS。
# 有网之后要开关网卡用 netswitch，要指定走哪块网卡用 routeedit。
#
# 用法：
#   netaid            有图形就开窗口，没有就进终端菜单
#   netaid --tui      强制终端菜单
#   netaid --check    只在终端打印结果
#   netaid --install  装到 ~/.local/bin/netaid
#   netaid --uninstall
#
# 窗口大小记在 ~/.config/systweak/netaid.geom ，删掉这个文件就恢复默认大小。
set -euo pipefail

SELF=$(readlink -f "$0")

die() {
	echo "$*" >&2
	exit 1
}

python_bin() {
	if [[ -x /usr/bin/python3 ]]; then
		printf '%s\n' /usr/bin/python3
	else
		command -v python3
	fi
}

py() {
	local bin
	bin=$(python_bin)
	[[ -n "$bin" ]] || die "没有 python3"
	"$bin" - "$SELF" "$@" <<'PY'
import os
import socket
import subprocess
import sys
import threading

SELF = sys.argv[1]
ARGS = sys.argv[2:]
GEOM = os.path.join(os.path.expanduser("~"), ".config", "systweak", "netaid.geom")
PUBLIC = ("223.5.5.5", "1.2.4.8", "119.29.29.29")
NAMES = ("www.qq.com", "www.baidu.com")


def run(args, timeout=4):
    try:
        proc = subprocess.run(args, text=True, capture_output=True, timeout=timeout, check=False)
        return proc.returncode, proc.stdout or "", proc.stderr or ""
    except (OSError, subprocess.TimeoutExpired) as exc:
        return 1, "", str(exc)


def split_nm(line):
    parts = []
    buf = []
    escaped = False
    for ch in line:
        if escaped:
            buf.append(ch)
            escaped = False
        elif ch == "\\":
            escaped = True
        elif ch == ":":
            parts.append("".join(buf))
            buf = []
        else:
            buf.append(ch)
    parts.append("".join(buf))
    return parts


def first_addr(text):
    for token in text.replace("|", " ").replace(",", " ").split():
        if token.count(".") == 3:
            return token.split("/", 1)[0]
    return ""


def ping(host):
    code, _out, _err = run(["ping", "-4", "-c", "1", "-W", "2", host], timeout=4)
    return code == 0


def tcp(host, port):
    try:
        sock = socket.create_connection((host, port), 3)
    except OSError:
        return False
    sock.close()
    return True


def public_tcp():
    for host in PUBLIC:
        if tcp(host, 443):
            return host
    return ""


def resolve_name():
    old = socket.getdefaulttimeout()
    socket.setdefaulttimeout(3)
    try:
        for name in NAMES:
            try:
                infos = socket.getaddrinfo(name, 443, socket.AF_INET, socket.SOCK_STREAM)
            except OSError:
                continue
            addrs = []
            for item in infos:
                ip = item[4][0]
                if ip not in addrs:
                    addrs.append(ip)
            if addrs:
                return name, addrs[0]
        return "", ""
    finally:
        socket.setdefaulttimeout(old)


def dns_servers():
    found = []
    code, out, _err = run(["resolvectl", "dns"], timeout=3)
    if code == 0:
        for token in out.replace(":", " ").split():
            if token.count(".") == 3 and token not in found:
                found.append(token.split("/")[0])
    if found:
        return found
    code, out, _err = run(["nmcli", "-t", "-f", "IP4.DNS", "device", "show"], timeout=4)
    if code == 0:
        for token in out.replace("|", " ").replace(":", " ").split():
            if token.count(".") == 3 and token not in found:
                found.append(token)
    return found


def devices():
    code, out, err = run(["nmcli", "-t", "-f", "DEVICE,TYPE,STATE", "device", "status"], timeout=4)
    if code != 0:
        return None, (err or out or "读网卡失败").strip()
    rows = []
    for line in out.splitlines():
        parts = split_nm(line)
        if len(parts) < 3:
            continue
        name, kind, state = parts[0], parts[1], parts[2]
        if kind not in ("ethernet", "wifi") or not name:
            continue
        _c, show, _e = run(["nmcli", "-g", "IP4.ADDRESS,IP4.GATEWAY", "device", "show", name], timeout=4)
        lines = show.splitlines()
        addr = first_addr(lines[0]) if lines else ""
        gw = first_addr(lines[1]) if len(lines) > 1 else ""
        rows.append({"name": name, "type": kind, "state": state, "addr": addr, "gw": gw})
    return rows, ""


def radio():
    code, out, _err = run(["nmcli", "-g", "WIFI-HW,WIFI", "radio"], timeout=3)
    if code != 0:
        return "", ""
    parts = out.replace(":", " ").split()
    hw = parts[0] if parts else ""
    soft = parts[1] if len(parts) > 1 else ""
    return hw, soft


def networking_on():
    code, out, _err = run(["nmcli", "networking"], timeout=3)
    if code != 0:
        return True
    return out.strip() != "disabled"


def default_route():
    code, out, _err = run(["ip", "-4", "route", "show", "default"], timeout=3)
    if code != 0:
        return None
    best = None
    for line in out.splitlines():
        parts = line.split()
        if "via" not in parts or "dev" not in parts:
            continue
        gw = parts[parts.index("via") + 1]
        dev = parts[parts.index("dev") + 1]
        metric = 0
        if "metric" in parts:
            try:
                metric = int(parts[parts.index("metric") + 1])
            except ValueError:
                metric = 0
        if best is None or metric < best[0]:
            best = (metric, dev, gw)
    if best is None:
        return None
    return {"metric": best[0], "dev": best[1], "gw": best[2]}


def kind_name(dev):
    return "有线" if dev["type"] == "ethernet" else "无线"


def state_name(state):
    if state.startswith("connected"):
        return "已连接"
    if state.startswith("connecting"):
        return "正在连接"
    if state.startswith("disconnected"):
        return "未连接"
    if state.startswith("unavailable"):
        return "没有链路"
    if state.startswith("unmanaged"):
        return "未托管"
    return state


def private_dns(servers):
    import ipaddress
    bad = []
    for server in servers:
        try:
            if ipaddress.ip_address(server).is_private:
                bad.append(server)
        except ValueError:
            continue
    return bad


def diagnose():
    rows = []

    def add(level, text):
        rows.append((level, text))

    def finish(ok, headline):
        return {"ok": ok, "headline": headline, "rows": rows}

    nics, err = devices()
    if nics is None:
        add("bad", err)
        return finish(False, "查不了网络：" + err)
    if not nics:
        add("bad", "没有有线或无线网卡。")
        return finish(False, "上不了网：没有有线或无线网卡。")

    if not networking_on():
        add("bad", "系统的网络总开关是关的。")
        return finish(False, "上不了网：系统的网络总开关是关的。")

    hw, soft = radio()
    if hw == "disabled":
        add("info", "无线硬件开关是关的，软件打不开。")
    elif soft == "disabled":
        add("info", "无线软件开关是关的。")
    elif soft == "enabled":
        add("ok", "无线软件开关是开的。")

    connected = []
    for dev in nics:
        label = kind_name(dev) + " " + dev["name"] + " " + state_name(dev["state"])
        if dev["addr"]:
            label += "，地址 " + dev["addr"]
            if dev["gw"]:
                label += "，网关 " + dev["gw"]
        if dev["state"].startswith("connected") and dev["addr"]:
            add("ok", label)
            connected.append(dev)
        elif dev["state"].startswith("connected"):
            add("bad", label + "，没有 IPv4 地址")
        else:
            add("info", label)

    if not connected:
        ethernet_down = [dev for dev in nics if dev["type"] == "ethernet" and not dev["state"].startswith("connected")]
        wifi_off = soft == "disabled" or hw == "disabled"
        if wifi_off and ethernet_down and not any(dev["type"] == "wifi" and dev["state"].startswith("connected") for dev in nics):
            return finish(False, "上不了网：无线是关的，有线也没有连上。")
        return finish(False, "上不了网：网卡没有拿到 IPv4 地址。")

    route = default_route()
    if route is None:
        add("bad", "没有 IPv4 默认路由。")
        return finish(False, "上不了外网：没有默认路由，只能访问本机这边的网段。")
    add("ok", "默认上网走 " + route["dev"] + "，网关 " + route["gw"] + "，优先级 " + str(route["metric"]))

    gw_ok = ping(route["gw"])
    if gw_ok:
        add("ok", "网关 " + route["gw"] + " 有回应。")
    else:
        add("info", "网关 " + route["gw"] + " 没有回应 ping。")

    reached = public_tcp()
    if reached:
        add("ok", "公网地址 " + reached + " 的 443 端口能连上。")
    else:
        add("bad", "公网地址连不上（试了 " + "、".join(PUBLIC) + " 的 443 端口）。")

    servers = dns_servers()
    name, addr = resolve_name()
    if name:
        add("ok", name + " 解析到 " + addr + "。")
    else:
        extra = ""
        if servers:
            extra = "当前 DNS：" + "、".join(servers) + "。"
            quiet = [server for server in private_dns(servers) if not ping(server)]
            if quiet:
                extra += " 其中 " + "、".join(quiet) + " 是内网地址，而且没有回应。"
        add("bad", "解析不了 www.qq.com 和 www.baidu.com。" + extra)

    if not reached and not name:
        if not gw_ok:
            return finish(False, "上不了网：网关 " + route["gw"] + " 没有回应，公网地址也连不上。")
        return finish(False, "上不了网：网关是通的，但公网地址连不上，域名也解析不了。")
    if not reached:
        return finish(False, "域名能解析，但公网地址连不上。")
    if not name:
        return finish(False, "电脑到公网地址是通的，但解析不了域名。")
    if not gw_ok:
        add("info", "网关不回应 ping，不过公网和域名都通。")
    return finish(True, "网络是通的。域名能解析，公网地址也能连上。")


def report_text(result):
    prefix = {"ok": "通过", "bad": "失败", "info": "提示"}
    lines = [result["headline"], ""]
    for level, text in result["rows"]:
        lines.append(prefix.get(level, "提示") + "  " + text)
    return "\n".join(lines) + "\n"


def load_window_size(default_w, default_h):
    try:
        text = open(GEOM, encoding="utf-8").read().split()
        width, height = int(text[0]), int(text[1])
    except (OSError, ValueError, IndexError):
        return default_w, default_h
    if width < 420 or height < 320:
        return default_w, default_h
    return width, height


def save_window_size(width, height):
    if width < 420 or height < 320:
        return
    os.makedirs(os.path.dirname(GEOM), exist_ok=True)
    tmp = GEOM + ".tmp"
    with open(tmp, "w", encoding="utf-8") as handle:
        handle.write("%d %d\n" % (width, height))
    os.replace(tmp, GEOM)


def gui():
    import gi
    gi.require_version("Gtk", "3.0")
    from gi.repository import GLib, Gtk

    class App(Gtk.Window):
        def __init__(self):
            super().__init__(title="断网急救箱")
            self._geom_timer = None
            self._last_size = None
            self._closing = False
            self._saved_size = load_window_size(640, 520)
            self.set_default_size(*self._saved_size)
            self.set_position(Gtk.WindowPosition.CENTER)
            self.connect("configure-event", self.on_configure)
            self.connect("delete-event", self.on_delete)
            self.connect("destroy", self.on_destroy)

            header = Gtk.HeaderBar()
            header.set_show_close_button(True)
            header.set_title("断网急救箱")
            header.set_subtitle("只查看，不改网卡和路由")
            self.set_titlebar(header)

            root = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=8)
            root.set_margin_top(8)
            root.set_margin_bottom(8)
            root.set_margin_start(8)
            root.set_margin_end(8)

            self.headline = Gtk.Label(xalign=0)
            self.headline.set_line_wrap(True)
            self.headline.set_selectable(True)
            self.headline.set_text("正在检查…")
            root.pack_start(self.headline, False, False, 0)

            scroll = Gtk.ScrolledWindow()
            scroll.set_policy(Gtk.PolicyType.NEVER, Gtk.PolicyType.AUTOMATIC)
            self.rows = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=6)
            scroll.add(self.rows)
            root.pack_start(scroll, True, True, 0)

            note = Gtk.Label(xalign=0)
            note.set_line_wrap(True)
            note.set_text("有网之后要开关网卡用 netswitch，要改走哪块网卡用 routeedit。")
            note.get_style_context().add_class("dim-label")
            root.pack_start(note, False, False, 0)

            self.button = Gtk.Button.new_with_label("再查一次")
            self.button.set_halign(Gtk.Align.START)
            self.button.connect("clicked", lambda *_: self.start())
            root.pack_start(self.button, False, False, 0)
            self.add(root)
            GLib.idle_add(self.start)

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

        def start(self):
            self.button.set_sensitive(False)
            self.headline.set_text("正在检查…")

            def work():
                result = diagnose()
                GLib.idle_add(self.show_result, result)

            threading.Thread(target=work, daemon=True).start()

        def show_result(self, result):
            self.headline.set_text(result["headline"])
            for child in list(self.rows.get_children()):
                self.rows.remove(child)
            prefix = {"ok": "通过", "bad": "失败", "info": "提示"}
            for level, text in result["rows"]:
                label = Gtk.Label(xalign=0)
                label.set_line_wrap(True)
                label.set_selectable(True)
                label.set_text(prefix.get(level, "提示") + "  " + text)
                self.rows.pack_start(label, False, False, 0)
            self.rows.show_all()
            self.button.set_sensitive(True)
            return False

    win = App()
    win.show_all()
    Gtk.main()


def main():
    if not ARGS or ARGS == ["--gui"]:
        try:
            gui()
        except Exception as exc:
            result = diagnose()
            sys.stdout.write(report_text(result))
            print("窗口没打开：" + str(exc), file=sys.stderr)
            raise SystemExit(0 if result["ok"] else 1)
        return
    if ARGS == ["--check"]:
        result = diagnose()
        sys.stdout.write(report_text(result))
        raise SystemExit(0 if result["ok"] else 1)
    print("用法：netaid            打开窗口", file=sys.stderr)
    print("      netaid --check    只打印结果", file=sys.stderr)
    raise SystemExit(2)


if __name__ == "__main__":
    main()
PY
}

install_path() {
	printf '%s\n' "${HOME}/.local/bin/netaid"
}

cmd_install() {
	local dest updated=0
	[[ "$(id -u)" -eq 0 ]] && die "请用桌面用户执行：netaid --install"
	dest=$(install_path)
	mkdir -p "$(dirname "$dest")"
	if [[ -f "$dest" ]] && cmp -s "$SELF" "$dest"; then
		echo "已是最新  $dest"
		return 0
	fi
	[[ -f "$dest" ]] && updated=1
	cp -f "$SELF" "$dest"
	chmod 755 "$dest"
	if [[ "$updated" -eq 1 ]]; then
		echo "已更新  $dest"
	else
		echo "已安装  $dest"
	fi
	echo "终端里执行：netaid"
}

cmd_uninstall() {
	local dest
	[[ "$(id -u)" -eq 0 ]] && die "请用桌面用户执行：netaid --uninstall"
	dest=$(install_path)
	if [[ ! -e "$dest" ]]; then
		echo "没有安装：$dest"
		return 0
	fi
	if ! grep -q 'netaid ——' "$dest" 2>/dev/null; then
		die "$dest 不是 netaid，没有删除"
	fi
	rm -f "$dest"
	echo "已卸掉  $dest"
}

choose_tui() {
	local choice text
	while true; do
		if command -v whiptail >/dev/null 2>&1; then
			choice=$(whiptail --title "断网急救箱" --menu "方向键选择，回车确认。" 14 60 4 \
				check "再查一次" \
				quit "退出" 3>&1 1>&2 2>&3 </dev/tty) || return 0
		else
			printf '\n======== 断网急救箱 ========\n'
			printf '  1) 再查一次\n'
			printf '  q) 退出\n'
			printf '请选择: '
			read -r choice </dev/tty || true
			case "$choice" in
			1|"") choice=check ;;
			q|Q) choice=quit ;;
			*) echo "无效选择" >&2; continue ;;
			esac
		fi
		case "$choice" in
		check)
			text="$(py --check 2>&1)"
			if command -v whiptail >/dev/null 2>&1; then
				whiptail --title "断网急救箱" --msgbox "$text" 20 72 </dev/tty
			else
				printf '%s\n\n回车继续… ' "$text"
				read -r _ </dev/tty || true
			fi
			;;
		quit|"") return 0 ;;
		esac
	done
}

case "${1:-}" in
	--check)
		py --check
		;;
	--tui|tui)
		choose_tui
		;;
	--install)
		cmd_install
		;;
	--uninstall)
		cmd_uninstall
		;;
	--help|-h)
		sed -n '2,12p' "$SELF"
		echo "  netaid --tui      终端菜单"
		;;
	"")
		if [[ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]]; then
			py --gui
		else
			choose_tui
		fi
		;;
	*)
		die "用法：netaid [--check|--tui]"
		;;
esac
