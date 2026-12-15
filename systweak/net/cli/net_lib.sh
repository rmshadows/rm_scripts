#!/usr/bin/env bash
# 命令行网卡工具的公共函数：由 net.sh / eth-ctrl.sh / eth-cfg.sh / wifi-ctrl.sh / wifi-cfg.sh source。
# 仅支持 NetworkManager（nm），不直接运行。
#
# 约定：
#   - 只读操作不需要 root；写操作统一走 net_run_root（非 root 自动 sudo）
#   - 任何写操作执行前必须 net_preview + net_confirm（默认否）
#   - 通过被操作网卡 SSH 在线时，net_ssh_guard 强制二次确认（不接受 -y 跳过）

##################################### 基础输出 #####################################

net_info() { printf '%s\n' "$*"; }
net_ok()   { printf '✔ %s\n' "$*"; }
net_warn() { printf '⚠ 警告: %s\n' "$*" >&2; }
net_err()  { printf '✘ 错误: %s\n' "$*" >&2; }

net_section() { printf '\n── %s ────────────────────────────\n' "$*"; }
net_hr() { printf '%s\n' "------------------------------------------------------------"; }

net_pause() {
	if tty -s; then
		local _x=""
		read -r -p "回车继续… " _x </dev/tty || true
	fi
}

##################################### 环境检查 #####################################

net_require_nm() {
	if ! command -v nmcli >/dev/null 2>&1; then
		net_err "未找到 nmcli，请先安装 network-manager（apt install network-manager）"
		exit 1
	fi
	local r
	r=$(nmcli -t -f RUNNING general 2>/dev/null) || {
		net_err "无法与 NetworkManager 通信，确认服务已安装"
		exit 1
	}
	if [ "$r" != "running" ]; then
		net_err "NetworkManager 当前未运行：sudo systemctl start NetworkManager"
		exit 1
	fi
	return 0
}

# 免密 sudo 是否可用（deploy 的 sudoers 放行了 tc/ip，不一定放行 true）。
net_sudo_n_ok() {
	command -v sudo >/dev/null 2>&1 || return 1
	sudo -n /sbin/tc -V >/dev/null 2>&1 && return 0
	sudo -n /usr/sbin/tc -V >/dev/null 2>&1 && return 0
	sudo -n true >/dev/null 2>&1
}

# 以 root 执行。先试免密 sudo -n，避免每次弹密码；不行再交互 sudo。
net_run_root() {
	if [ "$(id -u)" -eq 0 ]; then
		"$@"
	elif net_sudo_n_ok; then
		sudo -n "$@"
	else
		sudo "$@"
	fi
}

##################################### TTY / 输入 ###################################

net_require_tty() {
	if ! tty -s; then
		net_err "当前不是交互终端，请改用命令参数（-h 查看用法），或在终端中运行"
		exit 1
	fi
}

# net_ask <提示> [默认值]  -> 答案存入全局 NET_ASK
NET_ASK=""
net_ask() {
	local prompt="$1" def="${2:-}" ans=""
	if [ -n "$def" ]; then
		printf '%s [%s]: ' "$prompt" "$def" >&2
	else
		printf '%s: ' "$prompt" >&2
	fi
	read -r ans </dev/tty || true
	NET_ASK="${ans:-$def}"
}

# net_ask_secret <提示> [再次确认提示] -> NET_ASK
net_ask_secret() {
	local prompt="$1" confirm="${2:-}" a="" b=""
	while true; do
		printf '%s: ' "$prompt" >&2
		read -r -s a </dev/tty || true
		printf '\n' >&2
		if [ -z "$a" ]; then
			net_warn "密码不能为空"
			continue
		fi
		if [ -n "$confirm" ]; then
			printf '%s: ' "$confirm" >&2
			read -r -s b </dev/tty || true
			printf '\n' >&2
			if [ "$a" != "$b" ]; then
				net_warn "两次输入不一致，重新输入"
				continue
			fi
		fi
		NET_ASK="$a"
		return 0
	done
}

# net_ask_yes <提示> [默认 y|n] -> 返回 0=yes 1=no
net_ask_yes() {
	local prompt="$1" def="${2:-n}" hint ans
	if [ "$def" = "y" ]; then hint="[Y/n]"; else hint="[y/N]"; fi
	printf '%s %s: ' "$prompt" "$hint" >&2
	read -r ans </dev/tty || true
	ans="${ans:-$def}"
	case "$ans" in
		y|Y|yes|YES) return 0 ;;
		*) return 1 ;;
	esac
}

# 通用确认，默认否。-y 时（NET_ASSUME_YES=1）直接通过
net_confirm() {
	local prompt="${1:-确认执行以上操作?}"
	if [ "${NET_ASSUME_YES:-0}" = "1" ]; then
		net_warn "已通过 -y 跳过确认：$prompt"
		return 0
	fi
	net_require_tty
	local ans
	printf '%s [y/N]: ' "$prompt" >&2
	read -r ans </dev/tty || true
	case "$ans" in
		y|Y|yes|YES) return 0 ;;
		*) net_info "已取消"; return 1 ;;
	esac
}

# 强制确认：要求原样输入指定字符串，-y 不能跳过
net_force_confirm() {
	local expect="$1" prompt="${2:-}" ans
	net_require_tty
	printf '%s\n' "$prompt" >&2
	printf '如确认，请输入 %s 后回车（其它输入取消）: ' "$expect" >&2
	read -r ans </dev/tty || true
	[ "$ans" = "$expect" ]
}

##################################### 校验 #########################################

net_is_int() {
	case "${1:-}" in
		''|*[!0-9-]*) return 1 ;;
		*) return 0 ;;
	esac
}

# 正规 IPv4 校验（0-255 四段）
net_valid_ip4() {
	local ip="${1:-}" o
	IFS='.' read -ra o <<<"$ip"
	[ "${#o[@]}" -eq 4 ] || return 1
	for o in "${o[@]}"; do
		case "$o" in ''|*[!0-9]*) return 1 ;; esac
		{ [ "$o" -ge 0 ] && [ "$o" -le 255 ]; } 2>/dev/null || return 1
	done
	return 0
}

# CIDR（192.168.1.10/24）校验
net_valid_cidr() {
	local v="${1:-}" ip pfx
	ip="${v%/*}"; pfx="${v#*/}"
	[ "$ip" != "$v" ] || return 1
	case "$pfx" in ''|*[!0-9]*) return 1 ;; esac
	{ [ "$pfx" -ge 1 ] && [ "$pfx" -le 32 ]; } 2>/dev/null || return 1
	net_valid_ip4 "$ip"
}

net_ip2int() {
	local o
	IFS='.' read -ra o <<<"$1"
	echo $(( (o[0]<<24) + (o[1]<<16) + (o[2]<<8) + o[3] ))
}

# 网关与地址不在同一 IPv4 网段时告警
net_warn_cross_subnet() {
	local cidr="${1:-}" gw="${2:-}"
	[ -n "$gw" ] || return 0
	net_valid_cidr "$cidr" && net_valid_ip4 "$gw" || return 0
	local ip pfx a m n1 n2
	ip="${cidr%/*}"; pfx="${cidr#*/}"
	a=$(net_ip2int "$ip"); m=$(( (0xFFFFFFFF << (32 - pfx)) & 0xFFFFFFFF ))
	n2=$(net_ip2int "$gw")
	n1=$(( a & m )); n2=$(( n2 & m ))
	if [ "$n1" -ne "$n2" ]; then
		net_warn "网关 $gw 与地址 $cidr 不在同一网段，确认是否正确？"
	fi
}

