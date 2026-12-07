#!/usr/bin/env bash
#
# 清理 Release 上「本次没再产出」的历史固件资产。
#
#   用法：prune-release-assets.sh <release-tag> <固件目录>
#   依赖：GITHUB_REPOSITORY + GITHUB_TOKEN（工作流里 permissions: contents: write）
#
# release-action 的 allowUpdates 只新增和同名替换，换机型后旧资产会永远挂在同一个 tag 上；
# 它自带的 removeArtifacts 又是先删光再上传，上传一失败就变成全员 404 的空气贴。所以这里
# 传完之后再按本次产物清单比对，只删不在清单里、且后缀确实是编译产物的资产，逐个打印结果。
# 清单为空、或清单里没有一个名字命中资产时一律不删（目录给错/上传失败时不能把 Release 清空）。
# 失败只报 ::warning 不改退出码：清理是锦上添花，不能把已经成功的发版判红。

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

# tag 进 URL 路径，先转义几个会改变 URL 结构的字符（带斜杠的 tag 常见于 fork）
enc_tag=$(printf '%s' "$tag" | sed -e 's/%/%25/g' -e 's|/|%2F|g' -e 's/#/%23/g' -e 's/|/%7C/g' -e 's/?/%3F/g' -e 's/ /%20/g')

# 本次产物清单 = 固件目录第一层文件名，和 release-action 的 artifacts glob 同一批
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

# 保险：清单里没有一个名字命中资产，说明这一步看到的目录和上传的那批对不上，一律不删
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
# 只认编译产物的后缀；人手动贴上去的 pdf/md 之类不删，只在 summary 里记一笔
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
