#!/usr/bin/env bash
# NETGEAR R6800（MediaTek MT7621）定制脚本。
#
# 工作流在 make defconfig 之前调用本脚本。脚本只处理已经确认的 nginx LuCI 依赖，
# 不注入 FUR-602 专属的主机名逻辑，也不改变 R6800 的设备镜像定义。
set -euo pipefail

if [ ! -d package/base-files/files ]; then
	echo "$0: 请在 OpenWrt/ImmortalWrt 源码根目录执行（找不到 package/base-files/files）" >&2
	exit 1
fi

default_settings_makefile=package/emortal/default-settings/Makefile
if [ ! -f "$default_settings_makefile" ]; then
	echo "$0: 找不到 $default_settings_makefile，拒绝在未知源码结构上继续" >&2
	exit 1
fi

# default-settings-chn 上游默认依赖完整 luci，完整 luci 会带入 uhttpd。
# 保留中文初始化脚本，改为只依赖中文语言选择和 base 翻译包，让 nginx 提供 LuCI。
if grep -Fq '  DEPENDS:=+default-settings +@LUCI_LANG_zh_Hans +luci-i18n-base-zh-cn' "$default_settings_makefile"; then
	sed -i 's/^  DEPENDS:=+default-settings +@LUCI_LANG_zh_Hans +luci-i18n-base-zh-cn$/  DEPENDS:=+@LUCI_LANG_zh_Hans +luci-i18n-base-zh-cn/' "$default_settings_makefile"
elif ! grep -Fq '  DEPENDS:=+@LUCI_LANG_zh_Hans +luci-i18n-base-zh-cn' "$default_settings_makefile"; then
	echo "$0: default-settings-chn 依赖声明与已验证源码不一致，拒绝猜测修改" >&2
	exit 1
fi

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
