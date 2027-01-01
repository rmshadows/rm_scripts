#!/usr/bin/env python3
"""OFD 常用转换命令行。窗口和这里都走 ofd_ops。"""

from __future__ import annotations

import argparse
import os
import sys

import ofd_ops


def main() -> None:
    parser = argparse.ArgumentParser(description="OFD 转 PDF、PDF 转 OFD、OFD 转图片/文字/Word")
    parser.add_argument("inputs", nargs="*", help="文件或目录")
    parser.add_argument("-o", "--output", default="", help="输出文件或目录")
    parser.add_argument(
        "--to",
        choices=("pdf", "ofd", "png", "txt", "docx"),
        default="pdf",
        help="输出格式。默认 pdf",
    )
    parser.add_argument("-r", "--recursive", action="store_true", help="包含子目录")
    parser.add_argument("--dpi", type=int, default=150, help="OFD 转图片 DPI，默认 150")
    parser.add_argument("--setup", action="store_true", help="只下载或检查 ofd-converter")
    parser.add_argument("--force-download", action="store_true", help="强制重新下载转换器")
    parser.add_argument("--proxy", default="", help="下载代理，例如 10808 或 http://127.0.0.1:10808")
    parser.add_argument("--cleanup", action="store_true", help="列出本机留下的数据。加上 --yes 才会删除")
    parser.add_argument("--yes", action="store_true", help="确认清理本机数据")
    args = parser.parse_args()

    if args.cleanup:
        import pdf_ops

        raise SystemExit(pdf_ops.cleanup_cli(args.yes))

    if args.setup or args.force_download:
        if args.force_download or not ofd_ops.find_converter():
            path = ofd_ops.download_converter(proxy=args.proxy or None)
        else:
            path = ofd_ops.find_converter()
        print(f"转换器就绪：{path}")
        if args.setup and not args.inputs:
            return

    if not args.inputs:
        raise SystemExit("请指定输入文件或目录。下载转换器可用 --setup")

    output = args.output
    if not output:
        first = os.path.abspath(args.inputs[0])
        output = first if os.path.isdir(first) else os.path.dirname(first)

    src = args.inputs[0] if len(args.inputs) == 1 else args.inputs
    if args.to == "pdf":
        ofd_ops.ofd_to_pdfs(src, output, recursive=args.recursive)
    elif args.to == "ofd":
        ofd_ops.pdf_to_ofds(src, output, recursive=args.recursive)
    elif args.to == "png":
        ofd_ops.ofd_to_images(src, output, dpi=args.dpi, recursive=args.recursive)
    elif args.to == "txt":
        ofd_ops.ofd_to_texts(src, output, recursive=args.recursive)
    else:
        ofd_ops.ofd_to_docx(src, output, recursive=args.recursive)


if __name__ == "__main__":
    try:
        main()
    except Exception as exc:
        print(exc, file=sys.stderr)
        raise SystemExit(1)
