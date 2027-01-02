#!/usr/bin/env python3
"""文档搜索窗口。Windows / Linux / Mac 共用。搜索走 search_ops，不调用 bash。

文档搜索
Copyright (C) 2026 rmshadows

This program is free software: you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation, either version 3 of the License, or
(at your option) any later version.
"""

from __future__ import annotations

import json
import os
import re
import shutil
import subprocess
import sys
import threading
import tkinter as tk
import webbrowser
from pathlib import Path
from tkinter import filedialog, font as tkfont, messagebox, ttk
from urllib.parse import unquote, urlparse

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))


def _site_paths() -> list[str]:
    paths = []
    for item in sys.path:
        if item and ("site-packages" in item or "dist-packages" in item):
            paths.append(item)
    return paths


def _add_path(path: Path) -> None:
    text = str(path)
    if path.is_dir() and text not in sys.path:
        sys.path.insert(0, text)


def _drop_user_python_paths() -> None:
    blocked = [str(Path.home() / ".PythonVenv")]
    cache = os.environ.get("XDG_CACHE_HOME") or str(Path.home() / ".cache")
    blocked.append(str(Path(cache) / "search-tools" / "site-packages"))
    if sys.platform == "win32":
        base = os.environ.get("LOCALAPPDATA") or str(Path.home())
        blocked.append(str(Path(base) / "search-tools" / "site-packages"))
    elif sys.platform == "darwin":
        blocked.append(str(Path.home() / "Library" / "Caches" / "search-tools" / "site-packages"))
    sys.path[:] = [item for item in sys.path if item and not any(mark in item for mark in blocked)]


def _add_venv_site() -> None:
    """Office 依赖在 ~/.PythonVenv。改用系统 Python 开窗口时也要能找到。打包程序只用自带依赖。"""
    if getattr(sys, "frozen", False):
        _drop_user_python_paths()
        return
    root = Path.home() / ".PythonVenv" / "lib"
    if root.is_dir():
        for site in sorted(root.glob("python*/site-packages")):
            _add_path(site)


def _tk_int(value, default: int = 0) -> int:
    if value is None or value == "":
        return default
    try:
        return int(value)
    except (TypeError, ValueError):
        try:
            return int(str(value))
        except (TypeError, ValueError):
            return default


def _linux_tk_looks_limited() -> bool:
    probe = tk.Tk()
    probe.withdraw()
    families = set(tkfont.families())
    default = tkfont.nametofont("TkDefaultFont").actual().get("family", "")
    probe.destroy()
    if len(families) < 200:
        return True
    if str(default).lower() in {"helvetica", "fixed", "clean"}:
        return True
    return False


def ensure_modern_tk() -> None:
    """conda 自带的 Tk 常常没有 Xft，中文字会变成又小又糊的点阵字。"""
    if getattr(sys, "frozen", False):
        return
    if os.environ.get("SEARCHTOOLS_TK_REEXEC") == "1":
        return
    if not sys.platform.startswith("linux"):
        return
    try:
        limited = _linux_tk_looks_limited()
    except Exception:
        return
    if not limited:
        return
    for candidate in ("/usr/bin/python3", "/usr/bin/python3.13"):
        if not (os.path.isfile(candidate) and os.access(candidate, os.X_OK)):
            continue
        env = os.environ.copy()
        extra = _site_paths()
        extra.append(str(HERE))
        venv_lib = Path.home() / ".PythonVenv" / "lib"
        if venv_lib.is_dir():
            extra.extend(str(site) for site in sorted(venv_lib.glob("python*/site-packages")))
        if env.get("PYTHONPATH"):
            extra.append(env["PYTHONPATH"])
        env["PYTHONPATH"] = os.pathsep.join(extra)
        env["SEARCHTOOLS_TK_REEXEC"] = "1"
        os.execve(candidate, [candidate, os.path.abspath(__file__), *sys.argv[1:]], env)


_add_venv_site()
import search_ops

search_ops.add_local_site()


def dialog_parent(root):
    try:
        grabbed = root.grab_current()
        if grabbed is not None:
            return grabbed.winfo_toplevel()
    except Exception:
        pass
    try:
        focused = root.focus_get()
        if focused is not None:
            return focused.winfo_toplevel()
    except Exception:
        pass
    return root


def present_dialog(win, parent) -> None:
    try:
        parent.grab_release()
    except Exception:
        pass
    win.transient(parent)
    win.lift()
    try:
        win.attributes("-topmost", True)

        def clear_topmost() -> None:
            try:
                if win.winfo_exists():
                    win.attributes("-topmost", False)
            except Exception:
                pass

        win.after(120, clear_topmost)
    except Exception:
        pass
    win.grab_set()
    win.focus_force()

    def restore(event) -> None:
        if event.widget is not win or not parent.winfo_exists():
            return
        try:
            parent.lift()
            parent.focus_set()
            if isinstance(parent, tk.Toplevel):
                parent.grab_set()
        except Exception:
            pass

    win.bind("<Destroy>", restore, add="+")


def _zenity_filters(filetypes) -> list[str]:
    args: list[str] = []
    for label, pattern in filetypes or ():
        args.extend(["--file-filter", f"{label} | {pattern}"])
    return args


def _run_zenity(args: list[str]) -> str | None:
    if not sys.platform.startswith("linux") or not shutil.which("zenity"):
        return None
    try:
        proc = subprocess.run(["zenity", *args], text=True, capture_output=True)
    except OSError:
        return None
    if proc.returncode != 0:
        return ""
    return (proc.stdout or "").strip()


def ask_open_file(parent, title: str, filetypes=None) -> str:
    chosen = _run_zenity(["--file-selection", f"--title={title}", *_zenity_filters(filetypes)])
    if chosen is not None:
        return chosen
    return filedialog.askopenfilename(parent=parent, title=title, filetypes=filetypes) or ""


def ask_directory(parent, title: str, initialdir: str = "") -> str:
    args = ["--file-selection", "--directory", f"--title={title}"]
    if initialdir:
        args.append(f"--filename={initialdir.rstrip(os.sep) + os.sep}")
    chosen = _run_zenity(args)
    if chosen is not None:
        return chosen
    kwargs = {"parent": parent, "title": title}
    if initialdir:
        kwargs["initialdir"] = initialdir
    return filedialog.askdirectory(**kwargs) or ""


def ask_save_file(parent, title: str, defaultextension: str = "", filetypes=None, initialdir: str = "", initialfile: str = "") -> str:
    args = ["--file-selection", "--save", "--confirm-overwrite", f"--title={title}"]
    start = initialfile or ""
    if initialdir:
        start = os.path.join(initialdir, start) if start else initialdir.rstrip(os.sep) + os.sep
    if start:
        args.append(f"--filename={start}")
    args.extend(_zenity_filters(filetypes))
    chosen = _run_zenity(args)
    if chosen is not None:
        return chosen
    kwargs = {"parent": parent, "title": title}
    if defaultextension:
        kwargs["defaultextension"] = defaultextension
    if filetypes:
        kwargs["filetypes"] = filetypes
    if initialdir:
        kwargs["initialdir"] = initialdir
    if initialfile:
        kwargs["initialfile"] = initialfile
    return filedialog.asksaveasfilename(**kwargs) or ""


def with_dialog_parent(root, fn):
    parent = dialog_parent(root)
    try:
        parent.grab_release()
    except Exception:
        pass
    try:
        parent.lift()
        return fn(parent)
    finally:
        if parent.winfo_exists():
            try:
                parent.lift()
                parent.focus_force()
                if isinstance(parent, tk.Toplevel):
                    parent.grab_set()
            except Exception:
                pass

APP_TITLE = "文档搜索"
APP_VERSION = "0.4.15"
QUERY_MODE_TIP = (
    "多个词时：全部都有 (and) 表示每个词都要出现；任一即可 (or) 表示出现其中一个就算。\n"
    "只输入一个词时，选哪一项结果都一样。打开高级后，这里会禁用，关系改在高级条件里选。"
)
SHORTCUT_HINT = "回车搜索，Ctrl+F 定位关键字，Ctrl+O 选文件夹，Ctrl+E 打开所在文件夹，Ctrl+S 导出，Ctrl+L 清空，Esc 停止，Ctrl+加/减/0 缩放，F1 关于"
REPO_URL = "https://github.com/rmshadows/rm_scripts"
LICENSE_URL = "https://www.gnu.org/licenses/gpl-3.0.html"
LIVE_DELAY_MS = 300
ZOOM_MIN = 0.8
ZOOM_MAX = 2.0
ZOOM_STEP = 0.1

COLORS = {
    "bg": "#f5f6f8",
    "panel": "#ffffff",
    "line": "#e6e8ec",
    "text": "#1b1f24",
    "muted": "#6b7280",
    "accent": "#2563eb",
    "hit": "#fde68a",
    "hit2": "#bfdbfe",
    "hit3": "#bbf7d0",
    "hit4": "#fbcfe8",
    "hit5": "#ddd6fe",
    "hit6": "#fed7aa",
    "hit7": "#fecaca",
    "hit8": "#a5f3fc",
    "hit9": "#d9f99d",
    "hit10": "#f5d0fe",
    "hit11": "#e7e5e4",
    "hit12": "#c7d2fe",
    "side": "#f8fafc",
    "active": "#e8f0fe",
    "row": "#ffffff",
    "row_alt": "#e8eef5",
    "row_sel": "#dbeafe",
    "card": "#e8edf3",
}

FILE_TYPES = (
    (".txt", "txt"),
    (".md", "md"),
    (".csv", "csv"),
    (".docx", "docx"),
    (".doc", "doc"),
    (".wps", "wps"),
    (".xlsx", "xlsx"),
    (".xls", "xls"),
    (".et", "et"),
    (".pdf", "pdf"),
)
CATEGORIES = (
    ("all", "全部"),
    ("name", "文件名"),
    ("text", "文本"),
    ("word", "Word"),
    ("excel", "Excel"),
    ("pdf", "PDF"),
)
KIND_LABELS = {key: label for key, label in CATEGORIES if key != "all"}
SCOPES = (
    ("all", "全部"),
    ("name", "仅文件名"),
    ("content", "仅内容"),
)
DISPLAYS = (
    ("0", "一行"),
    ("1", "上下 1 行"),
    ("2", "上下 2 行"),
    ("3", "上下 3 行"),
    ("5", "上下 5 行"),
)
COND_OPS = (("must", "还要出现 (and)"), ("any", "出现任一 (or)"), ("must_not", "不要出现 (not)"))
COND_WHERES = (("name", "文件名"), ("content", "内容"), ("both", "文件名或内容"))
COND_JOINS = (("and", "和 (and)"), ("or", "或 (or)"))
QUERY_MODES = (("all", "全部都有 (and)"), ("any", "任一即可 (or)"))
LEVEL_TAGS = ("hit", "hit2", "hit3", "hit4", "hit5", "hit6", "hit7", "hit8", "hit9", "hit10", "hit11", "hit12")

try:
    from tkinterdnd2 import DND_FILES, TkinterDnD

    _TkBase = TkinterDnD.Tk
    _DND = True
except Exception:
    DND_FILES = None
    _TkBase = tk.Tk
    _DND = False


def enable_windows_dpi() -> None:
    if not sys.platform.startswith("win"):
        return
    try:
        from ctypes import windll

        windll.shcore.SetProcessDpiAwareness(2)
    except Exception:
        try:
            from ctypes import windll

            windll.user32.SetProcessDPIAware()
        except Exception:
            pass


def read_system_dpi(root) -> float:
    if sys.platform.startswith("win"):
        try:
            from ctypes import windll

            dpi = windll.user32.GetDpiForWindow(root.winfo_id())
            if dpi:
                return float(dpi)
        except Exception:
            pass
        try:
            return float(root.winfo_fpixels("1i"))
        except Exception:
            return 96.0
    if sys.platform == "darwin":
        try:
            return float(root.winfo_fpixels("1i"))
        except Exception:
            return 96.0
    try:
        out = subprocess.check_output(["xrdb", "-query"], text=True, stderr=subprocess.DEVNULL)
        for line in out.splitlines():
            if line.lower().startswith("xft.dpi:"):
                return float(line.split(":", 1)[1].strip())
    except Exception:
        pass
    try:
        factor = subprocess.check_output(
            ["gsettings", "get", "org.gnome.desktop.interface", "text-scaling-factor"],
            text=True,
            stderr=subprocess.DEVNULL,
        ).strip()
        return 96.0 * float(factor)
    except Exception:
        pass
    try:
        pixels = float(root.winfo_fpixels("1i"))
        if pixels >= 72:
            return pixels
    except Exception:
        pass
    return 96.0


def pick_font_family(root) -> str:
    available = set(tkfont.families())
    if sys.platform.startswith("win"):
        candidates = ["Microsoft YaHei UI", "Microsoft YaHei", "Segoe UI", "Noto Sans CJK SC"]
    elif sys.platform == "darwin":
        candidates = ["PingFang SC", "Hiragino Sans GB", "Noto Sans CJK SC", "Helvetica Neue"]
    else:
        candidates = [
            "Noto Sans CJK SC",
            "Noto Sans CJK TC",
            "Source Han Sans SC",
            "WenQuanYi Micro Hei",
            "Noto Sans",
            "DejaVu Sans",
            "Liberation Sans",
        ]
    for name in candidates:
        if name in available:
            return name
    return tkfont.nametofont("TkDefaultFont").actual().get("family", "TkDefaultFont")


def config_path() -> Path:
    return search_ops.data_dir() / "gui.json"


def load_gui_config() -> dict:
    try:
        data = json.loads(config_path().read_text(encoding="utf-8"))
        if isinstance(data, dict):
            return data
    except Exception:
        pass
    return {}


