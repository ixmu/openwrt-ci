#!/usr/bin/env bash
# 让 Argon 主题的 Web 登录页高仿华为企业路由（AR / AirEngine 系列）的管理界面。
#
# 用法：在 OpenWrt 源码树根目录下执行（和 scripts/immortalwrt.sh 一样的调用时机，
# 即 cp .config 之后、make defconfig 之前）。两条工作流的 diy 脚本都会调用它。
#
#   "$script_dir/argon-huawei-login.sh"
#
# 只有 .config 里真的开了 CONFIG_PACKAGE_luci-theme-argon 才会动手：主题没装时
# 这套改动整个是空操作。要改外观只需要改同目录下的 argon-huawei-login.css。
#
# 实现思路是「只加样式、少动结构」：把 argon-huawei-login.css 拷进主题的 htdocs，
# 再往登录页用到的模板里插一行 <link>。这样 argon 自带的登录页 DOM（表单、插件
# 二次认证、错误提示、版本页脚）全部原样保留，上游改了布局也只是样式错位，不会
# 把登录功能改坏。两个大版本都要照顾：
#
#   argon 2.x  ImmortalWrt 21.02 的 feeds 版本（2.3.1），lua 模板 luasrc/view/*.htm，
#              样式在 htdocs/luci-static/argon/css/cascade.css
#   argon 3.x  jerrykuku 的 master（LiBwrt 6.x 用浅克隆塞进 package/themes/），
#              ucode 模板 ucode/template/themes/argon/*.ut，样式在 css/base.css
#
# 因此模板文件按「存在哪个就补哪个」处理，两个都在就两个都补（运行时用哪套取决于
# LuCI 版本，补全才不会因为走了另一套而漏掉样式）。
#
# 调用方：现在只有 LiBwrt-IPQ60XX-6.12（scripts/libwrt.sh 浅克隆的 argon master，走 .ut）。
# ImmortalWrt 24.10 这一支以前也调（当时是 21.02 feeds 的 argon 2.3.1，走 .htm），`16346b2`
# 精简 diy 脚本时去掉了调用，于是 MT7981 固件里装着的 argon 主题回到原版登录页外观。
# 要接回来：在 scripts/immortalwrt.sh 里加一行调用，并把本脚本和同名 css 加回那条工作流的
# on.push.paths。两边都用 .config 里的 CONFIG_PACKAGE_luci-theme-argon 当开关，没装主题就
# 整个空操作，所以「装了 argon 就有同一套华为风登录页」这条对调用它的固件都成立。
set -euo pipefail

# ---------------------------------------------------------------- 前置检查 ---
# diy 脚本都是在源码树根目录里跑的，.config 是工作流刚 cp 进来的那份
if [ ! -f .config ]; then
	echo "::error title=找不到 .config::argon 登录页补丁需在 OpenWrt 源码树根目录执行（当前是 $(pwd)）" >&2
	exit 1
fi

# 主题没编进固件就什么都不做。=m 也算装（会被依赖拉进固件包列表）
if ! grep -Eq '^CONFIG_PACKAGE_luci-theme-argon=[ym]$' .config; then
	echo "未启用 luci-theme-argon，跳过华为用户端登录页样式"
	exit 0
fi

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
style_src="$script_dir/argon-huawei-login.css"
if [ ! -f "$style_src" ]; then
	echo "::error title=缺少样式文件::找不到 $style_src（仓库里的 scripts/argon-huawei-login.css）" >&2
	exit 1
fi

# 给 ?v= 用的版本号：取样式内容的哈希。不管这一步的话，LuCI 的 luci.mk（SubstituteVersion，
# 只 find *.htm）会把模板里每个 `<%=media%>/….css">` 统一追加成 `?v=$(PKG_VERSION)`：真机上
# 那行 huawei-login.css?v=2.3.1 就是这么来的。主题包版本几乎不动，刷机后 URL 一个字都不变，
# 浏览器于是继续端旧 CSS。我们先把 ?v= 写死之后，那条 sed 的正则反而匹配不上了（它要求 URL
# 以 .css 收尾），不会被二次追加；哈希只随外观变 —— 没动外观 URL 不变（缓存继续生效），改过
# 一笔立刻变。argon 2.x 的 lua 模板没有求值能力，只能在打补丁这一步写成字面量。
style_ver=$(sha256sum "$style_src" 2>/dev/null | awk '{print substr($1, 1, 12)}' || true)
if [ -z "$style_ver" ]; then
	style_ver=$(stat -c %Y "$style_src" 2>/dev/null || echo 0)
