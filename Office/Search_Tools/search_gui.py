#!/usr/bin/env python3
"""文档搜索窗口。Windows / Linux / Mac 共用。搜索走 search_ops，不调用 bash。

文档搜索
Copyright (C) 2026 rmshadows

This program is free software: you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation, either version 3 of the License, or
(at your option) any later version.
"""

from __future__ import annotations

import os
import subprocess
import sys
import threading
import tkinter as tk
from pathlib import Path
from tkinter import filedialog, messagebox, ttk
from urllib.parse import unquote, urlparse

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

import search_ops

APP_TITLE = "文档搜索"
APP_VERSION = "0.1.0"
REPO_URL = "https://github.com/rmshadows/rm_scripts"
LICENSE_URL = "https://www.gnu.org/licenses/gpl-3.0.html"
LIVE_DELAY_MS = 300

try:
    from tkinterdnd2 import DND_FILES, TkinterDnD

    _TkBase = TkinterDnD.Tk
    _DND = True
except Exception:
    DND_FILES = None
    _TkBase = tk.Tk
    _DND = False


def open_path(path: str) -> None:
    if sys.platform == "win32":
        os.startfile(path)  # type: ignore[attr-defined]
    elif sys.platform == "darwin":
        subprocess.Popen(["open", path])
    else:
        subprocess.Popen(["xdg-open", path], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def open_folder(path: str) -> None:
    target = Path(path)
    folder = target if target.is_dir() else target.parent
    if sys.platform == "win32":
        if target.is_file():
            subprocess.Popen(["explorer", "/select,", str(target)])
        else:
            os.startfile(str(folder))  # type: ignore[attr-defined]
    elif sys.platform == "darwin":
        subprocess.Popen(["open", str(folder)])
    else:
        subprocess.Popen(["xdg-open", str(folder)], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


class SearchGui(_TkBase):
    def __init__(self) -> None:
        super().__init__()
        self.title(APP_TITLE)
        self.geometry("920x640")
        self.minsize(720, 480)
        self.query = tk.StringVar()
        self.folder = tk.StringVar(value=os.getcwd())
        self.kind_text = tk.BooleanVar(value=True)
        self.kind_word = tk.BooleanVar(value=True)
        self.kind_excel = tk.BooleanVar(value=True)
        self.kind_pdf = tk.BooleanVar(value=True)
        self.kind_name = tk.BooleanVar(value=True)
        self.recursive = tk.BooleanVar(value=True)
        self.case_sensitive = tk.BooleanVar(value=False)
        self.regex = tk.BooleanVar(value=False)
        self.live = tk.BooleanVar(value=False)
        self.status = tk.StringVar(value="默认搜当前目录。输入关键字后回车。")
        self._job = None
        self._live_job = None
        self._stop = threading.Event()
        self._hits: list[search_ops.Hit] = []
        self._build()
        self._enable_drop()
        self.query.trace_add("write", self._on_query_changed)
        self.bind("<Return>", lambda _event: self.start_search())
        self.bind("<Escape>", lambda _event: self.stop_search())

    def _build(self) -> None:
        pad = {"padx": 8, "pady": 4}
        top = ttk.Frame(self)
        top.pack(fill=tk.X, **pad)
        ttk.Label(top, text="关键字").pack(side=tk.LEFT)
        self.query_entry = ttk.Entry(top, textvariable=self.query)
        self.query_entry.pack(side=tk.LEFT, fill=tk.X, expand=True, padx=6)
        ttk.Button(top, text="搜索", command=self.start_search).pack(side=tk.LEFT)
        ttk.Button(top, text="停止", command=self.stop_search).pack(side=tk.LEFT, padx=(6, 0))

        row = ttk.Frame(self)
        row.pack(fill=tk.X, **pad)
        ttk.Label(row, text="目录").pack(side=tk.LEFT)
        ttk.Entry(row, textvariable=self.folder).pack(side=tk.LEFT, fill=tk.X, expand=True, padx=6)
        ttk.Button(row, text="选文件夹", command=self.choose_folder).pack(side=tk.LEFT)

        opts = ttk.Frame(self)
        opts.pack(fill=tk.X, **pad)
        for text, var in (
            ("文本", self.kind_text),
            ("Word", self.kind_word),
            ("Excel", self.kind_excel),
            ("PDF", self.kind_pdf),
            ("文件名", self.kind_name),
            ("包含子目录", self.recursive),
            ("区分大小写", self.case_sensitive),
            ("正则", self.regex),
            ("输入时即时搜", self.live),
        ):
            ttk.Checkbutton(opts, text=text, variable=var).pack(side=tk.LEFT, padx=(0, 8))

        body = ttk.Frame(self)
        body.pack(fill=tk.BOTH, expand=True, padx=8, pady=4)
        self.listbox = tk.Listbox(body, activestyle="dotbox")
        scroll = ttk.Scrollbar(body, orient=tk.VERTICAL, command=self.listbox.yview)
        self.listbox.configure(yscrollcommand=scroll.set)
        self.listbox.pack(side=tk.LEFT, fill=tk.BOTH, expand=True)
        scroll.pack(side=tk.RIGHT, fill=tk.Y)
        self.listbox.bind("<Double-Button-1>", lambda _event: self.open_selected())
        self.listbox.bind("<<ListboxSelect>>", lambda _event: self.show_selected())

        self.detail = tk.Text(body, height=6, wrap=tk.WORD)
        self.detail.pack(fill=tk.X, pady=(6, 0))
        self.detail.tag_configure("hit", background="#ffe08a")
        self.detail.configure(state=tk.DISABLED)

        actions = ttk.Frame(self)
        actions.pack(fill=tk.X, **pad)
        ttk.Button(actions, text="打开文件", command=self.open_selected).pack(side=tk.LEFT)
        ttk.Button(actions, text="打开所在文件夹", command=self.open_selected_folder).pack(side=tk.LEFT, padx=6)
        ttk.Button(actions, text="关于", command=self.show_about).pack(side=tk.RIGHT)
        ttk.Label(self, textvariable=self.status).pack(fill=tk.X, padx=8, pady=(0, 8))
        self.query_entry.focus_set()

    def _enable_drop(self) -> None:
        if not _DND:
            self.status.set("这个环境不能拖拽，请用「选文件夹」。默认搜当前目录。")
            return
        try:
            self.drop_target_register(DND_FILES)
            self.dnd_bind("<<Drop>>", self._on_drop)
        except Exception:
            self.status.set("拖拽没有启用，请用「选文件夹」。")

    def _split_drop(self, data: str) -> list[str]:
        paths: list[str] = []
        buf = ""
        brace = False
        for ch in data or "":
            if ch == "{" and not brace:
                brace = True
                buf = ""
                continue
            if ch == "}" and brace:
                brace = False
                paths.append(buf)
                buf = ""
                continue
            if ch.isspace() and not brace:
                if buf:
                    paths.append(buf)
                    buf = ""
                continue
            buf += ch
        if buf:
            paths.append(buf)
        found = []
        for raw in paths:
            text = raw.strip().strip('"')
            if text.startswith("file://"):
                text = unquote(urlparse(text).path)
                if sys.platform == "win32" and text.startswith("/") and len(text) > 2 and text[2] == ":":
                    text = text[1:]
            if text and os.path.exists(text):
                found.append(os.path.abspath(text))
        return found

    def _on_drop(self, event) -> None:
        paths = self._split_drop(getattr(event, "data", "") or "")
        if not paths:
            return
        chosen = paths[0]
        if os.path.isfile(chosen):
            chosen = os.path.dirname(chosen)
        self.folder.set(chosen)
        self.status.set(f"搜索目录：{chosen}")
        if self.live.get() and self.query.get().strip():
            self.start_search()

    def choose_folder(self) -> None:
        chosen = filedialog.askdirectory(initialdir=self.folder.get() or os.getcwd())
        if chosen:
            self.folder.set(chosen)

    def _kinds(self) -> set[str]:
        kinds = set()
        if self.kind_text.get():
            kinds.add("text")
        if self.kind_word.get():
            kinds.add("word")
        if self.kind_excel.get():
            kinds.add("excel")
        if self.kind_pdf.get():
            kinds.add("pdf")
        if self.kind_name.get():
            kinds.add("name")
        return kinds

    def _on_query_changed(self, *_args) -> None:
        if self._live_job is not None:
            self.after_cancel(self._live_job)
            self._live_job = None
        if not self.live.get():
            return
        self._live_job = self.after(LIVE_DELAY_MS, self.start_search)

    def start_search(self) -> None:
        query = self.query.get().strip()
        if not query:
            self.status.set("先输入关键字。")
            return
        root = self.folder.get().strip() or os.getcwd()
        if not os.path.isdir(root):
            self.status.set("目录不存在。")
            return
        self.stop_search()
        self._stop = threading.Event()
        self.listbox.delete(0, tk.END)
        self._hits = []
        self._set_detail("")
        self.status.set("正在搜索…")
        kinds = self._kinds()
        recursive = self.recursive.get()
        case_sensitive = self.case_sensitive.get()
        regex = self.regex.get()
        stop = self._stop

        def work() -> None:
            def progress(done: int, total: int, path: str) -> None:
                self.after(0, lambda: self.status.set(f"正在搜索 {done}/{total}  {os.path.basename(path)}"))

            found = search_ops.search(
                root,
                query,
                kinds=kinds,
                recursive=recursive,
                case_sensitive=case_sensitive,
                regex=regex,
                progress=progress,
                cancel=stop.is_set,
            )
            self.after(0, lambda: self._show_result(found, query))

        self._job = threading.Thread(target=work, daemon=True)
        self._job.start()

    def stop_search(self) -> None:
        self._stop.set()

    def _show_result(self, found: search_ops.SearchResult, query: str) -> None:
        self._hits = found.hits
        self.listbox.delete(0, tk.END)
        for hit in found.hits:
            label = "文件名" if hit.kind == "name" else hit.kind
            self.listbox.insert(tk.END, f"[{label}] {hit.path}")
        bits = [f"{len(found.hits)} 条", f"看过 {found.scanned} 个文件"]
        if found.stopped:
            bits.append("已停止")
        if found.empty_pdf:
            bits.append(f"{found.empty_pdf} 份 PDF 没有可搜索文字")
        if found.skipped:
            bits.append(f"跳过 {len(found.skipped)} 项")
        if not search_ops.find_rg():
            bits.append("没有 rg，文本用 Python 扫")
        self.status.set("，".join(bits))
        if found.hits:
            self.listbox.selection_set(0)
            self.show_selected()
        elif found.skipped:
            self._set_detail("\n".join(found.skipped[:12]))

    def _selected(self) -> search_ops.Hit | None:
        chosen = self.listbox.curselection()
        if not chosen:
            return None
        index = int(chosen[0])
        if index < 0 or index >= len(self._hits):
            return None
        return self._hits[index]

    def _set_detail(self, text: str, query: str = "") -> None:
        self.detail.configure(state=tk.NORMAL)
        self.detail.delete("1.0", tk.END)
        self.detail.insert("1.0", text)
        if query and text:
            start = "1.0"
            while True:
                pos = self.detail.search(query, start, stopindex=tk.END, nocase=not self.case_sensitive.get())
                if not pos:
                    break
                end = f"{pos}+{len(query)}c"
                self.detail.tag_add("hit", pos, end)
                start = end
        self.detail.configure(state=tk.DISABLED)

    def show_selected(self) -> None:
        hit = self._selected()
        if hit is None:
            return
        where = f"第 {hit.line} 行\n" if hit.line else ""
        self._set_detail(f"{hit.path}\n{where}{hit.snippet}", self.query.get().strip())

    def open_selected(self) -> None:
        hit = self._selected()
        if hit is None:
            return
        try:
            open_path(hit.path)
        except OSError as exc:
            messagebox.showerror(APP_TITLE, str(exc))

    def open_selected_folder(self) -> None:
        hit = self._selected()
        if hit is None:
            return
        try:
            open_folder(hit.path)
        except OSError as exc:
            messagebox.showerror(APP_TITLE, str(exc))

    def show_about(self) -> None:
        rg = search_ops.find_rg() or "没有"
        text = (
            f"{APP_TITLE} {APP_VERSION}\n"
            f"源代码：{REPO_URL}\n"
            f"协议：GNU GPL v3\n{LICENSE_URL}\n\n"
            f"rg：{rg}\n"
            f"本机数据：{search_ops.data_dir()}\n"
            "不用这个窗口时，可以清除本机数据。"
        )
        win = tk.Toplevel(self)
        win.title("关于")
        ttk.Label(win, text=text, justify=tk.LEFT).pack(padx=12, pady=12)
        ttk.Button(win, text="清除本机数据", command=lambda: self._clear_data(win)).pack(pady=(0, 12))

    def _clear_data(self, win: tk.Toplevel) -> None:
        if not messagebox.askyesno(APP_TITLE, "清除抽出的正文缓存和本机数据？", parent=win):
            return
        search_ops.clear_data()
        messagebox.showinfo(APP_TITLE, "已清除。", parent=win)


def main() -> None:
    app = SearchGui()
    app.mainloop()


if __name__ == "__main__":
    main()
