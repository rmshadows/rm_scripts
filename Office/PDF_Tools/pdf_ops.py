#!/usr/bin/env python3
"""PDF 工具共用操作。CLI 和 GUI 都走这里，不调用旧 exe。"""

from __future__ import annotations

import os
import shutil
import stat
import subprocess
import sys
import tarfile
import tempfile
import urllib.error
import urllib.request
import zipfile
from typing import Callable, Iterable, List, Optional, Sequence, Union


def _child_env_without_bundle(env: Optional[dict] = None) -> dict:
    """打包程序的 LD_LIBRARY_PATH 会盖住系统 Poppler。调用 pdfinfo 时改用系统库。"""
    cleaned = os.environ.copy() if env is None else dict(env)
    if not getattr(sys, "frozen", False):
        return cleaned
    mei = getattr(sys, "_MEIPASS", "") or ""
    kept = []
    for part in cleaned.get("LD_LIBRARY_PATH", "").split(":"):
        if not part:
            continue
        if mei and (part == mei or part.startswith(mei + os.sep)):
            continue
        kept.append(part)
    if kept:
        cleaned["LD_LIBRARY_PATH"] = ":".join(kept)
    else:
        cleaned.pop("LD_LIBRARY_PATH", None)
    return cleaned


def _install_frozen_child_env() -> None:
    if not getattr(sys, "frozen", False) or getattr(subprocess, "_pdftools_child_env", False):
        return
    original = subprocess.Popen

    class _Popen(original):
        def __init__(self, *args, **kwargs):
            kwargs["env"] = _child_env_without_bundle(kwargs.get("env"))
            super().__init__(*args, **kwargs)

    subprocess.Popen = _Popen
    subprocess._pdftools_child_env = True


_install_frozen_child_env()

from PIL import Image
from pypdf import PdfReader, PdfWriter, Transformation
from pdf2image import convert_from_path

import m_PDF
import m_System

Progress = Optional[Callable[..., None]]
Cancel = Optional[Callable[[], bool]]
PathLike = Union[str, Sequence[str]]

POPPLER_HOME = "https://poppler.freedesktop.org/"
POPPLER_RELEASES = "https://poppler.freedesktop.org/releases.html"
POPPLER_WINDOWS = "https://github.com/oschwartz10612/poppler-windows/releases"
POPPLER_WINDOWS_VERSION = "v26.09.0-0"
POPPLER_WINDOWS_ZIP = "Release-26.09.0-0.zip"
POPPLER_WINDOWS_URL = (
    f"https://github.com/oschwartz10612/poppler-windows/releases/download/"
    f"{POPPLER_WINDOWS_VERSION}/{POPPLER_WINDOWS_ZIP}"
)
PDF2IMAGE_INSTALL = "https://pdf2image.readthedocs.io/en/latest/installation.html"

PAPER_SIZES = {
    "A4": (595.276, 841.890),
    "A3": (841.890, 1190.551),
    "A5": (419.528, 595.276),
    "Letter": (612.000, 792.000),
    "Legal": (612.000, 1008.000),
    "Tabloid": (792.000, 1224.000),
}
SIZE_TOLERANCE_PT = 3.0
DPI_MIN = 36
DPI_MAX = 2400
IMAGE_EXTS = (".png", ".jpg", ".jpeg")

DEFAULT_SUFFIX = {
    "merge": "合并.pdf",
    "img2pdf": "图片.pdf",
    "extract": "_选页",
    "rotate": "_旋转",
    "papersize": "_A4",
    "even": "_偶数页",
    "imagepdf": "_图片版",
    "split": "_单页",
    "pdf2img": "_图片",
    "password": "_加密",
}


class Cancelled(RuntimeError):
    """用户请求停止。"""


def log(progress: Progress, message: str, current: Optional[int] = None, total: Optional[int] = None) -> None:
    if progress:
        try:
            progress(message, current, total)
        except TypeError:
            progress(message)
    else:
        print(message)


def check_cancel(cancel: Cancel) -> None:
    if cancel and cancel():
        raise Cancelled("已停止")


def user_tools_dir() -> str:
    if sys.platform.startswith("win"):
        base = os.environ.get("LOCALAPPDATA") or os.path.join(os.path.expanduser("~"), "AppData", "Local")
        return os.path.join(base, "PDF_Tools")
    return os.path.join(os.path.expanduser("~"), ".local", "share", "PDF_Tools")


def user_poppler_dir() -> str:
    return os.path.join(user_tools_dir(), "poppler")


def user_config_dir() -> str:
    return os.path.join(os.path.expanduser("~"), ".config", "PDF_Tools")


def leftover_paths() -> List[str]:
    found = []
    for path in (user_tools_dir(), user_config_dir()):
        if os.path.exists(path):
            found.append(path)
    return found


def format_size(num: int) -> str:
    value = float(max(0, num))
    for unit in ("B", "KB", "MB", "GB"):
        if value < 1024 or unit == "GB":
            if unit == "B":
                return f"{int(value)} {unit}"
            return f"{value:.1f} {unit}"
        value /= 1024
    return f"{num} B"


def path_size(path: str) -> int:
    if os.path.isfile(path):
        return os.path.getsize(path)
    total = 0
    if not os.path.isdir(path):
        return 0
    for dirpath, _dirnames, filenames in os.walk(path):
        for name in filenames:
            item = os.path.join(dirpath, name)
            try:
                total += os.path.getsize(item)
            except OSError:
                pass
    return total


def local_data_report() -> str:
    lines = ["当前本机存储的数据：", ""]
    roots = (
        ("下载和自动安装的依赖", user_tools_dir()),
        ("窗口设置", user_config_dir()),
    )
    any_data = False
    for title, root in roots:
        lines.append(f"{title}：{root}")
        if not os.path.exists(root):
            lines.append("  （还没有）")
            lines.append("")
            continue
        any_data = True
        lines.append(f"  合计 {format_size(path_size(root))}")
        try:
            names = sorted(os.listdir(root))
        except OSError as exc:
            lines.append(f"  无法读取：{exc}")
            lines.append("")
            continue
        if not names:
            lines.append("  （空目录）")
        for name in names:
            item = os.path.join(root, name)
            kind = "目录" if os.path.isdir(item) else "文件"
            lines.append(f"  {kind}  {name}  {format_size(path_size(item))}")
        lines.append("")
    if not any_data:
        lines.append("现在没有本机数据。")
    lines.append("这些数据可以清除。不会动你的 PDF。")
    return "\n".join(lines).rstrip() + "\n"


def cleanup_help_text() -> str:
    lines = [
        "PDF 工具会在本机留下这些数据，不用时可以清掉：",
        f"  下载和自动安装的依赖：{user_tools_dir()}",
        f"  窗口设置：{user_config_dir()}",
        "清理不会动你的 PDF，也不会卸载系统里用 apt 装的 Poppler。",
        "程序本身在你解压或下载的那个文件夹里，删掉那个文件夹即可。",
    ]
    return "\n".join(lines)


