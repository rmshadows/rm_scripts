# Debian13_Server.sh

>Current Version: 0.1.13

## 目录结构

- `0`、`1`等数字文件夹：0表示固定运行的脚本。1，2，3分别对应检查的一、二、三等，里面可能有子配置文件`cfg.sh`，同时还有一个`setup.sh`是运行的脚本。
- `Config.sh`是总配置，`Config_Templates`是配置模板。
- `debconf.preseed` 是 debconf 预填清单。用户要加自己的预设，改这份文件，或另建 `debconf.preseed.local`。
- `Debian_13_Server_Setup.sh`，程序入口，主要运行的脚本。
- `GlobalVariables.sh`，全局变量，需要填写密码。
- `Lib.sh`脚本函数库。
- `Archive`是归档，从Debian10至今的存档。
- `other`时其他资源文件。

## 使用方法

适用：Debian 13 服务器

1. 检查是否符合脚本系统要求
2. 配置好`Config.sh`以及数字目录下的`cfg.sh`（如有必要）
3. **登录账号（不要用 admin/passwd）**  
   直接跑部署脚本：输入 `y` 之后会问 **1) 自动生成** 或 **2) 自己输入**。  
   也可事先 `bash gen_credentials.sh`（同样会问）；或 `SET_USER_NAME` / `SET_USER_PASSWD` 传入足够强的账号。跳过菜单：`SET_CREDENTIALS_AUTO=1` / `SET_CREDENTIALS_MANUAL=1`。直接回车取消部署。
4. 补充需要的资源(比如一些个人个性化配置)
5. 用 **root** 运行`Debian_13_Server_Setup.sh`（首次必须 `y` 确认）

`SET_APT_TO_INSTALL_LATER` 是黑名单：只从**当前 INDEX** 挑出的包放到脚本末尾再装（如你把 apt-listbugs 写进 INDEX 3）。不在 INDEX 里的不会强行装。INDEX 2 = INDEX 1 + `4/cfg.sh` 里的增量。默认开启 debconf 预填：答案写在 `debconf.preseed` 清单里；清单没有的题默认继续询问。

### 失败后续跑

某检查点失败后，直接**再次运行**同一入口脚本即可；默认会跳过已成功的步骤（进度保存在 `.deploy_progress`）。

- `SET_DEPLOY_RESUME=1`（默认）：启用续跑，跳过已完成步骤
- `SET_DEPLOY_RESET=1`：清除进度，强制从头运行
- `SET_DEPLOY_SKIP_CONFIRM=1`（默认）：**仅续跑**时跳过「是否开始」；首次部署仍必须输入 `y`
- `SET_DEPLOY_FULL_LOG=0`（默认）：不套 `script`，直接用真实终端（debconf / pager 可交互）。设为 `1` 才全文录像（`script -f`）
- `SET_DEBCONF_PRESEED=1`（默认）：第一次 apt 前读取 `debconf.preseed`（若有 `debconf.preseed.local` 再读它）。清单里的题不再询问
- `SET_DEBCONF_SILENT_DEFAULT=0`（默认）：清单没有的题，安装时继续弹出询问。设为 `1` 才用软件包默认值静默
- 清单格式来自 Debian 官方 `debconf-set-selections`：`软件包名 问题名 类型 答案`
- `SET_CLAMAV_DEFER_UPDATE=1`（默认）：若装了 clamav，部署期间不让 freshclam 卡住 apt。`SET_CLAMAV_UPDATE_AT_END=1`（默认）结束时后台更新病毒库
- `SET_APPLY_LOCALE=1`（默认）：部署开始、检查点三和结束时把系统语言写成 `SET_SYSTEM_LOCALE`（默认 `en_US.UTF-8`），并生成 `SET_LOCALES` 里的 locale（默认同时保留 `zh_CN.UTF-8`）。会改 `/etc/locale.gen` 和 `/etc/default/locale`。只预填 debconf 不够。`SET_APPLY_LOCALE=0` 或 `SET_LOCALES=0` 关闭

`SET_APT_RUN_WITHOUT_ASKING=1` 时，`apt modernize-sources` 会带 `-y`，不会再停在 `Rewrite sources? [Y/n]`。检查点脚本在当前终端 `source`，不再用管道/`tee` 包一层（否则会像要按回车才能继续）。

### GitHub Actions

