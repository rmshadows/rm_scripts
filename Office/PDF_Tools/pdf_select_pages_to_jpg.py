#!/usr/bin/env python3
"""
PDF拆分(每一页),可实现pdf转图片

- targetPdf 可以是：
  1) PDF 文件：直接处理该文件
  2) 文件夹：遍历文件夹下所有 PDF 批处理（仅此模式下：input 不存在就新建并退出）

- outputPdfDir：不存在就直接创建（不退出）

可选：
- JpgMode=True：拆成 JPG；否则拆成单页 PDF
- exportAsPDF=True：把抽取结果重新合成为一个“选页 PDF”
"""

import argparse
import os
import m_PDF
import m_System
import m_Log
import pdf_ops

# ========== 配置区域 ==========
# targetPdf = "1.pdf"
targetPdf = "input"
outputPdfDir = "output"

pages_string = None          # e.g. "2, 3-5"
# JpgMode = False              # True: JPG, False: PDF
JpgMode = True
# 模式选择： "dpi" 或 "size"
renderMode = "dpi"   # ← 用户切换这里
jpgDPI = 300
# 你可以先用这个上限，后面再按效果调(12000-16000)
jpgMaxSize = (14000, None)

exportAsPDF = False
outputPdf = "soutput.pdf"    # 单文件模式输出名
selectedPdfDir = None        # 若指定，把选页结果写成新的 PDF

# 日志配置（脚本内置）
enable_log = False
log_path = "运行日志.log"
# =================================

m_Log.init_logger(enable_file=enable_log, log_path=log_path)


def ensure_output_dir(path: str):
    """output 目录：不存在就直接创建"""
    os.makedirs(path, exist_ok=True)


def ensure_input_dir_create_then_exit(path: str):
    """仅用于“输入是文件夹模式”：不存在就新建，然后报错退出"""
    if not os.path.exists(path):
        os.makedirs(path, exist_ok=True)
        msg = f"输入PDF文件夹不存在，已新建：{path}。请把 PDF 放入该文件夹后重新运行。"
        m_Log.error(msg)
        raise FileNotFoundError(msg)


def split_pages(pdf_path: str, out_dir: str):
    if JpgMode:
        m_PDF.extract_pages_to_jpg(
            pdf_path,
            out_dir,
            pages_string,
            dpi=jpgDPI,
            max_size=jpgMaxSize,
            mode=renderMode
        )
    else:
        m_PDF.extract_pages_to_pdf(pdf_path, out_dir, pages_string)


def export_selected_to_pdf(out_dir: str, out_pdf_path: str):
    """把 out_dir 的选页结果合成为一个 PDF"""
    if not exportAsPDF:
        return

    order_list = []
    if pages_string is not None:
        pages_list = m_PDF.parse_page_numbers(pages_string)
        if JpgMode:
            order_list = [os.path.join(out_dir, f"{i}.jpg") for i in pages_list]
        else:
            order_list = [os.path.join(out_dir, f"{i}.pdf") for i in pages_list]

    if JpgMode:
        if pages_string is None:
            m_PDF.image2pdf(out_dir, out_pdf_path, pdf_resolution=300.0)
        else:
            m_PDF.image2pdf(out_dir, out_pdf_path, order=order_list, pdf_resolution=300.0)
    else:
        if pages_string is None:
            m_PDF.mergePdfs(out_dir, out_pdf_path)
        else:
            m_PDF.mergePdfs(out_dir, out_pdf_path, order_list)


def process_one_pdf(pdf_path: str, out_dir: str, merged_pdf_path: str | None):
    """处理单个 PDF：拆分 +（可选）合并为一个选页 PDF"""
    m_Log.info(f"Start: {pdf_path} -> {out_dir} (jpgMode={JpgMode}, pages={pages_string})")

    os.makedirs(out_dir, exist_ok=True)
    split_pages(pdf_path, out_dir)

    if merged_pdf_path:
        export_selected_to_pdf(out_dir, merged_pdf_path)

    m_Log.info(f"Done: {pdf_path}")