def cleanup_user_data() -> List[str]:
    removed = []
    for path in (user_tools_dir(), user_config_dir()):
        if os.path.isdir(path):
            shutil.rmtree(path)
            removed.append(path)
        elif os.path.isfile(path):
            os.remove(path)
            removed.append(path)
    return removed


def cleanup_cli(yes: bool) -> int:
    print(cleanup_help_text())
    paths = leftover_paths()
    if not paths:
        print("当前没有这些目录。")
        return 0
    print("将删除：")
    for path in paths:
        print(f"  {path}")
    if not yes:
        print("确认后重新运行，并加上 --yes。")
        return 1
    for path in cleanup_user_data():
        print(f"已删除：{path}")
    return 0


def pdftoppm_name() -> str:
    return "pdftoppm.exe" if sys.platform.startswith("win") else "pdftoppm"


def normalize_proxy(text: Optional[str]) -> Optional[str]:
    value = (text or "").strip()
    if not value:
        return None
    if value.isdigit():
        port = int(value)
        if port < 1 or port > 65535:
            return None
        return f"http://127.0.0.1:{port}"
    if "://" not in value:
        value = "http://" + value
    return value


def resolve_download_proxy(user_proxy: Optional[str] = None) -> Optional[str]:
    return normalize_proxy(user_proxy)


def download_env(proxy: Optional[str] = None) -> dict:
    env = os.environ.copy()
    for key in ("http_proxy", "https_proxy", "HTTP_PROXY", "HTTPS_PROXY", "all_proxy", "ALL_PROXY"):
        env.pop(key, None)
    chosen = resolve_download_proxy(proxy)
    if chosen:
        env["http_proxy"] = chosen
        env["https_proxy"] = chosen
        env["HTTP_PROXY"] = chosen
        env["HTTPS_PROXY"] = chosen
    return env


def urlopen_download(url: str, timeout: int = 60, proxy: Optional[str] = None):
    chosen = resolve_download_proxy(proxy)
    if chosen:
        opener = urllib.request.build_opener(
            urllib.request.ProxyHandler({"http": chosen, "https": chosen})
        )
        return opener.open(url, timeout=timeout)
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    return opener.open(url, timeout=timeout)


def download_file(url: str, dest: str, progress: Progress = None, proxy: Optional[str] = None) -> None:
    chosen = resolve_download_proxy(proxy)
    log(progress, url)
    if chosen:
        log(progress, f"下载走代理：{chosen}")
    try:
        with urlopen_download(url, timeout=60, proxy=proxy) as resp, open(dest, "wb") as out:
            total = int(resp.headers.get("Content-Length") or 0)
            done = 0
            while True:
                chunk = resp.read(1024 * 256)
                if not chunk:
                    break
                out.write(chunk)
                done += len(chunk)
                if total:
                    log(progress, f"已下载 {done // (1024 * 1024)} / {total // (1024 * 1024)} MB", done, total)
    except urllib.error.URLError as exc:
        raise RuntimeError(f"下载失败：{exc}") from exc


def _find_named_file(root: str, names: Sequence[str]) -> Optional[str]:
    want = {name.lower() for name in names}
    if not os.path.isdir(root):
        return None
    for dirpath, _dirnames, filenames in os.walk(root):
        for name in filenames:
            if name.lower() in want:
                return os.path.abspath(os.path.join(dirpath, name))
    return None


def find_pdftoppm() -> Optional[str]:
    which = shutil.which("pdftoppm") or shutil.which("pdftoppm.exe")
    if which:
        return which
    return _find_named_file(user_poppler_dir(), ("pdftoppm", "pdftoppm.exe"))


def poppler_bin_dir() -> Optional[str]:
    path = find_pdftoppm()
    return os.path.dirname(path) if path else None


def poppler_help_text() -> str:
    dest = user_poppler_dir()
    lines = [
        "PDF 转图片、转图片版 PDF 需要 Poppler 里的 pdftoppm。",
        "这不是 Python 包，pip 装不上。",
        "",
        "手动下载后放到这里，窗口就能找到：",
        f"  {dest}",
        f"  需要能找到 {pdftoppm_name()}",
        "",
    ]
    if sys.platform.startswith("win"):
        lines.extend([
            "Windows 手动步骤：",
            f"  1. 打开 {POPPLER_WINDOWS}",
            f"  2. 下载 {POPPLER_WINDOWS_ZIP}",
            "  3. 解压，找到里面的 pdftoppm.exe",
            f"  4. 把整个解压目录放到：{dest}",
            "     或者点「下载 Poppler」，窗口会下载并放到上述目录。",
            "     已经下载好的压缩包，点「选择本地文件」，窗口会帮你装到上述目录。",
            "  5. 回到窗口再点开始。不用改 PATH。",
            "",
            f"直链：{POPPLER_WINDOWS_URL}",
        ])
    elif sys.platform == "darwin":
        lines.extend([
            "macOS：",
            "  把 pdftoppm 放到上述目录。",
            "  已经下载好的压缩包或文件夹，点「选择本地文件」，窗口会帮你装到上述目录。",
        ])
    else:
        lines.extend([
            "Linux：",
            "  apt 仓库里有 poppler-utils 时，窗口会先用 apt 安装。这时会要管理员密码。",
            "  apt 不成，再下载到上述用户目录。",
            "  已经下载好的压缩包或文件夹，点「选择本地文件」，窗口会帮你装到上述目录。",
        ])
    lines.extend([
        "",
        f"官网：{POPPLER_HOME}",
        f"源码下载：{POPPLER_RELEASES}",
        f"安装说明：{PDF2IMAGE_INSTALL}",
        "",
        "需要代理时，在安装依赖窗口里填写。默认不用代理。",
    ])
    return "\n".join(lines)


def _extract_archive(archive: str, dest: str) -> None:
    lower = archive.lower()
    if lower.endswith(".zip"):
        with zipfile.ZipFile(archive) as zf:
            zf.extractall(dest)
        return
    if lower.endswith((".tar", ".tar.gz", ".tgz", ".tar.xz", ".tar.bz2")):
        with tarfile.open(archive) as tf:
            tf.extractall(dest)
        return
    raise RuntimeError("请选择 zip 或 tar 压缩包，或者已经解压出来的程序。")


def _poppler_root_from(found: str, extract_root: str) -> str:
    src_root = os.path.dirname(found)
    extract_abs = os.path.abspath(extract_root)
    while os.path.abspath(os.path.dirname(src_root)) != extract_abs:
        parent = os.path.dirname(src_root)
        if parent == src_root:
            break
        src_root = parent
    if os.path.abspath(src_root) == extract_abs:
        src_root = os.path.dirname(found)
    return src_root


