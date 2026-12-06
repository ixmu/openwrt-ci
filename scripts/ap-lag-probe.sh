#!/bin/sh
# fur-602 / MT7981 现场「卡顿、下挂设备连内网掉线」取证脚本（只读，不改任何配置）
#
#   设备上直接跑：wget -qO- https://raw.githubusercontent.com/ixmu/openwrt-ci/main/scripts/ap-lag-probe.sh | sh
#   或者：sh /tmp/ap-lag-probe.sh [采样秒数，默认 10]
#
# 为什么需要它：镜像里那两条能解释卡顿的根因（本机野 DHCP、双 VLAN 软桥每帧两次进
# CPU）都已经在构建期改掉，而空闲时刻在设备上看一切正常（CPU 100% idle、ping 网关
# 0% 丢包 0.3ms）。要判断下一次卡的时候到底发生了什么，只有在「卡的那一刻」按物理口
# 拆一次计数：广播/组播增量能区分「两条上行成环导致的风暴」和「单播正常转发」，
# PPE 的 cpu_reason 能区分「硬件转发把帧扔回 CPU」和「驱动根本没收到」，无线侧的
# deauth 计数能区分「客户端自己走」和「AP 踢的」。输出直接贴回来即可。
#
# 依赖：busybox ash + swconfig + cat，没网也能跑；缺哪个工具就跳过对应小节。

DUR="${1:-10}"
case "$DUR" in ''|*[!0-9]*) DUR=10 ;; esac
[ "$DUR" -gt 300 ] && DUR=300

hdr() { echo; echo "===== $* ====="; }

hdr "概况"
echo "时间: $(date)"
echo "主机: $(cat /proc/sys/kernel/hostname)  内核: $(uname -r)"
echo "运行: $(cut -d ' ' -f 1 /proc/uptime) 秒   负载: $(cat /proc/loadavg)"

hdr "网络形状（应为纯 AP：单 VLAN + lan=dhcp + 无 wan）"
uci -q show network | grep -E "switch_vlan|\.ports|\.proto|\.device=|macaddr"
echo "-- br-lan 成员:"
if command -v bridge >/dev/null 2>&1; then
	bridge link show master br-lan 2>/dev/null | sed 's/master br-lan //'
else
	brctl showbr br-lan 2>/dev/null
fi

hdr "交换芯片物理口（link + pvid；两个口都 up 且都接同一内网 = 有环风险）"
n=0
while [ "$n" -le 6 ]; do
	l=$(swconfig dev switch0 port "$n" get link 2>/dev/null \
		| sed -e 's/^port:[0-9]* //' -e 's/ duplex.*//')
	if [ -n "$l" ]; then
		printf "  port%s  %s\n" "$n" "$l"
	else
		printf "  port%s  读不到\n" "$n"
	fi
	n=$((n + 1))
done

