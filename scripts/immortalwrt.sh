#!/usr/bin/env bash
# ImmortalWrt MT7981 定制脚本，由工作流在 make defconfig 之前执行。
# 必须显式 set -e：脚本由 CI 直接调用，否则中间的 rm/git clone 失败会被静默忽略，
# 只有最后一条命令的返回值才会决定这一步成败。
set -euo pipefail

# 本脚本同目录下的辅助文件（argon 登录页样式）靠它定位。工作流是按
# "$GITHUB_WORKSPACE/$DIY_SCRIPT" 的绝对路径调用本脚本的，手工跑 bash scripts/immortalwrt.sh 也能算对。
script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)

# 升级固件时保留 owut 的自定义文件
conf=package/base-files/files/etc/sysupgrade.conf
# 路径自己补齐：源码树里没有这个文件时（换分支、换 fork）不要整脚本挂掉
mkdir -p "$(dirname "$conf")"
grep -qxF '/etc/owut.d/' "$conf" 2>/dev/null || echo '/etc/owut.d/' >>"$conf"

# 默认主机名 = Air-<MAC 后 4 位>（取物理 LAN 口 MAC，也就是机身铭牌上那个）。
# MAC 是每台设备独有的，只能等设备第一次开机时算，不能编译进镜像，所以这里塞一个
# /etc/uci-defaults 脚本：/etc/init.d/boot 在 config_generate 之后会按文件名顺序
# source 这些文件，返回 0 就把它删掉 —— 于是只在首次开机生效一次。
# 前缀早期是 AP-，现在改成 Air-（对齐华为 AirEngine 系列的命名风格）；为了让已经刷了
# AP-<后缀> 的设备保配置升级后也能改过来，脚本额外认「AP-＋本机后缀」这一种旧默认值。
hostdir=package/base-files/files/etc/uci-defaults
mkdir -p "$hostdir"
cat > "$hostdir/99_device_hostname" <<'HUD'
#!/bin/sh
# 由 scripts/immortalwrt.sh 注入：首次开机把主机名设成 Air-<LAN MAC 后 4 位>。
# 这个文件会被 /etc/init.d/boot 以 source 方式执行，不要依赖 bash 语法。

# 只改出厂默认值：用户自己改过的名字、或者已经改过一次，都不再动。
# AP-* 在这里先放行：上一批镜像写的默认值正是 AP-<后缀>，得等算出本机后缀再判断
# 是不是自家产物（见下面的第二道 case），别处来的 AP-XXYY 还是不动它为好。
# || true：uci -q 在选项不存在时返回非 0，别让取值失败把整个脚本带崩（脚本是被 source 的）
cur="$(uci -q get system.@system[0].hostname || true)"
case "$cur" in
	'' | ImmortalWrt | OpenWrt | openwrt | AP-*) ;;
	*) exit 0 ;;
esac

# 取 LAN 口 MAC，也就是机身铭牌上那个。mt7981 上 lan 是 eth0 或 eth0.1
# （honor fur-602 用 VLAN），换板子也不用改这里，照 network.lan.ifname 自己适应。
lan_ifs="$(uci -q get network.lan.ifname || true)"
[ -n "$lan_ifs" ] || lan_ifs='eth0 eth1'

# 读一个网口的 MAC，读不到或全零/全 f 视为无效；校验通过才写进全局 mac，
# 否则调用方 [ -n "$mac" ] 的判断会被失败时的残留值骗过去。
read_mac() {
	cand="$(cat "/sys/class/net/$1/address" 2>/dev/null || true)"
	case "$cand" in
		'' | 00:00:00:00:00:00 | ff:ff:ff:ff:ff:ff) return 1 ;;
	esac
	mac="$cand"
}

mac=''
cand=''
# 第一轮只认物理网口：桥（br-lan）在还没加端口时会先随机编一个 MAC，VLAN（eth0.1）
# 的 MAC 也允许被单独改掉，只有物理口的 MAC 才是出厂烧录的那个；而且首次开机跑到这儿
# 时 netifd 还没起（reload_config 在后面），桥和 VLAN 多半根本还没建出来。
for iface in $lan_ifs eth0 eth1; do
	phys=${iface%%.*} # eth0.1 -> eth0
	case "$phys" in '' | br-* | lag* | ifb*) continue ;; esac
	[ -e "/sys/class/net/$phys/bridge" ] && continue
	read_mac "$phys" && break
done
# 第二轮兜底：万一 lan 只挂了虚拟口（没有有线物理口的板子），再用原始接口名试一次
[ -n "$mac" ] || for iface in $lan_ifs; do
	read_mac "$iface" && break
done

# 一个能用的 MAC 都没读到（驱动还没起？）：返回非 0，脚本留着下次开机再试
[ -n "$mac" ] || exit 1

