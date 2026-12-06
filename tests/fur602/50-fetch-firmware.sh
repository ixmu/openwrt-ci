#!/usr/bin/env bash
# ============================================================================
# 50-fetch-firmware.sh —— 从 Release 里取本次编译产物（只跟 GitHub 打交道，不连设备）
#
#   ./50-fetch-firmware.sh --assets       先看 tag 上有哪些资产，不下
#   ./50-fetch-firmware.sh                下 expand（144M 大分区）的 factory.bin + sysupgrade + sha256sums
#                                     （本仓库只编 expand 一套；老 tag 上还有 default 那套，--all 才一起下）
#   ./50-fetch-firmware.sh --wait         先等这次构建跑完再下（CI 还在跑时用）
#   ./50-fetch-firmware.sh --interval 60 --max-wait 5h   配合 --wait
#   ./50-fetch-firmware.sh --tag Immortalwrt-MT7981-6.6 --dest ~/fur602-fw
#   ./50-fetch-firmware.sh --list-tags
#   nohup ./50-fetch-firmware.sh --wait >/tmp/fur602-fetch.log 2>&1 &   后台提前备货
#
# tag 名不是写死的：从 .github/workflows/*.yml 里的 env.FIRMWARE_TAG 读，
# 与工作流共用一个来源（曾用名 Immortalwrt-MT7981-5.4，改名后落到新 tag）。
# 仓库坐标取自 git remote（不是 ixmu/openwrt-ci 时会照实打印用哪儿）。
#
# 下载完强制走 sha256sums 校验，校验不过直接以非 0 退出：刷进 NAND 之前别指望
# 「看着文件名对就行」，factory.bin 缺一段是变砖，不是报错。
# ============================================================================
set -u
HERE=$(dirname "$(readlink -f "$0")")
# shellcheck source=lib.sh
. "$HERE/lib.sh"

ROOT=$(cd "$HERE/../.." && pwd)
YML=$(ls "$ROOT/.github/workflows/"*.yml 2>/dev/null | head -n1)
DEF_TAG=''
[ -n "$YML" ] && DEF_TAG=$(sed -n 's/^[[:space:]]*FIRMWARE_TAG:[[:space:]]*//p' "$YML" | head -n1)
[ -n "$DEF_TAG" ] || DEF_TAG=Immortalwrt-MT7981-6.6

API=$(git -C "$ROOT" config --get remote.origin.url 2>/dev/null |
      sed -E 's#^git@github\.com:##; s#^https://github\.com/##; s#\.git$##')
[ -n "$API" ] || API=ixmu/openwrt-ci
BASE="https://api.github.com/repos/$API"

TAG="$DEF_TAG"; DEST="${FUR602_OUT:-$HOME/fur602-results}/firmware"
DO_WAIT=0; DO_LIST_TAGS=0; DO_ASSETS=0; DO_ALL=0
INTERVAL=60; MAXWAIT=6h
while [ $# -gt 0 ]; do
  case $1 in
    --tag)      TAG="${2:-}"; shift 2 ;;
    --dest)     DEST="${2:-}"; shift 2 ;;
    --wait)     DO_WAIT=1; shift ;;
    --all)      DO_ALL=1; shift ;;
    --list-tags) DO_LIST_TAGS=1; shift ;;
    --assets)   DO_ASSETS=1; shift ;;
    --interval) INTERVAL="${2:-60}"; shift 2 ;;
    --max-wait) MAXWAIT="${2:-6h}"; shift 2 ;;
    -h|--help)  sed -n '2,24p' "$0"; exit 0 ;;
    *) echo "未知参数：$1" >&2; exit 2 ;;
  esac
done
command -v curl >/dev/null || { echo '本机没有 curl' >&2; exit 1; }
command -v jq >/dev/null   || { echo '本机没有 jq（用它解析 Release JSON，装一个）' >&2; exit 1; }

