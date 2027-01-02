#!/usr/bin/env python3
"""把 search_gui.py 打成当前系统的可执行文件。Windows 上得到 SearchTools.exe。"""

from __future__ import annotations

import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))


def _linux_tk_limited(python: str) -> bool:
    script = (
        "import tkinter as tk\n"
        "from tkinter import font as tkfont\n"
        "root = tk.Tk(); root.withdraw()\n"
        "families = set(tkfont.families())\n"
        "default = str(tkfont.nametofont('TkDefaultFont').actual().get('family', '')).lower()\n"
        "root.destroy()\n"
        "print('1' if len(families) < 200 or default in {'helvetica', 'fixed', 'clean'} else '0')\n"
    )
    out = subprocess.check_output([python, "-c", script], text=True).strip()
    return out == "1"


def _ensure_linux_font_tk() -> None:
    """conda 的 Tk 常常没有 Xft，打进去后中文会变成点阵字。"""
    if not sys.platform.startswith("linux"):
        return
    if os.environ.get("PACK_GUI_TK_REEXEC") == "1":
        if _linux_tk_limited(sys.executable):
            raise SystemExit("当前 Python 的 Tk 不能用系统字体。请改用系统 python3 打包，并安装 python3-tk。")
        return
    try:
        limited = _linux_tk_limited(sys.executable)
    except Exception:
        limited = True
    if not limited:
        return
    for candidate in ("/usr/bin/python3", "/usr/bin/python3.13"):
        if not (os.path.isfile(candidate) and os.access(candidate, os.X_OK)):
            continue
        try:
            if _linux_tk_limited(candidate):
                continue
            subprocess.check_call(
                [candidate, "-c", "import PyInstaller, tkinter"],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
        except Exception:
            continue
        env = os.environ.copy()
        env["PACK_GUI_TK_REEXEC"] = "1"
        os.execve(candidate, [candidate, os.path.abspath(__file__), *sys.argv[1:]], env)
    raise SystemExit(
        "当前 Python 的 Tk 不能用系统字体，打出来的窗口会是点阵字。\n"
        "请用系统 python3 打包，并安装 python3-tk、PyInstaller 和 requirements.txt。"
    )


def main() -> None:
    _ensure_linux_font_tk()
    os.chdir(HERE)
    try:
        import PyInstaller  # noqa: F401
    except ImportError:
        print("打包需要 PyInstaller。先安装：")
        print(f"  {sys.executable} -m pip install pyinstaller")
        raise SystemExit(1)
    cmd = [
        sys.executable,
        "-m",
        "PyInstaller",
        "--noconfirm",
        "--clean",
        "--onefile",
        "--windowed",
        "--name",
        "SearchTools",
        "--paths",
        HERE,
    ]
    try:
        import tkinterdnd2  # noqa: F401
    except ImportError:
        subprocess.check_call([sys.executable, "-m", "pip", "install", "tkinterdnd2"])
        import tkinterdnd2  # noqa: F401
    cmd.extend(["--collect-all", "tkinterdnd2"])
    for package in ("docx", "openpyxl", "pypdf", "xlrd"):
        cmd.extend(["--collect-all", package])
    cmd.extend(["--collect-all", "PIL"])
    cmd.extend(["--hidden-import", "search_ops", "--hidden-import", "docx", "--hidden-import", "openpyxl", "--hidden-import", "pypdf", "--hidden-import", "xlrd", "--hidden-import", "PIL"])
    for module in ("matplotlib", "numpy", "pandas", "scipy"):
        cmd.extend(["--exclude-module", module])
    sep = ";" if sys.platform.startswith("win") else ":"
    icon = os.path.join(HERE, "search_tools.ico")
    if os.path.isfile(icon):
        cmd.extend(["--icon", icon])
    for name in ("search_tools.png", "search_tools.ico"):
        path = os.path.join(HERE, name)
        if os.path.isfile(path):
            cmd.extend(["--add-data", f"{path}{sep}."])
    cmd.append("search_gui.py")
    print(" ".join(cmd))
    raise SystemExit(subprocess.call(cmd))


if __name__ == "__main__":
    main()