# 归一化 DNS 列表（逗号/空格/中文逗号分隔）-> 逗号
net_norm_dns() {
	local raw="$*"
	raw="${raw//，/,}"
	raw=$(printf '%s' "$raw" | tr ' ' ',')
	printf '%s' "$raw" | sed 's/,\+/,/g; s/^,//; s/,$//'
}

# DNS 列表逐项校验（仅 IPv4），非法项输出到 stderr 并返回 1
net_valid_dns_list() {
	local list="${1:-}" d bad=""
	IFS=',' read -ra list_arr <<<"$list"
	for d in "${list_arr[@]}"; do
		net_valid_ip4 "$d" || bad="$bad $d"
	done
	if [ -n "$bad" ]; then
		net_err "不是合法 IPv4 DNS：$bad"
		return 1
	fi
	return 0
}

# 网卡活动连接的 UUID（无则空）
net_active_uuid() {
	local con
	con=$(net_active_con "$1") || return 1
	[ -n "$con" ] || return 0
	nmcli -g connection.uuid con show "$con" 2>/dev/null
}

# 判断某连接是否正在某 kind 网卡上活动，输出该网卡名
net_active_dev_of() {
	local name="$1" kind="$2" dev state con
	while IFS=$'\t' read -r dev state con; do
		[ "$con" = "$name" ] && { printf '%s' "$dev"; return 0; }
	done < <(net_dev_rows "$kind")
	return 0
}

# 优先级范围校验（NM connection.autoconnect-priority 为 int32）
net_valid_priority() {
	local p="${1:-}"
	net_is_int "$p" || return 1
	[ "$p" -ge -999 ] && [ "$p" -le 999 ]
}

##################################### nmcli 转义/字段 ##############################

# nmcli -t 输出中 \: 和 \\ 为转义，还原
net_unesc() {
	sed -e 's/\\\\/\x01/g' -e 's/\\:/:/g' -e 's/\\ / /g' -e 's/\x01/\\/g'
}

# net_terse_tsv：把 nmcli -t 的 ':' 分隔行按转义规则还原，输出 TAB 分隔字段。
# nmcli terse 转义：\: -> ':'，\\ -> '\'，\  -> 空格；只有“未转义的 ':'”才是字段分隔符。
# 不能直接 awk -F: —— BSSID（A8\:C9\:..）里被转义的冒号也会被切开，
# 会把 BSSID 首段错算进 SSID（实测会把 LHNYNCJ 显示成 LHNYNCJ:04\）。
net_terse_tsv() {
	awk '
		{
			n = 0; f[0] = ""
			line = $0
			for (i = 1; i <= length(line); i++) {
				c = substr(line, i, 1)
				if (c == "\\" && i < length(line)) {
					nx = substr(line, i + 1, 1)
					if      (nx == ":")  { f[n] = f[n] ":";  i++ }
					else if (nx == "\\") { f[n] = f[n] "\\"; i++ }
					else if (nx == " ")  { f[n] = f[n] " ";  i++ }
					else                  f[n] = f[n] c
				} else if (c == ":") {
					n++; f[n] = ""
				} else {
					f[n] = f[n] c
				}
			}
			for (j = 0; j <= n; j++)
				printf "%s%s", f[j], (j < n ? "\t" : "\n")
		}'
}

# net_con_val <name|uuid> <nmcli 字段> （多行/多值统一逗号连接）
net_con_val() {
	nmcli -g "$2" con show "$1" 2>/dev/null | sed 's/ | /,/g' | tr '\n' ',' | sed 's/,$//'
}

# 连接类型对应的 NM TYPE
net_nmtype() {
	case "$1" in
		ethernet) echo "802-3-ethernet" ;;
		wifi)     echo "802-11-wireless" ;;
		*) return 1 ;;
	esac
}

# 网卡行（TSV）：dev<TAB>state<TAB>active-con（无连接时第三列为空）
net_dev_rows() {
	local kind="$1" k
	[ "$kind" = wifi ] && k=wifi || k=ethernet
	nmcli -t -f DEVICE,TYPE,STATE,CONNECTION dev status 2>/dev/null \
		| net_terse_tsv \
		| awk -F'\t' -v k="$k" '$2==k { print $1"\t"$3"\t"$4 }'
}

# 配置文件行（TSV，已还原转义）：name<TAB>uuid<TAB>type<TAB>device
net_con_rows() {
	local kind="$1" t
	t=$(net_nmtype "$kind") || return 1
	nmcli -t -f NAME,UUID,TYPE,DEVICE con show 2>/dev/null \
		| net_terse_tsv \
		| awk -F'\t' -v t="$t" '$3==t'
}

# 所有 wifi 配置文件中已保存的 SSID（每行一个，输出原始字节）
# 注意：nmcli 1.22 的 `con show` 列表不接受 -g 802-11-wireless.ssid，
# 必须拿到 UUID 后逐配置查询。
net_wifi_saved_ssids() {
	local name uuid type dev
	while IFS=$'\t' read -r name uuid type dev; do
		nmcli -g 802-11-wireless.ssid con show "$uuid" 2>/dev/null
	done < <(net_con_rows wifi)
}

# SSID 是否已保存（按字节精确比较，兼容含冒号/反斜杠/非 UTF-8 字节的 SSID）
net_wifi_is_saved() {
	local ssid="$1" s
	[ -n "$ssid" ] || return 1
	while IFS= read -r s; do
		[ "$s" = "$ssid" ] && return 0
	done < <(net_wifi_saved_ssids)
	return 1
}

# 选择网卡。$1=kind  $2=用户给定（可空） -> 输出网卡名
net_pick_device() {
	local kind="$1" given="${2:-}" line dev state con
	if [ -n "$given" ]; then
		while IFS=$'\t' read -r dev state con; do
			if [ "$dev" = "$given" ]; then echo "$dev"; return 0; fi
		done < <(net_dev_rows "$kind")
		net_err "未找到 $kind 网卡：$given"
		return 1
	fi
	mapfile -t _NET_DEVS < <(net_dev_rows "$kind")
	if [ "${#_NET_DEVS[@]}" -eq 0 ]; then
		net_err "系统中没有被 NetworkManager 识别的 $kind 网卡"
		return 1
	fi
	if [ "${#_NET_DEVS[@]}" -eq 1 ]; then
		printf '%s' "${_NET_DEVS[0]%%$'\t'*}"
		return 0
	fi
	net_require_tty
	local i=1
	# 候选列表必须走 stderr：本函数结果经 $(...) 捕获，打印到 stdout 会被吞掉
	net_section "选择网卡" >&2
	for line in "${_NET_DEVS[@]}"; do
		IFS=$'\t' read -r dev state con <<<"$line"
		printf '  %d) %-18s 状态:%-12s %s\n' "$i" "$dev" "$state" "${con:+（$con）}" >&2
		i=$((i+1))
	done
	local sel
	printf '请输入序号: ' >&2
	read -r sel </dev/tty || true
	case "$sel" in
		''|*[!0-9]*) net_err "无效序号"; return 1 ;;
	esac
	if [ "$sel" -ge 1 ] && [ "$sel" -le "${#_NET_DEVS[@]}" ]; then
		printf '%s' "${_NET_DEVS[$((sel-1))]%%$'\t'*}"
	else
		net_err "序号超出范围"; return 1
	fi
}

# 网卡当前活动的连接名（无则输出空）
net_active_con() {
	local c
	c=$(nmcli -g GENERAL.CONNECTION dev show "$1" 2>/dev/null)
	[ "$c" != "/" ] && printf '%s' "$c"
}

