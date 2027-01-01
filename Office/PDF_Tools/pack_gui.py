#!/usr/bin/env python3
"""把 pdf_gui.py 打成当前系统的可执行文件。Windows 上得到 PDFTools.exe。"""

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
        "PDFTools",
        "--paths",
        HERE,
    ]
    try:
        import tkinterdnd2  # noqa: F401
    except ImportError:
        subprocess.check_call([sys.executable, "-m", "pip", "install", "tkinterdnd2"])
        import tkinterdnd2  # noqa: F401
    cmd.extend(["--collect-all", "tkinterdnd2"])
    cmd.extend(["--hidden-import", "pdf_ops", "--hidden-import", "ofd_ops", "--hidden-import", "pdf_to_image_pdf", "--hidden-import", "m_PDF", "--hidden-import", "m_System"])
    sep = ";" if sys.platform.startswith("win") else ":"
    icon = os.path.join(HERE, "pdf_tools.ico")
    if os.path.isfile(icon):
        cmd.extend(["--icon", icon])
    for name in ("pdf_tools.png", "pdf_tools.ico"):
        path = os.path.join(HERE, name)
        if os.path.isfile(path):
            cmd.extend(["--add-data", f"{path}{sep}."])
    cmd.append("pdf_gui.py")
    print(" ".join(cmd))
    raise SystemExit(subprocess.call(cmd))


if __name__ == "__main__":
    main()
