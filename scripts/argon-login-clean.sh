#!/usr/bin/env bash
# 装了 argon 主题时，把它的 Web 登录页收拾干净：
#
#   1. 不显示 argon 自带的 logo、不显示主机名、不显示底部那块
#      「Powered by LuCI / ArgonTheme vX / 发行版版本」页脚 —— 纯 CSS 隐藏；
#   2. 浏览器标签页的标题（<title>）固定成 login_title，不再带主机名，也不再带「LuCI」
#      —— 这一步必须动模板，CSS 改不了文本。
#
# 用法：在 OpenWrt 源码树根目录下执行（和 scripts/immortalwrt.sh 同一时机，即
# ./scripts/feeds install 之后、make defconfig 之前），两条工作流的 diy 脚本都会调用它：
#
#   script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
#   "$script_dir/argon-login-clean.sh"
#
# 只有 .config 里真的开了 CONFIG_PACKAGE_luci-theme-argon 才动手：主题没编进固件时
# 这套改动整个是空操作。要改外观只需改同目录下的 argon-login-clean.css，要改标题只改下面
# 的 login_title。
#
# 外观部分沿用上一版华为风补丁的思路 —— 「只加样式、不动 DOM 结构」：CSS 拷进主题的
# htdocs，再往登录页用到的模板里插一行 <link>。表单、二次认证、错误提示这些全部原样保留，
# 上游改了布局最多是样式没盖住，不会把登录功能改坏（上一版是连布局一起改，废弃得也快）。
#
# 两个大版本的模板布局不同，注入点分开处理：
#
#   argon 3.x   jerrykuku 的 master（LiBwrt 6.x 浅克隆塞进 package/themes/，v3.2.0）。
#               <head> 在 ucode/template/themes/argon/head.ut，登录页和后台【共用】这一份
#               （header_login.ut 只是 include('head', { is_login: true })，header.ut 传
#               is_login: false），所以注入的 <link> 必须包在 {% if (is_login): %} 里，
#               后台一页都不沾。<title> 更下面一层，在 head_meta.ut 里，也是两边共用。
#               登录页只加载 css/base.css。
#   argon 2.4.x ImmortalWrt 24.10 的 luci feed 里那份 ucode 移植版（MT7981 用的就是它，
#               PKG_VERSION 2.4.3）。没有 head.ut / head_meta.ut，<head> 整个写在
#               ucode/template/themes/argon/header_login.ut 里，本来就是登录页专用模板，
#               不用加判断。样式是 css/cascade.css，深色模式的 dark.css 被内联进同页的 <style>。
#
# <link> 一律插在 </head> 之前（两个模板里 </head> 都只有一处）：这样它排在主题自带的样式表
# 和那段内联深色 CSS 之后，浅色、深色、跟随系统三种模式都压得住（CSS 里还各带 !important 兜底）。
# 有 head.ut 就只改 head.ut，没有才退回 header_login.ut：上游哪天把 24.10 那份也拆出
# head.ut，改共用模板才是对的；两条分支同时改会把同一份样式挂两遍。
#
# 标题的改法和外观是同一条原则：能少动就少动，只在文本那一行上做文章。
#   3.x   <title> 在后台共用的 head_meta.ut 里，硬改会把后台标签页里的主机名一起抹掉（多台设备
#         一起管的时候挺难认）。改成给它的调用处多传一个 login_title 参数、模板里加一条分支，
#         分支的 else 那一支是从文件里现读出来逐字回填的原行，后台输出连缩进都不变；参数表其余
#         部分照抄，上游添了新参数也不会被弄丢。PWA 的 apple-mobile-web-app-title 一起分支 ——
#         那行里本来也是主机名，不改的话加到手机桌面又把设备名亮出来了。
#   2.4.x header_login.ut 只给登录页用，<title> 整行换掉，apple-mobile-web-app-title 和
#         application-name 两条 meta 一并换掉。
# 文案形状不认识（锚点不唯一、参数写法变了）一律 ::error 停建，不硬猜；只有 PWA 那两条 meta
# 例外，它上游删了就 ::warning 提醒一句继续 —— 不值得为手机桌面的一行小字红一次构建。
#
# argon 2.x 的 lua 模板（luasrc/view/themes/argon/*.htm，ImmortalWrt 21.02 那批）已经不再
# 支持：master 3.x 和 24.10 的 ucode 移植版都删掉了 luasrc 目录。真撞上只剩 lua 模板的版本，
# 下面的收尾判定会报错停建，而不是静默出一个没清理过的登录页。
set -euo pipefail