def save_gui_config(**updates) -> None:
    data = load_gui_config()
    data.update(updates)
    try:
        config_path().parent.mkdir(parents=True, exist_ok=True)
        config_path().write_text(json.dumps(data, ensure_ascii=False, indent=2), encoding="utf-8")
    except OSError:
        pass


def load_remember_search() -> bool:
    return bool(load_gui_config().get("remember_search", False))


def load_saved_types() -> list[str] | None:
    data = load_gui_config()
    if not data.get("types_saved"):
        return None
    types = data.get("types")
    if not isinstance(types, list):
        return None
    return [str(item) for item in types]


def load_user_zoom() -> float:
    try:
        zoom = float(load_gui_config().get("zoom", 1.0))
        return min(ZOOM_MAX, max(ZOOM_MIN, zoom))
    except Exception:
        return 1.0


def _paint(img: tk.PhotoImage, x: int, y: int, color: str) -> None:
    if 0 <= x < img.width() and 0 <= y < img.height():
        img.put(color, (x, y))


def _fill_rect(img: tk.PhotoImage, x0: int, y0: int, x1: int, y1: int, color: str) -> None:
    img.put(color, to=(x0, y0, x1, y1))


def _stroke_rect(img: tk.PhotoImage, x0: int, y0: int, x1: int, y1: int, color: str) -> None:
    for x in range(x0, x1):
        _paint(img, x, y0, color)
        _paint(img, x, y1 - 1, color)
    for y in range(y0, y1):
        _paint(img, x0, y, color)
        _paint(img, x1 - 1, y, color)