# 选择配置文件。$1=kind $2=name|uuid（可空）$3=限定网卡（可空）
# 输出：uuid<TAB>name
net_pick_profile() {
	local kind="$1" given="${2:-}" onlydev="${3:-}" line name uuid type dev
	local -a rows=()
	while IFS=$'\t' read -r name uuid type dev; do
		[ -n "$onlydev" ] && [ "$dev" != "$onlydev" ] && continue
		rows+=("$uuid"$'\t'"$name"$'\t'"$dev")
	done < <(net_con_rows "$kind")

	if [ "${#rows[@]}" -eq 0 ]; then
		net_err "没有找到 $kind 配置文件"
		return 1
	fi

	if [ -n "$given" ]; then
		local -a hits=()
		for line in "${rows[@]}"; do
			IFS=$'\t' read -r uuid name dev <<<"$line"
			if [ "$given" = "$uuid" ] || [ "$given" = "$name" ]; then
				hits+=("$line")
			fi
		done
		if [ "${#hits[@]}" -eq 1 ]; then
			IFS=$'\t' read -r uuid name dev <<<"${hits[0]}"
			printf '%s\t%s\n' "$uuid" "$name"
			return 0
		fi
		if [ "${#hits[@]}" -eq 0 ]; then
			# 形如 UUID 却没匹配上时直接报错，绝不回退到第一条配置
			if [[ "$given" =~ ^[0-9a-fA-F-]{36}$ ]]; then
				net_err "未找到 UUID：$given"
				return 1
			fi
			net_err "未找到配置文件：$given（可用 list 查看）"
			return 1
		fi
		rows=("${hits[@]}")
	fi

	if [ "${#rows[@]}" -eq 1 ]; then
		IFS=$'\t' read -r uuid name dev <<<"${rows[0]}"
		printf '%s\t%s\n' "$uuid" "$name"
		return 0
	fi

	net_require_tty
	# 候选列表必须走 stderr：本函数结果经 $(...) 捕获，打印到 stdout
	# 会混进返回值，read 只取首行导致 uuid/name 全空（删除时报“未知连接 ""”）
	net_section "选择配置文件（同名时以 UUID 区分）" >&2
	local i=1 active
	for line in "${rows[@]}"; do
		IFS=$'\t' read -r uuid name dev <<<"$line"
		active=""
		[ -n "$dev" ] && [ "$(net_active_con "$dev" 2>/dev/null)" = "$name" ] && active=" ◄ 在用"
		printf '  %d) %-28s %s%s\n' "$i" "$name" "${dev:+[$dev] }" "$active" >&2
		printf '     UUID: %s\n' "$uuid" >&2
		i=$((i+1))
	done
	local sel
	printf '请输入序号: ' >&2
	read -r sel </dev/tty || true
	case "$sel" in ''|*[!0-9]*) net_err "无效序号"; return 1 ;; esac
	if [ "$sel" -ge 1 ] && [ "$sel" -le "${#rows[@]}" ]; then
		IFS=$'\t' read -r uuid name dev <<<"${rows[$((sel-1))]}"
		printf '%s\t%s\n' "$uuid" "$name"
	else
		net_err "序号超出范围"; return 1
	fi
}

##################################### 预览 / SSH 保护 ##############################

# net_preview <标题> ；随后读取三列：每行 "标签|当前|目标"（stdin）
net_preview() {
	local title="$1" label cur new
	net_hr
	printf '即将修改：%s\n' "$title"
	net_hr
	while IFS='|' read -r label cur new; do
		[ -z "$label" ] && continue
		printf '  %s\n' "$label"
		printf '      当前: %s\n' "${cur:-（空）}"
		printf '      改为: %s\n' "${new:-（空）}"
	done
	net_hr
}

# SSH 会话中，若被操作网卡正是到本机的路由出口，强制确认
net_ssh_guard() {
	local dev="$1" cip edev
	[ -n "${SSH_CONNECTION:-}" ] || return 0
	cip=${SSH_CONNECTION%% *}
	edev=$(ip -o route get "$cip" 2>/dev/null | sed -n 's/.* dev \([A-Za-z0-9_.:-]*\).*/\1/p' | head -1)
	if [ "$edev" = "$dev" ]; then
		net_warn "你正通过 SSH 使用网卡 $dev 操作（客户端 $cip）！"
		net_warn "配置错误会导致 SSH 断开且无法远程恢复！"
		net_force_confirm "$dev" "必须输入网卡名 $dev 才能继续" || {
			net_info "已取消"; exit 1
		}
	fi
}

##################################### 应用配置 #####################################

# reapply 不掉线生效，失败回退为 con up
net_reapply() {
	local dev="$1" uuid="$2" errf
	errf=$(mktemp)
	if net_run_root nmcli -w 12 dev reapply "$dev" 2>"$errf"; then
		rm -f "$errf"
		return 0
	fi
	net_warn "即时生效失败：$(tr '\n' ' ' <"$errf")"
	rm -f "$errf"
	net_info "配置已经写入。网卡没有断开。可以等下一次连接，或自己选「重新连接」。"
	return 1
}

# 修改 IPv4 配置并应用
# 参数：uuid dev mode(dhcp|manual) [cidr] [gw] [dns] [ignore-auto-dns: yes|no|<保持>]
net_apply_ipv4() {
	local uuid="$1" dev="$2" mode="$3" cidr="${4:-}" gw="${5:-}" dns="${6:-}" ignore="${7:-keep}"
	local cur_method cur_addr cur_gw cur_dns cur_ignore
	cur_method=$(net_con_val "$uuid" ipv4.method)
	cur_addr=$(net_con_val "$uuid" ipv4.addresses)
	cur_gw=$(net_con_val "$uuid" ipv4.gateway)
	cur_dns=$(net_con_val "$uuid" ipv4.dns)
	cur_ignore=$(net_con_val "$uuid" ipv4.ignore-auto-dns)

	local -a modargs=()
	{
		echo "IPv4 方式|$cur_method|$([ "$mode" = manual ] && echo 手动/static || echo 自动/DHCP)"
		if [ "$mode" = manual ]; then
			echo "IP 地址|$cur_addr|$cidr"
			echo "网关|$cur_gw|$gw"
			echo "DNS|$cur_dns|$dns"
			[ "$ignore" != keep ] && echo "忽略自动下发 DNS|$cur_ignore|$ignore"
		else
			local dns_show
			case "$dns" in
				__CLEAR__) dns_show="（清除手动 DNS）" ;;
				'') dns_show="（保持不变）" ;;
				*) dns_show="$dns" ;;
			esac
			echo "DNS|$cur_dns|$dns_show"
		fi
	} | net_preview "网卡 ${dev:-（未激活）} 的 IPv4 配置（连接 $(net_con_val "$uuid" connection.id)）"

	[ -n "$dev" ] && net_ssh_guard "$dev"
	net_confirm || return 1

	# nmcli 的 IPv4 方法取值是 auto/manual（dhcp 是我们对用户的说法）
	local nm="auto"; [ "$mode" = manual ] && nm="manual"
	modargs+=(ipv4.method "$nm")
	if [ "$mode" = manual ]; then
		# 注意：nmcli 1.46+ 不再把 addresses 里逗号后的项当网关，网关必须单独给
		modargs+=(ipv4.addresses "$cidr")
		if [ -n "$gw" ]; then
			modargs+=(ipv4.gateway "$gw")
		else
			modargs+=(ipv4.gateway "")
		fi
		if [ -n "$dns" ]; then
			modargs+=(ipv4.dns "$dns")
			[ "$ignore" != keep ] && modargs+=(ipv4.ignore-auto-dns "$ignore")
		fi
	else
		modargs+=(ipv4.addresses "" ipv4.gateway "")
		if [ "$dns" = "__CLEAR__" ]; then
			modargs+=(ipv4.dns "")
		elif [ -n "$dns" ]; then
			modargs+=(ipv4.dns "$dns")
		fi
	fi

	net_run_root nmcli con mod "$uuid" "${modargs[@]}" || { net_err "配置写入失败"; return 1; }
	if [ -n "$dev" ]; then net_reapply "$dev" "$uuid"; else net_ok "已保存，该连接下次激活时生效"; fi
}