- 静态：`bash Debian_Server_Init/ci/static.sh`（语法、弱口令/域名判定、模板渲染、Shorewall 模板存在）
- 冒烟：Debian 13 容器里再跑 `ci/smoke.sh`（`nginx -t`、证书助手拷文件、sudoers）。**不**整机全量、不签发真证书、不 enable Shorewall。
- CI 专用：`SET_DEPLOY_CI=1` 才跳过首次 `y` 确认。真机不要开。

工作流：`.github/workflows/debian-server-init-ci.yml`

## 脚本运行流程

### 初始化脚本

1. 加载变量

   ```
   # 加载全局变量
   source "GlobalVariables.sh"
   # 加载全局函数
   source "Lib.sh"
   # 加载配置(在全局变量之后)
   source "Config.sh"
   ```

2. 脚本预执行

   ```
   # 脚本开始
   source "0/0_start.sh"
   # 预执行
   source "0/init.sh"
   ```

- 加载配置文件和函数库等等
- 获取当前用户名
- 与用户确认执行（首次必须输入 `y`，回车取消；直接跑也会先警告）
- **SSH 空闲保活**（`SET_SSH_KEEPALIVE=1`）：确认后立刻写入并 reload（不踢当前会话），避免后面 apt/装软件时空闲被云防火墙掐断。默认每 60s 探活。
- **UFW**（`SET_UFW_SYNC=1`）：若已安装且 **active**，按 Config 预先放行实际 SSH 端口、HTTP 80、HTTPS 443。不自动安装、不 `ufw enable`。PHP-FPM 端口不对公网放行。
- **登录账号**：确认 **y** 之后处理。已有 `.deploy_credentials` 或足够强的环境变量就用；否则询问 **1=自动生成 / 2=自己输入**（写入 `.deploy_credentials`）。`SET_CREDENTIALS_AUTO=1` / `SET_CREDENTIALS_MANUAL=1` 可跳过菜单。

### 检查点一

- 默认源安装apt-transport-https ca-certificates wget gnupg2 gnupg lsb-release
- 更新源、更新系统。
- 配置unattended-upgrades

### 检查点二

- 新建用户
- 检查是否在sudo组中
- 是的话检查是否免密码
- 询问是否将当前用户加入sudo组, 是否sudo免密码（如果已经是sudoer且免密码则跳过）。
- 临时成为免密sudoer(必选)。
- 添加用户到sudo组。
- 设置用户sudo免密码。
- 卸载vim-tiny，安装vim-full
- 替换Bash为Zsh
- 添加/usr/sbin到环境变量
- 替换root用户shell配置文件
- 安装bash-completion
- 安装zsh-autosuggestions

### 检查点三

- 配置家目录文件夹
- 配置自定义的systemtl服务
- 配置启用NetworkManager、安装net-tools
- 配置GRUB网卡默认命名方式
- 配置主机名
- 配置语言支持
- 配置时区
- 设置TTY1自动登录

### 检查点四

- 从 APT 源安装常用软件。完整包名以 `4/cfg.sh` 为准：INDEX 1 轻量运维，INDEX 2 = 1 + 增量，INDEX 3 自定义（空）。
- 黑名单 `SET_APT_TO_INSTALL_LATER`：仅当包出现在当前 INDEX 时，放到 Docker / 禁用第三方源之后再装。
- 安装 Python3 / Git / SSH / npm（由 Config 开关）
- 安装 docker-ce（滞后）
- 禁用第三方软件仓库更新（滞后）

### 检查点五

- 安装配置php-fpm
- 安装 nginx：`acme.conf`（80，校验+测试页，默认启用）、`ssl.conf`（443 模板，默认不启用）。管理站点：`sudo ngx-site`
- acme.sh：只用 Config 里的业务用户跑（不用 root/sudo）。`SET_ACME_ISSUE=1` 且域名为真时签发；拷到 `/etc/ssl` 和 reload 由 `acme-deploy-cert` 做。说明在 `~/acme.sh使用说明.md`。签发后改 `ssl.conf` 再 `sudo ngx-site`。
- Certbot 仍可选（`SET_INSTALL_CERTBOT`，默认关）


### 检查点六

- 生成 SSH Key
- 配置 fail2ban SSH 爆破防护（保留密码登录；120 分钟内失败 5 次封 7 天）。参数见 Config.sh，用法见 `6/README.md`
- 配置 Shorewall（只拷配置，不自动启用）。选模板：`sudo sw-rules`（`normal` / `web` / `off` / `gov_only`）。规则里已写好注释条，取消注释后 `sudo shorewall check && sudo shorewall reload`

### 脚本收尾

- 滞后安装的软件
- 设置GRUB os-prober
- 设置用户目录所属

