#!/usr/bin/env python3
"""PDF 工具共用操作。CLI 和 GUI 都走这里，不调用旧 exe。"""

from __future__ import annotations

import os
import shutil
import tempfile
from typing import Callable, Iterable, List, Optional

from PIL import Image
from pypdf import PdfReader, PdfWriter, Transformation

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
        "PDF 转图片、转图片版 PDF 需要 Poppler 里的 pdftoppm。\n"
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


PAPER_SIZES = {
    "A4": (595.276, 841.890),
    "A3": (841.890, 1190.551),
    "A5": (419.528, 595.276),
    "Letter": (612.000, 792.000),
    "Legal": (612.000, 1008.000),
    "Tabloid": (792.000, 1224.000),
}
SIZE_TOLERANCE_PT = 3.0


def _is_inside(child: str, parent: str) -> bool:
    child_abs = os.path.abspath(child)
    parent_abs = os.path.abspath(parent)
    return child_abs == parent_abs or child_abs.startswith(parent_abs + os.sep)


def list_pdfs_tree(path: str, skip_dir: Optional[str] = None) -> List[str]:
    if os.path.isfile(path) and path.lower().endswith(".pdf"):
        return [os.path.abspath(path)]
    if not os.path.isdir(path):
        raise FileNotFoundError(f"找不到 PDF 或目录：{path}")
    found: List[str] = []
    skip = os.path.abspath(skip_dir) if skip_dir else None
    root = os.path.abspath(path)
    for dirpath, dirnames, filenames in os.walk(path):
        dirnames[:] = [name for name in sorted(dirnames) if not name.startswith(".")]
        if skip and _is_inside(dirpath, skip) and os.path.abspath(dirpath) != root:
            dirnames[:] = []
            continue
        for name in filenames:
            if name.startswith(".") or not name.lower().endswith(".pdf"):
                continue
            full = os.path.abspath(os.path.join(dirpath, name))
            if skip and _is_inside(full, skip):
                continue
            found.append(full)
    return m_System.natsorted(found)


def _open_reader(path: str) -> PdfReader:
    reader = PdfReader(path)
    if getattr(reader, "is_encrypted", False):
        try:
            if reader.decrypt("") == 0:
                raise RuntimeError(f"PDF 已加密，无法处理：{path}")
        except Exception as exc:
            raise RuntimeError(f"PDF 可能已加密，无法处理：{path}") from exc
    return reader


def _write_pdf(writer: PdfWriter, dest: str) -> None:
    os.makedirs(os.path.dirname(os.path.abspath(dest)) or ".", exist_ok=True)
    with open(dest, "wb") as handle:
        writer.write(handle)


def _dest_pdf(src: str, input_path: str, output: str, suffix: str = "") -> str:
    src_abs = os.path.abspath(src)
    if os.path.isfile(input_path):
        if output.lower().endswith(".pdf"):
            dest = os.path.abspath(output)
        else:
            os.makedirs(output, exist_ok=True)
            base = os.path.splitext(os.path.basename(src))[0]
            dest = os.path.abspath(os.path.join(output, f"{base}{suffix}.pdf"))
    else:
        rel = os.path.relpath(src_abs, os.path.abspath(input_path))
        dest = os.path.abspath(os.path.join(output, rel))
        if suffix:
            root, ext = os.path.splitext(dest)
            dest = root + suffix + ext
        os.makedirs(os.path.dirname(dest) or ".", exist_ok=True)
    if dest == src_abs:
        raise RuntimeError(f"输出不能覆盖原文件：{src}")
    return dest


def parse_pages(pages: Optional[str], page_count: int) -> List[int]:
    if not pages:
        return list(range(1, page_count + 1))
    numbers = m_PDF.parse_page_numbers(pages)
    if not numbers:
        raise ValueError("没有可用的页码")
    bad = [num for num in numbers if num < 1 or num > page_count]
    if bad:
        raise ValueError(f"页码超出范围：{bad}，这份 PDF 共 {page_count} 页")
    return numbers


def extract_pages_pdf(
    input_path: str,
    output: str,
    pages: Optional[str] = None,
    progress: Progress = None,
) -> List[str]:
    pdfs = list_pdfs(input_path)
    if not pdfs:
        raise FileNotFoundError(f"没有可抽取的 PDF：{input_path}")
    written = []
    for pdf in pdfs:
        dest = _dest_pdf(pdf, input_path, output, suffix="_selected")
        reader = _open_reader(pdf)
        writer = PdfWriter()
        chosen = parse_pages(pages, len(reader.pages))
        for num in chosen:
            writer.add_page(reader.pages[num - 1])
        _write_pdf(writer, dest)
        log(progress, f"抽取 {os.path.basename(pdf)} 第 {', '.join(str(n) for n in chosen)} 页")
        written.append(dest)
    log(progress, f"抽取选页完成：{output}")
    return written


def _paper_key(name: str) -> str:
    key = (name or "A4").strip()
    for item in PAPER_SIZES:
        if item.lower() == key.lower():
            return item
    known = " / ".join(PAPER_SIZES)
    raise ValueError(f"不支持的纸张：{name}（可选 {known}）")