def install_poppler_from_path(path: str, progress: Progress = None) -> str:
    """把用户选的压缩包、目录或 pdftoppm 装到本工具的 Poppler 目录。"""
    path = os.path.abspath(path)
    if not os.path.exists(path):
        raise RuntimeError(f"文件不存在：{path}")
    dest_dir = user_poppler_dir()
    names = ("pdftoppm.exe", "pdftoppm")
    tmp_dir = ""
    try:
        if os.path.isdir(path):
            search_root = path
        elif os.path.isfile(path) and os.path.basename(path).lower() in names:
            search_root = os.path.dirname(path)
        elif os.path.isfile(path):
            tmp_dir = tempfile.mkdtemp(prefix="poppler-local-")
            log(progress, f"正在解开：{path}")
            _extract_archive(path, tmp_dir)
            search_root = tmp_dir
        else:
            raise RuntimeError(f"不能识别这个文件：{path}")
        found = _find_named_file(search_root, names)
        if not found and os.path.isfile(path) and os.path.basename(path).lower() in {n.lower() for n in names}:
            found = path
        if not found:
            raise RuntimeError("这里面没有找到 pdftoppm。请选择 Poppler 压缩包，或含有 pdftoppm 的文件夹。\n" + poppler_help_text())
        src_root = _poppler_root_from(found, search_root)
        os.makedirs(os.path.dirname(dest_dir), exist_ok=True)
        if os.path.isdir(dest_dir):
            shutil.rmtree(dest_dir)
        shutil.copytree(src_root, dest_dir)
        exe = _find_named_file(dest_dir, names)
        if not exe:
            raise RuntimeError("已经复制，但仍找不到 pdftoppm。\n" + poppler_help_text())
        if not sys.platform.startswith("win"):
            os.chmod(exe, os.stat(exe).st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)
        log(progress, f"已安装：{exe}")
        return exe
    finally:
        if tmp_dir:
            shutil.rmtree(tmp_dir, ignore_errors=True)


