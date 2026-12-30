# PDF_Tools 待办

CLI 保留。GUI 另做。做完并测试通过后，删除本文件。

## 目标

给 Windows、Linux 用同一套 PDF 工具。macOS 源码保持能跑；Mac 安装包有机器再打。

现在 Windows 是 5 个分开的 exe，还围着固定的 `input` 目录转，不方便。GUI 做成一个窗口。

## 要做的

1. **抽出共用函数**
   - 合并、拆分、旋转、图片转 PDF、PDF 转图片，把真正干活的部分收成函数。
   - 现有 CLI 继续当入口，路径不要再写死只能用 `input` / `output`。
   - GUI 调用同一批函数，不调用旧 exe，也不绕一层去跑 shell。

2. **做 GUI**
   - 一个窗口，支持 Windows 和 Linux。
   - 用 Python 自带的窗口库，方便以后 PyInstaller 打包。
   - 操作：选功能 → 选文件或文件夹 → 选输出位置 → 开始 → 看进度和结果。
   - 第一版功能：合并 PDF、拆成单页、旋转、图片转 PDF、PDF 转图片 / 选页。
   - 统一纸张、补边、Ghostscript 那些放到后面。缺外部工具时，窗口里直接说明。

3. **Poppler 只提示，不改成别的渲染库**
   - PDF 转图片继续用现在的 Poppler / `pdftoppm`。
   - 找不到时，提示用户怎么装，并给出官网和下载地址。
   - 官网：https://poppler.freedesktop.org/
   - 源码下载：https://poppler.freedesktop.org/releases.html
   - Linux（Debian / Ubuntu）：`sudo apt install poppler-utils`
   - Windows：pdf2image 文档推荐的 Windows 构建  
     https://github.com/oschwartz10612/poppler-windows/releases  
     下载后把 `bin` 目录加到 PATH，然后在命令提示符运行 `pdftoppm -h` 检查。
   - macOS：`brew install poppler`
   - 安装说明也可对照：https://pdf2image.readthedocs.io/en/latest/installation.html

4. **打包**
   - Windows 打成一个 GUI 程序，例如 `PDFTools.exe`。
   - Linux 可直接 `python3` 开 GUI；需要时再打 Linux 包。
   - CLI 入口继续可用。

5. **测试**
   - Linux：CLI 原功能还在；GUI 五个功能都能跑通。
   - Windows：GUI 能开、能选文件、能出结果。PDF 转图片在已安装 Poppler 时成功；未安装时出现带链接的提示。
   - 测试通过后删除本 TODO。

## 不做

- 不把 GUI 和 CLI 揉成一个难维护的脚本。
- 第一版不要求把 Poppler 塞进安装包。缺了就提示用户去装。
- 不把 `pip install poppler-utils` 当成安装方法。那不是系统里的 Poppler。
