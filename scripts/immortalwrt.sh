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

# 默认主机名 = Air-<MAC 后 4 位>，MAC 取 **WAN 口** 那颗（AP 的机身铭牌、网管台账上
# 登记的都是 WAN 侧 MAC，且每台设备独有）。
#
# 为什么不用 LAN 口 MAC：mt7981 这块板的 u-boot 环境里 ethaddr 是它自己摇出来的
# （真机 u-boot-env: ethaddr=2a:36:af:60:48:a9，本地管理位为 1），内核因此拿不到出厂
# MAC，只好给交换机 CPU 口 eth0 再摇一个（dmesg: generated random MAC address
# c6:ad:6a:b0:17:84）—— eth0 的 MAC 每次开机都不同。上一版按「物理 LAN 口」取的就是
# 它，结果后缀跟着每次重启一起变（真机一度叫 Air-1784）。而 board.d/02_network 的
# mediatek_setup_macs() 是从 Factory 分区读出厂 MAC、再用
# ucidef_set_interface_macaddr 写死进 network.@device[N].macaddr 的（真机 fur-602:
# eth0.1 = Factory@0x2a = 08:84:fb:0e:2a:a3，eth0.2 = Factory@0x24 = 08:84:fb:0e:2a:a4），
# 所以 VLAN 口的 MAC 既稳定又每台独有；取 WAN 侧顺带就绕开了随机 MAC 这个坑。
#
# MAC 只能等设备第一次开机时算，不能编译进镜像，所以这里塞一个 /etc/uci-defaults
# 脚本：/etc/init.d/boot 先跑 config_generate（board.d 就是在这儿写 /etc/config/network），
# 之后才按文件名顺序 source 这些脚本，返回 0 就把它删掉 —— 于是只生效一次。
#
# 前缀早期是 AP-，现在改成 Air-（对齐华为 AirEngine 系列的命名风格）；为了让已经刷了
# 旧默认值的设备保配置升级后也能改过来，脚本额外认「AP-／Air-＋四位十六进制」这两种
# 自家产物 —— 老设备上一次算出来的后缀本身就不可信，必须允许覆盖。
hostdir=package/base-files/files/etc/uci-defaults
mkdir -p "$hostdir"
cat > "$hostdir/99_device_hostname" <<'HUD'
#!/bin/sh
# 由 scripts/immortalwrt.sh 注入：首次开机把主机名设成 Air-<WAN 口 MAC 后 4 位>。
# 这个文件被 /etc/init.d/boot 以 source 方式执行（此时 config_generate 已经跑完，
# /etc/config/network 里 board.d 写的东西都在了），不要依赖 bash 语法。

# ---- 只改出厂默认值 -------------------------------------------------------
# 用户自己起的名字不被动。AP-* 与 Air-<四位十六进制> 先放行：这两类是本仓库历史镜像
# 写进去的默认值，等算出本机后缀之后再判断（见下面第二道 case）。
cur="$(uci -q get system.@system[0].hostname || true)"
case "$cur" in
	'' | ImmortalWrt | OpenWrt | openwrt | AP-* | Air-[0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f]) ;;
	*) exit 0 ;;
esac

# ---- MAC 校验 -------------------------------------------------------------
mac=''      # 最终选中：出厂烧录的那颗（本地管理位 = 0）
rescue=''   # 兜底：本地管理位 = 1 的随机 MAC，只有前面全部落空才用它
bad_la=''   # 由 check_mac 置 1，表示候选是随机摇出来的

# 校验 MAC 字符串，顺带认「本地管理位」（第一字节的 0x02）。内核在拿不到出厂 MAC 时
# 就是摇一颗这种 MAC 出来的，拿它算后缀会让主机名每次重启都变，所以标出来备查。
# 0x02 落在第一个字节的低半字节上，也就是这颗 MAC 的第二个十六进制字符，查表即可 ——
# busybox awk 没有 strtonum，各版本 ash 的 $((0x..)) 又不完全一致，别在这儿玩算术。
check_mac() {
	local c="$1" d
	bad_la=''
	case "$c" in
	[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]) ;;
	*) return 1 ;;
	esac
	case "$c" in
	00:00:00:00:00:00 | ff:ff:ff:ff:ff:ff) return 1 ;;
	esac
	d="$(printf '%s' "$c" | cut -c2)"
	case "$d" in
	2 | 3 | 6 | 7 | a | b | e | f | A | B | E | F) bad_la=1 ;;
	esac
	return 0
}

