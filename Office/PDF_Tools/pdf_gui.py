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
import shutil
import subprocess
import sys
import threading
import traceback
import webbrowser
from pathlib import Path

APP_TITLE = "PDF 工具"
APP_VERSION = "1.4.8"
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
    ("cryptography", "cryptography"),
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
    ("安全", (
        ("password", "加密解密"),
    )),
    ("OFD", (
        ("ofd2pdf", "OFD 转 PDF"),
        ("pdf2ofd", "PDF 转 OFD"),
        ("ofd2img", "OFD 转图片"),
        ("ofd2txt", "提取文字"),
        ("ofd2docx", "OFD 转 Word"),
    )),
)
FUNCTIONS = tuple(item for _group, items in FUNCTION_GROUPS for item in items)
PDF_OUTPUT = ("merge", "img2pdf")
MANY_OUTPUT = ("split", "pdf2img", "ofd2img")
POPPLER_FUNCS = ("pdf2img", "imagepdf")
OFD_FUNCS = ("ofd2pdf", "pdf2ofd", "ofd2img", "ofd2txt", "ofd2docx")
FILE_TYPES = {
    "img2pdf": [("图片", "*.png *.jpg *.jpeg"), ("全部", "*.*")],
    "ofd2pdf": [("OFD", "*.ofd"), ("全部", "*.*")],
    "ofd2img": [("OFD", "*.ofd"), ("全部", "*.*")],
    "ofd2txt": [("OFD", "*.ofd"), ("全部", "*.*")],
    "ofd2docx": [("OFD", "*.ofd"), ("全部", "*.*")],
    "pdf2ofd": [("PDF", "*.pdf"), ("全部", "*.*")],
}
DEFAULT_FILE_TYPES = [("PDF", "*.pdf"), ("全部", "*.*")]
OUTPUT_EXTS = {
    "pdf2ofd": ".ofd",
    "ofd2txt": ".txt",
    "ofd2docx": ".docx",
}
PAPER_CHOICES = ("A4", "A3", "A5", "Letter", "Legal")
ORIENT_LABELS = (("auto", "自动"), ("portrait", "竖版"), ("landscape", "横版"))
ROTATE_LABELS = (("向左", 270), ("向右", 90), ("180°", 180))
PWD_ACTIONS = (("set", "设置密码"), ("remove", "取消密码"), ("change", "修改密码"))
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
    "tag_fg": "#2563eb",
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


def _drop_user_python_paths() -> None:
    blocked = (
        str(Path.home() / ".PythonVenv"),
        str(_user_deps_dir()),
    )
    sys.path[:] = [item for item in sys.path if item and not any(mark in item for mark in blocked)]


def _add_venv_site() -> None:
    """Office 的依赖装在 ~/.PythonVenv。系统 Python 重开窗口时也要能找到。打包程序只用自带依赖。"""
    if getattr(sys, "frozen", False):
        _drop_user_python_paths()
        return
    root = Path.home() / ".PythonVenv" / "lib"
    if root.is_dir():
        for site in sorted(root.glob("python*/site-packages")):
            _add_path(site)
    _add_path(_user_deps_dir())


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


def _pip_env(proxy: str = "") -> dict:
    env = os.environ.copy()
    env.setdefault("PIP_DISABLE_PIP_VERSION_CHECK", "1")
    for key in ("http_proxy", "https_proxy", "HTTP_PROXY", "HTTPS_PROXY", "all_proxy", "ALL_PROXY"):
        env.pop(key, None)
    chosen = (proxy or "").strip()
    if chosen:
        if chosen.isdigit():
            chosen = f"http://127.0.0.1:{chosen}"
        elif "://" not in chosen:
            chosen = "http://" + chosen
        env["http_proxy"] = chosen
        env["https_proxy"] = chosen
        env["HTTP_PROXY"] = chosen
        env["HTTPS_PROXY"] = chosen
    return env


def _pip_install_cmd(extra: list[str]) -> list[str]:
    py = _pip_python()
    cmd = [py, "-m", "pip", "install", "--upgrade"]
    if Path(py).resolve() == Path(sys.executable).resolve() and not (Path.home() / ".PythonVenv").exists():
        target = _user_deps_dir()
        target.mkdir(parents=True, exist_ok=True)
        cmd.extend(["--target", str(target)])
    cmd.extend(extra)
    return cmd


def install_runtime_packages(progress=None, proxy: str = "") -> None:
    if getattr(sys, "frozen", False):
        raise RuntimeError("打包后的程序已带上常用 Python 包。缺的包请重新打包，或改用 python pdf_gui.py。")
    missing = _missing_runtime_packages()
    if not missing:
        return
    req = HERE / "requirements.txt"
    extra = ["-r", str(req)] if req.is_file() else missing
    dest = str(_user_deps_dir()) if Path(_pip_python()).resolve() == Path(sys.executable).resolve() and not (Path.home() / ".PythonVenv").exists() else str(Path.home() / ".PythonVenv")
    if progress:
        progress("计划安装到：" + dest)
        progress("正在安装 Python 包：" + "、".join(missing))
    try:
        subprocess.check_call(_pip_install_cmd(extra), env=_pip_env(proxy))
    except (subprocess.SubprocessError, OSError) as exc:
        raise RuntimeError(f"安装 Python 包失败：{exc}") from exc
    _add_venv_site()


def install_runtime_from_path(path: str, progress=None, proxy: str = "") -> None:
    if getattr(sys, "frozen", False):
        raise RuntimeError("打包后的程序已带上常用 Python 包。缺的包请重新打包，或改用 python pdf_gui.py。")
    src = Path(path).expanduser().resolve()
    if not src.exists():
        raise RuntimeError(f"文件不存在：{src}")
    if src.is_dir():
        wheels = sorted(src.glob("*.whl"))
        if not wheels:
            raise RuntimeError("这个文件夹里没有 .whl。请选择下载好的 Python 包文件。")
        extra = [str(item) for item in wheels]
    elif src.name.lower().endswith((".whl", ".zip", ".tar.gz")):
        extra = [str(src)]
    else:
        raise RuntimeError("请选择 .whl 文件，或放着这些文件的文件夹。")
    if progress:
        progress(f"正在安装：{src.name}")
    try:
        subprocess.check_call(_pip_install_cmd(extra), env=_pip_env(proxy))
    except (subprocess.SubprocessError, OSError) as exc:
        raise RuntimeError(f"安装 Python 包失败：{exc}") from exc
    _add_venv_site()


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


def _image_pixels(image):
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
        import tkinter as tk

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
    import tkinter as tk

    png = app_resource("pdf_tools.png")
    ico = app_resource("pdf_tools.ico")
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
    import tkinter as tk

    png = app_resource("pdf_tools.png")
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


def _show_install_splash(message: str):
    import tkinter as tk

    splash = tk.Tk()
    splash.title(APP_TITLE)
    apply_app_icon(splash)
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
        dest = str(_user_deps_dir()) if Path(_pip_python()).resolve() == Path(sys.executable).resolve() and not (Path.home() / ".PythonVenv").exists() else str(Path.home() / ".PythonVenv")
        splash = _show_install_splash("第一次运行，正在安装依赖：\n" + "、".join(missing) + "\n计划安装到：" + dest)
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
    env = _pip_env()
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
    if getattr(sys, "frozen", False):
        return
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
    value = load_gui_config().get("popup_on_done", False)
    return bool(value)


def load_remember_files() -> bool:
    value = load_gui_config().get("remember_files", False)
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
import ofd_ops
import pdf_ops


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


def ask_open_files(parent, title: str, filetypes=None) -> tuple[str, ...]:
    chosen = _run_zenity(["--file-selection", "--multiple", "--separator=\n", f"--title={title}", *_zenity_filters(filetypes)])
    if chosen is not None:
        return tuple(line for line in chosen.splitlines() if line)
    return tuple(filedialog.askopenfilenames(parent=parent, title=title, filetypes=filetypes) or ())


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

CONFIG_PATH = Path(pdf_ops.user_config_dir()) / "gui.json"