# 仅改 DNS（不动 IP 获取方式）
net_apply_dns() {
	local uuid="$1" dev="$2" dns="$3" ignore="${4:-keep}"
	local cur_dns cur_ignore
	cur_dns=$(net_con_val "$uuid" ipv4.dns)
	cur_ignore=$(net_con_val "$uuid" ipv4.ignore-auto-dns)
	{
		echo "DNS|$cur_dns|$dns"
		[ "$ignore" != keep ] && echo "忽略自动下发 DNS|$cur_ignore|$ignore"
	} | net_preview "网卡 ${dev:-（未激活）} 的 DNS（连接 $(net_con_val "$uuid" connection.id)）"
	[ -n "$dev" ] && net_ssh_guard "$dev"
	net_confirm || return 1
	local -a modargs=(ipv4.dns "$dns")
	[ "$ignore" != keep ] && modargs+=(ipv4.ignore-auto-dns "$ignore")
	net_run_root nmcli con mod "$uuid" "${modargs[@]}" || { net_err "配置写入失败"; return 1; }
	if [ -n "$dev" ]; then net_reapply "$dev" "$uuid"; else net_ok "已保存，该连接下次激活时生效"; fi
}

# 自动连接开关
net_apply_autoconnect() {
	local uuid="$1" dev="$2" onoff="$3"
	local cur
	cur=$(net_con_val "$uuid" connection.autoconnect)
	echo "自动连接|$cur|$onoff" | net_preview "连接 $(net_con_val "$uuid" connection.id)"
	[ -n "$dev" ] && net_ssh_guard "$dev"
	net_confirm || return 1
	net_run_root nmcli con mod "$uuid" connection.autoconnect "$onoff" && net_ok "已保存"
}

# 自动连接优先级
net_apply_priority() {
	local uuid="$1" pri="$2"
	local cur
	cur=$(net_con_val "$uuid" connection.autoconnect-priority)
	echo "自动连接优先级|$cur|$pri（数值越大越优先）" \
		| net_preview "连接 $(net_con_val "$uuid" connection.id)"
	net_confirm "确认修改优先级？" || return 1
	net_run_root nmcli con mod "$uuid" connection.autoconnect-priority "$pri"
}

# 删除连接（忘记网络）。若该连接正在某网卡上活动先断开
net_apply_delete() {
	local uuid="$1" active_dev="${2:-}"
	local name ts bssid="" pri auto
	name=$(net_con_val "$uuid" connection.id)
	ts=$(net_con_val "$uuid" connection.timestamp)
	pri=$(net_con_val "$uuid" connection.autoconnect-priority)
	auto=$(net_con_val "$uuid" connection.autoconnect)
	bssid=$(net_con_val "$uuid" 802-11-wireless.bssid)
	net_hr
	printf '即将删除连接配置文件：%s\n' "$name"
	printf '  UUID      : %s\n' "$uuid"
	[ -n "$bssid" ] && printf '  指定 BSSID: %s\n' "$bssid"
	printf '  自动连接  : %s   优先级: %s\n' "$auto" "$pri"
	if [ "${ts:-0}" != "0" ] && [ -n "$ts" ]; then
		printf '  最近使用  : %s\n' "$(date -d "@$ts" '+%Y-%m-%d %H:%M' 2>/dev/null || echo "$ts")"
	fi
	net_hr
	if [ -n "$active_dev" ]; then
		net_warn "该连接正在网卡 $active_dev 上使用，删除会立即断网"
		net_ssh_guard "$active_dev"
	fi
	net_confirm "确认删除「$name」？删除后需重新配置才能再次连接" || return 1
	if [ -n "$active_dev" ]; then
		net_run_root nmcli dev disconnect "$active_dev" >/dev/null 2>&1 || true
	fi
	net_run_root nmcli con delete uuid "$uuid"
}

##################################### WiFi 扫描 ####################################