fi

# ---------------------------------------------------------- 找出主题目录 ---
# 常见落点逐个试：手工浅克隆、feeds 安装出来的符号链接、主题在 luci 仓库里的原始位置。
# 用 -d 判断（会跟符号链接），feeds install 生成的是链接目录。
dirs=''
for c in package/themes/luci-theme-argon \
	package/feeds/luci/luci-theme-argon \
	package/feeds/packages/luci-theme-argon \
	package/luci/themes/luci-theme-argon; do
	[ -d "$c" ] && dirs="$dirs
$c"
done

if [ -z "${dirs//[[:space:]]/}" ]; then
	# 上面都没中就扫一遍（-type l 也要：feeds 的包目录是符号链接，find 默认不跟进目录）
	found=$(find package -maxdepth 6 -name luci-theme-argon \( -type d -o -type l \) -print 2>/dev/null || true)
	dirs=${dirs}$'\n'$found
fi

# 去重（候选目录和 find 的结果可能指向同一个真实目录）。
# 用 awk 而不是 grep -v 丢掉空行：grep 一行都没选中的时候返回 1，会被 pipefail 当成失败。
targets=$(printf '%s\n' "$dirs" | awk 'NF' | while IFS= read -r d; do
	realpath "$d" 2>/dev/null || printf '%s\n' "$d"
done | LC_ALL=C sort -u)

if [ -z "$targets" ]; then
	echo "::error title=找不到 luci-theme-argon::.config 里开了 CONFIG_PACKAGE_luci-theme-argon，但在 package/ 下没找到主题目录，可能是 feeds 没装或上游挪了路径，请同步更新 $0" >&2
	exit 1
fi

# ---------------------------------------------------------------- 逐个打补丁 ---
snippet=$(mktemp)
trap 'rm -f "$snippet"' EXIT

patched=''
while IFS= read -r theme; do
	[ -n "$theme" ] || continue

	cssdir="$theme/htdocs/luci-static/argon/css"
	if [ ! -d "$cssdir" ]; then
		echo "::warning title=跳过 $theme::目录里没有 htdocs/luci-static/argon/css，不像完整的 argon 主题"
		continue
	fi

	# 样式文件本身：整文件覆盖，天然幂等。
	cp "$style_src" "$cssdir/huawei-login.css"
	chmod 0644 "$cssdir/huawei-login.css"

	linked=''

	# --- argon 3.x：ucode 模板 ---
	# head.ut 是登录页和后台共用的 <head>，所以包一层 is_login 判断，后台完全不沾。
	# .ut 落在 luci.mk SubstituteVersion 的范围之外（它只 find *.htm），版本号同样用上面
	# 算好的内容哈希，和主题自己给 base.css 那串 mtime-ctime-size 各管各的。
	head_ut="$theme/ucode/template/themes/argon/head.ut"
	if [ -f "$head_ut" ]; then
		anchor='<!-- Stylesheets -->'
		if grep -qF 'huawei-login.css' "$head_ut"; then
			linked=yes
		elif [ "$(grep -cF "$anchor" "$head_ut")" = 1 ]; then
			cat >"$snippet" <<UTPL
	{% if (is_login): %}
	<link rel="stylesheet" href="{{ media }}/css/huawei-login.css?v=$style_ver">
	{% endif %}
