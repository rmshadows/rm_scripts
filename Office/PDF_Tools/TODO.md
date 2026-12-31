# PDF_Tools 待办

CLI 和 Linux GUI 已做好。下面这项在 Windows 上测过后再删本文件。

## 还要测

- Windows：GUI 能开、能选文件、能出结果。
- Windows：已安装 Poppler 时，PDF 转图片成功。
- Windows：未安装 Poppler 时，出现带官网和下载链接的提示。
- 需要 exe 时，先安装 PyInstaller，再运行 `python pack_gui.py`，得到 `dist/PDFTools.exe`。

## 已完成

- 共用函数在 `pdf_ops.py`。CLI 仍可用，路径可用参数指定。
- 一个窗口的 GUI：`python3 pdf_gui.py`。合并、拆分、旋转、图片转 PDF、PDF 转图片。
- GUI 按屏幕 DPI 缩放，可手动加减，字体用系统中文字体。
- 缺 Poppler 时提示安装方法，并给出官网和下载地址。
- Linux 上 CLI 和 GUI 五个功能已跑通。