def apt_package_available(name: str) -> bool:
    if not shutil.which("apt-cache"):
        return False
    try:
        subprocess.check_call(
            ["apt-cache", "show", name],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        return True
    except (subprocess.SubprocessError, OSError):
        return False


def apt_install(packages: List[str], progress: Progress = None) -> None:
    if not packages:
        return
    if not shutil.which("apt-get"):
        raise RuntimeError("没有 apt-get。")
    cmd = ["apt-get", "install", "-y", *packages]
    if hasattr(os, "geteuid") and os.geteuid() != 0:
        if not shutil.which("pkexec"):
            raise RuntimeError("请运行：sudo apt install " + " ".join(packages))
        cmd = ["pkexec", "env", "DEBIAN_FRONTEND=noninteractive", *cmd]
    env = os.environ.copy()
    env["DEBIAN_FRONTEND"] = "noninteractive"
    log(progress, "apt 安装：" + " ".join(packages))
    try:
        subprocess.check_call(cmd, env=env)
    except (subprocess.SubprocessError, OSError) as exc:
        raise RuntimeError(f"apt 安装失败：{exc}") from exc


def _download_env(proxy: Optional[str] = None) -> dict:
    return download_env(proxy)


def _poppler_deb_packages() -> List[str]:
    packages = ["poppler-utils", "poppler-data"]
    try:
        out = subprocess.check_output(
            ["apt-cache", "depends", "--important", "poppler-utils"],
            text=True,
            stderr=subprocess.DEVNULL,
        )
    except (subprocess.SubprocessError, OSError):
        packages.append("libpoppler147")
        return packages
    for line in out.splitlines():
        text = line.strip()
        if "libpoppler" in text and ":" in text:
            name = text.split(":", 1)[1].strip()
            if name and name not in packages:
                packages.append(name)
    return packages


def _write_poppler_wrapper(dest_dir: str, name: str, real_bin: str) -> str:
    wrapper = os.path.join(dest_dir, name)
    binary = os.path.join(dest_dir, name + ".bin")
    shutil.copy2(real_bin, binary)
    os.chmod(binary, os.stat(binary).st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)
    with open(wrapper, "w", encoding="utf-8") as handle:
        handle.write(
            "#!/bin/sh\n"
            'HERE=$(CDPATH= cd -- "$(dirname "$0")" && pwd)\n'
            'export LD_LIBRARY_PATH="$HERE/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"\n'
            'if [ -d "$HERE/share/poppler" ]; then\n'
            '  export POPPLER_DATADIR="$HERE/share/poppler"\n'
            "fi\n"
            f'exec "$HERE/{name}.bin" "$@"\n'
        )
    os.chmod(wrapper, os.stat(wrapper).st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)
    return wrapper


def download_poppler_linux(progress: Progress = None, proxy: Optional[str] = None) -> str:
    if not shutil.which("apt-get") or not shutil.which("dpkg-deb"):
        raise RuntimeError("这台电脑没法自动下载 Poppler。请选择已经下载的本地文件，窗口会装到用户目录。\n" + poppler_help_text())
    dest_dir = user_poppler_dir()
    log(progress, "正在下载 Poppler 到用户目录…")
    tmp_dir = tempfile.mkdtemp(prefix="poppler-deb-")
    extract_dir = os.path.join(tmp_dir, "extract")
    os.makedirs(extract_dir, exist_ok=True)
    try:
        packages = _poppler_deb_packages()
        env = _download_env(proxy)
        for package in packages:
            log(progress, f"下载 {package}")
            try:
                subprocess.check_call(
                    ["apt-get", "download", package],
                    cwd=tmp_dir,
                    env=env,
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.PIPE,
                )
            except subprocess.CalledProcessError as exc:
                if package == "poppler-data":
                    continue
                detail = (exc.stderr or b"").decode("utf-8", errors="replace").strip()
                raise RuntimeError(f"下载 {package} 失败。{detail}\n请选择已经下载的本地文件。") from exc
        debs = [os.path.join(tmp_dir, name) for name in os.listdir(tmp_dir) if name.endswith(".deb")]
        if not debs:
            raise RuntimeError("没有下载到 Poppler 软件包。请选择已经下载的本地文件。")
        for deb in debs:
            subprocess.check_call(["dpkg-deb", "-x", deb, extract_dir])
        found = _find_named_file(extract_dir, ("pdftoppm",))
        if not found:
            raise RuntimeError("下载的软件包里没有 pdftoppm。请选择已经下载的本地文件。")
        if os.path.isdir(dest_dir):
            shutil.rmtree(dest_dir)
        os.makedirs(os.path.join(dest_dir, "lib"), exist_ok=True)
        lib_root = os.path.join(extract_dir, "usr", "lib")
        if os.path.isdir(lib_root):
            for dirpath, _dirs, files in os.walk(lib_root):
                for name in files:
                    if name.startswith("libpoppler"):
                        shutil.copy2(os.path.join(dirpath, name), os.path.join(dest_dir, "lib", name))
        share_src = os.path.join(extract_dir, "usr", "share", "poppler")
        if os.path.isdir(share_src):
            shutil.copytree(share_src, os.path.join(dest_dir, "share", "poppler"))
        bin_dir = os.path.dirname(found)
        for name in ("pdftoppm", "pdftotext", "pdfinfo"):
            real_bin = os.path.join(bin_dir, name)
            if os.path.isfile(real_bin):
                _write_poppler_wrapper(dest_dir, name, real_bin)
        exe = os.path.join(dest_dir, "pdftoppm")
        if not os.path.isfile(exe):
            raise RuntimeError("已经下载，但仍找不到 pdftoppm。\n" + poppler_help_text())
        log(progress, f"已安装：{exe}")
        return exe
    finally:
        shutil.rmtree(tmp_dir, ignore_errors=True)


def download_poppler(progress: Progress = None, proxy: Optional[str] = None) -> str:
    if sys.platform.startswith("linux") and apt_package_available("poppler-utils"):
        log(progress, "计划：先用 apt 安装 Poppler；不成再放到 " + user_poppler_dir())
    else:
        log(progress, "计划安装到：" + user_poppler_dir())
    if sys.platform.startswith("win"):
        log(progress, f"下载 Poppler（{POPPLER_WINDOWS_VERSION}）…")
        tmp_dir = tempfile.mkdtemp(prefix="poppler-")
        zip_path = os.path.join(tmp_dir, POPPLER_WINDOWS_ZIP)
        try:
            try:
                download_file(POPPLER_WINDOWS_URL, zip_path, progress=progress, proxy=proxy)
            except RuntimeError as exc:
                raise RuntimeError(f"{exc}\n请按下面说明手动下载：\n{poppler_help_text()}") from exc
            return install_poppler_from_path(zip_path, progress=progress)
        finally:
            shutil.rmtree(tmp_dir, ignore_errors=True)
    if sys.platform.startswith("linux"):
        if apt_package_available("poppler-utils"):
            try:
                packages = ["poppler-utils"]
                if apt_package_available("poppler-data"):
                    packages.append("poppler-data")
                apt_install(packages, progress=progress)
                found = find_pdftoppm()
                if found:
                    log(progress, f"Poppler 已就绪：{found}")
                    return found
            except RuntimeError as exc:
                log(progress, f"{exc} 改下载到用户目录。")
        return download_poppler_linux(progress=progress, proxy=proxy)
    raise RuntimeError("请选择已经下载的本地文件，窗口会装到用户目录。\n" + poppler_help_text())


def ensure_poppler() -> None:
    if not find_pdftoppm():
        raise RuntimeError(poppler_help_text())


def _is_inside(child: str, parent: str) -> bool:
    child_abs = os.path.abspath(child)
    parent_abs = os.path.abspath(parent)
    return child_abs == parent_abs or child_abs.startswith(parent_abs + os.sep)


def _norm_inputs(inputs: PathLike) -> List[str]:
    if isinstance(inputs, (str, os.PathLike)):
        text = str(inputs).strip()
        if not text:
            return []
        if os.pathsep in text and not os.path.exists(text):
            return [os.path.abspath(part.strip()) for part in text.split(os.pathsep) if part.strip()]
        return [os.path.abspath(text)]
    return [os.path.abspath(str(item)) for item in inputs if str(item).strip()]


def _skip_set(skip_paths: Optional[Iterable[str]]) -> List[str]:
    found = []
    for item in skip_paths or []:
        if item:
            found.append(os.path.abspath(item))
    return found


def _should_skip(path: str, skip_paths: Sequence[str], source_roots: Sequence[str] = ()) -> bool:
    abs_path = os.path.abspath(path)
    roots = {os.path.abspath(root) for root in source_roots if os.path.isdir(root)}
    for skip in skip_paths:
        if abs_path == skip:
            return True
        if os.path.isdir(skip) and _is_inside(abs_path, skip) and os.path.abspath(skip) not in roots:
            return True
    return False


def output_skip_paths(inputs: PathLike, output: str) -> List[str]:
    if not output:
        return []
    out = os.path.abspath(output)
    sources = _norm_inputs(inputs)
    for source in sources:
        source_abs = os.path.abspath(source)
        if os.path.isdir(source_abs) and source_abs == out:
            return []
        if os.path.isfile(source_abs) and os.path.dirname(source_abs) == out:
            return []
    return [out]


def list_pdfs(
    inputs: PathLike,
    recursive: bool = False,
    skip_paths: Optional[Iterable[str]] = None,
    skip_suffix: str = "",
) -> List[str]:
    skip = _skip_set(skip_paths)
    sources = _norm_inputs(inputs)
    found: List[str] = []
    seen = set()
    for path in sources:
        if os.path.isfile(path) and path.lower().endswith(".pdf"):
            if skip_suffix and _stem(path).endswith(skip_suffix):
                continue
            if path not in seen and not _should_skip(path, skip, sources):
                found.append(path)
                seen.add(path)
            continue
        if not os.path.isdir(path):
            raise FileNotFoundError(f"找不到 PDF 或目录：{path}")
        if recursive:
            for dirpath, dirnames, filenames in os.walk(path):
                dirnames[:] = [name for name in sorted(dirnames) if not name.startswith(".")]
                if _should_skip(dirpath, skip, sources) and os.path.abspath(dirpath) != os.path.abspath(path):
                    dirnames[:] = []
                    continue
                for name in filenames:
                    if name.startswith(".") or not name.lower().endswith(".pdf"):
                        continue
                    if skip_suffix and _stem(name).endswith(skip_suffix):
                        continue
                    full = os.path.abspath(os.path.join(dirpath, name))
                    if full not in seen and not _should_skip(full, skip, sources):
                        found.append(full)
                        seen.add(full)
        else:
            for name in os.listdir(path):
                if name.startswith(".") or not name.lower().endswith(".pdf"):
                    continue
                if skip_suffix and _stem(name).endswith(skip_suffix):
                    continue
                full = os.path.abspath(os.path.join(path, name))
                if os.path.isfile(full) and full not in seen and not _should_skip(full, skip, sources):
                    found.append(full)
                    seen.add(full)
    return m_System.natsorted(found)


def list_images(
    inputs: PathLike,
    recursive: bool = False,
    skip_paths: Optional[Iterable[str]] = None,
) -> List[str]:
    skip = _skip_set(skip_paths)
    sources = _norm_inputs(inputs)
    found: List[str] = []
    seen = set()
    for path in sources:
        if os.path.isfile(path) and os.path.splitext(path)[1].lower() in IMAGE_EXTS:
            if path not in seen and not _should_skip(path, skip, sources):
                found.append(path)
                seen.add(path)
            continue
        if not os.path.isdir(path):
            raise FileNotFoundError(f"找不到图片或目录：{path}")
        if recursive:
            walker = os.walk(path)
        else:
            walker = [(path, [], os.listdir(path))]
        for dirpath, dirnames, filenames in walker:
            if recursive:
                dirnames[:] = [name for name in sorted(dirnames) if not name.startswith(".")]
            for name in filenames:
                ext = os.path.splitext(name)[1].lower()
                if name.startswith(".") or ext not in IMAGE_EXTS:
                    continue
                full = os.path.abspath(os.path.join(dirpath, name))
                if os.path.isfile(full) and full not in seen and not _should_skip(full, skip, sources):
                    found.append(full)
                    seen.add(full)
    return m_System.natsorted(found)


def list_pdfs_tree(path: str, skip_dir: Optional[str] = None) -> List[str]:
    skip = [skip_dir] if skip_dir else None
    return list_pdfs(path, recursive=True, skip_paths=skip)


def _open_reader(path: str) -> PdfReader:
    reader = PdfReader(path)
    if getattr(reader, "is_encrypted", False):
        try:
            if reader.decrypt("") == 0:
                raise RuntimeError(f"PDF 已加密，无法处理：{path}")
        except RuntimeError:
            raise
        except Exception as exc:
            raise RuntimeError(f"PDF 可能已加密，无法处理：{path}") from exc
    return reader


def _write_pdf(writer: PdfWriter, dest: str) -> None:
    os.makedirs(os.path.dirname(os.path.abspath(dest)) or ".", exist_ok=True)
    with open(dest, "wb") as handle:
        writer.write(handle)


def _stem(path: str) -> str:
    return os.path.splitext(os.path.basename(path))[0]


def _ensure_pdf_name(name: str) -> str:
    text = (name or "").strip() or "输出.pdf"
    if not text.lower().endswith(".pdf"):
        text += ".pdf"
    return text


def output_base_dir(inputs: PathLike, output: str) -> str:
    if output:
        if output.lower().endswith(".pdf"):
            return os.path.dirname(os.path.abspath(output)) or "."
        return os.path.abspath(output)
    paths = _norm_inputs(inputs)
    if not paths:
        return os.getcwd()
    first = paths[0]
    return first if os.path.isdir(first) else os.path.dirname(first)


def dest_pdf_for(
    src: str,
    output: str,
    suffix: str,
    single_file_input: bool,
    input_root: Optional[str] = None,
) -> str:
    src_abs = os.path.abspath(src)
    if single_file_input and output.lower().endswith(".pdf"):
        dest = os.path.abspath(output)
    else:
        folder = output_base_dir(src, output)
        if input_root and os.path.isdir(input_root) and _is_inside(src_abs, input_root):
            rel_dir = os.path.dirname(os.path.relpath(src_abs, os.path.abspath(input_root)))
            if rel_dir and rel_dir != ".":
                folder = os.path.join(folder, rel_dir)
        os.makedirs(folder, exist_ok=True)
        dest = os.path.join(folder, f"{_stem(src)}{suffix}.pdf")
    if os.path.abspath(dest) == src_abs:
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


def check_dpi(dpi: int) -> int:
    if dpi < DPI_MIN or dpi > DPI_MAX:
        raise ValueError(f"DPI 需要在 {DPI_MIN} 到 {DPI_MAX} 之间")
    return dpi


def pixel_size(width: Optional[int], height: Optional[int], longest: Optional[int]) -> Optional[tuple]:
    if longest:
        return (int(longest), None)
    if width and height:
        return (int(width), int(height))
    if width:
        return (int(width), None)
    if height:
        return (None, int(height))
    return None


def _run_batch(items: List[str], worker, progress: Progress, cancel: Cancel, continue_on_error: bool) -> tuple[list, list]:
    done = []
    failed = []
    total = max(1, len(items))
    for index, item in enumerate(items, 1):
        check_cancel(cancel)
        try:
            worker(item, index, total)
            done.append(item)
        except Cancelled:
            raise
        except Exception as exc:
            if not continue_on_error:
                raise
            failed.append((item, str(exc)))
            log(progress, f"失败：{os.path.basename(item)}  {exc}", index, total)
    return done, failed


def merge_pdfs(
    input_dir: PathLike,
    output_pdf: str,
    add_bookmark: bool = False,
    progress: Progress = None,
    files: Optional[Sequence[str]] = None,
    recursive: bool = False,
    cancel: Cancel = None,
) -> str:
    pdfs = list(files) if files else list_pdfs(input_dir, recursive=recursive, skip_paths=output_skip_paths(input_dir, output_pdf))
    if not pdfs:
        raise FileNotFoundError("没有可合并的 PDF")
    for pdf in pdfs:
        _open_reader(pdf)
    os.makedirs(os.path.dirname(os.path.abspath(output_pdf)) or ".", exist_ok=True)
    log(progress, f"合并 {len(pdfs)} 个 PDF", 0, len(pdfs))
    writer = PdfWriter()
    page_index = 0
    for index, pdf in enumerate(pdfs, 1):
        check_cancel(cancel)
        reader = _open_reader(pdf)
        if add_bookmark:
            title = _stem(pdf)
            if hasattr(writer, "add_outline_item"):
                writer.add_outline_item(title, page_index)
            else:
                writer.addBookmark(title, page_index)
        for page in reader.pages:
            writer.add_page(page)
            page_index += 1
        log(progress, f"已加入：{os.path.basename(pdf)}", index, len(pdfs))
    _write_pdf(writer, output_pdf)
    log(progress, f"合并完成：{output_pdf}", len(pdfs), len(pdfs))
    return output_pdf


def split_pdfs(
    input_path: PathLike,
    output_dir: str,
    progress: Progress = None,
    recursive: bool = False,
    cancel: Cancel = None,
    continue_on_error: bool = True,
    suffix: str = "_单页",
) -> List[str]:
    pdfs = list_pdfs(input_path, recursive=recursive, skip_paths=output_skip_paths(input_path, output_dir), skip_suffix=suffix)
    if not pdfs:
        raise FileNotFoundError("没有可拆分的 PDF")
    written = []

    def work(pdf: str, index: int, total: int) -> None:
        reader = _open_reader(pdf)
        if output_dir:
            if len(pdfs) == 1 or not suffix:
                folder = output_dir
            else:
                folder = os.path.join(output_dir, f"{_stem(pdf)}{suffix}")
        else:
            folder = os.path.join(os.path.dirname(pdf), f"{_stem(pdf)}{suffix or '_单页'}")
        os.makedirs(folder, exist_ok=True)
        pages = len(reader.pages)
        for page_num, page in enumerate(reader.pages, 1):
            check_cancel(cancel)
            dest = os.path.join(folder, f"{_stem(pdf)}_第{page_num}页.pdf")
            writer = PdfWriter()
            writer.add_page(page)
            _write_pdf(writer, dest)
            log(progress, f"拆分 {os.path.basename(pdf)} 第 {page_num}/{pages} 页", None, None)
        written.append(folder)
        log(progress, f"拆分完成：{os.path.basename(pdf)}", index, total)

    done, failed = _run_batch(pdfs, work, progress, cancel, continue_on_error)
    if failed and not done:
        raise RuntimeError("全部拆分失败：\n" + "\n".join(f"{os.path.basename(p)}：{err}" for p, err in failed))
    if failed:
        log(progress, "部分失败：\n" + "\n".join(f"{os.path.basename(p)}：{err}" for p, err in failed))
    log(progress, f"拆成单页完成：{output_dir}")
    return written


def rotate_one(input_pdf: str, output_pdf: str, angle: int) -> None:
    reader = _open_reader(input_pdf)
    writer = PdfWriter()
    for page in reader.pages:
        page.rotate(angle)
        writer.add_page(page)
    _write_pdf(writer, output_pdf)


def rotate_pdfs(
    input_path: PathLike,
    angle: int,
    output_dir: Optional[str] = None,
    delete_original: bool = False,
    progress: Progress = None,
    recursive: bool = False,
    cancel: Cancel = None,
    continue_on_error: bool = True,
    suffix: str = "_旋转",
) -> List[str]:
    if angle not in (90, 180, 270):
        raise ValueError("旋转角度只支持 90、180、270")
    pdfs = list_pdfs(input_path, recursive=recursive, skip_paths=output_skip_paths(input_path, output_dir or ""), skip_suffix=suffix)
    if not pdfs:
        raise FileNotFoundError("没有可旋转的 PDF")
    written = []
    single = len(pdfs) == 1 and isinstance(input_path, str) and os.path.isfile(input_path)

    def work(pdf: str, index: int, total: int) -> None:
        if output_dir:
            dest = dest_pdf_for(pdf, output_dir, suffix, single and output_dir.lower().endswith(".pdf"))
        elif delete_original:
            dest = pdf + ".rotating.pdf"
        else:
            dest = os.path.join(os.path.dirname(pdf), f"{_stem(pdf)}{suffix}.pdf")
        log(progress, f"旋转 {angle}°：{os.path.basename(pdf)}", index - 1, total)
        rotate_one(pdf, dest, angle)
        if delete_original and not output_dir:
            os.replace(dest, pdf)
            dest = pdf
        elif delete_original and output_dir:
            os.remove(pdf)
        written.append(dest)
        log(progress, f"旋转完成：{os.path.basename(dest)}", index, total)

    done, failed = _run_batch(pdfs, work, progress, cancel, continue_on_error)
    if failed and not done:
        raise RuntimeError("全部旋转失败：\n" + "\n".join(f"{os.path.basename(p)}：{err}" for p, err in failed))
    if failed:
        log(progress, "部分失败：\n" + "\n".join(f"{os.path.basename(p)}：{err}" for p, err in failed))
    log(progress, "旋转完成")
    return written


def _convert_image_to_jpg(src: str, dst: str) -> None:
    with Image.open(src) as img:
        if img.mode != "RGB":
            img = img.convert("RGB")
        img.save(dst, "JPEG")


def images_to_pdf(
    input_dir: PathLike,
    output_pdf: str,
    add_bookmark: bool = True,
    progress: Progress = None,
    files: Optional[Sequence[str]] = None,
    recursive: bool = False,
    cancel: Cancel = None,
) -> str:
    images = list(files) if files else list_images(input_dir, recursive=recursive, skip_paths=[output_pdf])
    if not images:
        raise FileNotFoundError("没有 png/jpg/jpeg 图片")

    tmp = tempfile.mkdtemp(prefix="pdftools-img-")
    try:
        converted = []
        for index, src in enumerate(images, 1):
            check_cancel(cancel)
            dst = os.path.join(tmp, f"{index:04d}.jpg")
            log(progress, f"准备图片：{os.path.basename(src)}", index - 1, len(images))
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
        log(progress, f"合成 PDF：{len(converted)} 页", len(images), len(images))
        m_PDF.image2pdf(tmp, output_pdf, content=add_bookmark, order=converted, removePngJpeg=False)
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    log(progress, f"图片转 PDF 完成：{output_pdf}")
    return output_pdf


def _render_page(pdf: str, page_number: int, dpi: int, size) -> Image.Image:
    kwargs = {"dpi": dpi, "first_page": page_number, "last_page": page_number, "fmt": "jpg"}
    if size:
        kwargs["size"] = size
    bin_dir = poppler_bin_dir()
    if bin_dir:
        kwargs["poppler_path"] = bin_dir
    pages = convert_from_path(pdf, **kwargs)
    if not pages:
        raise RuntimeError(f"没有渲染出第 {page_number} 页")
    return pages[0]


def pdf_to_images(
    input_path: PathLike,
    output_dir: str,
    pages: Optional[str] = None,
    dpi: int = 300,
    progress: Progress = None,
    recursive: bool = False,
    cancel: Cancel = None,
    continue_on_error: bool = True,
    suffix: str = "_图片",
    size=None,
) -> str:
    ensure_poppler()
    if size is None:
        check_dpi(int(dpi))
    pdfs = list_pdfs(input_path, recursive=recursive, skip_paths=output_skip_paths(input_path, output_dir), skip_suffix=suffix)
    if not pdfs:
        raise FileNotFoundError("没有可转图片的 PDF")
    last_dir = output_dir

    def work(pdf: str, index: int, total: int) -> None:
        nonlocal last_dir
        reader = _open_reader(pdf)
        chosen = parse_pages(pages, len(reader.pages))
        if output_dir and len(pdfs) == 1 and isinstance(input_path, str) and os.path.isfile(input_path):
            dest = output_dir
        else:
            base = output_dir if output_dir else os.path.dirname(pdf)
            dest = os.path.join(base, f"{_stem(pdf)}{suffix}")
        os.makedirs(dest, exist_ok=True)
        last_dir = dest
        for step, page_number in enumerate(chosen, 1):
            check_cancel(cancel)
            image = _render_page(pdf, page_number, int(dpi), size)
            out = os.path.join(dest, f"{page_number}.jpg")
            image.save(out, "JPEG")
            log(progress, f"转图片 {os.path.basename(pdf)} 第 {page_number} 页", None, None)
        log(progress, f"转图片完成：{os.path.basename(pdf)}", index, total)

    done, failed = _run_batch(pdfs, work, progress, cancel, continue_on_error)
    if failed and not done:
        raise RuntimeError("全部转图片失败：\n" + "\n".join(f"{os.path.basename(p)}：{err}" for p, err in failed))
    if failed:
        log(progress, "部分失败：\n" + "\n".join(f"{os.path.basename(p)}：{err}" for p, err in failed))
    log(progress, f"PDF 转图片完成：{last_dir}")
    return last_dir


def extract_pages_pdf(
    input_path: PathLike,
    output: str,
    pages: Optional[str] = None,
    progress: Progress = None,
    recursive: bool = False,
    cancel: Cancel = None,
    continue_on_error: bool = True,
    suffix: str = "_选页",
) -> List[str]:
    pdfs = list_pdfs(input_path, recursive=recursive, skip_paths=output_skip_paths(input_path, output), skip_suffix=suffix)
    if not pdfs:
        raise FileNotFoundError("没有可抽取的 PDF")
    written = []
    single = len(pdfs) == 1 and (
        (isinstance(input_path, str) and os.path.isfile(input_path))
        or (isinstance(input_path, (list, tuple)) and len(input_path) == 1 and os.path.isfile(input_path[0]))
    )

    def work(pdf: str, index: int, total: int) -> None:
        dest = dest_pdf_for(pdf, output, suffix, single, input_root=input_path if isinstance(input_path, str) else None)
        reader = _open_reader(pdf)
        writer = PdfWriter()
        chosen = parse_pages(pages, len(reader.pages))
        for num in chosen:
            check_cancel(cancel)
            writer.add_page(reader.pages[num - 1])
        _write_pdf(writer, dest)
        log(progress, f"抽取 {os.path.basename(pdf)} 第 {', '.join(str(n) for n in chosen)} 页", index, total)
        written.append(dest)

    done, failed = _run_batch(pdfs, work, progress, cancel, continue_on_error)
    if failed and not done:
        raise RuntimeError("全部抽取失败：\n" + "\n".join(f"{os.path.basename(p)}：{err}" for p, err in failed))
    if failed:
        log(progress, "部分失败：\n" + "\n".join(f"{os.path.basename(p)}：{err}" for p, err in failed))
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
    input_path: PathLike,
    output: str,
    paper: str = "A4",
    orientation: str = "auto",
    progress: Progress = None,
    recursive: bool = False,
    cancel: Cancel = None,
    continue_on_error: bool = True,
    suffix: Optional[str] = None,
) -> List[str]:
    if orientation not in ("auto", "portrait", "landscape"):
        raise ValueError("方向只支持 auto、portrait、landscape")
    paper_name = _paper_key(paper)
    suffix = suffix if suffix is not None else f"_{paper_name}"
    pdfs = list_pdfs(input_path, recursive=recursive, skip_paths=output_skip_paths(input_path, output), skip_suffix=suffix)
    if not pdfs:
        raise FileNotFoundError("没有可调整纸张的 PDF")
    written = []
    single = len(pdfs) == 1 and isinstance(input_path, str) and os.path.isfile(input_path)

    def work(pdf: str, index: int, total: int) -> None:
        dest = dest_pdf_for(pdf, output, suffix, single, input_root=input_path if isinstance(input_path, str) else None)
        log(progress, f"统一纸张 {paper_name}：{os.path.basename(pdf)}", index - 1, total)
        resize_one_pdf(pdf, dest, paper=paper_name, orientation=orientation)
        written.append(dest)
        log(progress, f"统一纸张完成：{os.path.basename(dest)}", index, total)

    done, failed = _run_batch(pdfs, work, progress, cancel, continue_on_error)
    if failed and not done:
        raise RuntimeError("全部统一纸张失败：\n" + "\n".join(f"{os.path.basename(p)}：{err}" for p, err in failed))
    if failed:
        log(progress, "部分失败：\n" + "\n".join(f"{os.path.basename(p)}：{err}" for p, err in failed))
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