UTPL
			sed -i "\|$anchor|r $snippet" "$head_ut"
			grep -qF 'huawei-login.css' "$head_ut" || {
				echo "::error title=登录页样式未生效::$head_ut 插入 <link> 失败" >&2
				exit 1
			}
			linked=yes
		else
			echo "::error title=登录页样式未生效::$head_ut 里找不到唯一的 $anchor 锚点，argon 模板结构可能变了，请同步更新 $0" >&2
			exit 1
		fi
	fi

	# --- argon 2.x：lua 模板 ---
	# header_login.htm 只在登录页用。插在 favicon 那行之后，正好排在主题自带的
	# dark.css <style> 块后面，深色模式（跟随系统或用户手动切换）也压得住。
	header_htm="$theme/luasrc/view/themes/argon/header_login.htm"
	if [ -f "$header_htm" ]; then
		anchor='<link rel="shortcut icon" href="<%=media%>/favicon.ico">'
		if grep -qF 'huawei-login.css' "$header_htm"; then
			linked=yes
		elif [ "$(grep -cF "$anchor" "$header_htm")" = 1 ]; then
			printf '\t<link rel="stylesheet" href="<%%=media%%>/css/huawei-login.css?v=%s">\n' "$style_ver" >"$snippet"
			sed -i "\|$anchor|r $snippet" "$header_htm"
			grep -qF 'huawei-login.css' "$header_htm" || {
				echo "::error title=登录页样式未生效::$header_htm 插入 <link> 失败" >&2
				exit 1
			}
			linked=yes
		else
			echo "::error title=登录页样式未生效::$header_htm 里找不到唯一的 favicon 那行锚点，argon 模板结构可能变了，请同步更新 $0" >&2
			exit 1
		fi

		# 2.3.1 的两个输入框既没有 <label> 也没有 placeholder（只有图标字体画的图形），
		# 换成华为那种浅灰填充框之后光秃秃的，补上 placeholder 当字段名。
		# <%:...%> 是 LuCI 模板的翻译写法，没有对应译文时原样输出英文。
		sysauth_htm="$theme/luasrc/view/themes/argon/sysauth.htm"
		if [ ! -f "$sysauth_htm" ]; then
			echo "::error title=登录页样式未生效::有 $header_htm 却没有 $sysauth_htm，argon 的登录页模板不完整" >&2
			exit 1
		fi
		grep -qF 'name="luci_username"' "$sysauth_htm" || {
			echo "::error title=登录页样式未生效::$sysauth_htm 里找不到 luci_username，argon 登录模板可能变了，请同步更新 $0" >&2
			exit 1
		}
		grep -qF 'placeholder="<%:Username%>"' "$sysauth_htm" ||
			sed -i 's|name="luci_username"|name="luci_username" placeholder="<%:Username%>"|' "$sysauth_htm"
		grep -qF 'placeholder="<%:Password%>"' "$sysauth_htm" ||
			sed -i 's|name="luci_password"|name="luci_password" placeholder="<%:Password%>"|' "$sysauth_htm"
		# 用户名那行的占位符必须落在 value="<%=duser%>" 之前才不会被当值吃掉
		grep -qF 'placeholder="<%:Username%>"' "$sysauth_htm" || {
			echo "::error title=登录页样式未生效::$sysauth_htm 补 placeholder 失败" >&2
			exit 1
		}
	fi

	if [ -z "$linked" ]; then
		# 样式已经拷进去了，但没有任何一个登录页模板引用它 —— 先记一条 warning，
		# 让同一次构建里的其它候选目录继续试，最后统一判定（见下）。
		echo "::warning title=$theme 未注入登录页样式::既没有 ucode/template/themes/argon/head.ut 也没有 luasrc/view/themes/argon/header_login.htm"
		continue
	fi

	patched="$patched
$theme"
done <<EOF
$targets
EOF

# 一个目录都没补上就是白改：宁可停建，也别让「高仿华为登录页」静默消失
# （和校验 CONFIG_CHECK / 固件包校验用 strict 是同一个道理）
if [ -z "${patched//[[:space:]]/}" ]; then
	echo "::error title=华为用户端登录页未生效::在 $targets 这些目录里没找到能改的 argon 登录页模板，主题目录结构可能变了，请同步更新 $0" >&2
	exit 1
fi

echo "华为用户端登录页样式已注入 argon 主题：$(printf '%s' "$patched" | tr '\n' ' ')"
