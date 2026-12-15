# XFCE 初始化

这个目录里的初始化工具是 `Go-undercover/deploy.sh`。在 `Go-undercover` 里用桌面用户执行：

```bash
sudo ./deploy.sh
```

不要先切到 root 再跑。Windows 外观只在当前桌面是 XFCE 时套用。在 GNOME 或其他桌面里跑部署，不改主题、壁纸和快捷键，并把之前被写进 GNOME 的图标、字体、光标改回去。认不出桌面类型时不还原，避免把没有备份的图标重置成 Adwaita。换到非 XFCE 登录时，`~/.config/autostart/go-undercover-restore.desktop` 会再做一次（`NotShowIn=XFCE`）。开关在 `Go-undercover/config.sh`。已经设成别的命令时保留，不覆盖。再跑一次时，和仓库一致的系统文件、已经是那张壁纸、已经写对的快捷键和 xcape，都跳过。外观锁还在就不再询问，但会把 gsettings 重新对齐到 Windows-10（旧部署认错桌面时会把图标改回 Adwaita，xfconf 却仍是 Windows-10）。仓库里的程序或主题和 `/usr` 里已安装的不一致时，先问要不要更新，回车才替换。`~/.xsession` 与 `~/.dmrc` 的会话不一致时会询问，回车才交给 `fix-xfce4-session.sh` 改成 `startxfce4`。

`ASK_WINDOWS_DESKTOP=1`（默认）时，还没换成 Windows 桌面才会问。直接回车就是换，输入 `n` 保持现在的。外观锁已经在就不再问。设成 `0` 则不询问，改看 `APPLY_THEME`。确认更换后，壁纸写成 `/usr/share/go-undercover/backgrounds/Windows-10.jpg`（仓库里的原图是 `Go-undercover/go-undercover/backgrounds/Windows-10.jpg`）。部署时用 `xrandr` 查这台机器当前接上的屏幕，每块屏幕、每个工作区都写。新版 XFCE 用接口名（如 `DisplayPort-0`、`HDMI-1`、`eDP-1`），旧版用 `monitor0`。两种都写。已经是这张图就不再写。

快捷键写进当前用户的 XFCE。频道除了单独注明的，都是 `xfce4-keyboard-shortcuts`。属性路径用 `xfconf-query -c 频道 -p 属性` 查看。

Win 组合键不要写成窗口管理器动作。这台 XFCE 上，只要还有别的 Win 组合键，窗口管理器就收不到 Win+方向、Win+D。那些键改成下面的应用程序命令。

## 应用程序快捷键

属性都在 `/commands/custom/` 下面。

| 按键 | 作用 | 属性 | 命令 |
| --- | --- | --- | --- |
| Alt+Q | 终端 | `/commands/custom/<Alt>q` | `gnome-terminal` |
| Alt+Shift+Q | XFCE 终端 | `/commands/custom/<Alt><Shift>q` | `xfce4-terminal` |
| Alt+Shift+E | 文件管理器 | `/commands/custom/<Alt><Shift>e` | `nautilus` |
| Alt+Shift+W | 系统监视器 | `/commands/custom/<Alt><Shift>w` | `gnome-system-monitor` |
| Alt+Shift+R | 浏览器 | `/commands/custom/<Alt><Shift>r` | `firefox` |
| Alt+Shift+S | 截图 | `/commands/custom/<Alt><Shift>s` | `flameshot gui`（银河麒麟改为 `kylin-screenshot`） |
| Win+L | 锁屏 | `/commands/custom/<Super>l` | `i3lock-fancy` |
| Win+A | 应用程序查找 | `/commands/custom/<Super>a` | `xfce4-appfinder` |
| Alt+F1 | Whisker 菜单 | `/commands/custom/<Alt>F1` | `xfce4-popup-whiskermenu` |
| Win+D | 显示桌面 | `/commands/custom/<Super>d` | `wmctrl` 切换。当前不是显示桌面就藏起窗口，已经是就恢复 |
| Win+上 | 最大化与原来的大小切换 | `/commands/custom/<Super>Up` | `~/.local/bin/go-undercover-window toggle` |
| Win+下 | 最小化 | `/commands/custom/<Super>Down` | `~/.local/bin/go-undercover-window min` |
| Win+Shift+左 | 左半屏 | `/commands/custom/<Shift><Super>Left` | `~/.local/bin/go-undercover-window left` |
| Win+Shift+右 | 右半屏 | `/commands/custom/<Shift><Super>Right` | `~/.local/bin/go-undercover-window right` |
| Win+Shift+上 | 上半屏 | `/commands/custom/<Shift><Super>Up` | `~/.local/bin/go-undercover-window up` |
| Win+Shift+下 | 下半屏 | `/commands/custom/<Shift><Super>Down` | `~/.local/bin/go-undercover-window down` |