## 脚本内置函数（`Lib.sh`）

- `prompt ()`——控制台颜色输出

  ```
  -s:绿色——成功信息
  -x:绿色——日志：{}
  -e:红色——错误
  -w:黄色——警告
  -i:蓝色——一般信息
  -m:蓝色——信息：{}
  -k:蓝色&红色——格式化输出
  ```

- `onSigint`——程序中断处理方法,包含正常退出该执行的代码

- `onExit ()`——正常退出需要执行的

- `quitThis ()`——中途异常退出脚本要执行的 注意，检查点一后才能使用这个方法

- `doAsRoot ()`——以root身份运行

- `checkRootPasswd ()`——检查root密码是否正确

- `comfirm ()`——询问函数 Yes:1 No:2 其他:5。

  ```
  函数调用请使用：
  comfirm "\e[1;33m? [y/N]\e[0m"
  choice=$?
  if [ $choice == 1 ];then
    yes
  elif [ $choice == 2 ];then
    prompt -i "——————————  下一项  ——————————"
  else
    prompt -e "ERROR:未知返回值!"
    exit 5
  fi
  ```

- `backupFile ()`——备份配置文件。先检查是否有bak结尾的备份文件，没有则创建，有则另外覆盖一个newbak文件。$1 :文件名

- `doApt ()`——执行 apt。本机第一次部署会提示 unattended-upgrade 可能占锁（之后写入 `.deploy_apt_hint`，续跑不再提示）

- `addFolder ()`——新建文件夹。只能有一个参数$1

- `log_message_bg() `——后台记录日志。

- `log_message()`——记录日志(会显示再终端) log_message_bg "信息" "日志文件"

- `do_job()`——在当前终端 source 执行步骤（保留 TTY，apt 可交互）；开始/结束写入日志。整次运行可用 `script` 包一层记全文。

- `deploy_*()`——部署进度：`deploy_is_job_done`、`deploy_mark_job_done`、`deploy_reset_state` 等（状态文件 `.deploy_progress`）

- `replace_username()`——替换用户名为使用已定义的 $CURRENT_USER

- `### archive` ——旧函数存档

## 更新日志

- 2026.12.20——0.1.13
  - 部署开始、检查点三和结束时真正写入系统语言。只预填 debconf、或只在 `locale -a` 已有目标 locale 时跳过，都会让 `locale.gen` 继续全是注释；locales 重新配置后默认语言可能被清掉，登录环境落到 `C.UTF-8`。`SET_APPLY_LOCALE=0` 可关

- 2026.12.19——0.1.12
  - 预填后重新配置已安装包时改用 `dpkg-reconfigure --unseen-only --default-priority`，避免已回答的题再弹一次

- 2026.12.19——0.1.11
  - 默认 debconf 预填：答案放在 `debconf.preseed` 清单，用户可追加；清单没有的题默认继续询问，`SET_DEBCONF_SILENT_DEFAULT=1` 才静默用默认值
  - 若 INDEX 装了 clamav，部署期间暂缓病毒库下载，避免 apt 停在 freshclam；结束后默认后台更新

- 2026.09.13——0.1.10
  - 检查点六新增 fail2ban SSH 爆破防护：未装则安装，写入 /etc/fail2ban/jail.local（覆盖前 backupFile），backend=systemd 走 journald（Debian 13 默认无 rsyslog/auth.log 也可用），`fail2ban-client -t` 校验后 enable --now + reload；保留密码登录
  - 新增应用 3x-ui：一键部署/更新（每次拉取官方 install.sh 同步上游，可钉版本、非交互自动生成账号密码）；Nginx 独立站反代模板（默认监听 2053，面板仅监听 127.0.0.1）；卸载默认保留 /etc/x-ui 数据

