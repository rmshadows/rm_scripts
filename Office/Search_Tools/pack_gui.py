#!/usr/bin/env python3
"""把 search_gui.py 打成当前系统的可执行文件。Windows 上得到 SearchTools.exe。"""

from __future__ import annotations

import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))


def main() -> None:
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