hdr "端口 MIB 增量（${DUR}s）——广播/组播涨得凶 = 风暴/环路"
snap() {
	swconfig dev switch0 show 2>/dev/null | awk '
/^Port [0-9]+/ { port = $2; gsub(/[^0-9]/, "", port) }
/^Rx(Drop|Filtered|Uni|Multi|Broad)|^Tx(Drop|Uni|Multi|Broad)/ {
	gsub(/[^0-9]/, "", $NF)
	printf "p%s.%s=%s ", port, $1, $NF
}
END { print "" }'
}
S0=$(snap)
sleep "$DUR"
S1=$(snap)
for t0 in $S0; do
	k=${t0%%=*}; a=${t0#*=}
	for t1 in $S1; do
		[ "${t1%%=*}" = "$k" ] || continue
		b=${t1#*=}
		d=$((b - a))
		[ "$d" -gt 0 ] || continue   # 零增量一律不打印；Drop 类只要非零就一定值得看
		printf "  %-20s +%s\n" "$k" "$d"
		break
	done
done

hdr "netdev 计数（errors/dropped 非零说明丢在 CPU 侧）"
for i in eth0 eth0.1 eth0.2 br-lan ra0 rax0; do
	d=/sys/class/net/$i/statistics
	[ -d "$d" ] || continue
	printf "  %-8s rx=%s tx=%s rx_err=%s rx_drop=%s tx_drop=%s\n" "$i" \
		"$(cat $d/rx_packets 2>/dev/null)" "$(cat $d/tx_packets 2>/dev/null)" \
		"$(cat $d/rx_errors 2>/dev/null)" "$(cat $d/rx_dropped 2>/dev/null)" \
		"$(cat $d/tx_dropped 2>/dev/null)"
done
echo "-- softnet（第 2 列非 0 = CPU 收包来不及）:"
awk '{print "   cpu" NR-1 ": processed=" $1 " dropped=" $2}' /proc/net/softnet_stat

hdr "硬件转发（纯 AP 上它不该有任何事做；计数飞涨就是它吞了帧）"
for f in hook_toggle qos_toggle; do
	printf "  %-14s %s\n" "$f" "$(cat /sys/kernel/debug/hnat/$f 2>/dev/null)"
done
echo "  whnat_interface: $(cat /sys/kernel/debug/hnat/whnat_interface 2>/dev/null | tr '\n' ' ')"
echo "  bridge-nf-call-iptables = $(cat /proc/sys/net/bridge/bridge-nf-call-iptables 2>/dev/null)（为 1 时每帧桥接流量都过一遍 iptables）"
echo "-- hnat_stats（前 16 行）:"
head -16 /sys/kernel/debug/hnat/hnat_stats 2>/dev/null | sed 's/^/   /'
echo "-- cpu_reason（帧被扔回 CPU 的原因，前 16 行）:"
r=$(head -16 /sys/kernel/debug/hnat/cpu_reason 2>/dev/null)
if [ -n "$r" ]; then printf '%s\n' "$r" | sed 's/^/   /'
else echo "   （空 = 没有帧被硬件扔回 CPU，转发侧没问题）"; fi
# hnat_entry 里那几行是表头，真正一条表项都带 index=；BIND = 硬件在替 CPU 转发，
# UNBIND = 登记了但没生效。纯 AP 上两个都应该接近 0。
ae=/sys/kernel/debug/hnat/all_entry
echo "-- PPE 表项: BIND=$(grep -c 'state=BIND' $ae 2>/dev/null) UNBIND=$(grep -c 'state=UNBIND' $ae 2>/dev/null)（纯 AP 上应接近 0；有 BIND 就是硬件在替你转发）"

hdr "无线侧（当前客户端与 deauth 记录）"
for i in ra0 rax0; do
	[ -e /sys/class/net/$i ] || continue
	printf "  %s: %s\n" "$i" "$(iwinfo $i info 2>/dev/null | tr -d '\n' | sed 's/  */ /g')"
	printf "     assoclist: %s\n" "$(iwinfo $i assoclist 2>/dev/null | tr '\n' ' ')"
done
echo "  FDB 条目数: $(bridge fdb show br br-lan 2>/dev/null | wc -l)"
echo "-- 近期 assoc/deauth（最近 12 条）:"
logread 2>/dev/null | grep -iE "DE-AUTH|Assoc from STA|MacTable(Insert|Delete)Entry" | tail -12 | sed 's/^/   /'
echo "-- deauth 总条数: $(logread 2>/dev/null | grep -c 'DE-AUTH')   wapp netlink 失败次数: $(logread 2>/dev/null | grep -c 'netlink msg send fail')"

hdr "本机视角连通性（网关 20 次）"
gw=$(uci -q get network.lan.gateway)
[ -n "$gw" ] || gw=$(ip route 2>/dev/null | awk '/default/{print $3; exit}')
if [ -n "$gw" ]; then
	ping -c 20 -W 1 "$gw" 2>&1 | tail -3 | sed 's/^/   /'
else
	echo "   拿不到默认网关（纯 AP 属正常，lan 走 DHCP 时上级没下发 gateway 也一样）"
fi
echo "-- 本机租约与重续记录:"
logread 2>/dev/null | grep -E "udhcpc|udhcp" | tail -6 | sed 's/^/   /'
echo "-- 当前 ARP:"
ip neigh 2>/dev/null | sed 's/^/   /'

hdr "怎么看这份输出"
cat <<'HINT'
  1) 广播/组播增量：RxBroad/RxMulti 每秒几十以内算正常；每秒上百甚至上千 = 广播风暴，
     九成是两条上行（比如 port0 和 port2 都插到同一台交换机）在同一个 VLAN 里成环。
     临时解法：拔掉其中一条，或 uci set network.@device[0].stp='1' + uci commit network
     + /etc/init.d/network restart（代价：新网线插上要先过 30 秒才转发）。
  2) 单播增量：p0.TxUni 与 p2.RxUni 几乎相等且都很大 = 这台设备在给两个外部设备当交换机
     用（流量本机回穿），确认一下接线是不是本来就要这样。
  3) cpu_reason 某一项计数随卡顿上涨 = 硬件转发把帧扔回 CPU。这一批镜像出厂已经关掉 PPE 的
     netfilter hook（/etc/config/mtkhqos 里 option hnat 0 → hook_toggle 是 disabled、
     绑定表 BIND cnt = 0）。手上还是老镜像的话就地 A/B：
     echo 0 > /sys/kernel/debug/hnat/hook_toggle（重启自动恢复；持久化就改
     mtkhqos.global.hnat='0'）。这只管得到 hook 那一层：驱动侧 WHNAT 关不掉（.dat 里改
     WHNAT=0 会被驱动开机写回 1，iwpriv ra0 set WHNAT=0 直接 Invalid argument），只能从
     编译期拿掉 CONFIG_MTK_WHNAT_SUPPORT，而它又连带 CONFIG_MTK_WARP_V2（无线的 DMA 通道）。
  4) rx_errors/rx_dropped 或 softnet 第 2 列上涨 = 丢在 CPU/驱动，不是转发问题。
  5) assoclist 是空的而用户说「掉线」：看 deauth 计数和 reason。reason=3 是客户端自己走，
     reason=2/15（先 deauth 再 disassoc）多半是 AP/驱动踢的，这时候再怀疑 11k/11v 与
     band steering：/etc/init.d/wapp stop; /etc/init.d/bndstrg stop 观察几分钟。
HINT
