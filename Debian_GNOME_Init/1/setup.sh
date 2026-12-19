#!/bin/bash
: <<检查点一
询问是否将当前用户加入sudo组, 是否sudo免密码（如果已经是sudoer且免密码则跳过）。
临时成为免密sudoer(必选)。
添加用户到sudo组。
设置用户sudo免密码。
默认源安装apt-transport-https ca-certificates wget gnupg2 gnupg lsb-release
更新源、更新系统。
配置unattended-upgrades
检查点一
prompt -i "——————————  检查点一  ——————————"
source "cfg.sh"

# 如果没有在sudo组,添加用户到sudo组
# 不是sudoer，要设置sudoer的
if [ "$IS_SUDOER" -eq 0 ] && [ "$SET_SUDOER" -eq 1 ]; then
    prompt -x "添加用户 $CURRENT_USER 到sudo组。"
    sudo usermod -a -G sudo "$CURRENT_USER"
    IS_SUDOER=1
fi

# 如果已经是sudoer，但没有免密码，先设置免密码
# 是sudoer的，但没有免密码的，要设置免密码的
if [ "$IS_SUDOER" -eq 1 ] && [ "$IS_SUDO_NOPASSWD" -eq 0 ] && [ "$SET_SUDOER_NOPASSWD" -eq 1 ]; then
    prompt -x "设置用户 $CURRENT_USER sudo免密码"
    TEMPORARILY_SUDOER_STRING="$CURRENT_USER ALL=(ALL)NOPASSWD:ALL"
    # 直接添加到 /etc/sudoers 
    doAsRoot "echo '$TEMPORARILY_SUDOER_STRING' >> /etc/sudoers"
    # 检查状态
    if [ "$?" -ne 0 ]; then
        prompt -e "sudo免密码似乎配置失败了"
        quitThis
    else
        cancelTempSudoer
        TEMPORARILY_SUDOER=0
    fi
fi

# 预安装
prompt -x "安装部分先决软件包"
doApt update
# 确保https源可用
doApt install apt-transport-https
doApt install ca-certificates
# 确保查询功能可用
doApt install gawk
# 保证后面Vbox密钥添加
doApt install wget
doApt install gnupg2
doApt install gnupg
doApt install lsb-release

if [ "$SET_DEB822" -eq 1 ]; then
    backupFile "/etc/apt/sources.list"
    # modernize-sources 默认会询问 Rewrite sources? [Y/n]，脚本需非交互
    prompt -x "将 sources.list 转为 DEB822（apt modernize-sources -y）"
    if [ "$SET_APT_RUN_WITHOUT_ASKING" -eq 1 ]; then
        sudo apt modernize-sources -y
    else
        sudo apt modernize-sources
    fi
    # 只换源时才清空 sources.list。SET_APT_SOURCE=0 只转 DEB822，不清空。
    if [ "$SET_APT_SOURCE" -eq 0 ]; then
        prompt -m "SET_APT_SOURCE=0：只做 DEB822 转换，不换镜像、不清空 sources.list"
    else
        sudo tee /etc/apt/sources.list </dev/null
    fi
    # 添加清华大学 Debian 13 镜像源
    if [ "$SET_APT_SOURCE" -eq 1 ]; then
        prompt -x "添加清华大学 Debian 13 镜像源"
        sudo echo "Types: deb
URIs: https://mirrors.tuna.tsinghua.edu.cn/debian
Suites: trixie trixie-updates trixie-backports
Components: main contrib non-free non-free-firmware
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg

# 默认注释了源码镜像以提高 apt update 速度，如有需要可自行取消注释
# Types: deb-src
# URIs: https://mirrors.tuna.tsinghua.edu.cn/debian
# Suites: trixie trixie-updates trixie-backports
# Components: main contrib non-free non-free-firmware
# Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg

