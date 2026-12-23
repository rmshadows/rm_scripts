# Office

说明：处理Office文件。

作者：Ryan Yim

Github：https://github.com/rmshadows/

## 目录

* **0-Off-init.sh**：安装系统包和 Python 包，选定一个环境，再把右键脚本复制到文件管理器。

  右键是文件管理器用 bash 直接跑的，不读 `.bashrc` / `.zshrc`。终端里能跑、右键失败，就是因为环境只写进了 shell 启动文件。现在环境只记一行：

  `~/.config/office/python-venv`

  终端和右键都读这一行。`./0-Off-init.sh --status` 会用右键的方式再测一次拿到的 Python，不读 bashrc。

  不带参数是交互安装，直接回车就用脚本自己的 `~/.PythonVenv`。带了参数就不再提问。Debian 10 和 Debian 13 都走这条，不往系统 Python 里装包。bashrc 和 zshrc 写同一段。

  部署时会一起装 Python 依赖：先按 `requirements.txt` 装进选定的虚拟环境；`WITH_IMAGEGPS=1` 时再装 `ImageGPS/requirements.txt`。pip 默认走清华镜像 `https://pypi.tuna.tsinghua.edu.cn/simple`。临时换源：`PYPI_INDEX_URL=地址 ./0-Off-init.sh`。装完会再检查能不能 import，缺了就停止，不把这次安装标成完成。

  * `./0-Off-init.sh`：交互。1 自己的环境，2 当前终端，3 手写目录。
  * `./0-Off-init.sh --yes`：静默，用 `~/.PythonVenv`。已有就沿用，没有就新建。
  * `./0-Off-init.sh --check`：只检查依赖。没装好返回非 0，不改文件。GNOME 部署续跑用它决定要不要补装。
  * `./0-Off-init.sh --venv-auto`：静默改用当前终端（venv 的 `VIRTUAL_ENV`，conda 的 `CONDA_PREFIX`）。
  * `./0-Off-init.sh --venv-fixed ~/myenv`：静默改用这个目录。

  装 `clamav` 时会先拦住 freshclam，避免 apt 停在病毒库下载。装完后在后台更新。GNOME 部署期间由部署脚本统一暂缓，本脚本不会提前恢复。

### 安装以后改哪里

| 要改的 | 去哪改 |
| --- | --- |
| 换右键和新终端用的环境 | `~/.config/office/python-venv`，一行绝对路径。保存后新开终端即可 |
| 下次安装用哪种环境 | 不带参数会问。静默自己的环境：`--yes`。静默用当前终端：`--venv-auto`。指定目录：`--venv-fixed ~/myenv` |
| 只指定这一次 | `PYTHON_VENV_DIR=/路径 ./0-Off-init.sh` |
| 终端那段自动加载 | `~/.bashrc`、`~/.zshrc` 里 `# --- office python venv begin ---` 到 `end`。它只去读上面的配置文件 |
| 右键怎么找到 Python | `~/.local/share/nautilus/lib/Office/nautilus_env.sh` |
| 右键菜单 / 脚本库 | `~/.local/share/nautilus/scripts` 、 `~/.local/share/nautilus/lib/Office` |
| 右键相关 apt、ImageGPS、pip 镜像 | 脚本顶部，或 `--without-nautilus`、`--with-imagegps`、`PYPI_INDEX_URL` |
| apt 包名单 | 脚本里的 `APT_CORE`、`APT_SOFT`、`APT_NAUTILUS` |
| pip 包名单 | `requirements.txt`；ImageGPS 用 `ImageGPS/requirements.txt` |

### 三个路径分别是什么

| 路径 | 是什么 |
| --- | --- |
| `~/.config/office/python-venv` | 唯一要改的配置。一行绝对路径，指向要用的环境。 |
| `~/.python_venv_activate` | 安装时生成的。终端 source 它，它再去读上面那一行。不要在这里写路径。当前窗口马上用：`. ~/.python_venv_activate` |
| `~/.PythonVenv` | 脚本自己的环境。默认就建在这里，Debian 10 和 Debian 13 都用它。 |

