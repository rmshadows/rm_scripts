# systweak/net — 网卡开关、限速、路由与排障

一套基于 **NetworkManager** 的本机网络工具：窗口 / 命令行都能用。  
适合多网卡（有线 + 无线 + USB 共享）时快速断网、只留一块、限速、改主路由。

## 安装

```bash
sudo ./deploy.sh
```

默认就是安装；已装过的文件会自动更新。也可用 `install` / `upgrade`（效果相同）。  
卸掉：`sudo ./deploy.sh uninstall`

装到当前用户的 `~/.local/bin`，并写好限速免密。

依赖：`network-manager`（`nmcli`）。限速还要 `iproute2`（`tc` / `ip`）。

---

## 常用命令（一键）

下面默认命令已在 `PATH`（`~/.local/bin`）。没装时把 `netswitch` 换成本目录的 `./netswitch.sh`。

### 1. 一键断网 / 一键全开

```bash
# 关掉全部有线 + 关闭系统 Wi-Fi（断网）
netswitch --switch all off

# 全部恢复自动连接 / 打开无线
netswitch --switch all on

# 撤销最近一次开关 / 一键断网 / --only
netswitch --undo
```

### 2. 一键限速 / 一键解除

单位默认按**真网速**（下载器那种）：`1mbps` = **1 MB/s**。  
运营商说的「100M 带宽」是 `mbit`（比特），`1 MB/s ≈ 8 Mbit/s`。

```bash
# 所有有线/无线一起限到 1 MB/s
netswitch --limit all 1mbps

# 全部解除限速
netswitch --limit all off

# 只限一块
netswitch --limit eth0 1mbps
netswitch --limit wlan0 500kbps
netswitch --limit eth0 1mbps -y    # 不再问是否确认
netswitch --limit eth0 off

# 查看
netswitch --limit eth0
```

限速用 `tc`，**重启后失效**，不改 NetworkManager 配置。

### 3. 一键只用某块网卡（其它都关）

```bash
# 只用 eth0：其它有线断开；若目标是有线则关 Wi-Fi
netswitch --only eth0

# 只用无线
netswitch --only wlan0

netswitch --undo
```

> 和 `--primary` 不同：`--only` 是**关掉其它网卡**；`--primary` 是其它仍可连着，只改默认路由优先级。

### 4. 设置优先级（每块网卡各自设）

数字**越小越优先**。`netswitch --primary` **只改当前这块**，不会把其它网卡一律打成 900。  
三块以上请分别设，例如 `100` / `200` / `300`。

`routeedit` 选「默认上网」时自动抢第一（其它网卡已配置最小 metric − 1），其它网卡不动；「不修改」则不碰优先级。多块长期排序用 netswitch。

界面显示**配置值**。若 `ip route` 里多出约 `+20000`，是 NM 连通性惩罚，不是写错。

```bash
netswitch --status
sudo netswitch --primary eth0 100      # 只改 eth0
sudo netswitch --primary eth1 200
sudo netswitch --primary wlan0 300
sudo netswitch --factory-reset         # 恢复出厂（限速+优先级+routeedit）
```

窗口标题栏有「恢复出厂」按钮。

---

## 单块网卡

```bash
netswitch --switch eth0 off
netswitch --switch eth0 on
netswitch --switch wlan0 off        # 关的是系统 Wi-Fi 无线电

netswitch --dump                    # 网卡表
netswitch                              # 打开图形窗口（无显示则进终端菜单）
netswitch --tui
```

无线连接：

```bash
netswitch --wifi-list wlan0
NETSWITCH_WIFI_PASSWORD='密码' netswitch --wifi-connect wlan0 'SSID'
```

---

## 其它工具

| 命令 | 作用 |
|------|------|
| `netswitch` | 开关网卡、主网卡、限速、连 Wi-Fi |
| `netaid` | 断网排障（只读，不改配置） |
| `routeedit` | 策略路由：某网段走某网卡；可持久 |
| `hostdns` | 主机名、`/etc/hosts`、网卡 DNS |
| `netcli` | 交互菜单总入口（有线/无线控制与配置） |
| `eth-ctrl` / `wifi-ctrl` | 命令行控制（含限速菜单） |
| `eth-cfg` / `wifi-cfg` | 命令行改 IP / DNS / 配置文件 |

```bash
sudo netswitch
sudo routeedit
netaid --check
netcli
```

---

## 限速单位速查

| 写法 | 含义 |
|------|------|
| `1mbps` / `500kbps` | 真网速：MB/s、KB/s（推荐） |
| `8mbit` / `8mb` / `500kbit` | 带宽口径：Mbit/s、Kbit/s |

窗口里 Limit 默认单位是 **MB/s**。再次打开会读当前限速（本工具记录或内核 `tc`，GUI/CLI 互通）。

---

## 注意

- 通过正在上网的那块网卡 SSH 时，断网 / 改路由可能把自己踢掉；CLI 写操作会再确认。
- `netswitch --undo` 只撤销**最近一次**开关类操作（含 `all` / `--only` / `--primary`），不含限速。
- 限速免密已在 `sudo ./deploy.sh install` 时装好。
- `netswitch --limit 网卡 速率 -y` 可跳过限速确认。
