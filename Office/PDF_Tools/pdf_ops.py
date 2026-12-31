#!/usr/bin/env python3
"""PDF 工具共用操作。CLI 和 GUI 都走这里，不调用旧 exe。"""

from __future__ import annotations

import os
import shutil
import tempfile
from typing import Callable, Iterable, List, Optional

from PIL import Image

import m_PDF
import m_System

Progress = Optional[Callable[[str], None]]

POPPLER_HOME = "https://poppler.freedesktop.org/"
POPPLER_RELEASES = "https://poppler.freedesktop.org/releases.html"
POPPLER_WINDOWS = "https://github.com/oschwartz10612/poppler-windows/releases"
PDF2IMAGE_INSTALL = "https://pdf2image.readthedocs.io/en/latest/installation.html"


def log(progress: Progress, message: str) -> None:
    if progress:
        progress(message)
    else:
        print(message)


def find_pdftoppm() -> Optional[str]:
    return shutil.which("pdftoppm")


def poppler_help_text() -> str:
    return (
        "PDF 转图片需要 Poppler 里的 pdftoppm。\n"
        "这不是 Python 包，pip 装不上。\n\n"
        f"官网：{POPPLER_HOME}\n"
        f"源码下载：{POPPLER_RELEASES}\n\n"
        "Linux（Debian / Ubuntu）：\n"
        "  sudo apt install poppler-utils\n\n"
        "Windows：\n"
        f"  {POPPLER_WINDOWS}\n"
        "  下载后把 bin 目录加到 PATH，再运行 pdftoppm -h 检查。\n\n"
        "macOS：\n"
        "  brew install poppler\n\n"
        f"安装说明：{PDF2IMAGE_INSTALL}"
    )


def ensure_poppler() -> None:
    if not find_pdftoppm():
        raise RuntimeError(poppler_help_text())


def list_pdfs(path: str) -> List[str]:
    if os.path.isfile(path) and path.lower().endswith(".pdf"):
        return [os.path.abspath(path)]
    if not os.path.isdir(path):
        raise FileNotFoundError(f"找不到 PDF 或目录：{path}")
    files = m_System.getSuffixFile("pdf", path, False)
    files = [os.path.abspath(item) for item in files]
    return m_System.natsorted(files)


def merge_pdfs(input_dir: str, output_pdf: str, add_bookmark: bool = False, progress: Progress = None) -> str:
    if not os.path.isdir(input_dir):
        raise FileNotFoundError(f"合并需要一个放着 PDF 的文件夹：{input_dir}")
    pdfs = list_pdfs(input_dir)
    if not pdfs:
        raise FileNotFoundError(f"目录里没有 PDF：{input_dir}")
    os.makedirs(os.path.dirname(os.path.abspath(output_pdf)) or ".", exist_ok=True)
    log(progress, f"合并 {len(pdfs)} 个 PDF")
    m_PDF.mergePdfs(input_dir, output_pdf, filepathOrder=pdfs, add_bookmark=add_bookmark)
    log(progress, f"合并完成：{output_pdf}")
    return output_pdf


def split_pdfs(input_path: str, output_dir: str, progress: Progress = None) -> List[str]:
    pdfs = list_pdfs(input_path)
    if not pdfs:
        raise FileNotFoundError(f"没有可拆分的 PDF：{input_path}")
    os.makedirs(output_dir, exist_ok=True)
    done = []
    for pdf in pdfs:
        log(progress, f"拆分：{os.path.basename(pdf)}")
        m_PDF.batch_split_pdf(pdf, output_dir)
        done.append(pdf)
    log(progress, f"拆分完成：{output_dir}")
    return done


def rotate_one(input_pdf: str, output_pdf: str, angle: int) -> None:
    reader = m_PDF.PdfReader(input_pdf)
    writer = m_PDF.PdfWriter()
    for page in reader.pages:
        page.rotate(angle)
        writer.add_page(page)
    os.makedirs(os.path.dirname(os.path.abspath(output_pdf)) or ".", exist_ok=True)
    with open(output_pdf, "wb") as handle:
        writer.write(handle)


