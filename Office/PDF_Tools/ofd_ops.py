#!/usr/bin/env python3
"""OFD 转换。查找、下载 ofd-converter，并做常用互转。

转换器来自 https://github.com/zc310/ofd ，不随 PDF 工具一起打包。
"""

from __future__ import annotations

import os
import platform
import shutil
import stat
import subprocess
import sys
import tempfile
import time
import zipfile
from typing import Iterable, List, Optional, Sequence

import m_System
import pdf_ops
from pdf_ops import Cancel, Progress

CONVERTER_VERSION = "v0.3.2"
CONVERTER_HOME = "https://github.com/zc310/ofd"
CONVERTER_RELEASES = "https://github.com/zc310/ofd/releases"
CONVERTER_LATEST = "https://github.com/zc310/ofd/releases/latest"
OFD_FUNCS = ("ofd2pdf", "pdf2ofd", "ofd2img", "ofd2txt", "ofd2docx")
OFD_INPUT_FUNCS = ("ofd2pdf", "ofd2img", "ofd2txt", "ofd2docx")

pdf_ops.DEFAULT_SUFFIX.update({
    "ofd2pdf": ".pdf",
    "pdf2ofd": ".ofd",
    "ofd2img": "_图片",
    "ofd2txt": "_文字",
    "ofd2docx": "_Word",
})


def converter_bin_name() -> str:
    return "ofd-converter.exe" if sys.platform.startswith("win") else "ofd-converter"


def user_converter_dir() -> str:
    if sys.platform.startswith("win"):
        base = os.environ.get("LOCALAPPDATA") or os.path.join(os.path.expanduser("~"), "AppData", "Local")
        return os.path.join(base, "PDF_Tools")
    return os.path.join(os.path.expanduser("~"), ".local", "share", "PDF_Tools")


def user_converter_path() -> str:
    return os.path.join(user_converter_dir(), converter_bin_name())


def _here_dirs() -> List[str]:
    dirs = [os.path.dirname(os.path.abspath(__file__))]
    if getattr(sys, "frozen", False):
        dirs.append(os.path.dirname(os.path.abspath(sys.executable)))
    old = os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "OFD_Tools"))
    dirs.append(old)
    found = []
    for item in dirs:
        if item and item not in found:
            found.append(item)
    return found


def detect_asset() -> str:
    system = sys.platform
    machine = platform.machine().lower()
    if machine in ("x86_64", "amd64"):
        arch = "amd64"
    elif machine in ("aarch64", "arm64"):
        arch = "arm64"
    else:
        raise RuntimeError(f"当前架构没有现成的 ofd-converter：{machine}")
    if system.startswith("win"):
        os_name = "windows"
    elif system == "darwin":
        os_name = "darwin"
    else:
        os_name = "linux"
    return f"ofd-converter-{os_name}-{arch}.zip"


def converter_download_url(version: str = CONVERTER_VERSION) -> str:
    return f"https://github.com/zc310/ofd/releases/download/{version}/{detect_asset()}"


def find_converter() -> Optional[str]:
    env = (os.environ.get("OFD_CONVERTER") or "").strip()
    candidates = []
    if env:
        candidates.append(env)
    which = shutil.which("ofd-converter") or shutil.which("ofd-converter.exe")
    if which:
        candidates.append(which)
    candidates.append(user_converter_path())
    name = converter_bin_name()
    for folder in _here_dirs():
        candidates.append(os.path.join(folder, name))
        candidates.append(os.path.join(folder, "ofd-converter"))
    seen = set()
    for path in candidates:
        if not path or path in seen:
            continue
        seen.add(path)
        if os.path.isfile(path) and os.access(path, os.X_OK if not sys.platform.startswith("win") else os.F_OK):
            return os.path.abspath(path)
    return None


def converter_help_text() -> str:
    try:
        asset = detect_asset()
        url = converter_download_url()
    except Exception:
        asset = "对应系统的 ofd-converter 压缩包"
        url = CONVERTER_LATEST
    dest = user_converter_path()
    name = converter_bin_name()
    return (
        "OFD 相关功能需要 ofd-converter。\n"
        "这不是 Python 包，pip 装不上。\n\n"
        "手动下载步骤：\n"
        f"  1. 打开 {CONVERTER_RELEASES}\n"
        f"  2. 下载 {asset}\n"
        f"  3. 解压，得到 {name}\n"
        f"  4. 把 {name} 放到：\n"
        f"     {dest}\n"
        "  5. 回到窗口再点开始。也可以点「下载转换器」。\n"
        "     已经下载好的压缩包或程序，点「选择本地文件」，窗口会帮你装到上述位置。\n\n"
        f"当前版本：{CONVERTER_VERSION}\n"
        f"直链：{url}\n\n"
        "也可以把转换器加入 PATH。\n"
        "建议安装中文字体，例如 fonts-noto-cjk。\n"
        "电子签章转成 PDF 后一般只保留印章图，不能再验签。\n"
        "需要代理时，在安装依赖窗口里填写。默认不用代理。"
    )


