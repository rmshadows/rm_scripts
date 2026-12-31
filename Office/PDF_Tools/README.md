# PDF_Tools

来源：https://github.com/rmshadows/rm_scripts  
协议：GNU GPL v3

CLI 继续可用。图形界面另开：

```bash
python3 pdf_gui.py
```

窗口会按屏幕 DPI 放大。右上角可以加减缩放，也会记住这次选择。主界面底部写着快捷键：`Ctrl+Enter` 开始，`Ctrl+O` 选文件，`Ctrl+Shift+O` 选输出，`Ctrl+E` 打开输出位置，`Ctrl+1` 到 `Ctrl+9` 切换功能，`Esc` 停止，`Ctrl +` 放大，`Ctrl -` 缩小，`Ctrl 0` 恢复。合并多个文件时，输入框下面会出现顺序表，可直接拖动，也可选中后上移或下移。文件多时，鼠标放在列表上滚轮可以上下翻。旋转 PDF 时，鼠标放在向左、向右、180° 上，滚轮可以换选项，到头就停。统一纸张和转图片版 PDF 的「方向」也可以这样换。处理完成后默认不弹窗，需要时可勾选「完成后弹出提示」，进度栏仍会写「处理完成」。输入、输出路径太长时会自动换行。超过四行时，鼠标放在框上滚轮可以上下看。可以一次选多个文件，默认输出到输入文件所在目录。上次的输入和输出默认不记住，需要时可勾选「记住上次的文件」。文件拖进窗口当作输入，拖到输出框当作输出。

第一次打开窗口时，如果缺 `tkinterdnd2` 等 Python 依赖，会自动安装。PDF 转图片、转图片版 PDF 仍需要系统里的 Poppler。

Windows 打包：

```bash
python pack_gui.py
```

得到 `dist/PDFTools.exe`。Linux 可直接运行 `pdf_gui.py`。

多端一起打包：仓库 **Actions → PDF Tools packages → Run workflow**。会打 Windows x64、Linux x64、Linux ARM64、macOS ARM64，每个包里有原来的命令行程序，再加上窗口程序 `PDFTools`。发到 tag `pdf-tools-v版本号`。这个 Release **不会**标成 Latest，也不会动 `debian-init`。版本号留空则用当天 UTC 日期。

窗口功能：合并 PDF、拆成单页、抽取选页、旋转、图片转 PDF、PDF 转图片、转图片版 PDF、统一纸张、补成偶数页。旋转可选向左、向右或 180°。

命令行仍可用。统一纸张：`python3 pdf_vector_to_size.py --input 文件或目录 --output 输出 --paper A4`。补成偶数页：`python3 make_even_pdf.py --input 文件或目录 --output even_pages`。抽取选页：`python3 pdf_select_pages_to_jpg.py --input 文件或目录 --pages "2, 3-5" --export-pdf 输出`。转图片版 PDF：`python3 pdf_to_image_pdf.py --input 目录 --output 目录 --dpi 300`。

PDF 转图片、转图片版 PDF 需要 Poppler 的 `pdftoppm`。找不到时，界面会提示安装方法，并给出：

- 官网：https://poppler.freedesktop.org/
- 源码：https://poppler.freedesktop.org/releases.html
- Windows：https://github.com/oschwartz10612/poppler-windows/releases
- Linux：`sudo apt install poppler-utils`

GUI 不调用旧的 MergePDF / SplitPDF 那些 exe。
