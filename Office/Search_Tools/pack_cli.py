#!/usr/bin/env python3
"""把 search_ops.py 打成当前系统的命令行程序。Windows 上得到 SearchOps.exe。"""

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
        "--name",
        "SearchOps",
        "--paths",
        HERE,
    ]
    for package in ("docx", "openpyxl", "pypdf", "xlrd"):
        cmd.extend(["--collect-all", package])
    cmd.extend(["--hidden-import", "docx", "--hidden-import", "openpyxl", "--hidden-import", "pypdf", "--hidden-import", "xlrd"])
    for module in ("matplotlib", "numpy", "pandas", "scipy"):
        cmd.extend(["--exclude-module", module])
    icon = os.path.join(HERE, "search_tools.ico")
    if os.path.isfile(icon):
        cmd.extend(["--icon", icon])
    cmd.append("search_ops.py")
    print(" ".join(cmd))
    raise SystemExit(subprocess.call(cmd))


if __name__ == "__main__":
    main()
