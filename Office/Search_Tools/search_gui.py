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


def _add_venv_site() -> None:
    """Office 依赖在 ~/.PythonVenv。改用系统 Python 开窗口时也要能找到。"""
    root = Path.home() / ".PythonVenv" / "lib"
    if root.is_dir():
        for site in sorted(root.glob("python*/site-packages")):
            _add_path(site)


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

APP_TITLE = "文档搜索"
APP_VERSION = "0.4.3"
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
COND_OPS = (("must", "还要出现"), ("any", "出现任一"), ("must_not", "不要出现"))
COND_WHERES = (("name", "文件名"), ("content", "内容"), ("both", "文件名或内容"))
QUERY_MODES = (("all", "全部都有"), ("any", "任一即可"))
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
        self.user_zoom = load_user_zoom()
        self.system_dpi = read_system_dpi(self)
        self.font_family = pick_font_family(self)
        saved = load_gui_config()
        remember = load_remember_search()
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
            {"op": "must", "text": "", "where": "content"},
            {"op": "must_not", "text": "", "where": "name"},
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
        self.minsize(self._px(860), self._px(560))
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
        self.minsize(self._px(860), self._px(560))
        self._build()
        self.geometry(geometry)
        self._fit_window()
        self._enable_drop()
        self._paint_categories()
        self._render_hits()
        self._sync_scope_widgets()

    def _fit_window(self) -> None:
        self.update_idletasks()
        sw = self.winfo_screenwidth()
        sh = self.winfo_screenheight()
        need_w = min(max(self.winfo_reqwidth(), self._px(860)), sw - self._px(24))
        need_h = min(max(self.winfo_reqheight(), self._px(560)), sh - self._px(48))
        self.minsize(min(need_w, sw - self._px(24)), min(self._px(420), sh - self._px(48)))
        width = max(self.winfo_width(), need_w)
        height = max(self.winfo_height(), need_h)
        width = min(width, sw - self._px(16))
        height = min(height, sh - self._px(40))
        x = max(0, self.winfo_x())
        y = max(0, self.winfo_y())
        if x + width > sw:
            x = max(0, sw - width)
        if y + height > sh:
            y = max(0, sh - height)
        self.geometry(f"{width}x{height}+{x}+{y}")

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
            }
            for item in self._condition_vars
        ]

    def _rebuild_condition_rows(self) -> None:
        for child in self.cond_box.winfo_children():
            child.destroy()
        self._condition_vars = []
        for data in self._condition_data:
            self._append_condition_widgets(data)

    def _append_condition_widgets(self, data: dict) -> None:
        row = ttk.Frame(self.cond_box)
        row.pack(fill=tk.X, pady=self._px(2))
        op = tk.StringVar(value=data.get("op") or "must")
        text = tk.StringVar(value=data.get("text") or "")
        where = tk.StringVar(value=data.get("where") or "content")
        op_box = ttk.Combobox(row, textvariable=op, values=[label for _key, label in COND_OPS], state="readonly", width=10)
        where_box = ttk.Combobox(row, textvariable=where, values=[label for _key, label in COND_WHERES], state="readonly", width=12)
        self._sync_combo(op_box, op, COND_OPS)
        self._sync_combo(where_box, where, COND_WHERES)
        swatch = tk.Frame(row, width=self._px(14), height=self._px(14), bg=COLORS["line"], highlightthickness=0)
        swatch.pack(side=tk.LEFT, padx=(0, self._px(6)))
        swatch.pack_propagate(False)
        op_box.pack(side=tk.LEFT)
        ttk.Entry(row, textvariable=text).pack(side=tk.LEFT, fill=tk.X, expand=True, padx=self._px(6))
        where_box.pack(side=tk.LEFT)
        index = len(self._condition_vars)
        ttk.Button(row, text="删除", command=lambda i=index: self._remove_condition_row(i)).pack(side=tk.LEFT, padx=(self._px(6), 0))
        text.trace_add("write", lambda *_args: self._refresh_legend())
        op.trace_add("write", lambda *_args: self._refresh_legend())
        self._condition_vars.append({"op": op, "text": text, "where": where, "op_box": op_box, "where_box": where_box, "swatch": swatch})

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
        self._condition_data.append({"op": "must", "text": "", "where": "content"})
        self._rebuild_condition_rows()

    def _remove_condition_row(self, index: int) -> None:
        self._save_conditions()
        if 0 <= index < len(self._condition_data):
            del self._condition_data[index]
        if not self._condition_data:
            self._condition_data = [{"op": "must", "text": "", "where": "content"}]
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
                }
            )
        return payload

    def _build(self) -> None:
        self._save_conditions()
        for child in self.winfo_children():
            child.destroy()

        header = ttk.Frame(self)
        header.pack(fill=tk.X, padx=self._px(16), pady=(self._px(12), self._px(4)))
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
        self.query_entry.pack(side=tk.LEFT, fill=tk.X, expand=True, ipady=self._px(4))
        self.query_mode_box = ttk.Combobox(top, textvariable=self.query_mode, values=[label for _key, label in QUERY_MODES], state="readonly", width=8)
        self._sync_combo(self.query_mode_box, self.query_mode, QUERY_MODES)
        self.query_mode_box.pack(side=tk.LEFT, padx=(self._px(8), 0))
        self.query_mode_box.bind("<<ComboboxSelected>>", self._on_query_mode_changed, add="+")
        ttk.Button(top, text="搜索", command=self.start_search).pack(side=tk.LEFT, padx=(self._px(8), 0))
        ttk.Button(top, text="停止", command=self.stop_search).pack(side=tk.LEFT, padx=(self._px(6), 0))
        ttk.Button(top, text="清空", command=self.clear_search).pack(side=tk.LEFT, padx=(self._px(6), 0))
        ttk.Button(top, text="高级", command=self.toggle_advanced).pack(side=tk.LEFT, padx=(self._px(6), 0))
        ttk.Button(top, text="转成 txt", command=self.start_convert).pack(side=tk.LEFT, padx=(self._px(6), 0))

        self.legend = ttk.Frame(self)
        self.legend.pack(fill=tk.X, padx=self._px(16), pady=(0, self._px(2)))

        row = ttk.Frame(self)
        row.pack(fill=tk.X, padx=self._px(16), pady=self._px(4))
        ttk.Label(row, text="目录", style="Muted.TLabel").pack(side=tk.LEFT)
        ttk.Entry(row, textvariable=self.folder).pack(side=tk.LEFT, fill=tk.X, expand=True, padx=self._px(8))
        ttk.Button(row, text="选文件夹", command=self.choose_folder).pack(side=tk.LEFT)

        scope_row = ttk.Frame(self)
        scope_row.pack(fill=tk.X, padx=self._px(16), pady=(self._px(2), self._px(2)))
        ttk.Label(scope_row, text="范围", style="Muted.TLabel").pack(side=tk.LEFT, padx=(0, self._px(8)))
        for key, label in SCOPES:
            ttk.Radiobutton(scope_row, text=label, value=key, variable=self.scope, command=self._sync_scope_widgets).pack(side=tk.LEFT, padx=(0, self._px(8)))
        ttk.Label(scope_row, text="显示", style="Muted.TLabel").pack(side=tk.LEFT, padx=(self._px(12), self._px(6)))
        self.display_box = ttk.Combobox(scope_row, textvariable=self.display, values=[label for _key, label in DISPLAYS], state="readonly", width=10)
        self.display_box.pack(side=tk.LEFT)
        self.display_box.bind("<<ComboboxSelected>>", self._on_display_changed)
        self._sync_display_label()
        ttk.Checkbutton(scope_row, text="输入时搜索", variable=self.live).pack(side=tk.LEFT, padx=(self._px(12), 0))
        ttk.Checkbutton(scope_row, text="记住上次搜索", variable=self.remember_search, command=self._save_remember_pref).pack(side=tk.LEFT, padx=(self._px(12), 0))

        types = ttk.Frame(self)
        types.pack(fill=tk.X, padx=self._px(16), pady=(self._px(2), self._px(2)))
        ttk.Checkbutton(types, text="全部", variable=self.all_types, command=self._toggle_all_types).pack(side=tk.LEFT, padx=(0, self._px(8)))
        for ext, label in FILE_TYPES:
            ttk.Checkbutton(types, text=label, variable=self.type_vars[ext], command=self._sync_all_types).pack(side=tk.LEFT, padx=(0, self._px(6)))

        self.advanced = ttk.Frame(self)
        opt = ttk.Frame(self.advanced)
        opt.pack(fill=tk.X)
        ttk.Checkbutton(opt, text="包含子目录", variable=self.recursive).pack(side=tk.LEFT, padx=(0, self._px(8)))
        ttk.Checkbutton(opt, text="区分大小写", variable=self.case_sensitive).pack(side=tk.LEFT, padx=(0, self._px(8)))
        ttk.Checkbutton(opt, text="正则", variable=self.regex).pack(side=tk.LEFT, padx=(0, self._px(8)))
        ttk.Checkbutton(opt, text="全字匹配", variable=self.whole_word).pack(side=tk.LEFT, padx=(0, self._px(8)))
        ttk.Label(
            self.advanced,
            text="主搜索框可选全部都有（和）或任一即可（或）。条件之间是和：先按上面找到，再按条件收窄。出现任一表示这一条里有一个词就算过。不要出现有一个就排除。",
            style="Muted.TLabel",
        ).pack(anchor="w", pady=(self._px(4), 0))
        self.cond_box = ttk.Frame(self.advanced)
        self.cond_box.pack(fill=tk.X, pady=(self._px(4), 0))
        self._rebuild_condition_rows()
        ttk.Button(self.advanced, text="加一条条件", command=self._add_condition_row).pack(anchor="w", pady=(self._px(4), 0))
        if self._advanced_open:
            self.advanced.pack(fill=tk.X, padx=self._px(16), pady=(0, self._px(4)))

        ttk.Label(self, text=SHORTCUT_HINT, style="Muted.TLabel").pack(side=tk.BOTTOM, fill=tk.X, padx=self._px(16), pady=(0, self._px(8)))
        self.status_label = ttk.Label(self, textvariable=self.status, style="Muted.TLabel")
        self.status_label.pack(side=tk.BOTTOM, fill=tk.X, padx=self._px(16), pady=(0, self._px(4)))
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
            self.cat_buttons[key] = item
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
        )
        scroll = ttk.Scrollbar(right, orient=tk.VERTICAL, command=self.results.yview)
        self.results.configure(yscrollcommand=scroll.set, state=tk.DISABLED)
        self.results.pack(side=tk.LEFT, fill=tk.BOTH, expand=True)
        scroll.pack(side=tk.RIGHT, fill=tk.Y)
        self.results.tag_configure("path", foreground=COLORS["accent"], underline=True)
        for tag in LEVEL_TAGS:
            self.results.tag_configure(tag, background=COLORS[tag])
        self.results.tag_configure("muted", foreground=COLORS["muted"])
        self.results.tag_bind("path", "<Enter>", lambda _event: self.results.configure(cursor="hand2"))
        self.results.tag_bind("path", "<Leave>", lambda _event: self.results.configure(cursor="arrow"))
        self.results.bind("<Button-1>", self._click_result)
        self.results.bind("<Double-Button-1>", self._open_clicked)
        self.query_entry.focus_set()
        self._sync_scope_widgets()
        self._refresh_legend()

    def toggle_advanced(self) -> None:
        self._advanced_open = not self._advanced_open
        if self._advanced_open:
            self.advanced.pack(fill=tk.X, padx=self._px(16), pady=(0, self._px(4)), before=self.body)
        else:
            self.advanced.pack_forget()
        self._fit_window()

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

    def _save_types(self) -> None:
        save_gui_config(
            types_saved=True,
            types=[ext for ext, var in self.type_vars.items() if var.get()],
        )

    def _focus_query(self) -> None:
        if hasattr(self, "query_entry"):
            self.query_entry.focus_set()
            self.query_entry.selection_range(0, tk.END)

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
        if self.live.get() and self.query.get().strip():
            self.start_search()

    def choose_folder(self) -> None:
        chosen = filedialog.askdirectory(initialdir=self.folder.get() or os.getcwd())
        if chosen:
            self.folder.set(chosen)

    def _on_query_changed(self, *_args) -> None:
        self._refresh_legend()
        if getattr(self, "_clearing", False):
            return
        if self._live_job is not None:
            self.after_cancel(self._live_job)
            self._live_job = None
        if not self.live.get() or not self.query.get().strip():
            return
        self._live_job = self.after(LIVE_DELAY_MS, self.start_search)

    def _on_query_mode_changed(self, _event=None) -> None:
        self._refresh_legend()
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
        return search_ops._split_words(text) or [text]

    def _keyword_items(self) -> list[tuple[str, str, str]]:
        items: list[tuple[str, str, str]] = []
        for word in self._keyword_words(self.query.get()):
            items.append((word, "", "query"))
        self._save_conditions()
        for index, item in enumerate(self._condition_data):
            op = item.get("op") if item.get("op") in {"must", "any", "must_not"} else self._pair_key(str(item.get("op") or "must"), COND_OPS)
            if op == "must_not":
                continue
            for word in self._keyword_words(str(item.get("text") or "")):
                items.append((word, str(index), op))
        colored = []
        for number, (word, source, op) in enumerate(items):
            colored.append((word, LEVEL_TAGS[number % len(LEVEL_TAGS)], source if source else op))
        return colored

    def _refresh_legend(self) -> None:
        if not hasattr(self, "legend"):
            return
        for child in self.legend.winfo_children():
            child.destroy()
        items = self._keyword_items()
        ttk.Label(self.legend, text="颜色", style="Muted.TLabel").pack(side=tk.LEFT, padx=(0, self._px(8)))
        if not items:
            ttk.Label(self.legend, text="输入关键词后，每个词一种颜色", style="Muted.TLabel").pack(side=tk.LEFT)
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
            chip.pack(side=tk.LEFT, padx=(0, self._px(6)))
        colors_by_row: dict[int, str] = {}
        number = len(self._keyword_words(self.query.get()))
        self._save_conditions()
        for index, item in enumerate(self._condition_data):
            op = item.get("op") if item.get("op") in {"must", "any", "must_not"} else self._pair_key(str(item.get("op") or "must"), COND_OPS)
            words = self._keyword_words(str(item.get("text") or ""))
            if op == "must_not" or not words:
                continue
            colors_by_row[index] = LEVEL_TAGS[number % len(LEVEL_TAGS)]
            number += len(words)
        for index, row in enumerate(self._condition_vars):
            swatch = row.get("swatch")
            if swatch is None:
                continue
            tag = colors_by_row.get(index)
            swatch.configure(bg=COLORS[tag] if tag else COLORS["line"])

    def clear_search(self) -> None:
        self.stop_search()
        if self._live_job is not None:
            self.after_cancel(self._live_job)
            self._live_job = None
        self._clearing = True
        self.query.set("")
        self._clearing = False
        self.query_mode.set("全部都有")
        if hasattr(self, "query_mode_box"):
            self.query_mode_box.set("全部都有")
        self._condition_data = [
            {"op": "must", "text": "", "where": "content"},
            {"op": "must_not", "text": "", "where": "name"},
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
        if hasattr(self, "query_entry"):
            self.query_entry.focus_set()

    def start_search(self) -> None:
        query = self.query.get().strip()
        if not query:
            self.status.set("先输入关键字。")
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
        self._busy = True
        stop = self._stop
        exts = self._selected_exts()
        recursive = self.recursive.get()
        case_sensitive = self.case_sensitive.get()
        regex = self.regex.get()
        whole_word = self.whole_word.get()
        conditions = self._conditions_payload()
        query_any = self._query_any()
        context = 0 if self.scope.get() == "name" else self._context_value()
        scope = self.scope.get()
        workers = search_ops.default_workers()

        def work() -> None:
            def progress(done: int, total: int, _path: str) -> None:
                self.after(0, lambda: self.status.set(f"正在搜索 {done}/{total}，{workers} 个线程"))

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
        chosen = filedialog.askdirectory(title="txt 输出目录", initialdir=root)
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

        def work() -> None:
            def progress(done: int, total: int, _path: str) -> None:
                self.after(0, lambda: self.status.set(f"正在转换 {done}/{total}，{workers} 个线程"))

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

    def _show_result(self, found: search_ops.SearchResult) -> None:
        self._busy = False
        self._hits = found.hits
        self.category = "all"
        self._paint_categories()
        self._render_hits()
        bits = [f"{len(found.hits)} 条", f"看过 {found.scanned} 个文件"]
        if found.stopped:
            bits.append("已停止")
        if found.empty_pdf:
            bits.append(f"{found.empty_pdf} 份 PDF 没有可搜索文字")
        if found.limited:
            bits.append(f"{len(found.limited)} 项功能受限")
        elif found.skipped:
            bits.append(f"跳过 {len(found.skipped)} 项")
        self.status.set("，".join(bits))

    def _show_convert(self, converted: search_ops.ConvertResult) -> None:
        self._busy = False
        bits = [f"写出 {len(converted.written)} 个 txt", converted.out_dir]
        if converted.stopped:
            bits.append("已停止")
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
            path_start = self.results.index(tk.END)
            self._insert_highlighted(hit.path, patterns)
            self.results.insert(tk.END, "\n")
            self.results.tag_add("path", path_start, self.results.index(tk.END))
            self.results.tag_add(f"hitrow{index}", start, self.results.index(tk.END))
            line = f"第 {hit.line} 行\n" if hit.line else ""
            if line:
                self.results.insert(tk.END, line, "muted")
            self._insert_highlighted(hit.snippet, patterns)
            self.results.insert(tk.END, "\n")
            shown = self._hit_keyword_labels(hit, patterns)
            if shown:
                self.results.insert(tk.END, "关键词 ", "muted")
                for index, (word, tag) in enumerate(shown):
                    if index:
                        self.results.insert(tk.END, " ")
                    self.results.insert(tk.END, f" {word} ", tag)
                self.results.insert(tk.END, "\n")
            self.results.insert(tk.END, "\n")
            self.results.tag_add(f"hitrow{index}", start, self.results.index(tk.END))
        self.results.configure(state=tk.DISABLED)
        self._selected_index = 0 if self._visible else -1
        self._refresh_legend()

    def _hit_keyword_labels(self, hit: search_ops.Hit, patterns: list[tuple[str, re.Pattern[str]]]) -> list[tuple[str, str]]:
        items = self._keyword_items()
        hay = f"{hit.path}\n{hit.snippet}"
        shown = []
        for (word, tag, _source), (_pattern_tag, pattern) in zip(items, patterns):
            if pattern.search(hay):
                shown.append((word, tag))
        return shown

    def _hit_index_at(self, event) -> int:
        index = self.results.index(f"@{event.x},{event.y}")
        for number in range(len(self._visible)):
            ranges = self.results.tag_ranges(f"hitrow{number}")
            if len(ranges) == 2 and self.results.compare(ranges[0], "<=", index) and self.results.compare(index, "<", ranges[1]):
                return number
        return -1

    def _click_result(self, event) -> None:
        self._selected_index = self._hit_index_at(event)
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
        win = tk.Toplevel(self)
        win.title("导出搜索结果")
        win.transient(self)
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
        win.grab_set()
        win.focus_set()

    def _write_export(self, hits: list[search_ops.Hit], ext: str) -> None:
        folder = self.folder.get().strip() or os.getcwd()
        suffix = {"xlsx": ".xlsx", "csv": ".csv", "docx": ".docx"}.get(ext, ".xlsx")
        chosen = filedialog.asksaveasfilename(
            title="导出搜索结果",
            initialdir=folder if os.path.isdir(folder) else os.getcwd(),
            initialfile=f"搜索结果{suffix}",
            defaultextension=suffix,
            filetypes=(
                ("Excel", "*.xlsx"),
                ("CSV", "*.csv"),
                ("Word", "*.docx"),
            ),
        )
        if not chosen:
            return
        try:
            written = search_ops.export_hits(hits, chosen, self.query.get().strip())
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
        rg = search_ops.find_rg() or "没有"
        soffice = search_ops.find_soffice() or "没有"
        lines = [
            f"屏幕 DPI：{int(round(self.system_dpi))}",
            f"rg：{rg}",
            f"LibreOffice：{soffice}",
            f"线程：{search_ops.default_workers()}",
            f"本机数据：{search_ops.data_dir()}",
        ]
        if not search_ops.find_soffice() and not any(shutil_which(name) for name in ("antiword", "catdoc")):
            lines.append(".doc / .wps：功能受限，缺抽取工具")
        try:
            import xlrd  # noqa: F401
        except ImportError:
            if soffice == "没有":
                lines.append(".xls / .et：功能受限，缺抽取工具")
        if not _DND:
            lines.append("拖拽：功能受限，请用「选文件夹」")
        return lines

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
        tk.Label(
            box,
            text="\n".join(self._env_lines()),
            bg=COLORS["panel"],
            fg=COLORS["muted"],
            font=self.small_font,
            justify=tk.LEFT,
            anchor="w",
        ).pack(anchor="w", pady=(self._px(4), self._px(10)))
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
        win.focus_set()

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