# 登录页的浏览器标题。不带主机名、也不带「LuCI」—— 和「页脚不暴露上游软件与版本号」是同一条
# 理由：用户端登录页不该把设备名和系统栈暴露给路过的访客。要换成自家产品名只改这一行。
# 限制：不能含单引号（要写进 ucode 的 '…' 字面量）、不能含 < > &（要写进 HTML 文本）。
login_title='Enterprise-level network equipment'
case $login_title in
	*\'* | *'<'* | *'>'* | *'&'*)
		echo "::error title=标题文案不合法::login_title 里不许有单引号、尖括号或 &（当前是 $login_title），否则拼出来的模板要么语法坏掉要么是坏 HTML" >&2
		exit 1
		;;
esac

# ---------------------------------------------------------------- 前置检查 ---
# diy 脚本都是在源码树根目录里跑的，.config 是工作流刚 cp 进来的那份
if [ ! -f .config ]; then
	echo "::error title=找不到 .config::argon 登录页清理需在 OpenWrt 源码树根目录执行（当前是 $(pwd)）" >&2
	exit 1
fi

# 主题没编进固件就什么都不做。=m 也算装（会被依赖拉进固件包列表）
if ! grep -Eq '^CONFIG_PACKAGE_luci-theme-argon=[ym]$' .config; then
	echo "未启用 luci-theme-argon，跳过登录页清理"
	exit 0
fi

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
style_src="$script_dir/argon-login-clean.css"
if [ ! -f "$style_src" ]; then
	echo "::error title=缺少样式文件::找不到 $style_src（仓库里的 scripts/argon-login-clean.css）" >&2
	exit 1
fi

# 给 ?v= 用的版本号：取样式内容的哈希。不处理的话，刷机后 URL 一个字不变，浏览器继续端旧 CSS：
# LuCI 的 luci.mk（SubstituteVersion，只 find *.htm）会把模板里每个以 .css 收尾的 URL 统一
# 追加成 ?v=$(PKG_VERSION)，而主题版本几乎不动。我们先把 ?v= 写死，那条 sed 的正则反而匹配
# 不上（它要求 URL 以 .css 收尾），不会被二次追加；.ut 更是在它的 find 范围之外。哈希只随外观
# 变 —— 没动外观 URL 不变（缓存继续生效），改过一笔立刻变。ucode 模板没有求值能力，只能在
# 打补丁这一步写成字面量。
style_ver=$(sha256sum "$style_src" 2>/dev/null | awk '{print substr($1, 1, 12)}' || true)
if [ -z "$style_ver" ]; then
	style_ver=$(stat -c %Y "$style_src" 2>/dev/null || echo 0)
fi

# ---------------------------------------------------------- 找出主题目录 ---
# 常见落点逐个试：手工浅克隆、feeds install 出来的符号链接、主题在 luci 仓库里的原始位置。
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

# 去重。候选目录和 find 的结果可能指向同一个真实目录，字符串去重不彻底，但下面打补丁本身是
# 幂等的（CSS 整文件覆盖、整行替换只认锚点不看原内容、模板先查有没有引用过），多走一遍也只是白看一眼。
# 用 awk 而不是 grep -v 丢空行：grep 一行都没选中时返回 1，会被 pipefail 当成失败。
targets=$(printf '%s\n' "$dirs" | awk 'NF' | awk '!seen[$0]++')

# ---------------------------------------------------------- 改文件的工具 ---
# 要插/要替换成什么，一律先写进临时文件，再由 awk 逐行读进来：模板文本里有 {{ }}、`…`、
# {% if %} 和 ?v=，走 sed 的替换串得操心一堆转义（printf 还会把 {% 里的 %i 当格式符吃掉），
# 读文件最省事。
tpl_src=$(mktemp)

# insert_before <文件> <锚点串>：把 $tpl_src 的内容插到「包含锚点串的那一行」之前
insert_before() {
	local f=$1 needle=$2
	local out="$f.argon-login-clean.tmp"
	awk -v needle="$needle" -v src="$tpl_src" '
		!done && index($0, needle) {
			while ((getline line < src) > 0) print line
			done = 1
		}
		{ print }
		END { if (!done) exit 3 }
	' "$f" >"$out" || {
		rm -f "$out"
		return 1
	}
	# 用 cat 覆写而不是 mv：源文件的属主和权限（feeds 那边是符号链接指向的真实目录）原样保留
	cat "$out" >"$f"
	rm -f "$out"
}

