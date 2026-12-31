#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
pdf_vector_to_size.py

把 PDF 每一页统一缩放并居中到指定纸张尺寸，保留矢量内容。
不带参数时，仍处理当前目录下的 input/，输出到 output/。
"""

from __future__ import annotations

import argparse
import os
import sys

import pdf_ops

# 兼容旧脚本直接改这里的用法。命令行参数优先。
INPUT_DIR = "input"
OUTPUT_DIR = "output"
TARGET_PAGE_NAME = "A4"
CUSTOM_TARGET_WIDTH_PT = None
CUSTOM_TARGET_HEIGHT_PT = None
MARGIN_PT = 0.0
SIZE_TOLERANCE_PT = pdf_ops.SIZE_TOLERANCE_PT
PAGE_SIZES = pdf_ops.PAPER_SIZES


def get_target_size(page_w: float, page_h: float):
    return pdf_ops._target_size(page_w, page_h, TARGET_PAGE_NAME, "auto")


def is_same_size(w1: float, h1: float, w2: float, h2: float, tol: float = SIZE_TOLERANCE_PT) -> bool:
    return abs(w1 - w2) <= tol and abs(h1 - h2) <= tol


def process_pdf(input_path: str, output_path: str) -> None:
    if CUSTOM_TARGET_WIDTH_PT is not None or CUSTOM_TARGET_HEIGHT_PT is not None:
        raise RuntimeError("自定义纸张尺寸请改用命令行，或直接调用 pdf_ops.resize_one_pdf")
    if MARGIN_PT:
        raise RuntimeError("当前共用函数按整页缩放，暂不支持额外页边距")
    pdf_ops.resize_one_pdf(input_path, output_path, paper=TARGET_PAGE_NAME, orientation="auto")


def parse_args():
    parser = argparse.ArgumentParser(description="把 PDF 统一缩放到指定纸张，保留矢量")
    parser.add_argument("--input", default=INPUT_DIR, help="PDF 文件或目录，默认 input")
    parser.add_argument("--output", default=OUTPUT_DIR, help="输出目录或 PDF，默认 output")
    parser.add_argument("--paper", default=TARGET_PAGE_NAME, help="A4 / A3 / A5 / Letter / Legal，默认 A4")
    parser.add_argument(
        "--orientation",
        choices=("auto", "portrait", "landscape"),
        default="auto",
        help="auto 跟随原页方向，portrait 全部竖版，landscape 全部横版",
    )
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    if not os.path.exists(args.input):
        if args.input == INPUT_DIR:
            os.makedirs(args.input, exist_ok=True)
            print(f"输入目录不存在，已新建：{args.input}", file=sys.stderr)
            print("请把 PDF 放进去后重新运行。")
            return 1
        print(f"找不到输入：{args.input}", file=sys.stderr)
        return 1
    try:
        written = pdf_ops.resize_pdfs(
            args.input,
            args.output,
            paper=args.paper,
            orientation=args.orientation,
            recursive=True,
            suffix="",
        )
    except Exception as exc:
        print(f"失败：{exc}", file=sys.stderr)
        return 2
    print()
    print(f"完成。总计 {len(written)} 个 PDF。")
    print("模式：vector")
    print(f"目标尺寸：{args.paper}（{args.orientation}）")
    print(f"输出：{args.output}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