def rotate_pdfs(
    input_path: str,
    angle: int,
    output_dir: Optional[str] = None,
    delete_original: bool = False,
    progress: Progress = None,
) -> List[str]:
    if angle not in (90, 180, 270):
        raise ValueError("旋转角度只支持 90、180、270")
    pdfs = list_pdfs(input_path)
    if not pdfs:
        raise FileNotFoundError(f"没有可旋转的 PDF：{input_path}")
    written = []
    for pdf in pdfs:
        base = os.path.basename(pdf)
        if output_dir:
            os.makedirs(output_dir, exist_ok=True)
            dest = os.path.join(output_dir, base)
        elif delete_original:
            dest = pdf + ".rotating.pdf"
        else:
            dest = os.path.join(os.path.dirname(pdf), f"rotated_{base}")
        log(progress, f"旋转 {angle}°：{base}")
        rotate_one(pdf, dest, angle)
        if delete_original and not output_dir:
            os.replace(dest, pdf)
            dest = pdf
        elif delete_original and output_dir:
            os.remove(pdf)
        written.append(dest)
    log(progress, "旋转完成")
    return written


def _convert_image_to_jpg(src: str, dst: str) -> None:
    with Image.open(src) as img:
        if img.mode in ("RGBA", "P"):
            img = img.convert("RGB")
        elif img.mode != "RGB":
            img = img.convert("RGB")
        img.save(dst, "JPEG")


def images_to_pdf(
    input_dir: str,
    output_pdf: str,
    add_bookmark: bool = True,
    progress: Progress = None,
) -> str:
    if not os.path.isdir(input_dir):
        raise FileNotFoundError(f"找不到图片目录：{input_dir}")
    images: List[str] = []
    for ext in ("png", "jpg", "jpeg"):
        images.extend(m_System.getSuffixFile(ext, input_dir, False))
    images = m_System.natsorted(images)
    if not images:
        raise FileNotFoundError(f"目录里没有 png/jpg/jpeg：{input_dir}")

    tmp = tempfile.mkdtemp(prefix="pdftools-img-")
    try:
        converted = []
        for index, src in enumerate(images, 1):
            dst = os.path.join(tmp, f"{index:04d}.jpg")
            log(progress, f"准备图片：{os.path.basename(src)}")
            ext = os.path.splitext(src)[1].lower()
            if ext in (".jpg", ".jpeg"):
                with Image.open(src) as img:
                    if img.mode != "RGB":
                        _convert_image_to_jpg(src, dst)
                    else:
                        shutil.copy2(src, dst)
            else:
                _convert_image_to_jpg(src, dst)
            converted.append(dst)
        os.makedirs(os.path.dirname(os.path.abspath(output_pdf)) or ".", exist_ok=True)
        log(progress, f"合成 PDF：{len(converted)} 页")
        m_PDF.image2pdf(tmp, output_pdf, content=add_bookmark, order=converted, removePngJpeg=False)
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    log(progress, f"图片转 PDF 完成：{output_pdf}")
    return output_pdf


def pdf_to_images(
    input_path: str,
    output_dir: str,
    pages: Optional[str] = None,
    dpi: int = 300,
    progress: Progress = None,
) -> str:
    ensure_poppler()
    pdfs = list_pdfs(input_path)
    if not pdfs:
        raise FileNotFoundError(f"没有可转图片的 PDF：{input_path}")
    os.makedirs(output_dir, exist_ok=True)
    for pdf in pdfs:
        name = os.path.splitext(os.path.basename(pdf))[0]
        dest = output_dir if len(pdfs) == 1 and os.path.isfile(input_path) else os.path.join(output_dir, name)
        os.makedirs(dest, exist_ok=True)
        log(progress, f"转图片：{os.path.basename(pdf)}")
        m_PDF.extract_pages_to_jpg(pdf, dest, pages, dpi=dpi, max_size=None, mode="dpi")
    log(progress, f"PDF 转图片完成：{output_dir}")
    return output_dir