# 扫描并打印表格；结果存入全局数组 _NET_SCAN（每行 ssid<TAB>security<TAB>bssid）
# 参数：dev [--no-rescan]
_NET_SCAN=()
net_wifi_scan() {
	local dev="$1" do_rescan=1
	[ "${2:-}" = "--no-rescan" ] && do_rescan=0
	_NET_SCAN=()

	if [ "$(nmcli -t -f WIFI general 2>/dev/null)" != "enabled" ]; then
		net_err "WiFi 无线电关闭中，无法扫描（nmcli radio wifi on 开启）"
		return 1
	fi
	if [ $do_rescan -eq 1 ]; then
		net_info "正在扫描（$dev）…"
		if ! out=$(net_run_root nmcli -w 10 dev wifi rescan ifname "$dev" 2>&1); then
			# 刚扫过会被限流，直接使用缓存列表即可
			net_warn "触发重新扫描失败，使用最近一次扫描结果（${out//$'\n'/ }）"
		fi
	fi

	# 已保存 SSID 集合
	local -A saved=()
	local s
	while IFS= read -r s; do [ -n "$s" ] && saved["$s"]=1; done \
		< <(net_wifi_saved_ssids)

	local raw
	raw=$(nmcli -t -f SSID,BSSID,MODE,CHAN,FREQ,SIGNAL,SECURITY,IN-USE \
		dev wifi list ifname "$dev" 2>&1) || {
		net_err "获取扫描列表失败：${raw//$'\n'/ }"
		return 1
	}

	# 字段顺序：ssid bssid mode chan freq signal security inuse（8 列）
	local i=0 ssid bssid mode chan freq signal security inuse band mark
	net_hr
	printf '%-3s %-2s %-26s %-5s %-4s %-7s %-16s %s\n' \
		"#" "" "SSID" "信号" "信道" "频段" "加密" "标记"
	while IFS= read -r raw; do
		[ -z "$raw" ] && continue
		# terse 行里 BSSID 的冒号是转义的（A8\:C9..），必须走转义感知解析，
		# 否则 BSSID 首段会被切进 SSID（显示成 SSID:04\ 这种假名字）。
		# 不能用 IFS=$'\t' read：tab 是空白型 IFS，隐藏网络的空 SSID、
		# 开放网络的空 SECURITY 会被折叠导致整行错位；mapfile -d 保留空字段。
		local _f
		mapfile -t -d $'\t' _f < <(printf '%s' "$raw" | net_terse_tsv)
		# mapfile -d $'\t' 的 -t 只剥 tab 分隔符，最后一个字段会保留行尾换行，
		# 导致 inuse="*\n" != "*" → ◄ 在用 标记丢失
		_f=("${_f[@]%$'\n'}")
		ssid=${_f[0]}; bssid=${_f[1]}; mode=${_f[2]}; chan=${_f[3]}
		freq=${_f[4]}; signal=${_f[5]}; security=${_f[6]}; inuse=${_f[7]}
		i=$((i+1))
		# IN-USE 未在用时是一个空格，归一化为空
		[ "$inuse" = "*" ] || inuse=""
		mark=""
		[ -n "$inuse" ] && mark="◄ 在用"
		if [ -z "$ssid" ]; then
			ssid="（隐藏网络）"
		elif [ -n "${saved[$ssid]:-}" ]; then
			mark="$mark 已保存"
		fi
		# FREQ 形如 "2437 MHz"，只留数字，否则 5G 会因整数比较失败错判成 2.4G
		freq=${freq//[!0-9]/}
		if [ "${freq:-0}" -ge 6000 ] 2>/dev/null; then band="6G";
		elif [ "${freq:-0}" -ge 5000 ] 2>/dev/null; then band="5G";
		else band="2.4G"; fi
		printf '%-3d %-2s %-26s %-5s %-4s %-7s %-16s %s\n' \
			"$i" "$inuse" "${ssid:0:26}" "$signal%" "$chan" "$band" "${security:-开放}" "$mark"
		_NET_SCAN+=("${ssid}"$'\t'"${security}"$'\t'"${bssid}")
	done <<<"$raw"
	net_hr
	net_info "共 ${#_NET_SCAN[@]} 个网络"
}

##################################### 限速（tc，重启后失效） #######################

# 状态目录：系统共享，GUI/CLI/root 都能读到同一份；旧的用户 runtime 目录仅作回退。
NET_LIMIT_DIR_SHARED="/run/systweak-net-limit"
NET_LIMIT_DIR_USER="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/systweak-net-limit"
NET_LIMIT_DIR="$NET_LIMIT_DIR_SHARED"

net_tc_bin() {
	if command -v tc >/dev/null 2>&1; then
		command -v tc
	elif [ -x /sbin/tc ]; then
		printf '%s' /sbin/tc
	elif [ -x /usr/sbin/tc ]; then
		printf '%s' /usr/sbin/tc
	else
		return 1
	fi
}

net_require_tc() {
	if ! net_tc_bin >/dev/null; then
		net_err "未找到 tc（iproute2）。安装：sudo apt install iproute2"
		return 1
	fi
	return 0
}

# ifb 名最长 15。前面加 i，避免和原网卡名冲突。
net_limit_ifb_name() {
	printf '%.15s' "i$1"
}

# 把用户写的速率变成 tc 用的字符串，以及换算成 kbit 整数（算 burst）。
# 支持：1mbps / 500kbps（字节每秒，真网速，如下载速度）
#       8mbit / 8mb / 500kbit / 500kb（比特每秒，运营商带宽）
# 结果：NET_RATE_TC（如 1mbps）、NET_RATE_KBIT（整数）、NET_RATE_HUMAN
NET_RATE_TC=""; NET_RATE_KBIT=0; NET_RATE_HUMAN=""
net_parse_rate() {
	local raw="${1:-}" num unit
	NET_RATE_TC=""; NET_RATE_KBIT=0; NET_RATE_HUMAN=""
	raw=$(printf '%s' "$raw" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')
	[ -n "$raw" ] || return 1
	case "$raw" in
		*[!0-9.kmbitps]*) return 1 ;;
	esac
	if ! [[ "$raw" =~ ^([0-9]+(\.[0-9]+)?)([a-z]+)$ ]]; then
		return 1
	fi
	num="${BASH_REMATCH[1]}"
	unit="${BASH_REMATCH[3]}"
	case "$unit" in
		kb|k|kbit)
			NET_RATE_TC="${num}kbit"
			NET_RATE_KBIT=$(awk -v n="$num" 'BEGIN{printf "%d", n+0.5}')
			NET_RATE_HUMAN="${num} Kbit/s（带宽）"
			;;
		mb|m|mbit)
			NET_RATE_TC="${num}mbit"
			NET_RATE_KBIT=$(awk -v n="$num" 'BEGIN{printf "%d", n*1000+0.5}')
			NET_RATE_HUMAN="${num} Mbit/s（带宽）"
			;;
		kbps)
			NET_RATE_TC="${num}kbps"
			NET_RATE_KBIT=$(awk -v n="$num" 'BEGIN{printf "%d", n*8+0.5}')
			NET_RATE_HUMAN="${num} KB/s（真网速）"
			;;
		mbps)
			NET_RATE_TC="${num}mbps"
			NET_RATE_KBIT=$(awk -v n="$num" 'BEGIN{printf "%d", n*8000+0.5}')
			NET_RATE_HUMAN="${num} MB/s（真网速）"
			;;
		*) return 1 ;;
	esac
	[ "$NET_RATE_KBIT" -ge 1 ] 2>/dev/null || return 1
	return 0
}

net_limit_burst() {
	local kbit="$1" b
	b=$((kbit / 8))
	[ "$b" -lt 32 ] && b=32
	[ "$b" -gt 2048 ] && b=2048
	printf '%skbit' "$b"
}

net_limit_state_basename() {
	printf '%s' "$(printf '%s' "$1" | tr '/ ' '__')"
}

net_limit_state_file() {
	printf '%s/%s' "$NET_LIMIT_DIR_SHARED" "$(net_limit_state_basename "$1")"
}

net_limit_state_file_user() {
	printf '%s/%s' "$NET_LIMIT_DIR_USER" "$(net_limit_state_basename "$1")"
}

# 从一行 tc qdisc 里抠 rate，归一成 tc 单位串（如 8mbit / 1mbps）。
net_limit_parse_tc_rate() {
	local line=$1 num unit
	NET_TC_RATE=""
	[[ "$line" =~ rate[[:space:]]+([0-9]+(\.[0-9]+)?)([KMGkmg]?[Bb]it|[KkMm]bps) ]] || return 1
	num="${BASH_REMATCH[1]}"
	unit=$(printf '%s' "${BASH_REMATCH[3]}" | tr '[:upper:]' '[:lower:]')
	case "$unit" in
		bit) NET_TC_RATE="${num}bit" ;;
		kbit) NET_TC_RATE="${num}kbit" ;;
		mbit) NET_TC_RATE="${num}mbit" ;;
		gbit)
			NET_TC_RATE=$(awk -v n="$num" 'BEGIN{printf "%gmbit", n*1000}')
			;;
		kbps) NET_TC_RATE="${num}kbps" ;;
		mbps) NET_TC_RATE="${num}mbps" ;;
		*) return 1 ;;
	esac
	return 0
}

# 取 root / ingress 那一行。旧版 tc show 不接受 root 子参数，只能整体列出再挑。
net_limit_tc_qdisc_line() {
	local dev=$1 kind=${2:-root} tcbin
	tcbin=$(net_tc_bin) || return 1
	"$tcbin" qdisc show dev "$dev" 2>/dev/null | awk -v k="$kind" '
		$1 != "qdisc" { next }
		k == "root" {
			for (i = 1; i <= NF; i++) if ($i == "root") { print; exit }
		}
		k == "ingress" {
			if ($2 == "ingress") { print; exit }
		}
	'
}

net_limit_probe_police_rate() {
	local dev=$1 tcbin blob
	tcbin=$(net_tc_bin) || return 1
	blob=$("$tcbin" filter show dev "$dev" parent ffff: 2>/dev/null | tr '\n' ' ')
	[[ "$blob" =~ police[[:space:]].*rate[[:space:]]+([0-9]+(\.[0-9]+)?)([KMGkmg]?[Bb]it|[KkMm]bps) ]] || return 1
	net_limit_parse_tc_rate "rate ${BASH_REMATCH[1]}${BASH_REMATCH[3]}"
}

