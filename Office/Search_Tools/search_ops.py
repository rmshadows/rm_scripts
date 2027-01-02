#!/usr/bin/env python3
"""文档搜索。窗口和命令行都走这里，不调用 rgsearch.sh。

第一版保证 .docx .xlsx .pdf .txt .md。
.doc .xls .wps .et 能抽出文字就搜，抽不出就跳过并记下来。
本机有 rg 时，纯文本和文件名交给 rg。没有 rg 时用 Python 扫，Windows 也能用。
"""

from __future__ import annotations

import hashlib
import json
import os
import platform
import re
import shutil
import stat
import subprocess
import sys
import tarfile
import tempfile
import threading
import urllib.error
import urllib.request
import zipfile
from concurrent.futures import CancelledError, ThreadPoolExecutor, as_completed
from dataclasses import dataclass, field
from pathlib import Path
from typing import Callable, Iterable, Optional


def _child_env_without_bundle(env: Optional[dict] = None) -> dict:
    """打包程序的 LD_LIBRARY_PATH 会盖住系统里的 pdftotext。调用外部程序时改用系统库。"""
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
    if not getattr(sys, "frozen", False) or getattr(subprocess, "_searchtools_child_env", False):
        return
    original = subprocess.Popen

    class _Popen(original):
        def __init__(self, *args, **kwargs):
            kwargs["env"] = _child_env_without_bundle(kwargs.get("env"))
            super().__init__(*args, **kwargs)

    subprocess.Popen = _Popen
    subprocess._searchtools_child_env = True


_install_frozen_child_env()

Progress = Optional[Callable[[int, int, str], None]]
Cancel = Optional[Callable[[], bool]]

TEXT_EXTS = {
    ".txt", ".md", ".markdown", ".csv", ".log", ".json", ".xml",
    ".html", ".htm", ".py", ".sh", ".ini", ".cfg", ".yml", ".yaml",
}
WORD_EXTS = {".docx", ".doc", ".wps"}
EXCEL_EXTS = {".xlsx", ".xls", ".et"}
PDF_EXTS = {".pdf"}
CONVERT_DIRNAME = "office_mirror"
SKIP_DIRS = {".git", ".svn", ".hg", "__pycache__", "node_modules", ".venv", "venv", CONVERT_DIRNAME}
MAX_TEXT_BYTES = 8 * 1024 * 1024
MAX_OFFICE_BYTES = 40 * 1024 * 1024
SNIPPET = 80
OLD_OFFICE_EXTS = {".doc", ".wps", ".xls", ".et"}


@dataclass
class Hit:
    path: str
    kind: str
    snippet: str
    line: int = 0
    note: str = ""


@dataclass
class Condition:
    op: str
    text: str
    where: str = "both"
    open: bool = False
    close: bool = False
    join: str = "and"
    # op: must = 全部都有（和），any = 任一即可（或），must_not = 不要出现


@dataclass
class SearchResult:
    hits: list[Hit] = field(default_factory=list)
    scanned: int = 0
    skipped: list[str] = field(default_factory=list)
    empty_pdf: int = 0
    stopped: bool = False
    limited: list[str] = field(default_factory=list)


@dataclass
class ConvertResult:
    written: list[str] = field(default_factory=list)
    skipped: list[str] = field(default_factory=list)
    limited: list[str] = field(default_factory=list)
    stopped: bool = False
    out_dir: str = ""


def data_dir() -> Path:
    if sys.platform == "win32":
        base = os.environ.get("LOCALAPPDATA") or str(Path.home())
        return Path(base) / "search-tools"
    if sys.platform == "darwin":
        return Path.home() / "Library" / "Caches" / "search-tools"
    cache = os.environ.get("XDG_CACHE_HOME") or str(Path.home() / ".cache")
    return Path(cache) / "search-tools"


def clear_data() -> None:
    root = data_dir()
    if root.is_dir():
        shutil.rmtree(root)


def local_site() -> Path:
    return data_dir() / "site-packages"


def add_local_site() -> None:
    if getattr(sys, "frozen", False):
        return
    path = local_site()
    text = str(path)
    if path.is_dir() and text not in sys.path:
        sys.path.insert(0, text)


add_local_site()

RG_VERSION = "16.0.0"
POPPLER_WINDOWS_VERSION = "v26.09.0-0"
POPPLER_WINDOWS_ZIP = "Release-26.09.0-0.zip"
POPPLER_WINDOWS_URL = (
    f"https://github.com/oschwartz10612/poppler-windows/releases/download/"
    f"{POPPLER_WINDOWS_VERSION}/{POPPLER_WINDOWS_ZIP}"
)
LIBREOFFICE_DOWNLOAD = "https://www.libreoffice.org/download/download-libreoffice/"
PYTHON_PACKAGES = (
    ("docx", "python-docx"),
    ("openpyxl", "openpyxl"),
    ("pypdf", "pypdf"),
    ("xlrd", "xlrd"),
    ("tkinterdnd2", "tkinterdnd2"),
)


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


def download_file(url: str, dest: Path, progress: Progress = None, proxy: Optional[str] = None) -> None:
    chosen = resolve_download_proxy(proxy)
    if progress:
        progress(0, 0, url)
        if chosen:
            progress(0, 0, f"下载走代理：{chosen}")
    try:
        if chosen:
            opener = urllib.request.build_opener(urllib.request.ProxyHandler({"http": chosen, "https": chosen}))
            resp_cm = opener.open(url, timeout=60)
        else:
            opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
            resp_cm = opener.open(url, timeout=60)
        with resp_cm as resp, dest.open("wb") as out:
            total = int(resp.headers.get("Content-Length") or 0)
            done = 0
            while True:
                chunk = resp.read(1024 * 256)
                if not chunk:
                    break
                out.write(chunk)
                done += len(chunk)
                if progress and total:
                    progress(done, total, f"已下载 {done // (1024 * 1024)} / {max(1, total // (1024 * 1024))} MB")
    except urllib.error.URLError as exc:
        raise RuntimeError(f"下载失败：{exc}") from exc


def _find_named_file(root: Path, names: tuple[str, ...]) -> str:
    want = {name.lower() for name in names}
    if not root.is_dir():
        return ""
    for dirpath, _dirnames, filenames in os.walk(root):
        for name in filenames:
            if name.lower() in want:
                return str(Path(dirpath) / name)
    return ""


def find_rg() -> str:
    found = shutil.which("rg")
    if found:
        return found
    local = data_dir() / ("rg.exe" if sys.platform == "win32" else "rg")
    if local.is_file():
        return str(local)
    return ""


def pdf_tools_poppler_dir() -> Path:
    if sys.platform == "win32":
        base = os.environ.get("LOCALAPPDATA") or str(Path.home() / "AppData" / "Local")
        return Path(base) / "PDF_Tools" / "poppler"
    return Path.home() / ".local" / "share" / "PDF_Tools" / "poppler"


def find_pdftotext() -> str:
    found = shutil.which("pdftotext") or shutil.which("pdftotext.exe")
    if found:
        return found
    for root in (data_dir() / "poppler", pdf_tools_poppler_dir()):
        hit = _find_named_file(root, ("pdftotext", "pdftotext.exe"))
        if hit:
            return hit
    return ""