def make_even_pdfs(
    input_path: PathLike,
    output: str,
    progress: Progress = None,
    recursive: bool = False,
    cancel: Cancel = None,
    continue_on_error: bool = True,
    suffix: str = "_偶数页",
) -> List[str]:
    pdfs = list_pdfs(input_path, recursive=recursive, skip_paths=output_skip_paths(input_path, output), skip_suffix=suffix)
    if not pdfs:
        raise FileNotFoundError("没有可补页的 PDF")
    written = []
    single = len(pdfs) == 1 and isinstance(input_path, str) and os.path.isfile(input_path)

    def work(pdf: str, index: int, total: int) -> None:
        dest = dest_pdf_for(pdf, output, suffix, single, input_root=input_path if isinstance(input_path, str) else None)
        reader = _open_reader(pdf)
        before = len(reader.pages)
        after = make_even_one(pdf, dest)
        if after == before:
            log(progress, f"已是偶数页：{os.path.basename(pdf)}（{before} 页）", index, total)
        else:
            log(progress, f"补空白页：{os.path.basename(pdf)}（{before} → {after}）", index, total)
        written.append(dest)

    done, failed = _run_batch(pdfs, work, progress, cancel, continue_on_error)
    if failed and not done:
        raise RuntimeError("全部补页失败：\n" + "\n".join(f"{os.path.basename(p)}：{err}" for p, err in failed))
    if failed:
        log(progress, "部分失败：\n" + "\n".join(f"{os.path.basename(p)}：{err}" for p, err in failed))
    log(progress, f"补成偶数页完成：{output}")
    return written