# 收下候选：不是随机 MAC 就直接定；是随机 MAC 就先记进 rescue，等所有正经候选都落空再说
try_mac() {
	check_mac "$1" || return 1
	if [ -n "$bad_la" ]; then
		[ -n "$rescue" ] || rescue="$1"
		return 1
	fi
	mac="$1"
	return 0
}

# ---- 找出 LAN / WAN 两侧各自的接口名 --------------------------------------
# 展开一个接口的成员：桥展开成它的端口列表，其余原样返回。uci get 对 list 选项是
# 一行一个值，所以调用处都当空白分隔的词表用。
dev_members() {
	local want="$1" i name type
	i=0
	while [ "$i" -lt 32 ]; do
		name="$(uci -q get "network.@device[$i].name" || true)"
		if [ "$name" = "$want" ]; then
			type="$(uci -q get "network.@device[$i].type" || true)"
			if [ "$type" = bridge ]; then
				uci -q get "network.@device[$i].ports" || true
			fi
			echo "$name"
			return 0
		fi
		i=$((i + 1))
	done
	echo "$want"
}

collect_side() { # $1 = lan|wan
	local cfg="$1" x
	for x in $(uci -q get "network.$cfg.ifname" || true; uci -q get "network.$cfg.device" || true); do
		dev_members "$x"
	done
}

lan_devs="$(collect_side lan | tr '\n' ' ')"
wan_devs="$(collect_side wan | tr '\n' ' ')"

# 扫 @device 段里 board.d 写好的 macaddr。$1：
#   wan    = 只要 WAN 侧的（正常 1wan+3lan 布局走这条）
#   notlan = 只要不在 LAN 侧的（用户删掉 wan 段、但 @device 还留着时走这条）
#   lan    = 只要 LAN 侧的（最后的手术刀）
scan_devices() {
	local want="$1" i name m
	i=0
	while [ "$i" -lt 32 ]; do
		name="$(uci -q get "network.@device[$i].name" || true)"
		if [ -n "$name" ]; then
			m="$(uci -q get "network.@device[$i].macaddr" || true)"
			if [ -n "$m" ]; then
				case "$want" in
				wan)
					case " $wan_devs " in *" $name "*) try_mac "$m" ;; esac
					;;
				notlan)
					case " $lan_devs " in
					*" $name "*) : ;;
					*) try_mac "$m" ;;
					esac
					;;
				lan)
					case " $lan_devs " in *" $name "*) try_mac "$m" ;; esac
					;;
				esac
				[ -n "$mac" ] && return 0
			fi
		fi
		i=$((i + 1))
	done
	return 1
}

# ---- 按可信度从高到低逐级取值 --------------------------------------------
scan_devices wan
# WAN 段被删了（纯桥 AP 的常见改法）：@device 里那个不属于 LAN 的 macaddr 就是它
[ -n "$mac" ] || scan_devices notlan
# 连 @device 段都被删了：照 board.d 默认的布局直接读 EEPROM（Factory@0x24 = WAN MAC）。
# mtd_get_mac_binary 由 uci_apply_defaults 事先 source 的 /lib/functions/system.sh 提供
[ -n "$mac" ] || {
	if command -v mtd_get_mac_binary >/dev/null 2>&1; then
		try_mac "$(mtd_get_mac_binary Factory 0x24 || true)"
	fi
	true
}
# 退到 LAN 侧 MAC：至少稳定、也仍然每台独有，只是后缀跟 WAN 口对不上
[ -n "$mac" ] || scan_devices lan
# 这块板子在 board.d 里连 macaddr 都没写：最后拿 sysfs 里的物理口 MAC（WAN 侧优先）
[ -n "$mac" ] || for x in $wan_devs $lan_devs eth0 eth1; do
	phys=${x%%.*} # eth0.2 -> eth0
	case "$phys" in '' | br-* | lag* | ifb*) continue ;; esac
	[ -e "/sys/class/net/$phys/bridge" ] && continue
	try_mac "$(cat "/sys/class/net/$phys/address" 2>/dev/null || true)" && break