def ensure_converter() -> str:
    path = find_converter()
    if not path:
        raise RuntimeError(converter_help_text())
    return path


def local_download_proxy() -> Optional[str]:
    return pdf_ops.resolve_download_proxy()


def install_converter_from_path(path: str, progress: Progress = None) -> str:
    """把用户选的压缩包或 ofd-converter 装到本工具目录。"""
    path = os.path.abspath(path)
    if not os.path.exists(path):
        raise RuntimeError(f"文件不存在：{path}")
    dest_dir = user_converter_dir()
    dest = user_converter_path()
    os.makedirs(dest_dir, exist_ok=True)
    want = {converter_bin_name().lower(), "ofd-converter", "ofd-converter.exe"}
    tmp_dir = ""

    def pick(root: str) -> Optional[str]:
        fallback = None
        for dirpath, _dirs, files in os.walk(root):
            for name in files:
                lower = name.lower()
                full = os.path.join(dirpath, name)
                if lower in want:
                    return full
                if lower.startswith("ofd-converter") and not lower.endswith((".zip", ".txt", ".md")):
                    fallback = fallback or full
        return fallback

    try:
        extracted = None
        if os.path.isfile(path) and (
            os.path.basename(path).lower() in want or os.path.basename(path).lower().startswith("ofd-converter")
        ) and not path.lower().endswith((".zip", ".tar", ".tar.gz", ".tgz", ".tar.xz", ".tar.bz2")):
            extracted = path
        elif os.path.isdir(path):
            extracted = pick(path)
        elif os.path.isfile(path):
            tmp_dir = tempfile.mkdtemp(prefix="ofd-converter-local-")
            pdf_ops.log(progress, f"正在解开：{path}")
            pdf_ops._extract_archive(path, tmp_dir)
            extracted = pick(tmp_dir)
        if not extracted:
            raise RuntimeError("这里面没有找到 ofd-converter。请选择发布页上的压缩包，或已经解压出来的程序。\n" + converter_help_text())
        shutil.copy2(extracted, dest)
        if not sys.platform.startswith("win"):
            os.chmod(dest, os.stat(dest).st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)
        pdf_ops.log(progress, f"已安装：{dest}")
        return dest
    finally:
        if tmp_dir:
            shutil.rmtree(tmp_dir, ignore_errors=True)


def download_converter(progress: Progress = None, version: str = CONVERTER_VERSION, proxy: Optional[str] = None) -> str:
    url = converter_download_url(version)
    dest_dir = user_converter_dir()
    dest = user_converter_path()
    os.makedirs(dest_dir, exist_ok=True)
    pdf_ops.log(progress, "计划安装到：" + dest)
    pdf_ops.log(progress, f"下载 ofd-converter（{version}）…")
    tmp_dir = tempfile.mkdtemp(prefix="ofd-converter-")
    zip_path = os.path.join(tmp_dir, detect_asset())
    try:
        try:
            pdf_ops.download_file(url, zip_path, progress=progress, proxy=proxy)
        except RuntimeError as exc:
            raise RuntimeError(f"{exc}\n请按下面说明手动下载：\n{converter_help_text()}") from exc
        return install_converter_from_path(zip_path, progress=progress)
    finally:
        shutil.rmtree(tmp_dir, ignore_errors=True)


def list_ext(
    inputs: pdf_ops.PathLike,
    ext: str,
    recursive: bool = False,
    skip_paths: Optional[Iterable[str]] = None,
    skip_suffix: str = "",
) -> List[str]:
    ext = ext.lower() if ext.startswith(".") else f".{ext.lower()}"
    skip = pdf_ops._skip_set(skip_paths)
    sources = pdf_ops._norm_inputs(inputs)
    found: List[str] = []
    seen = set()

    def accept(path: str) -> None:
        if skip_suffix and pdf_ops._stem(path).endswith(skip_suffix):
            return
        if path not in seen and not pdf_ops._should_skip(path, skip, sources):
            found.append(path)
            seen.add(path)

    for path in sources:
        if os.path.isfile(path) and path.lower().endswith(ext):
            accept(os.path.abspath(path))
            continue
        if not os.path.isdir(path):
            raise FileNotFoundError(f"找不到 {ext} 或目录：{path}")
        if recursive:
            walker = os.walk(path)
        else:
            walker = [(path, [], os.listdir(path))]
        for dirpath, dirnames, filenames in walker:
            if recursive:
                dirnames[:] = [name for name in sorted(dirnames) if not name.startswith(".")]
            for name in filenames:
                if name.startswith(".") or not name.lower().endswith(ext):
                    continue
                full = os.path.abspath(os.path.join(dirpath, name))
                if os.path.isfile(full):
                    accept(full)
    return m_System.natsorted(found)