- 2026.09.13——0.1.9
  - 应用 Nginx 配置统一：反代片段改为 `*.conf.src` 模板 + `write_nginx_snippet()`（主站 include 一行即可）；独立站用 `write_nginx_available_site()`；各脚本注释区分 SITE_NAME / YOUR_DOMAIN / REVERSE_PROXY_PATH
  - 应用卸载：artalk、hackchat、isso、rsshub、frp、linx、jitsi、webmin、golang、matterbridge、fmgr、证书助手、ffmpegL 等补齐 `uninstall.sh`；删除用户数据前强制确认，默认保留
  - hackchat：npm 官方源失败自动切 npmmirror 镜像；systemd 服务 PATH 注入 nvm；固定上游 commit SHA；npm 加 `--ignore-scripts`；自动生成 session.key/salt.key/config.json；适配 pm2.config 改名为 .cjs
  - artalk：反代改为子路径片段（REVERSE_PROXY_PATH）；修复 ip2region 数据文件改名 ip2region_v4.xdb 导致的 404
  - frp：仓库不再保存 frpc.toml 实物，统一为 .src 模板；配置拆分 frp.conf / frp-site.conf
  - nvm：钉版 v0.40.1 → v0.40.7；新增 `update-nvm.sh`（查上游 tag 一键更新钉版）；修复三个开关变量为空时整数比较报错；文档合并精简
  - 禁用第三方源：改为检查点一后快照白名单（deploy_apt_snapshot_keep），只挪走新出现的 sources.list.d，不误伤系统源
  - webmin：新增独立反代站点模板与 setupNginx 脚本；移除仓库内 miniserv.conf 实物
  - 幂等性：go / matterbridge / jitsi / 自签证书助手等检测到已存在则跳过；fmgr 反代配置支持覆盖式重跑
  - ffmpegL：兼容旧库 heredoc 注释在 set -u 下的变量展开；新增卸载脚本

- 2026.09.12——0.1.8
  - 检测到 UFW 已启用时，按将启用的服务预先放行 SSH/80/443（不自动开启 UFW）
  - nginx 默认 80 精简为 ACME + 测试页；`SET_ACME_ISSUE=1` 可自动签发；HTTPS 模板不自动启用
  - 站点改名为 `acme.conf` / `ssl.conf`；`sudo ngx-site` 开关站点；拷到系统的脚本会 `chmod +x`
  - Shorewall：`crules` 模板（`normal` / `web` / `off` / `gov_only`）带注释条；`sudo sw-rules` 选用
  - acme.sh 只用业务用户跑（`runuser`，清掉 SUDO_*）；`/usr/local/bin/acme.sh` 遇到 sudo/root 会拒绝。拷证书和 reload 走 `acme-deploy-cert`
  - GitHub Actions：`ci/static.sh` + Debian 13 容器 `ci/smoke.sh`；`SET_DEPLOY_CI=1` 仅给 CI 跳过确认

- 2026.09.11——0.1.7
  - 确认开始后立刻写 SSH keepalive（`ClientAliveInterval 60`），避免部署中途空闲断线
  - 无现成账号时询问：1 自动生成用户名和强密码，或 2 自己输入（不再默认 admin/passwd）
  - 修复 `SET_DOCKER_PURGE_REINSTALL`：仅当为 1 才清除 Docker 数据；默认改为 0
  - 修复 root 部署时 acme.sh 安装失败：不在 /root 检查点目录解压；不经 get.acme.sh 以免 `--` 和 `--home` 拼成 `----home`

- 2026.09.11——0.1.6
  - 默认 `admin`/`passwd` 过弱：`gen_credentials.sh` 预先自动生成；直接跑部署会先警告，必须 `y` 确认后才生成并写入 `.deploy_credentials`
  - 新建用户改用 `chpasswd`（不再用 perl crypt 弱盐）

- 2026.09.07——0.1.5
  - 对齐 GNOME 部署：`do_job` 不再用管道/`tee` 抢走 TTY；`apt modernize-sources -y` 避免卡住等回车；支持失败后续跑（`.deploy_progress`）
  - `SET_APT_TO_INSTALL_LATER` 从 INDEX 挑出后，放到 Docker / 禁用第三方源全部完成之后再装
  - APT INDEX：1 轻量运维、2 为 1+增量、3 自定义空表；去掉系统自带包与检查点二重复项；黑名单不在 INDEX 则不强装

- 2026.07.31——0.1.4
  - 检查点五新增可选安装 acme.sh（`SET_INSTALL_ACME_SH`，与 Certbot 并列，默认只装不签发）

- 2025.10.05——0.1.3
  - 迁移到Debian 13

- 2025.02.12——0.1.2
  - 重构优化

- 2025.01.18——0.1.1
  - 重构
- 2023.02.10——0.1.0
  - 新增`linxfilesharing`
- 2023.02.06——0.0.9
  - 新增`php-fpm`等
- 2022.07.22——0.0.8
  - 修复了直播文件夹中的小问题
- 2022.04.14——0.0.7
  - 修复了语言配置、等问题(0.0.6)
  - 去除了GRUB网卡命名规则(0.0.6)
  - 修复了`nginx`配置问题(0.0.7)
  - 修复了`HOME_INDEX`变量的赋值问题(0.0.7)
