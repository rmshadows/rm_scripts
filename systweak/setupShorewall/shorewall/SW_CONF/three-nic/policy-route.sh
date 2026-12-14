#!/usr/bin/env bash
# 按目的地址选出口。不改默认路由，所以互联网网卡可以热插拔。
# 不启动 Shorewall，也不写 /etc/shorewall。
#
#   ./policy-route.sh            只打印将要执行的命令
#   sudo ./policy-route.sh --apply
#   sudo ./policy-route.sh --undo
#
# 两台路由器都可以叫 192.168.1.1。去 10/8、59 段时用
#   via 192.168.1.1 dev 内网2 onlink
# 这样 ARP 只在内网2 那根线上找下一跳，不会跟内网1 的 192.168.1.0/24 混。
# 目的地址本身就是 192.168.1.1 时，只能走内网1。同一个目的 IP 不能同时从两张网卡出去。
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$HERE/ifaces.conf"

TABLE_LAN1=181
TABLE_LAN2=182
PREF_LAN2_GW=18005
PREF_LAN1=18010
PREF_LAN2=18020

dry=1
undo=0
case "${1:-}" in
  --apply) dry=0 ;;
  --undo) dry=0; undo=1 ;;
  ""|--dry-run|-h|--help) dry=1 ;;
  *) echo "用法: $0 [--dry-run|--apply|--undo]" >&2; exit 1 ;;
esac

run() {
  if [[ "$dry" -eq 1 ]]; then
    printf '%s\n' "$*"
    return 0
  fi
  "$@"
}

add_rule() {
  local pref="$1"
  shift
  if [[ "$dry" -eq 0 ]]; then
    ip rule del pref "$pref" 2>/dev/null || true
  fi
  run ip rule add pref "$pref" "$@"
}

if [[ "$undo" -eq 1 ]]; then
  [[ "$dry" -eq 1 || $EUID -eq 0 ]] || { echo "请用 root 运行 --undo" >&2; exit 1; }
  pref=$PREF_LAN2_GW
  while [[ "$pref" -le $((PREF_LAN2 + 20)) ]]; do
    if [[ "$dry" -eq 1 ]]; then
      echo "ip rule del pref $pref"
    else
      ip rule del pref "$pref" 2>/dev/null || true
    fi
    pref=$((pref + 1))
  done
  run ip route flush table "$TABLE_LAN1"
  run ip route flush table "$TABLE_LAN2"
  echo "已去掉本脚本加的策略路由（表 $TABLE_LAN1 $TABLE_LAN2，优先级 $PREF_LAN2_GW–$((PREF_LAN2 + 20))）。默认路由没动。"
  exit 0
fi

if [[ -z "${LAN1_IF:-}" || -z "${LAN2_IF:-}" ]]; then
  echo "ifaces.conf 里 LAN1_IF / LAN2_IF 还是空的。不会改路由。"
  echo "填好目标机网卡名之后，用 --apply 才会动路由。"
  exit 0
fi

if [[ "$dry" -eq 0 && $EUID -ne 0 ]]; then
  echo "请用 root 运行 --apply" >&2
  exit 1
fi

for nic in "$LAN1_IF" "$LAN2_IF"; do
  if [[ "$dry" -eq 0 ]] && [[ ! -d "/sys/class/net/$nic" ]]; then
    echo "没有网卡 $nic，已停止。路由没改。" >&2
    exit 1
  fi
done

if [[ "${LAN1_GW}" == "${LAN2_GW}" ]]; then
  echo "两个网关都是 ${LAN1_GW}：作为目的地址时走 ${LAN1_IF}；${LAN2_IF} 只把它当作去 ${LAN2_NETS} 的下一跳。"
fi

# 网关 /32 只放在表 182 里，不单独做 ip rule。
# 否则目的地址 192.168.1.1 会在进 192.168.1.0/24 之前被抢走，内网1 就丢了。
run ip route replace "${LAN2_GW}/32" dev "$LAN2_IF" scope link table "$TABLE_LAN2"

pref=$PREF_LAN1
for net in $LAN1_NETS; do
  run ip route replace "$net" dev "$LAN1_IF" scope link table "$TABLE_LAN1"
  add_rule "$pref" to "$net" lookup "$TABLE_LAN1"
  pref=$((pref + 1))
done

pref=$PREF_LAN2
for net in $LAN2_NETS; do
  run ip route replace "$net" via "$LAN2_GW" dev "$LAN2_IF" onlink table "$TABLE_LAN2"
  add_rule "$pref" to "$net" lookup "$TABLE_LAN2"
  pref=$((pref + 1))
done

for nic in "$LAN1_IF" "$LAN2_IF"; do
  run sysctl -w "net.ipv4.conf.${nic}.rp_filter=2"
  run sysctl -w "net.ipv4.conf.${nic}.arp_filter=1"
  run sysctl -w "net.ipv4.conf.${nic}.arp_ignore=1"
  run sysctl -w "net.ipv4.conf.${nic}.arp_announce=2"
done

if [[ "$dry" -eq 1 ]]; then
  echo "以上是预览。默认路由不在其中。确认网卡名后才执行 --apply。"
fi