def make_check_image(size: int, checked: bool) -> tk.PhotoImage:
    img = tk.PhotoImage(width=size, height=size)
    _fill_rect(img, 0, 0, size, size, COLORS["bg"])
    pad = max(1, size // 8)
    if checked:
        _fill_rect(img, pad, pad, size - pad, size - pad, COLORS["accent"])
        # 白色勾，按尺寸放大，避免默认主题里那个叉。
        x1, y1 = int(size * 0.28), int(size * 0.52)
        x2, y2 = int(size * 0.44), int(size * 0.70)
        x3, y3 = int(size * 0.74), int(size * 0.32)
        thickness = max(1, size // 10)
        for t in range(thickness):
            for i in range(0, 12):
                _paint(img, x1 + (x2 - x1) * i // 11, y1 + (y2 - y1) * i // 11 + t, "#ffffff")
            for i in range(0, 16):
                _paint(img, x2 + (x3 - x2) * i // 15, y2 + (y3 - y2) * i // 15 + t, "#ffffff")
    else:
        _fill_rect(img, pad, pad, size - pad, size - pad, "#ffffff")
        _stroke_rect(img, pad, pad, size - pad, size - pad, "#c5cad3")
    return img


def make_radio_image(size: int, checked: bool) -> tk.PhotoImage:
    img = tk.PhotoImage(width=size, height=size)
    _fill_rect(img, 0, 0, size, size, COLORS["bg"])
    cx = cy = size // 2
    radius = max(3, size // 2 - 2)
    for y in range(size):
        for x in range(size):
            d2 = (x - cx) ** 2 + (y - cy) ** 2
            if d2 <= radius ** 2:
                _paint(img, x, y, "#ffffff")
            if (radius - 1) ** 2 <= d2 <= radius ** 2:
                _paint(img, x, y, "#c5cad3")
    if checked:
        inner = max(2, radius // 2)
        for y in range(size):
            for x in range(size):
                if (x - cx) ** 2 + (y - cy) ** 2 <= inner ** 2:
                    _paint(img, x, y, COLORS["accent"])
    return img


def app_resource(name: str) -> Path:
    if getattr(sys, "frozen", False):
        return Path(getattr(sys, "_MEIPASS", HERE)) / name
    return HERE / name


def _linux_client_id(root) -> int:
    try:
        frame = str(root.wm_frame())
        out = subprocess.check_output(["xprop", "-id", frame, "_MUTTER_FRAME_FOR"], text=True, stderr=subprocess.DEVNULL)
        if "window id #" in out:
            return int(out.split("#", 1)[1].strip(), 16)
        return int(frame, 16)
    except Exception:
        return int(root.winfo_id())


def _image_pixels(image) -> list[tuple[int, int, int, int]]:
    getter = getattr(image, "get_flattened_data", None)
    data = getter() if callable(getter) else image.getdata()
    if data and isinstance(data[0], (tuple, list)):
        return [tuple(item) for item in data]
    return [tuple(data[index : index + 4]) for index in range(0, len(data), 4)]


def _icon_pixels(png: Path) -> tuple[int, int, list[int]]:
    try:
        from PIL import Image

        image = Image.open(png).convert("RGBA")
        image.thumbnail((128, 128))
        width, height = image.size
        pixels = [width, height]
        for red, green, blue, alpha in _image_pixels(image):
            pixels.append((alpha << 24) | (red << 16) | (green << 8) | blue)
        return width, height, pixels
    except Exception:
        photo = tk.PhotoImage(file=str(png))
        width, height = photo.width(), photo.height()
        pixels = [width, height]
        for y in range(height):
            for x in range(width):
                red, green, blue = photo.get(x, y)
                pixels.append((255 << 24) | (red << 16) | (green << 8) | blue)
        return width, height, pixels


def _set_linux_icon(root, png: Path) -> None:
    if not sys.platform.startswith("linux") or not png.is_file():
        return
    try:
        import ctypes
        import ctypes.util

        _width, _height, pixels = _icon_pixels(png)
        lib_name = ctypes.util.find_library("X11")
        if not lib_name:
            return
        lib = ctypes.cdll.LoadLibrary(lib_name)
        lib.XOpenDisplay.restype = ctypes.c_void_p
        display = lib.XOpenDisplay(None)
        if not display:
            return
        window = _linux_client_id(root)
        atom = lib.XInternAtom(display, b"_NET_WM_ICON", False)
        cardinal = lib.XInternAtom(display, b"CARDINAL", False)
        data = (ctypes.c_ulong * len(pixels))(*pixels)
        lib.XChangeProperty(display, window, atom, cardinal, 32, 0, data, len(pixels))
        lib.XFlush(display)
        lib.XCloseDisplay(display)
    except Exception:
        pass


def apply_app_icon(root) -> None:
    png = app_resource("search_tools.png")
    ico = app_resource("search_tools.ico")
    try:
        image = tk.PhotoImage(file=str(png))
        root.iconphoto(True, image)
        root._app_icon = image
    except Exception:
        pass
    if sys.platform.startswith("win") and ico.is_file():
        try:
            root.iconbitmap(str(ico))
        except Exception:
            pass
    if sys.platform.startswith("linux"):
        root.after_idle(lambda: _set_linux_icon(root, png))


def load_header_icon(root, size: int):
    png = app_resource("search_tools.png")
    if not png.is_file():
        return None
    try:
        image = tk.PhotoImage(file=str(png))
    except Exception:
        return None
    factor = max(1, round(image.width() / max(size, 1)))
    if factor > 1:
        image = image.subsample(factor, factor)
    root._header_icon = image
    return image


class HoverTip:
    def __init__(self, widget, text: str, delay: int = 400) -> None:
        self.widget = widget
        self.text = text
        self.delay = delay
        self._job = None
        self._tip = None
        widget.bind("<Enter>", self._schedule, add="+")
        widget.bind("<Leave>", self._hide, add="+")
        widget.bind("<ButtonPress>", self._hide, add="+")

    def _schedule(self, _event=None) -> None:
        self._cancel()
        self._job = self.widget.after(self.delay, self._show)

    def _cancel(self) -> None:
        if self._job is not None:
            try:
                self.widget.after_cancel(self._job)
            except Exception:
                pass
            self._job = None

    def _show(self) -> None:
        self._job = None
        if self._tip is not None or not self.widget.winfo_ismapped():
            return
        tip = tk.Toplevel(self.widget)
        tip.wm_overrideredirect(True)
        tip.attributes("-topmost", True)
        x = self.widget.winfo_rootx()
        y = self.widget.winfo_rooty() + self.widget.winfo_height() + 4
        tip.geometry(f"+{x}+{y}")
        tk.Label(
            tip,
            text=self.text,
            justify=tk.LEFT,
            bg="#111827",
            fg="#ffffff",
            padx=8,
            pady=6,
            wraplength=320,
        ).pack()
        self._tip = tip

    def _hide(self, _event=None) -> None:
        self._cancel()
        if self._tip is not None:
            self._tip.destroy()
            self._tip = None


class FlowBar(ttk.Frame):
    """窗口变窄时，把这一行的控件折到下一行。"""

    def __init__(self, master, gap: int = 6, **kwargs):
        super().__init__(master, **kwargs)
        self._gap = gap
        self._items: list[tuple[tk.Widget, int]] = []
        self.bind("<Configure>", self._reflow)
        self.bind("<Map>", self._reflow)

    def add(self, widget: tk.Widget, gap: int | None = None) -> tk.Widget:
        self._items.append((widget, self._gap if gap is None else gap))
        widget.place(x=0, y=0)
        self.after_idle(self._reflow)
        return widget

    def _reflow(self, _event=None) -> None:
        width = self.winfo_width()
        if width <= 1:
            width = max(self.winfo_reqwidth(), self.master.winfo_width(), 1)
        x = 0
        y = 0
        row_h = 0
        for widget, gap in self._items:
            if not widget.winfo_exists():
                continue
            widget.update_idletasks()
            item_w = widget.winfo_reqwidth()
            item_h = widget.winfo_reqheight()
            if x > 0 and x + item_w > width:
                x = 0
                y += row_h + self._gap
                row_h = 0
            widget.place(x=x, y=y)
            x += item_w + gap
            row_h = max(row_h, item_h)
        need_h = max(y + row_h, 1)
        if abs(_tk_int(self.cget("height")) - need_h) > 1 or abs(self.winfo_reqheight() - need_h) > 1:
            self.configure(height=need_h)


def open_path(path: str) -> None:
    if sys.platform == "win32":
        os.startfile(path)  # type: ignore[attr-defined]
    elif sys.platform == "darwin":
        subprocess.Popen(["open", path])
    else:
        subprocess.Popen(["xdg-open", path], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def open_folder(path: str) -> None:
    target = Path(path)
    folder = target if target.is_dir() else target.parent
    if sys.platform == "win32":
        if target.is_file():
            subprocess.Popen(["explorer", "/select,", str(target)])
        else:
            os.startfile(str(folder))  # type: ignore[attr-defined]
    elif sys.platform == "darwin":
        subprocess.Popen(["open", str(folder)])
    else:
        subprocess.Popen(["xdg-open", str(folder)], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


class SearchGui(_TkBase):
    def __init__(self) -> None:
        super().__init__()
        self.title(APP_TITLE)
        apply_app_icon(self)
        self.user_zoom = load_user_zoom()
        self.system_dpi = read_system_dpi(self)
        self.font_family = pick_font_family(self)
        saved = load_gui_config()
        remember = load_remember_search()
        saved_proxy = str(saved.get("download_proxy") or "").strip()
        self.download_proxy = tk.StringVar(value=saved_proxy if search_ops.normalize_proxy(saved_proxy) else "")
        self._deps_busy = False
        self.remember_search = tk.BooleanVar(value=remember)
        self.query = tk.StringVar(value=str(saved.get("query") or "") if remember else "")
        query_mode = str(saved.get("query_mode") or "all") if remember else "all"
        self.query_mode = tk.StringVar(value=query_mode if query_mode in {"all", "any"} else "all")
        saved_folder = str(saved.get("folder") or "") if remember else ""
        self.folder = tk.StringVar(value=saved_folder if saved_folder and os.path.isdir(saved_folder) else os.getcwd())
        scope = str(saved.get("scope") or "all") if remember else "all"
        self.scope = tk.StringVar(value=scope if scope in {"all", "name", "content"} else "all")
        saved_conditions = saved.get("conditions") if remember else None
        self._condition_data = saved_conditions if isinstance(saved_conditions, list) and saved_conditions else [
            {"op": "must", "text": "", "where": "content", "open": False, "close": False, "join": "and"},
            {"op": "must_not", "text": "", "where": "name", "open": False, "close": False, "join": "and"},
        ]
        self._condition_vars: list[dict] = []
        display = str(saved.get("display") or "0") if remember else "0"
        self.display = tk.StringVar(value=display)
        saved_types = load_saved_types()
        self.type_vars = {
            ext: tk.BooleanVar(value=(ext in saved_types) if saved_types is not None else True)
            for ext, _label in FILE_TYPES
        }
        self.all_types = tk.BooleanVar(value=all(var.get() for var in self.type_vars.values()))
        self.recursive = tk.BooleanVar(value=bool(saved.get("recursive", True)) if remember else True)
        self.case_sensitive = tk.BooleanVar(value=bool(saved.get("case_sensitive", False)) if remember else False)
        self.regex = tk.BooleanVar(value=bool(saved.get("regex", False)) if remember else False)
        self.whole_word = tk.BooleanVar(value=bool(saved.get("whole_word", False)) if remember else False)
        self.live = tk.BooleanVar(value=bool(saved.get("live", True)) if remember else True)
        self.status = tk.StringVar(value="默认搜当前目录。输入关键字后会自动搜，回车立即搜。")
        self.category = "all"
        self._job = None
        self._live_job = None
        self._stop = threading.Event()
        self._hits: list[search_ops.Hit] = []
        self._visible: list[search_ops.Hit] = []
        self._advanced_open = False
        self._selected_index = -1
        self._busy = False
        self._apply_metrics()
        self._place_window()
        self._build()
        self._fit_window()
        self._enable_drop()
        self.query.trace_add("write", self._on_query_changed)
        self.bind("<Configure>", self._on_window_configure, add="+")
        self.bind("<Return>", lambda _event: self.start_search())
        self.bind("<Escape>", lambda _event: self.stop_search())
        self.bind_all("<Control-Return>", lambda _event: self.start_search())
        self.bind_all("<Control-f>", lambda _event: self._focus_query())
        self.bind_all("<Control-F>", lambda _event: self._focus_query())
        self.bind_all("<Control-o>", lambda _event: self.choose_folder())
        self.bind_all("<Control-O>", lambda _event: self.choose_folder())
        self.bind_all("<Control-e>", lambda _event: self.open_selected_folder())
        self.bind_all("<Control-E>", lambda _event: self.open_selected_folder())
        self.bind_all("<Control-s>", lambda _event: self.export_results())
        self.bind_all("<Control-S>", lambda _event: self.export_results())
        self.bind_all("<Control-l>", lambda _event: self.clear_search())
        self.bind_all("<Control-L>", lambda _event: self.clear_search())
        self.bind_all("<F1>", lambda _event: self.show_about())
        self.bind_all("<Control-plus>", lambda _event: self._change_zoom(ZOOM_STEP))
        self.bind_all("<Control-equal>", lambda _event: self._change_zoom(ZOOM_STEP))
        self.bind_all("<Control-minus>", lambda _event: self._change_zoom(-ZOOM_STEP))
        self.bind_all("<Control-0>", lambda _event: self._set_zoom(1.0))
        self.bind_all("<Control-MouseWheel>", self._on_ctrl_wheel)
        self.bind_all("<Control-Button-4>", lambda _event: self._change_zoom(ZOOM_STEP))
        self.bind_all("<Control-Button-5>", lambda _event: self._change_zoom(-ZOOM_STEP))
        self.protocol("WM_DELETE_WINDOW", self._on_close)

    @property
    def ui_scale(self) -> float:
        return max(0.85, (self.system_dpi / 96.0) * self.user_zoom)

    def _px(self, value: float) -> int:
        return max(1, int(round(value * self.ui_scale)))

    def _pt(self, value: float) -> int:
        return max(10, int(round(value * self.user_zoom)))

    def _apply_metrics(self) -> None:
        self.tk.call("tk", "scaling", self.system_dpi / 72.0)
        self.ui_font = tkfont.Font(family=self.font_family, size=self._pt(12))
        self.small_font = tkfont.Font(family=self.font_family, size=self._pt(11))
        self.name_font = tkfont.Font(family=self.font_family, size=self._pt(15), weight="bold")
        self.option_add("*Font", self.ui_font)
        self.configure(bg=COLORS["bg"])
        style = ttk.Style(self)
        try:
            style.theme_use("clam")
        except tk.TclError:
            pass
        style.configure(".", font=self.ui_font, background=COLORS["bg"], foreground=COLORS["text"])
        style.configure("TFrame", background=COLORS["bg"])
        style.configure("TLabel", background=COLORS["bg"], foreground=COLORS["text"], font=self.ui_font)
        style.configure("Muted.TLabel", background=COLORS["bg"], foreground=COLORS["muted"], font=self.small_font)
        style.configure("TCheckbutton", background=COLORS["bg"], foreground=COLORS["text"], font=self.ui_font)
        style.configure("TRadiobutton", background=COLORS["bg"], foreground=COLORS["text"], font=self.ui_font)
        style.configure(
            "TButton",
            padding=(self._px(10), self._px(4)),
            font=self.ui_font,
            background=COLORS["panel"],
            foreground=COLORS["text"],
            bordercolor=COLORS["line"],
            lightcolor=COLORS["panel"],
            darkcolor=COLORS["line"],
            focusthickness=0,
            focuscolor=COLORS["panel"],
        )
        style.map("TButton", background=[("active", COLORS["active"]), ("disabled", COLORS["line"])])
        style.configure("TCombobox", font=self.ui_font, padding=(self._px(6), self._px(3)))
        self._apply_indicators(style)

    def _apply_indicators(self, style: ttk.Style) -> None:
        size = self._px(16)
        self._check_off = make_check_image(size, False)
        self._check_on = make_check_image(size, True)
        self._radio_off = make_radio_image(size, False)
        self._radio_on = make_radio_image(size, True)
        self._indicator_serial = getattr(self, "_indicator_serial", 0) + 1
        check_name = f"Search.Checkbutton.indicator.{self._indicator_serial}"
        radio_name = f"Search.Radiobutton.indicator.{self._indicator_serial}"
        style.element_create(
            check_name,
            "image",
            self._check_off,
            ("selected", self._check_on),
            ("active", "selected", self._check_on),
            width=size,
            sticky="",
        )
        style.element_create(
            radio_name,
            "image",
            self._radio_off,
            ("selected", self._radio_on),
            ("active", "selected", self._radio_on),
            width=size,
            sticky="",
        )
        style.layout(
            "TCheckbutton",
            [
                (
                    "Checkbutton.padding",
                    {
                        "sticky": "nswe",
                        "children": [
                            (check_name, {"side": "left", "sticky": ""}),
                            (
                                "Checkbutton.focus",
                                {
                                    "side": "left",
                                    "sticky": "",
                                    "children": [("Checkbutton.label", {"sticky": "nswe"})],
                                },
                            ),
                        ],
                    },
                )
            ],
        )
        style.layout(
            "TRadiobutton",
            [
                (
                    "Radiobutton.padding",
                    {
                        "sticky": "nswe",
                        "children": [
                            (radio_name, {"side": "left", "sticky": ""}),
                            (
                                "Radiobutton.focus",
                                {
                                    "side": "left",
                                    "sticky": "",
                                    "children": [("Radiobutton.label", {"sticky": "nswe"})],
                                },
                            ),
                        ],
                    },
                )
            ],
        )

    def _place_window(self) -> None:
        sw = self.winfo_screenwidth()
        sh = self.winfo_screenheight()
        width = min(max(self._px(1080), int(sw * 0.62)), sw - self._px(48))
        height = min(max(self._px(740), int(sh * 0.74)), sh - self._px(72))
        self.minsize(self._px(640), self._px(640))
        x = max(0, (sw - width) // 2)
        y = max(0, (sh - height) // 3)
        self.geometry(f"{width}x{height}+{x}+{y}")

    def _zoom_text(self) -> str:
        return f"{int(round(self.user_zoom * 100))}%"

    def _change_zoom(self, delta: float) -> None:
        self._set_zoom(round(self.user_zoom + delta, 2))

    def _set_zoom(self, zoom: float) -> None:
        zoom = min(ZOOM_MAX, max(ZOOM_MIN, zoom))
        if abs(zoom - self.user_zoom) < 0.001:
            return
        geometry = self.geometry()
        self.user_zoom = zoom
        save_gui_config(zoom=zoom)
        self._apply_metrics()
        self.minsize(self._px(640), self._px(640))
        self._build()
        self.geometry(geometry)
        self._fit_window()
        self._enable_drop()
        self._paint_categories()
        self._render_hits()
        self._sync_scope_widgets()

    def _fit_window(self) -> None:
        self.update_idletasks()
        self._wrap_hints()
        sw = self.winfo_screenwidth()
        sh = self.winfo_screenheight()
        self.minsize(min(self._px(640), sw - self._px(24)), min(self._px(640), sh - self._px(48)))
        width = self.winfo_width()
        height = self.winfo_height()
        if width < self._px(640):
            width = self._px(640)
        if height < self._px(640):
            height = self._px(640)
        body = getattr(self, "body", None)
        if body is not None and body.winfo_ismapped():
            min_body = self._px(160)
            if body.winfo_height() < min_body:
                height = min(height + (min_body - body.winfo_height()) + self._px(8), sh - self._px(40))
        if self._advanced_open and hasattr(self, "advanced") and self.advanced.winfo_ismapped():
            missing = self.advanced.winfo_reqheight() - self.advanced.winfo_height()
            if missing > 4:
                height = min(height + missing + self._px(8), sh - self._px(40))
        width = min(width, sw - self._px(16))
        height = min(height, sh - self._px(40))
        x = max(0, self.winfo_x())
        y = max(0, self.winfo_y())
        if x + width > sw:
            x = max(0, sw - width)
        if y + height > sh:
            y = max(0, sh - height)
        self.geometry(f"{width}x{height}+{x}+{y}")

    def _on_window_configure(self, event) -> None:
        if event.widget is self:
            self._wrap_hints()

    def _wrap_hints(self) -> None:
        width = max(self.winfo_width() - self._px(40), self._px(200))
        if hasattr(self, "shortcut_label"):
            self.shortcut_label.configure(wraplength=width)
        if hasattr(self, "adv_hint"):
            self.adv_hint.configure(wraplength=width)

    def _on_ctrl_wheel(self, event) -> None:
        if event.delta > 0:
            self._change_zoom(ZOOM_STEP)
        elif event.delta < 0:
            self._change_zoom(-ZOOM_STEP)

    def _pair_key(self, value: str, pairs: tuple) -> str:
        for key, label in pairs:
            if value in {key, label}:
                return key
        return pairs[0][0]

    def _save_conditions(self) -> None:
        if not self._condition_vars:
            return
        self._condition_data = [
            {
                "op": self._pair_key(item["op"].get(), COND_OPS),
                "text": item["text"].get(),
                "where": self._pair_key(item["where"].get(), COND_WHERES),
                "open": bool(item["open"].get()),
                "close": bool(item["close"].get()),
                "join": self._pair_key(item["join"].get(), COND_JOINS) if item.get("join") is not None else "and",
            }
            for item in self._condition_vars
        ]

    def _rebuild_condition_rows(self) -> None:
        for child in self.cond_box.winfo_children():
            child.destroy()
        self._condition_vars = []
        for data in self._condition_data:
            self._append_condition_widgets(data)
        self._refresh_legend()

    def _append_condition_widgets(self, data: dict) -> None:
        row = FlowBar(self.cond_box, gap=self._px(6))
        row.pack(fill=tk.X, pady=self._px(2))
        op = tk.StringVar(value=data.get("op") or "must")
        text = tk.StringVar(value=data.get("text") or "")
        where = tk.StringVar(value=data.get("where") or "content")
        opened = tk.BooleanVar(value=bool(data.get("open")))
        closed = tk.BooleanVar(value=bool(data.get("close")))
        join = tk.StringVar(value=data.get("join") or "and")
        op_box = ttk.Combobox(row, textvariable=op, values=[label for _key, label in COND_OPS], state="readonly", width=16)
        where_box = ttk.Combobox(row, textvariable=where, values=[label for _key, label in COND_WHERES], state="readonly", width=12)
        join_box = None
        self._sync_combo(op_box, op, COND_OPS)
        self._sync_combo(where_box, where, COND_WHERES)
        index = len(self._condition_vars)
        if index:
            join_box = ttk.Combobox(row, textvariable=join, values=[label for _key, label in COND_JOINS], state="readonly", width=10)
            self._sync_combo(join_box, join, COND_JOINS)
            row.add(join_box)
        row.add(ttk.Checkbutton(row, text="(", variable=opened), gap=self._px(4))
        swatch = tk.Frame(row, width=self._px(14), height=self._px(14), bg=COLORS["line"], highlightthickness=0)
        swatch.pack_propagate(False)
        row.add(swatch)
        row.add(op_box)
        entry = ttk.Entry(row, textvariable=text, width=24)
        row.add(entry)
        row.add(where_box)
        row.add(ttk.Checkbutton(row, text=")", variable=closed))
        row.add(ttk.Button(row, text="删除", command=lambda i=index: self._remove_condition_row(i)))
        text.trace_add("write", lambda *_args: self._on_condition_changed())
        op.trace_add("write", lambda *_args: self._refresh_legend())
        self._condition_vars.append(
            {
                "op": op,
                "text": text,
                "where": where,
                "open": opened,
                "close": closed,
                "join": join,
                "op_box": op_box,
                "where_box": where_box,
                "join_box": join_box,
                "swatch": swatch,
                "entry": entry,
            }
        )

    def _sync_combo(self, box: ttk.Combobox, var: tk.StringVar, pairs: tuple) -> None:
        labels = {key: label for key, label in pairs}
        current = var.get()
        if current in labels:
            var.set(labels[current])
        box.bind("<<ComboboxSelected>>", lambda _event, b=box, v=var, p=pairs: self._combo_to_key(b, v, p))

    def _combo_to_key(self, box: ttk.Combobox, var: tk.StringVar, pairs: tuple) -> None:
        current = box.get()
        for key, label in pairs:
            if current in {key, label}:
                var.set(label)
                box.set(label)
                return

    def _add_condition_row(self) -> None:
        self._save_conditions()
        self._condition_data.append({"op": "must", "text": "", "where": "content", "open": False, "close": False, "join": "and"})
        self._rebuild_condition_rows()

    def _remove_condition_row(self, index: int) -> None:
        self._save_conditions()
        if 0 <= index < len(self._condition_data):
            del self._condition_data[index]
        if not self._condition_data:
            self._condition_data = [{"op": "must", "text": "", "where": "content", "open": False, "close": False, "join": "and"}]
        self._rebuild_condition_rows()

    def _conditions_payload(self) -> list[dict]:
        self._save_conditions()
        payload = []
        for item in self._condition_data:
            text = (item.get("text") or "").strip()
            if not text:
                continue
            payload.append(
                {
                    "op": item.get("op") if item.get("op") in {"must", "any", "must_not"} else "must",
                    "text": text,
                    "where": item.get("where") if item.get("where") in {"name", "content", "both"} else "both",
                    "open": bool(item.get("open")),
                    "close": bool(item.get("close")),
                    "join": item.get("join") if item.get("join") in {"and", "or"} else "and",
                }
            )
        return payload

    def _build(self) -> None:
        self._save_conditions()
        for child in self.winfo_children():
            child.destroy()

        header = ttk.Frame(self)
        header.pack(fill=tk.X, padx=self._px(16), pady=(self._px(12), self._px(4)))
        icon = load_header_icon(self, self._px(22))
        if icon is not None:
            tk.Label(header, image=icon, bg=COLORS["bg"]).pack(side=tk.LEFT, padx=(0, self._px(8)))
        ttk.Label(header, text=APP_TITLE).pack(side=tk.LEFT)
        ttk.Label(header, text=APP_VERSION, style="Muted.TLabel").pack(side=tk.LEFT, padx=(self._px(8), 0))
        zoom_bar = ttk.Frame(header)
        zoom_bar.pack(side=tk.RIGHT)
        ttk.Button(zoom_bar, text="关于", command=self.show_about).pack(side=tk.RIGHT)
        ttk.Button(zoom_bar, text="重置", command=lambda: self._set_zoom(1.0)).pack(side=tk.RIGHT, padx=(0, self._px(8)))
        ttk.Button(zoom_bar, text="+", width=2, command=lambda: self._change_zoom(ZOOM_STEP)).pack(side=tk.RIGHT, padx=(self._px(4), self._px(8)))
        self.zoom_label = ttk.Label(zoom_bar, text=self._zoom_text(), style="Muted.TLabel")
        self.zoom_label.pack(side=tk.RIGHT)
        ttk.Button(zoom_bar, text="−", width=2, command=lambda: self._change_zoom(-ZOOM_STEP)).pack(side=tk.RIGHT, padx=(0, self._px(4)))

        top = ttk.Frame(self)
        top.pack(fill=tk.X, padx=self._px(16), pady=(self._px(6), self._px(4)))
        self.query_entry = ttk.Entry(top, textvariable=self.query, font=self.ui_font)
        self.query_entry.pack(fill=tk.X, ipady=self._px(4))
        actions_top = FlowBar(top, gap=self._px(6))
        actions_top.pack(fill=tk.X, pady=(self._px(6), 0))
        self.query_mode_box = ttk.Combobox(actions_top, textvariable=self.query_mode, values=[label for _key, label in QUERY_MODES], state="readonly", width=16)
        self._sync_combo(self.query_mode_box, self.query_mode, QUERY_MODES)
        actions_top.add(self.query_mode_box)
        self.query_mode_box.bind("<<ComboboxSelected>>", self._on_query_mode_changed, add="+")
        self._query_mode_tip = HoverTip(self.query_mode_box, QUERY_MODE_TIP)
        actions_top.add(ttk.Button(actions_top, text="搜索", command=self.start_search))
        actions_top.add(ttk.Button(actions_top, text="停止", command=self.stop_search))
        actions_top.add(ttk.Button(actions_top, text="清空", command=self.clear_search))
        self.advanced_btn = ttk.Button(actions_top, text="收起" if self._advanced_open else "高级", command=self.toggle_advanced)
        actions_top.add(self.advanced_btn)
        actions_top.add(ttk.Button(actions_top, text="转成 txt", command=self.start_convert))

        self.legend = FlowBar(self, gap=self._px(6))
        self.legend.pack(fill=tk.X, padx=self._px(16), pady=(0, self._px(2)))

        row = ttk.Frame(self)
        row.pack(fill=tk.X, padx=self._px(16), pady=self._px(4))
        ttk.Label(row, text="目录", style="Muted.TLabel").pack(side=tk.LEFT)
        ttk.Entry(row, textvariable=self.folder).pack(side=tk.LEFT, fill=tk.X, expand=True, padx=self._px(8))
        ttk.Button(row, text="选文件夹", command=self.choose_folder).pack(side=tk.LEFT)

        scope_row = FlowBar(self, gap=self._px(8))
        scope_row.pack(fill=tk.X, padx=self._px(16), pady=(self._px(2), self._px(2)))
        scope_row.add(ttk.Label(scope_row, text="范围", style="Muted.TLabel"))
        for key, label in SCOPES:
            scope_row.add(ttk.Radiobutton(scope_row, text=label, value=key, variable=self.scope, command=self._sync_scope_widgets))
        scope_row.add(ttk.Label(scope_row, text="显示", style="Muted.TLabel"))
        self.display_box = ttk.Combobox(scope_row, textvariable=self.display, values=[label for _key, label in DISPLAYS], state="readonly", width=10)
        scope_row.add(self.display_box)
        self.display_box.bind("<<ComboboxSelected>>", self._on_display_changed)
        self._sync_display_label()
        scope_row.add(ttk.Checkbutton(scope_row, text="输入时搜索", variable=self.live))
        scope_row.add(ttk.Checkbutton(scope_row, text="记住上次搜索", variable=self.remember_search, command=self._save_remember_pref))

        types = FlowBar(self, gap=self._px(6))
        types.pack(fill=tk.X, padx=self._px(16), pady=(self._px(2), self._px(2)))
        self._type_boxes: dict[tk.Widget, str] = {}
        self._type_drag = False
        self._type_drag_start_key = ""
        self._type_drag_orig: dict[str, bool] = {}
        all_box = ttk.Checkbutton(types, text="全部", variable=self.all_types, command=self._toggle_all_types)
        types.add(all_box)
        self._bind_type_drag(all_box, "all")
        for ext, label in FILE_TYPES:
            box = ttk.Checkbutton(types, text=label, variable=self.type_vars[ext], command=self._sync_all_types)
            types.add(box)
            self._bind_type_drag(box, ext)
        types.bind("<B1-Motion>", self._type_drag_move)
        types.bind("<ButtonRelease-1>", self._type_drag_end)

        self.advanced = ttk.Frame(self)
        fold = ttk.Frame(self.advanced)
        fold.pack(fill=tk.X)
        ttk.Label(fold, text="高级搜索").pack(side=tk.LEFT)
        ttk.Button(fold, text="折叠", command=self.toggle_advanced).pack(side=tk.RIGHT)
        opt = FlowBar(self.advanced, gap=self._px(8))
        opt.pack(fill=tk.X, pady=(self._px(4), 0))
        opt.add(ttk.Checkbutton(opt, text="包含子目录", variable=self.recursive))
        opt.add(ttk.Checkbutton(opt, text="区分大小写", variable=self.case_sensitive))
        opt.add(ttk.Checkbutton(opt, text="正则", variable=self.regex))
        opt.add(ttk.Checkbutton(opt, text="全字匹配", variable=self.whole_word))
        self.adv_hint = ttk.Label(
            self.advanced,
            text="条件框里可写 (A or B) and C。多条条件可勾左右括号分组，中间选和 (and) 或或 (or)。没写括号时，条件之间是 and。",
            style="Muted.TLabel",
        )
        self.adv_hint.pack(anchor="w", fill=tk.X, pady=(self._px(4), 0))
        self.cond_box = ttk.Frame(self.advanced)
        self.cond_box.pack(fill=tk.X, pady=(self._px(4), 0))
        self._rebuild_condition_rows()
        ttk.Button(self.advanced, text="加一条条件", command=self._add_condition_row).pack(anchor="w", pady=(self._px(4), 0))
        if self._advanced_open:
            self.advanced.pack(fill=tk.X, padx=self._px(16), pady=(0, self._px(4)))

        self.shortcut_label = ttk.Label(self, text=SHORTCUT_HINT, style="Muted.TLabel")
        self.shortcut_label.pack(side=tk.BOTTOM, fill=tk.X, padx=self._px(16), pady=(0, self._px(8)))
        self._wrap_hints()
        self.status_label = ttk.Label(self, textvariable=self.status, style="Muted.TLabel")
        self.status_label.pack(side=tk.BOTTOM, fill=tk.X, padx=self._px(16), pady=(0, self._px(4)))
        prog = ttk.Frame(self)
        prog.pack(side=tk.BOTTOM, fill=tk.X, padx=self._px(16), pady=(0, self._px(4)))
        ttk.Label(prog, text="进度", style="Muted.TLabel").pack(side=tk.LEFT)
        self.progress = ttk.Progressbar(prog, mode="determinate", maximum=100)
        self.progress.pack(side=tk.LEFT, fill=tk.X, expand=True, padx=self._px(8))
        self.progress_label = ttk.Label(prog, text="", style="Muted.TLabel")
        self.progress_label.pack(side=tk.LEFT)
        actions = ttk.Frame(self)
        actions.pack(side=tk.BOTTOM, fill=tk.X, padx=self._px(16), pady=(0, self._px(4)))
        ttk.Button(actions, text="打开文件", command=self.open_selected).pack(side=tk.LEFT)
        ttk.Button(actions, text="打开所在文件夹", command=self.open_selected_folder).pack(side=tk.LEFT, padx=self._px(6))
        ttk.Button(actions, text="导出", command=self.export_results).pack(side=tk.LEFT, padx=self._px(6))

        self.body = ttk.Frame(self)
        self.body.pack(fill=tk.BOTH, expand=True, padx=self._px(16), pady=self._px(8))
        body = self.body
        side = tk.Frame(body, bg=COLORS["side"], highlightbackground=COLORS["line"], highlightthickness=1)
        side.pack(side=tk.LEFT, fill=tk.Y, padx=(0, self._px(10)))
        self.cat_buttons: dict[str, tk.Label] = {}
        for key, label in CATEGORIES:
            item = tk.Label(
                side,
                text=label,
                anchor="w",
                bg=COLORS["side"],
                fg=COLORS["text"],
                padx=self._px(12),
                pady=self._px(7),
                cursor="hand2",
                font=self.ui_font,
            )
            item.pack(fill=tk.X)
            item.bind("<Button-1>", lambda _event, name=key: self._pick_category(name))
            self._bind_category_wheel(item)
            self.cat_buttons[key] = item
        self._bind_category_wheel(side)
        self._paint_categories()

        right = tk.Frame(body, bg=COLORS["panel"], highlightbackground=COLORS["line"], highlightthickness=1)
        right.pack(side=tk.LEFT, fill=tk.BOTH, expand=True)
        self.results = tk.Text(
            right,
            wrap=tk.WORD,
            relief=tk.FLAT,
            bg=COLORS["panel"],
            fg=COLORS["text"],
            padx=self._px(10),
            pady=self._px(8),
            cursor="arrow",
            font=self.ui_font,
            height=8,
        )
        scroll = ttk.Scrollbar(right, orient=tk.VERTICAL, command=self.results.yview)
        self.results.configure(yscrollcommand=scroll.set, state=tk.DISABLED)
        self.results.pack(side=tk.LEFT, fill=tk.BOTH, expand=True)
        scroll.pack(side=tk.RIGHT, fill=tk.Y)
        self.results.tag_configure("path", foreground=COLORS["accent"], underline=True, font=self.small_font)
        self.results.tag_configure("name", font=self.name_font, foreground=COLORS["text"])
        self.results.tag_configure("kind", foreground=COLORS["muted"], font=self.small_font)
        self.results.tag_configure("folder", foreground=COLORS["accent"], font=self.small_font, underline=True)
        self.results.tag_configure("row", background=COLORS["row"], spacing1=self._px(10), spacing3=self._px(10), lmargin1=self._px(10), lmargin2=self._px(10), rmargin=self._px(10))
        self.results.tag_configure("row_alt", background=COLORS["row_alt"], spacing1=self._px(10), spacing3=self._px(10), lmargin1=self._px(10), lmargin2=self._px(10), rmargin=self._px(10))
        self.results.tag_configure("row_sel", background=COLORS["row_sel"])
        self.results.tag_configure("gap", background=COLORS["card"], spacing1=0, spacing3=0, font=self.small_font)
        for tag in LEVEL_TAGS:
            self.results.tag_configure(tag, background=COLORS[tag])
        self.results.tag_configure("muted", foreground=COLORS["muted"])
        self.results.tag_bind("path", "<Enter>", lambda _event: self.results.configure(cursor="hand2"))
        self.results.tag_bind("path", "<Leave>", lambda _event: self.results.configure(cursor="arrow"))
        self.results.bind("<Button-1>", self._click_result)
        self.results.bind("<Double-Button-1>", self._open_clicked)
        self._sync_query_enabled()
        self._focus_query()
        self._sync_scope_widgets()
        self._refresh_legend()

    def _sync_query_enabled(self) -> None:
        if hasattr(self, "query_entry"):
            self.query_entry.configure(state="disabled" if self._advanced_open else "normal")
        if hasattr(self, "query_mode_box"):
            self.query_mode_box.configure(state="disabled" if self._advanced_open else "readonly")

    def _blank_condition(self, text: str = "", op: str = "must") -> dict:
        return {"op": op, "text": text, "where": "content", "open": False, "close": False, "join": "and"}

    def _move_query_to_advanced(self) -> None:
        query = self.query.get().strip()
        self._save_conditions()
        if query:
            op = "any" if self._query_any() else "must"
            if self._condition_data and not (self._condition_data[0].get("text") or "").strip():
                self._condition_data[0]["text"] = query
                self._condition_data[0]["op"] = op
            else:
                self._condition_data.insert(0, self._blank_condition(query, op))
            if hasattr(self, "cond_box"):
                self._rebuild_condition_rows()
            self._clearing = True
            self.query.set("")
            self._clearing = False

    def _move_advanced_to_query(self) -> None:
        self._save_conditions()
        first_text = ""
        first_op = "must"
        if self._condition_data:
            first_text = (self._condition_data[0].get("text") or "").strip()
            first_op = self._condition_data[0].get("op") or "must"
            if first_text:
                self._condition_data[0]["text"] = ""
                if hasattr(self, "cond_box"):
                    self._rebuild_condition_rows()
        if first_text:
            self.query.set(first_text)
            mode = "任一即可 (or)" if first_op == "any" else "全部都有 (and)"
            self.query_mode.set(mode)
            if hasattr(self, "query_mode_box"):
                self.query_mode_box.set(mode)

    def toggle_advanced(self) -> None:
        if self._advanced_open:
            self._move_advanced_to_query()
            self._advanced_open = False
            self.advanced.pack_forget()
        else:
            self._advanced_open = True
            self.advanced.pack(fill=tk.X, padx=self._px(16), pady=(0, self._px(4)), before=self.body)
            self._move_query_to_advanced()
        if hasattr(self, "advanced_btn"):
            self.advanced_btn.configure(text="收起" if self._advanced_open else "高级")
        self._sync_query_enabled()
        self._focus_query()
        self._wrap_hints()
        self.update_idletasks()
        self._fit_window()
        if self.live.get() and self._search_ready():
            self.start_search()

    def _sync_display_label(self) -> None:
        current = self.display.get()
        labels = {key: label for key, label in DISPLAYS}
        if current in labels:
            self.display.set(labels[current])
        elif current not in labels.values():
            self.display.set("一行")

    def _context_value(self) -> int:
        current = self.display.get()
        for key, label in DISPLAYS:
            if current in {key, label}:
                return int(key)
        return 0

    def _on_display_changed(self, _event=None) -> None:
        if self._hits:
            self.start_search()

    def _sync_scope_widgets(self) -> None:
        name_only = self.scope.get() == "name"
        if hasattr(self, "display_box"):
            self.display_box.configure(state="disabled" if name_only else "readonly")

    def _toggle_all_types(self) -> None:
        value = self.all_types.get()
        for var in self.type_vars.values():
            var.set(value)
        self._save_types()

    def _sync_all_types(self) -> None:
        self.all_types.set(all(var.get() for var in self.type_vars.values()))
        self._save_types()

    def _bind_type_drag(self, widget, key: str) -> None:
        self._type_boxes[widget] = key
        widget.bind("<ButtonPress-1>", lambda event, name=key: self._type_drag_start(name))
        widget.bind("<B1-Motion>", self._type_drag_move)
        widget.bind("<ButtonRelease-1>", self._type_drag_end)

    def _type_key_at(self, x_root: int, y_root: int) -> str | None:
        for widget, key in self._type_boxes.items():
            if not widget.winfo_ismapped():
                continue
            left = widget.winfo_rootx()
            top = widget.winfo_rooty()
            if left <= x_root < left + widget.winfo_width() and top <= y_root < top + widget.winfo_height():
                return key
        return None

    def _type_order(self) -> list[str]:
        return [ext for ext, _label in FILE_TYPES]

    def _apply_type_range(self, current_key: str) -> None:
        order = self._type_order()
        if self._type_drag_start_key not in order or current_key not in order:
            return
        start = order.index(self._type_drag_start_key)
        end = order.index(current_key)
        lo, hi = min(start, end), max(start, end)
        for index, ext in enumerate(order):
            original = self._type_drag_orig.get(ext, self.type_vars[ext].get())
            self.type_vars[ext].set((not original) if lo <= index <= hi else original)
        self.all_types.set(all(var.get() for var in self.type_vars.values()))

    def _type_drag_start(self, key: str):
        if key == "all":
            self._type_drag = False
            self.all_types.set(not self.all_types.get())
            self._toggle_all_types()
            return "break"
        self._type_drag = True
        self._type_drag_start_key = key
        self._type_drag_orig = {ext: var.get() for ext, var in self.type_vars.items()}
        self._apply_type_range(key)
        return "break"

    def _type_drag_move(self, event):
        if not self._type_drag:
            return
        key = self._type_key_at(event.x_root, event.y_root)
        if key is not None and key != "all":
            self._apply_type_range(key)
        return "break"

    def _type_drag_end(self, _event=None):
        if self._type_drag:
            self._type_drag = False
            self._type_drag_start_key = ""
            self._type_drag_orig = {}
            self._save_types()
        return "break"

    def _bind_category_wheel(self, widget) -> None:
        widget.bind("<MouseWheel>", self._on_category_wheel)
        widget.bind("<Button-4>", self._on_category_wheel)
        widget.bind("<Button-5>", self._on_category_wheel)

    def _on_category_wheel(self, event):
        keys = [key for key, _label in CATEGORIES]
        try:
            index = keys.index(self.category)
        except ValueError:
            index = 0
        if getattr(event, "num", None) == 4 or getattr(event, "delta", 0) > 0:
            index = max(0, index - 1)
        elif getattr(event, "num", None) == 5 or getattr(event, "delta", 0) < 0:
            index = min(len(keys) - 1, index + 1)
        else:
            return "break"
        if keys[index] != self.category:
            self._pick_category(keys[index])
        return "break"

    def _save_types(self) -> None:
        save_gui_config(
            types_saved=True,
            types=[ext for ext, var in self.type_vars.items() if var.get()],
        )

    def _focus_query(self) -> None:
        if self._advanced_open and self._condition_vars:
            entry = self._condition_vars[0].get("entry")
            if entry is not None:
                entry.focus_set()
                entry.selection_range(0, tk.END)
                return
        if hasattr(self, "query_entry") and not self._advanced_open:
            self.query_entry.focus_set()
            self.query_entry.selection_range(0, tk.END)

    def _search_ready(self) -> bool:
        if self._advanced_open:
            return any((item.get("text") or "").strip() and item.get("op") != "must_not" for item in self._current_conditions())
        return bool(self.query.get().strip())

    def _export_query(self) -> str:
        if self._advanced_open:
            words = []
            for item in self._current_conditions():
                text = (item.get("text") or "").strip()
                if text:
                    words.append(text)
            return " ".join(words)
        return self.query.get().strip()

    def _selected_exts(self) -> set[str]:
        chosen = {ext for ext, var in self.type_vars.items() if var.get()}
        if ".md" in chosen:
            chosen.add(".markdown")
        return chosen

    def _kinds(self) -> set[str]:
        kinds = set()
        for ext in self._selected_exts():
            kind = search_ops.kind_of_ext(ext)
            if kind:
                kinds.add(kind)
        if self.scope.get() != "content":
            kinds.add("name")
        if self.scope.get() == "name":
            return {"name"}
        return kinds

    def _paint_categories(self) -> None:
        if not hasattr(self, "cat_buttons"):
            return
        counts = {key: 0 for key, _label in CATEGORIES}
        counts["all"] = len(self._hits)
        for hit in self._hits:
            counts[hit.kind] = counts.get(hit.kind, 0) + 1
        for key, label in CATEGORIES:
            active = key == self.category
            self.cat_buttons[key].configure(
                text=f"{label}  {counts.get(key, 0)}",
                bg=COLORS["active"] if active else COLORS["side"],
                fg=COLORS["accent"] if active else COLORS["text"],
            )

    def _pick_category(self, name: str) -> None:
        self.category = name
        self._paint_categories()
        self._render_hits()

    def _enable_drop(self) -> None:
        if not _DND:
            self.status.set("这个环境不能拖拽，请用「选文件夹」。默认搜当前目录。")
            return
        try:
            self.drop_target_register(DND_FILES)
            self.dnd_bind("<<Drop>>", self._on_drop)
        except Exception:
            self.status.set("拖拽没有启用，请用「选文件夹」。")

    def _split_drop(self, data: str) -> list[str]:
        paths: list[str] = []
        buf = ""
        brace = False
        for ch in data or "":
            if ch == "{" and not brace:
                brace = True
                buf = ""
                continue
            if ch == "}" and brace:
                brace = False
                paths.append(buf)
                buf = ""
                continue
            if ch.isspace() and not brace:
                if buf:
                    paths.append(buf)
                    buf = ""
                continue
            buf += ch
        if buf:
            paths.append(buf)
        found = []
        for raw in paths:
            text = raw.strip().strip('"')
            if text.startswith("file://"):
                text = unquote(urlparse(text).path)
                if sys.platform == "win32" and text.startswith("/") and len(text) > 2 and text[2] == ":":
                    text = text[1:]
            if text and os.path.exists(text):
                found.append(os.path.abspath(text))
        return found

    def _on_drop(self, event) -> None:
        paths = self._split_drop(getattr(event, "data", "") or "")
        if not paths:
            return
        chosen = paths[0]
        if os.path.isfile(chosen):
            chosen = os.path.dirname(chosen)
        self.folder.set(chosen)
        self.status.set(f"搜索目录：{chosen}")
        if self.live.get() and self._search_ready():
            self.start_search()

    def choose_folder(self) -> None:
        chosen = with_dialog_parent(
            self,
            lambda parent: ask_directory(parent, "选择搜索目录", self.folder.get() or os.getcwd()),
        )
        if chosen:
            self.folder.set(chosen)

    def _on_query_changed(self, *_args) -> None:
        self._refresh_legend()
        if getattr(self, "_clearing", False):
            return
        if self._live_job is not None:
            self.after_cancel(self._live_job)
            self._live_job = None
        if self._advanced_open:
            return
        if not self.live.get() or not self.query.get().strip():
            return
        self._live_job = self.after(LIVE_DELAY_MS, self.start_search)

    def _on_condition_changed(self) -> None:
        self._refresh_legend()
        if getattr(self, "_clearing", False) or not self._advanced_open:
            return
        if self._live_job is not None:
            self.after_cancel(self._live_job)
            self._live_job = None
        if not self.live.get() or not self._search_ready():
            return
        self._live_job = self.after(LIVE_DELAY_MS, self.start_search)

    def _on_query_mode_changed(self, _event=None) -> None:
        self._refresh_legend()
        if self._advanced_open:
            return
        if self.live.get() and self.query.get().strip():
            self.start_search()

    def _query_any(self) -> bool:
        return self._pair_key(self.query_mode.get(), QUERY_MODES) == "any"

    def _keyword_words(self, text: str) -> list[str]:
        text = (text or "").strip()
        if not text:
            return []
        if self.regex.get():
            return [text]
        return search_ops.highlight_terms(text)

    def _query_keyword_words(self) -> list[str]:
        query = self.query.get().strip()
        if not query:
            return []
        if self.regex.get():
            return [query]
        return search_ops.highlight_terms(query)

    def _current_conditions(self) -> list[dict]:
        if self._condition_vars:
            found = []
            for item in self._condition_vars:
                found.append(
                    {
                        "op": self._pair_key(item["op"].get(), COND_OPS),
                        "text": item["text"].get(),
                        "where": self._pair_key(item["where"].get(), COND_WHERES),
                        "open": bool(item["open"].get()),
                        "close": bool(item["close"].get()),
                        "join": self._pair_key(item["join"].get(), COND_JOINS),
                    }
                )
            return found
        found = []
        for item in self._condition_data:
            found.append(
                {
                    "op": self._pair_key(str(item.get("op") or "must"), COND_OPS),
                    "text": str(item.get("text") or ""),
                    "where": self._pair_key(str(item.get("where") or "content"), COND_WHERES),
                    "open": bool(item.get("open")),
                    "close": bool(item.get("close")),
                    "join": self._pair_key(str(item.get("join") or "and"), COND_JOINS),
                }
            )
        return found

    def _keyword_items(self) -> list[tuple[str, str, str]]:
        items: list[tuple[str, str, str]] = []
        for word in self._query_keyword_words():
            items.append((word, "", "query"))
        for index, item in enumerate(self._current_conditions()):
            if item["op"] == "must_not":
                continue
            for word in self._keyword_words(item.get("text") or ""):
                items.append((word, str(index), item["op"]))
        colored = []
        for number, (word, source, op) in enumerate(items):
            colored.append((word, LEVEL_TAGS[number % len(LEVEL_TAGS)], source if source else op))
        return colored

    def _refresh_legend(self) -> None:
        if not hasattr(self, "legend"):
            return
        for child in self.legend.winfo_children():
            child.destroy()
        self.legend._items = []
        items = self._keyword_items()
        self.legend.add(ttk.Label(self.legend, text="颜色", style="Muted.TLabel"))
        if not items:
            self.legend.add(ttk.Label(self.legend, text="输入关键词后，每个词一种颜色", style="Muted.TLabel"))
        for word, tag, _source in items:
            chip = tk.Label(
                self.legend,
                text=word,
                bg=COLORS[tag],
                fg=COLORS["text"],
                padx=self._px(6),
                pady=self._px(1),
                font=self.small_font,
            )
            self.legend.add(chip)
        colors_by_row: dict[int, str] = {}
        number = len(self._query_keyword_words())
        for index, item in enumerate(self._current_conditions()):
            words = self._keyword_words(item.get("text") or "")
            if item["op"] == "must_not" or not words:
                continue
            colors_by_row[index] = LEVEL_TAGS[number % len(LEVEL_TAGS)]
            number += len(words)
        for index, row in enumerate(self._condition_vars):
            swatch = row.get("swatch")
            if swatch is None:
                continue
            tag = colors_by_row.get(index)
            try:
                swatch.configure(bg=COLORS[tag] if tag else COLORS["line"])
            except tk.TclError:
                continue

    def clear_search(self) -> None:
        self.stop_search()
        if self._live_job is not None:
            self.after_cancel(self._live_job)
            self._live_job = None
        self._clearing = True
        self.query.set("")
        self._clearing = False
        self.query_mode.set("全部都有 (and)")
        if hasattr(self, "query_mode_box"):
            self.query_mode_box.set("全部都有 (and)")
        self._condition_data = [
            {"op": "must", "text": "", "where": "content", "open": False, "close": False, "join": "and"},
            {"op": "must_not", "text": "", "where": "name", "open": False, "close": False, "join": "and"},
        ]
        if hasattr(self, "cond_box"):
            self._rebuild_condition_rows()
        self._hits = []
        self._visible = []
        self._selected_index = -1
        self.category = "all"
        self._paint_categories()
        self._render_hits()
        self._refresh_legend()
        self.status.set("已清空。目录和文件类型还在。")
        self._set_progress(0, 0, "")
        self._focus_query()

    def start_search(self) -> None:
        query = "" if self._advanced_open else self.query.get().strip()
        if not self._search_ready():
            self.status.set("先在高级条件里输入关键字。" if self._advanced_open else "先输入关键字。")
            return
        root = self.folder.get().strip() or os.getcwd()
        if not os.path.isdir(root):
            self.status.set("目录不存在。")
            return
        kinds = self._kinds()
        if not kinds:
            self.status.set("至少勾选一种文件类型。")
            return
        self.stop_search()
        self._stop = threading.Event()
        self._hits = []
        self._visible = []
        self._selected_index = -1
        self._render_hits()
        self.status.set("正在搜索…")
        self._set_progress(0, 0, "搜索中")
        self._busy = True
        stop = self._stop
        exts = self._selected_exts()
        recursive = self.recursive.get()
        case_sensitive = self.case_sensitive.get()
        regex = self.regex.get()
        whole_word = self.whole_word.get()
        conditions = self._conditions_payload() if self._advanced_open else []
        query_any = self._query_any()
        context = 0 if self.scope.get() == "name" else self._context_value()
        scope = self.scope.get()
        workers = search_ops.default_workers()

        def work() -> None:
            def progress(done: int, total: int, _path: str) -> None:
                self.after(0, self._on_search_progress, done, total, workers)

            found = search_ops.search(
                root,
                query,
                kinds=kinds,
                exts=exts,
                recursive=recursive,
                case_sensitive=case_sensitive,
                regex=regex,
                whole_word=whole_word,
                conditions=conditions,
                query_any=query_any,
                context=context,
                scope=scope,
                workers=workers,
                progress=progress,
                cancel=stop.is_set,
            )
            self.after(0, lambda: self._show_result(found))

        self._job = threading.Thread(target=work, daemon=True)
        self._job.start()

    def start_convert(self) -> None:
        root = self.folder.get().strip() or os.getcwd()
        if not os.path.isdir(root):
            self.status.set("目录不存在。")
            return
        default_out = str(Path(root) / search_ops.CONVERT_DIRNAME)
        chosen = with_dialog_parent(self, lambda parent: ask_directory(parent, "txt 输出目录", root))
        out_dir = chosen or default_out
        if not chosen:
            if not messagebox.askyesno(APP_TITLE, f"没有另选目录，写到：\n{default_out}\n继续？"):
                return
        self.stop_search()
        self._stop = threading.Event()
        self._busy = True
        stop = self._stop
        recursive = self.recursive.get()
        workers = search_ops.default_workers()
        self.status.set("正在转成 txt…")
        self._set_progress(0, 0, "转换中")

        def work() -> None:
            def progress(done: int, total: int, _path: str) -> None:
                self.after(0, self._on_convert_progress, done, total, workers)

            converted = search_ops.convert_folder(
                root,
                out_dir,
                recursive=recursive,
                workers=workers,
                progress=progress,
                cancel=stop.is_set,
            )
            self.after(0, lambda: self._show_convert(converted))

        self._job = threading.Thread(target=work, daemon=True)
        self._job.start()

    def stop_search(self) -> None:
        self._stop.set()

    def _set_progress(self, done: int, total: int, label: str) -> None:
        if not hasattr(self, "progress"):
            return
        if total > 0:
            self.progress.stop()
            self.progress.configure(mode="determinate", maximum=total, value=max(0, min(done, total)))
            self.progress_label.configure(text=label or f"{done}/{total}")
        elif label:
            self.progress.configure(mode="indeterminate", maximum=100)
            self.progress.start(12)
            self.progress_label.configure(text=label)
        else:
            self.progress.stop()
            self.progress.configure(mode="determinate", maximum=100, value=0)
            self.progress_label.configure(text="")

    def _on_search_progress(self, done: int, total: int, workers: int) -> None:
        if not self._busy:
            return
        self.status.set(f"正在搜索 {done}/{total}，{workers} 个线程")
        self._set_progress(done, total, f"{done}/{total}")

    def _on_convert_progress(self, done: int, total: int, workers: int) -> None:
        if not self._busy:
            return
        self.status.set(f"正在转换 {done}/{total}，{workers} 个线程")
        self._set_progress(done, total, f"{done}/{total}")

    def _show_result(self, found: search_ops.SearchResult) -> None:
        self._busy = False
        self._hits = found.hits
        self.category = "all"
        self._paint_categories()
        self._render_hits()
        bits = [f"{len(found.hits)} 条", f"看过 {found.scanned} 个文件"]
        if found.stopped:
            bits.append("已停止")
            self._set_progress(found.scanned, max(found.scanned, 1), "已停止")
        else:
            bits.insert(0, "搜索完成")
            self._set_progress(1, 1, "完成")
        if found.empty_pdf:
            bits.append(f"{found.empty_pdf} 份 PDF 没有可搜索文字")
        if found.limited:
            bits.append(f"{len(found.limited)} 项功能受限")
        elif found.skipped:
            first = found.skipped[0]
            if first.startswith(("表达式", "括号", "条件", "正则")):
                bits.append(first)
            else:
                bits.append(f"跳过 {len(found.skipped)} 项")
        self.status.set("，".join(bits))

    def _show_convert(self, converted: search_ops.ConvertResult) -> None:
        self._busy = False
        bits = [f"写出 {len(converted.written)} 个 txt", converted.out_dir]
        if converted.stopped:
            bits.append("已停止")
            self._set_progress(len(converted.written), max(len(converted.written), 1), "已停止")
        else:
            bits.insert(0, "转换完成")
            self._set_progress(1, 1, "完成")
        if converted.limited:
            bits.append(f"{len(converted.limited)} 项功能受限")
        elif converted.skipped:
            bits.append(f"跳过 {len(converted.skipped)} 项")
        bits.append("之后可只勾 txt 再搜，通常更快")
        self.status.set("，".join(bits))
        if converted.written and messagebox.askyesno(APP_TITLE, f"已写到：\n{converted.out_dir}\n现在改去搜这个 txt 目录？"):
            self.folder.set(converted.out_dir)
            for ext, var in self.type_vars.items():
                var.set(ext == ".txt")
            self.all_types.set(False)
            self._save_types()
            self.scope.set("content")
            self._sync_scope_widgets()

    def _level_patterns(self) -> list[tuple[str, re.Pattern[str]]]:
        found: list[tuple[str, re.Pattern[str]]] = []
        case_sensitive = self.case_sensitive.get()
        regex = self.regex.get()
        whole_word = self.whole_word.get()
        try:
            for word, tag, _source in self._keyword_items():
                found.append((tag, search_ops._compile(word, case_sensitive, regex, whole_word)))
        except re.error:
            return found
        return found

    def _insert_highlighted(self, text: str, patterns: list[tuple[str, re.Pattern[str]]]) -> None:
        if not patterns or not text:
            self.results.insert(tk.END, text)
            return
        spans: list[tuple[int, int, str]] = []
        for tag, pattern in patterns:
            for match in pattern.finditer(text):
                spans.append((match.start(), match.end(), tag))
        spans.sort(key=lambda item: (item[0], -(item[1] - item[0])))
        last = 0
        for start, end, tag in spans:
            if start < last:
                continue
            if start > last:
                self.results.insert(tk.END, text[last:start])
            self.results.insert(tk.END, text[start:end], tag)
            last = end
        if last < len(text):
            self.results.insert(tk.END, text[last:])

    def _render_hits(self) -> None:
        if not hasattr(self, "results"):
            return
        if self.category == "all":
            self._visible = list(self._hits)
        else:
            self._visible = [hit for hit in self._hits if hit.kind == self.category]
        patterns = self._level_patterns()
        self.results.configure(state=tk.NORMAL)
        self.results.delete("1.0", tk.END)
        if not self._visible:
            self.results.insert(tk.END, "没有结果", "muted")
        for index, hit in enumerate(self._visible):
            start = self.results.index(tk.END)
            kind = KIND_LABELS.get(hit.kind, hit.kind)
            self.results.insert(tk.END, f"{kind}  ", "kind")
            name_start = self.results.index(tk.END)
            self._insert_highlighted(os.path.basename(hit.path), patterns)
            self.results.tag_add("name", name_start, self.results.index(tk.END))
            if hit.line:
                self.results.insert(tk.END, f"    第 {hit.line} 行", "muted")
            self.results.insert(tk.END, "\n")
            folder = os.path.dirname(hit.path) or hit.path
            folder_start = self.results.index(tk.END)
            self.results.insert(tk.END, folder, ("folder", "path"))
            self.results.insert(tk.END, "\n")
            snippet = (hit.snippet or "").strip()
            if hit.kind == "name" and snippet == os.path.basename(hit.path):
                self.results.insert(tk.END, "文件名匹配", "muted")
            else:
                self._insert_highlighted(snippet, patterns)
            self.results.insert(tk.END, "\n")
            end = self.results.index(tk.END)
            row_tag = "row_alt" if index % 2 else "row"
            self.results.tag_add(row_tag, start, end)
            self.results.tag_add(f"hitrow{index}", start, end)
            self.results.insert(tk.END, "\n", "gap")
        self.results.configure(state=tk.DISABLED)
        self._selected_index = 0 if self._visible else -1
        self._paint_selection()
        self._refresh_legend()

    def _paint_selection(self) -> None:
        if not hasattr(self, "results"):
            return
        self.results.configure(state=tk.NORMAL)
        self.results.tag_remove("row_sel", "1.0", tk.END)
        if 0 <= self._selected_index < len(self._visible):
            ranges = self.results.tag_ranges(f"hitrow{self._selected_index}")
            if len(ranges) == 2:
                self.results.tag_add("row_sel", ranges[0], ranges[1])
                self.results.tag_raise("row_sel")
                self.results.tag_raise("kind")
                self.results.tag_raise("folder")
                self.results.tag_raise("path")
                self.results.tag_raise("muted")
                self.results.tag_raise("name")
                for tag in LEVEL_TAGS:
                    self.results.tag_raise(tag)
        self.results.configure(state=tk.DISABLED)

    def _hit_keyword_labels(self, hit: search_ops.Hit, patterns: list[tuple[str, re.Pattern[str]]]) -> list[tuple[str, str]]:
        return [(word, tag) for word, tag, _source in self._keyword_items()]

    def _hit_index_at(self, event) -> int:
        index = self.results.index(f"@{event.x},{event.y}")
        for number in range(len(self._visible)):
            ranges = self.results.tag_ranges(f"hitrow{number}")
            if len(ranges) == 2 and self.results.compare(ranges[0], "<=", index) and self.results.compare(index, "<", ranges[1]):
                return number
        return -1

    def _click_result(self, event) -> None:
        self._selected_index = self._hit_index_at(event)
        self._paint_selection()
        index = self.results.index(f"@{event.x},{event.y}")
        if "path" in self.results.tag_names(index):
            self.open_selected_folder()

    def _open_clicked(self, event) -> None:
        self._selected_index = self._hit_index_at(event)
        self.open_selected()

    def _selected(self) -> search_ops.Hit | None:
        if self._selected_index < 0 or self._selected_index >= len(self._visible):
            return None
        return self._visible[self._selected_index]

    def open_selected(self) -> None:
        hit = self._selected()
        if hit is None:
            return
        try:
            open_path(hit.path)
        except OSError as exc:
            messagebox.showerror(APP_TITLE, str(exc))

    def open_selected_folder(self) -> None:
        hit = self._selected()
        if hit is None:
            return
        try:
            open_folder(hit.path)
        except OSError as exc:
            messagebox.showerror(APP_TITLE, str(exc))

    def export_results(self) -> None:
        hits = list(self._visible or self._hits)
        if not hits:
            self.status.set("没有可导出的结果。")
            return
        parent = dialog_parent(self)
        win = tk.Toplevel(parent)
        win.title("导出搜索结果")
        win.transient(parent)
        win.configure(bg=COLORS["panel"])
        box = tk.Frame(win, bg=COLORS["panel"], padx=self._px(16), pady=self._px(14))
        box.pack(fill=tk.BOTH, expand=True)
        tk.Label(box, text=f"导出当前看见的 {len(hits)} 条结果", bg=COLORS["panel"], fg=COLORS["text"], font=self.ui_font).pack(anchor="w")
        kind = tk.StringVar(value="xlsx")
        for value, label in (("xlsx", "Excel（.xlsx）"), ("csv", "CSV（.csv）"), ("docx", "Word（.docx）")):
            ttk.Radiobutton(box, text=label, value=value, variable=kind).pack(anchor="w", pady=(self._px(6), 0))
        row = tk.Frame(box, bg=COLORS["panel"])
        row.pack(anchor="e", pady=(self._px(12), 0))

        def confirm() -> None:
            ext = kind.get()
            win.destroy()
            self._write_export(hits, ext)

        ttk.Button(row, text="取消", command=win.destroy).pack(side=tk.LEFT)
        ttk.Button(row, text="选择位置并导出", command=confirm).pack(side=tk.LEFT, padx=(self._px(8), 0))
        win.bind("<Escape>", lambda _event: win.destroy())
        present_dialog(win, parent)

    def _write_export(self, hits: list[search_ops.Hit], ext: str) -> None:
        folder = self.folder.get().strip() or os.getcwd()
        suffix = {"xlsx": ".xlsx", "csv": ".csv", "docx": ".docx"}.get(ext, ".xlsx")
        chosen = with_dialog_parent(
            self,
            lambda owner: ask_save_file(
                owner,
                "导出搜索结果",
                defaultextension=suffix,
                filetypes=(
                    ("Excel", "*.xlsx"),
                    ("CSV", "*.csv"),
                    ("Word", "*.docx"),
                ),
                initialdir=folder if os.path.isdir(folder) else os.getcwd(),
                initialfile=f"搜索结果{suffix}",
            ),
        )
        if not chosen:
            return
        try:
            written = search_ops.export_hits(hits, chosen, self._export_query())
        except Exception as exc:
            messagebox.showerror(APP_TITLE, str(exc))
            return
        self.status.set(f"已导出 {len(hits)} 条到 {written}")
        if messagebox.askyesno(APP_TITLE, f"已导出到：\n{written}\n现在打开？"):
            try:
                open_path(written)
            except OSError as exc:
                messagebox.showerror(APP_TITLE, str(exc))

    def _about_link(self, parent, text: str, url: str) -> None:
        link = tk.Label(
            parent,
            text=text,
            bg=COLORS["panel"],
            fg=COLORS["accent"],
            font=self.ui_font,
            cursor="hand2",
            anchor="w",
        )
        link.pack(anchor="w", pady=(self._px(2), 0))
        link.bind("<Button-1>", lambda _event: webbrowser.open(url))

    def _env_lines(self) -> list[str]:
        lines = [
            f"屏幕 DPI：{int(round(self.system_dpi))}",
            f"线程：{search_ops.default_workers()}",
            f"本机数据：{search_ops.data_dir()}",
        ]
        lines.extend(search_ops.check_deps())
        if not _DND:
            lines.append("拖拽：功能受限，请用「选文件夹」")
        return lines

    def _current_proxy(self) -> str:
        value = self.download_proxy.get().strip()
        save_gui_config(download_proxy=value)
        return value

    def _refresh_about_env(self) -> None:
        if hasattr(self, "about_env") and self.about_env.winfo_exists():
            self.about_env.configure(text="\n".join(self._env_lines()))

    def _set_deps_status(self, text: str) -> None:
        if hasattr(self, "deps_status") and self.deps_status.winfo_exists():
            self.deps_status.configure(text=text)

    def _install_plan_text(self) -> str:
        data = search_ops.data_dir()
        rg_name = "rg.exe" if sys.platform == "win32" else "rg"
        lines = ["计划安装到：", f"Python 包：{search_ops.local_site()}"]
        if sys.platform.startswith("linux") and search_ops.apt_package_available("ripgrep"):
            lines.append(f"rg：先用 apt 装到系统；不成再放到 {data / rg_name}")
        else:
            lines.append(f"rg：{data / rg_name}")
        if sys.platform.startswith("linux") and search_ops.apt_package_available("poppler-utils"):
            lines.append(f"Poppler：先用 apt 装到系统；不成再放到 {data / 'poppler'}")
        else:
            lines.append(f"Poppler：{data / 'poppler'}")
        lines.append("LibreOffice：不自动安装，请自行安装或选择已经下载的安装包")
        return "\n".join(lines)

    def _dependency_report(self) -> str:
        lines = ["依赖环境检测：", ""]
        lines.extend(self._env_lines())
        lines.append("")
        lines.append(f"Python：{sys.executable}")
        lines.append(f"系统：{sys.platform}")
        lines.append("")
        lines.append(self._install_plan_text())
        return "\n".join(lines)

    def _show_report(self, title: str, text: str) -> None:
        parent = dialog_parent(self)
        win = tk.Toplevel(parent)
        win.title(title)
        win.transient(parent)
        win.configure(bg=COLORS["panel"])
        box = tk.Frame(win, bg=COLORS["panel"], padx=self._px(16), pady=self._px(14))
        box.pack(fill=tk.BOTH, expand=True)
        report = tk.Text(
            box,
            width=64,
            height=18,
            wrap=tk.WORD,
            font=self.small_font,
            bg=COLORS.get("log_bg", COLORS["panel"]),
            fg=COLORS["text"],
            relief=tk.FLAT,
            padx=self._px(10),
            pady=self._px(8),
        )
        report.pack(fill=tk.BOTH, expand=True)
        report.insert("1.0", text)
        report.configure(state=tk.DISABLED)
        ttk.Button(box, text="关闭", command=win.destroy).pack(anchor="e", pady=(self._px(10), 0))
        win.update_idletasks()
        width = max(win.winfo_reqwidth(), self._px(520))
        height = min(max(win.winfo_reqheight(), self._px(320)), self.winfo_screenheight() - self._px(80))
        x = self.winfo_rootx() + max(0, (self.winfo_width() - width) // 2)
        y = max(self._px(24), self.winfo_rooty() + self._px(40))
        win.geometry(f"{width}x{height}+{x}+{y}")
        present_dialog(win, parent)

    def _check_deps(self) -> None:
        try:
            report = self._dependency_report()
        except Exception as exc:
            messagebox.showerror(APP_TITLE, f"检测失败：{exc}", parent=dialog_parent(self))
            self._set_deps_status(f"检测失败：{exc}")
            return
        self._refresh_about_env()
        self._set_deps_status("已重新检查。")
        self._show_report("检测依赖环境", report)

    def _fix_deps(self) -> None:
        if self._deps_busy:
            return
        self._deps_busy = True
        if hasattr(self, "deps_fix_btn"):
            self.deps_fix_btn.configure(state=tk.DISABLED)
        proxy = self._current_proxy()
        self._set_deps_status("正在补齐依赖…")

        def progress(_done, _total, message) -> None:
            self.after(0, self._set_deps_status, message)

        def work() -> None:
            try:
                notes = search_ops.fix_deps(progress=progress, proxy=proxy or None)
                self.after(0, self._fix_deps_done, True, "\n".join(notes))
            except Exception as exc:
                self.after(0, self._fix_deps_done, False, str(exc))

        threading.Thread(target=work, daemon=True).start()

    def _fix_deps_done(self, ok: bool, message: str) -> None:
        self._deps_busy = False
        if hasattr(self, "deps_fix_btn") and self.deps_fix_btn.winfo_exists():
            self.deps_fix_btn.configure(state=tk.NORMAL)
        self._refresh_about_env()
        self._set_deps_status(message if ok else f"补齐失败：{message}")

    def _local_dep_hint(self, kind: str) -> tuple[str, str, str, list[tuple[str, str]], bool]:
        if kind == "python":
            return (
                "请选择已经下载好的 Python 包",
                "可以选 .whl 文件，或者放着这些 .whl 的文件夹。\n常见名字像 python-docx-*.whl、openpyxl-*.whl、pypdf-*.whl。",
                "请选择 Python 包文件",
                [("Python 包", "*.whl *.zip *.tar.gz"), ("全部文件", "*.*")],
                True,
            )
        if kind == "rg":
            archive = search_ops._rg_download_url().rsplit("/", 1)[-1]
            return (
                "请选择已经下载好的 ripgrep",
                f"可以选压缩包 {archive}，\n或者解压后的文件夹，或者 rg 程序本身。",
                "请选择 rg 压缩包或程序",
                [("压缩包或程序", "*.zip *.tar *.tar.gz *.tgz *.tar.xz *.exe"), ("全部文件", "*.*")],
                True,
            )
        if kind == "poppler":
            if sys.platform == "win32":
                detail = (
                    f"可以选压缩包 {search_ops.POPPLER_WINDOWS_ZIP}，\n"
                    "或者解压后的文件夹，或者里面的 pdftotext.exe。"
                )
            else:
                detail = "可以选含有 pdftotext 的压缩包或文件夹，或者 pdftotext 程序本身。"
            return (
                "请选择已经下载好的 Poppler",
                detail,
                "请选择 Poppler 压缩包或 pdftotext",
                [("压缩包或程序", "*.zip *.tar *.tar.gz *.tgz *.tar.xz *.deb *.exe"), ("全部文件", "*.*")],
                True,
            )
        return (
            "请选择已经下载好的 LibreOffice 安装包",
            "请选官网下载的安装包，例如 .deb、.rpm、.msi、.exe、.dmg。\n选好后会打开安装程序，按它的提示装完即可。",
            "请选择 LibreOffice 安装包",
            [("安装包", "*.msi *.exe *.dmg *.deb *.rpm *.AppImage"), ("全部文件", "*.*")],
            False,
        )

    def _pick_local_path(self, kind: str) -> str:
        heading, detail, file_title, filetypes, allow_dir = self._local_dep_hint(kind)
        parent = dialog_parent(self)
        win = tk.Toplevel(parent)
        win.title("选择本地文件")
        win.configure(bg=COLORS["panel"])
        box = tk.Frame(win, bg=COLORS["panel"], padx=self._px(16), pady=self._px(14))
        box.pack(fill=tk.BOTH, expand=True)
        tk.Label(box, text=heading, bg=COLORS["panel"], fg=COLORS["text"], font=self.ui_font, anchor="w").pack(anchor="w")
        tk.Label(
            box,
            text=detail,
            bg=COLORS["panel"],
            fg=COLORS["muted"],
            font=self.small_font,
            wraplength=self._px(420),
            justify=tk.LEFT,
            anchor="w",
        ).pack(anchor="w", pady=(self._px(8), self._px(12)))
        chosen = {"path": ""}

        def pick_file() -> None:
            win.grab_release()
            chosen["path"] = with_dialog_parent(self, lambda owner: ask_open_file(owner, file_title, filetypes))
            win.destroy()

        def pick_dir() -> None:
            win.grab_release()
            chosen["path"] = with_dialog_parent(self, lambda owner: ask_directory(owner, "请选择解压后的文件夹"))
            win.destroy()

        row = tk.Frame(box, bg=COLORS["panel"])
        row.pack(anchor="e")
        ttk.Button(row, text="选择文件", command=pick_file).pack(side=tk.LEFT)
        if allow_dir:
            ttk.Button(row, text="选择文件夹", command=pick_dir).pack(side=tk.LEFT, padx=(self._px(8), 0))
        ttk.Button(row, text="取消", command=win.destroy).pack(side=tk.LEFT, padx=(self._px(8), 0))
        win.update_idletasks()
        width = max(win.winfo_reqwidth(), self._px(460))
        height = max(win.winfo_reqheight(), self._px(180))
        x = parent.winfo_rootx() + max(0, (parent.winfo_width() - width) // 2)
        y = parent.winfo_rooty() + max(0, (parent.winfo_height() - height) // 3)
        win.geometry(f"{width}x{height}+{x}+{y}")
        present_dialog(win, parent)
        self.wait_window(win)
        return chosen["path"]

    def _search_dep_status(self, kind: str) -> str:
        if kind == "python":
            missing = search_ops.missing_python_packages()
            return "已齐" if not missing else "缺少 " + "、".join(missing)
        if kind == "rg":
            found = search_ops.find_rg()
            return f"已找到  {found}" if found else "未找到"
        if kind == "poppler":
            found = search_ops.find_pdftotext()
            return f"已找到  {found}" if found else "未找到"
        if kind == "libreoffice":
            found = search_ops.find_soffice()
            return f"已找到  {found}" if found else "未找到"
        return ""

    def _open_dep_installer(self) -> None:
        parent = dialog_parent(self)
        win = tk.Toplevel(parent)
        win.title("安装依赖")
        win.transient(parent)
        win.configure(bg=COLORS["panel"])
        box = tk.Frame(win, bg=COLORS["panel"], padx=self._px(16), pady=self._px(14))
        box.pack(fill=tk.BOTH, expand=True)
        tk.Label(
            box,
            text="勾选要安装的项目。优先自动安装。Linux 上 apt 仓库有的会先用 apt，这时会要管理员密码。已经下载好的压缩包、程序或安装包，可以选本地文件。",
            bg=COLORS["panel"],
            fg=COLORS["text"],
            font=self.ui_font,
            wraplength=self._px(540),
            justify=tk.LEFT,
            anchor="w",
        ).pack(anchor="w")
        tk.Label(
            box,
            text=self._install_plan_text(),
            bg=COLORS["panel"],
            fg=COLORS["muted"],
            font=self.small_font,
            wraplength=self._px(540),
            justify=tk.LEFT,
            anchor="w",
        ).pack(anchor="w", pady=(self._px(6), self._px(8)))
        proxy_row = tk.Frame(box, bg=COLORS["panel"])
        proxy_row.pack(anchor="w", fill=tk.X, pady=(0, self._px(8)))
        tk.Label(proxy_row, text="代理（可选）", bg=COLORS["panel"], fg=COLORS["muted"], font=self.small_font).pack(side=tk.LEFT)
        ttk.Entry(proxy_row, textvariable=self.download_proxy, width=22).pack(side=tk.LEFT, padx=self._px(8))
        tk.Label(proxy_row, text="没有就空着", bg=COLORS["panel"], fg=COLORS["muted"], font=self.small_font).pack(side=tk.LEFT)

        items = (
            ("python", "Python 包", "抽 Word / Excel / PDF 文字需要"),
            ("rg", "rg", "搜纯文本和文件名更快"),
            ("poppler", "Poppler", "抽 PDF 文字更稳"),
            ("libreoffice", "LibreOffice", "旧格式 .doc / .xls 需要"),
        )
        checks: dict[str, tk.BooleanVar] = {}
        status_labels: dict[str, tk.Label] = {}
        for key, title, hint in items:
            row = tk.Frame(box, bg=COLORS["panel"])
            row.pack(fill=tk.X, pady=self._px(3))
            status_text = self._search_dep_status(key)
            missing = status_text != "已齐" and not status_text.startswith("已找到")
            var = tk.BooleanVar(value=missing)
            checks[key] = var
            ttk.Checkbutton(row, text=title, variable=var).pack(side=tk.LEFT)
            tk.Label(row, text=hint, bg=COLORS["panel"], fg=COLORS["muted"], font=self.small_font).pack(side=tk.LEFT, padx=(self._px(8), 0))
            status = tk.Label(row, text=status_text, bg=COLORS["panel"], fg=COLORS["muted"], font=self.small_font)
            status.pack(side=tk.LEFT, padx=(self._px(8), 0))
            status_labels[key] = status
            ttk.Button(row, text="选择本地文件", command=lambda item=key: self._install_search_local_dep(item, status_labels)).pack(side=tk.RIGHT)

        status_line = tk.Label(box, text="", bg=COLORS["panel"], fg=COLORS["muted"], font=self.small_font, wraplength=self._px(540), justify=tk.LEFT, anchor="w")
        status_line.pack(anchor="w", pady=(self._px(10), 0))
        btns = tk.Frame(box, bg=COLORS["panel"])
        btns.pack(anchor="e", pady=(self._px(12), 0))
        auto_btn = ttk.Button(btns, text="自动安装勾选项", command=lambda: self._auto_install_search_checked(checks, status_labels, status_line, auto_btn))
        auto_btn.pack(side=tk.LEFT)
        ttk.Button(btns, text="关闭", command=win.destroy).pack(side=tk.LEFT, padx=(self._px(8), 0))
        win.update_idletasks()
        width = max(win.winfo_reqwidth(), self._px(580))
        height = min(max(win.winfo_reqheight(), self._px(320)), self.winfo_screenheight() - self._px(80))
        x = self.winfo_rootx() + max(0, (self.winfo_width() - width) // 2)
        y = max(self._px(24), self.winfo_rooty() + self._px(40))
        win.geometry(f"{width}x{height}+{x}+{y}")
        present_dialog(win, parent)

    def _refresh_search_dep_labels(self, status_labels: dict | None) -> None:
        self._refresh_about_env()
        if not status_labels:
            return
        for key, label in status_labels.items():
            if label.winfo_exists():
                label.configure(text=self._search_dep_status(key))

    def _install_search_local_dep(self, kind: str, status_labels=None) -> None:
        if self._deps_busy:
            return
        path = self._pick_local_path(kind)
        if not path:
            return
        if kind == "libreoffice":
            try:
                message = search_ops.open_local_installer(path)
            except Exception as exc:
                messagebox.showerror(APP_TITLE, str(exc), parent=dialog_parent(self))
                return
            self._set_deps_status(message)
            messagebox.showinfo(APP_TITLE, message, parent=dialog_parent(self))
            return
        self._deps_busy = True
        if hasattr(self, "deps_fix_btn"):
            self.deps_fix_btn.configure(state=tk.DISABLED)
        self._set_deps_status(f"正在从本地安装：{path}")
        proxy = self._current_proxy()

        def progress(_done, _total, message) -> None:
            self.after(0, self._set_deps_status, message)

        def work() -> None:
            try:
                if kind == "python":
                    search_ops.install_python_from_path(path, progress=progress, proxy=proxy or None)
                    message = "Python 包已安装。若窗口仍提示缺少，请关掉后重新打开。"
                elif kind == "rg":
                    dest = search_ops.install_rg_from_path(path, progress=progress)
                    message = f"rg 已就绪：{dest}"
                else:
                    dest = search_ops.install_poppler_from_path(path, progress=progress)
                    message = f"pdftotext 已就绪：{dest}"
                self.after(0, self._search_local_dep_done, True, message, status_labels)
            except Exception as exc:
                self.after(0, self._search_local_dep_done, False, str(exc), status_labels)

        threading.Thread(target=work, daemon=True).start()

    def _search_local_dep_done(self, ok: bool, message: str, status_labels=None) -> None:
        self._deps_busy = False
        if hasattr(self, "deps_fix_btn") and self.deps_fix_btn.winfo_exists():
            self.deps_fix_btn.configure(state=tk.NORMAL)
        self._refresh_search_dep_labels(status_labels)
        self._set_deps_status(message if ok else f"安装失败：{message}")
        if ok:
            messagebox.showinfo(APP_TITLE, message, parent=dialog_parent(self))
        else:
            messagebox.showerror(APP_TITLE, message, parent=dialog_parent(self))

    def _auto_install_search_checked(self, checks, status_labels, status_line, auto_btn) -> None:
        if self._deps_busy:
            return
        wanted = [key for key, var in checks.items() if var.get()]
        if not wanted:
            messagebox.showinfo(APP_TITLE, "请先勾选要安装的项目。", parent=dialog_parent(self))
            return
        if "libreoffice" in wanted and not search_ops.find_soffice():
            webbrowser.open(search_ops.LIBREOFFICE_DOWNLOAD)
        self._deps_busy = True
        auto_btn.configure(state=tk.DISABLED)
        if hasattr(self, "deps_fix_btn"):
            self.deps_fix_btn.configure(state=tk.DISABLED)
        status_line.configure(text=self._install_plan_text())
        proxy = self._current_proxy()

        def progress(_done, _total, message) -> None:
            self.after(0, self._set_deps_status, message)
            self.after(0, lambda m=message: status_line.winfo_exists() and status_line.configure(text=m))

        def work() -> None:
            try:
                notes = search_ops.fix_deps(progress=progress, proxy=proxy or None, wanted=wanted)
                if "libreoffice" in wanted and not search_ops.find_soffice():
                    notes.append("已打开 LibreOffice 下载页。下载完成后，可再选本地安装包。")
                self.after(0, self._search_auto_install_done, True, "\n".join(notes), status_labels, status_line, auto_btn)
            except Exception as exc:
                self.after(0, self._search_auto_install_done, False, str(exc), status_labels, status_line, auto_btn)

        threading.Thread(target=work, daemon=True).start()

    def _search_auto_install_done(self, ok: bool, message: str, status_labels, status_line, auto_btn) -> None:
        self._deps_busy = False
        if auto_btn.winfo_exists():
            auto_btn.configure(state=tk.NORMAL)
        if hasattr(self, "deps_fix_btn") and self.deps_fix_btn.winfo_exists():
            self.deps_fix_btn.configure(state=tk.NORMAL)
        if status_line.winfo_exists():
            status_line.configure(text=message)
        self._refresh_search_dep_labels(status_labels)
        self._set_deps_status(message if ok else f"安装失败：{message}")
        if ok:
            messagebox.showinfo(APP_TITLE, message, parent=dialog_parent(self))
        else:
            messagebox.showerror(APP_TITLE, message, parent=dialog_parent(self))

    def show_about(self) -> None:
        win = tk.Toplevel(self)
        win.title("关于")
        win.transient(self)
        win.configure(bg=COLORS["panel"])
        box = tk.Frame(win, bg=COLORS["panel"], padx=self._px(18), pady=self._px(16))
        box.pack(fill=tk.BOTH, expand=True)
        tk.Label(box, text=APP_TITLE, bg=COLORS["panel"], fg=COLORS["text"], font=self.ui_font, anchor="w").pack(anchor="w")
        tk.Label(box, text=f"版本 {APP_VERSION}", bg=COLORS["panel"], fg=COLORS["muted"], font=self.small_font, anchor="w").pack(anchor="w", pady=(self._px(4), 0))
        tk.Label(box, text="Copyright (C) 2026 rmshadows", bg=COLORS["panel"], fg=COLORS["muted"], font=self.small_font, anchor="w").pack(anchor="w", pady=(self._px(2), self._px(10)))
        tk.Label(box, text="来源", bg=COLORS["panel"], fg=COLORS["text"], font=self.ui_font, anchor="w").pack(anchor="w")
        self._about_link(box, REPO_URL, REPO_URL)
        tk.Label(box, text="协议", bg=COLORS["panel"], fg=COLORS["text"], font=self.ui_font, anchor="w").pack(anchor="w", pady=(self._px(10), 0))
        tk.Label(
            box,
            text="本程序按 GNU 通用公共许可证第 3 版发布。可以自由使用、修改和再发布，再发布时要保留同样的协议，并提供源代码。",
            bg=COLORS["panel"],
            fg=COLORS["text"],
            font=self.ui_font,
            wraplength=self._px(460),
            justify=tk.LEFT,
            anchor="w",
        ).pack(anchor="w", pady=(self._px(4), 0))
        self._about_link(box, "GNU GPL v3", LICENSE_URL)
        tk.Label(
            box,
            text="搜 Word、Excel、PDF、文本和文件名。可转成 txt 后再搜。Windows、Linux、Mac 用同一份窗口。",
            bg=COLORS["panel"],
            fg=COLORS["text"],
            font=self.ui_font,
            wraplength=self._px(460),
            justify=tk.LEFT,
            anchor="w",
        ).pack(anchor="w", pady=(self._px(12), 0))
        tk.Label(
            box,
            text="快捷键：" + SHORTCUT_HINT + "。",
            bg=COLORS["panel"],
            fg=COLORS["muted"],
            font=self.small_font,
            wraplength=self._px(460),
            justify=tk.LEFT,
            anchor="w",
        ).pack(anchor="w", pady=(self._px(6), 0))
        tk.Label(box, text="本机环境", bg=COLORS["panel"], fg=COLORS["text"], font=self.ui_font, anchor="w").pack(anchor="w", pady=(self._px(12), 0))
        self.about_env = tk.Label(
            box,
            text="\n".join(self._env_lines()),
            bg=COLORS["panel"],
            fg=COLORS["muted"],
            font=self.small_font,
            justify=tk.LEFT,
            anchor="w",
            wraplength=self._px(460),
        )
        self.about_env.pack(anchor="w", pady=(self._px(4), self._px(8)))
        deps_row = tk.Frame(box, bg=COLORS["panel"])
        deps_row.pack(anchor="w", pady=(self._px(8), 0))
        ttk.Button(deps_row, text="检测依赖环境", command=self._check_deps).pack(side=tk.LEFT)
        self.deps_fix_btn = ttk.Button(deps_row, text="安装依赖", command=self._open_dep_installer)
        self.deps_fix_btn.pack(side=tk.LEFT, padx=(self._px(8), 0))
        ttk.Button(deps_row, text="LibreOffice 下载页", command=lambda: webbrowser.open(search_ops.LIBREOFFICE_DOWNLOAD)).pack(side=tk.LEFT, padx=(self._px(8), 0))
        self.deps_status = tk.Label(
            box,
            text="缺依赖时点「安装依赖」。可勾选项目后自动安装，也可选择已经下载的本地文件。",
            bg=COLORS["panel"],
            fg=COLORS["muted"],
            font=self.small_font,
            wraplength=self._px(460),
            justify=tk.LEFT,
            anchor="w",
        )
        self.deps_status.pack(anchor="w", pady=(self._px(6), self._px(10)))
        row = tk.Frame(box, bg=COLORS["panel"])
        row.pack(anchor="e")
        ttk.Button(row, text="清除本机数据", command=lambda: self._clear_data(win)).pack(side=tk.LEFT)
        ttk.Button(row, text="打开仓库", command=lambda: webbrowser.open(REPO_URL)).pack(side=tk.LEFT, padx=(self._px(8), 0))
        ttk.Button(row, text="关闭", command=win.destroy).pack(side=tk.LEFT, padx=(self._px(8), 0))
        win.update_idletasks()
        width = max(box.winfo_reqwidth() + self._px(12), self._px(520))
        height = min(box.winfo_reqheight() + self._px(8), self.winfo_screenheight() - self._px(80))
        x = self.winfo_rootx() + max(0, (self.winfo_width() - width) // 2)
        y = max(self._px(24), self.winfo_rooty() + max(0, (self.winfo_height() - height) // 3))
        win.geometry(f"{width}x{height}+{x}+{y}")
        win.bind("<Escape>", lambda _event: win.destroy())
        present_dialog(win, self)

    def _session_payload(self) -> dict:
        self._save_conditions()
        return {
            "query": self.query.get(),
            "query_mode": self._pair_key(self.query_mode.get(), QUERY_MODES),
            "folder": self.folder.get(),
            "scope": self.scope.get(),
            "display": self.display.get(),
            "types": [ext for ext, var in self.type_vars.items() if var.get()],
            "conditions": list(self._condition_data),
            "recursive": bool(self.recursive.get()),
            "case_sensitive": bool(self.case_sensitive.get()),
            "regex": bool(self.regex.get()),
            "whole_word": bool(self.whole_word.get()),
            "live": bool(self.live.get()),
        }

    def _save_remember_pref(self) -> None:
        remember = bool(self.remember_search.get())
        if remember:
            save_gui_config(remember_search=True, **self._session_payload())
            return
        save_gui_config(
            remember_search=False,
            query="",
            query_mode="all",
            folder="",
            scope="all",
            display="0",
            conditions=[],
            recursive=True,
            case_sensitive=False,
            regex=False,
            whole_word=False,
            live=True,
        )

    def _on_close(self) -> None:
        self._save_types()
        self._save_remember_pref()
        self.destroy()

    def _clear_data(self, win: tk.Toplevel) -> None:
        if not messagebox.askyesno(APP_TITLE, "清除抽出的正文缓存和本机数据？", parent=win):
            return
        search_ops.clear_data()
        messagebox.showinfo(APP_TITLE, "已清除。", parent=win)


def shutil_which(name: str) -> str:
    import shutil

    return shutil.which(name) or ""


def main() -> None:
    enable_windows_dpi()
    ensure_modern_tk()
    _add_venv_site()
    app = SearchGui()
    app.mainloop()


if __name__ == "__main__":
    ensure_modern_tk()
    main()
