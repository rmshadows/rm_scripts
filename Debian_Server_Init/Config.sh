#!/bin/bash
: <<!说明
这里是执行的配置
预设参数（在这里修改预设参数, 谢谢）
注意：如果没有注释，默认0 为否 1 为是。
if [ "$" -eq 1 ];then
    
fi
!说明

## 常用项 ##
# 部署前先看这里。下面检查点不再重复赋值。每项注明出自哪个检查点。

# 出自检查点二。占位账号。不要用 admin/passwd 上公网。
# 部署时若仍是占位：终端询问 1=自动生成 / 2=自己输入，写入 .deploy_credentials。
# 跳过菜单：SET_CREDENTIALS_AUTO=1 或 SET_CREDENTIALS_MANUAL=1；也可先 bash gen_credentials.sh。
SET_USER_NAME="${SET_USER_NAME:-admin}"
SET_USER_PASSWD="${SET_USER_PASSWD:-passwd}"
_CRED_FILE="${DEPLOY_SCRIPT_ROOT:-.}/.deploy_credentials"
if [ -f "$_CRED_FILE" ]; then
    if cred_username_is_weak "$SET_USER_NAME" || cred_password_is_weak "$SET_USER_PASSWD" "$SET_USER_NAME"; then
        # shellcheck disable=SC1090
        source "$_CRED_FILE"
    fi
fi

# 出自检查点五。主域名。localhost 不能签 Let's Encrypt。证书是 ~/cert/<主域名>.pem
# nginx / apache 的站点名 = 主域名 + 下面的 SAN。
SET_SERVER_NAME=localhost
# 出自检查点五。额外域名（SAN），逗号或空格分隔。留空=只有主域名。
# 例: SET_ACME_SAN="www.example.com api.example.com"
SET_ACME_SAN=
# 出自检查点五。账户邮箱：0=用户名@主机名。那个地址收不到信时改成真实邮箱。
SET_ACME_EMAIL=0
# 出自检查点五。~/nginx/res 的用户和密码。启用 443（ssl.conf）之前换掉。
SET_NGINX_RES_USER=default
SET_NGINX_RES_PASSWD=nginxLogin
# 出自检查点三。时区。默认上海。不改系统时区就改用下一行。
SET_TIME_ZONE=/usr/share/zoneinfo/Asia/Shanghai
# SET_TIME_ZONE=0

## debconf 预填 ##
# 具体答案不写在这里，写在清单文件里。用户要加自己的预设，直接改清单。
# 1=读取清单预填；0=完全不预填，apt 保持原来的交互问答。Preset=1
SET_DEBCONF_PRESEED=1
# 清单文件。相对路径相对于本脚本根目录。Preset=debconf.preseed
SET_DEBCONF_PRESEED_FILE="debconf.preseed"
# 清单里没有的题：0=安装时继续弹出询问（默认）；1=用软件包默认值静默，不再询问。Preset=0
SET_DEBCONF_SILENT_DEFAULT=0

## ClamAV 病毒库 ##
# 默认 INDEX 不装 clamav。若你把它加进 INDEX，安装脚本会立刻 freshclam 下病毒库，apt 看起来像卡住。
# 1=部署期间先不下病毒库（默认）；0=安装时立刻下载，可能等很久
SET_CLAMAV_DEFER_UPDATE=1
# 部署结束后是否在后台更新病毒库。1=后台更新（默认）；0=本次完全不下，以后手动 sudo freshclam
SET_CLAMAV_UPDATE_AT_END=1

## 检查点一 ##==
# 是否使用DEB822 Preset=1
SET_DEB822=1
# 使用的APT源 0:跳过 1:清华大学镜像源 2:清华大学Sid镜像源 3:你的源  Preset:3
SET_APT_SOURCE=0
#==== 自定义源请在检查的1文件夹中定义!
# 更新与安装是否不过问 Preset:1
SET_APT_RUN_WITHOUT_ASKING=1
# 是否禁用unattended-upgrades.service 0:不做处理 1:启用 2:禁用  Preset=0
SET_ENABLE_UNATTENDED_UPGRADE=0
# 是否在安装软件前更新整个系统 0:just apt update 1:apt dist-upgrade 2:apt upgrade   Preset:1
SET_APT_UPGRADE=1

