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
