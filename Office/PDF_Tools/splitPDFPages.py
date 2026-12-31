#!/usr/bin/env python3
"""
PDF 拆分脚本（批量按页拆分）
不带参数时，仍读取 input/，输出到 split_pages/。
"""
import argparse
import os
import m_Log
import pdf_ops

enable_log = False
log_path = "运行日志.log"
m_Log.init_logger(enable_file=enable_log, log_path=log_path)


def parse_args():
    parser = argparse.ArgumentParser(description="把 PDF 拆成单页")
    parser.add_argument("--input", default="input", help="PDF 文件或目录，默认 input")
    parser.add_argument("--output", default="split_pages", help="输出目录，默认 split_pages")
    return parser.parse_args()


if __name__ == "__main__":
    args = parse_args()
    input_dir = args.input
    output_dir = args.output

    if not os.path.exists(input_dir):
        os.makedirs(input_dir, exist_ok=True)
        msg = f"输入文件夹不存在，已新建：{input_dir}。请把 PDF 放入该文件夹后重新运行。"
        print(msg)
        m_Log.error(msg)
        raise SystemExit(1)

    os.makedirs(output_dir, exist_ok=True)
    try:
        m_Log.info(f"Start split: input={input_dir}")
        pdf_ops.split_pdfs(input_dir, output_dir, recursive=True, suffix="")
        m_Log.info("所有 PDF 文件已拆分完成！")
        print("所有 PDF 文件已拆分完成！")
    except Exception:
        m_Log.exception(f"Failed split: {input_dir}")
        raise