# 以下安全更新软件源包含了官方源与镜像站配置，如有需要可自行修改注释切换
Types: deb
URIs: https://mirrors.tuna.tsinghua.edu.cn/debian-security
Suites: trixie-security
Components: main contrib non-free non-free-firmware
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg

# Types: deb-src
# URIs: https://mirrors.tuna.tsinghua.edu.cn/debian-security
# Suites: trixie-security
# Components: main contrib non-free non-free-firmware
# Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg" | sudo tee /etc/apt/sources.list.d/debian.sources
    # 添加清华大学Debian sid 镜像源
    elif [ "$SET_APT_SOURCE" -eq 2 ]; then
        prompt -x "添加清华大学 Debian sid 镜像源"
        sudo echo "Types: deb
URIs: https://mirrors.tuna.tsinghua.edu.cn/debian
Suites: sid
Components: main contrib non-free non-free-firmware
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg

# 默认注释了源码镜像以提高 apt update 速度，如有需要可自行取消注释
# Types: deb-src
# URIs: https://mirrors.tuna.tsinghua.edu.cn/debian
# Suites: sid
# Components: main contrib non-free non-free-firmware
# Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg" | sudo tee /etc/apt/sources.list.d/debian.sources
    elif [ "$SET_APT_SOURCE" -eq 3 ]; then
        prompt -x "添加你自己的源"
        sudo echo "$SET_YOUR_APT_SOURCE" | sudo tee /etc/apt/sources.list.d/debian.sources
    fi
else
    # 添加清华大学 Debian 13 镜像源
    if [ "$SET_APT_SOURCE" -eq 1 ]; then
        backupFile "/etc/apt/sources.list"
        prompt -x "添加清华大学 Debian 13 镜像源"
        sudo echo "# 默认注释了源码镜像以提高 apt update 速度，如有需要可自行取消注释
deb https://mirrors.tuna.tsinghua.edu.cn/debian/ trixie main contrib non-free non-free-firmware
# deb-src https://mirrors.tuna.tsinghua.edu.cn/debian/ trixie main contrib non-free non-free-firmware

deb https://mirrors.tuna.tsinghua.edu.cn/debian/ trixie-updates main contrib non-free non-free-firmware
# deb-src https://mirrors.tuna.tsinghua.edu.cn/debian/ trixie-updates main contrib non-free non-free-firmware

deb https://mirrors.tuna.tsinghua.edu.cn/debian/ trixie-backports main contrib non-free non-free-firmware
# deb-src https://mirrors.tuna.tsinghua.edu.cn/debian/ trixie-backports main contrib non-free non-free-firmware

# 以下安全更新软件源包含了官方源与镜像站配置，如有需要可自行修改注释切换
deb https://mirrors.tuna.tsinghua.edu.cn/debian-security trixie-security main contrib non-free non-free-firmware
# deb-src https://mirrors.tuna.tsinghua.edu.cn/debian-security trixie-security main contrib non-free non-free-firmware" | sudo tee /etc/apt/sources.list
    # 添加清华大学Debian sid 镜像源
    elif [ "$SET_APT_SOURCE" -eq 2 ]; then
        backupFile "/etc/apt/sources.list"
        prompt -x "添加清华大学 Debian sid 镜像源"
        sudo echo "# 默认注释了源码镜像以提高 apt update 速度，如有需要可自行取消注释
deb https://mirrors.tuna.tsinghua.edu.cn/debian/ sid main contrib non-free
# deb-src https://mirrors.tuna.tsinghua.edu.cn/debian/ sid main contrib non-free" | sudo tee /etc/apt/sources.list
    elif [ "$SET_APT_SOURCE" -eq 3 ]; then
        backupFile "/etc/apt/sources.list"
        prompt -x "添加你自己的源"
        sudo echo "$SET_YOUR_APT_SOURCE" | sudo tee /etc/apt/sources.list
    fi
fi
deploy_apt_snapshot_keep

