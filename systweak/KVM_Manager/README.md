# KVM Manager

用 Bash + `virsh` 管理 KVM/libvirt 虚拟机，**不依赖 virt-manager**。两个入口不要混用：

| 谁在用 | 运行 | 是什么 |
|--------|------|--------|
| 管理员 | `sudo kvm-manager` | 首页列出虚拟机，选一台再操作；新建 / 存储池 / 网络在首页 |
| 不写命令的办公人员 | `./kvm-guide.sh` | 桌面窗口：打开、关闭、从光盘新建、共享一个文件夹 |

`0`～`6` 号脚本是管理员菜单背后的功能，也可以单独带参数调用。办公窗口不会进入这些菜单。

路径：`systweak/KVM_Manager/`

---

## 依赖

```bash
sudo apt install libvirt-clients qemu-utils virt-viewer python3
# Windows 11 还需要：
# sudo apt install ovmf swtpm swtpm-tools
sudo systemctl enable --now libvirtd

# 可选：少输 sudo（改完后需重新登录）
sudo usermod -aG libvirt "$USER"
```

| 组件 | 用途 |
|------|------|
| `libvirt-clients` | `virsh` 管理 VM / 网络 / 存储池 |
| `qemu-utils` | `qemu-img` 创建 qcow2、查看占用 |
| `virt-viewer` | Spice 图形界面、**宿主机↔Guest 剪贴板** |
| `python3` | 改虚拟机 XML、系统选择过滤 |
| `ovmf` | Windows 11 / UEFI 固件 |
| `swtpm` | Windows 11 需要的 TPM 2.0 |

`3-kvm_vm.sh start` 启动 VM 时会**自动尝试拉起**其依赖的虚拟网络（如 `default`）。

---

## 安装

```bash
cd systweak/KVM_Manager
chmod +x deploy.sh kvm.sh kvm-guide.sh [0-9]-kvm_*.sh
sudo ./deploy.sh              # 默认安装；缺的文件自动补齐，旧的自动更新
sudo ./deploy.sh uninstall    # 卸掉命令，不碰虚拟机
```

统一装到系统目录，普通用户和 `sudo` 都能找到命令：
- 脚本目录 `/usr/local/lib/systweak-kvm/`
- 命令 `/usr/local/bin/kvm-manager`、`/usr/local/bin/kvm-guide`  
  不用 `kvm`：系统里已有 `/usr/bin/kvm`（qemu 别名），不能挡住。

升级再跑一次 `sudo ./deploy.sh` 即可；本地的 `kvm.local.conf` 会保留。

## 快速开始

```bash
# 仓库里直接跑
cd systweak/KVM_Manager
sudo ./kvm.sh
./kvm-guide.sh         # 没权限时用 sudo -E ./kvm-guide.sh

# 安装后
sudo kvm-manager
kvm-guide
```

### 权限说明（重要）

本地配置默认连接 **`qemu:///system`**（系统级 VM，XML 在 `/etc/libvirt/qemu/`）。

| 操作 | 是否需要 sudo |
|------|----------------|
| 管理员菜单 `kvm-manager` | **默认要 sudo**。已记住 sudo 密码时会自动提权 |
| 办公窗口 `kvm-guide` | 能写 libvirt 时不必 sudo，否则 `sudo -E kvm-guide` |

管理员入口请用 `sudo kvm-manager`。

### 菜单交互（`sudo kvm-manager`）

- **首页**直接列出虚拟机、状态、所在存储池和目录，输入序号进入该机
- 存储池里若有尚未登记的 qcow2，首页会列出路径；按 `d` 按原路径登记后再打开
- **该机页**：上方显示固件、系统盘、网卡、显卡、TPM。操作按电源、快照、配置、磁盘、共享分类，序号不变
- 首页另有：`n` 新建、`d` 登记已有硬盘、`p` 存储池（新建池、取消登记、转移到某个池）、`w` 网络、`c` 连接
- `q` 返回上一层；首页空回车只刷新列表
- 单独脚本的命令行仍保留（如 `3-kvm_vm.sh start debian11`）

---

## 办公窗口 `kvm-guide.sh`

