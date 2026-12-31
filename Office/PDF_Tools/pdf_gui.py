#!/usr/bin/env python3
"""PDF 工具窗口。Windows / Linux 都能开。处理走 pdf_ops，不调用旧 exe。

PDF 工具
Copyright (C) 2026 rmshadows

This program is free software: you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation, either version 3 of the License, or
(at your option) any later version.
"""

from __future__ import annotations

import json
import os
import subprocess
import sys
import threading
import traceback
import webbrowser
from pathlib import Path

APP_TITLE = "PDF 工具"
APP_VERSION = "1.2.0"
APP_AUTHOR = "rmshadows"
REPO_URL = "https://github.com/rmshadows/rm_scripts"
REPO_DIR = "Office/PDF_Tools"
RELEASES_URL = "https://github.com/rmshadows/rm_scripts/releases"
LICENSE_URL = "https://www.gnu.org/licenses/gpl-3.0.html"
LICENSE_NAME = "GNU GPL v3"
HERE = Path(__file__).resolve().parent
RUNTIME_MODULES = (
    ("pypdf", "pypdf"),
    ("PIL", "Pillow"),
    ("pdf2image", "pdf2image"),
    ("natsort", "natsort"),
    ("tkinterdnd2", "tkinterdnd2"),
)
FUNCTION_GROUPS = (
    ("页面处理", (
        ("merge", "合并 PDF"),
        ("split", "拆成单页"),
        ("extract", "抽取选页"),
        ("rotate", "旋转"),
    )),
    ("格式转换", (
        ("img2pdf", "图片转 PDF"),
        ("pdf2img", "PDF 转图片"),
        ("imagepdf", "转图片版 PDF"),
    )),
    ("打印准备", (
        ("papersize", "统一纸张"),
        ("even", "补成偶数页"),
    )),
)
FUNCTIONS = tuple(item for _group, items in FUNCTION_GROUPS for item in items)
FILE_OR_DIR = ("pdf2img", "split", "rotate", "extract", "imagepdf", "papersize", "even")
PDF_OUTPUT = ("merge", "img2pdf")
MAYBE_PDF_OUTPUT = ("extract", "imagepdf")
POPPLER_FUNCS = ("pdf2img", "imagepdf")
PAPER_CHOICES = ("A4", "A3", "A5", "Letter", "Legal")
ORIENT_LABELS = (("auto", "自动"), ("portrait", "竖版"), ("landscape", "横版"))
CONFIG_PATH = Path.home() / ".config" / "PDF_Tools" / "gui.json"
ZOOM_MIN = 0.8
ZOOM_MAX = 2.0
ZOOM_STEP = 0.1

COLORS = {
    "bg": "#f4f6f8",
    "panel": "#ffffff",
    "sidebar": "#f7f8fa",
    "line": "#e2e8ee",
    "text": "#1c2430",
    "muted": "#66707a",
    "accent": "#2563eb",
    "accent_hover": "#1d4ed8",
    "accent_text": "#ffffff",
    "nav": "#eef3f8",
    "nav_active": "#e8f0fe",
    "log_bg": "#f8fafc",
    "danger": "#b42318",
    "field": "#ffffff",
}


def _linux_tk_looks_limited() -> bool:
    import tkinter as tk
    from tkinter import font as tkfont

    root = tk.Tk()
    root.withdraw()
    families = set(tkfont.families())
    default = tkfont.nametofont("TkDefaultFont").actual().get("family", "")
    root.destroy()
    if len(families) < 200:
        return True
    if str(default).lower() in {"helvetica", "fixed", "clean"}:
        return True
    return False


def _site_paths() -> list[str]:
    paths = []
    for item in sys.path:
        if item and ("site-packages" in item or "dist-packages" in item):
            paths.append(item)
    return paths


def _user_deps_dir() -> Path:
    if sys.platform.startswith("win"):
        base = Path(os.environ.get("LOCALAPPDATA") or (Path.home() / "AppData" / "Local"))
        return base / "PDF_Tools" / "pydeps"
    return Path.home() / ".local" / "share" / "PDF_Tools" / "pydeps"


def _add_path(path: Path) -> None:
    text = str(path)
    if path.is_dir() and text not in sys.path:
        sys.path.insert(0, text)


def _add_venv_site() -> None:
    """Office 的依赖装在 ~/.PythonVenv。系统 Python 重开窗口时也要能找到。"""
    root = Path.home() / ".PythonVenv" / "lib"
    if root.is_dir():
        for site in sorted(root.glob("python*/site-packages")):
            _add_path(site)
    _add_path(_user_deps_dir())


def _missing_runtime_packages() -> list[str]:
    missing = []
    for module, package in RUNTIME_MODULES:
        try:
            __import__(module)
        except Exception:
            missing.append(package)
    return missing


def _pip_python() -> str:
    if sys.platform.startswith("win"):
        venv_py = Path.home() / ".PythonVenv" / "Scripts" / "python.exe"
    else:
        venv_py = Path.home() / ".PythonVenv" / "bin" / "python"
    if venv_py.is_file():
        return str(venv_py)
    return sys.executable


