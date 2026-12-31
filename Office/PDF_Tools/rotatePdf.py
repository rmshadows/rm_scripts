#!/usr/bin/env python3
"""
PDF文件旋转（支持方向 / 输出目录 / 是否删除原文件）
不带参数时，仍读取当前目录下的 input/。
"""

import os
import argparse
import m_Log
import pdf_ops

# ============================================================
# 默认配置
# ============================================================

targetDir = "input"
rotation_angle = 270


# ============================================================
# 参数解析
# ============================================================

parser = argparse.ArgumentParser(add_help=False)

parser.add_argument("direction", nargs="?", default=None)
parser.add_argument("-i", "--input", dest="input_dir", default=None)
parser.add_argument("-o", "--output", dest="output_dir", default=None)
parser.add_argument("-d", "--delete", action="store_true")

args = parser.parse_args()

# 方向
if args.direction:
    arg = args.direction.lower()
    if arg == "r":
        rotation_angle = 90
    elif arg == "l":
        rotation_angle = 270
    elif arg == "u":
        rotation_angle = 180
    else:
        raise ValueError("仅支持 r / l / u")

output_dir = args.output_dir
delete_original = args.delete


# ============================================================
# 日志
# ============================================================

enable_log = False
log_path = "运行日志.log"
m_Log.init_logger(enable_file=enable_log, log_path=log_path)


# ============================================================
# 主程序
# ============================================================

if __name__ == '__main__':
    if args.input_dir:
        targetDir = args.input_dir

    if not os.path.exists(targetDir):
        os.makedirs(targetDir, exist_ok=True)
        raise FileNotFoundError(f"请放入PDF：{targetDir}")

    try:
        m_Log.info(f"Start: dir={targetDir}, angle={rotation_angle}")
        pdf_ops.rotate_pdfs(
            targetDir,
            rotation_angle,
            output_dir=output_dir,
            delete_original=delete_original,
            recursive=True,
            suffix="" if output_dir else "_旋转",
        )
        m_Log.info("Done")
        print("PDF旋转完成！")

    except Exception:
        m_Log.exception("rotate failed")
        raise