if __name__ == "__main__":
    if "--cleanup" in sys.argv[1:]:
        raise SystemExit(pdf_ops.cleanup_cli("--yes" in sys.argv[1:]))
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
        apply_app_icon(self)
        self.busy = False
        self.user_zoom = load_user_zoom()
        self.system_dpi = read_system_dpi(self)
        self.font_family = pick_font_family(self)
        self._resize_job = None

        saved = load_gui_config()
        self.func = tk.StringVar(value=saved.get("func") or "merge")
        if self.func.get() not in dict(FUNCTIONS):
            self.func.set("merge")
        self.remember_files = tk.BooleanVar(value=load_remember_files())
        shown_input = ""
        saved_output = ""
        self.input_items = []
        if self.remember_files.get():
            self.input_items = [path for path in (saved.get("input_items") or []) if path and os.path.exists(path)]
            saved_input = saved.get("input_path") or ""
            if not self.input_items and saved_input and os.path.exists(saved_input):
                self.input_items = [saved_input]
            if len(self.input_items) == 1:
                shown_input = self.input_items[0]
            elif self.input_items:
                shown_input = f"{len(self.input_items)} 个文件：{os.path.basename(self.input_items[0])} 等"
            saved_output = saved.get("output_path") or ""
            if saved_output and not os.path.exists(saved_output) and not os.path.exists(os.path.dirname(saved_output) or ""):
                saved_output = ""
        self.input_path = tk.StringVar(value=shown_input)
        self.output_path = tk.StringVar(value=saved_output if saved_output and (os.path.exists(saved_output) or os.path.isdir(os.path.dirname(saved_output) or ".")) else "")
        self.input_path.trace_add("write", lambda *_: self._sync_path_box("input"))
        self.output_path.trace_add("write", lambda *_: self._sync_path_box("output"))
        self.pages = tk.StringVar()
        self.dpi = tk.StringVar(value="300")
        self.clarity_mode = tk.StringVar(value="DPI")
        self.pixel_w = tk.StringVar()
        self.pixel_h = tk.StringVar()
        self.pixel_long = tk.StringVar()
        self.max_render_dpi = tk.StringVar(value="2400")
        self.angle = tk.StringVar(value="向左")
        self.pwd_action = tk.StringVar(value="设置密码")
        self.pwd_current = tk.StringVar()
        self.pwd_new = tk.StringVar()
        self.pwd_confirm = tk.StringVar()
        self.pwd_show = tk.BooleanVar(value=False)
        self.paper = tk.StringVar(value="A4")
        self.orientation = tk.StringVar(value="自动")
        self.suffix = tk.StringVar()
        self.bookmark = tk.BooleanVar(value=False)
        self.recursive = tk.BooleanVar(value=bool(saved.get("recursive", False)))
        self.popup_on_done = tk.BooleanVar(value=load_popup_on_done())
        saved_proxy = str(saved.get("download_proxy") or "").strip()
        self.download_proxy = tk.StringVar(value=saved_proxy if pdf_ops.normalize_proxy(saved_proxy) else "")
        self._log_cache = ""
        self._skip_session_save = False
        self._cancel = threading.Event()
        self._last_outputs = []
        self._guessed_output = ""
        self._suffix_map = dict(pdf_ops.DEFAULT_SUFFIX)
        self._suffix_map.update(saved.get("suffixes") or {})

        self._apply_metrics()
        self._place_window()
        self._ui_ready = False
        self._build()
        self.bind("<Configure>", self._on_resize)
        self.bind_all("<Control-plus>", lambda e: self._change_zoom(ZOOM_STEP))
        self.bind_all("<Control-equal>", lambda e: self._change_zoom(ZOOM_STEP))
        self.bind_all("<Control-minus>", lambda e: self._change_zoom(-ZOOM_STEP))
        self.bind_all("<Control-0>", lambda e: self._set_zoom(1.0))
        self.bind_all("<Control-MouseWheel>", self._on_ctrl_wheel)
        self.bind_all("<Control-Button-4>", lambda e: self._change_zoom(ZOOM_STEP))
        self.bind_all("<Control-Button-5>", lambda e: self._change_zoom(-ZOOM_STEP))
        self.bind_all("<Control-Return>", lambda e: self._start())
        self.bind_all("<Control-o>", lambda e: self._browse_files())
        self.bind_all("<Control-O>", lambda e: self._browse_files())
        self.bind_all("<Control-Shift-O>", lambda e: self._browse_output())
        self.bind_all("<Control-Shift-o>", lambda e: self._browse_output())
        self.bind_all("<Control-e>", lambda e: self._open_output())
        self.bind_all("<Control-E>", lambda e: self._open_output())
        self.bind_all("<Escape>", lambda e: self._request_stop())
        for index in range(1, 10):
            self.bind_all(f"<Control-Key-{index}>", lambda e, i=index: self._choose_func_index(i))
        self.protocol("WM_DELETE_WINDOW", self._on_close)
        self._ui_ready = True
        self._refresh_fields()
        self._load_suffix_for_func()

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
        self.group_font = tkfont.Font(family=self.font_family, size=self._pt(10), weight="bold")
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
        style.configure("TRadiobutton", background=COLORS["panel"], foreground=COLORS["text"], font=self.ui_font)
        style.configure("TLabelframe", background=COLORS["panel"], foreground=COLORS["text"], bordercolor=COLORS["line"])
        style.configure("TLabelframe.Label", background=COLORS["panel"], foreground=COLORS["text"], font=self.ui_font_bold)
        style.configure("Zoom.TLabel", background=COLORS["bg"], foreground=COLORS["muted"], font=self.small_font)
        style.configure("HeaderMuted.TLabel", background=COLORS["bg"], foreground=COLORS["muted"], font=self.small_font)
        style.configure("TProgressbar", troughcolor=COLORS["line"], background=COLORS["accent"], thickness=self._px(10))

    def _apply_minsize(self) -> None:
        sw = self.winfo_screenwidth()
        sh = self.winfo_screenheight()
        self.minsize(min(self._px(640), sw - 40), min(self._px(420), sh - 60))

    def _place_window(self) -> None:
        sw = self.winfo_screenwidth()
        sh = self.winfo_screenheight()
        width = min(max(self._px(1080), int(sw * 0.62)), sw - self._px(48))
        height = min(max(self._px(780), int(sh * 0.72)), sh - self._px(72))
        self._apply_minsize()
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
        icon = load_header_icon(self, self._px(22))
        if icon is not None:
            tk.Label(header, image=icon, bg=COLORS["bg"]).pack(side=tk.LEFT, padx=(0, self._px(8)))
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

        self.sidebar = tk.Frame(body, bg=COLORS["sidebar"], highlightthickness=0)
        self.sidebar.pack(side=tk.LEFT, fill=tk.Y, padx=(0, self._px(12)))
        self.sidebar.configure(width=self._px(208))
        self.sidebar.pack_propagate(False)
        self.nav_canvas = tk.Canvas(self.sidebar, bg=COLORS["sidebar"], highlightthickness=0, bd=0)
        self.nav_scroll = ttk.Scrollbar(self.sidebar, orient=tk.VERTICAL, command=self.nav_canvas.yview)
        self.nav_canvas.configure(yscrollcommand=self._on_nav_scrollset)
        self.nav_scroll.pack(side=tk.RIGHT, fill=tk.Y)
        self.nav_canvas.pack(side=tk.LEFT, fill=tk.BOTH, expand=True)
        nav_inner = tk.Frame(self.nav_canvas, bg=COLORS["sidebar"])
        self.nav_inner = nav_inner
        self.nav_window = self.nav_canvas.create_window((0, 0), window=nav_inner, anchor="nw")
        nav_inner.bind("<Configure>", lambda _e: self.nav_canvas.configure(scrollregion=self.nav_canvas.bbox("all")))
        self.nav_canvas.bind("<Configure>", lambda e: self.nav_canvas.itemconfigure(self.nav_window, width=e.width))
        self._bind_nav_scroll(self.nav_canvas)
        self._bind_nav_scroll(nav_inner)
        self._bind_nav_scroll(self.nav_scroll)
        self.nav_buttons = {}
        self.nav_marks = {}
        for group_index, (group, items) in enumerate(FUNCTION_GROUPS):
            head = tk.Frame(nav_inner, bg=COLORS["sidebar"])
            head.pack(fill=tk.X, padx=self._px(8), pady=(self._px(14 if group_index else 12), self._px(4)))
            head_label = tk.Label(
                head,
                text=group,
                bg=COLORS["sidebar"],
                fg=COLORS["tag_fg"],
                font=self.group_font,
                anchor="w",
                cursor="arrow",
            )
            head_label.pack(fill=tk.X, padx=self._px(13), pady=0)
            self._bind_nav_scroll(head)
            self._bind_nav_scroll(head_label)
            for key, label in items:
                row = tk.Frame(nav_inner, bg=COLORS["sidebar"])
                row.pack(fill=tk.X, padx=(self._px(20), self._px(8)), pady=self._px(1))
                mark = tk.Frame(row, bg=COLORS["sidebar"], width=self._px(3))
                mark.pack(side=tk.LEFT, fill=tk.Y)
                btn = tk.Button(
                    row,
                    text=label,
                    anchor="w",
                    relief=tk.FLAT,
                    bd=0,
                    highlightthickness=0,
                    takefocus=0,
                    padx=self._px(10),
                    pady=self._px(6),
                    font=self.ui_font,
                    cursor="hand2",
                    bg=COLORS["sidebar"],
                    fg=COLORS["text"],
                    activebackground=COLORS["nav"],
                    activeforeground=COLORS["text"],
                    command=lambda k=key: self._choose_func(k),
                )
                btn.pack(side=tk.LEFT, fill=tk.X, expand=True)
                btn.bind("<Enter>", lambda _e, k=key: self._hover_nav(k, True))
                btn.bind("<Leave>", lambda _e, k=key: self._hover_nav(k, False))
                self._bind_nav_scroll(row)
                self._bind_nav_scroll(btn)
                self.nav_buttons[key] = btn
                self.nav_marks[key] = (row, mark)

        right = tk.Frame(body, bg=COLORS["panel"], highlightbackground=COLORS["line"], highlightthickness=1)
        right.pack(side=tk.LEFT, fill=tk.BOTH, expand=True)
        self.panel_canvas = tk.Canvas(right, bg=COLORS["panel"], highlightthickness=0, bd=0)
        self.panel_scroll = ttk.Scrollbar(right, orient=tk.VERTICAL, command=self.panel_canvas.yview)
        self.panel_canvas.configure(yscrollcommand=self._on_panel_scrollset)
        self.panel_canvas.pack(side=tk.LEFT, fill=tk.BOTH, expand=True)
        panel = ttk.Frame(self.panel_canvas, style="Panel.TFrame", padding=(self._px(16), self._px(14)))
        self.panel = panel
        self.panel_window = self.panel_canvas.create_window((0, 0), window=panel, anchor="nw")
        panel.bind("<Configure>", self._on_panel_configure)
        self.panel_canvas.bind("<Configure>", self._on_panel_canvas_configure)
        self._bind_panel_scroll(self.panel_canvas)
        self._bind_panel_scroll(panel)

        self.hint = ttk.Label(panel, text="", style="Muted.TLabel", wraplength=self._px(640), justify=tk.LEFT)
        self.hint.pack(anchor=tk.W, fill=tk.X, pady=(0, self._px(10)))

        form = ttk.Frame(panel, style="Panel.TFrame")
        form.pack(fill=tk.X)
        form.columnconfigure(1, weight=1)
        self.input_row = self._path_row(form, 0, "输入", self.input_path, self._browse_files, extra=self._browse_folder)
        self.output_row = self._path_row(form, 1, "输出", self.output_path, self._browse_output)

        self.opt = ttk.Frame(panel, style="Panel.TFrame")
        self.opt.pack(fill=tk.X, pady=(self._px(8), self._px(4)))

        common = ttk.Frame(self.opt, style="Panel.TFrame")
        common.pack(fill=tk.X, pady=self._px(2))
        ttk.Checkbutton(common, text="包含子目录", variable=self.recursive, style="TCheckbutton").pack(side=tk.LEFT)
        ttk.Checkbutton(
            common,
            text="记住上次的文件",
            variable=self.remember_files,
            style="TCheckbutton",
            command=self._save_remember_pref,
        ).pack(side=tk.LEFT, padx=(self._px(12), 0))
        ttk.Label(common, text="后缀", style="Panel.TLabel").pack(side=tk.LEFT, padx=(self._px(12), 0))
        ttk.Entry(common, textvariable=self.suffix, width=14).pack(side=tk.LEFT, padx=self._px(8))
        self.suffix.trace_add("write", lambda *_: self._on_suffix_changed())
        ttk.Label(common, text="可改，会记住", style="Muted.TLabel").pack(side=tk.LEFT)

        self.order_box = ttk.Frame(self.opt, style="Panel.TFrame")
        self.order_label = ttk.Label(self.order_box, text="已选文件，选中后可删除", style="Panel.TLabel")
        self.order_label.pack(anchor=tk.W)
        order_row = ttk.Frame(self.order_box, style="Panel.TFrame")
        order_row.pack(fill=tk.X)
        self.order_list = tk.Listbox(
            order_row,
            height=6,
            font=self.small_font,
            activestyle="dotbox",
            exportselection=False,
            selectmode=tk.EXTENDED,
        )
        self.order_list.pack(side=tk.LEFT, fill=tk.BOTH, expand=True)
        order_scroll = ttk.Scrollbar(order_row, orient=tk.VERTICAL, command=self.order_list.yview)
        order_scroll.pack(side=tk.LEFT, fill=tk.Y)
        self.order_list.configure(yscrollcommand=order_scroll.set)
        self._bind_order_scroll(self.order_list)
        self._bind_order_drag(self.order_list)
        self.order_list.bind("<Delete>", lambda _e: self._remove_selected())
        self.order_list.bind("<BackSpace>", lambda _e: self._remove_selected())
        self._order_drag_from = None
        order_btns = ttk.Frame(order_row, style="Panel.TFrame")
        order_btns.pack(side=tk.LEFT, padx=(self._px(8), 0))
        self.order_up_btn = ttk.Button(order_btns, text="上移", style="Compact.TButton", command=lambda: self._move_order(-1))
        self.order_down_btn = ttk.Button(order_btns, text="下移", style="Compact.TButton", command=lambda: self._move_order(1))
        self.order_up_btn.pack(fill=tk.X)
        self.order_down_btn.pack(fill=tk.X, pady=(self._px(4), 0))
        self.order_del_btn = ttk.Button(order_btns, text="删除", style="Compact.TButton", command=self._remove_selected)
        self.order_del_btn.pack(fill=tk.X, pady=(self._px(4), 0))
        ttk.Button(order_btns, text="清空", style="Compact.TButton", command=self._clear_inputs).pack(fill=tk.X, pady=(self._px(4), 0))

        self.pages_row = ttk.Frame(self.opt, style="Panel.TFrame")
        ttk.Label(self.pages_row, text="页码", style="Panel.TLabel").pack(side=tk.LEFT)
        ttk.Entry(self.pages_row, textvariable=self.pages, width=16).pack(side=tk.LEFT, padx=self._px(8))
        ttk.Label(self.pages_row, text="空着就是全部，例如 2, 3-5", style="Muted.TLabel").pack(side=tk.LEFT)

        self.dpi_row = ttk.Frame(self.opt, style="Panel.TFrame")
        ttk.Label(self.dpi_row, text="清晰度", style="Panel.TLabel").pack(side=tk.LEFT)
        clarity = ttk.Combobox(
            self.dpi_row,
            textvariable=self.clarity_mode,
            values=("DPI", "像素"),
            width=5,
            state="readonly",
        )
        clarity.pack(side=tk.LEFT, padx=self._px(8))
        clarity.bind("<<ComboboxSelected>>", lambda _e: self._refresh_fields())
        ttk.Entry(self.dpi_row, textvariable=self.dpi, width=6).pack(side=tk.LEFT)
        ttk.Label(self.dpi_row, text="DPI，可到 2400", style="Muted.TLabel").pack(side=tk.LEFT, padx=self._px(8))

        self.pixel_row = ttk.Frame(self.opt, style="Panel.TFrame")
        ttk.Label(self.pixel_row, text="像素", style="Panel.TLabel").pack(side=tk.LEFT)
        ttk.Entry(self.pixel_row, textvariable=self.pixel_w, width=6).pack(side=tk.LEFT, padx=(self._px(8), 0))
        ttk.Label(self.pixel_row, text="宽", style="Muted.TLabel").pack(side=tk.LEFT, padx=(self._px(4), self._px(8)))
        ttk.Entry(self.pixel_row, textvariable=self.pixel_h, width=6).pack(side=tk.LEFT)
        ttk.Label(self.pixel_row, text="高", style="Muted.TLabel").pack(side=tk.LEFT, padx=(self._px(4), self._px(8)))
        ttk.Entry(self.pixel_row, textvariable=self.pixel_long, width=6).pack(side=tk.LEFT)
        ttk.Label(self.pixel_row, text="最长边，空着的一边按比例", style="Muted.TLabel").pack(side=tk.LEFT, padx=self._px(8))

        self.render_row = ttk.Frame(self.opt, style="Panel.TFrame")
        ttk.Label(self.render_row, text="渲染上限", style="Panel.TLabel").pack(side=tk.LEFT)
        ttk.Entry(self.render_row, textvariable=self.max_render_dpi, width=6).pack(side=tk.LEFT, padx=self._px(8))
        ttk.Label(self.render_row, text="DPI，防止小页放太大", style="Muted.TLabel").pack(side=tk.LEFT)

        self.angle_row = ttk.Frame(self.opt, style="Panel.TFrame")
        angle_label = ttk.Label(self.angle_row, text="旋转", style="Panel.TLabel")
        angle_label.pack(side=tk.LEFT)
        rotate_values = tuple(label for label, _degrees in ROTATE_LABELS)
        self._bind_choice_wheel(self.angle_row, self.angle, rotate_values)
        self._bind_choice_wheel(angle_label, self.angle, rotate_values)
        for label, _degrees in ROTATE_LABELS:
            radio = ttk.Radiobutton(
                self.angle_row,
                text=label,
                value=label,
                variable=self.angle,
                style="TRadiobutton",
            )
            radio.pack(side=tk.LEFT, padx=(self._px(8), 0))
            self._bind_choice_wheel(radio, self.angle, rotate_values)

        self.bookmark_row = ttk.Checkbutton(
            self.opt, text="按文件名加书签", variable=self.bookmark, style="TCheckbutton"
        )

        self.pwd_action_row = ttk.Frame(self.opt, style="Panel.TFrame")
        pwd_action_label = ttk.Label(self.pwd_action_row, text="操作", style="Panel.TLabel")
        pwd_action_label.pack(side=tk.LEFT)
        pwd_values = tuple(label for _key, label in PWD_ACTIONS)
        self._bind_choice_wheel(self.pwd_action_row, self.pwd_action, pwd_values)
        self._bind_choice_wheel(pwd_action_label, self.pwd_action, pwd_values)
        for _key, label in PWD_ACTIONS:
            radio = ttk.Radiobutton(
                self.pwd_action_row,
                text=label,
                value=label,
                variable=self.pwd_action,
                style="TRadiobutton",
                command=self._on_pwd_action,
            )
            radio.pack(side=tk.LEFT, padx=(self._px(8), 0))
            self._bind_choice_wheel(radio, self.pwd_action, pwd_values)
        self.pwd_action.trace_add("write", lambda *_: self._on_pwd_action())

        self.pwd_current_row = ttk.Frame(self.opt, style="Panel.TFrame")
        ttk.Label(self.pwd_current_row, text="当前密码", style="Panel.TLabel").pack(side=tk.LEFT)
        self.pwd_current_entry = ttk.Entry(self.pwd_current_row, textvariable=self.pwd_current, width=18, show="*")
        self.pwd_current_entry.pack(side=tk.LEFT, padx=self._px(8))

        self.pwd_new_row = ttk.Frame(self.opt, style="Panel.TFrame")
        ttk.Label(self.pwd_new_row, text="新密码", style="Panel.TLabel").pack(side=tk.LEFT)
        self.pwd_new_entry = ttk.Entry(self.pwd_new_row, textvariable=self.pwd_new, width=18, show="*")
        self.pwd_new_entry.pack(side=tk.LEFT, padx=self._px(8))
        ttk.Label(self.pwd_new_row, text="再输一次", style="Panel.TLabel").pack(side=tk.LEFT)
        self.pwd_confirm_entry = ttk.Entry(self.pwd_new_row, textvariable=self.pwd_confirm, width=18, show="*")
        self.pwd_confirm_entry.pack(side=tk.LEFT, padx=self._px(8))

        self.pwd_show_row = ttk.Checkbutton(
            self.opt,
            text="显示密码",
            variable=self.pwd_show,
            style="TCheckbutton",
            command=self._toggle_pwd_show,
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
        self.orient_combo = ttk.Combobox(
            self.orient_row,
            textvariable=self.orientation,
            values=tuple(label for _key, label in ORIENT_LABELS),
            width=6,
            state="readonly",
        )
        self.orient_combo.pack(side=tk.LEFT, padx=self._px(8))
        self._bind_choice_wheel(self.orient_combo, self.orientation, tuple(label for _key, label in ORIENT_LABELS))

        self.poppler_box = ttk.LabelFrame(panel, text="需要 Poppler", padding=self._px(10))
        self.poppler_text = self._help_text(self.poppler_box, pdf_ops.poppler_help_text())
        links = ttk.Frame(self.poppler_box, style="Panel.TFrame")
        links.pack(fill=tk.X, pady=(self._px(8), 0))
        self.poppler_download_btn = ttk.Button(links, text="下载 Poppler", style="Compact.TButton", command=self._download_poppler)
        self.poppler_download_btn.pack(side=tk.LEFT)
        if sys.platform.startswith("win"):
            ttk.Button(links, text="Windows 下载页", style="Compact.TButton", command=lambda: webbrowser.open(pdf_ops.POPPLER_WINDOWS)).pack(
                side=tk.LEFT, padx=self._px(6)
            )
        else:
            ttk.Button(links, text="打开官网", style="Compact.TButton", command=lambda: webbrowser.open(pdf_ops.POPPLER_HOME)).pack(
                side=tk.LEFT, padx=self._px(6)
            )
        ttk.Button(links, text="选择本地文件", style="Compact.TButton", command=lambda: self._install_local_dep("poppler")).pack(
            side=tk.LEFT, padx=self._px(6)
        )
        ttk.Button(links, text="打开放置目录", style="Compact.TButton", command=lambda: self._open_dep_dir(pdf_ops.user_poppler_dir())).pack(
            side=tk.LEFT, padx=self._px(6)
        )
        ttk.Button(links, text="源码下载", style="Compact.TButton", command=lambda: webbrowser.open(pdf_ops.POPPLER_RELEASES)).pack(side=tk.LEFT)

        self.ofd_box = ttk.LabelFrame(panel, text="需要 ofd-converter", padding=self._px(10))
        self.ofd_text = self._help_text(self.ofd_box, ofd_ops.converter_help_text())
        ofd_links = ttk.Frame(self.ofd_box, style="Panel.TFrame")
        ofd_links.pack(fill=tk.X, pady=(self._px(8), 0))
        self.ofd_download_btn = ttk.Button(ofd_links, text="下载转换器", style="Compact.TButton", command=self._download_ofd_converter)
        self.ofd_download_btn.pack(side=tk.LEFT)
        ttk.Button(ofd_links, text="选择本地文件", style="Compact.TButton", command=lambda: self._install_local_dep("ofd")).pack(
            side=tk.LEFT, padx=self._px(6)
        )
        ttk.Button(ofd_links, text="打开发布页", style="Compact.TButton", command=lambda: webbrowser.open(ofd_ops.CONVERTER_RELEASES)).pack(
            side=tk.LEFT, padx=self._px(6)
        )
        ttk.Button(ofd_links, text="打开放置目录", style="Compact.TButton", command=lambda: self._open_dep_dir(ofd_ops.user_converter_dir())).pack(
            side=tk.LEFT, padx=self._px(6)
        )
        ttk.Button(ofd_links, text="打开项目页", style="Compact.TButton", command=lambda: webbrowser.open(ofd_ops.CONVERTER_HOME)).pack(side=tk.LEFT)

        self.btns = ttk.Frame(panel, style="Panel.TFrame")
        self.btns.pack(fill=tk.X, pady=(self._px(8), self._px(10)))
        self.start_btn = ttk.Button(self.btns, text="开始", style="Accent.TButton", command=self._start)
        self.start_btn.pack(side=tk.LEFT)
        self.stop_btn = ttk.Button(self.btns, text="停止", command=self._request_stop)
        self.stop_btn.pack(side=tk.LEFT, padx=self._px(8))
        self.stop_btn.configure(state=tk.DISABLED)
        ttk.Button(self.btns, text="打开输出位置", command=self._open_output).pack(side=tk.LEFT, padx=self._px(8))
        ttk.Button(self.btns, text="打开生成文件", command=self._open_result).pack(side=tk.LEFT)
        ttk.Checkbutton(
            self.btns,
            text="完成后弹出提示",
            variable=self.popup_on_done,
            style="TCheckbutton",
            command=self._save_popup_pref,
        ).pack(side=tk.LEFT, padx=(self._px(8), 0))

        prog = ttk.Frame(panel, style="Panel.TFrame")
        prog.pack(fill=tk.X, pady=(0, self._px(4)))
        ttk.Label(prog, text="进度", style="Muted.TLabel").pack(side=tk.LEFT)
        self.progress = ttk.Progressbar(prog, mode="determinate", maximum=100)
        self.progress.pack(side=tk.LEFT, fill=tk.X, expand=True, padx=self._px(8))
        self.progress_label = ttk.Label(prog, text="", style="Muted.TLabel")
        self.progress_label.pack(side=tk.LEFT)
        foot = ttk.Frame(panel, style="Panel.TFrame")
        foot.pack(side=tk.BOTTOM, fill=tk.X, pady=(self._px(8), 0))
        self.shortcut_hint = ttk.Label(
            panel,
            text="快捷键：Ctrl+Enter 开始，Ctrl+O 选文件，Ctrl+Shift+O 选输出，Ctrl+E 打开输出位置，Delete 删除选中文件，Ctrl+1 到 Ctrl+9 切换前 9 个功能，Esc 停止",
            style="Muted.TLabel",
            wraplength=self._px(640),
            justify=tk.LEFT,
        )
        self.shortcut_hint.pack(side=tk.BOTTOM, fill=tk.X, pady=(self._px(8), 0))

        log_wrap = tk.Frame(panel, bg=COLORS["line"])
        log_wrap.pack(fill=tk.BOTH, expand=True, pady=(self._px(4), 0))
        self.log = tk.Text(
            log_wrap,
            height=6,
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
            self.stop_btn.configure(state=tk.NORMAL)
        self._enable_drop()
        self._refresh_order()

    def _path_row(self, parent, row, label, variable, command, extra=None):
        ttk.Label(parent, text=label, style="Panel.TLabel").grid(
            row=row, column=0, sticky="w", padx=(0, self._px(10)), pady=self._px(4)
        )
        box = tk.Text(
            parent,
            height=1,
            wrap=tk.CHAR,
            font=self.ui_font,
            bg=COLORS["field"],
            fg=COLORS["text"],
            relief=tk.FLAT,
            highlightthickness=1,
            highlightbackground=COLORS["line"],
            highlightcolor=COLORS["accent"],
            padx=self._px(8),
            pady=self._px(4),
            insertbackground=COLORS["text"],
            undo=True,
        )
        box.grid(row=row, column=1, sticky="ew", pady=self._px(4))
        box.insert("1.0", variable.get())
        box.edit_modified(False)
        self._bind_path_box(box, variable)
        if variable is self.input_path:
            self.input_row = box
        else:
            self.output_row = box
        btns = ttk.Frame(parent, style="Panel.TFrame")
        btns.grid(row=row, column=2, sticky="ne", padx=(self._px(8), 0), pady=self._px(4))
        ttk.Button(btns, text="选文件", style="Compact.TButton", command=command).pack(side=tk.LEFT)
        if extra:
            ttk.Button(btns, text="选文件夹", style="Compact.TButton", command=extra).pack(side=tk.LEFT, padx=(self._px(6), 0))
        if variable is self.input_path:
            ttk.Button(btns, text="清空", style="Compact.TButton", command=self._clear_inputs).pack(side=tk.LEFT, padx=(self._px(6), 0))
        self.after_idle(lambda b=box: self._fit_path_box(b))
        return box

    def _on_nav_scrollset(self, first, last) -> None:
        self.nav_scroll.set(first, last)
        if float(first) <= 0.0 and float(last) >= 1.0:
            self.nav_scroll.state(["disabled"])
        else:
            self.nav_scroll.state(["!disabled"])

    def _bind_nav_scroll(self, widget) -> None:
        widget.bind("<MouseWheel>", self._on_nav_scroll)
        widget.bind("<Button-4>", self._on_nav_scroll)
        widget.bind("<Button-5>", self._on_nav_scroll)

    def _on_nav_scroll(self, event):
        if getattr(event, "num", None) == 4 or getattr(event, "delta", 0) > 0:
            self.nav_canvas.yview_scroll(-1, "units")
        elif getattr(event, "num", None) == 5 or getattr(event, "delta", 0) < 0:
            self.nav_canvas.yview_scroll(1, "units")
        return "break"

    def _bind_hscroll(self, widget) -> None:
        widget.bind("<MouseWheel>", self._on_hscroll)
        widget.bind("<Shift-MouseWheel>", self._on_hscroll)
        widget.bind("<Button-4>", self._on_hscroll)
        widget.bind("<Button-5>", self._on_hscroll)

    def _on_hscroll(self, event):
        widget = event.widget
        if getattr(event, "num", None) == 4 or getattr(event, "delta", 0) > 0:
            widget.xview_scroll(-4, "units")
        elif getattr(event, "num", None) == 5 or getattr(event, "delta", 0) < 0:
            widget.xview_scroll(4, "units")
        return "break"

    def _bind_order_scroll(self, widget) -> None:
        widget.bind("<MouseWheel>", self._on_order_vscroll)
        widget.bind("<Button-4>", self._on_order_vscroll)
        widget.bind("<Button-5>", self._on_order_vscroll)
        widget.bind("<Shift-MouseWheel>", self._on_hscroll)
        widget.bind("<Shift-Button-4>", self._on_hscroll)
        widget.bind("<Shift-Button-5>", self._on_hscroll)

    def _on_order_vscroll(self, event):
        widget = event.widget
        if getattr(event, "num", None) == 4 or getattr(event, "delta", 0) > 0:
            widget.yview_scroll(-1, "units")
        elif getattr(event, "num", None) == 5 or getattr(event, "delta", 0) < 0:
            widget.yview_scroll(1, "units")
        return "break"

    def _bind_order_drag(self, widget) -> None:
        widget.bind("<ButtonPress-1>", self._on_order_press)
        widget.bind("<B1-Motion>", self._on_order_drag)
        widget.bind("<ButtonRelease-1>", self._on_order_release)

    def _on_order_press(self, event) -> None:
        self._order_drag_from = self.order_list.nearest(event.y)

    def _on_order_drag(self, event):
        if self.func.get() != "merge" or self._order_drag_from is None:
            return
        if event.y < 0:
            self.order_list.yview_scroll(-1, "units")
        elif event.y > self.order_list.winfo_height():
            self.order_list.yview_scroll(1, "units")
        target = self.order_list.nearest(event.y)
        if target == self._order_drag_from or not (0 <= target < len(self.input_items)):
            return
        self._reorder_item(self._order_drag_from, target)
        self._order_drag_from = target
        return "break"

    def _on_order_release(self, _event=None) -> None:
        self._order_drag_from = None

    def _reorder_item(self, source: int, target: int) -> None:
        if source == target or not (0 <= source < len(self.input_items) and 0 <= target < len(self.input_items)):
            return
        item = self.input_items.pop(source)
        self.input_items.insert(target, item)
        self._refresh_order()
        self.order_list.selection_clear(0, tk.END)
        self.order_list.selection_set(target)
        self.order_list.activate(target)
        self.order_list.see(target)

    def _bind_choice_wheel(self, widget, variable, values) -> None:
        def on_wheel(event):
            if not values:
                return "break"
            current = variable.get()
            try:
                index = values.index(current)
            except ValueError:
                index = 0
            if getattr(event, "num", None) == 4 or getattr(event, "delta", 0) > 0:
                index = max(0, index - 1)
            elif getattr(event, "num", None) == 5 or getattr(event, "delta", 0) < 0:
                index = min(len(values) - 1, index + 1)
            variable.set(values[index])
            return "break"

        widget.bind("<MouseWheel>", on_wheel)
        widget.bind("<Button-4>", on_wheel)
        widget.bind("<Button-5>", on_wheel)

    def _bind_path_box(self, box, variable) -> None:
        def on_modified(_event=None) -> None:
            if not box.edit_modified():
                return
            text = box.get("1.0", "end-1c").replace("\n", "")
            box.edit_modified(False)
            if variable.get() != text:
                variable.set(text)
            self._fit_path_box(box)

        def on_return(_event=None):
            return "break"

        def on_wheel(event):
            first, last = box.yview()
            if first <= 0.0 and last >= 1.0:
                return
            if getattr(event, "num", None) == 4 or getattr(event, "delta", 0) > 0:
                box.yview_scroll(-1, "units")
            elif getattr(event, "num", None) == 5 or getattr(event, "delta", 0) < 0:
                box.yview_scroll(1, "units")
            return "break"

        box.bind("<<Modified>>", on_modified)
        box.bind("<Return>", on_return)
        box.bind("<KP_Enter>", on_return)
        box.bind("<MouseWheel>", on_wheel)
        box.bind("<Button-4>", on_wheel)
        box.bind("<Button-5>", on_wheel)
        box.bind("<Configure>", lambda _e: self._schedule_fit_path_box(box))

    def _schedule_fit_path_box(self, box) -> None:
        self.after_idle(lambda b=box: self._fit_path_box(b))
        self.after(40, lambda b=box: self._fit_path_box(b))

    def _count_path_lines(self, box) -> int:
        box.update_idletasks()
        current = max(1, _tk_int(box.cget("height"), 1))
        first, last = box.yview()
        if last - first < 0.999:
            visible = max(last - first, 0.001)
            return max(1, int(round(current / visible)))
        lines = 0
        idx = "1.0"
        seen = set()
        while idx not in seen:
            seen.add(idx)
            if box.dlineinfo(idx) is None:
                break
            lines += 1
            nxt = box.index(f"{idx} + 1 displaylines")
            if nxt == idx:
                break
            idx = nxt
            if lines > 40:
                break
        return max(1, lines)

    def _fit_path_box(self, box) -> None:
        try:
            if not box.winfo_exists():
                return
            current = max(1, _tk_int(box.cget("height"), 1))
            wanted = max(1, min(4, self._count_path_lines(box)))
            if current != wanted:
                box.configure(height=wanted)
                box.update_idletasks()
                wanted = max(1, min(4, self._count_path_lines(box)))
                if _tk_int(box.cget("height"), 1) != wanted:
                    box.configure(height=wanted)
        except tk.TclError:
            pass

    def _sync_path_box(self, which: str) -> None:
        box = getattr(self, "input_row" if which == "input" else "output_row", None)
        variable = self.input_path if which == "input" else self.output_path
        if box is None:
            return
        try:
            if not box.winfo_exists():
                return
            current = box.get("1.0", "end-1c")
            value = variable.get()
            if current != value:
                box.delete("1.0", tk.END)
                box.insert("1.0", value)
                box.edit_modified(False)
            self._schedule_fit_path_box(box)
        except tk.TclError:
            pass

    def _reveal_paths(self) -> None:
        for box in (getattr(self, "input_row", None), getattr(self, "output_row", None)):
            if box is not None:
                self._fit_path_box(box)

    def _zoom_text(self) -> str:
        return f"{int(round(self.ui_scale * 100))}%"

    def _choose_func(self, key: str) -> None:
        previous = self.func.get()
        self._store_suffix()
        self.func.set(key)
        if key == "imagepdf" and previous != "imagepdf":
            self.orientation.set("竖版")
        elif key == "papersize" and previous != "papersize":
            self.orientation.set("自动")
        self._load_suffix_for_func()
        self._refresh_fields()
        if self.input_items:
            self._guess_output(self.input_items[0] if len(self.input_items) == 1 else self._input_base())

    def _choose_func_index(self, index: int) -> None:
        if 1 <= index <= len(FUNCTIONS):
            self._choose_func(FUNCTIONS[index - 1][0])

    def _store_suffix(self) -> None:
        kind = self.func.get()
        text = self.suffix.get().strip()
        if text:
            self._suffix_map[kind] = text

    def _load_suffix_for_func(self) -> None:
        kind = self.func.get()
        default = pdf_ops.DEFAULT_SUFFIX.get(kind, "")
        if kind == "papersize":
            default = f"_{self.paper.get() or 'A4'}"
        elif kind == "password":
            default = "_解密" if self._pwd_action_key() == "remove" else "_加密"
            current = self.suffix.get().strip()
            saved = (self._suffix_map.get(kind) or "").strip()
            if current in ("", "_加密", "_解密") and saved in ("", "_加密", "_解密"):
                self.suffix.set(default)
                return
            if current:
                return
        self.suffix.set(self._suffix_map.get(kind) or default)

    def _on_suffix_changed(self) -> None:
        if self.busy or not self.input_items:
            return
        current = self.output_path.get().strip()
        if current and current != self._guessed_output:
            return
        self._guess_output(self.input_items[0])

    def _input_base(self) -> str:
        if not self.input_items:
            text = self.input_path.get().strip()
            return text if os.path.isdir(text) else os.path.dirname(text)
        first = self.input_items[0]
        return first if os.path.isdir(first) else os.path.dirname(first)

    def _set_inputs(self, paths: list[str]) -> None:
        clean = []
        for path in paths:
            if path and os.path.exists(path):
                clean.append(os.path.abspath(path))
        self.input_items = clean
        self._sync_input_display()
        self._refresh_order()
        self._refresh_fields()
        if clean:
            self._guess_output(clean[0] if len(clean) == 1 else self._input_base())
        self._save_session()
        self.after_idle(self._reveal_paths)

    def _sync_input_display(self) -> None:
        clean = self.input_items
        if not clean:
            self.input_path.set("")
        elif len(clean) == 1:
            self.input_path.set(clean[0])
        else:
            self.input_path.set(f"{len(clean)} 个文件：{os.path.basename(clean[0])} 等")

    def _refresh_order(self) -> None:
        if not hasattr(self, "order_list"):
            return
        self.order_list.delete(0, tk.END)
        for path in self.input_items:
            self.order_list.insert(tk.END, os.path.basename(path) if os.path.isfile(path) else path)

    def _remove_selected(self) -> None:
        if self.busy or not hasattr(self, "order_list"):
            return
        selected = list(self.order_list.curselection())
        if not selected:
            return
        for index in reversed(selected):
            if 0 <= index < len(self.input_items):
                del self.input_items[index]
        self._sync_input_display()
        self._refresh_order()
        self._refresh_fields()
        if self.input_items:
            self._guess_output(self.input_items[0])
            next_index = min(selected[0], len(self.input_items) - 1)
            self.order_list.selection_set(next_index)
            self.order_list.activate(next_index)
        elif self.output_path.get().strip() == self._guessed_output:
            self.output_path.set("")
            self._guessed_output = ""
        self._save_session()
        self.after_idle(self._reveal_paths)
        self._append("已删除选中的文件。")

    def _clear_inputs(self) -> None:
        if self.busy:
            return
        if not self.input_items and not self.input_path.get().strip():
            return
        guessed = self.output_path.get().strip() == self._guessed_output
        self.input_items = []
        self._sync_input_display()
        self._refresh_order()
        self._refresh_fields()
        if guessed:
            self.output_path.set("")
            self._guessed_output = ""
        self._save_session()
        self.after_idle(self._reveal_paths)
        self._append("已清空输入。")

    def _move_order(self, delta: int) -> None:
        if self.func.get() != "merge" or len(self.input_items) < 2:
            return
        selected = self.order_list.curselection()
        if not selected:
            self.order_list.selection_set(0)
            selected = (0,)
        index = selected[0]
        target = index + delta
        if target < 0 or target >= len(self.input_items):
            return
        self.input_items[index], self.input_items[target] = self.input_items[target], self.input_items[index]
        self._refresh_order()
        self.order_list.selection_set(target)

    def _paint_nav(self) -> None:
        current = self.func.get()
        for key, btn in self.nav_buttons.items():
            active = key == current
            row, mark = self.nav_marks[key]
            bg = COLORS["nav_active"] if active else COLORS["sidebar"]
            row.configure(bg=bg)
            mark.configure(bg=COLORS["accent"] if active else bg)
            btn.configure(
                bg=bg,
                fg=COLORS["accent"] if active else COLORS["text"],
                activebackground=COLORS["nav_active"] if active else COLORS["nav"],
                activeforeground=COLORS["accent"] if active else COLORS["text"],
                font=self.ui_font_bold if active else self.ui_font,
            )

    def _hover_nav(self, key: str, entering: bool) -> None:
        if key == self.func.get():
            return
        row, mark = self.nav_marks[key]
        bg = COLORS["nav"] if entering else COLORS["sidebar"]
        row.configure(bg=bg)
        mark.configure(bg=bg)
        self.nav_buttons[key].configure(bg=bg)

    def _change_zoom(self, delta: float) -> None:
        self._set_zoom(round(self.user_zoom + delta, 2))

    def _set_zoom(self, zoom: float) -> None:
        zoom = min(ZOOM_MAX, max(ZOOM_MIN, zoom))
        if abs(zoom - self.user_zoom) < 0.001 and hasattr(self, "log"):
            return
        if hasattr(self, "log"):
            self._log_cache = self.log.get("1.0", "end-1c")
        geometry = self.geometry()
        self.user_zoom = zoom
        save_user_zoom(zoom)
        self._apply_metrics()
        self._apply_minsize()
        self._build()
        self.geometry(geometry)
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
        if hasattr(self, "shortcut_hint"):
            self.shortcut_hint.configure(wraplength=wrap)
        self._reveal_paths()

    def _refresh_fields(self) -> None:
        kind = self.func.get()
        drag = " 文件拖进窗口当作输入，拖到输出框当作输出。" if _DND else ""
        hints = {
            "merge": "可选多个 PDF 或一个文件夹，输出一个合并后的 PDF。多个文件可调整顺序。" + drag,
            "split": "选 PDF 文件或文件夹，拆成单页 PDF。" + drag,
            "extract": "选 PDF 文件或文件夹，按页码抽出新的 PDF。页码空着就是全部。" + drag,
            "rotate": "选 PDF 文件或文件夹，向左、向右或旋转 180°。" + drag,
            "img2pdf": "可选多张 png/jpg 或一个文件夹，合成一个 PDF。不会改原图。" + drag,
            "pdf2img": "选 PDF 文件或文件夹，按页导出 JPG。可按 DPI 或像素。需要 Poppler。" + drag,
            "imagepdf": "把文字 PDF 按页做成图片版 PDF。可按 DPI 或像素。需要 Poppler。" + drag,
            "papersize": "把每一页缩放并居中到指定纸张，保留原来的文字和线条。" + drag,
            "even": "奇数页的 PDF 在末尾补一页空白，方便双面打印。不改原文件。" + drag,
            "password": "给 PDF 设置打开密码、取消密码或修改密码。不改原文件。密码不会记住。" + drag,
            "ofd2pdf": "选 OFD 文件或文件夹，转成 PDF。需要 ofd-converter，缺了可以点下载。" + drag,
            "pdf2ofd": "选 PDF 文件或文件夹，转成 OFD。需要 ofd-converter，缺了可以点下载。" + drag,
            "ofd2img": "选 OFD 文件或文件夹，按页导出 PNG。可改 DPI。需要 ofd-converter。" + drag,
            "ofd2txt": "选 OFD 文件或文件夹，抽出文字。扫描件可能没有可提取文字。需要 ofd-converter。" + drag,
            "ofd2docx": "选 OFD 文件或文件夹，转成 Word。版式不保证完全可编辑。需要 ofd-converter。" + drag,
        }
        self.hint.configure(text=hints[kind])
        for row in (
            self.pages_row,
            self.dpi_row,
            self.pixel_row,
            self.render_row,
            self.angle_row,
            self.bookmark_row,
            self.paper_row,
            self.orient_row,
            self.pwd_action_row,
            self.pwd_current_row,
            self.pwd_new_row,
            self.pwd_show_row,
            self.order_box,
        ):
            row.pack_forget()
        if self.input_items:
            if kind == "merge":
                self.order_label.configure(text="已选文件，可拖动排序，选中后可删除")
                self.order_up_btn.pack(fill=tk.X, before=self.order_del_btn)
                self.order_down_btn.pack(fill=tk.X, pady=(self._px(4), 0), before=self.order_del_btn)
            else:
                self.order_label.configure(text="已选文件，选中后可删除")
                self.order_up_btn.pack_forget()
                self.order_down_btn.pack_forget()
            self.order_box.pack(fill=tk.X, pady=self._px(3))
        if kind == "merge":
            self.bookmark_row.pack(anchor=tk.W)
        elif kind == "rotate":
            self.angle_row.pack(anchor=tk.W)
        elif kind == "pdf2img":
            self.pages_row.pack(fill=tk.X, pady=self._px(3))
            self.dpi_row.pack(fill=tk.X, pady=self._px(3))
            if self.clarity_mode.get() == "像素":
                self.pixel_row.pack(fill=tk.X, pady=self._px(3))
        elif kind == "extract":
            self.pages_row.pack(fill=tk.X, pady=self._px(3))
        elif kind == "imagepdf":
            self.dpi_row.pack(fill=tk.X, pady=self._px(3))
            if self.clarity_mode.get() == "像素":
                self.pixel_row.pack(fill=tk.X, pady=self._px(3))
            self.render_row.pack(fill=tk.X, pady=self._px(3))
            self.paper_row.pack(fill=tk.X, pady=self._px(3))
            self.orient_row.pack(fill=tk.X, pady=self._px(3))
        elif kind == "papersize":
            self.paper_row.pack(fill=tk.X, pady=self._px(3))
            self.orient_row.pack(fill=tk.X, pady=self._px(3))
            self._load_suffix_for_func()
        elif kind == "ofd2img":
            self.dpi_row.pack(fill=tk.X, pady=self._px(3))
        elif kind == "password":
            self.pwd_action_row.pack(anchor=tk.W, pady=self._px(3))
            action = self._pwd_action_key()
            if action in ("remove", "change"):
                self.pwd_current_row.pack(fill=tk.X, pady=self._px(3))
            if action in ("set", "change"):
                self.pwd_new_row.pack(fill=tk.X, pady=self._px(3))
            self.pwd_show_row.pack(anchor=tk.W, pady=self._px(3))
            self._load_suffix_for_func()
        self._paint_nav()
        self._refresh_poppler()
        self._refresh_ofd()
        self._update_wrap()
        self.after_idle(self._reveal_paths)

    def _orient_key(self) -> str:
        label = self.orientation.get()
        for key, text in ORIENT_LABELS:
            if text == label:
                return key
        return "auto"

    def _rotate_degrees(self) -> int:
        label = self.angle.get()
        for text, degrees in ROTATE_LABELS:
            if text == label:
                return degrees
        return 270

    def _pwd_action_key(self) -> str:
        label = self.pwd_action.get()
        for key, text in PWD_ACTIONS:
            if text == label:
                return key
        return "set"

    def _on_pwd_action(self) -> None:
        if not getattr(self, "_ui_ready", False):
            return
        if self.func.get() != "password":
            return
        self._refresh_fields()
        if self.input_items:
            self._guess_output(self.input_items[0] if len(self.input_items) == 1 else self._input_base())

    def _toggle_pwd_show(self) -> None:
        shown = "" if self.pwd_show.get() else "*"
        for entry in (
            getattr(self, "pwd_current_entry", None),
            getattr(self, "pwd_new_entry", None),
            getattr(self, "pwd_confirm_entry", None),
        ):
            if entry is not None:
                entry.configure(show=shown)

    def _password_ready(self) -> None:
        action = self._pwd_action_key()
        if action in ("set", "change"):
            new = self.pwd_new.get()
            if new == "":
                raise ValueError("请填写新密码")
            if new != self.pwd_confirm.get():
                raise ValueError("两次密码不一样")

    def _help_text(self, parent, content: str) -> tk.Text:
        wrap = ttk.Frame(parent, style="Panel.TFrame")
        wrap.pack(fill=tk.BOTH, expand=True)
        box = tk.Text(
            wrap,
            height=8,
            wrap=tk.WORD,
            font=self.small_font,
            bg=COLORS["log_bg"],
            fg=COLORS["text"],
            relief=tk.FLAT,
            padx=self._px(8),
            pady=self._px(8),
        )
        scroll = ttk.Scrollbar(wrap, orient=tk.VERTICAL, command=box.yview)
        box.configure(yscrollcommand=scroll.set)
        box.pack(side=tk.LEFT, fill=tk.BOTH, expand=True)
        scroll.pack(side=tk.RIGHT, fill=tk.Y)
        box.insert("1.0", content)
        box.configure(state=tk.DISABLED)
        self._bind_help_scroll(box)
        return box

    def _on_panel_scrollset(self, first, last) -> None:
        if float(first) <= 0.0 and float(last) >= 1.0:
            self.panel_scroll.pack_forget()
        elif not self.panel_scroll.winfo_ismapped():
            self.panel_scroll.pack(side=tk.RIGHT, fill=tk.Y)
        self.panel_scroll.set(first, last)

    def _on_panel_configure(self, _event=None) -> None:
        self.panel_canvas.configure(scrollregion=self.panel_canvas.bbox("all"))
        self._fit_panel_window()

    def _on_panel_canvas_configure(self, event) -> None:
        self.panel_canvas.itemconfigure(self.panel_window, width=event.width)
        self._fit_panel_window()

    def _fit_panel_window(self) -> None:
        if not hasattr(self, "panel"):
            return
        canvas_h = max(1, self.panel_canvas.winfo_height())
        req_h = max(1, self.panel.winfo_reqheight())
        self.panel_canvas.itemconfigure(self.panel_window, height=max(canvas_h, req_h))
        self.panel_canvas.configure(scrollregion=self.panel_canvas.bbox("all"))

    def _bind_panel_scroll(self, widget) -> None:
        widget.bind("<MouseWheel>", self._on_panel_vscroll)
        widget.bind("<Button-4>", self._on_panel_vscroll)
        widget.bind("<Button-5>", self._on_panel_vscroll)

    def _on_panel_vscroll(self, event):
        first, last = self.panel_canvas.yview()
        if first <= 0.0 and last >= 1.0:
            return
        if getattr(event, "num", None) == 4 or getattr(event, "delta", 0) > 0:
            self.panel_canvas.yview_scroll(-1, "units")
        elif getattr(event, "num", None) == 5 or getattr(event, "delta", 0) < 0:
            self.panel_canvas.yview_scroll(1, "units")
        return "break"

    def _bind_help_scroll(self, box: tk.Text) -> None:
        def on_wheel(event):
            first, last = box.yview()
            if first <= 0.0 and last >= 1.0:
                return
            if getattr(event, "num", None) == 4 or getattr(event, "delta", 0) > 0:
                box.yview_scroll(-1, "units")
            elif getattr(event, "num", None) == 5 or getattr(event, "delta", 0) < 0:
                box.yview_scroll(1, "units")
            return "break"

        box.bind("<MouseWheel>", on_wheel)
        box.bind("<Button-4>", on_wheel)
        box.bind("<Button-5>", on_wheel)

    def _python_install_dest(self) -> str:
        if Path(_pip_python()).resolve() == Path(sys.executable).resolve() and not (Path.home() / ".PythonVenv").exists():
            return str(_user_deps_dir())
        return str(Path.home() / ".PythonVenv")

    def _install_plan_text(self) -> str:
        lines = ["计划安装到：", f"Python 包：{self._python_install_dest()}"]
        if sys.platform.startswith("linux") and pdf_ops.apt_package_available("poppler-utils"):
            lines.append("Poppler：先用 apt 装到系统；不成再放到 " + pdf_ops.user_poppler_dir())
        else:
            lines.append("Poppler：" + pdf_ops.user_poppler_dir())
        lines.append("OFD 转换器：" + ofd_ops.user_converter_path())
        return "\n".join(lines)

    def _proxy_row(self, parent) -> None:
        row = ttk.Frame(parent, style="Panel.TFrame")
        row.pack(fill=tk.X, pady=(self._px(8), 0))
        ttk.Label(row, text="代理（可选）", style="Muted.TLabel").pack(side=tk.LEFT)
        ttk.Entry(row, textvariable=self.download_proxy, width=22).pack(side=tk.LEFT, padx=self._px(8))
        ttk.Label(row, text="没有就空着", style="Muted.TLabel").pack(side=tk.LEFT)

    def _open_dep_dir(self, path: str) -> None:
        os.makedirs(path, exist_ok=True)
        self._open_path(path)

    def _current_proxy(self) -> str:
        value = self.download_proxy.get().strip()
        save_gui_config(download_proxy=value)
        return value

    def _refresh_poppler(self) -> None:
        if self.func.get() in POPPLER_FUNCS and not pdf_ops.find_pdftoppm():
            self.poppler_text.configure(state=tk.NORMAL)
            self.poppler_text.delete("1.0", tk.END)
            self.poppler_text.insert("1.0", pdf_ops.poppler_help_text())
            self.poppler_text.configure(state=tk.DISABLED)
            self.poppler_box.pack(fill=tk.BOTH, expand=False, pady=self._px(8), before=self.btns)
        else:
            self.poppler_box.pack_forget()

    def _refresh_ofd(self) -> None:
        if not hasattr(self, "ofd_box"):
            return
        if self.func.get() in OFD_FUNCS and not ofd_ops.find_converter():
            self.ofd_text.configure(state=tk.NORMAL)
            self.ofd_text.delete("1.0", tk.END)
            self.ofd_text.insert("1.0", ofd_ops.converter_help_text())
            self.ofd_text.configure(state=tk.DISABLED)
            self.ofd_box.pack(fill=tk.BOTH, expand=False, pady=self._px(8), before=self.btns)
        else:
            self.ofd_box.pack_forget()

    def _download_ofd_converter(self) -> None:
        if self.busy:
            return
        self.busy = True
        self.ofd_download_btn.configure(state=tk.DISABLED)
        self.start_btn.configure(state=tk.DISABLED)
        self._append("开始下载 ofd-converter…")
        proxy = self._current_proxy() or None

        def work() -> None:
            def progress(message: str, current=None, total=None) -> None:
                self.after(0, self._on_progress, message, current, total)

            try:
                path = ofd_ops.download_converter(progress=progress, proxy=proxy)
                self.after(0, self._ofd_download_done, True, f"转换器已就绪：{path}")
            except Exception as exc:
                self.after(0, self._ofd_download_done, False, str(exc))

        threading.Thread(target=work, daemon=True).start()

    def _ofd_download_done(self, ok: bool, message: str) -> None:
        self.busy = False
        self.ofd_download_btn.configure(state=tk.NORMAL)
        self.start_btn.configure(state=tk.NORMAL)
        self._append(message)
        self._refresh_ofd()
        if not ok:
            messagebox.showerror(APP_TITLE, message)

    def _download_poppler(self) -> None:
        if self.busy:
            return
        self.busy = True
        if self.poppler_download_btn is not None:
            self.poppler_download_btn.configure(state=tk.DISABLED)
        self.start_btn.configure(state=tk.DISABLED)
        self._append("开始下载 Poppler…")
        proxy = self._current_proxy() or None

        def work() -> None:
            def progress(message: str, current=None, total=None) -> None:
                self.after(0, self._on_progress, message, current, total)

            try:
                path = pdf_ops.download_poppler(progress=progress, proxy=proxy)
                self.after(0, self._poppler_download_done, True, f"Poppler 已就绪：{path}")
            except Exception as exc:
                self.after(0, self._poppler_download_done, False, str(exc))

        threading.Thread(target=work, daemon=True).start()

    def _poppler_download_done(self, ok: bool, message: str) -> None:
        self.busy = False
        if self.poppler_download_btn is not None:
            self.poppler_download_btn.configure(state=tk.NORMAL)
        self.start_btn.configure(state=tk.NORMAL)
        self._append(message)
        self._refresh_poppler()
        if not ok:
            messagebox.showerror(APP_TITLE, message)

    def _show_about(self) -> None:
        win = tk.Toplevel(self)
        win.title("关于")
        win.transient(self)
        win.resizable(True, True)
        win.configure(bg=COLORS["panel"])
        wrap = ttk.Frame(win, style="Panel.TFrame")
        wrap.pack(fill=tk.BOTH, expand=True)
        canvas = tk.Canvas(wrap, bg=COLORS["panel"], highlightthickness=0, bd=0)
        scroll = ttk.Scrollbar(wrap, orient=tk.VERTICAL, command=canvas.yview)
        canvas.configure(yscrollcommand=scroll.set)
        canvas.pack(side=tk.LEFT, fill=tk.BOTH, expand=True)
        box = ttk.Frame(canvas, style="Panel.TFrame", padding=self._px(18))
        box_window = canvas.create_window((0, 0), window=box, anchor="nw")

        def _sync_about(_event=None) -> None:
            canvas.configure(scrollregion=canvas.bbox("all"))
            canvas.itemconfigure(box_window, width=canvas.winfo_width())
            if box.winfo_reqheight() > canvas.winfo_height():
                if not scroll.winfo_ismapped():
                    scroll.pack(side=tk.RIGHT, fill=tk.Y)
            elif scroll.winfo_ismapped():
                scroll.pack_forget()

        def _about_wheel(event):
            if box.winfo_reqheight() <= canvas.winfo_height():
                return
            if getattr(event, "num", None) == 4 or getattr(event, "delta", 0) > 0:
                canvas.yview_scroll(-1, "units")
            elif getattr(event, "num", None) == 5 or getattr(event, "delta", 0) < 0:
                canvas.yview_scroll(1, "units")
            return "break"

        box.bind("<Configure>", _sync_about)
        canvas.bind("<Configure>", _sync_about)
        canvas.bind("<MouseWheel>", _about_wheel)
        canvas.bind("<Button-4>", _about_wheel)
        canvas.bind("<Button-5>", _about_wheel)
        box.bind("<MouseWheel>", _about_wheel)
        box.bind("<Button-4>", _about_wheel)
        box.bind("<Button-5>", _about_wheel)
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
            text="合并、拆页、抽取选页、旋转、图片互转、转图片版 PDF、统一纸张、补成偶数页、加密解密。OFD 可转 PDF、图片、文字、Word，PDF 也可转 OFD。",
            style="Panel.TLabel",
            wraplength=self._px(460),
            justify=tk.LEFT,
        ).pack(anchor=tk.W, pady=(self._px(12), 0))
        ttk.Label(
            box,
            text="快捷键：Ctrl+Enter 开始，Ctrl+O 选文件，Ctrl+Shift+O 选输出，Ctrl+E 打开输出位置，Delete 删除选中文件，Ctrl+1 到 Ctrl+9 切换前 9 个功能，Esc 停止，Ctrl+加/减/0 缩放。",
            style="Muted.TLabel",
            wraplength=self._px(460),
            justify=tk.LEFT,
        ).pack(anchor=tk.W, pady=(self._px(6), 0))
        drag = "文件或文件夹拖进窗口当作输入，拖到输出框当作输出。" if _DND else "拖拽组件这次没有装上，先用「选文件」。"
        ttk.Label(box, text=drag, style="Muted.TLabel", wraplength=self._px(460), justify=tk.LEFT).pack(
            anchor=tk.W, pady=(self._px(6), self._px(10))
        )
        ttk.Label(box, text="本机环境", style="Panel.TLabel").pack(anchor=tk.W, pady=(self._px(4), 0))
        ttk.Label(
            box,
            text="可以检查依赖是否齐全，查看本机留下的数据，不用时再清除。",
            style="Muted.TLabel",
            wraplength=self._px(460),
            justify=tk.LEFT,
        ).pack(anchor=tk.W, pady=(self._px(4), self._px(8)))
        tool_row = ttk.Frame(box, style="Panel.TFrame")
        tool_row.pack(anchor=tk.W, pady=(0, self._px(14)))
        ttk.Button(tool_row, text="检测依赖环境", style="Compact.TButton", command=self._check_dependencies).pack(side=tk.LEFT)
        ttk.Button(tool_row, text="安装依赖", style="Compact.TButton", command=self._open_dep_installer).pack(
            side=tk.LEFT, padx=(self._px(8), 0)
        )
        ttk.Button(tool_row, text="显示本机数据", style="Compact.TButton", command=self._show_local_data).pack(
            side=tk.LEFT, padx=(self._px(8), 0)
        )
        ttk.Button(tool_row, text="清除本机数据", style="Compact.TButton", command=self._cleanup_user_data).pack(
            side=tk.LEFT, padx=(self._px(8), 0)
        )
        row = ttk.Frame(box, style="Panel.TFrame")
        row.pack(anchor=tk.E)
        ttk.Button(row, text="打开仓库", style="Compact.TButton", command=lambda: webbrowser.open(REPO_URL)).pack(side=tk.LEFT)
        ttk.Button(row, text="查看协议", style="Compact.TButton", command=self._open_license).pack(
            side=tk.LEFT, padx=(self._px(8), 0)
        )
        ttk.Button(row, text="关闭", style="Compact.TButton", command=win.destroy).pack(side=tk.LEFT, padx=(self._px(8), 0))
        win.update_idletasks()
        width = max(box.winfo_reqwidth() + self._px(28), self._px(520))
        height = min(box.winfo_reqheight() + self._px(8), self.winfo_screenheight() - self._px(80))
        win.minsize(self._px(420), self._px(280))
        x = self.winfo_rootx() + max(0, (self.winfo_width() - width) // 2)
        y = max(self._px(24), self.winfo_rooty() + max(0, (self.winfo_height() - height) // 3))
        win.geometry(f"{width}x{height}+{x}+{y}")
        present_dialog(win, self)

    def _show_report(self, title: str, text: str) -> None:
        parent = dialog_parent(self)
        win = tk.Toplevel(parent)
        win.title(title)
        win.transient(parent)
        win.configure(bg=COLORS["panel"])
        box = ttk.Frame(win, style="Panel.TFrame", padding=self._px(16))
        box.pack(fill=tk.BOTH, expand=True)
        report = tk.Text(
            box,
            width=64,
            height=18,
            wrap=tk.WORD,
            font=self.small_font,
            bg=COLORS["log_bg"],
            fg=COLORS["text"],
            relief=tk.FLAT,
            padx=self._px(10),
            pady=self._px(8),
        )
        report.pack(fill=tk.BOTH, expand=True)
        report.insert("1.0", text)
        report.configure(state=tk.DISABLED)
        ttk.Button(box, text="关闭", style="Compact.TButton", command=win.destroy).pack(anchor=tk.E, pady=(self._px(10), 0))
        win.update_idletasks()
        width = max(win.winfo_reqwidth(), self._px(520))
        height = min(max(win.winfo_reqheight(), self._px(320)), self.winfo_screenheight() - self._px(80))
        x = self.winfo_rootx() + max(0, (self.winfo_width() - width) // 2)
        y = max(self._px(24), self.winfo_rooty() + self._px(40))
        win.geometry(f"{width}x{height}+{x}+{y}")
        present_dialog(win, parent)

    def _dependency_report(self) -> str:
        lines = ["依赖环境检测：", ""]
        lines.append("Python 包：")
        for module, package in RUNTIME_MODULES:
            try:
                __import__(module)
                lines.append(f"  已安装  {package}")
            except Exception:
                lines.append(f"  缺少    {package}")
        lines.append("")
        pdftoppm = pdf_ops.find_pdftoppm()
        if pdftoppm:
            lines.append(f"Poppler：已找到  {pdftoppm}")
        else:
            lines.append("Poppler：未找到 pdftoppm。PDF 转图片、转图片版 PDF 需要它。")
        converter = ofd_ops.find_converter()
        if converter:
            lines.append(f"OFD 转换器：已找到  {converter}")
        else:
            lines.append("OFD 转换器：未找到 ofd-converter。OFD 功能需要它。")
        lines.append("")
        lines.append(f"Python：{sys.executable}")
        lines.append(f"系统：{sys.platform}")
        return "\n".join(lines)

    def _check_dependencies(self) -> None:
        self._show_report("检测依赖环境", self._dependency_report())

    def _local_dep_hint(self, kind: str) -> tuple[str, str, str, list[tuple[str, str]], bool]:
        if kind == "python":
            return (
                "请选择已经下载好的 Python 包",
                "可以选 .whl 文件，或者放着这些 .whl 的文件夹。\n常见名字像 pypdf-*.whl、Pillow-*.whl。",
                "请选择 Python 包文件",
                [("Python 包", "*.whl *.zip *.tar.gz"), ("全部文件", "*.*")],
                True,
            )
        if kind == "poppler":
            if sys.platform.startswith("win"):
                detail = (
                    f"可以选压缩包 {pdf_ops.POPPLER_WINDOWS_ZIP}，\n"
                    "或者解压后的文件夹，或者里面的 pdftoppm.exe。"
                )
            else:
                detail = "可以选含有 pdftoppm 的压缩包或文件夹，或者 pdftoppm 程序本身。"
            return (
                "请选择已经下载好的 Poppler",
                detail,
                "请选择 Poppler 压缩包或 pdftoppm",
                [("压缩包或程序", "*.zip *.tar *.tar.gz *.tgz *.tar.xz *.deb *.exe"), ("全部文件", "*.*")],
                True,
            )
        try:
            asset = ofd_ops.detect_asset()
        except Exception:
            asset = "ofd-converter 压缩包"
        return (
            "请选择已经下载好的 ofd-converter",
            f"可以选压缩包 {asset}，\n或者解压后的文件夹，或者 {ofd_ops.converter_bin_name()} 程序本身。",
            "请选择 ofd-converter 压缩包或程序",
            [("压缩包或程序", "*.zip *.tar *.tar.gz *.tgz *.tar.xz *.exe"), ("全部文件", "*.*")],
            True,
        )

    def _pick_local_path(self, kind: str) -> str:
        heading, detail, file_title, filetypes, allow_dir = self._local_dep_hint(kind)
        parent = dialog_parent(self)
        win = tk.Toplevel(parent)
        win.title("选择本地文件")
        win.configure(bg=COLORS["panel"])
        box = ttk.Frame(win, style="Panel.TFrame", padding=self._px(16))
        box.pack(fill=tk.BOTH, expand=True)
        ttk.Label(box, text=heading, style="Panel.TLabel").pack(anchor=tk.W)
        ttk.Label(box, text=detail, style="Muted.TLabel", wraplength=self._px(420), justify=tk.LEFT).pack(
            anchor=tk.W, pady=(self._px(8), self._px(12))
        )
        chosen = {"path": ""}

        def pick_file() -> None:
            win.grab_release()
            chosen["path"] = with_dialog_parent(self, lambda owner: ask_open_file(owner, file_title, filetypes))
            win.destroy()

        def pick_dir() -> None:
            win.grab_release()
            chosen["path"] = with_dialog_parent(self, lambda owner: ask_directory(owner, "请选择解压后的文件夹"))
            win.destroy()

        row = ttk.Frame(box, style="Panel.TFrame")
        row.pack(anchor=tk.E)
        ttk.Button(row, text="选择文件", style="Accent.TButton", command=pick_file).pack(side=tk.LEFT)
        if allow_dir:
            ttk.Button(row, text="选择文件夹", style="Compact.TButton", command=pick_dir).pack(side=tk.LEFT, padx=(self._px(8), 0))
        ttk.Button(row, text="取消", style="Compact.TButton", command=win.destroy).pack(side=tk.LEFT, padx=(self._px(8), 0))
        win.update_idletasks()
        width = max(win.winfo_reqwidth(), self._px(460))
        height = max(win.winfo_reqheight(), self._px(180))
        x = parent.winfo_rootx() + max(0, (parent.winfo_width() - width) // 2)
        y = parent.winfo_rooty() + max(0, (parent.winfo_height() - height) // 3)
        win.geometry(f"{width}x{height}+{x}+{y}")
        present_dialog(win, parent)
        self.wait_window(win)
        return chosen["path"]

    def _dep_status_text(self, kind: str) -> str:
        if kind == "python":
            missing = _missing_runtime_packages()
            return "已齐" if not missing else "缺少 " + "、".join(missing)
        if kind == "poppler":
            found = pdf_ops.find_pdftoppm()
            return f"已找到  {found}" if found else "未找到"
        if kind == "ofd":
            found = ofd_ops.find_converter()
            return f"已找到  {found}" if found else "未找到"
        return ""

    def _open_dep_installer(self) -> None:
        parent = dialog_parent(self)
        win = tk.Toplevel(parent)
        win.title("安装依赖")
        win.transient(parent)
        win.configure(bg=COLORS["panel"])
        box = ttk.Frame(win, style="Panel.TFrame", padding=self._px(16))
        box.pack(fill=tk.BOTH, expand=True)
        ttk.Label(
            box,
            text="勾选要安装的项目。优先自动安装。Linux 上 apt 仓库有的会先用 apt，这时会要管理员密码。已经下载好的压缩包、程序或文件夹，可以选本地文件，窗口会装到指定目录。",
            style="Panel.TLabel",
            wraplength=self._px(520),
            justify=tk.LEFT,
        ).pack(anchor=tk.W)
        ttk.Label(
            box,
            text=self._install_plan_text(),
            style="Muted.TLabel",
            wraplength=self._px(520),
            justify=tk.LEFT,
        ).pack(anchor=tk.W, pady=(self._px(6), self._px(8)))
        self._proxy_row(box)

        items = (
            ("python", "Python 包", "窗口运行需要"),
            ("poppler", "Poppler", "PDF 转图片、转图片版 PDF 需要"),
            ("ofd", "ofd-converter", "OFD 功能需要"),
        )
        checks: dict[str, tk.BooleanVar] = {}
        status_labels: dict[str, ttk.Label] = {}
        for key, title, hint in items:
            row = ttk.Frame(box, style="Panel.TFrame")
            row.pack(fill=tk.X, pady=self._px(4))
            missing = self._dep_status_text(key) != "已齐" and not self._dep_status_text(key).startswith("已找到")
            var = tk.BooleanVar(value=missing)
            checks[key] = var
            ttk.Checkbutton(row, text=title, variable=var).pack(side=tk.LEFT)
            ttk.Label(row, text=hint, style="Muted.TLabel").pack(side=tk.LEFT, padx=(self._px(8), 0))
            status = ttk.Label(row, text=self._dep_status_text(key), style="Muted.TLabel")
            status.pack(side=tk.LEFT, padx=(self._px(8), 0))
            status_labels[key] = status
            ttk.Button(row, text="选择本地文件", style="Compact.TButton", command=lambda item=key: self._install_local_dep(item, win, status_labels)).pack(
                side=tk.RIGHT
            )

        status_line = ttk.Label(box, text="", style="Muted.TLabel", wraplength=self._px(520), justify=tk.LEFT)
        status_line.pack(anchor=tk.W, pady=(self._px(10), 0))
        btns = ttk.Frame(box, style="Panel.TFrame")
        btns.pack(anchor=tk.E, pady=(self._px(12), 0))
        auto_btn = ttk.Button(
            btns,
            text="自动安装勾选项",
            style="Accent.TButton",
            command=lambda: self._auto_install_checked(checks, status_labels, status_line, auto_btn),
        )
        auto_btn.pack(side=tk.LEFT)
        ttk.Button(btns, text="关闭", style="Compact.TButton", command=win.destroy).pack(side=tk.LEFT, padx=(self._px(8), 0))
        win.update_idletasks()
        width = max(win.winfo_reqwidth(), self._px(560))
        height = min(max(win.winfo_reqheight(), self._px(280)), self.winfo_screenheight() - self._px(80))
        x = self.winfo_rootx() + max(0, (self.winfo_width() - width) // 2)
        y = max(self._px(24), self.winfo_rooty() + self._px(40))
        win.geometry(f"{width}x{height}+{x}+{y}")
        present_dialog(win, parent)

    def _refresh_dep_labels(self, status_labels: dict | None) -> None:
        if not status_labels:
            return
        for key, label in status_labels.items():
            if label.winfo_exists():
                label.configure(text=self._dep_status_text(key))
        self._refresh_poppler()
        self._refresh_ofd()

    def _install_local_dep(self, kind: str, parent=None, status_labels=None) -> None:
        if self.busy:
            return
        path = self._pick_local_path(kind)
        if not path:
            return
        self.busy = True
        self.start_btn.configure(state=tk.DISABLED)
        self._append(f"正在从本地安装：{path}")
        proxy = self._current_proxy()

        def work() -> None:
            def progress(message: str, current=None, total=None) -> None:
                self.after(0, self._on_progress, message, current, total)

            try:
                if kind == "python":
                    install_runtime_from_path(path, progress=progress, proxy=proxy)
                    message = "Python 包已安装。若窗口仍提示缺少，请关掉后重新打开。"
                elif kind == "poppler":
                    dest = pdf_ops.install_poppler_from_path(path, progress=progress)
                    message = f"Poppler 已就绪：{dest}"
                else:
                    dest = ofd_ops.install_converter_from_path(path, progress=progress)
                    message = f"转换器已就绪：{dest}"
                self.after(0, self._local_dep_done, True, message, status_labels)
            except Exception as exc:
                self.after(0, self._local_dep_done, False, str(exc), status_labels)

        threading.Thread(target=work, daemon=True).start()

    def _local_dep_done(self, ok: bool, message: str, status_labels=None) -> None:
        self.busy = False
        self.start_btn.configure(state=tk.NORMAL)
        self._append(message)
        self._refresh_dep_labels(status_labels)
        if ok:
            messagebox.showinfo(APP_TITLE, message, parent=dialog_parent(self))
        else:
            messagebox.showerror(APP_TITLE, message, parent=dialog_parent(self))

    def _auto_install_checked(self, checks, status_labels, status_line, auto_btn) -> None:
        if self.busy:
            return
        wanted = [key for key, var in checks.items() if var.get()]
        if not wanted:
            messagebox.showinfo(APP_TITLE, "请先勾选要安装的项目。", parent=dialog_parent(self))
            return
        self.busy = True
        auto_btn.configure(state=tk.DISABLED)
        self.start_btn.configure(state=tk.DISABLED)
        status_line.configure(text=self._install_plan_text())
        proxy = self._current_proxy() or None

        def work() -> None:
            notes = []

            def progress(message: str, current=None, total=None) -> None:
                self.after(0, self._on_progress, message, current, total)
                self.after(0, status_line.configure, {"text": message})

            try:
                if "python" in wanted:
                    if not _missing_runtime_packages():
                        notes.append("Python 包已齐")
                    else:
                        install_runtime_packages(progress=progress, proxy=proxy or "")
                        notes.append("Python 包已安装。若窗口仍提示缺少，请关掉后重新打开。")
                if "poppler" in wanted:
                    if pdf_ops.find_pdftoppm():
                        notes.append("Poppler 已在")
                    else:
                        dest = pdf_ops.download_poppler(progress=progress, proxy=proxy)
                        notes.append(f"Poppler 已就绪：{dest}")
                if "ofd" in wanted:
                    if ofd_ops.find_converter():
                        notes.append("OFD 转换器已在")
                    else:
                        dest = ofd_ops.download_converter(progress=progress, proxy=proxy)
                        notes.append(f"转换器已就绪：{dest}")
                self.after(0, self._auto_install_done, True, "\n".join(notes), status_labels, status_line, auto_btn)
            except Exception as exc:
                self.after(0, self._auto_install_done, False, str(exc), status_labels, status_line, auto_btn)

        threading.Thread(target=work, daemon=True).start()

    def _auto_install_done(self, ok: bool, message: str, status_labels, status_line, auto_btn) -> None:
        self.busy = False
        self.start_btn.configure(state=tk.NORMAL)
        if auto_btn.winfo_exists():
            auto_btn.configure(state=tk.NORMAL)
        if status_line.winfo_exists():
            status_line.configure(text=message)
        self._append(message)
        self._refresh_dep_labels(status_labels)
        if ok:
            messagebox.showinfo(APP_TITLE, message, parent=dialog_parent(self))
        else:
            messagebox.showerror(APP_TITLE, message, parent=dialog_parent(self))

    def _show_local_data(self) -> None:
        self._show_report("本机数据", pdf_ops.local_data_report())

    def _cleanup_user_data(self) -> None:
        paths = pdf_ops.leftover_paths()
        if not paths:
            messagebox.showinfo(APP_TITLE, "当前没有要清理的本机数据。", parent=dialog_parent(self))
            return
        detail = "\n".join(paths)
        if not messagebox.askyesno(
            APP_TITLE,
            "将删除下载的转换器、Poppler、自动安装的依赖和窗口设置。\n不会动你的 PDF。\n\n" + detail + "\n\n要清除吗？",
            parent=dialog_parent(self),
        ):
            return
        try:
            removed = pdf_ops.cleanup_user_data()
        except OSError as exc:
            messagebox.showerror(APP_TITLE, f"清理失败：{exc}", parent=dialog_parent(self))
            return
        self._skip_session_save = True
        self._append("已清理本机数据：\n" + "\n".join(removed))
        messagebox.showinfo(APP_TITLE, "已清理本机数据。", parent=dialog_parent(self))
        self._refresh_poppler()
        self._refresh_ofd()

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

    def _widget_is_or_in(self, widget, target) -> bool:
        current = widget
        while current is not None:
            if current == target:
                return True
            current = getattr(current, "master", None)
        return False

    def _output_ext(self) -> str:
        return OUTPUT_EXTS.get(self.func.get(), ".pdf")

    def _default_output_name(self) -> str:
        kind = self.func.get()
        if kind == "img2pdf":
            return "图片.pdf"
        if kind == "pdf2ofd":
            return "输出.ofd"
        if kind == "ofd2txt":
            return "输出.txt"
        if kind == "ofd2docx":
            return "输出.docx"
        return "合并.pdf"

    def _output_wants_file(self) -> bool:
        kind = self.func.get()
        items = self._current_inputs()
        single_file = len(items) == 1 and os.path.isfile(items[0])
        return kind in PDF_OUTPUT or (kind not in MANY_OUTPUT and single_file)

    def _set_output_from_drop(self, paths: list[str]) -> None:
        path = paths[0]
        if os.path.isdir(path):
            if self._output_wants_file():
                name = os.path.basename(self.output_path.get().strip()) or self._default_output_name()
                ext = self._output_ext()
                if ext and not name.lower().endswith(ext):
                    name += ext
                path = os.path.join(path, name)
        elif not self._output_wants_file():
            path = os.path.dirname(path) or path
        self.output_path.set(path)
        self._save_session()
        self.after_idle(self._reveal_paths)
        self._append("输出已设为：" + path)

    def _on_drop(self, event) -> None:
        if self.busy:
            return
        paths = self._split_drop(getattr(event, "data", "") or "")
        if not paths:
            return
        if self._widget_is_or_in(getattr(event, "widget", None), getattr(self, "output_row", None)):
            self._set_output_from_drop(paths)
            return
        self._set_inputs(paths)
        self._append("已拖入：" + "、".join(os.path.basename(path) for path in paths))

    def _browse_files(self) -> None:
        kind = self.func.get()
        paths = with_dialog_parent(
            self,
            lambda parent: ask_open_files(parent, "选择文件", FILE_TYPES.get(kind, DEFAULT_FILE_TYPES)),
        )
        if paths:
            self._set_inputs(list(paths))

    def _browse_folder(self) -> None:
        path = with_dialog_parent(self, lambda parent: ask_directory(parent, "选择输入文件夹"))
        if path:
            self._set_inputs([path])

    def _browse_input(self) -> None:
        self._browse_files()

    def _browse_output(self) -> None:
        kind = self.func.get()
        items = self._current_inputs()
        single_file = len(items) == 1 and os.path.isfile(items[0])
        save_file = kind in PDF_OUTPUT or (kind not in MANY_OUTPUT and single_file)
        if save_file:
            ext = self._output_ext()
            path = with_dialog_parent(
                self,
                lambda parent: ask_save_file(
                    parent,
                    "保存文件",
                    defaultextension=ext,
                    filetypes=[(ext.lstrip(".").upper(), f"*{ext}"), ("全部", "*.*")],
                ),
            )
        else:
            path = with_dialog_parent(self, lambda parent: ask_directory(parent, "选择输出文件夹"))
        if path:
            self.output_path.set(path)
            self._save_session()
            self.after_idle(self._reveal_paths)

    def _current_inputs(self) -> list[str]:
        if self.input_items:
            return list(self.input_items)
        text = self.input_path.get().strip()
        return [text] if text else []

    def _dir_tag(self, suffix: str) -> str:
        text = (suffix or "").strip()
        if text.startswith("."):
            return "_" + text[1:]
        return text

    def _output_place(self, items: list[str]) -> tuple[str, str, bool, bool]:
        first = items[0]
        folder_input = len(items) == 1 and os.path.isdir(first)
        single_file = len(items) == 1 and os.path.isfile(first)
        if folder_input:
            folder = first.rstrip(os.sep) or first
            return folder, os.path.basename(folder), True, False
        return os.path.dirname(first), os.path.splitext(os.path.basename(first))[0], False, single_file

    def _batch_dir(self, base: str, stem: str, suffix: str, many_files: bool) -> str:
        tag = self._dir_tag(suffix)
        name = f"{stem}等{tag}" if many_files else f"{stem}{tag}"
        return os.path.join(base, name)

    def _guess_output(self, src: str) -> None:
        kind = self.func.get()
        items = self._current_inputs() or [src]
        if not items:
            return
        base, stem, folder_input, single_file = self._output_place(items)
        suffix = self.suffix.get().strip() or pdf_ops.DEFAULT_SUFFIX.get(kind, "")
        many_files = not single_file and not folder_input
        if kind == "merge":
            name = suffix if suffix.lower().endswith(".pdf") else (suffix or "合并.pdf")
            if not name.lower().endswith(".pdf"):
                name += ".pdf"
            self.output_path.set(os.path.join(base, name))
        elif kind == "img2pdf":
            name = suffix if suffix.lower().endswith(".pdf") else (suffix or "图片.pdf")
            if not name.lower().endswith(".pdf"):
                name += ".pdf"
            self.output_path.set(os.path.join(base, name))
        elif kind in MANY_OUTPUT or not single_file:
            self.output_path.set(self._batch_dir(base, stem, suffix, many_files))
        else:
            ext = self._output_ext()
            name = suffix or f"{stem}{ext}"
            if suffix.startswith(".") or suffix.startswith("_"):
                name = f"{stem}{suffix}"
            if ext and not name.lower().endswith(ext):
                name += ext
            self.output_path.set(os.path.join(base, name))
        self._guessed_output = self.output_path.get()
        self.after_idle(self._reveal_paths)

    def _append(self, text: str) -> None:
        self.log.insert(tk.END, text + "\n")
        self.log.see(tk.END)
        self._log_cache = self.log.get("1.0", "end-1c")

    def _clarity_size(self):
        if self.clarity_mode.get() != "像素":
            return None
        def num(text: str):
            text = text.strip()
            return int(text) if text else None
        size = pdf_ops.pixel_size(num(self.pixel_w.get()), num(self.pixel_h.get()), num(self.pixel_long.get()))
        if not size:
            raise ValueError("按像素时，请填写宽、高或最长边")
        return size

    def _warn_clarity(self) -> bool:
        if self.func.get() not in POPPLER_FUNCS:
            return True
        reasons = []
        if self.clarity_mode.get() == "DPI":
            dpi = int(self.dpi.get().strip() or "300")
            if dpi > 600:
                reasons.append(f"DPI 为 {dpi}，高于 600")
        else:
            size = self._clarity_size()
            longest = max(item for item in size if item)
            if longest > 8000:
                reasons.append(f"最长边 {longest} 像素，超过 8000")
        if not reasons:
            return True
        return messagebox.askyesno(APP_TITLE, "、".join(reasons) + "。可能很慢、很占内存。继续吗？")

    def _confirm_overwrite(self, dst: str) -> bool:
        if dst and os.path.exists(dst):
            return messagebox.askyesno(APP_TITLE, f"输出已存在，要覆盖吗？\n{dst}")
        return True

    def _start(self) -> None:
        if self.busy:
            return
        items = self._current_inputs()
        dst = self.output_path.get().strip()
        if not items or not dst:
            messagebox.showwarning(APP_TITLE, "先选输入和输出。")
            return
        if self.func.get() in POPPLER_FUNCS and not pdf_ops.find_pdftoppm():
            self._refresh_poppler()
            messagebox.showerror(APP_TITLE, pdf_ops.poppler_help_text())
            return
        if self.func.get() in OFD_FUNCS and not ofd_ops.find_converter():
            self._refresh_ofd()
            messagebox.showerror(APP_TITLE, ofd_ops.converter_help_text())
            return
        try:
            size = self._clarity_size() if self.func.get() in POPPLER_FUNCS else None
            if self.func.get() == "password":
                self._password_ready()
            if not self._warn_clarity():
                return
        except Exception as exc:
            messagebox.showerror(APP_TITLE, str(exc))
            return
        if not self._confirm_overwrite(dst):
            return
        self._store_suffix()
        options = {
            "bookmark": self.bookmark.get(),
            "angle": self._rotate_degrees(),
            "pages": self.pages.get().strip(),
            "dpi": self.dpi.get().strip() or "300",
            "paper": self.paper.get().strip() or "A4",
            "orientation": self._orient_key(),
            "recursive": self.recursive.get(),
            "suffix": self.suffix.get().strip(),
            "size": size,
            "max_render_dpi": self.max_render_dpi.get().strip() or "2400",
            "items": items,
            "pwd_action": self._pwd_action_key(),
            "pwd_current": self.pwd_current.get(),
            "pwd_new": self.pwd_new.get(),
        }
        self._save_session()
        self.busy = True
        self._cancel.clear()
        self.start_btn.configure(state=tk.DISABLED)
        self.stop_btn.configure(state=tk.NORMAL)
        self.progress.configure(value=0)
        self.progress_label.configure(text="")
        self._append("开始处理…")
        threading.Thread(
            target=self._run,
            args=(self.func.get(), items, dst, options),
            daemon=True,
        ).start()

    def _run(self, kind: str, items: list[str], dst: str, options: dict) -> None:
        def progress(message: str, current=None, total=None) -> None:
            self.after(0, self._on_progress, message, current, total)

        def cancel() -> bool:
            return self._cancel.is_set()

        src = items[0] if len(items) == 1 else items
        files = items if all(os.path.isfile(path) for path in items) else None
        suffix = options["suffix"]
        try:
            written = []
            if kind == "merge":
                pdfs = pdf_ops.list_pdfs(items, recursive=options["recursive"], skip_paths=[dst])
                if files:
                    pdfs = [path for path in items if path.lower().endswith(".pdf")]
                written = [pdf_ops.merge_pdfs(items, dst, add_bookmark=options["bookmark"], progress=progress, files=pdfs, cancel=cancel)]
            elif kind == "split":
                written = pdf_ops.split_pdfs(src, dst, progress=progress, recursive=options["recursive"], cancel=cancel, suffix=suffix or "_单页")
            elif kind == "rotate":
                written = pdf_ops.rotate_pdfs(src, int(options["angle"]), output_dir=dst, progress=progress, recursive=options["recursive"], cancel=cancel, suffix=suffix or "_旋转")
            elif kind == "img2pdf":
                images = files if files else None
                written = [pdf_ops.images_to_pdf(items, dst, progress=progress, files=images, recursive=options["recursive"], cancel=cancel)]
            elif kind == "pdf2img":
                written = [pdf_ops.pdf_to_images(src, dst, pages=options["pages"] or None, dpi=int(options["dpi"]), progress=progress, recursive=options["recursive"], cancel=cancel, suffix=suffix or "_图片", size=options["size"])]
            elif kind == "extract":
                written = pdf_ops.extract_pages_pdf(src, dst, pages=options["pages"] or None, progress=progress, recursive=options["recursive"], cancel=cancel, suffix=suffix or "_选页")
            elif kind == "imagepdf":
                written = pdf_ops.pdfs_to_image_pdfs(
                    src,
                    dst,
                    dpi=int(options["dpi"]),
                    paper=options["paper"],
                    orientation=options["orientation"],
                    progress=progress,
                    recursive=options["recursive"],
                    cancel=cancel,
                    suffix=suffix or "_图片版",
                    max_render_dpi=int(options["max_render_dpi"]),
                    size=options["size"],
                )
            elif kind == "papersize":
                written = pdf_ops.resize_pdfs(
                    src,
                    dst,
                    paper=options["paper"],
                    orientation=options["orientation"],
                    progress=progress,
                    recursive=options["recursive"],
                    cancel=cancel,
                    suffix=suffix or f"_{options['paper']}",
                )
            elif kind == "even":
                written = pdf_ops.make_even_pdfs(src, dst, progress=progress, recursive=options["recursive"], cancel=cancel, suffix=suffix or "_偶数页")
            elif kind == "password":
                action = options["pwd_action"]
                if action == "set":
                    written = pdf_ops.encrypt_pdfs(src, dst, options["pwd_new"], progress=progress, recursive=options["recursive"], cancel=cancel, suffix=suffix or "_加密")
                elif action == "remove":
                    written = pdf_ops.decrypt_pdfs(src, dst, options["pwd_current"], progress=progress, recursive=options["recursive"], cancel=cancel, suffix=suffix or "_解密")
                else:
                    written = pdf_ops.change_pdf_passwords(src, dst, options["pwd_current"], options["pwd_new"], progress=progress, recursive=options["recursive"], cancel=cancel, suffix=suffix or "_加密")
            elif kind == "ofd2pdf":
                written = ofd_ops.ofd_to_pdfs(src, dst, progress=progress, recursive=options["recursive"], cancel=cancel, suffix=suffix)
            elif kind == "pdf2ofd":
                written = ofd_ops.pdf_to_ofds(src, dst, progress=progress, recursive=options["recursive"], cancel=cancel, suffix=suffix)
            elif kind == "ofd2img":
                written = ofd_ops.ofd_to_images(src, dst, dpi=int(options["dpi"]), progress=progress, recursive=options["recursive"], cancel=cancel, suffix=suffix or "_图片")
            elif kind == "ofd2txt":
                written = ofd_ops.ofd_to_texts(src, dst, progress=progress, recursive=options["recursive"], cancel=cancel, suffix=suffix or "_文字")
            elif kind == "ofd2docx":
                written = ofd_ops.ofd_to_docx(src, dst, progress=progress, recursive=options["recursive"], cancel=cancel, suffix=suffix or "_Word")
            self._last_outputs = written
            self.after(0, self._done, True, "处理完成。")
        except pdf_ops.Cancelled:
            self.after(0, self._done, False, "已停止。")
        except Exception as exc:
            detail = "".join(traceback.format_exception_only(type(exc), exc)).strip()
            self.after(0, self._done, False, detail)

    def _on_progress(self, message: str, current=None, total=None) -> None:
        self._append(message)
        if current is not None and total:
            value = max(0, min(100, int(current * 100 / total)))
            self.progress.configure(value=value)
            self.progress_label.configure(text=f"{current}/{total}")

    def _done(self, ok: bool, message: str) -> None:
        self.busy = False
        self.start_btn.configure(state=tk.NORMAL)
        self.stop_btn.configure(state=tk.DISABLED)
        if ok:
            self.progress.configure(value=100)
        self._append(message)
        if ok:
            if self.popup_on_done.get():
                messagebox.showinfo(APP_TITLE, message)
        else:
            messagebox.showerror(APP_TITLE, message)

    def _save_popup_pref(self) -> None:
        save_gui_config(popup_on_done=bool(self.popup_on_done.get()))

    def _save_remember_pref(self) -> None:
        self._save_session()

    def _save_session(self) -> None:
        if self._skip_session_save:
            return
        self._store_suffix()
        remember = bool(self.remember_files.get())
        save_gui_config(
            func=self.func.get(),
            remember_files=remember,
            input_path=self.input_path.get() if remember else "",
            output_path=self.output_path.get() if remember else "",
            input_items=list(self.input_items) if remember else [],
            recursive=bool(self.recursive.get()),
            suffixes=self._suffix_map,
            download_proxy=self.download_proxy.get().strip(),
        )

    def _request_stop(self) -> None:
        if self.busy:
            self._cancel.set()
            self._append("正在停止…")

    def _on_close(self) -> None:
        if self.busy:
            if not messagebox.askyesno(APP_TITLE, "正在处理，关闭窗口会中断，并可能留下不完整文件。要关闭吗？"):
                return
            self._cancel.set()
        self._save_session()
        self.destroy()

    def _open_path(self, path: str) -> None:
        if not path:
            return
        if sys.platform.startswith("win"):
            os.startfile(path)  # type: ignore[attr-defined]
        elif sys.platform == "darwin":
            subprocess.Popen(["open", path])
        else:
            subprocess.Popen(["xdg-open", path], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

    def _open_output(self) -> None:
        path = self.output_path.get().strip()
        if not path:
            return
        target = path if os.path.isdir(path) else os.path.dirname(path) or path
        self._open_path(target)

    def _open_result(self) -> None:
        for path in self._last_outputs:
            if path and os.path.exists(path):
                self._open_path(path)
                return
        path = self.output_path.get().strip()
        if path and os.path.exists(path):
            self._open_path(path)


def main() -> None:
    app = PdfGui()
    app.mainloop()


if __name__ == "__main__":
    main()
