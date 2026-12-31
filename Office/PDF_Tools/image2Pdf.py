#!/usr/bin/env python3
"""
图片转 PDF。
不带参数时，仍读取 input/，输出 output.pdf。
"""
import argparse
import os
import m_Log
import pdf_ops

enable_log = False
log_path = "运行日志.log"
m_Log.init_logger(enable_file=enable_log, log_path=log_path)


def parse_args():
    parser = argparse.ArgumentParser(description="把图片合成 PDF")
    parser.add_argument("--input", default="input", help="图片目录，默认 input")
    parser.add_argument("--output", default="output.pdf", help="输出 PDF，默认 output.pdf")
    return parser.parse_args()


if __name__ == "__main__":
    args = parse_args()
    imageDir = args.input
    output = args.output
    if not os.path.exists(imageDir):
        os.makedirs(imageDir, exist_ok=True)
        msg = f"输入图片文件夹不存在，已新建：{imageDir}。请把图片放入该文件夹后重新运行。"
        m_Log.error(msg)
        raise FileNotFoundError(msg)

    try:
        m_Log.info(f"Start image2pdf: imageDir={imageDir}, output={output}")
        pdf_ops.images_to_pdf(imageDir, output, recursive=True)
        m_Log.info(f"Done image2pdf: output={output}")
        print("图片转 PDF 完成！")
    except Exception:
        m_Log.exception(f"image2pdf failed: imageDir={imageDir}, output={output}")
        raise