def parse_cli():
    parser = argparse.ArgumentParser(description="PDF 转图片或选页")
    parser.add_argument("--input", default=None, help="PDF 文件或目录，默认用脚本里的 targetPdf")
    parser.add_argument("--output", default=None, help="输出目录，默认 output")
    parser.add_argument("--pages", default=None, help='页码，例如 "2, 3-5"。默认全部')
    parser.add_argument("--dpi", type=int, default=None, help="DPI，默认 300")
    parser.add_argument("--pdf", action="store_true", help="拆成单页 PDF，不转图片")
    parser.add_argument("--export-pdf", default=None, help="把选中的页合成一个新 PDF。单文件时是输出文件，目录时是输出目录")
    parser.add_argument("--setup", action="store_true", help="Windows 上下载 Poppler 到用户目录")
    parser.add_argument("--proxy", default="", help="下载代理，例如 10808 或 http://127.0.0.1:10808")
    return parser.parse_args()


if __name__ == '__main__':
    cli = parse_cli()
    if cli.setup:
        if os.name == "nt":
            try:
                path = pdf_ops.download_poppler(proxy=cli.proxy or None)
            except Exception as exc:
                print(exc)
                raise SystemExit(1)
            print(f"Poppler 就绪：{path}")
            raise SystemExit(0)
        if pdf_ops.find_pdftoppm():
            print(f"Poppler 已就绪：{pdf_ops.find_pdftoppm()}")
            raise SystemExit(0)
        print(pdf_ops.poppler_help_text())
        raise SystemExit(1)
    if cli.input:
        targetPdf = cli.input
    if cli.output:
        outputPdfDir = cli.output
    if cli.pages:
        pages_string = cli.pages
    if cli.dpi:
        jpgDPI = cli.dpi
    if cli.pdf:
        JpgMode = False
    if cli.export_pdf:
        selectedPdfDir = cli.export_pdf
        exportAsPDF = False
        JpgMode = False
    if selectedPdfDir:
        pdf_ops.extract_pages_pdf(targetPdf, selectedPdfDir, pages=pages_string, recursive=True, suffix="_选页")
        print("选页 PDF 已写出！")
        raise SystemExit(0)
    if JpgMode:
        try:
            pdf_ops.ensure_poppler()
        except RuntimeError as exc:
            print(exc)
            raise SystemExit(1)

    # ========= 单文件模式 =========
    if targetPdf.lower().endswith(".pdf"):
        # ✅ output：没有就创建（不退出）
        ensure_output_dir(outputPdfDir)
        if not os.path.isfile(targetPdf):
            msg = f"目标PDF文件不存在：{targetPdf}"
            m_Log.error(msg)
            raise FileNotFoundError(msg)

        try:
            merged_path = outputPdf if exportAsPDF else None
            process_one_pdf(targetPdf, outputPdfDir, merged_path)
            print("处理完成！")
        except Exception:
            m_Log.exception(f"Failed single file: {targetPdf}")
            raise

    # ========= 输入为文件夹：批处理模式（仅此模式下 input 不存在则新建并退出）=========
    else:
        ensure_input_dir_create_then_exit(targetPdf)
        # ✅ output：没有就创建（不退出）
        ensure_output_dir(outputPdfDir)
        pdffs = m_System.getSuffixFile("pdf", targetPdf, False)
        if not pdffs:
            msg = f"目录中未找到 PDF：{targetPdf}"
            m_Log.error(msg)
            raise FileNotFoundError(msg)

        for pdff in pdffs:
            try:
                pdfn = m_System.getFileNameOrDirectoryName(pdff)
                out_dir = os.path.join(outputPdfDir, pdfn)

                # 批处理的合并文件名：在原 PDF 同目录下生成 selected-xxx.pdf（你原来的行为）
                merged_path = m_System.editFilename(pdff, None, prefix="selected-") if exportAsPDF else None

                process_one_pdf(pdff, out_dir, merged_path)
            except Exception:
                m_Log.exception(f"Failed batch file: {pdff}")
                continue

        print("批处理完成！")