def pdfs_to_image_pdfs(
    input_path: PathLike,
    output: str,
    dpi: int = 300,
    paper: str = "A4",
    orientation: str = "portrait",
    jpeg_quality: int = 90,
    progress: Progress = None,
    recursive: bool = False,
    cancel: Cancel = None,
    continue_on_error: bool = True,
    suffix: str = "_图片版",
    max_render_dpi: Optional[int] = None,
    size=None,
) -> List[str]:
    ensure_poppler()
    if size is None:
        check_dpi(int(dpi))
    if orientation not in ("auto", "portrait", "landscape"):
        raise ValueError("方向只支持 auto、portrait、landscape")
    import pdf_to_image_pdf

    pdf_to_image_pdf.paper_points(paper, False)
    render_cap = int(max_render_dpi or max(int(dpi), 600))
    render_cap = min(DPI_MAX, max(DPI_MIN, render_cap))
    pdfs = list_pdfs(input_path, recursive=recursive, skip_paths=output_skip_paths(input_path, output), skip_suffix=suffix)
    if not pdfs:
        raise FileNotFoundError("没有可转图片版的 PDF")
    written = []
    single = len(pdfs) == 1 and isinstance(input_path, str) and os.path.isfile(input_path)

    def work(pdf: str, index: int, total: int) -> None:
        check_cancel(cancel)
        dest = dest_pdf_for(pdf, output, suffix, single, input_root=input_path if isinstance(input_path, str) else None)
        use_dpi = int(dpi)
        if size:
            reader = _open_reader(pdf)
            page = reader.pages[0]
            width_in = max(float(page.mediabox.width) / 72.0, 0.1)
            target = size[0] or size[1] or 14000
            use_dpi = check_dpi(max(DPI_MIN, min(DPI_MAX, int(round(target / width_in)))))
        log(progress, f"转图片版 PDF：{os.path.basename(pdf)}", index - 1, total)
        result = pdf_to_image_pdf.process_one({
            "src": pdf,
            "dst": dest,
            "rel": os.path.basename(pdf),
            "before": os.path.getsize(pdf),
            "dpi": use_dpi,
            "paper": paper,
            "orientation": orientation,
            "jpeg_quality": jpeg_quality,
            "page_threads": max(1, (os.cpu_count() or 1)),
            "max_render_dpi": max(render_cap, use_dpi),
        })
        if not result["ok"]:
            raise RuntimeError(result["message"])
        log(progress, result["message"], index, total)
        written.append(dest)

    done, failed = _run_batch(pdfs, work, progress, cancel, continue_on_error)
    if failed and not done:
        raise RuntimeError("全部转图片版失败：\n" + "\n".join(f"{os.path.basename(p)}：{err}" for p, err in failed))
    if failed:
        log(progress, "部分失败：\n" + "\n".join(f"{os.path.basename(p)}：{err}" for p, err in failed))
    log(progress, f"转图片版 PDF 完成：{output}")
    return written


