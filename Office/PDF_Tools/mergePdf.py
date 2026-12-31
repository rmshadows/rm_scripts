#!/usr/bin/env python3
"""
合并某个文件夹下面的 pdf 文件。
不带参数时，仍使用当前目录下的 input/ 和 output.pdf。
"""
import argparse
import os
import m_Log
import pdf_ops

enable_log = False
log_path = "运行日志.log"
m_Log.init_logger(enable_file=enable_log, log_path=log_path)


def parse_args():
    parser = argparse.ArgumentParser(description="合并文件夹里的 PDF")
    parser.add_argument("--input", default="input", help="输入目录，默认 input")
    parser.add_argument("--output", default="output.pdf", help="输出 PDF，默认 output.pdf")
    parser.add_argument("--bookmark", action="store_true", help="按文件名加书签")
    return parser.parse_args()


if __name__ == "__main__":
    args = parse_args()
    targetDir = args.input
    output = args.output
    if not os.path.exists(targetDir):
        os.makedirs(targetDir, exist_ok=True)
        msg = f"输入PDF文件夹不存在，已新建：{targetDir}。请把 PDF 放入该文件夹后重新运行。"
        m_Log.error(msg)
        raise FileNotFoundError(msg)

    try:
        m_Log.info(f"Start mergePdfs: targetDir={targetDir}, output={output}")
        pdf_ops.merge_pdfs(targetDir, output, add_bookmark=args.bookmark, recursive=True)
        m_Log.info(f"Done mergePdfs: output={output}")
        print("PDF合并完成！")
    except Exception:
        m_Log.exception(f"mergePdfs failed: targetDir={targetDir}, output={output}")
        raise
