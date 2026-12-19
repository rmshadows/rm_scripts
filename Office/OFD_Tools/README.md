# OFD → PDF（公文）

把国标 OFD（电子公文常见格式）转成 PDF。本目录脚本包装 [zc310/ofd](https://github.com/zc310/ofd) 的 **`ofd-converter`**（Go 预编译包）。

## 用法

```bash
cd Office/OFD_Tools
chmod +x ofd2pdf.sh

./ofd2pdf.sh                    # 默认：本目录（递归）全部 .ofd
./ofd2pdf.sh 公文.ofd
./ofd2pdf.sh a.ofd b.ofd -o ./pdf出/
./ofd2pdf.sh ./某目录/          # 递归转该目录里全部 .ofd
./ofd2pdf.sh --setup            # 只下载/检查转换器
```

不带参数直接运行：递归转换 **本脚本同目录** 下的全部 `.ofd`（含子文件夹）。  
PDF 默认写在源文件旁边，同名改扩展名（`公文.ofd` → `公文.pdf`）。

首次运行若本目录没有 `ofd-converter`，会自动从 GitHub 下载当前脚本锁定的版本（见 `ofd2pdf.sh` 里的 `OFD_CONVERTER_VERSION`）。

## 网络不行：手动下载

1. 打开发布页：https://github.com/zc310/ofd/releases/latest  
2. 按机器下载：
   - 普通 64 位 PC：`ofd-converter-linux-amd64.zip`
   - ARM64：`ofd-converter-linux-arm64.zip`
3. 解压，得到可执行文件 **`ofd-converter`**
4. 二选一（效果相同）：
   - 把 **`ofd-converter` 拷到本脚本同目录**（`Office/OFD_Tools/`），并 `chmod +x ofd-converter`
   - 或把 **`ofd2pdf.sh` 拷到已有 `ofd-converter` 的目录**，在同一目录里调用
5. 再跑：`./ofd2pdf.sh`（默认扫本目录里的 `.ofd`）

固定版本直链示例（与脚本默认 `v0.3.0` 一致，升级时以发布页为准）：

- https://github.com/zc310/ofd/releases/download/v0.3.0/ofd-converter-linux-amd64.zip
- https://github.com/zc310/ofd/releases/download/v0.3.0/ofd-converter-linux-arm64.zip

也可用环境变量指定版本后再 `--force-download`：

```bash
OFD_CONVERTER_VERSION=v0.3.0 ./ofd2pdf.sh --force-download
```

## 依赖

| 项目 | 说明 |
|------|------|
| `ofd-converter` | 本目录或 `PATH`；没有则脚本尝试下载 |
| `curl` 或 `wget` | 仅自动下载时需要 |
| `unzip` | 仅自动下载时需要 |
| 中文字体 | 建议 `fonts-noto-cjk`；仿宋/小标宋更利于公文版式 |

脚本**不会**擅自 `apt install`。缺 unzip / 字体时自己装。

## 注意

- 电子签章转 PDF 后一般只保留印章图，**不能再验签**。
- 复杂版式不保证 100% 还原；正式使用前先拿一两份真公文试转。
- `ofd-converter` 体积较大，已加入 `.gitignore`，不要提交进仓库。

## 文件

| 文件 | 作用 |
|------|------|
| `ofd2pdf.sh` | 下载（可选）+ 调用转换 |
| `ofd-converter` | Go 转换器（自动或手动放入，不入库） |
| `README.md` | 本说明 |