def _show_install_splash(message: str):
    import tkinter as tk

    splash = tk.Tk()
    splash.title(APP_TITLE)
    splash.resizable(False, False)
    splash.configure(bg="#ffffff")
    label = tk.Label(splash, text=message, bg="#ffffff", fg="#1c2430", padx=28, pady=22, justify=tk.LEFT)
    label.pack()
    splash.update_idletasks()
    width, height = splash.winfo_width(), splash.winfo_height()
    x = max(0, (splash.winfo_screenwidth() - width) // 2)
    y = max(0, (splash.winfo_screenheight() - height) // 3)
    splash.geometry(f"+{x}+{y}")
    splash.update()
    return splash


def ensure_runtime_deps() -> None:
    """缺 Python 依赖就自动装。打包后的程序不再联网安装。"""
    _add_venv_site()
    if getattr(sys, "frozen", False):
        return
    missing = _missing_runtime_packages()
    if not missing:
        return
    splash = None
    try:
        splash = _show_install_splash("第一次运行，正在安装依赖：\n" + "、".join(missing))
    except Exception:
        splash = None
    req = HERE / "requirements.txt"
    py = _pip_python()
    cmd = [py, "-m", "pip", "install", "--upgrade"]
    if Path(py).resolve() == Path(sys.executable).resolve() and not (Path.home() / ".PythonVenv").exists():
        target = _user_deps_dir()
        target.mkdir(parents=True, exist_ok=True)
        cmd.extend(["--target", str(target)])
    if req.is_file():
        cmd.extend(["-r", str(req)])
    else:
        cmd.extend(missing)
    env = os.environ.copy()
    env.setdefault("PIP_DISABLE_PIP_VERSION_CHECK", "1")
    try:
        subprocess.check_call(cmd, env=env)
    except Exception as exc:
        if splash is not None:
            splash.destroy()
        try:
            import tkinter as tk
            from tkinter import messagebox

            root = tk.Tk()
            root.withdraw()
            messagebox.showerror(
                APP_TITLE,
                "依赖没有装上。\n\n"
                + "缺少：" + "、".join(missing) + "\n"
                + f"请运行：\n{py} -m pip install -r {req}\n\n"
                + str(exc),
            )
            root.destroy()
        except Exception:
            print("依赖没有装上：", exc, file=sys.stderr)
        return
    if splash is not None:
        splash.destroy()
    _add_venv_site()
    if os.environ.get("PDFTOOLS_DEPS_REEXEC") == "1":
        return
    env = os.environ.copy()
    env["PDFTOOLS_DEPS_REEXEC"] = "1"
    env["PDFTOOLS_TK_REEXEC"] = "1"
    os.execve(sys.executable, [sys.executable, os.path.abspath(__file__), *sys.argv[1:]], env)


def find_license_file() -> Path | None:
    for path in (HERE / "LICENSE", HERE.parent.parent / "LICENSE"):
        if path.is_file():
            return path
    return None


def ensure_modern_tk() -> None:
    """conda 自带的 Tk 常常没有 Xft，中文字会变成又小又糊的点阵字。"""
    _add_venv_site()
    if os.environ.get("PDFTOOLS_TK_REEXEC") == "1":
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
        here = os.path.dirname(os.path.abspath(__file__))
        extra.append(here)
        if env.get("PYTHONPATH"):
            extra.append(env["PYTHONPATH"])
        env["PYTHONPATH"] = os.pathsep.join(extra)
        env["PDFTOOLS_TK_REEXEC"] = "1"
        os.execve(candidate, [candidate, os.path.abspath(__file__), *sys.argv[1:]], env)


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


def load_gui_config() -> dict:
    try:
        data = json.loads(CONFIG_PATH.read_text(encoding="utf-8"))
        if isinstance(data, dict):
            return data
    except Exception:
        pass
    return {}


def save_gui_config(**updates) -> None:
    data = load_gui_config()
    data.update(updates)
    try:
        CONFIG_PATH.parent.mkdir(parents=True, exist_ok=True)
        CONFIG_PATH.write_text(json.dumps(data, ensure_ascii=False, indent=2), encoding="utf-8")
    except Exception:
        pass


def load_user_zoom() -> float:
    try:
        zoom = float(load_gui_config().get("zoom", 1.0))
        return min(ZOOM_MAX, max(ZOOM_MIN, zoom))
    except Exception:
        return 1.0


def save_user_zoom(zoom: float) -> None:
    save_gui_config(zoom=zoom)


def load_popup_on_done() -> bool:
    value = load_gui_config().get("popup_on_done", True)
    return bool(value)


def pick_font_family(root) -> str:
    from tkinter import font as tkfont

    available = set(tkfont.families())
    candidates = []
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


# Late imports so ensure_modern_tk() can re-exec first when launched as a script.
import tkinter as tk
from tkinter import filedialog, font as tkfont, messagebox, ttk

_add_venv_site()
import pdf_ops

if __name__ == "__main__":
    enable_windows_dpi()
    ensure_modern_tk()
    ensure_runtime_deps()

try:
    from tkinterdnd2 import DND_FILES, TkinterDnD

    _TkBase = TkinterDnD.Tk
    _DND = True
except Exception:
    DND_FILES = None
    _TkBase = tk.Tk
    _DND = False


class PdfGui(_TkBase):
    def __init__(self) -> None:
        super().__init__()
        self.title(APP_TITLE)
        self.busy = False
        self.user_zoom = load_user_zoom()
        self.system_dpi = read_system_dpi(self)
        self.font_family = pick_font_family(self)
        self._resize_job = None

        self.func = tk.StringVar(value="merge")
        self.input_path = tk.StringVar()
        self.output_path = tk.StringVar()
        self.pages = tk.StringVar()
        self.dpi = tk.StringVar(value="300")
        self.angle = tk.StringVar(value="270")
        self.paper = tk.StringVar(value="A4")
        self.orientation = tk.StringVar(value="自动")
        self.bookmark = tk.BooleanVar(value=False)
        self.popup_on_done = tk.BooleanVar(value=load_popup_on_done())
        self._log_cache = ""

        self._apply_metrics()
        self._place_window()
        self._build()
        self.bind("<Configure>", self._on_resize)
        self.bind_all("<Control-plus>", lambda e: self._change_zoom(ZOOM_STEP))
        self.bind_all("<Control-equal>", lambda e: self._change_zoom(ZOOM_STEP))
        self.bind_all("<Control-minus>", lambda e: self._change_zoom(-ZOOM_STEP))
        self.bind_all("<Control-0>", lambda e: self._set_zoom(1.0))
        self.bind_all("<Control-MouseWheel>", self._on_ctrl_wheel)
        self.bind_all("<Control-Button-4>", lambda e: self._change_zoom(ZOOM_STEP))
        self.bind_all("<Control-Button-5>", lambda e: self._change_zoom(-ZOOM_STEP))
        self._refresh_fields()

    @property
    def ui_scale(self) -> float:
        return max(0.85, (self.system_dpi / 96.0) * self.user_zoom)

    def _px(self, value: float) -> int:
        return max(1, int(round(value * self.ui_scale)))

    def _pt(self, value: float) -> int:
        return max(10, int(round(value * self.user_zoom)))

    def _apply_metrics(self) -> None:
        # Tk 的 scaling 是每点像素数：dpi / 72。
        self.tk.call("tk", "scaling", self.system_dpi / 72.0)
        self.ui_font = tkfont.Font(family=self.font_family, size=self._pt(12))
        self.ui_font_bold = tkfont.Font(family=self.font_family, size=self._pt(12), weight="bold")
        self.title_font = tkfont.Font(family=self.font_family, size=self._pt(15), weight="bold")
        self.small_font = tkfont.Font(family=self.font_family, size=self._pt(11))
        self.log_font = tkfont.Font(family=self.font_family, size=self._pt(11))
        self.option_add("*Font", self.ui_font)
        self.configure(bg=COLORS["bg"])
        self._apply_style()

    def _apply_style(self) -> None:
        style = ttk.Style(self)
        style.theme_use("clam")
        pad_btn = (self._px(10), self._px(4))
        pad_compact = (self._px(8), self._px(3))
        style.configure(".", font=self.ui_font, background=COLORS["bg"], foreground=COLORS["text"])
        style.configure("TFrame", background=COLORS["bg"])
        style.configure("Panel.TFrame", background=COLORS["panel"])
        style.configure("Sidebar.TFrame", background=COLORS["sidebar"])
        style.configure("TLabel", background=COLORS["bg"], foreground=COLORS["text"], font=self.ui_font)
        style.configure("Panel.TLabel", background=COLORS["panel"], foreground=COLORS["text"], font=self.ui_font)
        style.configure("Muted.TLabel", background=COLORS["panel"], foreground=COLORS["muted"], font=self.small_font)
        style.configure("Title.TLabel", background=COLORS["bg"], foreground=COLORS["text"], font=self.title_font)
        style.configure("AboutTitle.TLabel", background=COLORS["panel"], foreground=COLORS["text"], font=self.title_font)
        style.configure("Sidebar.TLabel", background=COLORS["sidebar"], foreground=COLORS["muted"], font=self.small_font)
        style.configure(
            "TButton",
            font=self.ui_font,
            padding=pad_btn,
            background=COLORS["panel"],
            foreground=COLORS["text"],
            bordercolor=COLORS["line"],
            lightcolor=COLORS["panel"],
            darkcolor=COLORS["line"],
            focusthickness=0,
            focuscolor=COLORS["panel"],
        )
        style.map("TButton", background=[("active", COLORS["nav"]), ("disabled", COLORS["line"])])
        style.configure(
            "Compact.TButton",
            font=self.small_font,
            padding=pad_compact,
            background=COLORS["panel"],
            foreground=COLORS["text"],
            bordercolor=COLORS["line"],
            lightcolor=COLORS["panel"],
            darkcolor=COLORS["line"],
            focusthickness=0,
        )
        style.map("Compact.TButton", background=[("active", COLORS["nav"])])
        style.configure(
            "Accent.TButton",
            font=self.ui_font_bold,
            padding=(self._px(14), self._px(5)),
            background=COLORS["accent"],
            foreground=COLORS["accent_text"],
            bordercolor=COLORS["accent"],
            lightcolor=COLORS["accent"],
            darkcolor=COLORS["accent"],
            focusthickness=0,
        )
        style.map(
            "Accent.TButton",
            background=[("active", COLORS["accent_hover"]), ("disabled", "#93b4f5")],
            foreground=[("disabled", "#f8fafc")],
        )
        style.configure(
            "TEntry",
            font=self.ui_font,
            padding=(self._px(8), self._px(4)),
            fieldbackground=COLORS["field"],
            foreground=COLORS["text"],
            bordercolor=COLORS["line"],
            lightcolor=COLORS["field"],
            darkcolor=COLORS["line"],
        )
        style.configure(
            "TCombobox",
            font=self.ui_font,
            padding=(self._px(6), self._px(3)),
            fieldbackground=COLORS["field"],
            foreground=COLORS["text"],
        )
        style.configure("TCheckbutton", background=COLORS["panel"], foreground=COLORS["text"], font=self.ui_font)
        style.configure("TLabelframe", background=COLORS["panel"], foreground=COLORS["text"], bordercolor=COLORS["line"])
        style.configure("TLabelframe.Label", background=COLORS["panel"], foreground=COLORS["text"], font=self.ui_font_bold)
        style.configure("Zoom.TLabel", background=COLORS["bg"], foreground=COLORS["muted"], font=self.small_font)
        style.configure("HeaderMuted.TLabel", background=COLORS["bg"], foreground=COLORS["muted"], font=self.small_font)

    def _place_window(self) -> None:
        sw = self.winfo_screenwidth()
        sh = self.winfo_screenheight()
        width = min(max(self._px(1080), int(sw * 0.62)), sw - self._px(48))
        height = min(max(self._px(740), int(sh * 0.72)), sh - self._px(72))
        self.minsize(min(self._px(780), sw - 40), min(self._px(620), sh - 60))
        x = max(0, (sw - width) // 2)
        y = max(0, (sh - height) // 3)
        self.geometry(f"{width}x{height}+{x}+{y}")

    def _build(self) -> None:
        for child in self.winfo_children():
            child.destroy()

        outer = ttk.Frame(self, padding=(self._px(14), self._px(12)))
        outer.pack(fill=tk.BOTH, expand=True)

        header = ttk.Frame(outer)
        header.pack(fill=tk.X, pady=(0, self._px(10)))
        ttk.Label(header, text=APP_TITLE, style="Title.TLabel").pack(side=tk.LEFT)
        ttk.Label(header, text=APP_VERSION, style="HeaderMuted.TLabel").pack(side=tk.LEFT, padx=(self._px(8), 0), pady=(self._px(4), 0))
        zoom_bar = ttk.Frame(header)
        zoom_bar.pack(side=tk.RIGHT)
        ttk.Button(zoom_bar, text="关于", style="Compact.TButton", command=self._show_about).pack(side=tk.RIGHT)
        ttk.Button(zoom_bar, text="重置", style="Compact.TButton", command=lambda: self._set_zoom(1.0)).pack(
            side=tk.RIGHT, padx=(0, self._px(8))
        )
        ttk.Button(zoom_bar, text="+", style="Compact.TButton", width=2, command=lambda: self._change_zoom(ZOOM_STEP)).pack(
            side=tk.RIGHT, padx=(self._px(4), self._px(8))
        )
        self.zoom_label = ttk.Label(zoom_bar, text=self._zoom_text(), style="Zoom.TLabel")
        self.zoom_label.pack(side=tk.RIGHT)
        ttk.Button(zoom_bar, text="−", style="Compact.TButton", width=2, command=lambda: self._change_zoom(-ZOOM_STEP)).pack(
            side=tk.RIGHT, padx=(0, self._px(4))
        )

        body = ttk.Frame(outer)
        body.pack(fill=tk.BOTH, expand=True)

        self.sidebar = tk.Frame(body, bg=COLORS["sidebar"], highlightbackground=COLORS["line"], highlightthickness=1)
        self.sidebar.pack(side=tk.LEFT, fill=tk.Y, padx=(0, self._px(10)))
        tk.Label(
            self.sidebar,
            text="功能",
            bg=COLORS["sidebar"],
            fg=COLORS["muted"],
            font=self.small_font,
            anchor="w",
        ).pack(fill=tk.X, padx=self._px(12), pady=(self._px(12), self._px(6)))
        self.nav_buttons = {}
        for group, items in FUNCTION_GROUPS:
            tk.Label(
                self.sidebar,
                text=group,
                bg=COLORS["sidebar"],
                fg=COLORS["muted"],
                font=self.small_font,
                anchor="w",
            ).pack(fill=tk.X, padx=self._px(12), pady=(self._px(8), self._px(2)))
            for key, label in items:
                btn = tk.Button(
                    self.sidebar,
                    text=label,
                    anchor="w",
                    relief=tk.FLAT,
                    bd=0,
                    highlightthickness=0,
                    padx=self._px(12),
                    pady=self._px(5),
                    font=self.ui_font,
                    cursor="hand2",
                    command=lambda k=key: self._choose_func(k),
                )
                btn.pack(fill=tk.X, padx=self._px(6), pady=self._px(1))
                self.nav_buttons[key] = btn
        self.sidebar.configure(width=self._px(176))
        self.sidebar.pack_propagate(False)

        right = tk.Frame(body, bg=COLORS["panel"], highlightbackground=COLORS["line"], highlightthickness=1)
        right.pack(side=tk.LEFT, fill=tk.BOTH, expand=True)
        panel = ttk.Frame(right, style="Panel.TFrame", padding=(self._px(16), self._px(14)))
        panel.pack(fill=tk.BOTH, expand=True)

        self.hint = ttk.Label(panel, text="", style="Muted.TLabel", wraplength=self._px(640), justify=tk.LEFT)
        self.hint.pack(anchor=tk.W, fill=tk.X, pady=(0, self._px(10)))

        form = ttk.Frame(panel, style="Panel.TFrame")
        form.pack(fill=tk.X)
        form.columnconfigure(1, weight=1)
        self.input_row = self._path_row(form, 0, "输入", self.input_path, self._browse_input)
        self.output_row = self._path_row(form, 1, "输出", self.output_path, self._browse_output)

        self.opt = ttk.Frame(panel, style="Panel.TFrame")
        self.opt.pack(fill=tk.X, pady=(self._px(8), self._px(4)))

        self.pages_row = ttk.Frame(self.opt, style="Panel.TFrame")
        ttk.Label(self.pages_row, text="页码", style="Panel.TLabel").pack(side=tk.LEFT)
        ttk.Entry(self.pages_row, textvariable=self.pages, width=16).pack(side=tk.LEFT, padx=self._px(8))
        ttk.Label(self.pages_row, text="空着就是全部，例如 2, 3-5", style="Muted.TLabel").pack(side=tk.LEFT)

        self.dpi_row = ttk.Frame(self.opt, style="Panel.TFrame")
        ttk.Label(self.dpi_row, text="DPI", style="Panel.TLabel").pack(side=tk.LEFT)
        ttk.Entry(self.dpi_row, textvariable=self.dpi, width=6).pack(side=tk.LEFT, padx=self._px(8))

        self.angle_row = ttk.Frame(self.opt, style="Panel.TFrame")
        ttk.Label(self.angle_row, text="角度", style="Panel.TLabel").pack(side=tk.LEFT)
        ttk.Combobox(
            self.angle_row,
            textvariable=self.angle,
            values=("90", "180", "270"),
            width=5,
            state="readonly",
        ).pack(side=tk.LEFT, padx=self._px(8))
        ttk.Label(self.angle_row, text="顺时针", style="Muted.TLabel").pack(side=tk.LEFT)

        self.bookmark_row = ttk.Checkbutton(
            self.opt, text="按文件名加书签", variable=self.bookmark, style="TCheckbutton"
        )

        self.paper_row = ttk.Frame(self.opt, style="Panel.TFrame")
        ttk.Label(self.paper_row, text="纸张", style="Panel.TLabel").pack(side=tk.LEFT)
        ttk.Combobox(
            self.paper_row,
            textvariable=self.paper,
            values=PAPER_CHOICES,
            width=8,
            state="readonly",
        ).pack(side=tk.LEFT, padx=self._px(8))

        self.orient_row = ttk.Frame(self.opt, style="Panel.TFrame")
        ttk.Label(self.orient_row, text="方向", style="Panel.TLabel").pack(side=tk.LEFT)
        ttk.Combobox(
            self.orient_row,
            textvariable=self.orientation,
            values=tuple(label for _key, label in ORIENT_LABELS),
            width=6,
            state="readonly",
        ).pack(side=tk.LEFT, padx=self._px(8))

        self.poppler_box = ttk.LabelFrame(panel, text="需要 Poppler", padding=self._px(10))
        self.poppler_text = tk.Text(
            self.poppler_box,
            height=7,
            wrap=tk.WORD,
            font=self.small_font,
            bg=COLORS["log_bg"],
            fg=COLORS["text"],
            relief=tk.FLAT,
            padx=self._px(8),
            pady=self._px(8),
        )
        self.poppler_text.pack(fill=tk.BOTH, expand=True)
        self.poppler_text.insert("1.0", pdf_ops.poppler_help_text())
        self.poppler_text.configure(state=tk.DISABLED)
        links = ttk.Frame(self.poppler_box, style="Panel.TFrame")
        links.pack(fill=tk.X, pady=(self._px(8), 0))
        ttk.Button(links, text="打开官网", style="Compact.TButton", command=lambda: webbrowser.open(pdf_ops.POPPLER_HOME)).pack(side=tk.LEFT)
        ttk.Button(links, text="Windows 下载", style="Compact.TButton", command=lambda: webbrowser.open(pdf_ops.POPPLER_WINDOWS)).pack(
            side=tk.LEFT, padx=self._px(6)
        )
        ttk.Button(links, text="源码下载", style="Compact.TButton", command=lambda: webbrowser.open(pdf_ops.POPPLER_RELEASES)).pack(side=tk.LEFT)

        self.btns = ttk.Frame(panel, style="Panel.TFrame")
        self.btns.pack(fill=tk.X, pady=(self._px(8), self._px(10)))
        self.start_btn = ttk.Button(self.btns, text="开始", style="Accent.TButton", command=self._start)
        self.start_btn.pack(side=tk.LEFT)
        ttk.Button(self.btns, text="打开输出位置", command=self._open_output).pack(side=tk.LEFT, padx=self._px(8))
        ttk.Checkbutton(
            self.btns,
            text="完成后弹出提示",
            variable=self.popup_on_done,
            style="TCheckbutton",
            command=self._save_popup_pref,
        ).pack(side=tk.LEFT, padx=(self._px(8), 0))

        ttk.Label(panel, text="进度", style="Muted.TLabel").pack(anchor=tk.W)
        log_wrap = tk.Frame(panel, bg=COLORS["line"])
        log_wrap.pack(fill=tk.BOTH, expand=True, pady=(self._px(4), 0))
        self.log = tk.Text(
            log_wrap,
            height=10,
            wrap=tk.WORD,
            font=self.log_font,
            bg=COLORS["log_bg"],
            fg=COLORS["text"],
            relief=tk.FLAT,
            padx=self._px(10),
            pady=self._px(8),
            insertbackground=COLORS["text"],
        )
        self.log.pack(fill=tk.BOTH, expand=True, padx=1, pady=1)
        if self._log_cache:
            self.log.insert("1.0", self._log_cache)

        foot = ttk.Frame(panel, style="Panel.TFrame")
        foot.pack(fill=tk.X, pady=(self._px(8), 0))
        ttk.Label(foot, text=LICENSE_NAME, style="Muted.TLabel").pack(side=tk.LEFT)
        source = tk.Label(
            foot,
            text="源代码",
            bg=COLORS["panel"],
            fg=COLORS["accent"],
            font=self.small_font,
            cursor="hand2",
        )
        source.pack(side=tk.RIGHT)
        source.bind("<Button-1>", lambda _e: webbrowser.open(REPO_URL))

        self._paint_nav()
        if self.busy:
            self.start_btn.configure(state=tk.DISABLED)
        self._enable_drop()

    def _path_row(self, parent, row, label, variable, command):
        ttk.Label(parent, text=label, style="Panel.TLabel").grid(
            row=row, column=0, sticky="w", padx=(0, self._px(10)), pady=self._px(4)
        )
        entry = ttk.Entry(parent, textvariable=variable)
        entry.grid(row=row, column=1, sticky="ew", pady=self._px(4))
        ttk.Button(parent, text="选择", style="Compact.TButton", command=command).grid(
            row=row, column=2, sticky="e", padx=(self._px(8), 0), pady=self._px(4)
        )
        return entry

    def _zoom_text(self) -> str:
        return f"{int(round(self.ui_scale * 100))}%"

    def _choose_func(self, key: str) -> None:
        previous = self.func.get()
        self.func.set(key)
        if key == "imagepdf" and previous != "imagepdf":
            self.orientation.set("竖版")
        elif key == "papersize" and previous != "papersize":
            self.orientation.set("自动")
        self._refresh_fields()

    def _paint_nav(self) -> None:
        current = self.func.get()
        for key, btn in self.nav_buttons.items():
            active = key == current
            btn.configure(
                bg=COLORS["nav_active"] if active else COLORS["sidebar"],
                fg=COLORS["accent"] if active else COLORS["text"],
                activebackground=COLORS["nav"],
                activeforeground=COLORS["text"],
                font=self.ui_font_bold if active else self.ui_font,
            )

    def _change_zoom(self, delta: float) -> None:
        self._set_zoom(round(self.user_zoom + delta, 2))

    def _set_zoom(self, zoom: float) -> None:
        zoom = min(ZOOM_MAX, max(ZOOM_MIN, zoom))
        if abs(zoom - self.user_zoom) < 0.001 and hasattr(self, "log"):
            return
        if hasattr(self, "log"):
            self._log_cache = self.log.get("1.0", "end-1c")
        self.user_zoom = zoom
        save_user_zoom(zoom)
        self._apply_metrics()
        self._place_window()
        self._build()
        self._refresh_fields()

    def _on_ctrl_wheel(self, event) -> None:
        if event.delta > 0:
            self._change_zoom(ZOOM_STEP)
        elif event.delta < 0:
            self._change_zoom(-ZOOM_STEP)

    def _on_resize(self, event) -> None:
        if event.widget is not self:
            return
        if self._resize_job:
            self.after_cancel(self._resize_job)
        self._resize_job = self.after(40, self._update_wrap)

    def _update_wrap(self) -> None:
        self._resize_job = None
        if not hasattr(self, "hint"):
            return
        wrap = max(self._px(240), self.winfo_width() - self._px(300))
        self.hint.configure(wraplength=wrap)

    def _refresh_fields(self) -> None:
        kind = self.func.get()
        drag = " 也可以把文件或文件夹拖进窗口。" if _DND else ""
        hints = {
            "merge": "选一个放着 PDF 的文件夹，输出一个合并后的 PDF。" + drag,
            "split": "选 PDF 文件或文件夹，拆成单页 PDF。" + drag,
            "extract": "选 PDF 文件或文件夹，按页码抽出新的 PDF。页码空着就是全部。" + drag,
            "rotate": "选 PDF 文件或文件夹，按顺时针旋转。" + drag,
            "img2pdf": "选一个放着 png/jpg 的文件夹，合成一个 PDF。不会改原图。" + drag,
            "pdf2img": "选 PDF 文件或文件夹，按页导出 JPG。需要 Poppler。" + drag,
            "imagepdf": "把文字 PDF 按页做成图片版 PDF，适合打印时字体容易乱的情况。需要 Poppler。" + drag,
            "papersize": "把每一页缩放并居中到指定纸张，保留原来的文字和线条。" + drag,
            "even": "奇数页的 PDF 在末尾补一页空白，方便双面打印。不改原文件。" + drag,
        }
        self.hint.configure(text=hints[kind])
        for row in (self.pages_row, self.dpi_row, self.angle_row, self.bookmark_row, self.paper_row, self.orient_row):
            row.pack_forget()
        if kind == "merge":
            self.bookmark_row.pack(anchor=tk.W)
        elif kind == "rotate":
            self.angle_row.pack(anchor=tk.W)
        elif kind == "pdf2img":
            self.pages_row.pack(fill=tk.X, pady=self._px(3))
            self.dpi_row.pack(fill=tk.X, pady=self._px(3))
        elif kind == "extract":
            self.pages_row.pack(fill=tk.X, pady=self._px(3))
        elif kind == "imagepdf":
            self.dpi_row.pack(fill=tk.X, pady=self._px(3))
            self.paper_row.pack(fill=tk.X, pady=self._px(3))
            self.orient_row.pack(fill=tk.X, pady=self._px(3))
        elif kind == "papersize":
            self.paper_row.pack(fill=tk.X, pady=self._px(3))
            self.orient_row.pack(fill=tk.X, pady=self._px(3))
        self._paint_nav()
        self._refresh_poppler()
        self._update_wrap()

    def _orient_key(self) -> str:
        label = self.orientation.get()
        for key, text in ORIENT_LABELS:
            if text == label:
                return key
        return "auto"

    def _refresh_poppler(self) -> None:
        if self.func.get() in POPPLER_FUNCS and not pdf_ops.find_pdftoppm():
            self.poppler_box.pack(fill=tk.BOTH, expand=False, pady=self._px(8), before=self.btns)
        else:
            self.poppler_box.pack_forget()

    def _show_about(self) -> None:
        win = tk.Toplevel(self)
        win.title("关于")
        win.transient(self)
        win.resizable(False, False)
        win.configure(bg=COLORS["panel"])
        box = ttk.Frame(win, style="Panel.TFrame", padding=self._px(18))
        box.pack(fill=tk.BOTH, expand=True)
        ttk.Label(box, text=APP_TITLE, style="AboutTitle.TLabel").pack(anchor=tk.W)
        ttk.Label(box, text=f"版本 {APP_VERSION}", style="Muted.TLabel").pack(anchor=tk.W, pady=(self._px(4), 0))
        ttk.Label(box, text=f"Copyright (C) 2026 {APP_AUTHOR}", style="Muted.TLabel").pack(
            anchor=tk.W, pady=(self._px(2), self._px(12))
        )
        ttk.Label(box, text="来源", style="Panel.TLabel").pack(anchor=tk.W)
        self._about_link(box, REPO_URL, REPO_URL)
        ttk.Label(box, text=f"目录  {REPO_DIR}", style="Muted.TLabel").pack(anchor=tk.W, pady=(self._px(2), self._px(8)))
        self._about_link(box, "下载页面", RELEASES_URL)
        ttk.Label(box, text="协议", style="Panel.TLabel").pack(anchor=tk.W, pady=(self._px(10), 0))
        ttk.Label(
            box,
            text="本程序按 GNU 通用公共许可证第 3 版发布。可以自由使用、修改和再发布，再发布时要保留同样的协议，并提供源代码。",
            style="Panel.TLabel",
            wraplength=self._px(460),
            justify=tk.LEFT,
        ).pack(anchor=tk.W, pady=(self._px(4), self._px(4)))
        self._about_link(box, LICENSE_NAME, LICENSE_URL)
        ttk.Label(
            box,
            text="合并、拆页、抽取选页、旋转、图片互转、转图片版 PDF、统一纸张、补成偶数页。",
            style="Panel.TLabel",
            wraplength=self._px(460),
            justify=tk.LEFT,
        ).pack(anchor=tk.W, pady=(self._px(12), 0))
        drag = "可以把文件或文件夹拖进窗口，当作输入。" if _DND else "拖拽组件这次没有装上，先用「选择」。"
        ttk.Label(box, text=drag, style="Muted.TLabel", wraplength=self._px(460), justify=tk.LEFT).pack(
            anchor=tk.W, pady=(self._px(6), self._px(14))
        )
        row = ttk.Frame(box, style="Panel.TFrame")
        row.pack(anchor=tk.E)
        ttk.Button(row, text="打开仓库", style="Compact.TButton", command=lambda: webbrowser.open(REPO_URL)).pack(side=tk.LEFT)
        ttk.Button(row, text="查看协议", style="Compact.TButton", command=self._open_license).pack(
            side=tk.LEFT, padx=(self._px(8), 0)
        )
        ttk.Button(row, text="关闭", style="Compact.TButton", command=win.destroy).pack(side=tk.LEFT, padx=(self._px(8), 0))
        win.update_idletasks()
        x = self.winfo_rootx() + max(0, (self.winfo_width() - win.winfo_width()) // 2)
        y = self.winfo_rooty() + max(0, (self.winfo_height() - win.winfo_height()) // 3)
        win.geometry(f"+{x}+{y}")
        win.grab_set()
        win.focus_set()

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
        link.pack(anchor=tk.W, pady=(self._px(2), 0))
        link.bind("<Button-1>", lambda _e: webbrowser.open(url))

    def _open_license(self) -> None:
        path = find_license_file()
        if path is not None:
            if sys.platform.startswith("win"):
                os.startfile(path)  # type: ignore[attr-defined]
            elif sys.platform == "darwin":
                subprocess.Popen(["open", str(path)])
            else:
                subprocess.Popen(["xdg-open", str(path)], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            return
        webbrowser.open(LICENSE_URL)

    def _enable_drop(self) -> None:
        if not _DND:
            return
        widgets = []

        def walk(widget) -> None:
            widgets.append(widget)
            for child in widget.winfo_children():
                walk(child)

        walk(self)
        for widget in widgets:
            try:
                widget.drop_target_register(DND_FILES)
                widget.dnd_bind("<<Drop>>", self._on_drop)
            except Exception:
                continue

    def _split_drop(self, data: str) -> list[str]:
        from urllib.parse import unquote, urlparse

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
            if text and os.path.exists(text):
                found.append(os.path.abspath(text))
        return found

    def _choose_dropped(self, paths: list[str]) -> str:
        if not paths:
            return ""
        kind = self.func.get()
        if len(paths) == 1:
            path = paths[0]
            if kind in PDF_OUTPUT and os.path.isfile(path):
                return os.path.dirname(path)
            return path
        parent = os.path.commonpath(paths)
        if os.path.isfile(parent):
            parent = os.path.dirname(parent)
        return parent

    def _on_drop(self, event) -> None:
        if self.busy:
            return
        paths = self._split_drop(getattr(event, "data", "") or "")
        chosen = self._choose_dropped(paths)
        if not chosen:
            return
        self.input_path.set(chosen)
        if not self.output_path.get().strip():
            self._guess_output(chosen)
        self._append("已拖入：" + chosen)

    def _browse_input(self) -> None:
        kind = self.func.get()
        if kind in PDF_OUTPUT:
            path = filedialog.askdirectory(title="选择输入文件夹")
        elif kind in FILE_OR_DIR:
            path = filedialog.askopenfilename(
                title="选择 PDF，取消后再选文件夹",
                filetypes=[("PDF", "*.pdf"), ("全部", "*.*")],
            )
            if not path:
                path = filedialog.askdirectory(title="选择输入文件夹")
        else:
            path = filedialog.askdirectory(title="选择输入文件夹")
        if path:
            self.input_path.set(path)
            if not self.output_path.get():
                self._guess_output(path)

    def _browse_output(self) -> None:
        kind = self.func.get()
        src = self.input_path.get().strip()
        save_pdf = kind in PDF_OUTPUT or (kind in MAYBE_PDF_OUTPUT and os.path.isfile(src))
        if save_pdf:
            path = filedialog.asksaveasfilename(
                title="保存 PDF",
                defaultextension=".pdf",
                filetypes=[("PDF", "*.pdf")],
            )
        else:
            path = filedialog.askdirectory(title="选择输出文件夹")
        if path:
            self.output_path.set(path)

    def _guess_output(self, src: str) -> None:
        kind = self.func.get()
        base = src if os.path.isdir(src) else os.path.dirname(src)
        if kind == "merge":
            self.output_path.set(os.path.join(base, "merged.pdf"))
        elif kind == "img2pdf":
            self.output_path.set(os.path.join(base, "images.pdf"))
        elif kind == "split":
            self.output_path.set(os.path.join(base, "split_pages"))
        elif kind == "rotate":
            self.output_path.set(os.path.join(base, "rotated"))
        elif kind == "pdf2img":
            self.output_path.set(os.path.join(base, "pdf_images"))
        elif kind == "extract":
            if os.path.isfile(src):
                stem = os.path.splitext(os.path.basename(src))[0]
                self.output_path.set(os.path.join(base, f"{stem}_selected.pdf"))
            else:
                self.output_path.set(os.path.join(base, "selected_pages"))
        elif kind == "imagepdf":
            if os.path.isfile(src):
                stem = os.path.splitext(os.path.basename(src))[0]
                self.output_path.set(os.path.join(base, f"{stem}_image.pdf"))
            else:
                self.output_path.set(os.path.join(base, "image_pdfs"))
        elif kind == "papersize":
            self.output_path.set(os.path.join(base, "sized_pdfs"))
        elif kind == "even":
            self.output_path.set(os.path.join(base, "even_pages"))

    def _append(self, text: str) -> None:
        self.log.insert(tk.END, text + "\n")
        self.log.see(tk.END)
        self._log_cache = self.log.get("1.0", "end-1c")

    def _start(self) -> None:
        if self.busy:
            return
        src = self.input_path.get().strip()
        dst = self.output_path.get().strip()
        if not src or not dst:
            messagebox.showwarning(APP_TITLE, "先选输入和输出。")
            return
        if self.func.get() in POPPLER_FUNCS and not pdf_ops.find_pdftoppm():
            self._refresh_poppler()
            messagebox.showerror(APP_TITLE, pdf_ops.poppler_help_text())
            return
        options = {
            "bookmark": self.bookmark.get(),
            "angle": self.angle.get(),
            "pages": self.pages.get().strip(),
            "dpi": self.dpi.get().strip() or "300",
            "paper": self.paper.get().strip() or "A4",
            "orientation": self._orient_key(),
        }
        self.busy = True
        self.start_btn.configure(state=tk.DISABLED)
        self._append("开始处理…")
        threading.Thread(
            target=self._run,
            args=(self.func.get(), src, dst, options),
            daemon=True,
        ).start()

    def _run(self, kind: str, src: str, dst: str, options: dict) -> None:
        def progress(message: str) -> None:
            self.after(0, self._append, message)

        try:
            if kind == "merge":
                pdf_ops.merge_pdfs(src, dst, add_bookmark=options["bookmark"], progress=progress)
            elif kind == "split":
                pdf_ops.split_pdfs(src, dst, progress=progress)
            elif kind == "rotate":
                pdf_ops.rotate_pdfs(src, int(options["angle"]), output_dir=dst, progress=progress)
            elif kind == "img2pdf":
                pdf_ops.images_to_pdf(src, dst, progress=progress)
            elif kind == "pdf2img":
                pages = options["pages"] or None
                dpi = int(options["dpi"])
                pdf_ops.pdf_to_images(src, dst, pages=pages, dpi=dpi, progress=progress)
            elif kind == "extract":
                pdf_ops.extract_pages_pdf(src, dst, pages=options["pages"] or None, progress=progress)
            elif kind == "imagepdf":
                pdf_ops.pdfs_to_image_pdfs(
                    src,
                    dst,
                    dpi=int(options["dpi"]),
                    paper=options["paper"],
                    orientation=options["orientation"],
                    progress=progress,
                )
            elif kind == "papersize":
                pdf_ops.resize_pdfs(
                    src,
                    dst,
                    paper=options["paper"],
                    orientation=options["orientation"],
                    progress=progress,
                )
            elif kind == "even":
                pdf_ops.make_even_pdfs(src, dst, progress=progress)
            self.after(0, self._done, True, "处理完成。")
        except Exception as exc:
            detail = "".join(traceback.format_exception_only(type(exc), exc)).strip()
            self.after(0, self._done, False, detail)

    def _done(self, ok: bool, message: str) -> None:
        self.busy = False
        self.start_btn.configure(state=tk.NORMAL)
        self._append(message)
        if ok:
            if self.popup_on_done.get():
                messagebox.showinfo(APP_TITLE, message)
        else:
            messagebox.showerror(APP_TITLE, message)

    def _save_popup_pref(self) -> None:
        save_gui_config(popup_on_done=bool(self.popup_on_done.get()))

    def _open_output(self) -> None:
        path = self.output_path.get().strip()
        if not path:
            return
        target = path if os.path.isdir(path) else os.path.dirname(path) or path
        if sys.platform.startswith("win"):
            os.startfile(target)  # type: ignore[attr-defined]
        elif sys.platform == "darwin":
            subprocess.Popen(["open", target])
        else:
            subprocess.Popen(["xdg-open", target], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def main() -> None:
    app = PdfGui()
    app.mainloop()


if __name__ == "__main__":
    main()
