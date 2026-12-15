# deploy.sh 和 uninstall.sh 都会读这个文件。改数字即可，1 做，0 跳过。
# 在 Go-undercover 目录里，用桌面用户执行：sudo ./deploy.sh
# 不要直接切到 root 再跑。面板目录菜单的主目录写成这个用户的家目录。

# 安装缺少的软件包。已经装好的会跳过。
INSTALL_PACKAGES=1

# 主题和图标拷到 /usr/share，给所有用户共用。
# 个人面板、壁纸、快捷键写到执行 sudo 的那个用户的家目录。
# 再跑部署时，和仓库一致就跳过。不一致会询问，回车才更新到 /usr。
# 还没装过会直接写入。另外这些旧损坏也算不一致：面板备份不认 .tar.bz、
# 壁纸路径仍是 kali-undercover、目录菜单主目录仍是 /root。
# 设为 1 则不再询问，直接覆盖 /usr 里的主题文件。
FORCE_FILES=0

# 部署时询问要不要换成 Windows 桌面。
# 1 = 询问，直接回车就是换。0 = 不询问，按下面的 APPLY_THEME 决定。
ASK_WINDOWS_DESKTOP=1

# 不询问时，是否套用 Windows 外观。
# 已经套用过、后来又手动关掉的，不询问时不会再次打开。
APPLY_THEME=1

# 不切换主题，只改正当前用户会话里的这几项：任务栏自动隐藏、
# 目录菜单主目录改成这个用户的家目录、壁纸路径仍指向 kali-undercover。
FIX_PANEL=1

# 卸载时是否连软件包一起删。只影响下面 EXTRA_PACKAGES，不会卸载 xfce4。
REMOVE_PACKAGES=0

PACKAGES="xfce4 xfce4-whiskermenu-plugin xfce4-pulseaudio-plugin xfce4-power-manager-plugins xfce4-notifyd python3-gi libnotify-bin fonts-liberation rsync i3lock-fancy flameshot xcape wmctrl"
# 卸载时 REMOVE_PACKAGES=1 才删这些。
EXTRA_PACKAGES="i3lock-fancy flameshot xcape"

# 快捷键总开关。0 = 一条都不动。
# 每条再单独开关。命令在这台机器上不存在时，这一条会跳过。
# 已经设成别的命令时保留，不覆盖。指向 /home/ryan 的会改正。
# 截图键：非麒麟用 flameshot；银河麒麟只用 kylin-screenshot（带横杠，无则 apt 安装，不回退）。
# 锁屏以前写的是 i3lock，再部署会改成 i3lock-fancy。
ADD_SHORTCUTS=1

SHORTCUT_TERMINAL=1
SHORTCUT_TERMINAL_KEY='<Alt>q'
SHORTCUT_TERMINAL_CMD='gnome-terminal'

SHORTCUT_TERMINAL2=1
SHORTCUT_TERMINAL2_KEY='<Alt><Shift>q'
SHORTCUT_TERMINAL2_CMD='xfce4-terminal'

SHORTCUT_FILES=1
SHORTCUT_FILES_KEY='<Alt><Shift>e'
SHORTCUT_FILES_CMD='nautilus'

SHORTCUT_MONITOR=1
SHORTCUT_MONITOR_KEY='<Alt><Shift>w'
SHORTCUT_MONITOR_CMD='gnome-system-monitor'

SHORTCUT_BROWSER=1
SHORTCUT_BROWSER_KEY='<Alt><Shift>r'
SHORTCUT_BROWSER_CMD='firefox'

# 银河麒麟不看这一行，部署时固定写成 kylin-screenshot（没有就 apt 装）。
SHORTCUT_SHOT=1
SHORTCUT_SHOT_KEY='<Alt><Shift>s'
SHORTCUT_SHOT_CMD='flameshot gui'

SHORTCUT_LOCK=1
SHORTCUT_LOCK_KEY='<Super>l'
SHORTCUT_LOCK_CMD='i3lock-fancy'

SHORTCUT_FINDER=1
SHORTCUT_FINDER_KEY='<Super>a'
SHORTCUT_FINDER_CMD='xfce4-appfinder'

SHORTCUT_MENU=1
SHORTCUT_MENU_KEY='<Alt>F1'
SHORTCUT_MENU_CMD='xfce4-popup-whiskermenu'