## 检查点二 ##==
# Set to 1 will specify a user.User will be created if not exist.If set to 0, continue with root(是否指定某用户进行配置，否的话将以root用户继续)  Preset:1
SET_USER="${SET_USER:-1}"
# 用户名、密码在文件开头「常用项」
# 是否加入sudo组 Preset:1
SET_SUDOER=1
# 是否设置sudo无需密码 Preset:1
SET_SUDOER_NOPASSWD=1
# 是否卸载vim-tiny，安装vim-full Preset:1
SET_VIM_TINY_TO_FULL=1
# 是否替换Bash为Zsh（包括root用户） Preset:1
SET_BASH_TO_ZSH=1
# 是否配置ZSHRC Preset:1
SET_ZSHRC=1
# 是否替换root用户的shell配置文件(如.bashrc)为用户配置文件 Preset:1
SET_REPLACE_ROOT_RC_FILE=1
# 添加/usr/sbin到环境变量 Preset=0
SET_ADD_SBIN_ENV=0
# 是否安装bash-completion Preset=1
SET_BASH_COMPLETION=1
# 是否安装zsh-autosuggestions Preset=1
SET_ZSH_AUTOSUGGESTIONS=1

## 检查点三 ##==
# 设置家目录文件夹(Data for data;Applications for apps;Temp for file transport;Workplace for work;Services for service)
SET_BASE_HOME=1
# 是否自定义一个systemctl服务(customize-autorun) Preset=1
SET_SYSTEMCTL_SERVICE=1
# 配置启用NetworkManager、安装net-tools Preset=1
SET_NETWORK_MANAGER=0
# 配置GRUB网卡默认命名方式 传统的 ethX 名称（例如 eth0, eth1）(注意：启用此选项可能导致SET_WIRED_ALLOW_HOTPLUG失效) Preset=0
SET_GRUB_NETCARD_NAMING=0
# Set hostname(设置HostName) Preset=0
SET_HOST_NAME="${SET_HOST_NAME:-0}"
# Set locales(If you do not need this, just set 0) (设置语言支持，不需要请设置为0) Preset="en_US.UTF-8 UTF-8"
# 只预填不够。locales 重新配置会按 /etc/locale.gen 未注释行覆盖选择。
SET_LOCALES="en_US.UTF-8 UTF-8
zh_CN.UTF-8 UTF-8
"
# 1=部署时真正生成上面的 locale，并写入系统默认语言（默认）
# 0=不改语言
SET_APPLY_LOCALE=1
# 默认语言。服务器登录环境用这个。预填也是 en_US.UTF-8
SET_SYSTEM_LOCALE="en_US.UTF-8"
# 时区在文件开头「常用项」SET_TIME_ZONE
# Set tty1 auto-login (设置TTY1自动登录) Preset=1
SET_TTY_AUTOLOGIN=1

## 检查点四 ##==
# 从APT源安装常用软件
# 是否从APT源安装常用软件 Preset=1
SET_APT_INSTALL=1
: <<注释
有几个预选的安装列表供参考:
0.自定义（空，建议用 3）
1.轻量运维（默认）
2.INDEX 1 + 运维增强（fail2ban / restic / ansible 等）
3.自定义（空，自己在 4/cfg.sh 填）
Preset=1
注释
SET_APT_INSTALL_LIST_INDEX=1
# 警告：Debian 12中 pip install可能破坏系统稳定性！谨慎使用
# 安装Python3 Preset=1
SET_PYTHON3_INSTALL=1
# 配置Python3源为清华大学镜像 Preset=0
SET_PYTHON3_MIRROR=0
# 配置Python3全局虚拟环境（Debian12中无法直接使用pip了） Preset=1
SET_PYTHON3_VENV=1
# 安装配置git Preset=1
SET_INSTALL_GIT=1
# Git用户名、邮箱地址 默认$CURRENT_USER & $CURRENT_USER@$HOST
SET_GIT_USER=0
SET_GIT_EMAIL=0
# 安装配置ssh Preset=1
SET_INSTALL_OPENSSH=1
# SSH开机是否自启 Preset=1
SET_ENABLE_SSH=1
# 部署一开始就写 SSH 空闲保活（云 NAT/防火墙常掐无流量连接）。reload 不踢当前会话。Preset=1
SET_SSH_KEEPALIVE=1
SET_SSH_CLIENT_ALIVE_INTERVAL=60
SET_SSH_CLIENT_ALIVE_COUNT_MAX=3
# 安装配置npm Preset=0
SET_INSTALL_NPM=0
# 是否安装Nodejs(注意：nodejs来源于apt仓库！) Preset=0
SET_INSTALL_NODEJS=0
# 是否安装CNPM Preset=0
SET_INSTALL_CNPM=0
# 是否安装Hexo Preset=0
SET_INSTALL_HEXO=0

