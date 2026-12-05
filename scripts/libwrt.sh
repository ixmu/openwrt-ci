#!/usr/bin/env bash
# LiBwrt 6.12 定制脚本，由工作流在 make defconfig 之前执行（原因同上，必须 set -e）。
set -euo pipefail

# 同 argon 主题的登录页样式文件在本脚本同级目录，先把它定位出来
script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)

# 用 NONGFAH 的版本替换仓库自带的 athena LED 插件
rm -rf package/emortal/luci-app-athena-led
git clone --depth=1 https://github.com/NONGFAH/luci-app-athena-led package/luci-app-athena-led
chmod +x package/luci-app-athena-led/root/etc/init.d/athena_led \
         package/luci-app-athena-led/root/usr/sbin/athena-led

# Argon 主题改用上游 master 的浅克隆：完整克隆要拉全量历史，CI 里纯属浪费时间和空间
rm -rf package/themes/luci-theme-argon
git clone --depth=1 https://github.com/jerrykuku/luci-theme-argon.git package/themes/luci-theme-argon

# 登录页改高仿华为企业路由风格。必须放在上面的浅克隆之后：这个脚本要在已存在的
# 主题目录里插 <link>，否则 package/themes/luci-theme-argon 还不存在。
"$script_dir/argon-huawei-login.sh"
