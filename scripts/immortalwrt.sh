#!/usr/bin/env bash
# HONOR FUR-602（MediaTek MT7981 / Filogic 820）定制脚本。
#
# 由 .github/workflows/Immortalwrt-MT7981-6.18.yml 的 "Customize" 步骤在 make defconfig 之前
# 执行，所以这里先修正源码树里的 .config，再注入 package/base-files/files/ 下的文件。
# set -e 是必需的：CI 直接调用本脚本，否则中间步骤失败会被静默忽略。
set -euo pipefail

# 只能在源码根执行（工作流会先 cd "$OPENWRT_PATH" 再按绝对路径调用）：在 CI 仓库根手跑会
# 当场新建出一堆 package/base-files/files/… 空目录，静默且难查。
if [ ! -d package/base-files/files ]; then
	echo "$0: 请在 OpenWrt/ImmortalWrt 源码根目录执行（找不到 package/base-files/files）" >&2
	exit 1
fi

# 上游 default-settings-chn 只安装中文初始化脚本，但它继承的
# default-settings 依赖会把 uhttpd 版 luci 拉进来。精确改写这个子包的依赖，
# 保留中文初始化功能，同时让 nginx 提供 LuCI Web 服务。
default_settings_makefile=package/emortal/default-settings/Makefile
if [ ! -f "$default_settings_makefile" ]; then
	echo "$0: 找不到 $default_settings_makefile，拒绝在未知源码结构上继续" >&2
	exit 1
fi
if grep -Fq '  DEPENDS:=+default-settings +@LUCI_LANG_zh_Hans +luci-i18n-base-zh-cn' "$default_settings_makefile"; then
	sed -i 's/^  DEPENDS:=+default-settings +@LUCI_LANG_zh_Hans +luci-i18n-base-zh-cn$/  DEPENDS:=+@LUCI_LANG_zh_Hans +luci-i18n-base-zh-cn/' "$default_settings_makefile"
elif ! grep -Fq '  DEPENDS:=+@LUCI_LANG_zh_Hans +luci-i18n-base-zh-cn' "$default_settings_makefile"; then
	echo "$0: default-settings-chn 依赖声明与已验证源码不一致，拒绝猜测修改" >&2
	exit 1
fi

# 只关闭会引入 uhttpd 的完整 LuCI 默认包，保留 default-settings-chn 的中文初始化脚本。
for package in default-settings luci luci-light uhttpd uhttpd-mod-ubus; do
	awk -v key="CONFIG_PACKAGE_${package}" '
		$0 == key "=y" || $0 == key "=m" || $0 == "# " key " is not set" { next }
		{ print }
	' .config > .config.nginx && mv .config.nginx .config
	printf '# CONFIG_PACKAGE_%s is not set\n' "$package" >> .config
done
awk -v key="CONFIG_PACKAGE_default-settings-chn" '
	$0 == key "=y" || $0 == key "=m" || $0 == "# " key " is not set" { next }
	{ print }
' .config > .config.nginx && mv .config.nginx .config
printf 'CONFIG_PACKAGE_default-settings-chn=y\n' >> .config

# 默认主机名 = AirE-<WAN 口 MAC 后 4 位>：每台独有，与机身铭牌一致。
#
# 不能用 LAN 口 MAC —— 这块板 u-boot 的 ethaddr 是自己摇出来的（本地管理位为 1），内核拿不到
# 出厂 MAC，只能给 CPU 口 eth0 再摇一颗随机 MAC，后缀会跟着每次重启一起变（真机一度叫
# Air-1784）。稳定那颗在 Factory 分区：WAN @0x24、LAN @0x2a。board.d 没有 fur-602 分支、
# DTS 也没写 MAC 的 nvmem cell，所以下面第 3 级 mtd_get_mac_binary Factory 0x24 才是实际生效
# 的那级，前两级只是留给 DTS 补上 cell 或用户自填 macaddr 的情况。
#
# MAC 只能首次开机现算，所以塞一个 uci-defaults 脚本：config_generate 之后 source，返回 0
# 就自删 —— 只生效一次。前缀换过三代（AP- → Air- → AirE-），旧形状照样认，保配置升级也改得过来。
hostdir=package/base-files/files/etc/uci-defaults
mkdir -p "$hostdir"
cat > "$hostdir/99_device_hostname" <<'HUD'
#!/bin/sh
# 由 scripts/immortalwrt.sh 注入：首次开机把主机名设成 AirE-<WAN 口 MAC 后 4 位>。
# 本文件被 /etc/init.d/boot 以 source 方式执行（board.d 已经跑过），不要用 bash 语法。

# 只改出厂默认值，用户自己起的名字不动。AP-* 与 Air-/AirE-<四位十六进制> 是本仓库旧镜像的
# 默认形状，先放行，等算出本机后缀后再判（见下面第二道 case）。
cur="$(uci -q get system.@system[0].hostname || true)"
case "$cur" in
	'' | ImmortalWrt | OpenWrt | openwrt | AP-* | Air-[0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f] | AirE-[0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f]) ;;
	*) exit 0 ;;
esac

# ---- MAC 校验 -------------------------------------------------------------
mac=''      # 最终选中：出厂烧录的那颗（本地管理位 = 0）
rescue=''   # 兜底：本地管理位 = 1 的随机 MAC，只有前面全部落空才用它
bad_la=''   # 由 check_mac 置 1，表示候选是随机摇出来的

# 校验 MAC 字符串，顺带认「本地管理位」（第一字节的 0x02 = 这颗 MAC 的第二个十六进制字符）：
# 内核拿不到出厂 MAC 时就摇一颗这种 MAC，拿它算后缀主机名每次重启都变。查表不算术 ——
# busybox awk 没有 strtonum，各版本 ash 的 $((0x..)) 也不一致。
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
# 展开一个接口的成员：桥展开成端口列表，其余原样返回（uci get 对 list 一行一个值）。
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
# 第二道判断：先前放行的 AP-* 只认后缀与本机 MAC 对得上的那一个才升级；后缀对不上说明是用户
# 自己起的名字，不动。Air-/AirE-<四位十六进制> 一律覆盖 —— 旧镜像的后缀是拿 eth0 随机 MAC 算的。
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
# 本次开机就生效；写失败不算失败，紧随其后的 reload_config 会再从已 commit 的配置应用一次
echo "$name" >/proc/sys/kernel/hostname 2>/dev/null || true

exit 0
HUD
chmod 755 "$hostdir/99_device_hostname"