def _rg_download_url() -> str:
    machine = platform.machine().lower()
    if sys.platform == "win32":
        arch = "aarch64" if machine in {"arm64", "aarch64"} else "x86_64"
        name = f"ripgrep-{RG_VERSION}-{arch}-pc-windows-msvc.zip"
    elif sys.platform == "darwin":
        arch = "aarch64" if machine in {"arm64", "aarch64"} else "x86_64"
        name = f"ripgrep-{RG_VERSION}-{arch}-apple-darwin.tar.gz"
    elif machine in {"arm64", "aarch64"}:
        name = f"ripgrep-{RG_VERSION}-aarch64-unknown-linux-musl.tar.gz"
    elif machine in {"i386", "i686", "x86"}:
        name = f"ripgrep-{RG_VERSION}-i686-unknown-linux-gnu.tar.gz"
    else:
        name = f"ripgrep-{RG_VERSION}-x86_64-unknown-linux-musl.tar.gz"
    return f"https://github.com/BurntSushi/ripgrep/releases/download/{RG_VERSION}/{name}"


def _extract_archive(archive: Path, dest: Path) -> None:
    name = archive.name.lower()
    if name.endswith(".zip"):
        with zipfile.ZipFile(archive) as zf:
            zf.extractall(dest)
        return
    if name.endswith((".tar", ".tar.gz", ".tgz", ".tar.xz", ".tar.bz2")):
        with tarfile.open(archive) as tf:
            tf.extractall(dest)
        return
    raise RuntimeError("请选择 zip 或 tar 压缩包，或者已经解压出来的程序。")


def install_rg_from_path(path: str | Path, progress: Progress = None) -> str:
    src = Path(path).expanduser().resolve()
    if not src.exists():
        raise RuntimeError(f"文件不存在：{src}")
    data_dir().mkdir(parents=True, exist_ok=True)
    dest = data_dir() / ("rg.exe" if sys.platform == "win32" else "rg")
    names = ("rg.exe", "rg")
    with tempfile.TemporaryDirectory(prefix="search-rg-local-") as tmp:
        found = ""
        if src.is_file() and src.name.lower() in names:
            found = str(src)
        elif src.is_dir():
            found = _find_named_file(src, names)
        elif src.is_file():
            if progress:
                progress(0, 0, f"正在解开：{src}")
            _extract_archive(src, Path(tmp))
            found = _find_named_file(Path(tmp), names)
        if not found:
            raise RuntimeError("这里面没有找到 rg。请选择 ripgrep 压缩包，或已经解压出来的 rg。")
        shutil.copy2(found, dest)
    if sys.platform != "win32":
        dest.chmod(dest.stat().st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)
    if progress:
        progress(0, 0, f"rg 已放到 {dest}")
    return str(dest)


def install_poppler_from_path(path: str | Path, progress: Progress = None) -> str:
    src = Path(path).expanduser().resolve()
    if not src.exists():
        raise RuntimeError(f"文件不存在：{src}")
    dest_dir = data_dir() / "poppler"
    names = ("pdftotext.exe", "pdftotext", "pdftoppm.exe", "pdftoppm")
    with tempfile.TemporaryDirectory(prefix="search-poppler-local-") as tmp:
        search_root = src
        if src.is_file() and src.name.lower() in names:
            search_root = src.parent
        elif src.is_file():
            if progress:
                progress(0, 0, f"正在解开：{src}")
            _extract_archive(src, Path(tmp))
            search_root = Path(tmp)
        found = _find_named_file(search_root, names)
        if not found:
            raise RuntimeError("这里面没有找到 pdftotext。请选择 Poppler 压缩包，或含有 pdftotext 的文件夹。")
        src_root = Path(found).parent
        if dest_dir.exists():
            shutil.rmtree(dest_dir)
        shutil.copytree(src_root, dest_dir)
    exe = _find_named_file(dest_dir, ("pdftotext.exe", "pdftotext"))
    if not exe:
        raise RuntimeError("已经复制，但仍找不到 pdftotext。")
    if sys.platform != "win32":
        Path(exe).chmod(Path(exe).stat().st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)
    if progress:
        progress(0, 0, f"pdftotext 已就绪：{exe}")
    return exe


def download_rg(progress: Progress = None, proxy: Optional[str] = None) -> str:
    url = _rg_download_url()
    suffix = ".zip" if url.endswith(".zip") else ".tar.gz"
    with tempfile.TemporaryDirectory(prefix="search-rg-") as tmp:
        archive = Path(tmp) / f"rg{suffix}"
        download_file(url, archive, progress=progress, proxy=proxy)
        return install_rg_from_path(archive, progress=progress)


def _download_poppler_linux(progress: Progress = None, proxy: Optional[str] = None) -> str:
    if not shutil.which("apt-get") or not shutil.which("dpkg-deb"):
        raise RuntimeError("这台电脑没法自动下载 Poppler。请选择已经下载的本地文件，窗口会装到用户目录。")
    dest_dir = data_dir() / "poppler"
    if progress:
        progress(0, 0, "正在下载 Poppler 到用户目录…")
    env = download_env(proxy)
    packages = ["poppler-utils", "poppler-data"]
    try:
        out = subprocess.check_output(
            ["apt-cache", "depends", "--important", "poppler-utils"],
            text=True,
            stderr=subprocess.DEVNULL,
        )
        for line in out.splitlines():
            text = line.strip()
            if "libpoppler" in text and ":" in text:
                name = text.split(":", 1)[1].strip()
                if name and name not in packages:
                    packages.append(name)
    except (subprocess.SubprocessError, OSError):
        packages.append("libpoppler147")
    with tempfile.TemporaryDirectory(prefix="search-poppler-deb-") as tmp:
        tmp_dir = Path(tmp)
        extract_dir = tmp_dir / "extract"
        extract_dir.mkdir()
        for package in packages:
            if progress:
                progress(0, 0, f"下载 {package}")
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
        debs = list(tmp_dir.glob("*.deb"))
        if not debs:
            raise RuntimeError("没有下载到 Poppler 软件包。请选择已经下载的本地文件。")
        for deb in debs:
            subprocess.check_call(["dpkg-deb", "-x", str(deb), str(extract_dir)])
        found = _find_named_file(extract_dir, ("pdftotext", "pdftoppm"))
        if not found:
            raise RuntimeError("下载的软件包里没有 pdftotext。请选择已经下载的本地文件。")
        if dest_dir.exists():
            shutil.rmtree(dest_dir)
        (dest_dir / "lib").mkdir(parents=True)
        lib_root = extract_dir / "usr" / "lib"
        if lib_root.is_dir():
            for path in lib_root.rglob("libpoppler*"):
                if path.is_file():
                    shutil.copy2(path, dest_dir / "lib" / path.name)
        share_src = extract_dir / "usr" / "share" / "poppler"
        if share_src.is_dir():
            shutil.copytree(share_src, dest_dir / "share" / "poppler")
        bin_dir = Path(found).parent
        for name in ("pdftotext", "pdftoppm", "pdfinfo"):
            real_bin = bin_dir / name
            if real_bin.is_file():
                binary = dest_dir / f"{name}.bin"
                shutil.copy2(real_bin, binary)
                binary.chmod(binary.stat().st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)
                wrapper = dest_dir / name
                wrapper.write_text(
                    "#!/bin/sh\n"
                    'HERE=$(CDPATH= cd -- "$(dirname "$0")" && pwd)\n'
                    'export LD_LIBRARY_PATH="$HERE/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"\n'
                    'if [ -d "$HERE/share/poppler" ]; then\n'
                    '  export POPPLER_DATADIR="$HERE/share/poppler"\n'
                    "fi\n"
                    f'exec "$HERE/{name}.bin" "$@"\n',
                    encoding="utf-8",
                )
                wrapper.chmod(wrapper.stat().st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)
        exe = dest_dir / "pdftotext"
        if not exe.is_file():
            raise RuntimeError("已经下载，但仍找不到 pdftotext。")
        if progress:
            progress(0, 0, f"pdftotext 已就绪：{exe}")
        return str(exe)