done
# 全程只捞到随机 MAC：聊胜于无，至少比算不出后缀强（本脚本返回非 0 会留着下次再试）
[ -n "$mac" ] || mac="$rescue"
[ -n "$mac" ] || exit 1

suffix="$(printf '%s' "$mac" | tr -d ':' | tr 'a-f' 'A-F' | tail -c 4)"
[ "${#suffix}" -eq 4 ] || exit 1

name="Air-$suffix"
# 第二道判断：先前放行的 AP-* 只认后缀跟本机 MAC 对得上的那一个，才升级成 Air-<后缀>；
# 后缀对不上说明是用户自己起的名字，照旧不动。Air-<四位十六进制> 一律覆盖 —— 上一批
# 镜像用 eth0 那颗随机 MAC 算过后缀，不覆盖的话设备重启一次主机名就跟配置差一次。
case "$cur" in
	'' | ImmortalWrt | OpenWrt | openwrt | "AP-$suffix" | "Air-$suffix" | Air-[0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f]) ;;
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

# 软件 QoS（SQM/CAKE）和软件 flow offload 已经从配置里拆掉，MT7981 的转发交给它自己的
# PPE（硬件 NAT，kmod-mediatek_hnat）；限速也不再靠 CAKE，要不要整形见下面那段说明。
# 驱动里 hook_toggle（硬件 NAT）和 qos_toggle（硬件 QoS）默认都是 0，真正的开关由
# mtkhqos_util 的 /sbin/mtkhqos 在开机时按 /etc/config/mtkhqos 往 /sys/kernel/debug/hnat/*
# 里写，所以「想改出厂默认」就是改这份随包配置 —— 和上面改 config_generate 同一种做法。
#
# 为什么用改文件而不是塞 uci-defaults：uci-defaults 每次刷机都会再跑一遍，会把用户自己
# 调过的值又拍回默认值；改随包配置只影响镜像里的那份出厂默认，sysupgrade 会把它当
# conffile 保留，用户改过一次就再也不被覆盖。
#
# 上游这份文件写的是 `config 'global'` —— 老式语法，uci 把它看成「类型为 global 的匿名段」
# （uci show 里是 mtkhqos.@global[0]，真名是一串哈希），而 /sbin/mtkhqos 取值按**名字**查
# （config_get hqos global hqos 0），于是永远查不到：option hqos、option schX_* 全部作废，
# 各选项只能吃到脚本里的兜底默认（hnat=1、hqos=0），连 `uci set mtkhqos.global.hqos=1`
# 都只会回一句 Invalid argument（真机 2026-12-05 实测）。所以这里只把段声明改成具名的
# `config global 'global'`，一个值都不动，包自带的 hnat=1 / hqos=0 原样保留。
#
# 出厂为什么留 hqos=0：早先那次「默认打开硬件整形」的改写其实是空操作（原因如上），这次
# 修好段名后重新判断一遍，结论还是不开 —— /sbin/mtkhqos 走 hqos=1 分支时会顺手
# `echo 1 > /proc/sys/net/bridge/bridge-nf-call-iptables`（它要靠 iptables 打 mark 才能把帧
# 分进 16 个 txq），对 br-lan 上挂着 eth0.1/eth0.2/ra0/rax0 的纯桥 AP 等于每帧桥接流量都
# 要再进一遍 iptables；qdma_schX 还会拿 schX_bw 当上限压住端口带宽（单位 Kbps，填线速等于
# 没限速）。硬件 NAT 是白捡的（PPE 代抄转发，桥接流量真的会进 PPE 绑定表），硬件整形是主动
# 限速，AP 上一般不想要，所以保持关；要整形的人按 README 里那两行 uci 打开就行。
hqos_cfg=package/mtk/applications/mtkhqos_util/files/mtkhqos.config
if [ ! -f "$hqos_cfg" ]; then
	# 包被上游挪走属于「知道就行」：固件照样能跑，只是维持上游那个「option 读不到、
	# 只有硬件 NAT」的形态
	echo "::warning title=硬件 HQoS 段名未修正::找不到 $hqos_cfg，/sbin/mtkhqos 仍会忽略 option hqos/schX_*（只有硬件 NAT offload）" >&2