桌面上的 zenity 窗口，不是终端菜单，也不进 `kvm.sh`。需要图形登录（有 `DISPLAY`）。缺组件时会询问后再安装。

| 按钮 | 做什么 |
|------|--------|
| 打开 | 启动虚拟机并弹出画面。会先打开 `default` 网络，虚拟机跟着这台电脑上网 |
| 关闭 | 正常关机。强制断电不在这里 |
| 新建 | 先选 Linux 或 Windows，再填名字、内存、硬盘，选 ISO 和存放位置。Windows 11 会用 UEFI 和 TPM |
| 共享文件夹 | 虚拟机必须已关闭。默认打开 `~/VM_Share`。Linux 默认挂到 `/media/用户名/Share`，也可选 `/mnt/Share`。Windows 默认挂成 `Z:`，并可代理下载 VirtIO / WinFsp 后尝试自动设置 |

快照、网桥、加硬盘、磁盘**移动 / 复制成副本**、改 libvirt 连接，只在管理员的 `kvm.sh` 里。

## 管理员菜单 `kvm.sh` / `kvm-manager`

首页选虚拟机，再选操作。不必先钻「电源 / 磁盘 / 快照」分类。

| 位置 | 操作 |
|------|------|
| 首页序号 | 进入该虚拟机 |
| 该机 `1`～`3` | 打开虚拟机、关闭虚拟机、重启 |
| 该机 `5`～`7` | 创建 / 恢复 / 删除快照 |
| 该机 `8`～`9` | 移动到其他存储池、复制到其他存储池 |
| 该机页上方 | 先显示固件、系统盘、网卡、显卡、TPM，以及共享、剪贴板是否已配置。操作按电源、快照、配置、磁盘、共享分类，序号不变 |
| 该机 `10`～`11` | 共享文件夹、移除共享。会先显示当前配置，再问要不要改。默认宿主机目录 `~/VM_Share`。Linux 默认挂到 `/media/用户名/<标签>`，也可选 `/mnt/<标签>`。Windows 问盘符，默认可挂成 `Z:` |
| 该机 `e` | 改内存、CPU、固件、磁盘总线、网卡、显卡、TPM（需关机） |
| 该机 `g` / `u` | 打印虚拟机里的挂载步骤；尝试自动挂载共享。Windows 会下载驱动并尽量自动装好、挂上盘符 |
| 该机 `s` | 先显示剪贴板是否已配置，未配置再询问是否打开 |
| 该机 `f/a/n/v` | 强制断电、自启、网卡、只开画面 |
| 首页 `n` | 新建向导 |
| 首页 `d` | 登记已有 qcow2（其他路径上的硬盘，按原文件打开） |
| 首页 `p` | 新建存储池、取消登记存储池、空硬盘、挂盘、把虚拟机移动/复制到某个池 |
| 首页 `w` | 网络开关：打开 / 关闭 / 自启，以及改某台 NAT 或桥接 |
| 首页 `c` | 改 libvirt 连接 |

终端里关键信息会分色显示：名称亮白，路径洋红，序号和标签青色；运行/已配置/开为绿，暂停/未配置/关为黄，关闭为暗色，强制断电等危险操作为红。`NO_COLOR=1` 可关闭颜色。办公窗口 `kvm-guide.sh` 仍用系统对话框，不受这套颜色影响。

`0`～`6` 号脚本仍可单独带参数调用。

---

## 文件一览

| 文件 | 说明 |
|------|------|
| `deploy.sh` | **安装 / 更新 / 卸载**（`sudo ./deploy.sh`；已有则覆盖更新） |
| `kvm.sh` | **管理员的终端功能菜单**（安装后命令名：`kvm-manager`） |
| `kvm-guide.sh` | **办公人员的桌面窗口**（安装后命令名：`kvm-guide`） |
| `kvm_lib.sh` | 公共库（virsh 封装、中文兼容、菜单 helper） |
| `kvm_hw.sh` | 系统类型、固件、路径权限、virtio-win 帮助 |
| `kvm_xml.py` | 生成和改写虚拟机 XML |
| `0-kvm_info.sh` | 信息查看 |
| `1-kvm_net.sh` | 网络管理 |
| `2-kvm_disk.sh` | qcow2 磁盘 |
| `3-kvm_vm.sh` | 电源与控制台 |
| `4-kvm_share.sh` | 共享文件夹（Linux 用 9p 或 virtiofs，Windows 用 virtiofs） |
| `5-kvm_snapshot.sh` | 快照 |
| `6-kvm_create.sh` | 新建 VM |
| `kvm.local.conf` | 本地 URI 配置（gitignore，首次运行生成） |
| `kvm.conf.example` | 配置示例 |
| `kvm_completion.bash` | Bash Tab 补全（可选） |
| `kvm_snapshot.sh` | 兼容入口，转发到 `5-kvm_snapshot.sh` |