AUTH=()
[ -n "${GITHUB_TOKEN:-}" ] && AUTH=(-H "Authorization: Bearer $GITHUB_TOKEN")
api() {   # api <路径>  -> JSON
  curl -sSf "${AUTH[@]}" -H 'Accept: application/vnd.github+json' "$BASE$1"
}
sec_of() {   # sec_of 6h / 90m / 3600 -> 秒
  case $1 in
    *h) printf '%d' $(( ${1%h} * 3600 )) ;;
    *m) printf '%d' $(( ${1%m} * 60 )) ;;
    *s|*) printf '%d' "${1%s}" ;;
  esac
}

if [ "$DO_LIST_TAGS" = 1 ]; then
  echo "$API 的 Release（最新 10 个）："
  api '/releases?per_page=10' | jq -r '.[] | "  \(.tag_name)\t\(.published_at)\t\(.assets|length) 个资产"'
  exit 0
fi

# ------------------------------------------------------------- 要不要再等等 ---
if [ "$DO_WAIT" = 1 ]; then
  limit=$(( $(date +%s) + $(sec_of "$MAXWAIT") ))
  printf '等 GitHub Actions 跑完（每 %ss 查一次，最多 %s）……\n' "$INTERVAL" "$MAXWAIT"
  while :; do
    r=$(api '/actions/runs?per_page=1' | jq -r '.workflow_runs[0] | "\(.status) \(.conclusion // "-") \(.run_number) \(.head_sha[0:7]) \(.run_started_at)"')
    set -- $r
    printf '  run #%s %s/%s（%s，起于 %s）\r' "$3" "$1" "$2" "$4" "$5"
    [ "$1" = completed ] && { printf '\n'; break; }
    [ "$(date +%s)" -lt $limit ] || { printf '\n等超时了（%s），下次再来\n' "$MAXWAIT"; exit 1; }
    sleep "$INTERVAL"
  done
  if [ "$2" != success ]; then
    echo "run #$3 的结论是 $2，不是 success —— Release 很可能还是上一轮的内容。" >&2
    echo "先看日志：gh run view $3 --log-failed  或  $BASE/actions/runs/$3" >&2
    exit 1
  fi
  echo "run #$3 成功（$4），开始取资产"
fi

rel=$(api "/releases/tags/$TAG") || { echo "拿不到 tag '$TAG' 的 Release（$API）。--list-tags 看有哪些" >&2; exit 1; }
pub=$(printf '%s' "$rel" | jq -r '.published_at // "?"')
printf '%s  发布：%s  资产：\n' "$TAG" "$pub"
printf '%s' "$rel" | jq -r '.assets[] | "  \(.name)\t\(.size)"'

if [ "$DO_ASSETS" = 1 ]; then exit 0; fi

# 必取的只有 expand 一套 + 校验文件（configs 里 default 布局的 profile 已解掉，Release 里
# 不再出现 *-honor_fur-602-squashfs-*.bin）；出厂布局那两套留给 --all——老 tag 的 Release 上
# 还挂着它们，--all 时顺手下来给「刷回出厂布局」这条路留个底。
WANT='factory-expand sysupgrade-expand sha256sums'
[ "$DO_ALL" = 1 ] && WANT="$WANT factory-default sysupgrade-default initramfs-default initramfs-expand manifest profiles buildinfo"
have_of() {   # have_of <资产名>
  case $1 in
    *-honor_fur-602-squashfs-factory.bin)   echo factory-default ;;
    *-honor_fur-602-expand-squashfs-factory.bin) echo factory-expand ;;
    *-honor_fur-602-squashfs-sysupgrade.bin)     echo sysupgrade-default ;;
    *-honor_fur-602-expand-squashfs-sysupgrade.bin) echo sysupgrade-expand ;;
    *-honor_fur-602-initramfs-kernel.bin)   echo initramfs-default ;;
    *-honor_fur-602-expand-initramfs-kernel.bin) echo initramfs-expand ;;
    sha256sums)  echo sha256sums ;;
    *.manifest)  echo manifest ;;
    profiles.json) echo profiles ;;
    *.buildinfo) echo buildinfo ;;
    *) echo other ;;
  esac
}
mkdir -p "$DEST" || exit 1
names=$(printf '%s' "$rel" | jq -r '.assets[].name')
downloaded=''; kinds=''
# 喂循环别用不带引号的 heredoc：heredoc 会先剥一层反斜杠（详见 20-evidence.sh 同处注释）
while IFS= read -r name; do
  [ -n "$name" ] || continue
  kind=$(have_of "$name")
  case " $WANT " in *" $kind "*) : ;; *) continue ;; esac
  url=$(printf '%s' "$rel" | jq -r --arg n "$name" '.assets[]|select(.name==$n)|.url')
  printf '下载 %s……\n' "$name"
  curl -fL --retry 3 --progress-bar "${AUTH[@]}" -H 'Accept: application/octet-stream' \
       -o "$DEST/$name" "$url" || { echo "  下载失败：$name" >&2; exit 1; }
  downloaded="$downloaded$name"$'\n'
  kinds="$kinds $kind"
