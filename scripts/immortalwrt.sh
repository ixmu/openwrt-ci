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

# 默认主机名 = AP-<MAC 后 4 位>（取物理 LAN 口 MAC，也就是机身铭牌上那个）。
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

# Web 登录页高仿华为企业路由（AR / AirEngine 系列）的管理界面。主题没编进固件时
# 这个脚本自己会跳过，所以两条工作流都能直接调；细节和取舍见它开头的注释。
"$script_dir/argon-huawei-login.sh"