# rewrite_line <文件> <锚点串>：把「以锚点串开头的那一整行」换成 $tpl_src 的内容
# （整行替换、不依赖原行内容，所以同一个文件重复跑结果一样）
rewrite_line() {
	local f=$1 anchor=$2
	local out="$f.argon-login-clean.tmp"
	awk -v anchor="$anchor" -v src="$tpl_src" '
		!done && index($0, anchor) {
			while ((getline line < src) > 0) print line
			done = 1
			next
		}
		{ print }
		END { if (!done) exit 3 }
	' "$f" >"$out" || {
		rm -f "$out"
		return 1
	}
	cat "$out" >"$f"
	rm -f "$out"
}

# 锚点必须唯一：不唯一就说明上游改了布局，这时候硬猜着改风险大于收益，停建更划算
need_unique_anchor() { # <锚点串> <文件> <人话说明>
	local n
	n=$(grep -cF -- "$1" "$2" || true)
	if [ "${n:-0}" != 1 ]; then
		echo "::error title=登录页补丁未生效::$2 里锚点 [$1] 出现 ${n:-0} 次（要求恰好 1 次），上游布局可能变了（$3），请同步更新 $0" >&2
		exit 1
	fi
}

# wrap_conditional <文件> <锚点串> <登录页版整行内容>：把锚点所在的那一整行包成
# 「{% if (login_title): %} 登录页版 {% else %} 原样 {% endif %}」。else 那一支是从文件里
# 现读出来的原行，逐字回填，后台（login_title 传的是 null）渲染出来的字节和上游一模一样；
# 行首缩进提到判断外面，缩进也不变。锚点得由调用方先确认唯一（这里只取一行的 grep 结果）。
# 用这个办法而不是抄死一份原行：省得把上游的标题写法搬错一个字符，上游改了也照样能跑。
wrap_conditional() {
	local f=$1 anchor=$2 login_html=$3
	local orig lead body
	orig=$(grep -F -- "$anchor" "$f") || return 1
	lead=${orig%%[![:space:]]*}
	body=${orig#"$lead"}
	printf '%s\n' "${lead}{% if (login_title): %}${login_html}{% else %}${body}{% endif %}" >"$tpl_src"
	rewrite_line "$f" "$anchor" || return 1
}

# ------------------------------------------------------------ 逐个打补丁 ---
patched=''
while IFS= read -r theme; do
	[ -n "$theme" ] || continue

	htmldir="$theme/ucode/template/themes/argon"
	cssdir="$theme/htdocs/luci-static/argon/css"
	if [ ! -d "$cssdir" ]; then
		echo "::warning title=跳过 $theme::目录里没有 htdocs/luci-static/argon/css，不像完整的 argon 主题"
		continue
	fi

	# 样式文件本身：整文件覆盖，天然幂等
	cp "$style_src" "$cssdir/login-clean.css"
	chmod 0644 "$cssdir/login-clean.css"

	# 选模板：共用 <head> 的 head.ut 优先（标题在 head_meta.ut），否则用登录页专用的
	# header_login.ut（24.10 移植版把整个 <head> 写在这份里，标题也在其中）
	head_ut="$htmldir/head.ut"
	header_login_ut="$htmldir/header_login.ut"
	if [ -f "$head_ut" ]; then
		tpl="$head_ut"
		shared_head='yes'
	elif [ -f "$header_login_ut" ]; then
		tpl="$header_login_ut"
		shared_head=''
	else
		echo "::warning title=$theme 未注入登录页样式::既没有 ucode/template/themes/argon/head.ut 也没有 ucode/template/themes/argon/header_login.ut"
		continue
	fi

	# ---- ① <link>：插在 </head> 之前 ----
	if grep -qF 'login-clean.css' "$tpl"; then
		:   # 同一个真实目录在候选里出现了两次，这一遍已经补好了
	else
		need_unique_anchor '</head>' "$tpl" '登录页的 </head>'
		if [ -n "$shared_head" ]; then
			# 3.x 的 head.ut 后台也在用，判断一下 is_login，别把清理样式挂到管理页上
			cat >"$tpl_src" <<UTPL
	{% if (is_login): %}
	<link rel="stylesheet" href="{{ media }}/css/login-clean.css?v=$style_ver">
	{% endif %}
UTPL
		else
			cat >"$tpl_src" <<UTPL
	<link rel="stylesheet" href="{{ media }}/css/login-clean.css?v=$style_ver">
UTPL
		fi
		insert_before "$tpl" '</head>' || {
			echo "::error title=登录页补丁未生效::往 $tpl 插入 <link> 失败" >&2
			exit 1
		}
		grep -qF 'login-clean.css?v='"$style_ver" "$tpl" || {
			echo "::error title=登录页补丁未生效::$tpl 插入后查不到那行 <link>" >&2
			exit 1
		}
	fi

	# ---- ② 浏览器标签页标题 ----
	# 只改文本，不动 DOM 结构（和 ① 是同一条理由）。两个大版本的改法不一样：3.x 的标题模板
	# 后台也在用，得加分支；2.4.x 那份模板本来就只给登录页用，直接换行。
	if [ -n "$shared_head" ]; then
		head_meta="$htmldir/head_meta.ut"
		if [ ! -f "$head_meta" ]; then
			echo "::error title=登录页补丁未生效::有 $head_ut 却没有 $head_meta，argon 的模板不完整（标题没处改）" >&2
			exit 1
		fi

		# a) head.ut 里调用 head_meta 的那行：只在这行上改写/追加两个参数，别的一律照抄
		#    （上游哪天给这个调用添了新参数也跟着带走，不至于为了改个标题丢掉别的东西）。
		#    hostname 在登录页换成固定文案，login_title 只在登录页有值、后台传 null，
		#    下面 head_meta 里就按它分支。两处替换都是字面量匹配，形状不认识就停建，
		#    不硬猜。下面 a/b/c 三步各自查各自的标记，所以在建一半的树上重跑也能接着补完。
		if grep -qF "login_title: (is_login ? '$login_title' : null)" "$tpl"; then
			:   # 同一个真实目录在候选里出现了两次，这一遍已经补好了
		else
			need_unique_anchor 'head_meta' "$tpl" 'head.ut 调用 head_meta 的那行'
			call=$(grep -F 'head_meta' "$tpl")
			lead=${call%%[![:space:]]*}
			body=${call#"$lead"}
			if [[ $body != *'hostname: hostname'* ]]; then
				echo "::error title=登录页补丁未生效::$tpl 里调用 head_meta 的那行没有 hostname: hostname 这个参数写法（上游改了形状），请同步更新 $0" >&2
				exit 1
			fi
			body=${body//'hostname: hostname'/"hostname: (is_login ? '$login_title' : hostname)"}
			if [[ $body != *', { '* ]]; then
				echo "::error title=登录页补丁未生效::$tpl 里调用 head_meta 的那行找不到参数表开头的 ', { '（上游改了形状），请同步更新 $0" >&2
				exit 1
			fi
			body=${body//', { '/", { login_title: (is_login ? '$login_title' : null), "}
			printf '%s\n' "$lead$body" >"$tpl_src"
			rewrite_line "$tpl" 'head_meta' || {
				echo "::error title=登录页补丁未生效::改 $tpl 里 head_meta 的调用参数失败" >&2
				exit 1
			}
			# 替换后逐条查一遍，锚点漂了/只替换了一半都能当场发现，而不是等刷机后看浏览器标签页
			grep -qF "hostname: (is_login ? '$login_title' : hostname)" "$tpl" || {
				echo "::error title=登录页补丁未生效::$tpl 里 head_meta 的 hostname 参数没换成登录页文案" >&2
				exit 1
			}
			[ "$(grep -cF 'login_title:' "$tpl")" = 1 ] || {
				echo "::error title=登录页补丁未生效::$tpl 里的 login_title 参数不是恰好一处（重复插入了？）" >&2
				exit 1
			}
		fi

		# b) <title>：登录页用固定文案，后台走 else（逐字回填原行，一个字节都不差）
		if grep -qF '<title>{{ login_title }}</title>' "$head_meta"; then
			:   # 已补过
		else
			need_unique_anchor '<title>' "$head_meta" 'head_meta.ut 的标题行'
			wrap_conditional "$head_meta" '<title>' '<title>{{ login_title }}</title>' || {
				echo "::error title=登录页补丁未生效::改 $head_meta 的 <title> 失败" >&2
				exit 1
			}
			grep -qF '<title>{{ login_title }}</title>' "$head_meta" || {
				echo "::error title=登录页补丁未生效::$head_meta 替换后查不到 <title>{{ login_title }}</title>" >&2
				exit 1
			}
		fi

		# c) PWA 的 apple-mobile-web-app-title：a) 那步已经把它里面的主机名换成固定文案了，
		#    但尾巴上还有个「 - LuCI」。这条不是必需项（加到手机桌面才看得见），上游删了
		#    或改了写法就只提醒不停建 —— 标题文本本身已经改好了。
		pwa='name="apple-mobile-web-app-title"'
		pwa_n=$(grep -cF -- "$pwa" "$head_meta" || true)
		if grep -qF "content=\"{{ login_title }}\"" "$head_meta"; then
			:   # 已补过
		elif [ "${pwa_n:-0}" = 1 ]; then
			wrap_conditional "$head_meta" "$pwa" "<meta $pwa content=\"{{ login_title }}\">" ||
				echo "::warning title=$theme 的 PWA 标题没改::$head_meta 里替换 $pwa 那一行失败，加到手机桌面时显示的还是老名字"
		elif [ "${pwa_n:-0}" = 0 ]; then
			echo "::warning title=$theme 的 PWA 标题没改::$head_meta 里没有 $pwa 这一行（上游删了或改了写法），加到手机桌面时显示的还是老名字"
		else
			echo "::warning title=$theme 的 PWA 标题没改::$head_meta 里 $pwa 出现 ${pwa_n:-0} 行，说不准该改哪一条，跳过；标签页标题本身已经改好了"
		fi
	else
		# argon 2.4.3（24.10 的 ucode 移植版）：header_login.ut 本来就是登录页专用，整行换掉就行。
		# 原来那句里的 node?.title 后缀在登录页恒为空，丢了不可惜。
		# apple-mobile-web-app-title / application-name 这两处是同样的 content，一条 sed 全替掉，
		# 免得标题干净了、加到手机桌面却把主机名又亮出来。
		need_unique_anchor '<title>' "$tpl" 'header_login.ut 的标题行'
		title_line=$(grep -F '<title>' "$tpl")
		printf '%s\n' "${title_line%%[![:space:]]*}<title>$login_title</title>" >"$tpl_src"
		rewrite_line "$tpl" '<title>' || {
			echo "::error title=登录页补丁未生效::改 $tpl 的 <title> 失败" >&2
			exit 1
		}
		grep -qF "<title>$login_title</title>" "$tpl" || {
			echo "::error title=登录页补丁未生效::$tpl 替换后标题还是老写法" >&2
			exit 1
		}

		if grep -qF "content=\"$login_title\"" "$tpl"; then
			:   # 已经替过
		elif grep -qF 'content="{{ hostname }} - LuCI"' "$tpl"; then
			sed -i "s|content=\"{{ hostname }} - LuCI\"|content=\"$login_title\"|g" "$tpl"
			grep -qF "content=\"$login_title\"" "$tpl" || {
				echo "::error title=登录页补丁未生效::$tpl 里的 PWA 标题 meta 替换失败" >&2
				exit 1
			}
		else
			echo "::warning title=$theme 的 PWA 标题没改::$tpl 里没有 content=\"{{ hostname }} - LuCI\" 这个写法（上游删了或改了形状），标题文本已经改好，只是加到手机桌面时显示的还是老名字"
		fi
	fi

	patched="$patched
$theme"
done <<EOF
$targets
EOF

rm -f "$tpl_src"

# 一个目录都没补上就是白改：宁可停建，也别让「登录页不暴露主机名和上游版本号」这条静默失效
# （和校验 CONFIG_CHECK / 固件包校验用 strict 是同一个道理）
if [ -z "${patched//[[:space:]]/}" ]; then
	echo "::error title=argon 登录页清理未生效::在 $(printf '%s' "$targets" | tr '\n' ' ') 这些目录里没找到能改的 argon 登录页模板，主题目录结构可能变了，请同步更新 $0" >&2
	exit 1
fi

# ${patched#?} 去掉首行那个换行（每次追加都是先换行再写目录名，否则输出前面多一个空格）
echo "argon 登录页清理已注入（样式 + 标题「$login_title」）：$(printf '%s' "${patched#?}" | tr '\n' ' ')"
