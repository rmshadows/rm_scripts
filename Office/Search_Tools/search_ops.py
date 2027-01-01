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
import re
import shutil
import subprocess
import sys
from dataclasses import dataclass, field
from pathlib import Path
from typing import Callable, Iterable, Optional

Progress = Optional[Callable[[int, int, str], None]]
Cancel = Optional[Callable[[], bool]]

TEXT_EXTS = {
    ".txt", ".md", ".markdown", ".csv", ".log", ".json", ".xml",
    ".html", ".htm", ".py", ".sh", ".ini", ".cfg", ".yml", ".yaml",
}
WORD_EXTS = {".docx", ".doc", ".wps"}
EXCEL_EXTS = {".xlsx", ".xls", ".et"}
PDF_EXTS = {".pdf"}
SKIP_DIRS = {".git", ".svn", ".hg", "__pycache__", "node_modules", ".venv", "venv"}
MAX_TEXT_BYTES = 8 * 1024 * 1024
MAX_OFFICE_BYTES = 40 * 1024 * 1024
SNIPPET = 80


@dataclass
class Hit:
    path: str
    kind: str
    snippet: str
    line: int = 0
    note: str = ""


@dataclass
class SearchResult:
    hits: list[Hit] = field(default_factory=list)
    scanned: int = 0
    skipped: list[str] = field(default_factory=list)
    empty_pdf: int = 0
    stopped: bool = False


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


def find_rg() -> str:
    found = shutil.which("rg")
    if found:
        return found
    local = data_dir() / ("rg.exe" if sys.platform == "win32" else "rg")
    if local.is_file():
        return str(local)
    return ""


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
    tool = shutil.which("pdftotext")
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


def extract_office(path: Path) -> tuple[str, str]:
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
            if not text.strip():
                return "", "没有能抽取 .doc / .wps 的工具"
        elif ext in {".xls", ".et"}:
            text = extract_xls(path)
            if not text.strip():
                return "", "没有能抽取 .xls / .et 的工具"
        else:
            return "", "不支持的类型"
    except Exception as exc:
        return "", f"抽取失败：{exc}"
    _cache_put(path, text)
    return text, ""


def _compile(query: str, case_sensitive: bool, regex: bool) -> re.Pattern[str]:
    flags = 0 if case_sensitive else re.IGNORECASE
    if regex:
        return re.compile(query, flags)
    return re.compile(re.escape(query), flags)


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


def _line_of(text: str, index: int) -> int:
    return text.count("\n", 0, index) + 1


def _match_text(path: Path, text: str, pattern: re.Pattern[str], kind: str, limit: int) -> list[Hit]:
    hits: list[Hit] = []
    for match in pattern.finditer(text):
        hits.append(Hit(str(path), kind, _snippet(text, match), _line_of(text, match.start())))
        if len(hits) >= limit:
            break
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


def _wanted(path: Path, kinds: set[str]) -> str:
    ext = path.suffix.lower()
    if "text" in kinds and ext in TEXT_EXTS:
        return "text"
    if "word" in kinds and ext in WORD_EXTS:
        return "word"
    if "excel" in kinds and ext in EXCEL_EXTS:
        return "excel"
    if "pdf" in kinds and ext in PDF_EXTS:
        return "pdf"
    return ""


def _search_names(files: list[Path], pattern: re.Pattern[str]) -> list[Hit]:
    hits = []
    for path in files:
        match = pattern.search(path.name)
        if match:
            hits.append(Hit(str(path), "name", path.name, 0))
    return hits


def _rg_text(rg: str, root: Path, query: str, recursive: bool, case_sensitive: bool, regex: bool) -> list[Hit]:
    cmd = [rg, "--json", "--no-messages"]
    if not regex:
        cmd.append("-F")
    if not case_sensitive:
        cmd.append("-i")
    if not recursive:
        cmd.extend(["--max-depth", "1"])
    for ext in sorted(TEXT_EXTS):
        cmd.extend(["-g", f"*{ext}"])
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
    recursive: bool = True,
    case_sensitive: bool = False,
    regex: bool = False,
    per_file: int = 8,
    progress: Progress = None,
    cancel: Cancel = None,
) -> SearchResult:
    result = SearchResult()
    query = query.strip()
    if not query:
        return result
    base = Path(root).expanduser()
    if not base.exists():
        result.skipped.append(f"目录不存在：{base}")
        return result
    kinds = kinds or {"text", "word", "excel", "pdf", "name"}
    try:
        pattern = _compile(query, case_sensitive, regex)
    except re.error as exc:
        result.skipped.append(f"正则无效：{exc}")
        return result

    files = [path for path in iter_files(base, recursive) if path.is_file()]
    result.scanned = len(files)
    if "name" in kinds:
        result.hits.extend(_search_names(files, pattern))

    text_files = [path for path in files if _wanted(path, kinds) == "text"]
    rg = find_rg() if "text" in kinds else ""
    used_rg = False
    if rg and text_files and base.is_dir():
        rg_hits = _rg_text(rg, base, query, recursive, case_sensitive, regex)
        if rg_hits or not text_files:
            result.hits.extend(rg_hits)
            used_rg = True

    todo = []
    for path in files:
        kind = _wanted(path, kinds)
        if not kind:
            continue
        if kind == "text" and used_rg:
            continue
        todo.append((path, kind))

    total = len(todo)
    for index, (path, kind) in enumerate(todo, start=1):
        if _cancelled(cancel):
            result.stopped = True
            break
        if progress:
            progress(index, total, str(path))
        try:
            size = path.stat().st_size
        except OSError:
            continue
        limit = MAX_TEXT_BYTES if kind == "text" else MAX_OFFICE_BYTES
        if size > limit:
            result.skipped.append(f"太大，跳过：{path}")
            continue
        if kind == "text":
            try:
                text = _read_text(path)
            except OSError as exc:
                result.skipped.append(f"读不了：{path}（{exc}）")
                continue
            result.hits.extend(_match_text(path, text, pattern, "text", per_file))
            continue
        text, reason = extract_office(path)
        if reason:
            result.skipped.append(f"{path.name}：{reason}")
            continue
        if kind == "pdf" and not text.strip():
            result.empty_pdf += 1
            continue
        result.hits.extend(_match_text(path, text, pattern, kind, per_file))
    return result


def main(argv: list[str]) -> int:
    if len(argv) < 2 or argv[1] in {"-h", "--help"}:
        print("用法: search_ops.py 关键字 [目录]")
        print("默认搜当前目录，含子目录。")
        return 0 if argv[1:] == ["--help"] or argv[1:] == ["-h"] else 2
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