---

## 本地配置

首次运行会写入 **`kvm.local.conf`**（`KVM_VIRSH_URI`）。也可：

```bash
sudo ./0-kvm_info.sh --setup
# 或 sudo kvm-manager 首页 → c) 连接设置
```

示例见 `kvm.conf.example`。常见值：

- `qemu:///system` — 系统级 VM（多数桌面安装默认）
- `qemu:///session` — 当前用户会话 VM

---

## 各模块说明

### 0 — 查看 `0-kvm_info.sh`

- 列出全部 VM（状态、CPU、内存、**定义 XML 路径**、**磁盘路径**）
- 单台详情：磁盘、网卡、位置
- 命令行：`./0-kvm_info.sh -d <名称> [-s]`（含快照列表）

### 1 — 网络 `1-kvm_net.sh`

- **NAT**：`type=network`，接 libvirt 的 `default` 等虚拟网
- **桥接**：`type=bridge`，接到宿主机 `br0` 等
- 切换 NAT/桥接 **要求 VM 已关机**，会保留 MAC
- `sudo kvm-manager` 首页 `w`：列出虚拟网及开关状态，可打开、关闭、自启
- 单独脚本菜单含：列出虚拟网 / 网桥、查看 VM 网卡、**启动/停止**、**开机自启**

```bash
sudo ./1-kvm_net.sh list
sudo ./1-kvm_net.sh switch debian11    # 需先关机
sudo ./1-kvm_net.sh start default
```

### 2 — 磁盘 `2-kvm_disk.sh`

只创建 qcow2 文件，不注册 VM。适合数据盘或先建盘再挂。

| 命令 | 说明 |
|------|------|
| `create` | 向导选存储池；或 `create -p KVM_W 名 64` |
| `info` | virtual size vs 宿主机实际占用 |
| `attach` | 关机状态下挂到已有 VM |
| `migrate --move` | **移动**：关机后复制到目标池，原 VM 改用新路径，并删除源 qcow2 |
| `migrate --copy` | **复制成副本**：目标池生成新盘并注册新 VM；原 VM、原盘不动 |
| `pool list` | 存储池与容量 |
| `pool create` | 把一个目录注册成新存储池 |
| `pool delete` | 取消登记存储池。不删目录，不删里面的 qcow2、ISO |

### 把虚拟机迁到另一块硬盘

这不是两台宿主机之间的 live migrate，而是：**同一台电脑上，处理某台 VM 的 qcow2**。分两种：

| 方式 | 做什么 | 原盘 | 原 VM |
|------|--------|------|-------|
| **移动** `--move` | 盘放到新硬盘，原 VM 改指向新路径 | **删除** | 还是原来那台，只是盘换地方了 |
| **复制成副本** `--copy` | 新硬盘上再做一份，并注册成新虚拟机 | **保留** | 原 VM 继续用原盘；多出一台可独立开关的副本 |

菜单：`sudo kvm-manager` → 选该机 → `8) 移动到其他存储池` / `9) 复制到其他存储池`。也可以首页 `p` 里选移动或复制。

#### 共同准备

1. 目标盘挂到稳定路径（如 `/mnt/kvm-data`），文件系统用 **ext4 / xfs / btrfs**。NTFS 不适合正在跑的 qcow2。
2. 在 `sudo kvm-manager` 首页 `p` 里新建存储池（例如 `KVM_W`）。
3. **关掉**源虚拟机。

#### 移动

```bash
sudo ./2-kvm_disk.sh migrate --move -p KVM_W debian13
# 安装后也可：
# sudo /usr/local/lib/systweak-kvm/2-kvm_disk.sh migrate --move -p KVM_W debian13
```