else
	# 校验只盯「行的形状」，不盯具体数值：已经改过（脚本手工重跑、CI 复用工作区）就什么
	# 都不做；新形状老形状都没有，说明上游又改了写法。宁可报错，也别静默留下一份
	# 「以为开了整形其实没开」的固件（和 CONFIG_CHECK 用 strict 同一个取向）。
	grep -qE "^config global 'global'$" "$hqos_cfg" || {
		grep -qE "^config 'global'$" "$hqos_cfg" || {
			echo "::error title=硬件 HQoS 段名未修正::$hqos_cfg 里找不到预期的 config 'global'，上游写法可能变了，请同步更新 scripts/immortalwrt.sh" >&2
			exit 1
		}
		sed -i "s/^config 'global'$/config global 'global'/" "$hqos_cfg"
		grep -qE "^config global 'global'$" "$hqos_cfg" || {
			echo "::error title=硬件 HQoS 段名未修正::$hqos_cfg 改写后仍然读不到具名段" >&2
			exit 1
		}
	}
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

# Turbo ACC（luci-app-turboacc-mtk，LuCI 里的「网络加速」）同样拆掉了，它留在 /etc 的三处
# 残渣也会被 sysupgrade 当 conffile 保留：自己的 /etc/config/turboacc、它的 init 替我们写进
# firewall defaults 段的 fullcone、以及 ucitrack 里那条「改 firewall 就顺带重启 turboacc」。
# mtkhqos 的段名迁移也放这个脚本里：构建期改的是镜像里那份出厂默认，但老设备保留配置升级时
# 拿到的是自己那份匿名段配置，只认得 @global[0] 这种按类型的写法，只能开机时改名。
cat > "$hostdir/99_drop_turboacc_config" <<'DTC'
#!/bin/sh
# 由 scripts/immortalwrt.sh 注入：清掉 Turbo ACC 拆包后的残留配置，并把 mtkhqos 的匿名段
# 改名成 global —— /sbin/mtkhqos 是按名字取值的，不改名 option hqos/schX_* 永远读不到。
rm -f /etc/config/turboacc
[ ! -e /etc/config/turboacc ] || exit 1

# 选项本来就不存在时 uci delete 会报错，这里忽略掉（下面靠读回判断结果，不靠它的返回码）。
uci -q delete firewall.@defaults[0].fullcone || true
uci -q delete ucitrack.@turboacc[-1] || true
uci commit firewall
uci commit ucitrack

if [ -f /etc/config/mtkhqos ] && [ -z "$(uci -q get mtkhqos.global)" ]; then
	uci -q rename "mtkhqos.@global[0]=global" && uci commit mtkhqos
fi

# 全部确认干净才返回 0，本脚本才会被 uci-defaults 删掉；否则下次开机再试一遍。
[ ! -f /etc/config/mtkhqos ] || [ -n "$(uci -q get mtkhqos.global)" ]
DTC
chmod 755 "$hostdir/99_drop_turboacc_config"

# Web 登录页高仿华为企业路由（AR / AirEngine 系列）的管理界面。主题没编进固件时
# 这个脚本自己会跳过，所以两条工作流都能直接调；细节和取舍见它开头的注释。
"$script_dir/argon-huawei-login.sh"