def dest_for(
    src: str,
    output: str,
    suffix: str,
    ext: str,
    single_file_input: bool,
    input_root: Optional[str] = None,
) -> str:
    ext = ext if ext.startswith(".") else f".{ext}"
    src_abs = os.path.abspath(src)
    if single_file_input and output.lower().endswith(ext.lower()):
        dest = os.path.abspath(output)
    else:
        folder = pdf_ops.output_base_dir(src, output)
        if output.lower().endswith(ext.lower()):
            folder = os.path.dirname(os.path.abspath(output)) or "."
        if input_root and os.path.isdir(input_root) and pdf_ops._is_inside(src_abs, input_root):
            rel_dir = os.path.dirname(os.path.relpath(src_abs, os.path.abspath(input_root)))
            if rel_dir and rel_dir != ".":
                folder = os.path.join(folder, rel_dir)
        os.makedirs(folder, exist_ok=True)
        stem_suffix = suffix
        stem = pdf_ops._stem(src)
        if not stem_suffix:
            name = f"{stem}{ext}"
        elif stem_suffix.startswith(".") or stem_suffix.startswith("_"):
            name = f"{stem}{stem_suffix}"
            if not name.lower().endswith(ext.lower()):
                name += ext
        elif stem_suffix.lower().endswith(ext.lower()):
            name = stem_suffix
        else:
            name = stem_suffix + ext
        dest = os.path.join(folder, name)
    if os.path.abspath(dest) == src_abs:
        raise RuntimeError(f"输出不能覆盖原文件：{src}")
    os.makedirs(os.path.dirname(os.path.abspath(dest)) or ".", exist_ok=True)
    return dest


def run_converter(args: Sequence[str], cancel: Cancel = None) -> None:
    conv = ensure_converter()
    cmd = [conv, *args]
    with tempfile.TemporaryFile() as out:
        proc = subprocess.Popen(cmd, stdout=out, stderr=subprocess.STDOUT)
        try:
            while proc.poll() is None:
                pdf_ops.check_cancel(cancel)
                time.sleep(0.2)
        except pdf_ops.Cancelled:
            proc.terminate()
            try:
                proc.wait(timeout=3)
            except subprocess.TimeoutExpired:
                proc.kill()
            raise
        out.seek(0)
        leftover = out.read().decode("utf-8", "replace")
        if proc.returncode:
            detail = leftover.strip() or f"退出码 {proc.returncode}"
            raise RuntimeError(detail)


def _batch_convert(
    files: List[str],
    output: str,
    suffix: str,
    ext: str,
    extra_args: Sequence[str],
    progress: Progress,
    cancel: Cancel,
    recursive_root,
    single: bool,
    label: str,
) -> List[str]:
    written = []

    def work(src: str, index: int, total: int) -> None:
        dest = dest_for(src, output, suffix, ext, single, input_root=recursive_root)
        pdf_ops.log(progress, f"{label}：{os.path.basename(src)}", index - 1, total)
        run_converter([*extra_args, src, dest], cancel=cancel)
        written.append(dest)
        pdf_ops.log(progress, f"完成：{os.path.basename(dest)}", index, total)

    done, failed = pdf_ops._run_batch(files, work, progress, cancel, True)
    if failed and not done:
        raise RuntimeError(f"全部{label}失败：\n" + "\n".join(f"{os.path.basename(p)}：{err}" for p, err in failed))
    if failed:
        pdf_ops.log(progress, "部分失败：\n" + "\n".join(f"{os.path.basename(p)}：{err}" for p, err in failed))
    pdf_ops.log(progress, f"{label}完成：{output}")
    return written


def ofd_to_pdfs(
    inputs: pdf_ops.PathLike,
    output: str,
    progress: Progress = None,
    recursive: bool = False,
    cancel: Cancel = None,
    suffix: str = "",
) -> List[str]:
    ensure_converter()
    files = list_ext(inputs, ".ofd", recursive=recursive, skip_paths=pdf_ops.output_skip_paths(inputs, output))
    if not files:
        raise FileNotFoundError("没有可转换的 OFD")
    single = len(files) == 1 and isinstance(inputs, str) and os.path.isfile(inputs)
    root = inputs if isinstance(inputs, str) else None
    return _batch_convert(
        files, output, suffix, ".pdf", ["--pdf-embed-external-fonts"], progress, cancel, root, single, "OFD 转 PDF"
    )