done < <(printf '%s\n' "$names")   # 必须补尾换行：jq 的最后一行资产名不带 \n，
                                    # read 拿不到它就等于「静默少一个资产」——实测少的是
                                    # sha256sums（它排在最后），于是下面直接报「Release 里没有」

# 少一样就是发版出问题了，明说，别默默少文件
missing=''
for k in factory-expand sysupgrade-expand sha256sums; do
  # kinds 是一路 " 追加" 出来的，末位没有尾随空格；两侧都补上空格再比，
  # 否则「最后一个下成功的资产」永远被判成缺失（实测 sysupgrade-expand 明明下回来了）。
  case " $kinds " in *" $k "*) : ;; *) missing="$missing $k" ;; esac
done
if [ -n "$missing" ]; then
  echo "这几个必取资产在 Release 里没有：$missing（构建可能没出 expand 这个 profile，或资产被清理脚本删了）" >&2
  exit 1
fi

echo
if printf '%s' "$downloaded" | grep -qx sha256sums; then
  # 只校验本次下回来的文件：Release 的 sha256sums 里还有 Packages.tar.gz 之类没下的东西，
  # 全表校验会因为「文件不存在」而假报错。sha256sums 的行格式有两种（`hash  名字` 和
  # `hash *名字`），所以把前导 * 去掉再比对，输出保留原始整行给 sha256sum -c 吃。
  printf '%s' "$downloaded" > "$DEST/.want"
  awk 'NR==FNR { want[$0]=1; next }
       { n=$2; sub(/^\*/, "", n); if (n in want) print }' \
       "$DEST/.want" "$DEST/sha256sums" > "$DEST/.verify.txt"
  if [ ! -s "$DEST/.verify.txt" ]; then
    echo 'sha256sums 里一条都没匹配上（资产名与清单不符？）' >&2; exit 1
  fi
  if ( cd "$DEST" && sha256sum -c .verify.txt ); then
    echo "sha256 校验：$(wc -l < "$DEST/.verify.txt" | tr -d ' ') 个文件全部通过"
  else
    echo 'sha256 校验没过：别刷，重新下载或看 .verify.txt' >&2; exit 1
  fi
else
  echo 'Release 里没有 sha256sums，跳不过校验这一步 —— 手工比对大小吧' >&2; exit 1
fi

echo
echo "落盘：$DEST"
ls -l "$DEST" | sed 's/^/  /'
echo
echo "刷法（bl-mt798x 的 web failsafe：设备断电，按住 reset 上电，浏览器开 http://192.168.1.1）"
echo "  * 上传 *-honor_fur-602-expand-squashfs-factory.bin（本 Release 只有 114M 大分区这一套）"
echo "    （failsafe 的布局下拉选 expand，它会顺手 fw_setenv mtd_layout_label 'expand(114m)'；"
echo "      命令行改法见 ./40-layout-switch.sh --set expand）"
echo "  * 已经在跑本固件、布局不变 -> sysupgrade 也行；设备还停在出厂 64M 布局就别用 sysupgrade"
echo "刷完：./00-access.sh --lan-side --test 再 ./10-bringup-check.sh"