def download_poppler(progress: Progress = None, proxy: Optional[str] = None) -> str:
    if sys.platform == "win32":
        with tempfile.TemporaryDirectory(prefix="search-poppler-") as tmp:
            zip_path = Path(tmp) / POPPLER_WINDOWS_ZIP
            download_file(POPPLER_WINDOWS_URL, zip_path, progress=progress, proxy=proxy)
            return install_poppler_from_path(zip_path, progress=progress)
    if sys.platform.startswith("linux"):
        return _download_poppler_linux(progress=progress, proxy=proxy)
    raise RuntimeError("请选择已经下载的本地文件，窗口会装到用户目录。")


def missing_python_packages() -> list[str]:
    add_local_site()
    missing = []
    for module, package in PYTHON_PACKAGES:
        try:
            __import__(module)
        except Exception:
            missing.append(package)
    return missing


def install_python_from_path(path: str | Path, progress: Progress = None, proxy: Optional[str] = None) -> None:
    src = Path(path).expanduser().resolve()
    if not src.exists():
        raise RuntimeError(f"文件不存在：{src}")
    if getattr(sys, "frozen", False):
        raise RuntimeError("打包后的程序已带上常用 Python 包。缺的包请重新打包，或改用 python search_gui.py。")
    local_site().mkdir(parents=True, exist_ok=True)
    cmd = [sys.executable, "-m", "pip", "install", "--upgrade", "--target", str(local_site())]
    if src.is_dir():
        wheels = sorted(src.glob("*.whl"))
        if not wheels:
            raise RuntimeError("这个文件夹里没有 .whl。请选择下载好的 Python 包文件。")
        cmd.extend(str(item) for item in wheels)
    elif src.suffix.lower() in {".whl", ".zip", ".tar.gz"}:
        cmd.append(str(src))
    else:
        raise RuntimeError("请选择 .whl 文件，或放着这些文件的文件夹。")
    env = download_env(proxy)
    if progress:
        progress(0, 0, f"正在安装：{src.name}")
    try:
        subprocess.check_call(cmd, env=env)
    except (subprocess.SubprocessError, OSError) as exc:
        raise RuntimeError(f"安装 Python 包失败：{exc}") from exc
    add_local_site()


def install_python_packages(packages: list[str], progress: Progress = None, proxy: Optional[str] = None) -> None:
    if getattr(sys, "frozen", False):
        raise RuntimeError("打包后的程序已带上常用 Python 包。缺的包请重新打包，或改用 python search_gui.py。")
    if not packages:
        return
    local_site().mkdir(parents=True, exist_ok=True)
    cmd = [sys.executable, "-m", "pip", "install", "--upgrade", "--target", str(local_site()), *packages]
    env = download_env(proxy)
    if progress:
        progress(0, 0, f"计划安装到：{local_site()}")
        progress(0, 0, "安装 " + "、".join(packages))
    try:
        subprocess.check_call(cmd, env=env)
    except (subprocess.SubprocessError, OSError) as exc:
        raise RuntimeError(f"安装 Python 包失败：{exc}") from exc
    add_local_site()


def check_deps() -> list[str]:
    add_local_site()
    lines = []
    missing = missing_python_packages()
    if missing:
        lines.append("Python 包缺少：" + "、".join(missing))
    else:
        lines.append("Python 包：已齐")
    lines.append("rg：" + (find_rg() or "没有，纯文本会改用 Python 扫"))
    lines.append("pdftotext：" + (find_pdftotext() or "没有，PDF 先用 pypdf"))
    lines.append("LibreOffice：" + (find_soffice() or "没有"))
    if not find_soffice() and not any(shutil.which(name) for name in ("antiword", "catdoc")):
        lines.append(".doc / .wps：功能受限，缺抽取工具")
    try:
        import xlrd  # noqa: F401
        xls_ok = True
    except Exception:
        xls_ok = False
    if not xls_ok and not find_soffice() and not shutil.which("xls2csv"):
        lines.append(".xls / .et：功能受限，缺抽取工具")
    return lines


def fix_deps(progress: Progress = None, proxy: Optional[str] = None, wanted: Optional[Iterable[str]] = None) -> list[str]:
    notes = []
    want = set(wanted) if wanted is not None else {"python", "rg", "poppler", "libreoffice"}
    missing = missing_python_packages()
    if "python" in want and missing:
        if getattr(sys, "frozen", False):
            notes.append("打包程序里缺少：" + "、".join(missing))
        else:
            if progress:
                progress(0, 0, f"计划安装到：{local_site()}")
            install_python_packages(missing, progress=progress, proxy=proxy)
            notes.append("已安装 Python 包：" + "、".join(missing))
    if "rg" in want:
        if find_rg():
            notes.append("rg 已在")
        else:
            if progress:
                dest = data_dir() / ("rg.exe" if sys.platform == "win32" else "rg")
                if sys.platform.startswith("linux") and apt_package_available("ripgrep"):
                    progress(0, 0, f"计划：先用 apt 安装 rg；不成再放到 {dest}")
                else:
                    progress(0, 0, f"计划安装到：{dest}")
            auto_install_rg(progress=progress, proxy=proxy)
            notes.append("已安装 rg")
    if "poppler" in want:
        if find_pdftotext():
            notes.append("pdftotext 已在")
        else:
            if progress:
                dest = data_dir() / "poppler"
                if sys.platform.startswith("linux") and apt_package_available("poppler-utils"):
                    progress(0, 0, f"计划：先用 apt 安装 Poppler；不成再放到 {dest}")
                else:
                    progress(0, 0, f"计划安装到：{dest}")
            auto_install_poppler(progress=progress, proxy=proxy)
            notes.append("已安装 Poppler")
    if "libreoffice" in want and not find_soffice():
        notes.append("没有 LibreOffice。请自行安装，或选择已经下载的安装包。")
    notes.extend(check_deps())
    return notes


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


def apt_install(packages: list[str], progress: Progress = None) -> None:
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
    if progress:
        progress(0, 0, "apt 安装：" + " ".join(packages))
    try:
        subprocess.check_call(cmd, env=env)
    except (subprocess.SubprocessError, OSError) as exc:
        raise RuntimeError(f"apt 安装失败：{exc}") from exc


def auto_install_rg(progress: Progress = None, proxy: Optional[str] = None) -> str:
    found = find_rg()
    if found:
        return found
    if sys.platform.startswith("linux") and apt_package_available("ripgrep"):
        try:
            apt_install(["ripgrep"], progress=progress)
            found = find_rg()
            if found:
                return found
        except RuntimeError as exc:
            if progress:
                progress(0, 0, f"{exc} 改下载到用户目录。")
    return download_rg(progress=progress, proxy=proxy)


def auto_install_poppler(progress: Progress = None, proxy: Optional[str] = None) -> str:
    found = find_pdftotext()
    if found:
        return found
    if sys.platform.startswith("linux") and apt_package_available("poppler-utils"):
        try:
            packages = ["poppler-utils"]
            if apt_package_available("poppler-data"):
                packages.append("poppler-data")
            apt_install(packages, progress=progress)
            found = find_pdftotext()
            if found:
                return found
        except RuntimeError as exc:
            if progress:
                progress(0, 0, f"{exc} 改下载到用户目录。")
    return download_poppler(progress=progress, proxy=proxy)


