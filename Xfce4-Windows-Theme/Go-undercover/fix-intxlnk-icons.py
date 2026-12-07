#!/usr/bin/env python3
"""把 Windows IntxLNK 残留文件转成 Linux 符号链接。

这些不是 git clone 弄坏的，是图标包进仓库时就把 Windows 链接
当成普通文件提交了。Linux 读不了 IntxLNK，开始菜单等图标会失效。
"""
from __future__ import annotations

import os
import sys
from pathlib import Path

MAGIC = b"IntxLNK"


def is_stub(path: Path) -> bool:
    if not path.is_file() or path.is_symlink():
        return False
    try:
        with path.open("rb") as f:
            return f.read(7) == MAGIC
    except OSError:
        return False


def read_stub_target(path: Path) -> str | None:
    data = path.read_bytes()
    if not data.startswith(MAGIC):
        return None
    raw = data[8:] if len(data) > 8 else data[7:]
    try:
        return raw.decode("utf-16le").rstrip("\x00").replace("\\", "/")
    except Exception:
        return None


def resolve_final(start: Path, target: str, depth: int = 0) -> Path | None:
    if depth > 20:
        return None
    cand = (start.parent / target)
    if not cand.exists():
        return None
    if is_stub(cand):
        nxt = read_stub_target(cand)
        if not nxt:
            return None
        return resolve_final(cand, nxt, depth + 1)
    if cand.is_file() or cand.is_symlink():
        return cand.resolve() if cand.exists() else None
    return None


def main() -> int:
    here = Path(__file__).resolve().parent
    base = here / "Windows-10-Icons"
    if len(sys.argv) > 1:
        base = Path(sys.argv[1])
    if not base.is_dir():
        print(f"not a directory: {base}", file=sys.stderr)
        return 1

    stubs = [p for p in base.rglob("*") if is_stub(p)]
    print(f"found_stubs={len(stubs)}")

    converted = 0
    missing = 0
    failed = 0
    missing_examples: list[str] = []

    # First pass: convert stubs whose target is already a real file.
    # Multiple passes handle stub -> stub -> real chains.
    remaining = stubs
    for round_i in range(1, 8):
        if not remaining:
            break
        next_remaining: list[Path] = []
        for stub in remaining:
            if not stub.exists() or stub.is_symlink() or not is_stub(stub):
                continue
            target = read_stub_target(stub)
            if not target:
                failed += 1
                continue
            final = resolve_final(stub, target)
            if final is None:
                next_remaining.append(stub)
                continue
            link_str = os.path.relpath(final, start=stub.parent)
            try:
                stub.unlink()
                stub.symlink_to(link_str)
                converted += 1
            except OSError as e:
                failed += 1
                print(f"ERR {stub.relative_to(base)}: {e}", file=sys.stderr)
        print(f"round {round_i}: converted_so_far={converted} still_pending={len(next_remaining)}")
        if len(next_remaining) == len(remaining):
            for stub in next_remaining[:30]:
                t = read_stub_target(stub)
                missing_examples.append(f"{stub.relative_to(base)} -> {t}")
            missing = len(next_remaining)
            break
        remaining = next_remaining

    print(f"converted={converted} missing_target={missing} failed={failed}")
    for e in missing_examples[:25]:
        print(f"MISSING {e}")

    whisker = base / "scalable/apps/xfce4-whiskermenu.svg"
    print(f"whisker_symlink={whisker.is_symlink()} target={whisker.readlink() if whisker.is_symlink() else None}")
    if whisker.exists():
        resolved = whisker.resolve()
        print(f"whisker_resolves={resolved} head={resolved.read_bytes()[:20]!r}")
    else:
        print("whisker_resolves=MISSING")

    left = sum(1 for p in base.rglob("*") if is_stub(p))
    print(f"stubs_left={left}")
    return 0 if left == 0 and missing == 0 else 1


if __name__ == "__main__":
    raise SystemExit(main())