右键实际跑的是复制到 `~/.local/share/nautilus/lib/Office/nautilus_env.sh` 的那份。配置文件里的目录能用就用它；不能用才退回 `~/.PythonVenv`。

* **aes\_encrypt.sh**：用于对文件进行 AES 加密的脚本。
* **encdec.sh**：此脚本用于对指定文件进行 AES-256-CBC 加密和解密
* **ArchiveAndSplit压缩分片/**：用于将大文件压缩并按指定大小进行分片的工具文件夹。

* **convert2docx**:doc和wps转为docx

* **convert2xlsx**:xls和et转为xlsx

* **CopySearchFile.py**：查找符合条件的文件并复制到指定目录的 Python 脚本。

* **duplex_print_pdf.sh**:银河麒麟系统双面打印PDF文件
* **Excel/**：处理 Excel 文件的脚本集合目录。
* **Excel2Csv.sh**：将 Excel 文件批量转换为 CSV 文件的脚本。

* **fix_filenames.py**：修复Windows->Linux系统后，文件名乱码问题。

* **fix\_long\_filenames.sh**：用于修复超出文件系统限制的长文件名或路径的脚本。

* **Gbk2Utf8.sh**：批量将文件从 GBK 编码转换为 UTF-8 编码的脚本。

* **Image\_Tools/**：图像处理相关脚本和工具的集合目录。

* **log/**：历史文件

* **move\_subdirfiles\_here.sh**：将子目录中的文件移动到当前目录的脚本。

* **NautilusScripts/**：GNOME 右键脚本。分类子目录名前缀 `▸`（如 `▸PDF`）便于和顶层动作脚本区分；顶层常用：`复制文件内容` / `复制路径` / `分别打成压缩包` / `删除空文件夹` / `保存剪贴板到文件`。

* **Office2txt.sh**：Word/Excel 批量转纯文本（保目录结构）。`./Office2txt.sh [目录|文件]` → `office_mirror/`；日志在 `office_mirror/_logs/`；缺依赖会提示安装（不自动 sudo）。

* **OFD\_Tools/**：公文 OFD 转 PDF（包装 `ofd-converter`）。`./ofd2pdf.sh` 默认递归转本目录全部 `.ofd`；缺转换器会自动下载，网络不通见目录内 README 手动放置。

* **PDF\_Tools/**：PDF 合并、拆分、提取等工具集合目录。

* **README.md**：项目或脚本使用说明文档。
* **replace_in_files.sh**：此脚本用于批量替换当前目录下指定扩展名文件中的字符串内容。
* **removeBlankSpaceFilename.py**：用 Python 批量去除文件名中的空格的脚本。
* **removeBlankSpaceFilename.sh**：用 Bash 去除文件名中空格的脚本。
* **RenameDirectory/**：目录批量重命名工具目录。
* **rename2dirame.sh**：将文件名重命名为所在目录名的脚本。
* **RemoveDuplicatesHashFile5.0.sh**：通过哈希值查找并删除重复文件的脚本。

* **searchDocx.sh**：在 Word（默认）/ Excel（`-x`）中按关键字搜索；非交互 CLI，输出接近 grep，可管道。`./searchDocx.sh --help`

* **stripMdInWord.py**：复制 Word 后去掉副本里的 Markdown 记号（`#`、成对的 `**`、列表 `-` 等），并把连续空段收成一段。原文件不动，新文件名加 `_清除md`。默认处理当前目录，`./stripMdInWord.py -r` 才进子目录，也可以直接跟文件。正文里用来代替文字的 `*` 会留下。右键菜单名是 `清除Word文档md格式`。

* **Word2txt.sh**：将 Word 文件批量转换为纯文本的脚本。
