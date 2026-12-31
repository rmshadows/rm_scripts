# PDF_Tools

CLI 继续可用。图形界面另开：

```bash
python3 pdf_gui.py
```

窗口会按屏幕 DPI 放大。右上角可以加减缩放，也会记住这次选择。快捷键：`Ctrl +` 放大，`Ctrl -` 缩小，`Ctrl 0` 恢复。

Windows 打包：

```bash
python pack_gui.py
```

得到 `dist/PDFTools.exe`。Linux 可直接运行 `pdf_gui.py`。

第一版功能：合并 PDF、拆成单页、旋转、图片转 PDF、PDF 转图片。

PDF 转图片需要 Poppler 的 `pdftoppm`。找不到时，界面会提示安装方法，并给出：

- 官网：https://poppler.freedesktop.org/
- 源码：https://poppler.freedesktop.org/releases.html
- Windows：https://github.com/oschwartz10612/poppler-windows/releases
- Linux：`sudo apt install poppler-utils`

GUI 不调用旧的 MergePDF / SplitPDF 那些 exe。
