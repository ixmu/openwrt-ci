#!/usr/bin/env bash
# ImmortalWrt MT7981 定制脚本，由工作流在 make defconfig 之前执行。
# 必须显式 set -e：脚本由 CI 直接调用，否则中间的 rm/git clone 失败会被静默忽略，
# 只有最后一条命令的返回值才会决定这一步成败。
set -euo pipefail

# 升级固件时保留 owut 的自定义文件
conf=package/base-files/files/etc/sysupgrade.conf
# 路径自己补齐：源码树里没有这个文件时（换分支、换 fork）不要整脚本挂掉
mkdir -p "$(dirname "$conf")"
grep -qxF '/etc/owut.d/' "$conf" 2>/dev/null || echo '/etc/owut.d/' >>"$conf"

# 默认主机名 = AP-<MAC 后 4 位>（取 LAN 口 MAC，也就是机器铭牌上那个）。
# MAC 是每台设备独有的，只能等设备第一次开机时算，不能编译进镜像，所以这里塞一个
# /etc/uci-defaults 脚本：/etc/init.d/boot 在 config_generate 之后会按文件名顺序
# source 这些文件，返回 0 就把它删掉 —— 于是只在首次开机生效一次。
hostdir=package/base-files/files/etc/uci-defaults
mkdir -p "$hostdir"
cat > "$hostdir/99_ap_hostname" <<'HUD'
#!/bin/sh
# 由 scripts/immortalwrt.sh 注入：首次开机把主机名设成 AP-<LAN MAC 后 4 位>。
# 这个文件会被 /etc/init.d/boot 以 source 方式执行，不要依赖 bash 语法。

# 只改出厂默认值：用户自己改过的名字、或者已经改过一次，都不再动。
# || true：uci -q 在选项不存在时返回非 0，别让取值失败把整个脚本带崩（脚本是被 source 的）
cur="$(uci -q get system.@system[0].hostname || true)"
case "$cur" in
	'' | ImmortalWrt | OpenWrt | openwrt) ;;
	*) exit 0 ;;
esac

# mt7981 上 lan 是 eth0 或 eth0.1（honor fur-602 用 VLAN），板子换了也不用改这里。
lan_ifs="$(uci -q get network.lan.ifname || true)"
[ -n "$lan_ifs" ] || lan_ifs='eth0 eth1'

mac=''
for iface in $lan_ifs eth0 eth1; do
	# VLAN/桥在开机这会儿可能还没建出来，顺带试一次去掉 .N 的物理母设备
	for dev in "$iface" "${iface%%.*}"; do
		[ -f "/sys/class/net/$dev/address" ] || continue
		cand="$(cat "/sys/class/net/$dev/address" 2>/dev/null || true)"
		case "$cand" in
			'' | 00\:00\:00\:00\:00\:00 | ff\:ff\:ff\:ff\:ff\:ff) continue ;;
		esac
		mac="$cand"
		break 2
	done
done

# 一个能用的 MAC 都没读到（驱动还没起？）：返回非 0，脚本留着下次开机再试
[ -n "$mac" ] || exit 1

suffix="$(printf '%s' "$mac" | tr -d ':' | tr 'a-f' 'A-F' | tail -c 4)"
[ "${#suffix}" -eq 4 ] || exit 1

name="AP-$suffix"
uci set "system.@system[0].hostname=$name"
uci commit system
# 写没写进去要确认一下，否则这条脚本会被当成功删掉，改动反而丢了
[ "$(uci -q get system.@system[0].hostname)" = "$name" ] || exit 1
# 本次开机就生效，不用等重启才在提示符上看到新名字；写失败也不算失败，
# 紧随其后的 reload_config 会从已 commit 的配置里再应用一次
echo "$name" >/proc/sys/kernel/hostname 2>/dev/null || true

exit 0
HUD
chmod 755 "$hostdir/99_ap_hostname"
