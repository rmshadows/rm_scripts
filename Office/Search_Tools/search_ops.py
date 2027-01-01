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
import tempfile
import threading
from concurrent.futures import CancelledError, ThreadPoolExecutor, as_completed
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
        text, _reason = extract_office(path)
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
        elif isinstance(item, dict):
            text = str(item.get("text") or "").strip()
            op = str(item.get("op") or "must")
            where = str(item.get("where") or "both")
        else:
            continue
        if not text:
            continue
        if op not in {"must", "any", "must_not"}:
            op = "must"
        if where not in {"name", "content", "both"}:
            where = "both"
        found.append(Condition(op, text, where))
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
) -> list[tuple[Condition, list[re.Pattern[str]]]]:
    compiled = []
    for item in conditions:
        compiled.append((item, _compile_words(item.text, case_sensitive, regex, whole_word)))
    return compiled


def _passes_name(path: Path, root: Path, compiled: list[tuple[Condition, list[re.Pattern[str]]]]) -> bool:
    hay = _name_haystack(path, root)
    for item, patterns in compiled:
        if item.where == "content" or not patterns:
            continue
        if item.op == "must" and not _has_all(hay, patterns):
            return False
        if item.op == "any" and not _has_any(hay, patterns):
            return False
        if item.op == "must_not" and _has_any(hay, patterns):
            return False
    return True


def _passes_content(text: str, compiled: list[tuple[Condition, list[re.Pattern[str]]]]) -> bool:
    for item, patterns in compiled:
        if item.where == "name" or not patterns:
            continue
        if item.op == "must" and not _has_all(text, patterns):
            return False
        if item.op == "any" and not _has_any(text, patterns):
            return False
        if item.op == "must_not" and _has_any(text, patterns):
            return False
    return True


def _needs_content(compiled: list[tuple[Condition, list[re.Pattern[str]]]]) -> bool:
    return any(item.where in {"content", "both"} and patterns for item, patterns in compiled)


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
    words = _split_words(query) or [query]
    return [_compile(word, case_sensitive, False, whole_word) for word in words]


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
    if not query:
        return result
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
    try:
        patterns = query_patterns(query, case_sensitive, regex, whole_word)
        pattern = patterns[0]
        compiled = _condition_patterns(
            normalize_conditions(conditions, exclude, blacklist),
            case_sensitive,
            regex,
            whole_word,
        )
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
    require_all = not query_any
    if "name" in kinds:
        for hit in _search_names(files, patterns, require_all):
            if need_content:
                text = _file_text(Path(hit.path))
                if not _passes_content(text, compiled):
                    continue
            result.hits.append(hit)

    text_files = [path for path in files if _wanted(path, kinds, exts) == "text"]
    use_rg = (
        "text" in kinds
        and not compiled
        and context <= 0
        and len(patterns) == 1
        and require_all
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
            text, reason = extract_office(path)
            if reason:
                return [], f"{path.name}：{reason}", False
            if kind == "pdf" and not text.strip():
                return [], "", True
        if not _passes_content(text, compiled):
            return [], "", False
        return _match_patterns(path, text, patterns, kind, per_file, context, require_all), "", False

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