成功后源 qcow2 会删掉。请先启动确认再当日常用。

#### 复制成副本

```bash
sudo ./2-kvm_disk.sh migrate --copy -p KVM_W debian13 --name debian13-bak
```

- 不写 `--name` 时默认 `原名-copy`，交互里可改。
- 副本会换新的 UUID、MAC；磁盘文件名跟新虚拟机名走。
- 原 VM 名字、路径都不变。

#### 注意

- 该 VM 的每块文件磁盘都会处理；目标已有同名文件会停，不覆盖。
- 移动、复制都会显示进度条。中途按 **Ctrl+C** 取消：源文件不动，未完成的目标文件会删掉。复制尚未成功时，源虚拟机也还是原路径。
- 有外部 backing file 的增量盘会拒绝，避免只拷一层。
- 内部快照在 qcow2 里，随文件一起走。
- 共享文件夹、ISO 仍是原路径；副本若也要同样共享，需再配一次。
- 目标挂载点以后若变了（U 盘换口），XML 里的绝对路径会失效，应固定挂载点。
- 未写 `--move` / `--copy` 时，`migrate` 会先问你选哪一种。

### 3 — 电源 `3-kvm_vm.sh`

| 命令 | 说明 |
|------|------|
| `start [--view]` | 启动；`--view` 用 virt-viewer 开界面 |
| `console` / `view` | 打开 Spice 界面 |
| `shutdown [--force]` | 优雅关机；无系统盘时可 `--force` |
| `reboot` / `destroy` | 重启 / 强制断电 |
| `status` | 状态与自启动 |
| `autostart on\|off` | 宿主机重启后是否自动启动 VM |
| `config [VM]` | 查看并修改内存、CPU、固件、磁盘总线、网卡、显卡、TPM（需关机） |
| `memory [VM] <GiB>` / `cpu [VM] <数量>` | 直接改内存或 CPU |

### 4 — 共享 `4-kvm_share.sh`

管理 libvirt XML 里的共享目录。默认宿主机路径是桌面用户的 **`~/VM_Share`**（`sudo kvm-manager` 时也是这个目录，不会建到 `/root`）。  
宿主机加上共享之后，虚拟机里面还要挂载才能看到文件。Linux 默认挂到 `/media/用户名/<标签>`，图形界面文件管理器侧栏能看到；也可改成 `/mnt/<标签>`。Windows 挂成盘符，默认 `Z:`。脚本会打印来宾步骤；虚拟机开着且装了 `qemu-guest-agent` 时，可以尝试自动挂载。Windows 还可代理下载 `virtio-win` 和 WinFsp，并尽量自动安装、挂盘。

| 命令 | 说明 |
|------|------|
| `status [VM]` | 先查看共享和剪贴板是否已配置 |
| `list [VM]` | 列出共享；Linux 附挂载示例，Windows 附盘符命令 |
| `add [VM] [宿主机路径] [Guest标签] [media\|mnt\|盘符]` | 添加（需 VM 已关机）。路径默认 `~/VM_Share`，标签默认 `Share`。Linux 默认 `/media/用户名/<标签>`；Windows 默认 `Z:` |
| `remove [VM] <标签>` | 移除 |
| `guide [VM]` | **完整来宾步骤**（Linux mount / Windows 盘符、剪贴板） |
| `setup [--start] [--media\|--mnt\|--letter Z:] [--proxy 10808] [VM]` | 尝试在来宾里自动挂载；`--start` 会先开机。Windows 会下载驱动并尽量自动设置 |
| `drivers [--proxy 10808] [VM]` | 下载并挂上 Windows 共享所需的 VirtIO / WinFsp |
| `spice [VM]` | 补 Spice 剪贴板 XML 通道（需 VM 已关机） |

**Linux Guest 挂载示例**（标签 `Share` 须与 add 时一致）。默认挂到 `/media/用户名/Share`，这样图形界面的文件管理器侧栏能看到。也可以改挂 `/mnt/Share`。

```bash
sudo modprobe 9pnet_virtio
sudo mkdir -p /media/$USER/Share
sudo mount -t 9p -o trans=virtio,version=9p2000.L,rw Share /media/$USER/Share
```