- 2022.04.13——0.0.5
  - 修复了部分bug
- 2022.04.11——0.0.4
  - 大体完成	
- 2022.04.10——0.0.3-dev
  - 更新了检查点六
- 2022.04.09——0.0.2-dev
  - 更新了检查点三
- 2021.09.28——0.0.1-dev
  - 从Debian 10迁移到Debian 11，采用预配置方式。

## 应用列表

- ansible——自动化运维工具，支持配置管理和应用部署
- atop——高级系统资源监控工具，能详细显示CPU、内存、磁盘等使用情况
- auditd——安全审计守护进程，用于跟踪和记录系统活动
- bmon——带宽监控工具，实时显示流量统计
- borgbackup——高效的备份工具，支持增量备份和加密
- chkrootkit——检测系统是否被 rootkit 入侵的工具
- clamav——开源防病毒软件，用于检测病毒和恶意软件
- collectd——用于收集系统和网络性能指标，并提供监控与告警功能
- curl——数据传输工具，支持HTTP、HTTPS等协议，广泛用于API测试
- docker——容器化平台，用于创建、管理和部署应用容器
- dstat——实时性能监控工具，能显示 CPU、磁盘、网络等信息
- fabric——Python-based工具，用于远程执行命令和自动化任务
- fail2ban——防止暴力破解的安全工具，自动封禁多次登录失败的IP
- firewalld——动态防火墙管理工具，基于iptables，适合动态配置
- gdb——GNU调试器，广泛用于调试C/C++程序
- glances——跨平台系统监控工具，显示各类资源的实时情况
- grep——强大的文本搜索工具，适用于日志分析
- htop——交互式进程查看器，比top更强大，支持彩色显示和进程树
- iftop——实时网络流量监控工具，显示哪些进程占用最多带宽
- inotify-tools——基于inotify的工具集，用于监控文件和目录变化
- iperf——网络带宽测试工具，用于测试TCP、UDP网络性能
- iptables——强大的防火墙工具，灵活控制进出流量
- linux-perf——和内核版本强绑定
- logrotate——自动化日志文件旋转，定期清理和压缩旧日志
- logwatch——日志分析工具，自动生成系统日志报告
- lsof——列出当前系统打开的文件及相关进程，有助于调试和故障排查
- mtr——网络诊断工具，结合ping和traceroute功能，实时显示网络路径信息
- multitail——实时监控多个日志文件，支持彩色高亮和过滤
- netdata——实时系统监控，提供漂亮的Web界面，适合实时监控和报警
- nmap——网络扫描工具，用于发现网络中的设备和服务
- nmon——性能监控工具，支持图形化界面和全面的系统数据收集
- ping——基本的网络连通性测试工具
- puppet——配置管理和自动化工具，广泛用于数据中心和云环境
- restic——快速、安全的备份工具，支持加密和去重
- rkhunter——检测系统是否存在 rootkit 的工具
- rsync——文件同步工具，常用于备份和增量复制
- rsyslog——系统日志服务，用于收集和处理日志
- sar——系统活动报告工具，用于生成历史性能数据报告
- screen——终端复用工具，适用于断开和恢复远程会话
- sed——流编辑器，用于批量编辑日志文件
- ssh——安全的远程Shell工具，用于远程管理Linux系统
- strace——系统调用跟踪工具，调试进程与系统的交互
- sysstat——系统监控工具包，包含iostat、mpstat等
- tar——用于打包和压缩备份文件
- tcpdump——网络抓包工具，用于捕获和分析网络数据包
- silversearcher-ag——快速文本搜索工具（ag，代码搜索利器）
- tmux——终端复用工具，支持多窗口和会话保持，适合长时间运行的任务
- traceroute——网络路径追踪工具，用于检查数据包传输的路径
- valgrind——内存调试工具，用于检测内存泄漏、越界等问题
- wget——文件下载工具，支持HTTP、HTTPS、FTP等协议，适用于脚本化下载

- zsh——zsh

- zsh-autosuggestions——zsh_plugin

- zsh-syntax-highlighting——zsh_plugin

## 备忘录

```
# 无需密码：
【普通用户的用户名】	ALL=(ALL)NOPASSWD:ALL
# 需要密码：
【普通用户的用户名】	ALL=(ALL:ALL)	ALL
```

# 其他脚本——OtherScripts

- Cancel_All_Print_Task.sh——取消所有打印任务
- GNOME_Lock_Screen.sh——GNOME锁屏