def open_local_installer(path: str | Path) -> str:
    target = Path(path).expanduser().resolve()
    if not target.is_file():
        raise RuntimeError(f"文件不存在：{target}")
    if sys.platform == "win32":
        os.startfile(str(target))  # type: ignore[attr-defined]
    elif sys.platform == "darwin":
        subprocess.Popen(["open", str(target)])
    else:
        opener = shutil.which("xdg-open")
        if not opener:
            raise RuntimeError(f"请自己打开这个安装包：{target}")
        subprocess.Popen([opener, str(target)])
    return f"已打开安装包：{target}\n请按安装程序完成。装好后再点检查依赖。"


def _cancelled(cancel: Cancel) -> bool:
    return bool(cancel and cancel())


def _read_text(path: Path) -> str:
    raw = path.read_bytes()
    for enc in ("utf-8-sig", "utf-8", "gb18030", "utf-16"):
        try:
            return raw.decode(enc)
        except UnicodeDecodeError:
            continue
    return raw.decode("utf-8", errors="replace")


def _cache_key(path: Path) -> str:
    stat = path.stat()
    raw = f"{path.resolve()}|{stat.st_mtime_ns}|{stat.st_size}"
    return hashlib.sha1(raw.encode("utf-8", errors="replace")).hexdigest()


def _cache_get(path: Path) -> Optional[str]:
    cache = data_dir() / "extract" / (_cache_key(path) + ".txt")
    if not cache.is_file():
        return None
    try:
        return cache.read_text(encoding="utf-8")
    except OSError:
        return None


def _cache_put(path: Path, text: str) -> None:
    folder = data_dir() / "extract"
    try:
        folder.mkdir(parents=True, exist_ok=True)
        (folder / (_cache_key(path) + ".txt")).write_text(text, encoding="utf-8")
    except OSError:
        pass


def extract_docx(path: Path) -> str:
    from docx import Document

    doc = Document(str(path))
    parts = [p.text for p in doc.paragraphs if p.text]
    for table in doc.tables:
        for row in table.rows:
            parts.append("\t".join(cell.text for cell in row.cells))
    return "\n".join(parts)


def extract_xlsx(path: Path) -> str:
    from openpyxl import load_workbook

    book = load_workbook(str(path), read_only=True, data_only=True)
    parts: list[str] = []
    try:
        for sheet in book.worksheets:
            parts.append(f"[{sheet.title}]")
            for row in sheet.iter_rows(values_only=True):
                cells = ["" if cell is None else str(cell) for cell in row]
                if any(cells):
                    parts.append("\t".join(cells))
    finally:
        book.close()
    return "\n".join(parts)


def extract_pdf(path: Path) -> str:
    from pypdf import PdfReader

    reader = PdfReader(str(path))
    parts = []
    for page in reader.pages:
        text = page.extract_text() or ""
        if text.strip():
            parts.append(text)
    text = "\n".join(parts)
    if text.strip():
        return text
    tool = find_pdftotext()
    if not tool:
        return ""
    try:
        out = subprocess.check_output(
            [tool, "-q", "-enc", "UTF-8", str(path), "-"],
            stderr=subprocess.DEVNULL,
            timeout=60,
        )
    except (subprocess.SubprocessError, OSError):
        return ""
    return out.decode("utf-8", errors="replace")


def _run_extractor(cmd: list[str]) -> str:
    try:
        out = subprocess.check_output(cmd, stderr=subprocess.DEVNULL, timeout=60)
    except (subprocess.SubprocessError, OSError):
        return ""
    return out.decode("utf-8", errors="replace")


def extract_doc(path: Path) -> str:
    for name in ("antiword", "catdoc"):
        tool = shutil.which(name)
        if tool:
            text = _run_extractor([tool, str(path)])
            if text.strip():
                return text
    return ""


def extract_xls(path: Path) -> str:
    try:
        import xlrd
    except ImportError:
        xlrd = None
    if xlrd is not None:
        try:
            book = xlrd.open_workbook(str(path))
        except Exception:
            book = None
        if book is not None:
            parts = []
            for sheet in book.sheets():
                parts.append(f"[{sheet.name}]")
                for row_idx in range(sheet.nrows):
                    cells = [str(sheet.cell_value(row_idx, col)) for col in range(sheet.ncols)]
                    if any(cell.strip() for cell in cells):
                        parts.append("\t".join(cells))
            return "\n".join(parts)
    tool = shutil.which("xls2csv")
    if tool:
        return _run_extractor([tool, str(path)])
    return ""


def find_soffice() -> str:
    for name in ("soffice", "libreoffice"):
        found = shutil.which(name)
        if found:
            return found
    if sys.platform == "win32":
        for key in ("PROGRAMFILES", "PROGRAMFILES(X86)"):
            base = os.environ.get(key) or ""
            if not base:
                continue
            candidate = Path(base) / "LibreOffice" / "program" / "soffice.exe"
            if candidate.is_file():
                return str(candidate)
    if sys.platform == "darwin":
        candidate = Path("/Applications/LibreOffice.app/Contents/MacOS/soffice")
        if candidate.is_file():
            return str(candidate)
    return ""


def extract_via_libreoffice(path: Path) -> str:
    tool = find_soffice()
    if not tool:
        return ""
    try:
        with tempfile.TemporaryDirectory(prefix="search-lo-") as tmp:
            subprocess.check_output(
                [tool, "--headless", "--convert-to", "txt:Text", "--outdir", tmp, str(path)],
                stderr=subprocess.DEVNULL,
                timeout=120,
            )
            produced = sorted(Path(tmp).glob("*.txt"))
            if not produced:
                return ""
            return _read_text(produced[0])
    except (subprocess.SubprocessError, OSError):
        return ""


def extract_office(path: Path, allow_libreoffice: bool = False) -> tuple[str, str]:
    """返回 (正文, 跳过原因)。跳过原因为空表示抽到了，正文仍可能是空串。"""
    ext = path.suffix.lower()
    cached = _cache_get(path)
    if cached is not None:
        return cached, ""
    try:
        if ext == ".docx":
            text = extract_docx(path)
        elif ext == ".xlsx":
            text = extract_xlsx(path)
        elif ext == ".pdf":
            text = extract_pdf(path)
        elif ext in {".doc", ".wps"}:
            text = extract_doc(path)
            if not text.strip() and allow_libreoffice:
                text = extract_via_libreoffice(path)
            if not text.strip():
                return "", "功能受限：没有能抽取 .doc / .wps 的工具"
        elif ext in {".xls", ".et"}:
            text = extract_xls(path)
            if not text.strip() and allow_libreoffice:
                text = extract_via_libreoffice(path)
            if not text.strip():
                return "", "功能受限：没有能抽取 .xls / .et 的工具"
        else:
            return "", "不支持的类型"
    except Exception as exc:
        return "", f"抽取失败：{exc}"
    _cache_put(path, text)
    return text, ""


def default_workers() -> int:
    cpu = os.cpu_count() or 1
    return max(1, min(8, cpu))


def kind_of_ext(ext: str) -> str:
    ext = ext.lower()
    if ext in TEXT_EXTS:
        return "text"
    if ext in WORD_EXTS:
        return "word"
    if ext in EXCEL_EXTS:
        return "excel"
    if ext in PDF_EXTS:
        return "pdf"
    return ""


def _compile(query: str, case_sensitive: bool, regex: bool, whole_word: bool = False) -> re.Pattern[str]:
    flags = 0 if case_sensitive else re.IGNORECASE
    body = query if regex else re.escape(query)
    if whole_word:
        body = rf"(?<!\w)(?:{body})(?!\w)"
    return re.compile(body, flags)