```bash
sudo mkdir -p /mnt/Share
sudo mount -t 9p -o trans=virtio,version=9p2000.L,rw Share /mnt/Share
```

**Windows Guest**：先装 WinFsp 和 VirtIO，再把标签挂成盘符。默认 `Z:`。

```bat
sc start VirtioFsSvc
net use Z: \\?\VirtioFs\Share /persistent:yes
```

下载驱动可用代理，例如 `--proxy 10808`。

**剪贴板**：宿主机用 **virt-viewer** 连接；Guest 内 `sudo apt install spice-vdagent && sudo systemctl enable --now spice-vdagent`。  
新建 VM（`6-kvm_create.sh`）默认已带 Spice 通道；旧 VM 可用 `4-kvm_share.sh spice <VM>`。

### 5 — 快照 `5-kvm_snapshot.sh`

| 命令 | 说明 |
|------|------|
| `list [VM]` | 名称、时间、**当前位置**、上级、**描述**、树形层级 |
| `create [VM] [名] [--desc "说明"]` | 创建。结束时打印成功或失败。运行中加 `--live` 表示确认；内部快照会短暂暂停，不会把 `--live` 传给 virsh |
| `revert [VM] [快照]` | 恢复（**建议先关机**） |
| `delete [VM] [快照]` | 删除（需确认） |
| `info [VM] [快照]` | 详情 |

- **qcow2** 磁盘支持最好
- 创建时建议加 `--desc`，否则列表显示「（无）」
- 已有快照无法事后补描述，只能新建时填写
- 运行中的虚拟机如果挂着 9p / virtiofs 共享，内部快照保存状态会失败。脚本会先通过 guest agent 暂时卸载，完成后再挂上。没有 guest agent 时请先关机，或在虚拟机里卸载共享

```bash
sudo ./5-kvm_snapshot.sh create debian11 before-upgrade --desc "升级前"
```

### 6 — 新建 VM `6-kvm_create.sh`

向导步骤：**系统 → 名称 → 安装方式 → 存储池 → 大小/内存/CPU → 确认**

先选 Linux、Windows 10 或 Windows 11。输入文字会过滤，例如输入 `win` 只留下两套 Windows。某一步填错会停在这一步重问，前面已经填对的内容还在。

| 系统 | 默认固件 | 默认磁盘 | 默认网卡 | 默认显卡 | TPM |
|------|----------|----------|----------|----------|-----|
| Linux | BIOS | VirtIO | virtio | virtio | 无 |
| Windows 10 | BIOS，可改 UEFI | 由你选 SATA 或 VirtIO | e1000e | QXL | 无 |
| Windows 11 | UEFI + Secure Boot | 由你选 SATA 或 VirtIO | e1000e | QXL | TPM 2.0 |

Windows 11 至少 4 GiB 内存、2 核、64 GiB 磁盘。系统盘选 VirtIO 时还要挂 `virtio-win.iso`。没有这份文件时，向导会给出下载地址：

https://fedorapeople.org/groups/virt/virtio-win/direct-downloads/stable-virtio/virtio-win.iso

也可以：`sudo ./6-kvm_create.sh virtio-help`

没有 `virtio-win.iso` 时，系统盘改用 SATA，Windows 安装盘就能直接看到硬盘。

| 创建方式 | 说明 |
|----------|------|
| 1) ISO | 挂光盘 + 空硬盘 |
| 2) 空盘 | 稍后自行挂 ISO |
| 3) 导入 qcow2 | cloud 镜像等。会转换并复制到存储池 |

- 新建时磁盘路径固定为：**`{存储池目录}/{VM名}.qcow2`**
- 名称已占用会提示已有 XML/磁盘路径，要求换名
- 创建失败时可能留下 orphan `.qcow2`，列表里没有 VM → 用新名重试或手动清理
- 已有虚拟机硬盘（例如 `/media/jessie/TOSHIBA3T/KVM_W/debian13.qcow2`）不要走「导入」：导入会复制，并且丢掉内部快照。用首页 `d` 按原路径登记。

登记已有硬盘：

