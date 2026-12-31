#!/usr/bin/env python3
"""奇数页 PDF 在末尾补一页空白，方便双面打印。不改原文件。"""

from __future__ import annotations

import argparse

import pdf_ops


def parse_args():
    parser = argparse.ArgumentParser(description="奇数页 PDF 补成偶数页")
    parser.add_argument("--input", default="input", help="PDF 文件或目录，默认 input")
    parser.add_argument("--output", default="even_pages", help="输出目录或 PDF，默认 even_pages")
    return parser.parse_args()


if __name__ == "__main__":
    args = parse_args()
    pdf_ops.make_even_pdfs(args.input, args.output, recursive=True)
    print("补成偶数页完成！")
