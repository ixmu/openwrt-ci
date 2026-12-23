#!/usr/bin/env bash
# LiBwrt 6.12 定制脚本，由工作流在 make defconfig 之前执行（原因同上，必须 set -e）。
set -euo pipefail

# LiBwrt 的 qualcommax 默认包列表显式加入 luci，include/target.mk 还加入
# default-settings-chn；后者会再 select luci。只删完整 token，不能误伤
# luci-app-*、luci-nginx 等包名。
remove_default_package() {
	local file="$1" package="$2"
	sed -i -E "s/(^|[[:space:]])${package}([[:space:]]|$)/\\1\\2/g" "$file"
}

remove_default_package target/linux/qualcommax/Makefile luci
remove_default_package include/target.mk luci
remove_default_package include/target.mk default-settings-chn

# 防止旧配置或源码默认值重新拉入 uhttpd 版 luci。
for package in default-settings default-settings-chn luci luci-light uhttpd uhttpd-mod-ubus; do
	awk -v key="CONFIG_PACKAGE_${package}" '
		$0 == key "=y" || $0 == key "=m" || $0 == "# " key " is not set" { next }
		{ print }
	' .config > .config.nginx && mv .config.nginx .config
	printf '# CONFIG_PACKAGE_%s is not set\n' "$package" >> .config
done

# 用 NONGFAH 的版本替换仓库自带的 athena LED 插件
rm -rf package/emortal/luci-app-athena-led
git clone --depth=1 https://github.com/NONGFAH/luci-app-athena-led package/luci-app-athena-led
chmod +x package/luci-app-athena-led/root/etc/init.d/athena_led \
         package/luci-app-athena-led/root/usr/sbin/athena-led

# Argon 主题改用上游 master 的浅克隆：完整克隆要拉全量历史，CI 里纯属浪费时间和空间
rm -rf package/themes/luci-theme-argon
git clone --depth=1 https://github.com/jerrykuku/luci-theme-argon.git package/themes/luci-theme-argon
