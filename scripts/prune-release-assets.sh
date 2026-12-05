#!/usr/bin/env bash
#
# 清理 Release 上「本次没再产出」的历史固件资产。
#
#   用法：prune-release-assets.sh <release-tag> <固件目录>
#   依赖：GITHUB_REPOSITORY + GITHUB_TOKEN（工作流里 permissions: contents: write）
#
# 为什么需要：ncipollo/release-action 的 allowUpdates: true 只会「新增 + 同名替换」，
# 本次没产出的旧资产永远留在同一个 tag 上。本仓库的机型从 360-t7 换成 honor_fur-602
# 之后，Release 页面上就一直挂着再也对不上号的 openwrt-*-360_t7-*.bin，下载的人分不清
# 哪份是当前的、也看不出刷机该刷哪个。
#
# 为什么不用 action 自带的 removeArtifacts: true：那个是先无条件删光全部资产、再上传，
# 中途上传失败（网络抖一下、glob 没匹配到）Release 就变成所有固件集体 404 的空气贴，
# 而且日志里看不出删了什么。这里反过来：先让 action 传完，再按「本次产物清单」比对，
# 只删不在清单里、且后缀确实是编译产物的资产，并且逐个打印结果。
#
# 一条自己咬自己的坑：清单本身来自固件目录，所以「目录给错了 / 上传失败」时目录是空的，
# 那时把资产全删等于把 Release 清空。因此下面有两道保险——清单为空不删、清单里没有一个
# 名字真出现在资产上也不删（说明传上去的东西和目录对不上，宁可留着脏数据）。
#
# 整个脚本失败一律只报 ::warning 不改退出码：清理是锦上添花，不能把已经成功的发版判红。

set -uo pipefail

title='清理历史固件资产'
warn()  { echo "::warning title=${title}::$*"; }
notice() { echo "::notice title=${title}::$*"; }
summary() {
	[ -n "${GITHUB_STEP_SUMMARY:-}" ] || return 0
	printf '%s\n' "$@" >> "$GITHUB_STEP_SUMMARY"
}

tag="${1:-}"
dir="${2:-}"
repo="${GITHUB_REPOSITORY:-}"
token="${GITHUB_TOKEN:-}"
api="${GITHUB_API_URL:-https://api.github.com}"

if [ -z "$tag" ] || [ -z "$dir" ]; then
	warn "用法：$0 <release-tag> <固件目录>（收到：tag='$tag' dir='$dir'），跳过"
	exit 0
fi
if [ ! -d "$dir" ]; then
	warn "固件目录 $dir 不存在，跳过（历史资产原样留着）"
	exit 0
fi
if [ -z "$repo" ] || [ -z "$token" ]; then
	warn "缺 GITHUB_REPOSITORY / GITHUB_TOKEN，跳过"
	exit 0
fi

resp=$(mktemp)
keep=$(mktemp)
assets=$(mktemp)
delbody=$(mktemp)
trap 'rm -f "$resp" "$keep" "$assets" "$delbody"' EXIT

# tag 出现在 URL 路径里，先把几个会改变 URL 结构的字符转义掉（本仓库的两个 tag 用不上，
# 但 fork 出去的人很爱用 v1.0/beta 这种带斜杠的写法）
enc_tag=$(printf '%s' "$tag" | sed -e 's/%/%25/g' -e 's|/|%2F|g' -e 's/#/%23/g' -e 's/|/%7C/g' -e 's/?/%3F/g' -e 's/ /%20/g')

# 本次产物清单 = 固件目录第一层的文件名，和 release-action 的 artifacts: $FIRMWARE_PATH/*
# 是同一批（子目录不在 glob 里，所以 packages/ 那类不会被传上去）
find "$dir" -maxdepth 1 -type f -printf '%f\n' | LC_ALL=C sort > "$keep"
keep_count=$(grep -c . "$keep" || true)
if [ "${keep_count:-0}" -eq 0 ]; then
	warn "固件目录 $dir 里一个文件都没有，跳过（不敢把 Release 上的东西全删）"
	exit 0
fi

code=$(curl -sS -o "$resp" -w '%{http_code}' \
	-H "Authorization: Bearer $token" \
	-H 'Accept: application/vnd.github+json' \
	-H 'X-GitHub-Api-Version: 2022-11-28' \
	"$api/repos/$repo/releases/tags/$enc_tag" </dev/null) || code=000