#### 下列软件安装时间较长，故放在最后安装
# 是否安装docker-ce
SET_INSTALL_DOCKER_CE=0
# 是否彻底清除后重装 Docker（1=删除镜像/容器数据再装；0=保留已有数据）Preset=0
SET_DOCKER_PURGE_REINSTALL=0
# Manage Docker as a non-root user?
SET_DOCKER_NON_ROOT=0
# 设置Docker-ce仓库来源 0:官方 1:清华大学镜像仓库 Preset：1
SET_DOCKER_CE_REPO=0
# 是否设置Docker-ce开机自启动(注意，0为禁用，1为启用) Preset=0
SET_ENABLE_DOCKER_CE=0

## 检查点五 ##==
# Install http server(安装HTTP服务) [0:No 1:nginx 2:apache2] Preset=1
SET_INSTALL_HTTP_SERVER=1
# 设置网站根目录 Preset=0 0指的是默认~/nginx(或者apache2)/ 其他请指定
SET_HTTP_SERVER_ROOT=0
# Enable http server (允许开机自启) Preset=1
SET_ENABLE_HTTP_SERVICE=1
# 启用站点：0=不动 1=只开 acme.conf（80，默认） 2=再开 ssl.conf（443，证书未签好会起不来）
SET_ENABLE_SITE=1
# 主域名、SAN、~/nginx/res 账号在文件开头「常用项」
# If APACHE Deny access /usr/share (配置禁止访问/usr/share目录) Preset=0
SET_APACHE_DENY_USR_SHARE=0
# 是否安装PHP（包括php fpm） Preset=1
SET_INSTALL_PHP=1
# 是否指定PHP运行端口 Preset=0
SET_PHP_FPM_PORT=0
# 是否设置php fpm开机自启,默认禁用 Preset=0
SET_PHP_FPM_ENABLE=1
# 是否安装CertBot? 启用LetsEncrypt的ＳＳＬ证书（只安装，需手动激活） Preset=0
SET_INSTALL_CERTBOT=0
# 是否安装 acme.sh（可与 Certbot 并存，一般二选一） Preset=1
SET_INSTALL_ACME_SH=1
# 安装后是否自动签发（需 SET_SERVER_NAME 为已解析到本机的真域名，且 80 已通）。失败不中断部署。Preset=1
SET_ACME_ISSUE=1
# acme.sh 安装目录：0=默认 $HOME_INDEX/.acme.sh ；其它填绝对路径（如 /usr/local/acme.sh）
SET_ACME_HOME=0
# acme.sh 自己的证书目录：0=跟安装目录走。这不是 nginx 读的目录。
# nginx / apache 用的是部署副本：~/cert/<主域名>.pem 与 .key（acme-deploy-cert 负责拷贝）。
SET_ACME_CERT_HOME=0
# 账户邮箱在文件开头「常用项」SET_ACME_EMAIL
# 默认 CA：0=不改(acme.sh 当前默认多为 ZeroSSL) 1:letsencrypt 2:zerossl  Preset=1
SET_ACME_DEFAULT_CA=1

## 检查点六 ##
# 配置SSH Key Preset=1
SET_CONFIG_SSH_KEY=1
# 是否生成新的SSH Key 0:新的密钥 1:从文件夹导入现有密钥 2:从文本导入现有密钥 Preset=0
SET_SSH_KEY_SOURCE=0
# 新生成的、或者导入文本生成的SSH密钥名称 Preset=id_rsa
SET_SSH_KEY_NAME=id_rsa
# 新生成的SSH密钥密码 Preset=""
SET_NEW_SSH_KEY_PASSWD=""
# 新密钥的备注 默认："A New SSH Key Generate for "$CURRENT_USER"@"$HOSTNAME" By Debian_Deploy_Script" Preset=0 （0就是默认备注！）
SET_SSH_KEY_COMMENT=0
# 存放已存在的SSH密钥文件夹名称(SET_SSH_KEY_SOURCE=1时有效) 1:从文件夹导入
SET_EXISTED_SSH_KEY_SRC=SSH_KEY
# SSH 密钥文本 (SET_SSH_KEY_SOURCE=2时有效)2:从文本导入
# 私钥
SET_SSH_KEY_PRIVATE_TEXT=""
# 公钥
SET_SSH_KEY_PUBLIC_TEXT=""
# 是否安装并启用 fail2ban SSH 爆破防护（保留密码登录，靠封禁 IP 防爆破）Preset=1
SET_FAIL2BAN_SSH=1
# fail2ban 参数：findtime 内失败 maxretry 次则封禁 bantime（支持 120m/1w 写法）
# 120分钟内
SET_FAIL2BAN_FINDTIME=120m
# 5次失败
SET_FAIL2BAN_MAXRETRY=5
# ban一周
SET_FAIL2BAN_BANTIME=2w
# 是否配置 Shorewall（只拷配置+模板，不自动启用）。事后 sudo sw-rules。Preset=1
SET_SHOREWALL_SETTING=1
# 若检测到 UFW 已启用，按本脚本将启用的服务预先放行端口（不安装、不 enable UFW）。Preset=1
SET_UFW_SYNC=1

