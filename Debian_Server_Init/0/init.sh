#!/bin/bash
:<<!说明
此脚本获取sudo
!说明

:<<!预先检查
确认运行
!预先检查

### 部署前警告 + 必须确认（续跑才跳过 y/N）
# 直接跑也会走到这里。没现成账号时，确认后选择自动生成或自己输入。
deploy_print_preflight
deploy_confirm_start $'\e[1;31m 已阅读以上警告？输入 y 开始部署（将改系统）。直接回车取消 [y/N]\e[0m'

# 第一次 apt 之前预填 debconf，主流程升级/装包不再中途弹窗
if ! deploy_preseed_debconf; then
	prompt -e "debconf 预填失败"
	exit 1
fi

# 预填挡不住 locales 重新配置：config 会按 locale.gen 把选择改回去。
# 这里直接生成并写入语言，后面升级再配置 locales 时选择还在。
deploy_apply_locale

# 若 INDEX 里有 clamav，先拦住 freshclam，避免 apt 停在病毒库下载
deploy_clamav_defer_begin

# 先于 apt/建用户：防止部署中途 SSH 空闲被云防火墙踢掉
deploy_apply_ssh_keepalive
# UFW 若已启用：先放行 SSH / 即将启用的 80、443，再装 nginx，避免服务起来却进不来
deploy_ufw_sync_ports

# 有 .deploy_credentials 或强账号就用；否则询问 1=自动生成 / 2=自己输入。
force_change_default_credentials

t_pkg="acl"
if ! command -v setfacl &>/dev/null; then
    echo -e "\033[31m$t_pkg not found! Installing $t_pkg...\033[0m" # 输出红色提示
    sudo apt update && sudo apt install -y $t_pkg                   # 更新包列表并安装
    if [ $? -ne 0 ]; then
        echo -e "\033[31mFailed to install $t_pkg. Please check your package manager.\033[0m"
        exit 1
    fi
else
    echo -e "\033[32m$t_pkg is already installed.\033[0m" # 输出绿色提示
fi
