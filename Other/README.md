# README

1. alternatives_manager.sh——交互式 alternatives（查看/添加/改优先级/按序号删除与切换）。选组名时 Tab 补全

1b. env_manager.sh——像 Windows 那样改环境变量（用户/系统、增减、PATH 排序），bash 与 zsh 均生效。系统变量需 sudo，新开终端后生效

2. check_pkgs_in_apt.sh——检查仓库中有无某软件包（虚拟软件包检测不出）

3. checkZerotier.sh —— 检查 Zerotier 状态

4. clamav_watchdog.sh——自动使用 ClamAV 扫描新文件，发现病毒则移动至 quarantine 隔离目录。

5. clean_trace.sh —— 清理足迹

6. apt/collect_binary_with_deps.sh——收集可执行文件及其依赖库，打包成便于迁移和离线运行的目录

6b. apt/apt_temp_mirror.sh——临时切换 apt 镜像（自动识别 Debian/Ubuntu，不写死版本代号；tuna/ustc/官方等），自动备份可 restore

7. create_self-signed-cert.sh —— 生成 SSL 证书 示例：`./create_self-signed-cert.sh --ssl-domain=www.meet.nyj --ssl-trusted-ip=192.168.1.93 --ssl-size=2048 --ssl-date=3650`

8. delete_empty_dirs.sh —— 删除空文件夹

9. ~~Docker-WeChat.sh —— 安装 Docker 微信（不再维护）~~

10. download_deb_with_deps.sh —— 下载离线安装包

11. downloadAptPackage.sh —— 下载 APT 包及其依赖

12. fix_long_filenames.sh —— 修复 NTFS 长文件名

13. generateSSLCert.sh —— 生成自签名 SSL 证书（仅 Key+PEM）

14. insert_hosts.sh —— 在 Host 添加某个主机解析

15. interactive-time-sync.sh——同步时间

16. kill_typora_license —— 关闭Typora未激活的弹窗

17. monitor_and_kill.sh —— 每隔一段时间杀死某进程

18. monitorFileAccess.sh —— 监视文件访问（很难用）

19. ssd_smart_check.sh —— 固态硬盘 smart 数据

20. trace_file_access.sh —— 监视程序启动过程（不好用）

21. watchDirectoryChange.sh —— 监视目录文件更改

22. KVM_Manager/ —— **已移到** `systweak/KVM_Manager/`。用 Bash + virsh 管理 KVM；`sudo ./deploy.sh` 安装后用 `sudo kvm-manager` / `kvm-guide`。见该目录 README

23. 命令行网络工具已移到 `systweak/net/cli/`。日常运行那里的 `./net.sh`（安装后是 `netcli`）。主机名和马上生效的 DNS 用 `systweak/net/hostdns.sh`。

24. rgsearch.sh —— 基于 ripgrep 的搜索：正文 / 文件名（高亮匹配段），可选 Word/Excel 正文（-w/-x/-W）。见 `./rgsearch.sh -h`

25. VHD/ —— 在 Linux 上打开 Windows VHD，包括 BitLocker。把脚本放到 VHD 同一目录后 `sudo ./vhd.sh`，会列出旁边的 `.vhd`。见该目录 README