# 没有状态文件时，直接读内核里的 tc（不论谁设的）。
net_limit_probe_tc() {
	local dev=$1 ifb root_line ifb_line
	NET_LIMIT_UP=""; NET_LIMIT_DOWN=""; NET_LIMIT_IFB=""; NET_LIMIT_SOURCE=""
	net_require_tc || return 1
	root_line=$(net_limit_tc_qdisc_line "$dev" root || true)
	[[ "$root_line" == *tbf* ]] || return 1
	net_limit_parse_tc_rate "$root_line" || return 1
	NET_LIMIT_UP="$NET_TC_RATE"
	ifb=$(net_limit_ifb_name "$dev")
	if [ -d "/sys/class/net/$ifb" ]; then
		ifb_line=$(net_limit_tc_qdisc_line "$ifb" root || true)
		if [[ "$ifb_line" == *tbf* ]] && net_limit_parse_tc_rate "$ifb_line"; then
			NET_LIMIT_DOWN="$NET_TC_RATE"
			NET_LIMIT_IFB="$ifb"
		fi
	fi
	if [ -z "$NET_LIMIT_DOWN" ]; then
		if [ -n "$(net_limit_tc_qdisc_line "$dev" ingress || true)" ]; then
			if net_limit_probe_police_rate "$dev"; then
				NET_LIMIT_DOWN="$NET_TC_RATE"
			else
				NET_LIMIT_DOWN="${NET_LIMIT_UP}"
			fi
		fi
	fi
	NET_LIMIT_SOURCE=tc
	return 0
}

net_limit_read_state() {
	local f
	NET_LIMIT_UP=""; NET_LIMIT_DOWN=""; NET_LIMIT_IFB=""
	LIMIT_UP=""; LIMIT_DOWN=""; LIMIT_IFB=""
	NET_LIMIT_SOURCE=""
	for f in "$(net_limit_state_file "$1")" "$(net_limit_state_file_user "$1")"; do
		[ -f "$f" ] || continue
		# shellcheck disable=SC1090
		. "$f"
		NET_LIMIT_UP="${NET_LIMIT_UP:-${LIMIT_UP:-}}"
		NET_LIMIT_DOWN="${NET_LIMIT_DOWN:-${LIMIT_DOWN:-}}"
		NET_LIMIT_IFB="${NET_LIMIT_IFB:-${LIMIT_IFB:-}}"
		if [ -n "$NET_LIMIT_UP" ] || [ -n "$NET_LIMIT_DOWN" ]; then
			NET_LIMIT_SOURCE=state
			return 0
		fi
	done
	return 1
}

net_limit_live_tbf() {
	net_limit_tc_qdisc_line "$1" root | grep -q tbf
}

# 优先读本工具状态（且内核仍有 tbf）；否则探测 tc（GUI/CLI 哪边设的都能看到）。
net_limit_current() {
	local up down ifb
	if net_limit_read_state "$1"; then
		up=$NET_LIMIT_UP; down=$NET_LIMIT_DOWN; ifb=$NET_LIMIT_IFB
		if net_limit_live_tbf "$1"; then
			NET_LIMIT_UP=$up; NET_LIMIT_DOWN=$down; NET_LIMIT_IFB=$ifb
			NET_LIMIT_SOURCE=state
			return 0
		fi
		NET_LIMIT_UP=""; NET_LIMIT_DOWN=""; NET_LIMIT_IFB=""; NET_LIMIT_SOURCE=""
	fi
	net_limit_probe_tc "$1"
}

net_limit_write_state() {
	local dev="$1" up="$2" down="$3" ifb="${4:-}" body
	body=$(cat <<EOF
LIMIT_UP='$up'
LIMIT_DOWN='$down'
LIMIT_IFB='$ifb'
NET_LIMIT_UP='$up'
NET_LIMIT_DOWN='$down'
NET_LIMIT_IFB='$ifb'
EOF
)
	# 共享目录需要 root；写得进就写，并同步一份到用户目录方便无 root 时也能看到自己设的。
	if [ "$(id -u)" -eq 0 ]; then
		mkdir -p "$NET_LIMIT_DIR_SHARED"
		chmod 755 "$NET_LIMIT_DIR_SHARED" 2>/dev/null || true
		printf '%s\n' "$body" >"$(net_limit_state_file "$dev")"
		chmod 644 "$(net_limit_state_file "$dev")" 2>/dev/null || true
	elif net_sudo_n_ok; then
		# 共享目录一般由 netswitch --limit-root 写入；这里尽量同步。
		sudo -n mkdir -p "$NET_LIMIT_DIR_SHARED" 2>/dev/null || true
		printf '%s\n' "$body" | sudo -n tee "$(net_limit_state_file "$dev")" >/dev/null 2>/dev/null || true
		sudo -n chmod 644 "$(net_limit_state_file "$dev")" 2>/dev/null || true
	fi
	mkdir -p "$NET_LIMIT_DIR_USER" 2>/dev/null || true
	printf '%s\n' "$body" >"$(net_limit_state_file_user "$dev")" 2>/dev/null || true
}

net_limit_clear_state() {
	local dev=$1
	rm -f "$(net_limit_state_file_user "$dev")" 2>/dev/null || true
	if [ "$(id -u)" -eq 0 ]; then
		rm -f "$(net_limit_state_file "$dev")" 2>/dev/null || true
	elif net_sudo_n_ok; then
		sudo -n rm -f "$(net_limit_state_file "$dev")" 2>/dev/null || true
	else
		rm -f "$(net_limit_state_file "$dev")" 2>/dev/null || true
	fi
}

# 打印当前限速。先看本工具状态，没有则读 tc；再对照 tc 原文。
net_limit_show() {
	local dev="$1" root_line ingress_line up="（无）" down="（无）" ifb="" src=""
	net_require_tc || return 1
	if net_limit_current "$dev"; then
		up="${NET_LIMIT_UP:-（无）}"
		down="${NET_LIMIT_DOWN:-（无）}"
		ifb="${NET_LIMIT_IFB:-}"
		src="${NET_LIMIT_SOURCE:-}"
	fi
	root_line=$(net_limit_tc_qdisc_line "$dev" root || true)
	ingress_line=$(net_limit_tc_qdisc_line "$dev" ingress || true)
	net_section "限速（$dev）"
	printf '  上行（本机发出）: %s\n' "$up"
	printf '  下行（进入本机）: %s\n' "$down"
	[ -n "$ifb" ] && printf '  下行辅助网卡  : %s\n' "$ifb"
	[ -n "$src" ] && printf '  来源            : %s\n' "$src"
	printf '  tc root         : %s\n' "${root_line:-（无）}"
	printf '  tc ingress      : %s\n' "${ingress_line:-（无）}"
	printf '  说明            : 重启后失效。mbps=MB/s 真网速；mbit=运营商带宽\n'
}

# 清掉本工具加在这块网卡上的限速。
net_limit_clear() {
	local dev="$1" tcbin ifb=""
	net_require_tc || return 1
	tcbin=$(net_tc_bin)
	if net_limit_read_state "$dev"; then
		ifb="${NET_LIMIT_IFB:-}"
	fi
	[ -z "$ifb" ] && ifb=$(net_limit_ifb_name "$dev")

	net_run_root "$tcbin" filter del dev "$dev" parent ffff: 2>/dev/null || true
	net_run_root "$tcbin" qdisc del dev "$dev" ingress 2>/dev/null || true
	net_run_root "$tcbin" qdisc del dev "$dev" root 2>/dev/null || true
	if [ -n "$ifb" ] && [ -d "/sys/class/net/$ifb" ]; then
		net_run_root "$tcbin" qdisc del dev "$ifb" root 2>/dev/null || true
		net_run_root ip link set "$ifb" down 2>/dev/null || true
		net_run_root ip link delete "$ifb" type ifb 2>/dev/null || true
	fi
	net_limit_clear_state "$dev"
	net_ok "已清除 $dev 的限速"
}