def pdf_to_ofds(
    inputs: pdf_ops.PathLike,
    output: str,
    progress: Progress = None,
    recursive: bool = False,
    cancel: Cancel = None,
    suffix: str = "",
) -> List[str]:
    ensure_converter()
    files = pdf_ops.list_pdfs(inputs, recursive=recursive, skip_paths=pdf_ops.output_skip_paths(inputs, output))
    if not files:
        raise FileNotFoundError("没有可转换的 PDF")
    single = len(files) == 1 and isinstance(inputs, str) and os.path.isfile(inputs)
    root = inputs if isinstance(inputs, str) else None
    return _batch_convert(files, output, suffix, ".ofd", [], progress, cancel, root, single, "PDF 转 OFD")


def ofd_to_images(
    inputs: pdf_ops.PathLike,
    output: str,
    dpi: int = 150,
    progress: Progress = None,
    recursive: bool = False,
    cancel: Cancel = None,
    suffix: str = "_图片",
) -> List[str]:
    ensure_converter()
    files = list_ext(inputs, ".ofd", recursive=recursive, skip_paths=pdf_ops.output_skip_paths(inputs, output))
    if not files:
        raise FileNotFoundError("没有可转图片的 OFD")
    written = []
    single = len(files) == 1 and isinstance(inputs, str) and os.path.isfile(inputs)
    root = inputs if isinstance(inputs, str) else None

    def work(src: str, index: int, total: int) -> None:
        if single and output:
            dest_dir = os.path.abspath(output)
            if os.path.splitext(dest_dir)[1]:
                dest_dir = os.path.join(os.path.dirname(dest_dir), f"{pdf_ops._stem(src)}{suffix}")
        else:
            folder = pdf_ops.output_base_dir(src, output)
            if root and os.path.isdir(root) and pdf_ops._is_inside(src, root):
                rel_dir = os.path.dirname(os.path.relpath(src, os.path.abspath(root)))
                if rel_dir and rel_dir != ".":
                    folder = os.path.join(folder, rel_dir)
            dest_dir = os.path.join(folder, f"{pdf_ops._stem(src)}{suffix}")
        os.makedirs(dest_dir, exist_ok=True)
        pdf_ops.log(progress, f"OFD 转图片：{os.path.basename(src)}", index - 1, total)
        run_converter(["--dir", "--dpi", str(int(dpi)), "--format", "png", src, dest_dir], cancel=cancel)
        written.append(dest_dir)
        pdf_ops.log(progress, f"完成：{dest_dir}", index, total)

    done, failed = pdf_ops._run_batch(files, work, progress, cancel, True)
    if failed and not done:
        raise RuntimeError("全部 OFD 转图片失败：\n" + "\n".join(f"{os.path.basename(p)}：{err}" for p, err in failed))
    if failed:
        pdf_ops.log(progress, "部分失败：\n" + "\n".join(f"{os.path.basename(p)}：{err}" for p, err in failed))
    pdf_ops.log(progress, f"OFD 转图片完成：{output}")
    return written


def ofd_to_texts(
    inputs: pdf_ops.PathLike,
    output: str,
    progress: Progress = None,
    recursive: bool = False,
    cancel: Cancel = None,
    suffix: str = "_文字",
) -> List[str]:
    ensure_converter()
    files = list_ext(inputs, ".ofd", recursive=recursive, skip_paths=pdf_ops.output_skip_paths(inputs, output))
    if not files:
        raise FileNotFoundError("没有可提取文字的 OFD")
    single = len(files) == 1 and isinstance(inputs, str) and os.path.isfile(inputs)
    root = inputs if isinstance(inputs, str) else None
    return _batch_convert(files, output, suffix, ".txt", [], progress, cancel, root, single, "OFD 提取文字")


def ofd_to_docx(
    inputs: pdf_ops.PathLike,
    output: str,
    progress: Progress = None,
    recursive: bool = False,
    cancel: Cancel = None,
    suffix: str = "_Word",
) -> List[str]:
    ensure_converter()
    files = list_ext(inputs, ".ofd", recursive=recursive, skip_paths=pdf_ops.output_skip_paths(inputs, output))
    if not files:
        raise FileNotFoundError("没有可转 Word 的 OFD")
    single = len(files) == 1 and isinstance(inputs, str) and os.path.isfile(inputs)
    root = inputs if isinstance(inputs, str) else None
    return _batch_convert(files, output, suffix, ".docx", [], progress, cancel, root, single, "OFD 转 Word")
