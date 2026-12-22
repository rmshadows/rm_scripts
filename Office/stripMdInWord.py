#!/usr/bin/env python3
"""复制 Word 后去掉副本里的 Markdown 记号，并把连续空段收成一段。

用法:
  ./stripMdInWord.py        只处理当前目录
  ./stripMdInWord.py -r     递归子目录
  ./stripMdInWord.py -h     帮助

原文件不动。新文件名在扩展名前加上 _清除md。
处理 .docx。遇到 .doc / .wps 时先用 LibreOffice 转成 docx。
.doc 的结果仍是 .doc；.wps 的结果写成 .docx。
"""

from __future__ import annotations

import argparse
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

W_P = W_TBL = W_TR = W_TC = W_T = W_SECTPR = W_BODY = W_HDR = W_FTR = ""
XML_SPACE = "{http://www.w3.org/XML/1998/namespace}space"
Document = None
qn = None

WORD_EXTS = {".doc", ".docx", ".wps"}
OUTPUT_SUFFIX = "_清除md"

HEADING_RE = re.compile(r"^\s{0,3}#{1,6}\s+")
HEADING_CLOSE_RE = re.compile(r"\s+#+\s*$")
SETEXT_RE = re.compile(r"^\s{0,3}(?:=+|-+)\s*$")
# 星号横线不删：正文里整行 * 可能是脱敏占位，不是 Markdown。
HR_RE = re.compile(r"^\s{0,3}(?:(?:-\s*){3,}|(?:_\s*){3,})\s*$")
FENCE_RE = re.compile(r"^\s{0,3}(`{3,}|~{3,}).*$")
BLOCKQUOTE_RE = re.compile(r"^\s{0,3}(?:>\s?)+")
TASK_RE = re.compile(r"^\s*[-*+]\s+\[[ xX]\]\s+")
UL_RE = re.compile(r"^\s*[-*+]\s+")
OL_RE = re.compile(r"^\s*\d{1,9}[.)]\s+")
TABLE_SEP_RE = re.compile(
    r"^\s*\|?\s*:?-{3,}:?\s*(?:\|\s*:?-{3,}:?\s*)+\|?\s*$"
)
TABLE_ROW_RE = re.compile(r"^\s*\|.*\|\s*$")
REF_DEF_RE = re.compile(r"^\s*\[[^\]]+\]:\s+\S+")


