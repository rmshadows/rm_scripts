# systweak

已有系统上的**单功能开关脚本**：拷哪个用哪个，互不依赖。

与 `Debian_*_Init`（新机全量部署）不同：这里只做微调，并尽量支持**还原到改之前**。

旧目录 `forKylinV10SP1/` 保留作归档；新脚本请用本目录。

## 约定

每个脚本：

```bash
./某脚本.sh              # 默认 --apply：先备份再改
./某脚本.sh --undo       # 按本机备份还原
./某脚本.sh --status     # 查看当前状态（若支持）
./某脚本.sh --help
```

- 备份目录默认：`~/.systweak-backup/<脚本名>/`  
  可用环境变量覆盖：`SYSTWEAK_BACKUP=/其它路径`
- **一个文件拷走即可跑**（不要依赖本仓库其它文件）
- 需要 root 的脚本请用 `sudo`；涉及 `gsettings` 的请在**目标用户图形会话**下执行（或 `sudo -u 用户`）
- `--undo` 只能还原**本脚本留下的备份**；装过的 apt 包默认不自动卸载（避免误伤），说明见各脚本头注释

写新脚本可复制 [`_template.sh`](_template.sh)。

## 脚本列表

| 脚本 | 作用 | 还原能力 |
|------|------|----------|
| `sudo-nopasswd.sh` | 给用户加/撤 sudo 免密（`/etc/sudoers.d/`） | 好（删文件即可） |
| `set-hostname.sh` | 转给 `net/hostdns.sh`。原来的 `--apply`、直接写主机名、`--undo`、`--status` 还能用 | 好 |
| `enable-sysrq.sh` | 启用 Magic SysRq（默认永久；`--temp` 仅临时） | 好 |
| `setup-shorewall.sh` | 一键部署 Shorewall（需旁路 `shorewall/SW_CONF` 或 `.tar.gz`；默认不自动启动） | 中 |
| `disable-sleep.sh` | 禁止休眠/挂起（systemd mask + GNOME/XFCE） | 中（还原 mask 与 gsettings） |
| `lock-suspend.sh` | 启用或禁用「休眠+锁屏」相关项 | 中（快照 gsettings/logind 等） |
| `gnome-idle-lock.sh` | GNOME：闲置 60s 锁屏、立即锁定 | 好（还原 gsettings） |
| `trim-l10n.sh` | 精简 firefox/thunderbird/libreoffice 等语言包（交互选保留语言） | 好（可再装回） |
| `default-fm-nautilus.sh` | 默认文件管理器改为 Nautilus | 好 |
| `python-env.sh` | Python3 + 清华 pip 源 + 默认 venv（`~/.PythonVenv`）+ shell `acpy`/`decpy` | 中（还原镜像/本脚本建的 venv；包不卸） |
| `venv-prompt.sh` | 隐藏/恢复提示符前的 `(.PythonVenv)` 标记（venv 照常激活，仅不显示名字） | 好（删标记块/还原激活文件） |
| `setup-zsh.sh` | 安装 zsh/插件，写入 **GNOME Init 同款 zshrc**（脚本内已嵌好，拷走即可跑；仓库里由 `shared/sync-zshrc.sh` 生成内嵌正文），root+当前用户切 zsh | 中（还原 shell 与 `.zshrc`；包不卸） |
| `rime-chinese-mode.sh` | 当前会话切到 Rime 中文模式 | 弱（即时操作，无持久备份） |
| `fcitx4-rime-ascii.sh` | 银河麒麟 fcitx4 + rime：左 Shift 不再切英文，窗口间共用中英状态。不挂 Lua | 好（按备份还原 yaml / fcitx config，并删掉本脚本装的 `zh`） |
| `lightdm-gtk-greeter.sh` | LightDM 使用 **lightdm-gtk-greeter**（可设为默认 DM） | 中（还原 conf/默认 DM；包不卸） |
| `lightdm-gtk-background.sh` | 设置 LightDM GTK greeter 背景图 | 好（还原 conf） |
| `wechat-recv-writable.sh` | 把微信接收目录设为可写。GNOME 上只新增 Alt+Shift+M；其他桌面只安装命令并提示自行设快捷键 | 好（GNOME 还原原快捷键；其他桌面只删命令） |
| `udisks-automount.sh` | 交互控制分区/整盘自动挂载：读写、只读、不自动、忽略（udev + udisks2；可选 GNOME 全局开关） | 好（删规则/清策略） |
| `autostart-apps.sh` | 交互管理三级自启动（用户桌面、用户 systemd、系统 systemd），可多选批量启用/禁用。桌面项只写用户目录覆盖 | 好（桌面覆盖可删；systemd 用 enable/disable 还原） |
| `xcape.sh` | 控制 xcape：开关、查看、改映射和生效桌面。默认只在写出的桌面里启动 | 好（`off` 停进程并关掉自启动） |
| `net/netswitch.sh` | 每块网卡一个开关，无线可扫描连接，可指定主网卡和优先级数字。`--install` 装到 `~/.local/bin`，`--uninstall` 卸掉。GNOME 网络设置从窗口按钮打开 | 弱（`--undo` 只撤销最近一次开关或设主网卡；`--uninstall` 只删命令） |
| `net/routeedit.sh` | 编辑默认网卡、网段走哪块网卡，以及同一个网关 IP 发给哪块。主优先级和其它网卡的数字可填。可把手机 USB 共享设成一类，插上就用主优先级。临时设置重启即失；持久设置写入 `~/.config/systweak/routeedit.tsv`，开机和热插拔再读 | 中（`--undo` 去掉本工具的策略路由，并恢复改过的优先级和内核参数。`--remove-hook` 去掉开机套用） |
| `net/netaid.sh` | 断网急救箱。查上不了网卡在哪一步：网卡、地址、默认路由、网关、公网、域名。只查看 | 好（不改网络。窗口大小文件删掉即恢复默认） |
| `net/hostdns.sh` | 改主机名、正在使用的连接的 DNS，以及 `/etc/hosts` 域名，并马上生效。有窗口和 `--tui` | 好（`--undo` 还原主机名；`--hosts-undo` 还原上一份 hosts；DNS 用 `--dns 网卡 --auto`） |
| `net/cli/` | 命令行管理有线/无线（原 CliNetwork）。入口 `net.sh`，安装后是 `netcli`。菜单里也能进 hostdns / netswitch / routeedit / netaid | 中（写操作前确认。即时生效失败时不断开网卡） |
| `net/deploy.sh` | 一起安装、更新或卸掉 `netswitch`、`routeedit`、`netaid`、`hostdns` 和命令行网卡工具。只复制命令 | 好（卸命令；不删配置，不改当前路由。开机套用还在时先不卸 routeedit） |
| `brightness/brightness-setup.sh` | 部署/卸载亮度调节。`--apply` 装到 `~/.local` 并写入 Ctrl+Super+左/右；`--undo` 卸快捷键和副本；`--reconfigure` 重走向导 | 好（卸快捷键、安装副本和配置；被覆盖的按键按备份恢复） |
| `KVM_Manager/` | Bash + virsh 管 KVM。`sudo ./deploy.sh` 安装/更新；卸掉不碰虚拟机。管理员 `sudo kvm-manager`，办公 `kvm-guide`。磁盘可 **移动** 或 **复制成副本** 到别的盘；其他路径上的 qcow2 用首页 `d` 按原路径登记后再打开，见目录内 README | 好（卸命令；配置备份到 `~/.config/systweak/`；VM 不动） |
| `git-github-proxy.sh` | GitHub：平时直连；失败时按仓库地址走 SOCKS（HTTPS）或 SSH 代理（可在上层目录指定子文件夹） | 好（删 SSH 配置块） |
| `_template.sh` | 新脚本模板 | — |

## 示例

```bash
# 只拷一个文件到目标机器
scp systweak/sudo-nopasswd.sh user@host:~/
ssh user@host 'sudo bash sudo-nopasswd.sh'
# 后悔
ssh user@host 'sudo bash sudo-nopasswd.sh --undo'

sudo bash setup-zsh.sh
sudo bash setup-zsh.sh --undo
```
