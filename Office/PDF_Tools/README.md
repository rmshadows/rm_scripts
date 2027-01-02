# PDF_Tools

来源：https://github.com/rmshadows/rm_scripts  
协议：GNU GPL v3

CLI 继续可用。图形界面另开：

```bash
python3 pdf_gui.py
```

窗口会按屏幕 DPI 放大。右上角可以加减缩放，也会记住这次选择。主界面底部写着快捷键：`Ctrl+Enter` 开始，`Ctrl+O` 选文件，`Ctrl+Shift+O` 选输出，`Ctrl+E` 打开输出位置，`Ctrl+1` 到 `Ctrl+9` 切换功能，`Esc` 停止，`Ctrl +` 放大，`Ctrl -` 缩小，`Ctrl 0` 恢复。选了文件后，输入框下面会出现已选列表。选错了可以选中后点「删除」，或按 Delete。输入框旁边和列表旁边都有「清空」。合并多个文件时，列表里可直接拖动，也可选中后上移或下移。文件多时，鼠标放在列表上滚轮可以上下翻。旋转 PDF 时，鼠标放在向左、向右、180° 上，滚轮可以换选项，到头就停。统一纸张和转图片版 PDF 的「方向」也可以这样换。处理完成后默认不弹窗，需要时可勾选「完成后弹出提示」，进度栏仍会写「处理完成」。输入、输出路径太长时会自动换行。超过四行时，鼠标放在框上滚轮可以上下看。可以一次选多个文件。单个文件默认在旁边新建「原名+后缀」的文件或文件夹。多个文件默认新建「第一个文件名+等+后缀」的文件夹，结果放进去，不会直接写进整个父文件夹。上次的输入和输出默认不记住，需要时可勾选「记住上次的文件」。文件拖进窗口当作输入，拖到输出框当作输出。

第一次打开窗口时，如果缺 `tkinterdnd2` 等 Python 依赖，会自动安装。PDF 转图片、转图片版 PDF 仍需要系统里的 Poppler。OFD 功能需要 `ofd-converter`，窗口里可以下载。关于页可点「安装依赖」：勾选要装的项目后优先自动安装；已经下载好的压缩包或程序，可点「选择本地文件」，窗口会装到指定目录。

Windows 打包：

```bash
python pack_gui.py
```

得到 `dist/PDFTools.exe`。Linux 可直接运行 `pdf_gui.py`。

多端一起打包：仓库 **Actions → PDF Tools packages → Run workflow**。窗口和命令行分开打包。只要窗口，下载 `pdf-tools-gui-…zip`，里面是 `PDFTools`。命令行包是 `pdf-tools-…zip`。Linux 正常版在 Debian 13 打包，给 Debian 13 的 amd64 用。Linux 兼容版在 Debian 10 打包，Debian 10、11、12、13 的 amd64 都能用。ARM64 只打兼容版。发到 tag `pdf-tools-v版本号`。这个 Release **不会**标成 Latest，也不会动 `debian-init`。版本号留空则用当天 UTC 日期。

窗口功能：合并 PDF、拆成单页、抽取选页、旋转、图片转 PDF、PDF 转图片、转图片版 PDF、统一纸张、补成偶数页、加密解密。旋转可选向左、向右或 180°。加密解密可设置密码、取消密码、修改密码。OFD 可转 PDF、转图片、提取文字、转 Word，PDF 也可转 OFD。

OFD 转换器来自 [zc310/ofd](https://github.com/zc310/ofd)。窗口缺转换器时，会写出手动下载步骤和放置路径，也可以点「下载转换器」。已经下载好的，点「选择本地文件」。默认不用代理；需要时再在安装依赖窗口填写。也可以：

```bash
python3 ofd_convert.py --setup
python3 ofd_convert.py --setup --proxy 10808
python3 ofd_convert.py 公文.ofd --to pdf
python3 ofd_convert.py 文件.pdf --to ofd
./ofd2pdf.sh 公文.ofd
./ofd2pdf.sh --setup --proxy 10808
```

手动下载时，打开 https://github.com/zc310/ofd/releases ，按系统下载对应 zip，解压后把转换器放到：

- Linux / macOS：`~/.local/share/PDF_Tools/ofd-converter`
- Windows：`%LOCALAPPDATA%\PDF_Tools\ofd-converter.exe`

发布页：https://github.com/zc310/ofd/releases  
电子签章转成 PDF 后一般只保留印章图，不能再验签。

命令行仍可用。统一纸张：`python3 pdf_vector_to_size.py --input 文件或目录 --output 输出 --paper A4`。补成偶数页：`python3 make_even_pdf.py --input 文件或目录 --output even_pages`。抽取选页：`python3 pdf_select_pages_to_jpg.py --input 文件或目录 --pages "2, 3-5" --export-pdf 输出`。转图片版 PDF：`python3 pdf_to_image_pdf.py --input 目录 --output 目录 --dpi 300`。加密解密：`python3 pdf_password.py set --input 文件.pdf --password 密码`，取消用 `remove`，修改用 `change --old-password 旧密码 --new-password 新密码`。不写密码时会在终端里询问。

PDF 转图片、转图片版 PDF 需要 Poppler 的 `pdftoppm`。找不到时，界面会提示安装方法、手动放置路径，Windows 上还可以下载 Poppler 并填写代理。已经下载好的压缩包，点「选择本地文件」，窗口会装到用户目录。

- 官网：https://poppler.freedesktop.org/
- 源码：https://poppler.freedesktop.org/releases.html
- Windows：https://github.com/oschwartz10612/poppler-windows/releases
- Linux：窗口会先用 apt 安装 `poppler-utils`；apt 不成再下载到用户目录

Windows 手动下载时，打开上面的 Windows 发布页，下载 `Release-26.09.0-0.zip`，解压后把整个目录放到 `%LOCALAPPDATA%\PDF_Tools\poppler`，保证能找到 `pdftoppm.exe`。也可以：

```bash
python pdf_to_image_pdf.py --setup --proxy 10808
python pdf_select_pages_to_jpg.py --setup --proxy 10808
```

下载的转换器、Windows 上的 Poppler、窗口自动安装的 Python 包，都放在用户目录，不写进程序文件夹：

- Linux / macOS：`~/.local/share/PDF_Tools/`
- Windows：`%LOCALAPPDATA%\PDF_Tools\`
- 窗口设置：`~/.config/PDF_Tools/gui.json`

窗口「关于」里可以检测依赖环境、安装依赖、显示本机数据、清除本机数据。不用这个工具时，也可以：

```bash
python3 pdf_gui.py --cleanup --yes
python3 ofd_convert.py --cleanup --yes
```

这不会动你的 PDF，也不会卸载系统里用 apt 装的 Poppler。程序本身删掉解压出来的文件夹即可。

GUI 不调用旧的 MergePDF / SplitPDF 那些 exe。