def _split_words(text: str) -> list[str]:
    parts = re.split(r"[\s,，;；]+", text or "")
    return [part for part in parts if part]


def _excluded(text: str, exclude: str, case_sensitive: bool) -> bool:
    words = _split_words(exclude)
    if not words:
        return False
    hay = text if case_sensitive else text.lower()
    for word in words:
        needle = word if case_sensitive else word.lower()
        if needle in hay:
            return True
    return False


def _blacklisted(path: Path, root: Path, blacklist: str, case_sensitive: bool) -> bool:
    if not blacklist.strip():
        return False
    try:
        shown = str(path.relative_to(root))
    except ValueError:
        shown = str(path)
    return _excluded(shown, blacklist, case_sensitive) or _excluded(path.name, blacklist, case_sensitive)


def _name_haystack(path: Path, root: Path) -> str:
    try:
        shown = str(path.relative_to(root))
    except ValueError:
        shown = str(path)
    return f"{shown}\n{path.name}"


def _compile_words(text: str, case_sensitive: bool, regex: bool, whole_word: bool) -> list[re.Pattern[str]]:
    patterns = []
    for word in _split_words(text):
        patterns.append(_compile(word, case_sensitive, regex, whole_word))
    return patterns


def _has_all(text: str, patterns: list[re.Pattern[str]]) -> bool:
    return all(pattern.search(text) for pattern in patterns)


def _has_any(text: str, patterns: list[re.Pattern[str]]) -> bool:
    return any(pattern.search(text) for pattern in patterns)


def _file_text(path: Path) -> str:
    kind = kind_of_ext(path.suffix.lower())
    if kind == "text":
        try:
            return _read_text(path)
        except OSError:
            return ""
    if kind:
        text, _reason = extract_office(path, allow_libreoffice=True)
        return text
    return ""


def normalize_conditions(
    conditions: Optional[list] = None,
    exclude: str = "",
    blacklist: str = "",
) -> list[Condition]:
    found: list[Condition] = []
    for item in conditions or []:
        if isinstance(item, Condition):
            text = item.text.strip()
            op = item.op
            where = item.where
            opened = bool(item.open)
            closed = bool(item.close)
            join = item.join
        elif isinstance(item, dict):
            text = str(item.get("text") or "").strip()
            op = str(item.get("op") or "must")
            where = str(item.get("where") or "both")
            opened = bool(item.get("open"))
            closed = bool(item.get("close"))
            join = str(item.get("join") or "and")
        else:
            continue
        if not text:
            continue
        if op not in {"must", "any", "must_not"}:
            op = "must"
        if where not in {"name", "content", "both"}:
            where = "both"
        if join not in {"and", "or"}:
            join = "and"
        found.append(Condition(op, text, where, opened, closed, join))
    if blacklist.strip():
        found.append(Condition("must_not", blacklist, "name"))
    if exclude.strip():
        found.append(Condition("must_not", exclude, "content"))
    return found


def _condition_patterns(
    conditions: list[Condition],
    case_sensitive: bool,
    regex: bool,
    whole_word: bool,
) -> list[tuple[Condition, list[re.Pattern[str]], Optional[BoolNode]]]:
    compiled = []
    for item in conditions:
        expr = None
        if not regex:
            expr = parse_bool_query(item.text)
        if expr is not None:
            compile_bool(expr, case_sensitive, whole_word)
            terms = positive_terms(expr) or [item.text]
            patterns = [_compile(term, case_sensitive, False, whole_word) for term in terms]
        else:
            patterns = _compile_words(item.text, case_sensitive, regex, whole_word)
        compiled.append((item, patterns, expr))
    return compiled


def _row_matches(item: Condition, patterns: list[re.Pattern[str]], expr: Optional[BoolNode], hay: str) -> bool:
    if expr is not None:
        ok = eval_bool(expr, hay)
        return (not ok) if item.op == "must_not" else ok
    if not patterns:
        return True
    if item.op == "must":
        return _has_all(hay, patterns)
    if item.op == "any":
        return _has_any(hay, patterns)
    if item.op == "must_not":
        return not _has_any(hay, patterns)
    return True


def _row_passes(
    path: Path,
    root: Path,
    text: Optional[str],
    item: Condition,
    patterns: list[re.Pattern[str]],
    expr: Optional[BoolNode],
) -> bool:
    name_ok = _row_matches(item, patterns, expr, _name_haystack(path, root))
    if item.where == "name" or text is None:
        return True if item.where == "content" and text is None else name_ok
    content_ok = _row_matches(item, patterns, expr, text)
    if item.where == "content":
        return content_ok
    return name_ok and content_ok


def _has_group_logic(compiled: list[tuple[Condition, list[re.Pattern[str]], Optional[BoolNode]]]) -> bool:
    return any(item.open or item.close or item.join == "or" or expr is not None for item, _patterns, expr in compiled)


def _eval_group(matches: list[bool], items: list[Condition]) -> bool:
    if not items:
        return True
    if not any(item.open or item.close or item.join == "or" for item in items):
        return all(matches)
    tokens: list[str] = []
    for index, item in enumerate(items):
        if index:
            tokens.append(item.join if item.join in {"and", "or"} else "and")
        if item.open:
            tokens.append("(")
        tokens.append(f"#{index}")
        if item.close:
            tokens.append(")")

    class Parser:
        def __init__(self) -> None:
            self.pos = 0

        def peek(self) -> str:
            return tokens[self.pos] if self.pos < len(tokens) else ""

        def parse_or(self) -> bool:
            value = self.parse_and()
            while self.peek() == "or":
                self.pos += 1
                right = self.parse_and()
                value = value or right
            return value

        def parse_and(self) -> bool:
            value = self.parse_primary()
            while self.peek() == "and":
                self.pos += 1
                right = self.parse_primary()
                value = value and right
            return value

        def parse_primary(self) -> bool:
            token = self.peek()
            if token == "(":
                self.pos += 1
                value = self.parse_or()
                if self.peek() != ")":
                    raise ValueError("条件括号没有配对")
                self.pos += 1
                return value
            if token.startswith("#"):
                self.pos += 1
                return matches[int(token[1:])]
            raise ValueError("条件括号没有配对")

    parser = Parser()
    value = parser.parse_or()
    if parser.peek():
        raise ValueError("条件括号没有配对")
    return value


def _passes_conditions(
    path: Path,
    root: Path,
    text: Optional[str],
    compiled: list[tuple[Condition, list[re.Pattern[str]], Optional[BoolNode]]],
) -> bool:
    if not compiled:
        return True
    items = [item for item, _patterns, _expr in compiled]
    matches = [_row_passes(path, root, text, item, patterns, expr) for item, patterns, expr in compiled]
    return _eval_group(matches, items)


def _passes_name(path: Path, root: Path, compiled: list[tuple[Condition, list[re.Pattern[str]], Optional[BoolNode]]]) -> bool:
    if _has_group_logic(compiled):
        return True
    return _passes_conditions(path, root, None, compiled)


def _passes_content(text: str, compiled: list[tuple[Condition, list[re.Pattern[str]], Optional[BoolNode]]]) -> bool:
    return all(
        True if item.where == "name" else _row_matches(item, patterns, expr, text)
        for item, patterns, expr in compiled
    )


def _needs_content(compiled: list[tuple[Condition, list[re.Pattern[str]], Optional[BoolNode]]]) -> bool:
    return any(item.where in {"content", "both"} and (patterns or expr is not None) for item, patterns, expr in compiled)