def ensure_pdf_crypto() -> None:
    try:
        import cryptography  # noqa: F401
    except ImportError as exc:
        raise RuntimeError("PDF 加密需要 cryptography。请先安装：pip install cryptography") from exc


def _require_password(password: Optional[str], label: str) -> str:
    text = "" if password is None else str(password)
    if text == "":
        raise ValueError(f"请填写{label}")
    return text


def _pdf_is_encrypted(path: str) -> bool:
    reader = PdfReader(path)
    return bool(getattr(reader, "is_encrypted", False))


def _decrypt_reader(path: str, password: str) -> PdfReader:
    reader = PdfReader(path)
    if not getattr(reader, "is_encrypted", False):
        return reader
    try:
        result = reader.decrypt(password)
    except Exception as exc:
        raise RuntimeError(f"无法解密：{os.path.basename(path)}") from exc
    if result == 0:
        raise RuntimeError(f"密码不对：{os.path.basename(path)}")
    return reader


def _writer_from_reader(reader: PdfReader) -> PdfWriter:
    writer = PdfWriter()
    writer.append(reader)
    if len(writer.pages) <= 0:
        raise RuntimeError("PDF 没有页面")
    return writer


def _encrypt_writer(writer: PdfWriter, password: str) -> None:
    ensure_pdf_crypto()
    writer.encrypt(user_password=password, owner_password=password, algorithm="AES-256")