###
# 是否禁用第三方软件仓库更新（检查点一之后新增的 sources.list.d 挪到 backup）。Preset=1
SET_DISABLE_THIRD_PARTY_REPO=1
# 是否启用 os-prober -> 自Debian 12 开始，GRUB检测其他系统的 os-prober 被禁用了。0:不处理 1:启用 2:禁用 Preset=0
SET_ENABLE_GRUB_OS_PROBER=0
# 最后一步 设置用户目录所属 Preset=1
SET_USER_HOME=1

## 部署续跑 ##
# 失败后续跑时跳过已完成步骤 Preset:1
SET_DEPLOY_RESUME=1
# 设为1则清除进度、从头运行 Preset:0
SET_DEPLOY_RESET=0
# 续跑时跳过「是否开始」确认（首次仍必须输入 y） Preset:1
SET_DEPLOY_SKIP_CONFIRM=1
# 全文终端录像（script -f）。默认 0：直接用真实终端，debconf/pager 可交互。需要完整日志再设 1
SET_DEPLOY_FULL_LOG=0
# CI / 非交互冒烟：跳过首次 y 确认，apt 用 noninteractive，账号默认自动生成。真机不要开。可用环境变量覆盖。
SET_DEPLOY_CI="${SET_DEPLOY_CI:-0}"

############################################################################
#### 默认变量赋值（用户名改完后会再跑一遍 config_resolve_identity）
# 记住「还是默认 0」的项，改用户名后才能重新推导
: "${_CFG_GIT_USER_RAW:=$SET_GIT_USER}"
: "${_CFG_GIT_EMAIL_RAW:=$SET_GIT_EMAIL}"
: "${_CFG_SSH_KEY_COMMENT_RAW:=$SET_SSH_KEY_COMMENT}"
: "${_CFG_ACME_HOME_RAW:=$SET_ACME_HOME}"
: "${_CFG_ACME_EMAIL_RAW:=$SET_ACME_EMAIL}"
: "${_CFG_HTTP_ROOT_RAW:=$SET_HTTP_SERVER_ROOT}"

config_resolve_identity() {
    CURRENT_USER="${USER:-root}"
    HOME_INDEX="${HOME:-/root}"
    if [ "${SET_USER:-0}" -eq 1 ]; then
        CURRENT_USER="$SET_USER_NAME"
        HOME_INDEX="/home/$SET_USER_NAME"
    else
        CURRENT_USER=root
        HOME_INDEX="/root"
    fi

    if [ "$SET_HOST_NAME" == 0 ]; then
        if [ "$HOSTNAME" == "" ]; then
            HOSTNAME="$HOST"
        fi
    else
        HOSTNAME="$SET_HOST_NAME"
    fi

    if [ "$_CFG_GIT_USER_RAW" = "0" ]; then
        SET_GIT_USER=$CURRENT_USER
    fi
    if [ "$_CFG_GIT_EMAIL_RAW" = "0" ]; then
        SET_GIT_EMAIL=$CURRENT_USER@$HOSTNAME
    fi
    if [ "$_CFG_SSH_KEY_COMMENT_RAW" = "0" ]; then
        SET_SSH_KEY_COMMENT="A New SSH Key Generate for "$CURRENT_USER"@"$HOSTNAME" By Debian_Deploy_Script"
    fi
    if [ "$_CFG_ACME_HOME_RAW" = "0" ]; then
        SET_ACME_HOME="$HOME_INDEX/.acme.sh"
    fi
    if [ "$_CFG_ACME_EMAIL_RAW" = "0" ]; then
        SET_ACME_EMAIL="$CURRENT_USER@$HOSTNAME"
    fi
    if declare -F deploy_acme_refresh_names >/dev/null 2>&1; then
        deploy_acme_refresh_names
    else
        SET_ACME_SERVER_NAMES="${SET_SERVER_NAME:-localhost}"
    fi

    if [ "$_CFG_HTTP_ROOT_RAW" = "0" ]; then
        if [ "$SET_INSTALL_HTTP_SERVER" -eq 1 ]; then
            SET_HTTP_SERVER_ROOT="/home/$CURRENT_USER/nginx"
        elif [ "$SET_INSTALL_HTTP_SERVER" -eq 2 ]; then
            SET_HTTP_SERVER_ROOT="/home/$CURRENT_USER/apache2"
        else
            SET_HTTP_SERVER_ROOT="/home/HTML"
        fi
    fi
}

config_resolve_identity