def _snippet(text: str, match: re.Match[str]) -> str:
    start = max(0, match.start() - SNIPPET)
    end = min(len(text), match.end() + SNIPPET)
    piece = text[start:end].replace("\n", " ").replace("\r", " ")
    piece = re.sub(r"\s+", " ", piece).strip()
    if start > 0:
        piece = "…" + piece
    if end < len(text):
        piece = piece + "…"
    return piece


def _context_block(text: str, match: re.Match[str], context: int) -> str:
    if context <= 0:
        line_start = text.rfind("\n", 0, match.start()) + 1
        line_end = text.find("\n", match.end())
        if line_end < 0:
            line_end = len(text)
        line = text[line_start:line_end].replace("\r", "").strip()
        return line or _snippet(text, match)
    lines = text.splitlines()
    index = _line_of(text, match.start()) - 1
    start = max(0, index - context)
    end = min(len(lines), index + context + 1)
    return "\n".join(lines[start:end])


def _line_of(text: str, index: int) -> int:
    return text.count("\n", 0, index) + 1


def _match_text(
    path: Path,
    text: str,
    pattern: re.Pattern[str],
    kind: str,
    limit: int,
    context: int = 0,
) -> list[Hit]:
    hits: list[Hit] = []
    seen_lines: set[int] = set()
    for match in pattern.finditer(text):
        line = _line_of(text, match.start())
        if context > 0 and line in seen_lines:
            continue
        seen_lines.add(line)
        snippet = _context_block(text, match, context)
        hits.append(Hit(str(path), kind, snippet, line))
        if len(hits) >= limit:
            break
    return hits


def _match_patterns(
    path: Path,
    text: str,
    patterns: list[re.Pattern[str]],
    kind: str,
    limit: int,
    context: int = 0,
    require_all: bool = True,
) -> list[Hit]:
    if not patterns:
        return []
    matched = all(pattern.search(text) for pattern in patterns) if require_all else any(pattern.search(text) for pattern in patterns)
    if not matched:
        return []
    hits: list[Hit] = []
    seen: set[tuple[int, str]] = set()
    for pattern in patterns:
        for hit in _match_text(path, text, pattern, kind, limit, context):
            key = (hit.line, hit.snippet)
            if key in seen:
                continue
            seen.add(key)
            hits.append(hit)
            if len(hits) >= limit:
                return hits
    return hits


def iter_files(root: Path, recursive: bool) -> Iterable[Path]:
    if root.is_file():
        yield root
        return
    if not recursive:
        try:
            entries = list(root.iterdir())
        except OSError:
            return
        for path in entries:
            if path.is_file():
                yield path
        return
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames[:] = [name for name in dirnames if name not in SKIP_DIRS and not name.startswith(".")]
        for name in filenames:
            yield Path(dirpath) / name


def _wanted(path: Path, kinds: set[str], exts: Optional[set[str]]) -> str:
    ext = path.suffix.lower()
    if exts is not None and ext not in exts:
        return ""
    kind = kind_of_ext(ext)
    if kind and kind in kinds:
        return kind
    return ""


def query_patterns(query: str, case_sensitive: bool, regex: bool, whole_word: bool = False) -> list[re.Pattern[str]]:
    query = query.strip()
    if not query:
        return []
    if regex:
        return [_compile(query, case_sensitive, True, whole_word)]
    words = highlight_terms(query) or [query]
    return [_compile(word, case_sensitive, False, whole_word) for word in words]


BOOL_OR = {"or", "或"}
BOOL_AND = {"and", "和", "与"}
BOOL_NOT = {"not", "非"}


@dataclass
class BoolNode:
    kind: str
    value: str = ""
    pattern: Optional[re.Pattern[str]] = None
    children: list = field(default_factory=list)


def _tokenize_bool(query: str) -> list[str]:
    text = (query or "").replace("（", "(").replace("）", ")")
    text = re.sub(r"([()])", r" \1 ", text)
    return [part for part in text.split() if part]


def _bool_op(token: str) -> str:
    low = token.lower()
    if low in BOOL_OR or token in BOOL_OR:
        return "or"
    if low in BOOL_AND or token in BOOL_AND:
        return "and"
    if low in BOOL_NOT or token in BOOL_NOT:
        return "not"
    return ""


def looks_like_bool(query: str) -> bool:
    tokens = _tokenize_bool(query)
    return any(token in {"(", ")"} or _bool_op(token) for token in tokens)


class _BoolParser:
    def __init__(self, tokens: list[str]) -> None:
        self.tokens = tokens
        self.pos = 0

    def peek(self) -> str:
        if self.pos >= len(self.tokens):
            return ""
        return self.tokens[self.pos]

    def parse(self) -> BoolNode:
        node = self.parse_or()
        if self.peek():
            raise ValueError("表达式无效")
        return node

    def parse_or(self) -> BoolNode:
        node = self.parse_and()
        while _bool_op(self.peek()) == "or":
            self.pos += 1
            node = BoolNode("or", children=[node, self.parse_and()])
        return node

    def parse_and(self) -> BoolNode:
        node = self.parse_not()
        while True:
            if _bool_op(self.peek()) == "and":
                self.pos += 1
                node = BoolNode("and", children=[node, self.parse_not()])
                continue
            nxt = self.peek()
            if nxt and nxt != ")" and _bool_op(nxt) not in {"or", "and"}:
                node = BoolNode("and", children=[node, self.parse_not()])
                continue
            break
        return node

    def parse_not(self) -> BoolNode:
        if _bool_op(self.peek()) == "not":
            self.pos += 1
            return BoolNode("not", children=[self.parse_not()])
        return self.parse_primary()

    def parse_primary(self) -> BoolNode:
        token = self.peek()
        if token == "(":
            self.pos += 1
            node = self.parse_or()
            if self.peek() != ")":
                raise ValueError("括号没有配对")
            self.pos += 1
            return node
        if not token or token == ")" or _bool_op(token):
            raise ValueError("表达式无效")
        self.pos += 1
        return BoolNode("term", value=token)


def parse_bool_query(query: str) -> Optional[BoolNode]:
    query = (query or "").strip()
    if not query or not looks_like_bool(query):
        return None
    return _BoolParser(_tokenize_bool(query)).parse()


def positive_terms(node: BoolNode) -> list[str]:
    found: list[str] = []

    def walk(item: BoolNode, negated: bool) -> None:
        if item.kind == "not":
            walk(item.children[0], True)
            return
        if item.kind == "term":
            if not negated and item.value not in found:
                found.append(item.value)
            return
        for child in item.children:
            walk(child, negated)

    walk(node, False)
    return found


def highlight_terms(query: str) -> list[str]:
    query = (query or "").strip()
    if not query:
        return []
    try:
        node = parse_bool_query(query)
    except ValueError:
        node = None
    if node is not None:
        return positive_terms(node)
    return _split_words(query) or [query]


def compile_bool(node: BoolNode, case_sensitive: bool, whole_word: bool) -> None:
    if node.kind == "term":
        node.pattern = _compile(node.value, case_sensitive, False, whole_word)
    for child in node.children:
        compile_bool(child, case_sensitive, whole_word)


def eval_bool(node: BoolNode, text: str) -> bool:
    if node.kind == "term":
        return bool(node.pattern and node.pattern.search(text))
    if node.kind == "not":
        return not eval_bool(node.children[0], text)
    if node.kind == "and":
        return all(eval_bool(child, text) for child in node.children)
    if node.kind == "or":
        return any(eval_bool(child, text) for child in node.children)
    return False


def _search_names_expr(files: list[Path], node: BoolNode) -> list[Hit]:
    hits = []
    for path in files:
        if eval_bool(node, path.name):
            hits.append(Hit(str(path), "name", path.name, 0))
    return hits