# 设置限速。$2=上行速率；$3=下行速率（可空=与上行相同）。
net_limit_set() {
	local dev="$1" up_raw="$2" down_raw="${3:-}"
	local tcbin up_tc down_tc up_kbit down_kbit up_human down_human
	local burst_up burst_down ifb filter_ok=0

	net_require_tc || return 1
	tcbin=$(net_tc_bin)
	[ -d "/sys/class/net/$dev" ] || { net_err "没有网卡 $dev"; return 1; }

	net_parse_rate "$up_raw" || {
		net_err "上行速率不合法：$up_raw（例：1mbps、500kbps、8mbit）"
		return 1
	}
	up_tc="$NET_RATE_TC"; up_kbit="$NET_RATE_KBIT"; up_human="$NET_RATE_HUMAN"

	if [ -z "$down_raw" ]; then
		down_raw="$up_raw"
	fi
	net_parse_rate "$down_raw" || {
		net_err "下行速率不合法：$down_raw（例：20mb、1mb）"
		return 1
	}
	down_tc="$NET_RATE_TC"; down_kbit="$NET_RATE_KBIT"; down_human="$NET_RATE_HUMAN"

	burst_up=$(net_limit_burst "$up_kbit")
	burst_down=$(net_limit_burst "$down_kbit")
	ifb=$(net_limit_ifb_name "$dev")

	{
		echo "上行（发出）|（见当前 tc）|$up_human"
		echo "下行（进入）|（见当前 tc）|$down_human"
		echo "实现|tc tbf + ifb/ingress|$ifb"
	} | net_preview "网卡 $dev 限速（重启后失效，不改 NetworkManager 配置）"

	net_ssh_guard "$dev"
	net_confirm "确认对 $dev 限速？上行 $up_human，下行 $down_human" || return 1

	# 先清掉旧的，再加新的，避免叠加。
	net_run_root "$tcbin" filter del dev "$dev" parent ffff: 2>/dev/null || true
	net_run_root "$tcbin" qdisc del dev "$dev" ingress 2>/dev/null || true
	net_run_root "$tcbin" qdisc del dev "$dev" root 2>/dev/null || true
	if [ -d "/sys/class/net/$ifb" ]; then
		net_run_root "$tcbin" qdisc del dev "$ifb" root 2>/dev/null || true
		net_run_root ip link set "$ifb" down 2>/dev/null || true
		net_run_root ip link delete "$ifb" type ifb 2>/dev/null || true
	fi

	# 上行：本机发出方向。
	if ! net_run_root "$tcbin" qdisc replace dev "$dev" root handle 1: tbf \
		rate "$up_tc" burst "$burst_up" latency 400ms; then
		net_err "设置上行限速失败"
		return 1
	fi

	# 下行：优先 ifb 整形；没有 ifb 就用 ingress police（超速直接丢）。
	if net_run_root modprobe ifb 2>/dev/null; then
		:
	fi
	if net_run_root ip link add "$ifb" type ifb 2>/dev/null \
		|| [ -d "/sys/class/net/$ifb" ]; then
		net_run_root ip link set "$ifb" up || true
		if net_run_root "$tcbin" qdisc replace dev "$dev" handle ffff: ingress \
			&& net_run_root "$tcbin" filter add dev "$dev" parent ffff: protocol all u32 \
				match u32 0 0 action mirred egress redirect dev "$ifb" \
			&& net_run_root "$tcbin" qdisc replace dev "$ifb" root handle 1: tbf \
				rate "$down_tc" burst "$burst_down" latency 400ms; then
			filter_ok=1
		else
			net_warn "ifb 下行整形没加上，改用 ingress police（超速会丢包）"
			net_run_root "$tcbin" filter del dev "$dev" parent ffff: 2>/dev/null || true
			net_run_root "$tcbin" qdisc del dev "$dev" ingress 2>/dev/null || true
			net_run_root "$tcbin" qdisc del dev "$ifb" root 2>/dev/null || true
			net_run_root ip link set "$ifb" down 2>/dev/null || true
			net_run_root ip link delete "$ifb" type ifb 2>/dev/null || true
			ifb=""
		fi
	fi

	if [ "$filter_ok" -ne 1 ]; then
		if net_run_root "$tcbin" qdisc replace dev "$dev" handle ffff: ingress \
			&& net_run_root "$tcbin" filter add dev "$dev" parent ffff: protocol all u32 \
				match u32 0 0 police rate "$down_tc" burst "$burst_down" drop flowid :1; then
			:
		else
			net_warn "下行限速失败，仅上行生效（$up_human）"
			down_human="（未设置）"
			down_tc=""
		fi
		ifb=""
	fi

	net_limit_write_state "$dev" "$up_tc" "${down_tc:-}" "$ifb"
	net_ok "已限速 $dev：上行 $up_human，下行 ${down_human}"
	net_limit_show "$dev"
}

# 交互菜单：查看 / 设置 / 取消限速
net_limit_menu() {
	local kind="$1" given="${2:-}" dev cur choice up_raw down_raw
	dev=$(net_pick_device "$kind" "$given") || return 1
	while true; do
		net_limit_show "$dev" || true
		printf '\n  1) 设置限速（上下行相同）\n'
		printf '  2) 分别设置上行 / 下行\n'
		printf '  3) 取消限速\n'
		printf '  q) 返回\n'
		read -r -p "请选择（空回车返回）: " choice </dev/tty || true
		case "$choice" in
			1)
				net_ask "速率（例 1mbps=1MB/s 真网速；8mbit=带宽）" "1mbps"
				up_raw="$NET_ASK"
				net_parse_rate "$up_raw" || { net_warn "速率不合法"; continue; }
				net_limit_set "$dev" "$up_raw" || true
				;;
			2)
				net_ask "上行（例 1mbps）" "1mbps"
				up_raw="$NET_ASK"
				net_ask "下行（例 2mbps）" "2mbps"
				down_raw="$NET_ASK"
				net_parse_rate "$up_raw" && net_parse_rate "$down_raw" || {
					net_warn "速率不合法"; continue
				}
				net_limit_set "$dev" "$up_raw" "$down_raw" || true
				;;
			3)
				net_confirm "确认取消 $dev 的限速？" || continue
				net_limit_clear "$dev" || true
				;;
			''|q|Q) return 0 ;;
			*) net_warn "无效选择: $choice" ;;
		esac
	done
}

##################################### 状态展示 / 测试 ##############################