def python_has_docx(python_bin: str) -> bool:
    if not python_bin or not os.path.isfile(python_bin) or not os.access(python_bin, os.X_OK):
        return False
    proc = subprocess.run(
        [python_bin, "-c", "import docx"],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    return proc.returncode == 0


def office_python_candidates() -> list[str]:
    found: list[str] = []
    cfg = Path.home() / ".config/office/python-venv"
    dirs: list[Path] = []
    env_dir = os.environ.get("PYTHON_VENV_DIR", "").strip()
    if env_dir:
        dirs.append(Path(env_dir).expanduser())
    if cfg.is_file():
        line = cfg.read_text(encoding="utf-8").splitlines()
        if line:
            text = line[0].strip()
            if text and not text.startswith("#"):
                dirs.append(Path(text).expanduser())
    dirs.append(Path.home() / ".PythonVenv")
    for directory in dirs:
        for name in ("python", "python3"):
            candidate = directory / "bin" / name
            if candidate.is_file():
                found.append(str(candidate))
    which = shutil.which("python3")
    if which:
        found.append(which)
    found.append("/usr/bin/python3")
    # 去重且保持顺序
    unique: list[str] = []
    seen = set()
    for item in found:
        real = os.path.realpath(item)
        if real in seen:
            continue
        seen.add(real)
        unique.append(item)
    return unique


def ensure_python_docx() -> None:
    global Document, qn, W_P, W_TBL, W_TR, W_TC, W_T, W_SECTPR, W_BODY, W_HDR, W_FTR
    try:
        from docx import Document as DocxDocument
        from docx.oxml.ns import qn as docx_qn
    except ImportError:
        DocxDocument = None
        docx_qn = None
    if DocxDocument is not None and docx_qn is not None:
        Document = DocxDocument
        qn = docx_qn
        W_P = qn("w:p")
        W_TBL = qn("w:tbl")
        W_TR = qn("w:tr")
        W_TC = qn("w:tc")
        W_T = qn("w:t")
        W_SECTPR = qn("w:sectPr")
        W_BODY = qn("w:body")
        W_HDR = qn("w:hdr")
        W_FTR = qn("w:ftr")
        return

    if os.environ.get("STRIPMD_REEXEC") != "1":
        current = os.path.realpath(sys.executable)
        for candidate in office_python_candidates():
            if os.path.realpath(candidate) == current:
                continue
            if python_has_docx(candidate):
                os.environ["STRIPMD_REEXEC"] = "1"
                os.execv(candidate, [candidate, os.path.abspath(__file__), *sys.argv[1:]])

    script_dir = Path(__file__).resolve().parent
    print("失败: 当前 Python 没有 python-docx", file=sys.stderr)
    print(f"请先运行: {script_dir / '0-Off-init.sh'} --yes", file=sys.stderr)
    sys.exit(1)


def unwrap_markup(text: str, pattern: str) -> str:
    """只拆成对的 Markdown 记号。夹在中间的内容必须是正文，不能是空的或只剩星号。"""

    def repl(match: re.Match[str]) -> str:
        inner = match.group(1)
        if not inner or inner.strip() == "" or set(inner) <= {"*", "_", " "}:
            return match.group(0)
        return inner

    return re.sub(pattern, repl, text)


def strip_inline(text: str) -> str:
    text = re.sub(r"!\[([^\]]*)\]\([^)]*\)", r"\1", text)
    text = re.sub(r"\[([^\]]+)\]\([^)]*\)", r"\1", text)
    text = re.sub(r"\[([^\]]+)\]\[[^\]]*\]", r"\1", text)
    text = re.sub(r"<(https?://[^>\s]+)>", r"\1", text)
    text = unwrap_markup(text, r"`+([^`\n]+)`+")
    # 两侧不能再挨着同样的记号。**** 和 138****1234 是脱敏占位，不是加粗。
    text = unwrap_markup(text, r"(?<!\*)\*\*\*(?!\*)(.+?)(?<!\*)\*\*\*(?!\*)")
    text = unwrap_markup(text, r"(?<!_)___(?!_)(.+?)(?<!_)___(?!_)")
    text = unwrap_markup(text, r"(?<!\*)\*\*(?!\*)(.+?)(?<!\*)\*\*(?!\*)")
    text = unwrap_markup(text, r"(?<!_)__(?!_)(.+?)(?<!_)__(?!_)")
    text = unwrap_markup(text, r"(?<!~)~~(?!~)(.+?)(?<!~)~~(?!~)")
    # 单个 * 和 _ 不拆。正文常用 * 代替隐去的字，138****1234 这类必须原样留下。
    return text


def strip_table_row(line: str) -> str:
    cells = [strip_inline(cell.strip()) for cell in line.strip().strip("|").split("|")]
    return "  ".join(cell for cell in cells if cell)


def strip_markdown_line(line: str) -> str:
    raw = line.replace("\u00a0", " ").rstrip()
    if not raw.strip():
        return ""
    if FENCE_RE.match(raw) or HR_RE.match(raw) or SETEXT_RE.match(raw) or TABLE_SEP_RE.match(raw):
        return ""
    if REF_DEF_RE.match(raw):
        return ""
    if TABLE_ROW_RE.match(raw):
        return strip_table_row(raw)

    raw = BLOCKQUOTE_RE.sub("", raw)
    if HEADING_RE.match(raw):
        raw = HEADING_RE.sub("", raw)
        raw = HEADING_CLOSE_RE.sub("", raw)
    elif TASK_RE.match(raw):
        raw = TASK_RE.sub("", raw)
    elif UL_RE.match(raw):
        raw = UL_RE.sub("", raw)
    elif OL_RE.match(raw):
        raw = OL_RE.sub("", raw)
    return strip_inline(raw).strip()


def strip_markdown_text(text: str) -> str:
    if not text:
        return text
    lines = text.split("\n")
    cleaned = [strip_markdown_line(line) for line in lines]
    # 段内手动换行留下的空行也收掉，避免 Markdown 空行变成一段里的空白。
    kept: list[str] = []
    for line in cleaned:
        if line == "" and (not kept or kept[-1] == ""):
            continue
        kept.append(line)
    while kept and kept[-1] == "":
        kept.pop()
    return "\n".join(kept)


def paragraph_text_nodes(paragraph_elm):
    return paragraph_elm.findall(".//" + W_T)


def paragraph_text(paragraph_elm) -> str:
    return "".join(node.text or "" for node in paragraph_text_nodes(paragraph_elm))


def apply_deletion_map(paragraph_elm, old_text: str, new_text: str) -> bool:
    """新文本若只是从原文删字符，就按原 run 删，尽量保住原来的加粗等格式。"""
    nodes = paragraph_text_nodes(paragraph_elm)
    if not nodes or "".join(node.text or "" for node in nodes) != old_text:
        return False
    index = 0
    planned: list[str] = []
    for node in nodes:
        kept: list[str] = []
        for char in node.text or "":
            if index < len(new_text) and char == new_text[index]:
                kept.append(char)
                index += 1
        planned.append("".join(kept))
    if index != len(new_text):
        return False
    for node, text in zip(nodes, planned):
        node.text = text
    return True


def set_paragraph_text(paragraph_elm, new_text: str) -> None:
    nodes = paragraph_text_nodes(paragraph_elm)
    if not nodes:
        if not new_text:
            return
        run = paragraph_elm.makeelement(qn("w:r"), {})
        text_elm = paragraph_elm.makeelement(W_T, {})
        run.append(text_elm)
        paragraph_elm.append(run)
        nodes = [text_elm]
    nodes[0].text = new_text
    if new_text[:1].isspace() or new_text[-1:].isspace():
        nodes[0].set(XML_SPACE, "preserve")
    elif XML_SPACE in nodes[0].attrib and not (
        new_text[:1].isspace() or new_text[-1:].isspace()
    ):
        del nodes[0].attrib[XML_SPACE]
    for node in nodes[1:]:
        node.text = ""


def paragraph_is_empty(paragraph_elm) -> bool:
    return paragraph_text(paragraph_elm).strip() == ""


def strip_paragraphs_in(container_elm) -> int:
    changed = 0
    for paragraph_elm in container_elm.findall(".//" + W_P):
        old = paragraph_text(paragraph_elm)
        new = strip_markdown_text(old)
        if new != old:
            if not apply_deletion_map(paragraph_elm, old, new):
                set_paragraph_text(paragraph_elm, new)
            changed += 1
    return changed


def collapse_container(container_elm) -> int:
    removed = 0
    for child in list(container_elm):
        if child.tag == W_TBL:
            for row in child.findall(W_TR):
                for cell in row.findall(W_TC):
                    removed += collapse_container(cell)

    paragraphs = [child for child in list(container_elm) if child.tag == W_P]
    empty = [p for p in paragraphs if paragraph_is_empty(p)]
    # 连续空段全部去掉。正文和单元格至少留一段，避免 Word 打不开。
    keep = None
    nonempty = [p for p in paragraphs if not paragraph_is_empty(p)]
    if not nonempty and paragraphs:
        keep = paragraphs[-1]
    for paragraph_elm in empty:
        if paragraph_elm is keep:
            continue
        container_elm.remove(paragraph_elm)
        removed += 1

    remaining = [child for child in container_elm if child.tag == W_P]
    if not remaining and container_elm.tag in {W_BODY, W_TC, W_HDR, W_FTR}:
        paragraph_elm = container_elm.makeelement(W_P, {})
        sect = container_elm.find(W_SECTPR)
        if sect is not None:
            sect.addprevious(paragraph_elm)
        else:
            container_elm.append(paragraph_elm)
    return removed


def process_docx(path: Path) -> tuple[int, int]:
    doc = Document(str(path))
    changed = strip_paragraphs_in(doc.element.body)
    removed = collapse_container(doc.element.body)

    seen = set()
    for rel in doc.part.rels.values():
        reltype = rel.reltype
        if "header" not in reltype and "footer" not in reltype:
            continue
        part = rel.target_part
        root = part.element
        ident = id(root)
        if ident in seen:
            continue
        seen.add(ident)
        changed += strip_paragraphs_in(root)
        removed += collapse_container(root)

    if changed or removed:
        tmp_fd, tmp_name = tempfile.mkstemp(prefix=".stripmd-", suffix=".docx", dir=str(path.parent))
        os.close(tmp_fd)
        tmp_path = Path(tmp_name)
        try:
            doc.save(str(tmp_path))
            os.replace(tmp_path, path)
        finally:
            if tmp_path.exists():
                tmp_path.unlink()
    return changed, removed


def have_soffice() -> str | None:
    for name in ("soffice", "libreoffice"):
        found = shutil.which(name)
        if found:
            return found
    return None


def convert_with_soffice(src: Path, outdir: Path, target: str) -> Path:
    soffice = have_soffice()
    if not soffice:
        raise RuntimeError("需要 LibreOffice（soffice）才能处理 .doc / .wps")
    cmd = [
        soffice,
        "--headless",
        "--norestore",
        "--convert-to",
        target,
        "--outdir",
        str(outdir),
        str(src),
    ]
    proc = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    if proc.returncode != 0:
        err = (proc.stderr or proc.stdout or "").strip() or f"退出码 {proc.returncode}"
        raise RuntimeError(f"LibreOffice 转换失败: {err}")
    produced = outdir / (src.stem + "." + target.split(":")[0])
    if not produced.exists():
        matches = list(outdir.glob(src.stem + ".*"))
        if not matches:
            raise RuntimeError("LibreOffice 没有生成转换结果")
        produced = matches[0]
    return produced


def output_path(path: Path) -> Path:
    return path.with_name(path.stem + OUTPUT_SUFFIX + path.suffix)


def process_word(path: Path) -> tuple[int, int]:
    kind = word_kind(path)
    if kind is None:
        raise RuntimeError("不是 Word 文件")
    ext = path.suffix.lower()
    if kind == "docx":
        return process_docx(path)

    with tempfile.TemporaryDirectory(prefix="stripmd-") as tmp:
        tmpdir = Path(tmp)
        docx_path = convert_with_soffice(path, tmpdir, "docx:MS Word 2007 XML")
        changed, removed = process_docx(docx_path)
        if ext == ".doc":
            back = convert_with_soffice(docx_path, tmpdir, "doc")
            os.replace(back, path)
        else:
            # .wps 回写不稳定，处理结果写成同名 .docx。
            dest = path.with_suffix(".docx")
            os.replace(docx_path, dest)
            if path.exists() and path.suffix.lower() == ".wps":
                path.unlink()
        return changed, removed


def word_kind(path: Path) -> str | None:
    """按文件内容判断是不是 Word。扩展名对、内容不对的不算。"""
    if not path.is_file():
        return None
    try:
        with path.open("rb") as handle:
            head = handle.read(8)
    except OSError:
        return None
    if head.startswith(b"PK"):
        try:
            import zipfile

            with zipfile.ZipFile(path) as archive:
                names = set(archive.namelist())
        except Exception:
            return None
        if "word/document.xml" in names:
            return "docx"
        return None
    if head.startswith(b"\xd0\xcf\x11\xe0"):
        return "ole"
    return None


def is_word_file(path: Path) -> bool:
    name = path.name
    if name.startswith("~$") or name.startswith(".~lock"):
        return False
    if name.startswith(".stripmd-"):
        return False
    if path.suffix.lower() not in WORD_EXTS or not path.is_file():
        return False
    return word_kind(path) is not None


def is_output_file(path: Path) -> bool:
    return path.stem.endswith(OUTPUT_SUFFIX)


def collect_files(root: Path, recursive: bool) -> list[Path]:
    if recursive:
        candidates = root.rglob("*")
    else:
        candidates = root.glob("*")
    files = [p for p in candidates if is_word_file(p) and not is_output_file(p)]
    files.sort(key=lambda p: str(p).lower())
    return files


def main() -> int:
    parser = argparse.ArgumentParser(
        description="去掉当前目录 Word 里的 Markdown 记号，并把连续空段收成一段。"
    )
    parser.add_argument("-r", "--recursive", action="store_true", help="递归子目录")
    parser.add_argument(
        "paths",
        nargs="*",
        help="Word 文件或目录。不写则处理当前目录",
    )
    args = parser.parse_args()
    ensure_python_docx()

    targets = [Path(item) for item in args.paths] or [Path(".")]
    files: list[Path] = []
    rejected: list[Path] = []
    root = Path(".").resolve()
    for target in targets:
        target = target.resolve()
        if target.is_dir():
            files.extend(collect_files(target, args.recursive))
            root = target
        elif target.is_file():
            if is_word_file(target):
                files.append(target)
            else:
                rejected.append(target)
        else:
            print(f"失败: 路径不存在: {target}", file=sys.stderr)
            return 1

    # 多个文件时按路径去重，保持原顺序
    unique: list[Path] = []
    seen = set()
    for path in files:
        key = str(path)
        if key in seen:
            continue
        seen.add(key)
        unique.append(path)
    files = unique

    failed = 0
    for path in rejected:
        print(f"处理: {path.name}")
        print("  失败: 不是 Word 文件")
        failed += 1

    if not files:
        if failed:
            print(f"失败: {failed} 个文件没处理完")
            return 1
        scope = "当前目录及子目录" if args.recursive else "指定位置"
        print(f"{scope}没有 Word 文件")
        return 0

    for path in files:
        try:
            rel = path.relative_to(root)
        except ValueError:
            rel = path.name
        print(f"处理: {rel}")
        work = output_path(path)
        result = work.with_suffix(".docx") if path.suffix.lower() == ".wps" else work
        existed = result.exists()
        try:
            shutil.copy2(path, work)
            changed, removed = process_word(work)
        except Exception as exc:  # noqa: BLE001 - 批量处理时单文件失败要继续
            failed += 1
            for leftover in {work, result}:
                if leftover.exists() and leftover != path:
                    leftover.unlink()
            print(f"  失败: {exc}")
            continue
        action = "已覆盖" if existed else "已生成"
        if changed or removed:
            print(f"  成功: {action} {result.name}，改了 {changed} 段，去掉 {removed} 个空段")
        else:
            print(f"  成功: {action} {result.name}，原文没有要去掉的格式")

    if failed:
        print(f"失败: {failed} 个文件没处理完")
        return 1
    print("全部成功")
    return 0


if __name__ == "__main__":
    sys.exit(main())