def _search_names(files: list[Path], patterns: list[re.Pattern[str]], require_all: bool = True) -> list[Hit]:
    hits = []
    for path in files:
        if not patterns:
            continue
        matched = all(pattern.search(path.name) for pattern in patterns) if require_all else any(pattern.search(path.name) for pattern in patterns)
        if matched:
            hits.append(Hit(str(path), "name", path.name, 0))
    return hits


def _rg_text(
    rg: str,
    root: Path,
    query: str,
    recursive: bool,
    case_sensitive: bool,
    regex: bool,
    whole_word: bool,
    exts: Optional[set[str]],
) -> list[Hit]:
    cmd = [rg, "--json", "--no-messages"]
    if not regex:
        cmd.append("-F")
    if not case_sensitive:
        cmd.append("-i")
    if whole_word:
        cmd.append("-w")
    if not recursive:
        cmd.extend(["--max-depth", "1"])
    chosen = TEXT_EXTS if exts is None else (TEXT_EXTS & exts)
    if not chosen:
        return []
    for ext in sorted(chosen):
        cmd.extend(["-g", f"*{ext}"])
    if CONVERT_DIRNAME not in root.resolve().parts:
        cmd.extend(["-g", f"!**/{CONVERT_DIRNAME}/**"])
    cmd.extend(["--", query, str(root)])
    try:
        proc = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, check=False)
    except OSError:
        return []
    hits: list[Hit] = []
    for line in proc.stdout.splitlines():
        try:
            item = json.loads(line)
        except json.JSONDecodeError:
            continue
        if item.get("type") != "match":
            continue
        data = item.get("data") or {}
        path = ((data.get("path") or {}).get("text")) or ""
        lines = ((data.get("lines") or {}).get("text")) or ""
        number = int(data.get("line_number") or 0)
        snippet = re.sub(r"\s+", " ", lines).strip()
        if path:
            hits.append(Hit(path, "text", snippet, number))
    return hits


def search(
    root: str | Path,
    query: str,
    *,
    kinds: Optional[set[str]] = None,
    exts: Optional[set[str]] = None,
    recursive: bool = True,
    case_sensitive: bool = False,
    regex: bool = False,
    whole_word: bool = False,
    exclude: str = "",
    blacklist: str = "",
    conditions: Optional[list] = None,
    query_any: bool = False,
    context: int = 0,
    scope: str = "all",
    workers: int = 0,
    per_file: int = 8,
    progress: Progress = None,
    cancel: Cancel = None,
) -> SearchResult:
    result = SearchResult()
    query = query.strip()
    base = Path(root).expanduser()
    if not base.exists():
        result.skipped.append(f"目录不存在：{base}")
        return result
    kinds = set(kinds or {"text", "word", "excel", "pdf", "name"})
    if scope == "name":
        kinds = {"name"}
    elif scope == "content":
        kinds.discard("name")
    context = max(0, int(context or 0))
    expr = None
    conditions_only = not query
    try:
        compiled = _condition_patterns(
            normalize_conditions(conditions, exclude, blacklist),
            case_sensitive,
            regex,
            whole_word,
        )
        if compiled:
            _eval_group([True] * len(compiled), [item for item, _patterns, _expr in compiled])
        if conditions_only:
            patterns = []
            for item, pats, _expr in compiled:
                if item.op != "must_not":
                    patterns.extend(pats)
            if not patterns:
                return result
        else:
            if not regex:
                expr = parse_bool_query(query)
            if expr is not None:
                compile_bool(expr, case_sensitive, whole_word)
                terms = positive_terms(expr)
                if not terms:
                    result.skipped.append("表达式里至少要有一个要找的词")
                    return result
                patterns = [_compile(term, case_sensitive, False, whole_word) for term in terms]
            else:
                patterns = query_patterns(query, case_sensitive, regex, whole_word)
        if not patterns:
            return result
    except ValueError as exc:
        result.skipped.append(str(exc) if str(exc) else "表达式无效")
        return result
    except re.error as exc:
        result.skipped.append(f"正则无效：{exc}")
        return result

    root_dir = base if base.is_dir() else base.parent
    files = [
        path
        for path in iter_files(base, recursive)
        if path.is_file() and _passes_name(path, root_dir, compiled)
    ]
    result.scanned = len(files)
    need_content = _needs_content(compiled)
    require_all = False if expr is not None or conditions_only else (not query_any)
    if "name" in kinds:
        if conditions_only:
            name_hits = []
            for path in files:
                hay = path.name
                if scope != "name" and patterns and not any(pattern.search(hay) for pattern in patterns):
                    continue
                name_hits.append(Hit(str(path), "name", path.name, 0))
        else:
            name_hits = _search_names_expr(files, expr) if expr is not None else _search_names(files, patterns, require_all)
        for hit in name_hits:
            path = Path(hit.path)
            text = _file_text(path) if need_content else None
            if not _passes_conditions(path, root_dir, text, compiled):
                continue
            result.hits.append(hit)

    text_files = [path for path in files if _wanted(path, kinds, exts) == "text"]
    use_rg = (
        "text" in kinds
        and not compiled
        and context <= 0
        and len(patterns) == 1
        and require_all
        and expr is None
        and not conditions_only
    )
    rg = find_rg() if use_rg else ""
    used_rg = False
    if rg and text_files and base.is_dir():
        rg_hits = _rg_text(rg, base, query, recursive, case_sensitive, regex, whole_word, exts)
        result.hits.extend(rg_hits)
        used_rg = True

    todo = []
    for path in files:
        kind = _wanted(path, kinds, exts)
        if not kind:
            continue
        if kind == "text" and used_rg:
            continue
        todo.append((path, kind))

    total = len(todo)
    lock = threading.Lock()
    done = 0
    workers = workers if workers > 0 else default_workers()

    def scan_one(path: Path, kind: str) -> tuple[list[Hit], str, bool]:
        try:
            size = path.stat().st_size
        except OSError:
            return [], "", False
        limit = MAX_TEXT_BYTES if kind == "text" else MAX_OFFICE_BYTES
        if size > limit:
            return [], f"太大，跳过：{path}", False
        if kind == "text":
            try:
                text = _read_text(path)
            except OSError as exc:
                return [], f"读不了：{path}（{exc}）", False
        else:
            text, reason = extract_office(path, allow_libreoffice=True)
            if reason:
                return [], f"{path.name}：{reason}", False
            if kind == "pdf" and not text.strip():
                return [], "", True
        if not _passes_conditions(path, root_dir, text, compiled):
            return [], "", False
        if expr is not None and not eval_bool(expr, text):
            return [], "", False
        hits = _match_patterns(path, text, patterns, kind, per_file, context, require_all)
        if conditions_only and not hits:
            first = next((line.strip() for line in text.splitlines() if line.strip()), path.name)
            hits = [Hit(str(path), kind, first, 1)]
        return hits, "", False

    if todo:
        with ThreadPoolExecutor(max_workers=workers) as pool:
            futures = [pool.submit(scan_one, path, kind) for path, kind in todo]
            for fut in as_completed(futures):
                if _cancelled(cancel):
                    result.stopped = True
                    for pending in futures:
                        pending.cancel()
                    break
                try:
                    hits, note, empty = fut.result()
                except CancelledError:
                    continue
                with lock:
                    done += 1
                    result.hits.extend(hits)
                    if note:
                        result.skipped.append(note)
                        if note.startswith("功能受限") or "功能受限" in note:
                            result.limited.append(note)
                    if empty:
                        result.empty_pdf += 1
                    current = done
                if progress:
                    progress(current, total, "")
    result.hits.sort(key=lambda hit: (hit.kind, hit.path.lower(), hit.line))
    return result