# 网卡状态详情
net_show_status() {
	local dev="$1" kind="$2"
	local -a v
	mapfile -t v < <(nmcli -g GENERAL.DEVICE,GENERAL.TYPE,GENERAL.STATE,GENERAL.HWADDR,GENERAL.MTU,GENERAL.CONNECTION,IP4.ADDRESS,IP4.GATEWAY,IP4.DNS dev show "$dev" 2>/dev/null | sed 's/ | /,/g')
	v[3]=$(printf '%s' "${v[3]:-}" | net_unesc)
	net_hr
	printf '网卡 %s（%s）\n' "${v[0]:-?}" "$kind"
	printf '  状态   : %s\n' "${v[2]:-?}"
	printf '  MAC    : %s\n' "${v[3]:-?}"
	printf '  MTU    : %s\n' "${v[4]:-?}"
	printf '  活动连接: %s\n' "${v[5]:-/}"
	printf '  IPv4   : %s\n' "${v[6]:-（无）}"
	printf '  网关   : %s\n' "${v[7]:-（无）}"
	printf '  DNS    : %s\n' "${v[8]:-（无）}"
	if [ "$kind" = ethernet ]; then
		if [ -r "/sys/class/net/$dev/speed" ]; then
			printf '  速率   : %s Mbps  双工: %s\n' \
				"$(cat "/sys/class/net/$dev/speed" 2>/dev/null)" \
				"$(cat "/sys/class/net/$dev/duplex" 2>/dev/null)"
		fi
		printf '  链路   : %s\n' "$(cat "/sys/class/net/$dev/carrier" 2>/dev/null | sed 's/^1$/已连接/; s/^0$/未插线/' || echo '?')"
	else
		local radio
		radio=$(nmcli -t -f WIFI general 2>/dev/null)
		printf '  WiFi 无线电: %s\n' "$radio"
		local sig
		sig=$(nmcli -t -f SIGNAL,IN-USE dev wifi list ifname "$dev" 2>/dev/null | awk -F: '$2=="*"{print $1}')
		[ -n "$sig" ] && printf '  信号强度: %s%%\n' "$sig"
	fi
	if [ -n "${v[5]:-}" ] && [ "${v[5]}" != "/" ]; then
		printf '  自动连接: %s   优先级: %s\n' \
			"$(net_con_val "${v[5]}" connection.autoconnect)" \
			"$(net_con_val "${v[5]}" connection.autoconnect-priority)"
	fi
	if net_limit_current "$dev" 2>/dev/null; then
		printf '  限速   : 上行 %s  下行 %s\n' \
			"${NET_LIMIT_UP:-（无）}" "${NET_LIMIT_DOWN:-（无）}"
	fi
	net_hr
}

# 列出配置文件（含优先级），按优先级降序
net_list_profiles() {
	local kind="$1" line name uuid type dev ssid auto pri active
	printf '%-3s %-28s %-14s %-6s %-6s %s\n' "#" "名称/SSID" "网卡" "自动" "优先级" "状态/UUID"
	printf '%s\n' "------------------------------------------------------------------------------------------"
	local -a rows=()
	while IFS=$'\t' read -r name uuid type dev; do
		auto=$(net_con_val "$uuid" connection.autoconnect)
		pri=$(net_con_val "$uuid" connection.autoconnect-priority)
		ssid=""
		[ "$kind" = wifi ] && ssid=$(net_con_val "$uuid" 802-11-wireless.ssid)
		# 用 TAB 分隔，名称含 '|' / ':' 也不会被拆坏
		rows+=("${pri:-0}"$'\t'"$name"$'\t'"$ssid"$'\t'"$dev"$'\t'"${auto:-}"$'\t'"$uuid")
	done < <(net_con_rows "$kind")
	[ "${#rows[@]}" -eq 0 ] && return 0
	local i=1 line f
	while IFS= read -r line; do
		# tab 是空白型 IFS，read 会折叠连续/尾随空字段（dev 常为空），改用 mapfile
		mapfile -t -d $'\t' f < <(printf '%s' "$line")
		pri=${f[0]}; name=${f[1]}; ssid=${f[2]}; dev=${f[3]}; auto=${f[4]}; uuid=${f[5]}
		active=""
		[ -n "$dev" ] && [ "$(net_active_con "$dev" 2>/dev/null)" = "$name" ] && active="◄ 在用"
		local show="$name"
		[ -n "$ssid" ] && [ "$ssid" != "$name" ] && show="$name (SSID:$ssid)"
		printf '%-3d %-28s %-14s %-6s %-6s %s %s\n' \
			"$i" "$show" "${dev:-*}" "${auto#*}" "${pri:-0}" "$active" "$uuid"
		i=$((i+1))
	done < <(printf '%s\n' "${rows[@]}" | sort -t$'\t' -k1,1 -nr)
}

# 连通性测试
net_connectivity_test() {
	local dev="$1" gw ok=0
	gw=$(nmcli -g IP4.GATEWAY dev show "$dev" 2>/dev/null | head -1)
	net_section "连通性测试（$dev）"
	if [ -n "$gw" ]; then
		if ping -c 2 -W 2 -I "$dev" "$gw" >/dev/null 2>&1; then
			net_ok "网关 $gw 可达"; ok=$((ok+1))
		else
			net_warn "网关 $gw 不可达"
		fi
	else
		net_warn "当前没有默认网关"
	fi
	if ping -c 2 -W 2 -I "$dev" 223.5.5.5 >/dev/null 2>&1; then
		net_ok "外网 223.5.5.5 可达（IP 层正常）"; ok=$((ok+1))
	else
		net_warn "外网 223.5.5.5 不可达"
	fi
	if getent hosts www.baidu.com >/dev/null 2>&1; then
		net_ok "DNS 解析正常（www.baidu.com）"; ok=$((ok+1))
	else
		net_warn "DNS 解析失败（getent www.baidu.com）"
	fi
	net_hr
	[ "$ok" -eq 3 ] && net_ok "全部正常" || net_warn "$ok/3 项正常"
}

# 交互式收集手动 IP 参数，结果存入全局 NET_*
NET_IP_CIDR=""; NET_IP_GW=""; NET_IP_DNS=""; NET_IP_IGNORE="keep"
net_ask_static() {
	local dev="$1" uuid="${2:-}"
	local d_cidr="" d_gw="" d_dns=""
	if [ -n "$uuid" ]; then
		d_cidr=$(net_con_val "$uuid" ipv4.addresses | sed 's/,.*//')
		d_gw=$(net_con_val "$uuid" ipv4.gateway)
		[ -z "$d_gw" ] && d_gw=$(net_con_val "$uuid" ipv4.addresses | sed -n 's#.*/[0-9]*,##p')
		d_dns=$(net_con_val "$uuid" ipv4.dns)
	fi
	net_info "设置手动 IPv4（直接回车使用括号内默认值）"
	while true; do
		net_ask "  IP 地址/前缀，如 192.168.1.10/24" "$d_cidr"
		NET_IP_CIDR="$NET_ASK"
		if net_valid_cidr "$NET_IP_CIDR"; then break; fi
		net_warn "格式不正确，应为 IP/前缀（1-32）"
	done
	while true; do
		net_ask "  网关（无网关直接留空）" "$d_gw"
		NET_IP_GW="$NET_ASK"
		if [ -z "$NET_IP_GW" ]; then break; fi
		if net_valid_ip4 "$NET_IP_GW"; then
			net_warn_cross_subnet "$NET_IP_CIDR" "$NET_IP_GW"
			break
		fi
		net_warn "网关不是合法 IPv4 地址"
	done
	net_ask "  DNS（多个用逗号分隔，留空=不设置；输入 none=清除）" "$d_dns"
	case "$NET_ASK" in
		"") NET_IP_DNS="" ;;
		none|NONE) NET_IP_DNS="" ;;
		*) NET_IP_DNS=$(net_norm_dns "$NET_ASK") ;;
	esac
	NET_IP_IGNORE="keep"
	if [ -n "$NET_IP_DNS" ]; then
		if net_ask_yes "  是否忽略 DHCP/路由器自动下发的 DNS（只使用上面填写的）？" "y"; then
			NET_IP_IGNORE="yes"
		else
			NET_IP_IGNORE="no"
		fi
	fi
}