```bash
sudo kvm-manager          # 首页 d，或存储池菜单 6
sudo ./6-kvm_create.sh register /media/jessie/TOSHIBA3T/KVM_W/debian13.qcow2
sudo ./6-kvm_create.sh register --os win11 /path/Windows.qcow2
```

登记后回首页选这台机，按 `1` 打开。磁盘文件仍留在原路径。

**存储池**（以本机 `virsh pool-list` 为准）：

| 池名 | 典型路径 | 说明 |
|------|----------|------|
| KVM | `~/KVM` | home 分区 |
| KVM_W | 外置挂载点 | 空间充裕时优先 |
| n) 新建 | 自定义目录 | 可注册移动硬盘目录为新池 |

创建后：`sudo kvm-manager` → 选该机 → 1) 打开虚拟机。

---

## Tab 补全（Bash）

`sudo ./deploy.sh` 会自动装上 Bash 补全，新开 **bash** 后生效。对例如：

```bash
./2-kvm_disk.sh migrate --<Tab>
./3-kvm_vm.sh start <Tab>
./5-kvm_snapshot.sh create <Tab>
```

也可手动：

```bash
source /path/to/systweak/KVM_Manager/kvm_completion.bash
# 或安装后：
# source /usr/local/lib/systweak-kvm/kvm_completion.bash
```

当前登录若是 **zsh**，这套是 Bash 补全，不会自动进 zsh。

---

## 设计说明

- 只读操作尽量安全；写操作（destroy、switch、share、快照恢复/删除）有确认或关机检查
- 配置写入 libvirt / 本地 `kvm.local.conf`，不修改 Nginx 等其它服务
- 兼容**中文 virsh** 输出（状态「运行/关闭」、存储池「活动/运行」等）

---

## 常见问题

**Q: 新建 VM 后列表里没有？**  
A: 多半未用 `sudo`，`virsh define` 失败但可能已建 qcow2。请 `sudo ./kvm.sh` 重试，或 `0-kvm_info.sh` 确认连接 URI。向导失败时会说明磁盘文件还在不在。

**Q: 启动时报权限不够，路径在 `/media/用户名/...`？**  
A: QEMU 以 `libvirt-qemu` 运行。启动前检查会指出进不去的那一层目录，并给出 `sudo setfacl -m u:libvirt-qemu:--x <目录>`。

**Q: Windows 安装时看不见硬盘？**  
A: 系统盘如果是 VirtIO，原版安装盘没有驱动。改成 SATA，或挂上 `virtio-win.iso` 后在选盘界面加载 `viostor`。

**Q: 硬盘在其他路径，首页看不到这台机？**  
A: 管理脚本打开的是已登记的虚拟机，不是任意 qcow2 文件。首页若列出「未登记的硬盘」，按 `d` 登记。不要用新建里的「导入」，那会复制一份并丢掉内部快照。

**Q: 共享 add 了但 Guest 里看不到？**  
A: 宿主机只是把目录交给虚拟机。Linux 里还要 mount。默认挂到 `/media/用户名/<标签>`，文件管理器侧栏能看到；挂在 `/mnt` 时侧栏通常不显示。Windows 要先装 WinFsp 和 VirtIO，再挂成盘符，默认 `Z:`。可运行 `sudo ./4-kvm_share.sh guide <VM>` 看来宾步骤，或在虚拟机已启动后运行 `sudo ./4-kvm_share.sh setup <VM>` 尝试自动设置。下载驱动可加 `--proxy 10808`。

**Q: 剪贴板不工作？**  
A: 需 virt-viewer + Guest 内 spice-vdagent + XML 有 spicevmc 通道（`4-kvm_share.sh spice <VM>`）。

**Q: 存储池显示未启动但 pool-start 报已活动？**  
A: 已修复中文状态识别；更新到当前脚本即可。

**Q: 快照列表没有描述？**  
A: 创建时需 `--desc "说明"`；旧快照无描述则显示「（无）」。

---

## 尚未包含（有意不做或以后再加）

- VM **删除**（复制成副本见 `migrate --copy`；移动见 `migrate --move`）
- `virt-install` 全自动装系统（当前为 define + 空盘/ISO）
- Guest 内自动 mount（超出 virsh 范围，见 `guide` 手动步骤）
