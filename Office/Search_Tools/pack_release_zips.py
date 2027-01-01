#!/usr/bin/env python3
"""把 dist 打成两个发布包：窗口一份，命令行一份。

窗口包只含 SearchTools，避免每次都下载命令行程序。
"""

from __future__ import annotations

import os
import stat
import sys
import zipfile

GUI_NAMES = {"SearchTools", "SearchTools.exe", "SearchTools.app"}


def add_file(zf: zipfile.ZipFile, path: str, arc: str) -> None:
    info = zipfile.ZipInfo.from_file(path, arc)
    mode = os.stat(path).st_mode
    if mode & (stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH) or arc.lower().endswith(".exe"):
        info.external_attr = (mode | 0o755) << 16
    with open(path, "rb") as fh:
        zf.writestr(info, fh.read())


def add_extras(zf: zipfile.ZipFile, repo_root: str, names: list[str]) -> None:
    extras = (
        os.path.join(repo_root, "LICENSE"),
        os.path.join(repo_root, "Office", "Search_Tools", "README.md"),
    )
    for extra in extras:
        if os.path.isfile(extra):
            arc = os.path.basename(extra)
            zf.write(extra, arc)
            names.append(arc)


def pack_zip(out: str, files: list[tuple[str, str]], repo_root: str) -> None:
    names: list[str] = []
    with zipfile.ZipFile(out, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        for path, arc in files:
            add_file(zf, path, arc)
            names.append(arc)
        add_extras(zf, repo_root, names)
    if not names:
        raise SystemExit(f"{out} 是空的")
    print(f"{out}:")
    for name in names:
        print(f"  {name}")


def collect_dist(src: str) -> tuple[list[tuple[str, str]], list[tuple[str, str]]]:
    gui: list[tuple[str, str]] = []
    cli: list[tuple[str, str]] = []
    for root, dirs, files in os.walk(src):
        dirs.sort()
        for name in sorted(files):
            path = os.path.join(root, name)
            arc = os.path.relpath(path, src).replace(os.sep, "/")
            top = arc.split("/", 1)[0]
            if top in GUI_NAMES or name in GUI_NAMES:
                gui.append((path, arc))
            else:
                cli.append((path, arc))
    return gui, cli


def main() -> None:
    if len(sys.argv) != 2:
        raise SystemExit("用法：pack_release_zips.py 平台名，例如 linux-x64")
    platform = sys.argv[1]
    here = os.path.dirname(os.path.abspath(__file__))
    repo_root = os.path.abspath(os.path.join(here, "..", ".."))
    src = os.path.join(here, "dist")
    if not os.path.isdir(src):
        raise SystemExit(f"找不到打包目录：{src}")

    gui, cli = collect_dist(src)
    if not gui:
        raise SystemExit("dist 里没有 SearchTools")
    if not cli:
        raise SystemExit("dist 里没有命令行程序")

    pack_zip(f"search-tools-gui-{platform}.zip", gui, repo_root)
    pack_zip(f"search-tools-{platform}.zip", cli, repo_root)


if __name__ == "__main__":
    main()
