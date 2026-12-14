# Shorewall 配置包（来自 Debian_GNOME_Init/8/SW_CONF，已去掉 examples）

与同级的 `../setup-shorewall.sh` 一起使用：

```bash
# 拷到目标机（脚本 + 本目录下的 tar，或整个 SW_CONF 文件夹）
sudo bash setup-shorewall.sh           # 部署 + check，不自动启动
sudo bash setup-shorewall.sh --start   # 确认规则后再启动
sudo bash setup-shorewall.sh --undo
```

开发时直接改 `SW_CONF/` 目录，不必再打 tar 包。

每次部署都会把当时的 `/etc/shorewall` 整份复制到 `/etc/shorewall/backups/<时间戳>/`。`--undo` 用这份快照还原。

`SW_CONF/three-nic/` 是另一套配置：互联网热插拔，内网1 走 `192.168.1.0/24`，内网2 走 `10.0.0.0/8` 和示例里的 `59.0.0.0/8`。两台路由器都可以是 `192.168.1.1`。它不会随部署自动启用。选路在 `three-nic/policy-route.sh`，不带 `--apply` 只打印命令。

部署后可用 `/etc/shorewall/setup_rules.sh` 在 `crules/` 规则集间切换（normal / off / gov_only 等）。

**注意**：默认策略偏「外网进站 DROP」；远程 SSH 前请先改 `rules`/`crules`，避免把自己锁在门外。