suffix="$(printf '%s' "$mac" | tr -d ':' | tr 'a-f' 'A-F' | tail -c 4)"
[ "${#suffix}" -eq 4 ] || exit 1

name="Air-$suffix"
# 第二道判断：先前放行的 AP-* 只有后缀跟本机 MAC 对得上，才认作上一批镜像写的默认值，
# 顺手升级成 Air-<后缀>；后缀不同说明是用户自己起的名字，照旧不动（返回 0 后本脚本自删）。
case "$cur" in
	'' | ImmortalWrt | OpenWrt | openwrt | "AP-$suffix") ;;
	*) exit 0 ;;
esac
# 文件名从 99_ap_hostname 改成 99_device_hostname，保配置升级后万一还留着旧文件，删掉避免歧义
rm -f /etc/uci-defaults/99_ap_hostname 2>/dev/null
uci set "system.@system[0].hostname=$name"
uci commit system
# 写没写进去要确认一下，否则这条脚本会被当成功删掉，改动反而丢了
[ "$(uci -q get system.@system[0].hostname)" = "$name" ] || exit 1
# 本次开机就生效，不用等重启才在提示符上看到新名字；写失败也不算失败，
# 紧随其后的 reload_config 会从已 commit 的配置里再应用一次
echo "$name" >/proc/sys/kernel/hostname 2>/dev/null || true

exit 0
HUD
chmod 755 "$hostdir/99_device_hostname"

# 清空 IPv6 ULA 前缀。默认链路是：config_generate 往 /etc/config/network 写
# ula_prefix='auto'，/etc/uci-defaults/12_network-generate-ula 看到值恰好是 'auto' 才
# 从 /dev/urandom 摇一个 fdXX:YYYY:ZZZZ::/48 出来，netifd 的 config_init_globals() 再把它
# 交给 interface_ip_set_ula_prefix() 装成 device-prefix —— 于是 LAN 上多出 fdXX 地址、
# RA 里也带一条用不上的 ULA 信息。
#
# 构建期直接把 'auto' 那行删掉就够了：12_ 只在值等于 'auto' 时才生成，源头没有值就不会
# 有前缀；globals 段本身还留着（delete network.globals / set network.globals='globals'
# 两行不动），LuCI 照常能进 IPv6 设置页。netifd 对缺失或非法的值本来就不装 ULA（那个函数
# 里 inet_pton 失败会把已有 ula_prefix 清掉再返回），所以这么改是安全方向。
generate=package/base-files/files/bin/config_generate
if [ ! -f "$generate" ]; then
	# base-files 结构被挪走属于「值得知道但不至于停建」，用 warning 留在 Job Summary 里
	echo "::warning title=ULA 清理未执行::找不到 $generate，本次构建没有动 IPv6 ULA 前缀" >&2
elif grep -q "ula_prefix" "$generate"; then
	# 文件里提到 ula_prefix 却找不到预期的那一行，说明上游改写法了；宁可报错也不要
	# 让「清前缀」静默失效（和 CONFIG_CHECK 用 strict 是同一个道理）。
	grep -qF "set network.globals.ula_prefix='auto'" "$generate" || {
		echo "::error title=ULA 清理失效::$generate 里没找到预期的 ula_prefix='auto' 行，上游写法可能变了，请同步更新 scripts/immortalwrt.sh" >&2
		exit 1
	}
	sed -i "/set network.globals.ula_prefix='auto'/d" "$generate"
fi

# 光改构建期还不够：sysupgrade 会保留旧的 /etc/config/network，里面可能还留着上一次
# 生成的 fdXX::/48。再注入一条 uci-defaults，首次开机无条件删一次。
cat > "$hostdir/99_clear_ula_prefix" <<'CUD'
#!/bin/sh
# 由 scripts/immortalwrt.sh 注入：删掉 IPv6 ULA 前缀（主要照顾 sysupgrade 保留下来的旧配置）。

# 想恢复 ULA：在界面里填一个具体前缀（fd00::/48 之类）即可；填 'auto' 不行 —— 生成器
# 只在首次开机跑过一次，本脚本跑完就被删了，'auto' 会当成非法值被 netifd 忽略。
#
# 不看值直接删：option ula_prefix='' 这种空值也要清掉，而选项本来不存在时 uci delete
# 会报错，这里忽略掉即可（下面靠读回判断结果，不靠它的返回码）。
uci -q delete network.globals.ula_prefix 2>/dev/null || true
uci commit network
# 确认真没了；返回非 0 时 boot 不会删掉本脚本，下次开机还会再试
[ -z "$(uci -q get network.globals.ula_prefix || true)" ] || exit 1

exit 0
CUD
chmod 755 "$hostdir/99_clear_ula_prefix"

