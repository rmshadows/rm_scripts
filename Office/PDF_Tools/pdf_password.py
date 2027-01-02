#!/usr/bin/env python3
"""给 PDF 设置密码、取消密码或修改密码。不改原文件。"""

from __future__ import annotations

import argparse
import getpass
import sys

import pdf_ops


def _ask(prompt: str, confirm: bool = False) -> str:
    if not sys.stdin.isatty():
        raise SystemExit("没有终端，请用参数传入密码。")
    first = getpass.getpass(prompt)
    if confirm:
        second = getpass.getpass("再输一次：")
        if first != second:
            raise SystemExit("两次密码不一样。")
    return first


def parse_args():
    parser = argparse.ArgumentParser(description="设置、取消或修改 PDF 密码")
    parser.add_argument("action", choices=("set", "remove", "change"), help="set 设置密码，remove 取消密码，change 修改密码")
    parser.add_argument("--input", default="input", help="PDF 文件或目录，默认 input")
    parser.add_argument("--output", default="", help="输出 PDF 或目录。空着则写到输入旁边")
    parser.add_argument("--password", default=None, help="设置或取消时用的密码。不写则在终端里输入")
    parser.add_argument("--old-password", default=None, help="修改密码时的当前密码")
    parser.add_argument("--new-password", default=None, help="修改密码时的新密码")
    parser.add_argument("--recursive", action="store_true", help="包含子目录")
    return parser.parse_args()


def _default_output(src: str, suffix: str) -> str:
    import os

    if os.path.isfile(src):
        folder = os.path.dirname(os.path.abspath(src)) or "."
        stem = os.path.splitext(os.path.basename(src))[0]
        return os.path.join(folder, f"{stem}{suffix}.pdf")
    return os.path.abspath(src)


if __name__ == "__main__":
    args = parse_args()
    suffix = "_解密" if args.action == "remove" else "_加密"
    output = args.output or _default_output(args.input, suffix)
    if args.action == "set":
        password = args.password if args.password is not None else _ask("新密码：", confirm=True)
        pdf_ops.encrypt_pdfs(args.input, output, password, recursive=args.recursive, suffix=suffix)
        print("设置密码完成！")
    elif args.action == "remove":
        password = args.password if args.password is not None else _ask("当前密码：")
        pdf_ops.decrypt_pdfs(args.input, output, password, recursive=args.recursive, suffix=suffix)
        print("取消密码完成！")
    else:
        old = args.old_password if args.old_password is not None else _ask("当前密码：")
        new = args.new_password if args.new_password is not None else _ask("新密码：", confirm=True)
        pdf_ops.change_pdf_passwords(args.input, output, old, new, recursive=args.recursive, suffix=suffix)
        print("修改密码完成！")