case "$code" in
	404)
		notice "tag '$tag' 上还没有 Release（首次发版，或 Release 被手动删过），没有要清理的"
		exit 0
		;;
	2??) : ;;
	*)
		warn "读取 Release 失败（HTTP $code），历史资产原样留着"
		exit 0
		;;
esac

# 资产清单：id <TAB> name <TAB> size。优先 jq（runner 自带），退化成 python3，都不带就放弃
if command -v jq >/dev/null 2>&1; then
	jq -r '.assets[]? | "\(.id)\t\(.name)\t\(.size)"' "$resp" > "$assets" 2>/dev/null
elif command -v python3 >/dev/null 2>&1; then
	python3 - "$resp" > "$assets" <<'PY' 2>/dev/null
import json, sys
for a in json.load(open(sys.argv[1], encoding='utf-8')).get('assets', []):
    print('%s\t%s\t%s' % (a.get('id'), a.get('name'), a.get('size')))
PY
else
	warn "runner 上没有 jq 也没有 python3，无法解析 Release 的资产列表"
	exit 0
fi
if [ ! -s "$assets" ]; then
	notice "Release '$tag' 上没有任何资产，无需清理"
	exit 0
fi

# 第一道保险：清单里至少有一个名字真的出现在资产上。全部对不上，说明这一步看到的目录
# 和刚才上传的那批不是一批（或者上传根本没成、glob 写错），此时一律不删。
matched=0
while IFS= read -r name; do
	if cut -f2 "$assets" | grep -qxF "$name"; then
		matched=1
		break
	fi
done < "$keep"
if [ "$matched" -ne 1 ]; then
	warn "本次产物清单里没有一个名字出现在 Release 资产中（上传可能失败了），一个都不删"
	exit 0
fi

deleted=0
failed=0
kept=0
skipped=""
removed_lines=""

while IFS=$'\t' read -r id name size; do
	[ -n "$id" ] || continue
	if grep -qxF "$name" "$keep"; then
		kept=$((kept + 1))
		continue
	fi
	# 只认编译产物会用的后缀。人手往 Release 上贴的说明书 pdf、发布说明 md 之类
	# 就算名字不在清单里也不删，只记一笔，免得替别人清了东西还不自知。
	case "$name" in
		*.bin | *.img | *.itb | *.trx | *.elf | *.ubi | *.ubifs | *.kernel | *.rootfs | \
		*.manifest | *.buildinfo | *.sha256sum | *.sha256sums | *.checks.sha256sum | \
		*.ipk | *.apk | *.tar.gz | *.tar.xz | *.tgz) : ;;
		*)
			skipped="$skipped $name"
			continue
			;;
	esac

	dcode=$(curl -sS -o "$delbody" -w '%{http_code}' -X DELETE \
		-H "Authorization: Bearer $token" \
		-H 'Accept: application/vnd.github+json' \
		-H 'X-GitHub-Api-Version: 2022-11-28' \
		"$api/repos/$repo/releases/assets/$id" </dev/null) || dcode=000
	if [ "$dcode" = "204" ]; then
		deleted=$((deleted + 1))
		removed_lines="$removed_lines$name|${size:-0}\n"
		echo "已删除历史资产：$name"
	else
		failed=$((failed + 1))
		warn "删除资产 $name（id=$id）失败，HTTP $dcode"
	fi
done < "$assets"

summary ''
summary "### 🧹 Release \`$tag\` 历史资产清理"
summary ''
summary "- 本次产物 ${keep_count} 个，Release 上同名命中 ${kept} 个"
if [ "$deleted" -gt 0 ]; then
	summary "- 删除历史遗留 ${deleted} 个："
	summary ''
	printf '%b' "$removed_lines" | while IFS='|' read -r n sz; do
		[ -n "$n" ] || continue
		mib=$(awk -v s="${sz:-0}" 'BEGIN { printf "%.1f", s / 1048576 }')
		summary "  - \`$n\`（${mib} MiB）"
	done
fi
[ -z "$skipped" ] || summary "- 后缀不像编译产物、保留不动：${skipped}"
if [ "$failed" -gt 0 ]; then
	summary "- 删除失败 ${failed} 个（详见上方告警；不阻塞发版）"
fi
if [ "$deleted" -eq 0 ] && [ "$failed" -eq 0 ]; then
	notice "Release '$tag' 没有历史遗留资产需要清理（本次产物 ${keep_count} 个）"
else
	notice "已从 Release '$tag' 清掉 ${deleted} 个历史固件（失败 ${failed} 个）"
fi
exit 0