def _target_size(page_w: float, page_h: float, paper: str, orientation: str) -> tuple[float, float]:
    base_w, base_h = PAPER_SIZES[_paper_key(paper)]
    if orientation == "landscape":
        return max(base_w, base_h), min(base_w, base_h)
    if orientation == "portrait":
        return min(base_w, base_h), max(base_w, base_h)
    if page_w >= page_h:
        return max(base_w, base_h), min(base_w, base_h)
    return min(base_w, base_h), max(base_w, base_h)


def resize_one_pdf(input_path: str, output_path: str, paper: str = "A4", orientation: str = "auto") -> None:
    reader = _open_reader(input_path)
    writer = PdfWriter()
    for page in reader.pages:
        if hasattr(page, "transfer_rotation_to_content"):
            try:
                page.transfer_rotation_to_content()
            except Exception:
                pass
        src_w = float(page.mediabox.width)
        src_h = float(page.mediabox.height)
        target_w, target_h = _target_size(src_w, src_h, paper, orientation)
        if abs(src_w - target_w) <= SIZE_TOLERANCE_PT and abs(src_h - target_h) <= SIZE_TOLERANCE_PT:
            writer.add_page(page)
            continue
        blank = writer.add_blank_page(width=target_w, height=target_h)
        scale = min(target_w / src_w, target_h / src_h)
        new_w = src_w * scale
        new_h = src_h * scale
        offset_x = (target_w - new_w) / 2.0
        offset_y = (target_h - new_h) / 2.0
        page.add_transformation(Transformation().scale(scale).translate(offset_x, offset_y))
        blank.merge_page(page)
    _write_pdf(writer, output_path)


def resize_pdfs(
    input_path: str,
    output: str,
    paper: str = "A4",
    orientation: str = "auto",
    progress: Progress = None,
) -> List[str]:
    if orientation not in ("auto", "portrait", "landscape"):
        raise ValueError("方向只支持 auto、portrait、landscape")
    _paper_key(paper)
    pdfs = list_pdfs_tree(input_path, skip_dir=None if os.path.isfile(input_path) else output)
    if not pdfs:
        raise FileNotFoundError(f"没有可调整纸张的 PDF：{input_path}")
    written = []
    for pdf in pdfs:
        dest = _dest_pdf(pdf, input_path, output)
        log(progress, f"统一纸张 {paper}：{os.path.basename(pdf)}")
        resize_one_pdf(pdf, dest, paper=paper, orientation=orientation)
        written.append(dest)
    log(progress, f"统一纸张完成：{output}")
    return written


def make_even_one(input_path: str, output_path: str) -> int:
    reader = _open_reader(input_path)
    writer = PdfWriter()
    for page in reader.pages:
        writer.add_page(page)
    count = len(reader.pages)
    if count <= 0:
        raise RuntimeError(f"PDF 没有页面：{input_path}")
    if count % 2 == 1:
        last = reader.pages[-1]
        writer.add_blank_page(width=float(last.mediabox.width), height=float(last.mediabox.height))
        count += 1
    _write_pdf(writer, output_path)
    return count


def make_even_pdfs(input_path: str, output: str, progress: Progress = None) -> List[str]:
    pdfs = list_pdfs(input_path)
    if not pdfs:
        raise FileNotFoundError(f"没有可补页的 PDF：{input_path}")
    written = []
    for pdf in pdfs:
        dest = _dest_pdf(pdf, input_path, output, suffix="_even")
        reader = _open_reader(pdf)
        before = len(reader.pages)
        after = make_even_one(pdf, dest)
        if after == before:
            log(progress, f"已是偶数页：{os.path.basename(pdf)}（{before} 页）")
        else:
            log(progress, f"补空白页：{os.path.basename(pdf)}（{before} → {after}）")
        written.append(dest)
    log(progress, f"补成偶数页完成：{output}")
    return written


def pdfs_to_image_pdfs(
    input_path: str,
    output: str,
    dpi: int = 300,
    paper: str = "A4",
    orientation: str = "portrait",
    jpeg_quality: int = 90,
    progress: Progress = None,
) -> List[str]:
    ensure_poppler()
    if dpi < 36 or dpi > 1200:
        raise ValueError("DPI 需要在 36 到 1200 之间")
    if orientation not in ("auto", "portrait", "landscape"):
        raise ValueError("方向只支持 auto、portrait、landscape")
    import pdf_to_image_pdf

    pdf_to_image_pdf.paper_points(paper, False)
    pdfs = list_pdfs_tree(input_path, skip_dir=None if os.path.isfile(input_path) else output)
    if not pdfs:
        raise FileNotFoundError(f"没有可转图片版的 PDF：{input_path}")
    written = []
    for pdf in pdfs:
        dest = _dest_pdf(pdf, input_path, output, suffix="_image")
        log(progress, f"转图片版 PDF：{os.path.basename(pdf)}")
        result = pdf_to_image_pdf.process_one({
            "src": pdf,
            "dst": dest,
            "rel": os.path.basename(pdf),
            "before": os.path.getsize(pdf),
            "dpi": dpi,
            "paper": paper,
            "orientation": orientation,
            "jpeg_quality": jpeg_quality,
            "page_threads": max(1, (os.cpu_count() or 1)),
            "max_render_dpi": 600,
        })
        if not result["ok"]:
            raise RuntimeError(result["message"])
        log(progress, result["message"])
        written.append(dest)
    log(progress, f"转图片版 PDF 完成：{output}")
    return written
