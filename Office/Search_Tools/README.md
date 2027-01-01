# Search_Tools

来源：https://github.com/rmshadows/rm_scripts  
协议：GNU GPL v3

窗口：

```bash
python3 search_gui.py
```

命令行：

```bash
python3 search_ops.py 关键字 [目录]
python3 search_ops.py --to-txt [目录] [输出目录]
```

窗口会按屏幕 DPI 放大。打开高级后，主搜索框会禁用，搜索词移到高级第一格。结果可导出 Excel、CSV 或 Word。

本机打包窗口：

```bash
python pack_gui.py
```

得到 `dist/SearchTools`。Windows 上是 `dist/SearchTools.exe`。命令行用 `python pack_cli.py`，得到 `dist/SearchOps`。

多端一起打包：仓库 **Actions → Search Tools packages → Run workflow**。窗口和命令行分开打包。只要窗口，下载 `search-tools-gui-…zip`，里面是 `SearchTools`。命令行包是 `search-tools-…zip`。Linux 正常版在 Debian 13 打包，给 Debian 13 的 amd64 用。Linux 兼容版在 Debian 10 打包，Debian 10、11、12、13 的 amd64 都能用。ARM64 只打兼容版。发到 tag `search-tools-v版本号`。这个 Release **不会**标成 Latest，也不会动 `debian-init`。版本号留空则用当天 UTC 日期。

抽出的正文缓存、窗口设置、下载的 rg 和 Poppler、自动安装的 Python 包，都放在用户目录：

- Linux：`~/.cache/search-tools/`
- macOS：`~/Library/Caches/search-tools/`
- Windows：`%LOCALAPPDATA%\search-tools\`

窗口「关于」里可以检查依赖、尝试自动补齐，并清除本机数据。下载可填代理，例如 `10808`。Windows 上可下载 `rg` 和 Poppler。LibreOffice 需要自行安装。