def encrypt_one(input_path: str, output_path: str, password: str) -> None:
    password = _require_password(password, "新密码")
    if _pdf_is_encrypted(input_path):
        probe = PdfReader(input_path)
        try:
            opened = probe.decrypt("") != 0
        except Exception:
            opened = False
        if not opened:
            raise RuntimeError(f"这份 PDF 已有密码，请用修改密码：{os.path.basename(input_path)}")
        reader = probe
    else:
        reader = PdfReader(input_path)
    writer = _writer_from_reader(reader)
    _encrypt_writer(writer, password)
    _write_pdf(writer, output_path)


def decrypt_one(input_path: str, output_path: str, password: str) -> None:
    if not _pdf_is_encrypted(input_path):
        raise RuntimeError(f"这份 PDF 没有密码：{os.path.basename(input_path)}")
    reader = _decrypt_reader(input_path, "" if password is None else str(password))
    writer = _writer_from_reader(reader)
    _write_pdf(writer, output_path)
    check = PdfReader(output_path)
    if getattr(check, "is_encrypted", False):
        raise RuntimeError(f"取消密码后仍无法打开：{os.path.basename(output_path)}")


def change_password_one(input_path: str, output_path: str, old_password: str, new_password: str) -> None:
    new_password = _require_password(new_password, "新密码")
    if not _pdf_is_encrypted(input_path):
        raise RuntimeError(f"这份 PDF 没有密码，请先设置密码：{os.path.basename(input_path)}")
    reader = _decrypt_reader(input_path, "" if old_password is None else str(old_password))
    writer = _writer_from_reader(reader)
    _encrypt_writer(writer, new_password)
    _write_pdf(writer, output_path)


def _password_batch(
    input_path: PathLike,
    output: str,
    worker_one,
    empty_error: str,
    done_message: str,
    progress: Progress = None,
    recursive: bool = False,
    cancel: Cancel = None,
    continue_on_error: bool = True,
    suffix: str = "_加密",
) -> List[str]:
    # 改密、解密时，输入文件名常常已经带 _加密，不能按输出后缀跳过。
    pdfs = list_pdfs(input_path, recursive=recursive, skip_paths=output_skip_paths(input_path, output))
    if not pdfs:
        raise FileNotFoundError(empty_error)
    written = []
    single = len(pdfs) == 1 and isinstance(input_path, str) and os.path.isfile(input_path)

    def work(pdf: str, index: int, total: int) -> None:
        dest = dest_pdf_for(pdf, output, suffix, single, input_root=input_path if isinstance(input_path, str) else None)
        log(progress, f"{done_message}：{os.path.basename(pdf)}", index - 1, total)
        worker_one(pdf, dest)
        written.append(dest)
        log(progress, f"完成：{os.path.basename(dest)}", index, total)

    done, failed = _run_batch(pdfs, work, progress, cancel, continue_on_error)
    if failed and not done:
        raise RuntimeError(f"全部{done_message}失败：\n" + "\n".join(f"{os.path.basename(p)}：{err}" for p, err in failed))
    if failed:
        log(progress, "部分失败：\n" + "\n".join(f"{os.path.basename(p)}：{err}" for p, err in failed))
    log(progress, f"{done_message}完成：{output}")
    return written


def encrypt_pdfs(
    input_path: PathLike,
    output: str,
    password: str,
    progress: Progress = None,
    recursive: bool = False,
    cancel: Cancel = None,
    continue_on_error: bool = True,
    suffix: str = "_加密",
) -> List[str]:
    password = _require_password(password, "新密码")
    return _password_batch(
        input_path,
        output,
        lambda src, dest: encrypt_one(src, dest, password),
        "没有可加密的 PDF",
        "设置密码",
        progress=progress,
        recursive=recursive,
        cancel=cancel,
        continue_on_error=continue_on_error,
        suffix=suffix,
    )


def decrypt_pdfs(
    input_path: PathLike,
    output: str,
    password: str,
    progress: Progress = None,
    recursive: bool = False,
    cancel: Cancel = None,
    continue_on_error: bool = True,
    suffix: str = "_解密",
) -> List[str]:
    return _password_batch(
        input_path,
        output,
        lambda src, dest: decrypt_one(src, dest, password),
        "没有可解密的 PDF",
        "取消密码",
        progress=progress,
        recursive=recursive,
        cancel=cancel,
        continue_on_error=continue_on_error,
        suffix=suffix,
    )


def change_pdf_passwords(
    input_path: PathLike,
    output: str,
    old_password: str,
    new_password: str,
    progress: Progress = None,
    recursive: bool = False,
    cancel: Cancel = None,
    continue_on_error: bool = True,
    suffix: str = "_加密",
) -> List[str]:
    new_password = _require_password(new_password, "新密码")
    return _password_batch(
        input_path,
        output,
        lambda src, dest: change_password_one(src, dest, old_password, new_password),
        "没有可改密码的 PDF",
        "修改密码",
        progress=progress,
        recursive=recursive,
        cancel=cancel,
        continue_on_error=continue_on_error,
        suffix=suffix,
    )
