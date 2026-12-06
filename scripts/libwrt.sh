#!/usr/bin/env bash
# LiBwrt 6.12 定制脚本，由工作流在 make defconfig 之前执行（原因同上，必须 set -e）。
set -euo pipefail

# 用 NONGFAH 的版本替换仓库自带的 athena LED 插件
rm -rf package/emortal/luci-app-athena-led
git clone --depth=1 https://github.com/NONGFAH/luci-app-athena-led package/luci-app-athena-led
chmod +x package/luci-app-athena-led/root/etc/init.d/athena_led \
         package/luci-app-athena-led/root/usr/sbin/athena-led

# Argon 主题改用上游 master 的浅克隆：完整克隆要拉全量历史，CI 里纯属浪费时间和空间
rm -rf package/themes/luci-theme-argon
git clone --depth=1 https://github.com/jerrykuku/luci-theme-argon.git package/themes/luci-theme-argon

# Argon 主题的登录页清理：不显示 logo、主机名和底部那块「Powered by LuCI / ArgonTheme /
# 发行版版本」。必须在上面的 clone 之后调用 —— clone 会把整个 package/themes/luci-theme-argon
# 先 rm -rf 掉，早改一步改动就没了。argon 用的是 master（3.x）：共用 <head> 在
# ucode/template/themes/argon/head.ut 里，注入的 <link> 包在 {% if (is_login): %} 内，
# 后台管理页外观一点都不动。开关在脚本自己手里：.config 里没有 CONFIG_PACKAGE_luci-theme-argon
# 就整个空操作；configs/ipq60xx-6.12.config 是 =y，所以每次构建都会动手。
script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
"$script_dir/argon-login-clean.sh"