Win+上：当前是最大化就回到原来的大小，不是就最大化。Win+下只最小化。

这些命令的程序是仓库里的 `Go-undercover/window.sh`。部署时复制到 `~/.local/bin/go-undercover-window`。它用 `wmctrl` 改当前窗口，半屏范围用 `wmctrl -d` 里的 `WA:`。

## 单击 Win

Win 本身不写成快捷键。写成快捷键的话，一按下就被菜单占住，Win+D 和按住 Win 拖窗口都会失效。

`xcape` 在松开 Win、按住不到半秒、中间没有别的键时，送出 Alt+F1。Alt+F1 就是上面的 Whisker。

| 项目 | 路径 |
| --- | --- |
| 控制器 | `systweak/xcape.sh`（各桌面都能用，不绑 XFCE） |
| 程序 | `~/.local/bin/systweak-xcape` |
| 命令 | `xcape -t 500 -e 'Super_L=Alt_L\|F1;Super_R=Alt_L\|F1'` |
| 配置 | `~/.config/systweak/xcape.conf` |
| 登录自启动 | `~/.config/autostart/systweak-xcape.desktop`，`OnlyShowIn=XFCE` |
| 部署开关 | `config.sh` 的 `SHORTCUT_WIN`、`SHORTCUT_WIN_RIGHT` |

这份自启动只在 XFCE 执行。GNOME 登录不会启动它，单击 Win 也不会在 GNOME 里送出 Whisker 的键。

开关和改映射在仓库的 `systweak` 目录执行：

```bash
./xcape.sh                         # 看现在开没开、会在哪些桌面启动
./xcape.sh on                      # 打开
./xcape.sh off                     # 关掉
./xcape.sh set map 'Super_L=Alt_L|F1;Super_R=Alt_L|F1'
./xcape.sh set desktops XFCE       # 或 all，或 XFCE,GNOME
./xcape.sh set timeout 500
```

## 工作区

开关是 `config.sh` 的 `WORKSPACES`，数量是 `WORKSPACE_COUNT`（默认 4）。`WORKSPACES=0` 时不改。

| 项目 | 路径 | 值 |
| --- | --- | --- |
| 数量 | `xfwm4` `/general/workspace_count` | `4` |
| Ctrl+Alt+左，上一个 | `/xfwm4/custom/<Primary><Alt>Left` | `left_workspace_key` |
| Ctrl+Alt+右，下一个 | `/xfwm4/custom/<Primary><Alt>Right` | `right_workspace_key` |
| 面板数字 | `xfce4-panel` 插件 `pager`，托盘左边 | `numbering` 开，`miniature-view` 关 |

当前所在的数字是亮的，点另一个数字就切过去。`WORKSPACE_PAGER=0` 时不往面板上加。已经绑了别的命令的切换键会保留。

## Alt+Space

开关是 `config.sh` 的 `RELEASE_ALT_SPACE`，默认开。`0` 则不改。

XFCE 把 Alt+Space 绑成窗口菜单：`/xfwm4/custom/<Alt>space` = `popup_menu_key`。这条会把键抢走，uTools 的呼出就收不到。部署把它写成空字符串，窗口管理器不再占用。删掉这条属性会退回默认，菜单又占回去，所以要留着空值。

窗口菜单改在标题栏上右键。这条键若已经绑成别的命令，部署会保留。uTools 若正在运行，清掉占用后会重新打开一次，让它重新登记 Alt+Space。

## 托盘折叠

开关是 `config.sh` 的 `TRAY_FOLD`，默认开。`0` 则不改。

收进箭头的名字写在 `TRAY_HIDDEN`（状态通知程序）和 `TRAY_HIDDEN_LEGACY`（旧式系统托盘），一行一个。没写的留在外面。名字和右键托盘「状态栏插件 → 属性」里的已知项目一致。`TRAY_HIDE_NEW=1` 时，以后新出现的图标默认也收进箭头。

属性在 `xfce4-panel` 的状态托盘插件上：`hidden-items`、`hidden-legacy-items`、`hide-new-items`。已经和配置一致就跳过。右键属性里改过的，再部署会按 `config.sh` 写回去。

## 按住 Win 拖窗口

频道 `xfwm4`，属性 `/general/easy_click`，值 `Super`。

按住 Win，左键移动窗口，右键缩放。这项跟快捷键总开关无关，`ADD_SHORTCUTS=0` 也会写。开关是 `config.sh` 的 `EASY_CLICK`。

## 不要改的原有项

Ctrl+Alt+D 仍是窗口管理器原来的显示桌面：

`/xfwm4/custom/<Primary><Alt>d` = `show_desktop_key`

小键盘上的 Win+方向是 XFCE 自带的贴边，挂在 `/xfwm4/custom/<Super>KP_Up` 这一类属性上。窗口管理器收不到这些键，按下去不会动。半屏用主键盘的 Win+Shift+方向键。
