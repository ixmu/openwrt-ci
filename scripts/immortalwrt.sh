#!/usr/bin/env bash
# HONOR FUR-602 (MediaTek MT7981 / Filogic 820) 定制脚本。
#
# 由 .github/workflows/Immortalwrt-MT7981-6.6.yml 的 "Customize" 步骤在
# `make defconfig` **之前**执行，因此这里只能改源码树里的文件（往
# package/base-files/files/ 下塞东西），不要碰 .config —— 那份在 configs/ 里。
#
# 必须显式 set -e：脚本由 CI 直接调用，否则中间任何一步失败都会被静默忽略，
# 只有最后一条命令的返回值才会决定这一步成败。
set -euo pipefail

# 本脚本用相对路径写进 OpenWrt 源码树，所以只能在源码根执行（工作流会先
# cd "$OPENWRT_PATH" 再按绝对路径调用它）。早先有人在 CI 仓库根目录手跑过一次，
# 结果当场新建出一堆 package/base-files/files/... 空目录，静默且难查，这里加一道守卫。
if [ ! -d package/base-files/files ]; then
	echo "$0: 请在 OpenWrt/ImmortalWrt 源码根目录执行（找不到 package/base-files/files）" >&2
	exit 1
fi

# 默认主机名 = AirE-<MAC 后 4 位>，MAC 取 **WAN 口** 那颗（设备的机身铭牌、网管台账上
# 登记的都是 WAN 侧 MAC，且每台设备独有）。
#
# 为什么不用 LAN 口 MAC：mt7981 这块板的 u-boot 环境里 ethaddr 是它自己摇出来的
# （真机 u-boot-env: ethaddr=2a:36:af:60:48:a9，本地管理位为 1），内核因此拿不到出厂
# MAC，只好给交换机 CPU 口 eth0 再摇一个（dmesg: generated random MAC address
# c6:ad:6a:b0:17:84）—— eth0 的 MAC 每次开机都不同。上一版按「物理 LAN 口」取的就是
# 它，结果后缀跟着每次重启一起变（真机一度叫 Air-1784）。稳定的那颗在 Factory 分区里：
# WAN 侧 Factory@0x24 = 08:84:fb:0e:2a:a4（本例后缀 2AA4）、LAN 侧 Factory@0x2a =
# 08:84:fb:0e:2a:a3，都是烧死的、每台独有；取 WAN 侧顺带就绕开了随机 MAC 这个坑。
# 注意 board.d/02_network 的 mediatek_setup_macs() 里【没有】fur-602 分支，DTS 的交换
# 端口也没写 MAC 的 nvmem cell（整机只有 label-mac-device = &gmac0），所以这台机器首次
# 开机时 network.@device 里根本没有 macaddr 可抄：下面取值顺序的第 1、2 级必然落空，
# 实际生效的是第 3 级 mtd_get_mac_binary Factory 0x24。前两级是留给 DTS 哪天补上
# nvmem cell、或用户自己给 wan 段写了 macaddr 的情况，别当成 fur-602 的正常路径。
#
# MAC 只能等设备第一次开机时算，不能编译进镜像，所以这里塞一个 /etc/uci-defaults
# 脚本：/etc/init.d/boot 先跑 config_generate（board.d 就是在这儿写 /etc/config/network），
# 之后才按文件名顺序 source 这些脚本，返回 0 就把它删掉 —— 于是只生效一次。
#
# 前缀换过三代：AP- → Air- → 现在的 AirE-。为了让已经刷了旧默认值的设备保配置升级后也能
# 改过来，脚本额外认「AP-／Air-／AirE-＋四位十六进制」这几类自家产物 —— 老设备上一次算出来
# 的后缀本身就不可信（早期取的是 eth0 那颗每次重启都变的随机 MAC），必须允许覆盖。AP- 只放行
# 「AP-＋本机后缀」那一个，免得把用户自己起的 AP-XXYY 一起拍掉；两道判断的区别见下面两处 case。
hostdir=package/base-files/files/etc/uci-defaults
mkdir -p "$hostdir"
cat > "$hostdir/99_device_hostname" <<'HUD'
#!/bin/sh
# 由 scripts/immortalwrt.sh 注入：首次开机把主机名设成 AirE-<WAN 口 MAC 后 4 位>。
# 这个文件被 /etc/init.d/boot 以 source 方式执行（此时 config_generate 已经跑完，
# /etc/config/network 里 board.d 写的东西都在了），不要依赖 bash 语法。

# ---- 只改出厂默认值 -------------------------------------------------------
# 用户自己起的名字不被动。AP-* 与 Air-/AirE-<四位十六进制> 先放行：这几类是本仓库历史镜像
# 写进去的默认值，等算出本机后缀之后再判断（见下面第二道 case）。
cur="$(uci -q get system.@system[0].hostname || true)"
case "$cur" in
	'' | ImmortalWrt | OpenWrt | openwrt | AP-* | Air-[0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f] | AirE-[0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f]) ;;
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

name="AirE-$suffix"
# 第二道判断：先前放行的 AP-* 只认后缀跟本机 MAC 对得上的那一个，才升级成 AirE-<后缀>；
# 后缀对不上说明是用户自己起的名字，照旧不动。Air-/AirE-<四位十六进制> 一律覆盖 —— 前一批
# 镜像用 eth0 那颗随机 MAC 算过后缀，不覆盖的话设备重启一次主机名就跟配置差一次；而前缀本身
# 换过两次，认旧形状才能让保配置升级的设备也跟上。
case "$cur" in
	'' | ImmortalWrt | OpenWrt | openwrt | "AP-$suffix" | "Air-$suffix" | "AirE-$suffix" | Air-[0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f] | AirE-[0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f]) ;;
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

# Argon 主题的登录页清理：不显示 logo、主机名和底部那块「Powered by LuCI / ArgonTheme /
# 发行版版本」。它改的是 luci feed 里的主题目录（./scripts/feeds install 已经跑过，软链
# package/feeds/luci/luci-theme-argon 在的），和上面那份 uci-defaults 互不相干，放最后。
# 开关在脚本自己手里：.config 里没有 CONFIG_PACKAGE_luci-theme-argon=y 就整个空操作；
# configs/mt7981-6.6.config 是 =y，所以每次构建都会动手。24.10 这一支的 argon 是 ucode
# 移植版 2.4.3（没有 head.ut，整个 <head> 在 header_login.ut 里），走脚本里那条分支。
# 没补上就 ::error 停建 —— 宁可构建红，也别让「登录页不暴露主机名和版本号」悄悄失效。
script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
"$script_dir/argon-login-clean.sh"
