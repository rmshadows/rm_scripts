#!/usr/bin/env python3
"""检查 Linux 打包产物需要的 glibc 版本。

兼容包在 Debian 10 打，上限 2.28。正常 amd64 包在 Debian 13 打，上限 2.41。
如果构建环境更新，打出来的程序会在旧系统上报 GLIBC_x.xx not found。
这个脚本在打包后扫一遍，超出版本就失败。
用法：check_linux_glibc.py dist [上限，如 2.28]
"""

from __future__ import annotations

import os
import re
import subprocess
import sys
import tempfile

MAX_GLIBC = (2, 28)
GLIBC_RE = re.compile(r"GLIBC_([0-9]+(?:\.[0-9]+)+)")


def parse_ver(text: str) -> tuple[int, ...]:
    return tuple(int(part) for part in text.split("."))


def glibc_needed(path: str) -> tuple[int, ...] | None:
    try:
        out = subprocess.check_output(["objdump", "-T", path], stderr=subprocess.DEVNULL, text=True)
    except Exception:
        return None
    found = [parse_ver(item) for item in GLIBC_RE.findall(out)]
    return max(found) if found else None


def is_elf(path: str) -> bool:
    try:
        with open(path, "rb") as fh:
            return fh.read(4) == b"\x7fELF"
    except OSError:
        return False


def archive_entries(path: str):
    from PyInstaller.archive.readers import CArchiveReader

    reader = CArchiveReader(path)
    toc = reader.toc
    names = list(toc.keys()) if hasattr(toc, "keys") else [getattr(item, "name", item[0] if isinstance(item, tuple) else str(item)) for item in toc]
    for name in names:
        try:
            data = reader.extract(name)
        except Exception:
            continue
        if isinstance(data, tuple):
            data = data[-1]
        if isinstance(data, (bytes, bytearray)) and data[:4] == b"\x7fELF":
            yield name, bytes(data)


def check_file(path: str) -> list[str]:
    problems = []
    needed = glibc_needed(path)
    if needed and needed > MAX_GLIBC:
        problems.append(f"{os.path.basename(path)} 本身需要 GLIBC_{'.'.join(map(str, needed))}")
    try:
        entries = list(archive_entries(path))
    except Exception:
        entries = []
    if not entries:
        return problems
    with tempfile.TemporaryDirectory() as tmp:
        for name, data in entries:
            dest = os.path.join(tmp, os.path.basename(name) or "payload")
            with open(dest, "wb") as fh:
                fh.write(data)
            needed = glibc_needed(dest)
            if needed and needed > MAX_GLIBC:
                problems.append(
                    f"{os.path.basename(path)} 里的 {name} 需要 GLIBC_{'.'.join(map(str, needed))}"
                )
    return problems


def main() -> None:
    global MAX_GLIBC
    root = sys.argv[1] if len(sys.argv) > 1 else "dist"
    if len(sys.argv) > 2:
        MAX_GLIBC = parse_ver(sys.argv[2])
    if not os.path.isdir(root):
        raise SystemExit(f"找不到目录：{root}")
    problems = []
    checked = 0
    for name in sorted(os.listdir(root)):
        path = os.path.join(root, name)
        if not os.path.isfile(path) or not is_elf(path):
            continue
        checked += 1
        problems.extend(check_file(path))
    if checked == 0:
        raise SystemExit(f"{root} 里没有可检查的 Linux 可执行文件")
    print(f"已检查 {checked} 个文件，glibc 上限 {'.'.join(map(str, MAX_GLIBC))}")
    if problems:
        print("这些文件需要更新的 glibc，不能发给对应系统：", file=sys.stderr)
        for item in problems:
            print(f"  {item}", file=sys.stderr)
        raise SystemExit(1)
    print("glibc 检查通过")


if __name__ == "__main__":
    main()