# 软件 QoS（SQM/CAKE）已经从配置里拆掉，限速交给 MT7981 自己的硬件调度器
# （PPE/QDMA 的 HQoS）。驱动里 hook_toggle（硬件 NAT）和 qos_toggle（硬件 QoS）默认
# 都是 0，真正的开关由 mtkhqos_util 的 /sbin/mtkhqos 在开机时按 /etc/config/mtkhqos
# 往 /sys/kernel/debug/hnat/* 里写，所以「想改默认行为」就改这份随包配置 —— 和上面
# 改 config_generate 是同一种做法。
#
# 为什么用改文件而不是塞 uci-defaults：uci-defaults 每次刷机都会再跑一遍，会把用户
# 自己调过的带宽又拍回默认值；改随包配置只影响镜像里的那份出厂默认，sysupgrade 会
# 把它当 conffile 保留，用户改过一次就再也不被覆盖。
hqos_cfg=package/mtk/applications/mtkhqos_util/files/mtkhqos.config
if [ ! -f "$hqos_cfg" ]; then
	# 包被上游挪走属于「知道就行」：固件照样能跑，只是调度器保持包自带的关（只有硬件
	# NAT offload，没有硬件整形），跟拆掉 SQM 之前的纯转发形态一致
	echo "::warning title=硬件 HQoS 未启用::找不到 $hqos_cfg，本次沿用包自带的 hqos=0" >&2
else
	# 校验只盯「行的形状」，不盯具体数值：值写成 0 还是 1、带宽是多少都照改。
	# 一是本脚本可能被重复执行（手工重跑、CI 重跑同一步），认死 0 会让第二次执行
	# 报「找不到预期的行」；二是万一哪天 fork 自己把默认值改了，我们的改写照样生效。
	# 缩进必须是制表符、选项名和行尾必须原样，这才是上游真的改写法时会踩到的红线。
	for pat in '^	option hqos [0-9]+$' '^	option sch0_enable [0-9]+$' '^	option sch1_enable [0-9]+$' '^	option sch[01]_bw [0-9]+$'; do
		# 文件在、预期的行却不在，说明上游改了写法。宁可报错，也别静默留下一份
		# 「以为开了整形其实没开」的固件（和 CONFIG_CHECK 用 strict 同一个取向）。
		grep -qE "$pat" "$hqos_cfg" || {
			echo "::error title=硬件 HQoS 默认值改写失败::$hqos_cfg 里找不到预期的 $pat，上游写法可能变了，请同步更新 scripts/immortalwrt.sh" >&2
			exit 1
		}
	done
	# hqos=1 让 /sbin/mtkhqos 走「hnat 与 hqos 都开」那条分支（qos_toggle=1）；
	# schX_enable 必须一起打开，否则脚本会往 qdma_schX 写 "0 wrr 带宽"，调度器
	# 仍然等于没开。带宽 940000 Kbps = 940 Mbit/s：千兆口按惯例压到线速以下留
	# 6% 余量，调度器才真的能排住队（填成线速等于没有限速）。2.5G 口的板子要调大，
	# 例如 2350000；下面 sed 不管文件里原来是多少，一律改成这个出厂值。
	# schX_mode 保持 0=WRR（1 是严格优先级）；16 个 txq 的 minrate/maxrate/weight
	# 是 MTK 给的出厂比例，没动 —— 要按业务重排队列权重时再改这里。
	sed -i -E \
		-e 's/^	option hqos [0-9]+$/	option hqos 1/' \
		-e 's/^	option sch0_enable [0-9]+$/	option sch0_enable 1/' \
		-e 's/^	option sch1_enable [0-9]+$/	option sch1_enable 1/' \
		-e 's/^	option sch([01])_bw [0-9]+$/	option sch\1_bw 940000/' \
		"$hqos_cfg"
fi

# sqm-scripts 的 /etc/config/sqm 会被 sysupgrade 当成旧包的 conffile 保留下来，插件
# 拆掉后就剩一个没人读的死文件。全新刷机时它本来就不存在，rm -f 是空操作；删完还在
# （只读文件之类）就返回非 0，这个 uci-defaults 不会被删掉，下次开机再试。
cat > "$hostdir/99_drop_sqm_config" <<'DSC'
#!/bin/sh
# 由 scripts/immortalwrt.sh 注入：清掉软件 QoS 拆掉后残留的 /etc/config/sqm。
rm -f /etc/config/sqm
[ ! -e /etc/config/sqm ]
DSC
chmod 755 "$hostdir/99_drop_sqm_config"

# Web 登录页高仿华为企业路由（AR / AirEngine 系列）的管理界面。主题没编进固件时
# 这个脚本自己会跳过，所以两条工作流都能直接调；细节和取舍见它开头的注释。
"$script_dir/argon-huawei-login.sh"