# Win+D 显示桌面。
# 窗口管理器的 show_desktop_key 在这台 XFCE 上收不到 Win+D，按下去窗口还在。
# Ctrl+Alt+D 那条能把窗口藏起来。Win+D 改成应用程序快捷键，用 wmctrl 做同样的切换。
# 路径：xfce4-keyboard-shortcuts /commands/custom/<Super>d
SHORTCUT_DESKTOP=1
SHORTCUT_DESKTOP_KEY='<Super>d'

# Win+上：最大化与原来的大小切换。Win+下：最小化。
# 路径：/commands/custom/<Super>Up 与 /commands/custom/<Super>Down
SHORTCUT_MAX=1
SHORTCUT_MAX_KEY='<Super>Up'
SHORTCUT_MIN=1
SHORTCUT_MIN_KEY='<Super>Down'

# 窗口位置：Win+Shift+方向键。上半、下半、左半、右半。
# 路径：/commands/custom/<Shift><Super>Up 等。
SHORTCUT_PLACE=1
SHORTCUT_PLACE_UP='<Shift><Super>Up'
SHORTCUT_PLACE_DOWN='<Shift><Super>Down'
SHORTCUT_PLACE_LEFT='<Shift><Super>Left'
SHORTCUT_PLACE_RIGHT='<Shift><Super>Right'

# 单击 Win 打开 Whisker，交给 xcape。不要把 Super 本身写成快捷键。
# 写成快捷键的话，Win 一按下就被菜单占住，Win+D 和按住 Win 拖窗口都会失效。
# xcape 只在松开 Win、按住不到半秒、且中间没有别的键时，才送出菜单键。
# 按住再按 D，或按住去拖窗口（一般都会超过半秒），都不会弹出 Whisker。
# Super 上如果留着 xfdesktop --menu，按下会先弹出桌面右键菜单。
# 菜单键本身仍是 SHORTCUT_MENU。右边的 Win 看 SHORTCUT_WIN_RIGHT。
SHORTCUT_WIN=1
SHORTCUT_WIN_RIGHT=1

# 工作区。0 = 不改数量、切换键和面板指示。
# 数量默认 4。Ctrl+Alt+左 / 右 切到上一个、下一个。
# 这两条是窗口管理器动作，不写进应用程序快捷键。
# 面板在系统托盘左边放工作区切换器，用数字标出当前是第几个。WORKSPACE_PAGER=0 则不加。
WORKSPACES=1
WORKSPACE_COUNT=4
WORKSPACE_PREV_KEY='<Primary><Alt>Left'
WORKSPACE_NEXT_KEY='<Primary><Alt>Right'
WORKSPACE_PAGER=1

# Alt+Space。XFCE 默认把它交给窗口菜单（popup_menu_key），uTools 的呼出键就收不到。
# 1 = 清掉窗口管理器对这条键的占用。已经是空的就跳过。0 = 不改。
# 窗口菜单改到标题栏上右键。正在运行的 uTools 会在清掉之后重新打开一次，好重新登记这个键。
RELEASE_ALT_SPACE=1

# 按住 Win，用鼠标控制窗口（xfwm4 easy_click）。
# 左键拖动移动，右键拖动缩放。和上面的快捷键无关，ADD_SHORTCUTS=0 也会写。
# 可选：Alt、Super、Hyper、off
#   Super  按住 Win 拖窗口。和单击打开 Whisker、Win+D 显示桌面一起用。
#   Alt    XFCE 原来的键。
#   Hyper  一般键盘上没有这个键。
#   off    不改这项。
EASY_CLICK=Super

# 托盘折叠。0 = 不改。1 = 按下面两份名单把图标收进箭头，点箭头再展开。
# 名字和右键托盘「状态栏插件 → 属性」里的已知项目一致。一行一个。
# 状态通知程序写 TRAY_HIDDEN，旧式系统托盘写 TRAY_HIDDEN_LEGACY。
# 没写进去的留在外面。已经和这两份名单一致就跳过。改完再跑 sudo ./deploy.sh。
# 右键属性里改过的，再部署会按这里写回去。
TRAY_FOLD=1
# 新出现的图标。1 = 默认收进箭头。0 = 默认留在外面。只在 TRAY_FOLD=1 时写。
TRAY_HIDE_NEW=1
TRAY_HIDDEN=(
	chrome_status_icon_1
	flameshot
	Cursor_status_icon_1
	Fcitx
	CopyQ_copyq
)
TRAY_HIDDEN_LEGACY=(
	'fcitx5 tray window'
)