def _inside(path: Path, folder: Path) -> bool:
    try:
        path.resolve().relative_to(folder.resolve())
        return True
    except ValueError:
        return False


def convert_one(path: Path, src_root: Path, out_root: Path) -> tuple[str, str]:
    rel = path.relative_to(src_root) if src_root.is_dir() else Path(path.name)
    dest = (out_root / rel).with_suffix(".txt")
    dest.parent.mkdir(parents=True, exist_ok=True)
    ext = path.suffix.lower()
    if ext in TEXT_EXTS:
        text = _read_text(path)
    else:
        text, reason = extract_office(path, allow_libreoffice=True)
        if reason:
            return "", reason
        if ext == ".pdf" and not text.strip():
            return "", "这份 PDF 没有可抽取文字"
    dest.write_text(text, encoding="utf-8")
    return str(dest), ""


def convert_folder(
    root: str | Path,
    out_dir: str | Path = "",
    *,
    recursive: bool = True,
    workers: int = 0,
    progress: Progress = None,
    cancel: Cancel = None,
) -> ConvertResult:
    result = ConvertResult()
    base = Path(root).expanduser()
    if not base.exists():
        result.skipped.append(f"目录不存在：{base}")
        return result
    src_root = base if base.is_dir() else base.parent
    out_root = Path(out_dir).expanduser() if str(out_dir).strip() else src_root / CONVERT_DIRNAME
    result.out_dir = str(out_root)
    out_root.mkdir(parents=True, exist_ok=True)

    files = []
    for path in iter_files(base, recursive):
        if not path.is_file():
            continue
        if _inside(path, out_root):
            continue
        ext = path.suffix.lower()
        if ext in TEXT_EXTS or ext in WORD_EXTS or ext in EXCEL_EXTS or ext in PDF_EXTS:
            files.append(path)

    workers = workers if workers > 0 else default_workers()
    total = len(files)
    done = 0
    lock = threading.Lock()

    def work(path: Path) -> tuple[str, str]:
        try:
            return convert_one(path, src_root, out_root)
        except Exception as exc:
            return "", f"{path.name}：转换失败：{exc}"

    if files:
        with ThreadPoolExecutor(max_workers=workers) as pool:
            futures = [pool.submit(work, path) for path in files]
            for fut in as_completed(futures):
                if _cancelled(cancel):
                    result.stopped = True
                    for pending in futures:
                        pending.cancel()
                    break
                try:
                    dest, reason = fut.result()
                except CancelledError:
                    continue
                with lock:
                    done += 1
                    if dest:
                        result.written.append(dest)
                    elif reason:
                        result.skipped.append(reason)
                        if "功能受限" in reason:
                            result.limited.append(reason)
                    current = done
                if progress:
                    progress(current, total, dest or reason)
    log_dir = out_root / "_logs"
    try:
        log_dir.mkdir(parents=True, exist_ok=True)
        (log_dir / "fail.txt").write_text("\n".join(result.skipped) + ("\n" if result.skipped else ""), encoding="utf-8")
    except OSError:
        pass
    return result


KIND_LABELS = {
    "name": "文件名",
    "text": "文本",
    "word": "Word",
    "excel": "Excel",
    "pdf": "PDF",
}
EXPORT_HEADERS = ("路径", "文件名", "类型", "行号", "命中片段", "关键字")


def export_rows(hits: list[Hit], query: str) -> list[tuple[str, str, str, str, str, str]]:
    rows = []
    for hit in hits:
        path = Path(hit.path)
        rows.append(
            (
                hit.path,
                path.name,
                KIND_LABELS.get(hit.kind, hit.kind),
                str(hit.line) if hit.line else "",
                hit.snippet.replace("\r\n", "\n"),
                query,
            )
        )
    return rows


def export_hits(hits: list[Hit], dest: str | Path, query: str = "") -> str:
    if not hits:
        raise ValueError("没有可导出的结果")
    path = Path(dest).expanduser()
    path.parent.mkdir(parents=True, exist_ok=True)
    rows = export_rows(hits, query)
    ext = path.suffix.lower()
    if ext == ".csv":
        _export_csv(path, rows)
    elif ext == ".xlsx":
        _export_xlsx(path, rows)
    elif ext == ".docx":
        _export_docx(path, rows, query)
    else:
        raise ValueError("导出格式只支持 .xlsx .csv .docx")
    return str(path)


def _export_csv(path: Path, rows: list[tuple[str, str, str, str, str, str]]) -> None:
    import csv

    with path.open("w", encoding="utf-8-sig", newline="") as handle:
        writer = csv.writer(handle)
        writer.writerow(EXPORT_HEADERS)
        writer.writerows(rows)


def _export_xlsx(path: Path, rows: list[tuple[str, str, str, str, str, str]]) -> None:
    from openpyxl import Workbook
    from openpyxl.styles import Font

    book = Workbook()
    sheet = book.active
    sheet.title = "搜索结果"
    sheet.append(list(EXPORT_HEADERS))
    for cell in sheet[1]:
        cell.font = Font(bold=True)
    for row in rows:
        sheet.append(list(row))
    sheet.auto_filter.ref = sheet.dimensions
    sheet.freeze_panes = "A2"
    widths = (56, 28, 10, 8, 56, 18)
    for index, width in enumerate(widths, start=1):
        sheet.column_dimensions[chr(64 + index)].width = width
    book.save(path)


def _export_docx(path: Path, rows: list[tuple[str, str, str, str, str, str]], query: str) -> None:
    from docx import Document

    doc = Document()
    doc.add_heading("搜索结果", level=1)
    if query:
        doc.add_paragraph(f"关键字：{query}")
    doc.add_paragraph(f"共 {len(rows)} 条")
    table = doc.add_table(rows=1, cols=len(EXPORT_HEADERS))
    table.style = "Table Grid"
    for index, title in enumerate(EXPORT_HEADERS):
        table.rows[0].cells[index].text = title
    for row in rows:
        cells = table.add_row().cells
        for index, value in enumerate(row):
            cells[index].text = value
    doc.save(path)


def main(argv: list[str]) -> int:
    if len(argv) < 2 or argv[1] in {"-h", "--help"}:
        print("用法: search_ops.py 关键字 [目录]")
        print("      search_ops.py --to-txt [目录] [输出目录]")
        print("默认搜当前目录，含子目录。转 txt 默认写到 目录/office_mirror。")
        return 0 if argv[1:] == ["--help"] or argv[1:] == ["-h"] else 2
    if argv[1] == "--to-txt":
        root = argv[2] if len(argv) > 2 else os.getcwd()
        out = argv[3] if len(argv) > 3 else ""
        converted = convert_folder(root, out)
        print(f"写出 {len(converted.written)} 个 txt 到 {converted.out_dir}")
        for note in converted.skipped[:20]:
            print(note, file=sys.stderr)
        return 0 if converted.written else 1
    query = argv[1]
    root = argv[2] if len(argv) > 2 else os.getcwd()
    found = search(root, query)
    for hit in found.hits:
        where = f":{hit.line}" if hit.line else ""
        print(f"{hit.path}{where}: {hit.snippet}")
    if found.empty_pdf:
        print(f"{found.empty_pdf} 份 PDF 没有可搜索文字", file=sys.stderr)
    for note in found.skipped[:20]:
        print(note, file=sys.stderr)
    return 0 if found.hits else 1


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