# 检测当前自动更新状态(临时函数)
check_unattended_status() {
    if systemctl list-unit-files | grep -q "unattended-upgrades.service"; then
        # 旧版本 (Debian 10/11 常见)
        if systemctl is-enabled unattended-upgrades.service >/dev/null 2>&1; then
            echo "unattended-upgrades.service 已启用"
        else
            echo "unattended-upgrades.service 已禁用"
        fi
    else
        # 新版本 (Debian 12/13 使用 apt-daily) Declare and assign separately to avoid masking return values.shellcheckSC2155
        local daily_enabled=$(systemctl is-enabled apt-daily.timer 2>/dev/null)
        local upgrade_enabled=$(systemctl is-enabled apt-daily-upgrade.timer 2>/dev/null)
        if [ "$daily_enabled" = "enabled" ] || [ "$upgrade_enabled" = "enabled" ]; then
            echo "APT 自动更新 (apt-daily/upgrade) 已启用"
        else
            echo "APT 自动更新 (apt-daily/upgrade) 已禁用"
        fi
    fi
}

# 配置 unattended-upgrades / APT 自动更新
if [ "$SET_ENABLE_UNATTENDED_UPGRADE" -eq 0 ]; then
    prompt -m "保持原有 unattended-upgrades/apt-daily 状态"
    check_unattended_status
elif [ "$SET_ENABLE_UNATTENDED_UPGRADE" -eq 1 ]; then
    prompt -x "启用自动更新 (unattended-upgrades 或 apt-daily)"
    if systemctl list-unit-files | grep -q "unattended-upgrades.service"; then
        sudo systemctl enable --now unattended-upgrades.service
    else
        sudo systemctl enable --now apt-daily.timer apt-daily-upgrade.timer
    fi
elif [ "$SET_ENABLE_UNATTENDED_UPGRADE" -eq 2 ]; then
    prompt -x "禁用自动更新 (unattended-upgrades 或 apt-daily)"
    if systemctl list-unit-files | grep -q "unattended-upgrades.service"; then
        sudo systemctl disable --now unattended-upgrades.service
    else
        sudo systemctl disable --now apt-daily.timer apt-daily-upgrade.timer
        # sudo systemctl mask apt-daily.service apt-daily-upgrade.service
    fi
fi

# 更新系统。先精简语言包，避免 full-upgrade 解压几十个 libreoffice-help / l10n
if [ "$SET_APT_UPGRADE" -eq 0 ]; then
    prompt -x "仅更新仓库索引"
    doApt update
    deploy_trim_l10n
elif [ "$SET_APT_UPGRADE" -eq 1 ]; then
    prompt -x "更新整个系统中"
    doApt update
    deploy_trim_l10n
    doApt full-upgrade
elif [ "$SET_APT_UPGRADE" -eq 2 ]; then
    prompt -x "仅更新软件"
    doApt update
    deploy_trim_l10n
    doApt upgrade
fi

# 检查APT状态
if [ "$?" -ne 0 ]; then
    prompt -e "APT配置似乎失败了(比如需要手动解锁、网络连接失败，更新失败等)，请手动检查下APT运行状态。"
    quitThis
fi

# 第二次更新系统(作为确认)
if [ "$SET_APT_UPGRADE" -eq 0 ]; then
    prompt -x "仅更新仓库索引"
    doApt update
elif [ "$SET_APT_UPGRADE" -eq 1 ]; then
    prompt -x "更新整个系统中"
    doApt update && doApt full-upgrade
elif [ "$SET_APT_UPGRADE" -eq 2 ]; then
    prompt -x "仅更新软件"
    doApt update && doApt upgrade
fi
# 后面装软件前再扫一次，pin 仍在
deploy_trim_l10n

# 检查APT状态
if [ "$?" -ne 0 ]; then
    prompt -e "第二次更新失败，请手动检查下APT运行状态。"
    quitThis
fi
