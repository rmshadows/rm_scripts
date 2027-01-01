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
APP_VERSION = "0.3.0"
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
        self.query = tk.StringVar()
        self.folder = tk.StringVar(value=os.getcwd())
        self.exclude = tk.StringVar()
        self.blacklist = tk.StringVar()
        self.scope = tk.StringVar(value="all")
        self.display = tk.StringVar(value="0")
        self.type_vars = {ext: tk.BooleanVar(value=True) for ext, _label in FILE_TYPES}
        self.all_types = tk.BooleanVar(value=True)
        self.recursive = tk.BooleanVar(value=True)
        self.case_sensitive = tk.BooleanVar(value=False)
        self.regex = tk.BooleanVar(value=False)
        self.whole_word = tk.BooleanVar(value=False)
        self.live = tk.BooleanVar(value=False)
        self.status = tk.StringVar(value="默认搜当前目录。输入关键字后回车。")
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
        self._enable_drop()
        self.query.trace_add("write", self._on_query_changed)
        self.bind("<Return>", lambda _event: self.start_search())
        self.bind("<Escape>", lambda _event: self.stop_search())
        self.bind_all("<Control-plus>", lambda _event: self._change_zoom(ZOOM_STEP))
        self.bind_all("<Control-equal>", lambda _event: self._change_zoom(ZOOM_STEP))
        self.bind_all("<Control-minus>", lambda _event: self._change_zoom(-ZOOM_STEP))
        self.bind_all("<Control-0>", lambda _event: self._set_zoom(1.0))
        self.bind_all("<Control-MouseWheel>", self._on_ctrl_wheel)
        self.bind_all("<Control-Button-4>", lambda _event: self._change_zoom(ZOOM_STEP))
        self.bind_all("<Control-Button-5>", lambda _event: self._change_zoom(-ZOOM_STEP))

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
        self._enable_drop()
        self._paint_categories()
        self._render_hits()
        self._sync_scope_widgets()

    def _on_ctrl_wheel(self, event) -> None:
        if event.delta > 0:
            self._change_zoom(ZOOM_STEP)
        elif event.delta < 0:
            self._change_zoom(-ZOOM_STEP)

    def _build(self) -> None:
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
        ttk.Button(top, text="搜索", command=self.start_search).pack(side=tk.LEFT, padx=(self._px(8), 0))
        ttk.Button(top, text="停止", command=self.stop_search).pack(side=tk.LEFT, padx=(self._px(6), 0))
        ttk.Button(top, text="高级", command=self.toggle_advanced).pack(side=tk.LEFT, padx=(self._px(6), 0))
        ttk.Button(top, text="转成 txt", command=self.start_convert).pack(side=tk.LEFT, padx=(self._px(6), 0))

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

        types = ttk.Frame(self)
        types.pack(fill=tk.X, padx=self._px(16), pady=(self._px(2), self._px(2)))
        ttk.Checkbutton(types, text="全部", variable=self.all_types, command=self._toggle_all_types).pack(side=tk.LEFT, padx=(0, self._px(8)))
        for ext, label in FILE_TYPES:
            ttk.Checkbutton(types, text=label, variable=self.type_vars[ext], command=self._sync_all_types).pack(side=tk.LEFT, padx=(0, self._px(6)))

        black = ttk.Frame(self)
        black.pack(fill=tk.X, padx=self._px(16), pady=(self._px(2), self._px(2)))
        ttk.Label(black, text="黑名单", style="Muted.TLabel").pack(side=tk.LEFT)
        ttk.Entry(black, textvariable=self.blacklist).pack(side=tk.LEFT, fill=tk.X, expand=True, padx=self._px(8))
        ttk.Label(black, text="路径或文件名含这些词就跳过", style="Muted.TLabel").pack(side=tk.LEFT)

        self.advanced = ttk.Frame(self)
        ttk.Checkbutton(self.advanced, text="包含子目录", variable=self.recursive).pack(side=tk.LEFT, padx=(0, self._px(8)))
        ttk.Checkbutton(self.advanced, text="区分大小写", variable=self.case_sensitive).pack(side=tk.LEFT, padx=(0, self._px(8)))
        ttk.Checkbutton(self.advanced, text="正则", variable=self.regex).pack(side=tk.LEFT, padx=(0, self._px(8)))
        ttk.Checkbutton(self.advanced, text="全字匹配", variable=self.whole_word).pack(side=tk.LEFT, padx=(0, self._px(8)))
        ttk.Checkbutton(self.advanced, text="输入时即时搜", variable=self.live).pack(side=tk.LEFT, padx=(0, self._px(8)))
        ttk.Label(self.advanced, text="排除词", style="Muted.TLabel").pack(side=tk.LEFT)
        ttk.Entry(self.advanced, textvariable=self.exclude, width=18).pack(side=tk.LEFT, padx=self._px(6))
        if self._advanced_open:
            self.advanced.pack(fill=tk.X, padx=self._px(16), pady=(0, self._px(4)))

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
        self.results.tag_configure("path", foreground=COLORS["accent"])
        self.results.tag_configure("hit", background=COLORS["hit"])
        self.results.tag_configure("muted", foreground=COLORS["muted"])
        self.results.bind("<Button-1>", self._click_result)
        self.results.bind("<Double-Button-1>", self._open_clicked)

        actions = ttk.Frame(self)
        actions.pack(fill=tk.X, padx=self._px(16), pady=(0, self._px(4)))
        ttk.Button(actions, text="打开文件", command=self.open_selected).pack(side=tk.LEFT)
        ttk.Button(actions, text="打开所在文件夹", command=self.open_selected_folder).pack(side=tk.LEFT, padx=self._px(6))
        ttk.Label(self, textvariable=self.status, style="Muted.TLabel").pack(fill=tk.X, padx=self._px(16), pady=(0, self._px(10)))
        self.query_entry.focus_set()
        self._sync_scope_widgets()

    def toggle_advanced(self) -> None:
        self._advanced_open = not self._advanced_open
        if self._advanced_open:
            self.advanced.pack(fill=tk.X, padx=self._px(16), pady=(0, self._px(4)), before=self.body)
        else:
            self.advanced.pack_forget()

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

    def _sync_all_types(self) -> None:
        self.all_types.set(all(var.get() for var in self.type_vars.values()))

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
        if self._live_job is not None:
            self.after_cancel(self._live_job)
            self._live_job = None
        if not self.live.get():
            return
        self._live_job = self.after(LIVE_DELAY_MS, self.start_search)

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
        exclude = self.exclude.get()
        blacklist = self.blacklist.get()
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
                exclude=exclude,
                blacklist=blacklist,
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
            self.scope.set("content")
            self._sync_scope_widgets()

    def _pattern(self) -> re.Pattern[str] | None:
        query = self.query.get().strip()
        if not query:
            return None
        try:
            return search_ops._compile(query, self.case_sensitive.get(), self.regex.get(), self.whole_word.get())
        except re.error:
            return None

    def _insert_highlighted(self, text: str, pattern: re.Pattern[str] | None) -> None:
        if not pattern or not text:
            self.results.insert(tk.END, text)
            return
        last = 0
        for match in pattern.finditer(text):
            if match.start() > last:
                self.results.insert(tk.END, text[last:match.start()])
            self.results.insert(tk.END, text[match.start():match.end()], "hit")
            last = match.end()
        if last < len(text):
            self.results.insert(tk.END, text[last:])

    def _render_hits(self) -> None:
        if not hasattr(self, "results"):
            return
        if self.category == "all":
            self._visible = list(self._hits)
        else:
            self._visible = [hit for hit in self._hits if hit.kind == self.category]
        pattern = self._pattern()
        self.results.configure(state=tk.NORMAL)
        self.results.delete("1.0", tk.END)
        if not self._visible:
            self.results.insert(tk.END, "没有结果", "muted")
        for index, hit in enumerate(self._visible):
            start = self.results.index(tk.END)
            self.results.insert(tk.END, hit.path + "\n", ("path", f"hitrow{index}"))
            line = f"第 {hit.line} 行\n" if hit.line else ""
            if line:
                self.results.insert(tk.END, line, "muted")
            self._insert_highlighted(hit.snippet, pattern)
            self.results.insert(tk.END, "\n\n")
            self.results.tag_add(f"hitrow{index}", start, self.results.index(tk.END))
        self.results.configure(state=tk.DISABLED)
        self._selected_index = 0 if self._visible else -1

    def _hit_index_at(self, event) -> int:
        index = self.results.index(f"@{event.x},{event.y}")
        for number in range(len(self._visible)):
            ranges = self.results.tag_ranges(f"hitrow{number}")
            if len(ranges) == 2 and self.results.compare(ranges[0], "<=", index) and self.results.compare(index, "<", ranges[1]):
                return number
        return -1

    def _click_result(self, event) -> None:
        self._selected_index = self._hit_index_at(event)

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

    def show_about(self) -> None:
        rg = search_ops.find_rg() or "没有"
        soffice = search_ops.find_soffice() or "没有"
        limited = []
        if not search_ops.find_soffice() and not any(shutil_which(name) for name in ("antiword", "catdoc")):
            limited.append(".doc / .wps：功能受限，缺抽取工具")
        try:
            import xlrd  # noqa: F401
        except ImportError:
            if not soffice or soffice == "没有":
                limited.append(".xls / .et：功能受限，缺抽取工具")
        text = (
            f"{APP_TITLE} {APP_VERSION}\n"
            f"源代码：{REPO_URL}\n"
            f"协议：GNU GPL v3\n{LICENSE_URL}\n\n"
            f"屏幕 DPI：{int(round(self.system_dpi))}\n"
            f"rg：{rg}\n"
            f"LibreOffice：{soffice}\n"
            f"线程：{search_ops.default_workers()}\n"
            f"本机数据：{search_ops.data_dir()}\n"
            "不用这个窗口时，可以清除本机数据。\n\n"
            "Windows、Linux、Mac 用同一份窗口。\n"
            "打开文件走系统默认程序。没有 rg 时用 Python 扫文本。\n"
            + ("\n".join(limited) if limited else "旧格式抽取工具已找到，或当前环境未再检查。")
        )
        win = tk.Toplevel(self)
        win.title("关于")
        ttk.Label(win, text=text, justify=tk.LEFT).pack(padx=12, pady=12)
        ttk.Button(win, text="清除本机数据", command=lambda: self._clear_data(win)).pack(pady=(0, 12))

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
