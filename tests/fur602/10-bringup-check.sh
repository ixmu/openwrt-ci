#!/usr/bin/env bash
# ============================================================================
# 10-bringup-check.sh —— 刷完机第一次开机的验收清单（在本编译机上跑）
#
#   ./10-bringup-check.sh                     全量跑一遍
#   ./10-bringup-check.sh --only 布局,中文     只跑判据名里含这些字的条目
#   ./10-bringup-check.sh --list              只列分组，不连设备
#   ./10-bringup-check.sh --expect expand     本次刷的是大分区版（等价 FUR602_EXPECT_LAYOUT）
#
# 判据分三档：PASS/FAIL 计进退出码；INFO 只记录；SKIP 表示设备上缺工具、没法判。
# 期望值不是拍脑袋写死的：
#   * 主机名判据 = 现场读 Factory@0x24 那颗 WAN 出厂 MAC 算后 4 位（与刷机前 LuCI 首页
#     标题、机身铭牌三者对得上才算数）；
#   * 分区表/布局判据 = 从 /proc/mtd、ubinfo、/proc/device-tree 三处独立取证再交叉比对；
#   * 软件包名单 = 直接读 .github/workflows/Immortalwrt-MT7981-6.6.yml 里的
#     RELEASE_CHECK_PACKAGES，跟 CI 那道校验共用一个来源，不会各改各的。
#
# 环境变量：见 lib.sh 头部。另加
#   FUR602_EXPECT_LAYOUT  auto|default|expand（默认 auto：认设备自己是什么就是什么，
#                         但仍要求三处证据自相一致）
#   FUR602_EXPECT_HOST    覆盖期望主机名（默认现场算）
# ============================================================================
set -u
HERE=$(dirname "$(readlink -f "$0")")
ROOT=$(cd "$HERE/../.." && pwd)
# shellcheck source=lib.sh
. "$HERE/lib.sh"

EXPECT_LAYOUT="${FUR602_EXPECT_LAYOUT:-auto}"
EXPECT_HOST="${FUR602_EXPECT_HOST:-}"
ONLY=""
DO_LIST=0
while [ $# -gt 0 ]; do
  case $1 in
    --only) ONLY="${2:-}"; shift 2 ;;
    --expect) EXPECT_LAYOUT="${2:-}"; shift 2 ;;   # 等价于 FUR602_EXPECT_LAYOUT
    --list) DO_LIST=1; shift ;;
    -h|--help) sed -n '2,26p' "$0"; exit 0 ;;
    *) echo "未知参数：$1" >&2; exit 2 ;;
  esac
done

# 变量名别叫 GROUPS：bash 里它是内置数组（当前用户的组 ID 列表），赋值会被静默吞掉，
# $GROUPS 展开成主组号「0」——--list 只打出个 0 就是这么来的。
CHECK_GROUPS='身份与来源|双布局自洽|出厂分区表|UBI 与 overlay|软件包名单|无线|网络|LuCI 中文与时区|HTTPS|服务与日志|设备工具清单'
if [ "$DO_LIST" = 1 ]; then printf '%s\n' "$CHECK_GROUPS" | tr '|' '\n'; exit 0; fi

_fur602_build || exit 1
banner

# 先确认设备能登进去，后面所有判据都建立在「有一条能跑的 ash」之上
if ! devq 'echo __up__' | grep -q '^__up__$'; then
  echo "SSH 连不上 $F602_USER@$F602_ADDR:$F602_PORT。先跑 ./00-access.sh --lan-side --test 打通通路" >&2
  exit 1
fi
_fur602_build >/dev/null 2>&1 || true
section '分组一览（这次会全部跑）'; printf '  %s\n' "$CHECK_GROUPS" | tr '|' ' ' | sed 's/^/ /'

# --only 布局,中文 → 只跑「分组名或判据名里带这些词」的条目。want 与 F602_ONLY 在
# lib.sh 里（分组名由 section() 记进 F602_SECTION）。这里只把记账四件套包一层：过滤
# 不掉就地吞掉，PASS/FAIL 计数、TSV 明细、退出码全都跟着过滤后的结果走。
# 别学第一版那样拿 declare -F 去取原函数体——那拿到的是一串函数名，不是函数体。
F602_ONLY="$ONLY"
# 只剥掉第一个参数（要用哪个原语），剩下的原样透传。早先写成 shift 2 把判据名也
# 剥掉了，结果 _f602_ok 收到的第一个参数是详情，屏幕上整列判据名都是空的。
_gate() { local kind=$1; shift
          want "$1" && _f602_$kind "$@"; return 0; }
ok()   { _gate ok   "$@"; }
bad()  { _gate bad  "$@"; }
note() { _gate note "$@"; }
skip() { _gate skip "$@"; }
# expect_eq / expect_cmd 定义在 lib.sh 里、直接调原语，这里照着重写一遍才归 --only 管
expect_eq() { want "$1" && { [ "$2" = "$3" ] && _f602_ok "$1" "$3" \
                           || _f602_bad "$1" "期望 [$2] / 实际 [$3]"; }; return 0; }
expect_cmd() { local o
  want "$1" || return 0
  o=$(devq "$2" | tr '\n' ' ' | cut -c1-110)
  [ -n "$o" ] && _f602_ok "$1" "$o" || _f602_bad "$1" "无输出：$2"; return 0; }

# --------------------------------------------------------------- 0. 基本情况 ---
section '设备概况（INFO）'
# dmesg / logread 在这份脚本里要被翻四趟（保留区、致命串、eeprom、NMBM），每趟一次
# ssh 往返。先各缓存一份原文，后面全部本地 grep —— 一是省三个来回，二是保证四处的
# 口径是同一份快照（边跑边追加的日志会让「命中 0 条」这种判据在时间上前后不一致）。
dmesg_all=$(devq 'dmesg 2>/dev/null' || true)
logread_all=$(devq 'logread 2>/dev/null' || true)
up=$(devq 'uptime' | sed 's/^ *//')
note 'uptime' "$up"
note '内核'   "$(devq 'uname -a')"
memkb=$(devq 'grep -m1 MemTotal /proc/meminfo' | tr -cd '0-9')
ncpu=$(devq 'grep -c -e processor /proc/cpuinfo' | tr -cd '0-9')
if [ -n "$memkb" ]; then
  note 'CPU/内存' "${ncpu:-?} 核 / MemTotal $(( memkb / 1024 )) MiB（$memkb kB）"
else
  bad 'CPU/内存' "/proc/meminfo 里读不到 MemTotal：$(devq 'head -n 3 /proc/meminfo' | tr '\n' '|')"
fi
# 内存容量看 DT，不看 MemTotal：MemTotal 少掉的那部分是 reserved-memory（nomap），
# 少多少取决于 bl-mt798x 传下来的布局，不是判据；DT 的 memory 节点才是「板子上有多少」。
# FUR-602 只有一格 memory@40000000，#address-cells/#size-cells 都是 2 → reg 16 字节
# = 基址 8 字节 + 容量 8 字节，大端。逐字节转 hex 取末 8 位（设备端没有 od，BusyBox
# awk 也没有 strtonum，所以换算留在编译机这侧做）。
memdt=$(devq "hexdump -v -e '1/1 \"%02x\"' -n 16 /sys/firmware/devicetree/base/memory@*/reg" | tr -cd '0-9a-f')
memdt_bytes=''
[ ${#memdt} -ge 16 ] && memdt_bytes=$(( 16#${memdt: -8} ))
if [ -n "$memdt_bytes" ]; then
  expect_eq '内存容量（DT memory reg）' "$(( 256 * 1048576 ))" "$memdt_bytes"
  note 'DT memory reg' "$memdt → 容量 $(printf '0x%x' "$memdt_bytes") = $(( memdt_bytes / 1048576 )) MiB"
else
  skip '内存容量（DT memory reg）' '读不到 memory@*/reg（devicetree 没挂？还是 busybox 没编 hexdump？）'
fi
if [ -n "$memdt_bytes" ] && [ -n "$memkb" ]; then
  keep_kb=$(( memdt_bytes / 1024 * 7 / 10 ))
  nres=$(printf '%s\n' "$dmesg_all" | grep -c 'reserved mem')
  note '保留区' "$(printf '%s\n' "$dmesg_all" | sed -n 's/.*reserved mem: //p' | cut -c1-64 | tr '\n' '|')"
  if [ "$memkb" -ge "$keep_kb" ]; then
    ok '内存可用比例' "内核 $(( memkb / 1024 )) MiB / DT $(( memdt_bytes / 1048576 )) MiB（≥70%）：dmesg 报的 $nres 块保留区都是 nomap 的正常开销"
  else
    bad '内存可用比例' "DT $(( memdt_bytes / 1048576 )) MiB，内核只剩 $(( memkb / 1024 )) MiB（<70%，dmesg 里 $nres 块保留区）：DTB 的 reserved-memory 与 bl-mt798x 的布局不匹配"
  fi
fi
# 注意转义：片段是用单引号交给 sh -c 的，bash 侧不再吃一层引号，所以这里头
# 想引用设备端的变量就只能写 "$z"。写成 "\$z" 的话 ash 会在双引号里把 \$ 剥成
# 字面量 $，于是拿 "/sys/class/thermal/thermal_zone*/temp" 这个字面串去 -e，永远为假，
# 这条 INFO 静默变空（真机上看着「正常」，其实温度压根没读）。
note '温度' "$(devq 'for z in /sys/class/thermal/thermal_zone*; do [ -e "$z/temp" ] && cat "$z/temp"; done' | tr '\n' ' ')"

# --------------------------------------------------------------- 1. 身份与来源 ---
section '身份与来源'
compat=$(devq "tr -d '\\000' < /proc/device-tree/compatible" | tr -d ' ')
model=$(devq "tr -d '\\000' < /proc/device-tree/model" | sed 's/[[:space:]]*$//')
case $compat in
  *honor,fur-602-expand*) dtb_layout=expand ;;
  *honor,fur-602*)        dtb_layout=default ;;
  *)                      dtb_layout=unknown ;;
esac
note 'device-tree model' "${model:-（读不到）}"
# 片段本身是 bash 单引号串，设备端看到的是 tr -d "\000"（ash 的双引号不剥这层反斜杠，
# 早先写的 "\\000" 是靠 ash 多剥一层才碰巧对的，读代码的人看不出来）。
expect_cmd 'compatible 是本机型的' 'c=$(tr -d "\000" < /proc/device-tree/compatible); case "$c" in *honor,fur-602-expand*) echo OK-expand ;; *honor,fur-602*) echo OK-default ;; *) echo NO ;; esac'
note 'compatible' "$compat"

board=$(devjson 'ubus call system board' '.board_name' 2>/dev/null | head -n1)
[ -n "$board" ] && [ "$board" != null ] || board=$(devq 'cat /tmp/sysinfo/board_name 2>/dev/null' | tr -d ' \t')
# OpenWrt 直接把 DT compatible 的第一项抄成 board_name，所以真机上是逗号形
# honor,fur-602[-expand]；scripts/config 里的 honor_fur-602 只是 profile 名，只出现在
# 文件名和镜像名里。上一版按 profile 名判，真机这条永远 unknown，还把下面
# 「DTB 与 board_name 同布局」「三处自洽」两条一起拖成 FAIL。口径收进 lib.sh。
sysfs_layout=$(f602_board_layout "$board")
if [ "$sysfs_layout" = unknown ]; then
  bad 'ubus board_name 是本机型的' "实际 [$board]，期望 honor,fur-602 或 honor,fur-602-expand"
else
  ok 'ubus board_name 是本机型的' "$board（$sysfs_layout 布局）"
fi
[ "$dtb_layout" = "$sysfs_layout" ] \
  && ok 'DTB 与 board_name 指向同一布局' "$dtb_layout" \
  || bad 'DTB 与 board_name 指向同一布局' "compatible=$dtb_layout / board_name=$sysfs_layout（刷的镜像和 DTB 对不上？）"

rel_desc=$(dev '  . /etc/openwrt_release
  printf "%s\n" "$DISTRIB_DESCRIPTION"' | head -n1)
case $rel_desc in
  *ImmortalWrt*24.10*) ok '发行版是 ImmortalWrt 24.10' "$rel_desc" ;;
  '')                  bad '发行版是 ImmortalWrt 24.10' '读不到 /etc/openwrt_release' ;;
  *)                   bad '发行版是 ImmortalWrt 24.10' "$rel_desc" ;;
esac
note 'DISTRIB_TARGET/REV' "$(dev '  . /etc/openwrt_release
  printf "%s / r%s / %s\n" "$DISTRIB_TARGET" "$DISTRIB_REVISION" "$DISTRIB_BRANCH"')"
kver=$(devq 'uname -r')
case $kver in
  6.6.*) ok '内核是 6.6.x' "$kver" ;;
  *)     bad '内核是 6.6.x' "实际 $kver" ;;
esac

exp_host=${EXPECT_HOST:-}
if [ -z "$exp_host" ]; then
  exp_host=$(f602_expect_hostname 36)
  note '期望主机名来源' "现场读 Factory@0x24（WAN 侧出厂 MAC）算出来的：$exp_host"
else
  note '期望主机名来源' "FUR602_EXPECT_HOST 覆盖：$exp_host"
fi
wan_mac=$(dev_mac 36); lan_mac=$(dev_mac 42)
note '出厂 MAC' "Factory@0x24(WAN)=$wan_mac  Factory@0x2a(LAN)=$lan_mac"
# 用 uname -n 而不是 hostname：种子里 # CONFIG_BUSYBOX_DEFAULT_HOSTNAME is not set，
# 镜像里压根没链 /bin/hostname（与 30 的快照口径保持一致）。
host=$(devq 'uname -n' | tr -d ' \t')
if [ -n "${exp_host:-}" ]; then
  # 后缀（WAN 出厂 MAC 后 4 位）才是真判据；前缀只是本仓库自己的命名史：
  # AP- → Air- →（09ccd00 起）AirE-。现网那批镜像刷的是 Air-，uci-defaults 只在
  # 「当前值 ∈ 出厂默认／AP-／Air-／AirE-」时才改写，所以保配置升级后前缀也会在
  # 下一次脚本生效时才对上。后缀对、前缀是自家老形态 → PASS 加说明，不判机型缺陷。
  legacy_host=0
  # 名单每一项自带结尾那个短横（见 lib.sh 的 F602_HOST_PREFIXES），这里不能再补一个：
  # 补了就成 AirE--2AA4，实测这条 case 永不命中，上一代镜像的 Air-2AA4 被误判 FAIL。
  for pfx in ${F602_HOST_PREFIXES}; do
    case $host in ${pfx}[0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f]) legacy_host=1 ;; esac
  done
  if [ "$host" = "$exp_host" ]; then
    ok '主机名（AirE-<WAN MAC 后 4 位>）' "$host"
  elif [ "$legacy_host" = 1 ] && [ "${host##*-}" = "${exp_host##*-}" ]; then
    ok '主机名（AirE-<WAN MAC 后 4 位>）' "$host：后缀 ${exp_host##*-} 与 Factory@0x24 那颗一致，只是前缀还是上一代镜像的默认值（本仓库前缀史见 lib.sh 的 F602_HOST_PREFIXES），重新构建刷入后即对上"
  else
    bad '主机名（AirE-<WAN MAC 后 4 位>）' "期望 [$exp_host] / 实际 [$host]：连后缀都对不上，要么 Factory 里的出厂 MAC 读错，要么名字被人为改过"
  fi
else
  # 算不出期望值就 SKIP 而不是 FAIL：拿不到 Factory 是通路问题，不该判成机型缺陷
  skip '主机名（AirE-<WAN MAC 后 4 位>）' '算不出期望值：确认设备 /proc/mtd 里有 Factory 分区、dd/hexdump 可用，或用 FUR602_EXPECT_HOST 指定'
fi
cfg_host=$(uci_get 'system.@system[0].hostname' | tr -d ' \t')
expect_eq 'system.hostname 与内核主机名一致' "$host" "$cfg_host"
if [ -n "$(devq 'if [ -e /etc/uci-defaults/99_device_hostname ]; then echo present; fi')" ]; then
  bad '注入的 uci-defaults 已自我删除' '/etc/uci-defaults/99_device_hostname 还在：脚本没返回 0，或这次是 failsafe 启动（没跑 uci-defaults）'
else
  ok '注入的 uci-defaults 已自我删除' '只生效过一次，用户自己改名不会被覆盖'
fi

# ------------------------------------------------------------ 2. 双布局自洽 ---
section '双布局自洽（U-Boot 环境变量 / DTB / /proc/mtd 三处交叉比对）'
env_label=$(devq 'fw_printenv -n mtd_layout_label' | tr -d ' \t\r\n' | tr 'A-Z' 'a-z')
if [ -z "$env_label" ]; then
  # devq 的退出码恒 0，不能拿它区分「env 读得出但没这一项」和「env 根本读不出」；
  # 改看 /etc/fw_env.config 有没有内容：有 → fw_printenv 能工作 → 该项确实没定义。
  if [ -n "$(devq 'cat /etc/fw_env.config 2>/dev/null')" ]; then
    env_state=missing
  else
    env_state=unreadable
  fi
else
  env_state=$env_label
fi
fwcfg=$(devq 'cat /etc/fw_env.config 2>/dev/null | tr "\n" " " | cut -c1-80')
note '/etc/fw_env.config' "${fwcfg:-（没有：/etc/uci-defaults/30_uboot-envtools 没跑过？）}"
case $env_state in
  missing)   note 'mtd_layout_label' '环境变量里没有这一项 —— 单布局版 bl-mt798x 就这样，等效 default' ;;
  unreadable) bad 'mtd_layout_label' "fw_printenv 读不出（/etc/fw_env.config：${fwcfg:-空}）。修：sh /etc/uci-defaults/30_uboot-envtools" ;;
  default)   note 'mtd_layout_label' 'default' ;;
  'expand(114m)') note 'mtd_layout_label' 'expand(114m)' ;;
  *)         bad 'mtd_layout_label' "取值 [$env_state] 不在 default / expand(114m) 之内，U-Boot 会挑不到布局" ;;
esac
case $env_state in
  'expand(114m)') env_layout=expand ;;
  *)              env_layout=default ;;
esac

ubi_bytes=$(mtd_size ubi || true)
ubi_off=$(mtd_table | awk -F'\t' '$4=="ubi"{print $2}' | head -n1)
[ -n "$ubi_bytes" ] && expect_eq 'ubi 分区起点' "$((FUR602_UBI_START))" "$ubi_off" || bad 'ubi 分区起点' '/proc/mtd 里没有 ubi 分区'
expect_eq 'default 布局 ubi 应为 64 MiB' '67108864' "$((FUR602_UBI_SIZE_DEFAULT))"
expect_eq 'expand 布局 ubi 应为 114 MiB' '119537664' "$((FUR602_UBI_SIZE_EXPAND))"
case $ubi_bytes in
  "$((FUR602_UBI_SIZE_DEFAULT))") mtd_layout=default; ubi_human='64 MiB' ;;
  "$((FUR602_UBI_SIZE_EXPAND))")  mtd_layout=expand;  ubi_human='114 MiB' ;;
  '')                             mtd_layout=unknown; ubi_human='（没读到）' ;;
  *)                              mtd_layout=unknown; ubi_human="$ubi_bytes 字节（两种布局都对不上）" ;;
esac
note '/proc/mtd 里 ubi 的实际大小' "$ubi_human"

# ubinfo 是第三处独立证据（它量的是 UBI 附加之后的擦块数，跟 DTB 不完全同一路）。
# 输出有两代形状，都认（解析在 lib.sh 的 f602_ubinfo_pebs，10 与 90 的夹具共用一份）：
#   mtd-utils 1.x 一行式：UBI device number 0, total 512 LEBs (65138688 bytes, ...)
#   mtd-utils 2.x 键值表（真机 2.2.1）：Total amount of logical eraseblocks:     912 (...)
# 注意它报的字节数按 LEB 算（126976），比 /proc/mtd 的分区大小按 PEB 算（131072）小一圈，
# 所以只能比「擦块数 × PEB 大小 == 分区大小」，直接比字节会一律判成不一致。
ubi_pebs=''; ubi_raw=''; ubi_reserved=''
if have ubinfo; then
  # 先 -d 0 再退 -a：2.x 两个参数都给键值表，1.x 只有 -a 有汇总行。
  ubi_raw=$(devq 'ubinfo -d 0 2>/dev/null || ubinfo -a 2>/dev/null')
  ubi_pebs=$(printf '%s\n' "$ubi_raw" | f602_ubinfo_pebs)
  ubi_reserved=$(printf '%s\n' "$ubi_raw" | f602_ubinfo_reserved)
fi
if [ -n "$ubi_pebs" ] && [ -n "$ubi_bytes" ]; then
  want_pebs=$(( ubi_bytes / FUR602_UBI_PEB ))
  note 'ubinfo 实测擦块数' "$ubi_pebs 个（LEB $FUR602_UBI_LEB / PEB $((FUR602_UBI_PEB)) 字节）"
  # NMBM/BMT 预留的物理擦块报在这一行，它不从上层的可用数里扣：NMBM 是在 MTD 层做重映射
  # 的，UBI 看到的仍是整片（真机 expand：114MiB/128KiB=912 个 LEB，同时报预留 17 个）。
  # 报出来是为了「擦块数比预期少」时能一眼分辨是预留还是分区真的小了。
  [ -n "$ubi_reserved" ] && note 'UBI 预留物理擦块' "$ubi_reserved 个（NMBM/BMT 在 MTD 层重映射，不从上层的擦块数里扣）"
  if [ "$ubi_pebs" = "$want_pebs" ]; then
    ok 'ubinfo 与 /proc/mtd 一致' "$ubi_pebs 个 PEB × 128 KiB = $ubi_bytes 字节"
  else
    bad 'ubinfo 与 /proc/mtd 一致' "ubinfo=$ubi_pebs 个擦块，按 /proc/mtd 应为 $want_pebs 个（$ubi_bytes 字节）。差值多半出在 NMBM/BMT 预留上，跑 ./20-evidence.sh --only ubi,日志 把原始输出发出来对"
  fi
elif [ -n "$ubi_pebs" ]; then
  skip 'ubinfo 与 /proc/mtd 一致' "ubinfo 报 $ubi_pebs 个擦块，但 /proc/mtd 里没有 ubi 分区可比"
else
  skip 'ubinfo 与 /proc/mtd 一致' '没有 ubinfo，或者它的输出形状 f602_ubinfo_pebs 认不出来。mtd-utils 2.2.1 是键值表、1.x 才是一行式汇总，两代都认；真认不出来跑 ./20-evidence.sh --only ubi 把原文发出来。ubi-utils 是本项目的必装包（见 configs 与 workflow 的 RELEASE_CHECK_PACKAGES）'
fi

for pair in "DTB compatible:$dtb_layout" "board_name:$sysfs_layout" "/proc/mtd:$mtd_layout" "U-Boot env:$env_layout"; do
  note "布局证据 ${pair%%:*}" "${pair#*:}"
done
if [ "$dtb_layout" != unknown ] && [ "$dtb_layout" = "$sysfs_layout" ] && [ "$sysfs_layout" = "$mtd_layout" ]; then
  ok '刷进去的镜像三处自洽' "$dtb_layout"
else
  bad '刷进去的镜像三处自洽' "compatible=$dtb_layout board_name=$sysfs_layout mtd=$mtd_layout"
fi
case $EXPECT_LAYOUT in
  auto) note '本次实际布局' "$dtb_layout" ;;
  default|expand)
    if [ "$env_layout" = "$EXPECT_LAYOUT" ] && [ "$dtb_layout" = "$EXPECT_LAYOUT" ]; then
      ok "布局是 $EXPECT_LAYOUT（--expect 指定）" "env 与镜像都是 $EXPECT_LAYOUT"
    else
      bad "布局是 $EXPECT_LAYOUT（--expect 指定）" "env=$env_layout 镜像=$dtb_layout。换布局要重刷对应的 factory.bin，sysupgrade 换不了布局"
    fi ;;
  *) bad 'FUR602_EXPECT_LAYOUT' "只能是 auto|default|expand，当前 $EXPECT_LAYOUT" ;;
esac
if [ "$env_layout" != "$dtb_layout" ] && [ "$dtb_layout" != unknown ]; then
  bad 'env 标签与已刷镜像同 layout' "env=$env_layout 镜像=$dtb_layout：下次从 web failsafe 刷 factory.bin 会按 env 挑布局，现在这个镜像会被刷到另一种布局上（能开机但分区大小对不上）"
else
  ok 'env 标签与已刷镜像同 layout' "$env_layout"
fi

# ---------------------------------------------------------- 3. 出厂分区表 ---
section '出厂分区表'
BL2_RO=1
while IFS=$'\t' read -r devno off size name; do
  note "mtd$devno" "@$off + $size  $name"
done <<MTD
$(mtd_table)
MTD
check_part() {   # check_part <名字> <偏移> <大小>
  local n=$1 off=$2 size=$3 got
  got=$(mtd_table | awk -F'\t' -v n="$n" '$4==n{print $2"/"$3; f=1} END{if(!f) print "missing"}')
  if [ "$got" = "$((off))/$((size))" ]; then ok "分区 $n" "@$off +$size"
  else bad "分区 $n" "实际 [$got]，期望 $((off))/$((size))"; fi
}
check_part BL2         0x0       0x100000
check_part u-boot-env  0x100000  0x80000
check_part Factory     0x180000  0x1e0000
check_part Trace       0x360000  0x20000
check_part FIP         0x380000  0x200000
check_part ubi         0x580000  "$ubi_bytes"
case $dtb_layout in
  default) check_part Tracebak 0x4580000 0x20000; check_part foxfs 0x45a0000 0x3200000 ;;
  expand)
    extra=$(mtd_table | awk -F'\t' '$4=="Tracebak"||$4=="foxfs"{print $4}' | tr '\n' ' ')
    if [ -n "${extra// /}" ]; then
      bad 'expand 布局不该有 Tracebak/foxfs' "还看得到：$extra（env 是 expand 但镜像是 stock 布局的 DTB？）"
    else
      ok 'expand 布局不该有 Tracebak/foxfs' '两个分区都在 ubi 里了'
    fi ;;
esac
# 偏移是按「fixed-partitions 连续排布」累加算的（/proc/mtd 与 sysfs 都不给偏移），
# 这里拿 DT 的节点名单独对一遍 —— 两处独立证据，对不上就是布局有问题或者冒出了整片父分区。
dt_nodes=$(devq 'find -L /sys/firmware/devicetree/base -maxdepth 7 -type d -name "partition@*" 2>/dev/null' |
           sed 's#.*/##' | LC_ALL=C sort | tr '\n' ' ')
dt_miss=''
if [ -n "${dt_nodes// /}" ]; then
  while IFS=$(printf '\t') read -r devno off size name; do
    want_node=$(printf 'partition@%x' "$off")
    case " $dt_nodes " in *" $want_node "*) ;; *) dt_miss="$dt_miss $name→$want_node" ;; esac
  done <<DTM
$(mtd_table)
DTM
  if [ -z "${dt_miss// /}" ]; then
    ok '分区偏移与 DTB 节点名一致' "$(printf '%s' "$dt_nodes" | tr ' ' ',')"
  else
    bad '分区偏移与 DTB 节点名一致' "对不上：${dt_miss# }（偏移是按连续排布累加的；冒出一个覆盖整片的父分区或有空洞就会漂）"
  fi
else
  skip '分区偏移与 DTB 节点名一致' 'DT 下没有 partition@* 节点（不是 fixed-partitions？），偏移只能靠累加推断'
fi
n_parts=$(mtd_table | wc -l | tr -d ' ')
case $dtb_layout in
  default)
    if [ "$n_parts" = 8 ]; then ok '分区总数' '8（DT 里 5 个 + ubi/Tracebak/foxfs）'
    else bad '分区总数' "$n_parts 个，应为 8。多出来的多半是覆盖整片的父分区（spi-nand 全片），少出来就是 DTB 没换过来"; fi ;;
  expand)
    if [ "$n_parts" = 6 ]; then ok '分区总数' '6（DT 里 5 个 + ubi）'
    else bad '分区总数' "$n_parts 个，应为 6。多出来的多半是覆盖整片的父分区（spi-nand 全片），少出来就是 DTB 没换过来"; fi ;;
  *)       note '分区总数' "$n_parts（布局没认出来，不判）" ;;
esac
# 读写性直接读 sysfs 的 flags 位，不用 mtdinfo：真机 mtdinfo 的输出是「键值表」，
# 既没有 Flags: 这一行、也不按 mtdX 打头，上一版那条 awk 在真机上取到空（判据静默失效）。
# MTD_WRITEABLE = 0x400（include/linux/mtd/flash.h），没这一位就是内核认为不能写。
# 真机实测：BL2/Factory/FIP = 0x0（只读，DTS 的 read-only 生效）；
#           u-boot-env/ubi = 0x400（uboot 要存 env、overlay 要落 UBI，必须可写）。
mflags=$(devq 'for d in /sys/class/mtd/mtd[0-9]; do [ -e "$d/flags" ] || continue; printf "%s\t%s\t%s\n" "$(basename $d)" "$(cat $d/name 2>/dev/null)" "$(cat $d/flags)"; done')
if [ -n "$mflags" ]; then
  ro_list=''; rw_list=''
  while IFS=$'\t' read -r dv nm fl; do
    [ -n "$dv" ] || continue
    # mtdNro（同一块分区的只读字符设备）也挂在 /sys/class/mtd 下，但它没有
    # name/flags 这两个属性，读出来是空串。上一版通配写的是 mtd*，空 fl 会被
    # 下面那行补成 "0x"，$(( 0x & 0x400 )) 直接算式语法错，而且脏值还会以
    # 「(mtd0ro) BL2(mtd0)」的形态混进 INFO。通配收窄 + 这里显式跳过，两道都上。
    [ -n "$fl" ] || continue
    case $fl in 0x*|0X*) : ;; *) fl=0x$fl ;; esac
    if [ $(( fl & 0x400 )) -ne 0 ]; then rw_list="$rw_list $nm($dv)"; else ro_list="$ro_list $nm($dv)"; fi
  done <<< "$mflags"
  note 'MTD 读写性（sysfs flags & MTD_WRITEABLE 0x400）' "可写：${rw_list# }｜只读：${ro_list# }"
  ro_missing=''
  for p in BL2 Factory FIP; do
    case " $ro_list " in *" $p("*) : ;; *) ro_missing="$ro_missing $p" ;; esac
  done
  if [ -z "${ro_missing// /}" ]; then
    ok '引导分区是只读的' 'BL2/Factory/FIP 都不带 MTD_WRITEABLE：DTS 的 read-only 生效，误手滑刷错分区不会打坏引导'
  else
    bad '引导分区是只读的' "这几个居然是可写的：${ro_missing# }（read-only 没生效？那刷错 mtd 就直接砖）"
  fi
  case " $rw_list " in
    *" ubi("*) ok 'ubi 分区可写' 'overlay 要落在它上面，不可写就变不成 rw 根' ;;
    *)         bad 'ubi 分区可写' "可写名单里没有 ubi：[$rw_list]" ;;
  esac
else
  skip 'MTD 读写性（sysfs flags & MTD_WRITEABLE 0x400）' '/sys/class/mtd/mtd*/flags 读不到；BL2/Factory/FIP 的 read-only 只能回看 DTS 与 dmesg'
fi
have mtdinfo || note 'mtdinfo 不在设备上' '只影响 mtdinfo 这一路补充证据，上面的读写性判据不依赖它'

# ---------------------------------------------------- 4. UBI 卷与 overlay ---
section 'UBI 与 overlay'
vol_names=$(devq 'for v in /sys/class/ubi/ubi0_*/name; do [ -e "$v" ] && cat "$v"; done' | tr '\n' ' ')
note 'ubi 卷' "${vol_names:-（/sys/class/ubi 下没卷：不是从 UBI 启动的？）}"
has_vol() { case " $vol_names " in *" $1 "*) return 0 ;; *) return 1 ;; esac; }
for v in kernel rootfs rootfs_data; do
  if has_vol "$v"; then ok "UBI 卷 $v" '在'
  else bad "UBI 卷 $v" "缺（现有：${vol_names:-无}）。KERNEL_IN_UBI 方案下 bl-mt798x 要 boot 这三卷" ; fi
done
note '/overlay 挂载' "$(devq 'grep -m1 " /overlay " /proc/mounts' | cut -c1-110)"
if devyes 'grep -q " /overlay ubifs .*rw" /proc/mounts'; then
  ok '/overlay 可写' 'ubifs rw'
else
  bad '/overlay 可写' "$(devq 'grep -m1 " /overlay " /proc/mounts' | cut -c1-110)"
fi
dfline=$(devq 'df -k /overlay' | tail -n1 | tr -s ' ')
note '/overlay 用量' "$dfline"
rootfs_used=$(printf '%s' "$dfline" | awk '{print $3}'); rootfs_total=$(printf '%s' "$dfline" | awk '{print $2}')
if [ -n "$rootfs_total" ] && [ "$rootfs_total" -gt 0 ]; then
  note 'overlay 可用空间' "$(( (rootfs_total-rootfs_used)/1024 )) MiB（expand 布局应该明显比 stock 的多，这是大分区唯一图的东西）"
fi
# bl-mt798x 不传 bootargs：它按 FIT 的 configurations/bundled 挑内核与 FDT，真机上
# /proc/cmdline 是 0 字节（实测 wc -c = 1，就一个换行）。这里只报不判，
# 「根文件系统从哪来」由 /proc/mounts 与 UBI 卷那几条判据负责。
cmdline=$(devq 'cat /proc/cmdline 2>/dev/null' | tr '\n' ' ' | sed 's/[[:space:]]*$//')
if [ -n "$cmdline" ]; then
  note '启动方式（/proc/cmdline）' "${cmdline:0:160}"
else
  note '启动方式（/proc/cmdline）' '空 —— bl-mt798x 不下发 bootargs（靠 FIT 的 configurations/bundled 选内核与 FDT），属正常；根文件系统看 /proc/mounts'
fi

# ------------------------------------------------------------ 5. 软件包名单 ---
section '软件包名单（与 CI 的 RELEASE_CHECK_PACKAGES 同一来源）'
want_pkgs() {
  local wf="$ROOT/.github/workflows/Immortalwrt-MT7981-6.6.yml"
  if [ -r "$wf" ]; then
    awk '
      /^[[:space:]]+RELEASE_CHECK_PACKAGES:[[:space:]]*>-?[[:space:]]*$/ { inb = 1; next }
      inb && /^[[:space:]]{4,}/ { print; next }
      inb { inb = 0 }
    ' "$wf" | tr -s ' \t' '\n\n' | grep -E '^[a-z][a-z0-9._+-]*$' | LC_ALL=C sort -u
    return 0
  fi
  printf '%s\n' kmod-mt7915e mt7981-wo-firmware wpad-openssl uboot-envtools ubi-utils \
    nand-utils kmod-mtd-rw fitblk firewall4 nftables-json openconnect vpnc-scripts \
    kmod-wireguard wireguard-tools luci-proto-openconnect luci-proto-wireguard \
    px5g-standalone default-settings-chn zoneinfo-asia luci-i18n-base-zh-cn
}
list=$(want_pkgs)
n_want=$(printf '%s\n' "$list" | grep -c .)
note '名单来源' "$([ -r "$ROOT/.github/workflows/Immortalwrt-MT7981-6.6.yml" ] && echo '工作流 YAML 现读' || echo '内置兜底清单') / $n_want 项"
case "$(pkgmgr 2>/dev/null)" in
  opkg) inst=$(devq 'opkg list-installed 2>/dev/null' | awk '{print $1}') ;;
  apk)  inst=$(devq 'apk info 2>/dev/null') ;;
  *)    inst=''; bad '包管理器' '设备上既没有 opkg 也没有 apk' ;;
esac
miss=''; hitn=0
while read -r p; do
  [ -n "$p" ] || continue
  if printf '%s\n' "$inst" | grep -qx -- "$p"; then
    hitn=$((hitn+1))
  else
    miss="$miss $p"
  fi
done <<PKG
$list
PKG
if [ -z "${miss// /}" ]; then
  ok "全部 $n_want 个关键包已安装" "逐个对过 opkg list-installed"
else
  bad "全部 $n_want 个关键包已安装" "缺：$miss"
fi
note '已装包总数' "$(printf '%s\n' "$inst" | grep -c .)"

# --------------------------------------------------------------- 6. 无线 ---
section '无线'
mods=$(devq 'awk "{print \$1}" /proc/modules' | tr '\n' ' ')
case " $mods " in
  *mt7915e*) ok 'mt7915e 驱动已加载' "$(printf '%s' "$mods" | tr ' ' '\n' | grep -E '^mt7' | tr '\n' ' ')" ;;
  *)         bad 'mt7915e 驱动已加载' "/proc/modules 里没有 mt7915e：$(printf '%s' "$mods" | cut -c1-120)" ;;
esac
nphys=$(devq 'ls -d /sys/class/ieee80211/phy* 2>/dev/null' | grep -c . )
# MT7981 的片内 WMac 是 DBDC（双频并发）：一个 platform 设备 18000000.wifi 注册出
# phy0/phy1 两个 ieee80211 实例，对应 2G + 5G 两个 AP。上一版按「一颗 WMac 一个 phy」
# 判 1，真机永远 FAIL。2 才是正解；1 说明另一侧没注册（外接前端没认到 / htmode 被关）。
case ${nphys:-0} in
  2) ok 'wiphy 数量（MT7981 DBDC）' '2 个：phy0=2G / phy1=5G，同一颗 18000000.wifi 注册出来的两个实例' ;;
  1) ok 'wiphy 数量（MT7981 DBDC）' '只有 1 个：DBDC 的另一侧没注册，看 dmesg 里 mt798x-wmac / MT7976C 的报错' ;;
  0) bad 'wiphy 数量（MT7981 DBDC）' '/sys/class/ieee80211 下一个 phy 都没有：驱动没起来' ;;
  *) bad 'wiphy 数量（MT7981 DBDC）' "$nphys 个，本机型应为 2（DBDC）" ;;
esac
wphy_drv=$(devq 'for p in /sys/class/ieee80211/phy*; do [ -d "$p" ] && readlink -f "$p/device/driver" ; done' | tr '\n' ' ' | sed 's/[[:space:]]*$//')
note 'wiphy 驱动符号链' "${wphy_drv:-（读不到）}"
# 真机驱动目录叫 mt798x-wmac（DTS 节点 18000000.wifi），不是 mt7981_wmac：mt76 把
# filogic 片内 WMac 的驱动名统一成了带 x 的那个。两个名都认，都不沾边才 FAIL。
case " $wphy_drv " in
  *mt798x-wmac*|*mt7981_wmac*) ok 'phy 挂在片内 WMac 驱动下' "$(printf '%s' "$wphy_drv" | tr ' ' '\n' | sed -n 's#.*/##p' | LC_ALL=C sort -u | tr '\n' ' ')" ;;
  *)                           bad 'phy 挂在片内 WMac 驱动下' "符号链里没有 mt798x-wmac：[$wphy_drv]（挂到 pci 的 mt7915 上就说明认成外接 PCIe 卡了）" ;;
esac
fwok=''; fwmiss=''
for f in mediatek/mt7981_wa.bin mediatek/mt7981_wm.bin mediatek/mt7981_rom_patch.bin mediatek/mt7981_wo.bin; do
  if devyes "[ -s /lib/firmware/$f ]"; then fwok="$fwok $f"; else fwmiss="$fwmiss $f"; fi
done
if [ -z "${fwmiss// /}" ]; then ok 'MT7981 固件三件套 + WO 固件就位' "${fwok# }"
else bad 'MT7981 固件三件套 + WO 固件就位' "缺：$fwmiss"; fi
eep=$(f602_factory_index)
if [ -n "$eep" ]; then
  eepsum=$(devq "dd if=/dev/mtd$eep bs=4096 count=1 2>/dev/null | sha256sum" | cut -c1-16)
  eepnz=$(devq "dd if=/dev/mtd$eep bs=4096 count=1 2>/dev/null | hexdump -v -e '1/1 \"%02x\\n\"' | grep -cv '^00$'")
  if [ "${eepnz:-0}" -gt 0 ]; then ok 'Factory 里的 EEPROM 有内容' "前 4 KiB sha256=${eepsum}… 非零字节数=$eepnz（mt76 靠 nvmem cell 读它，不需要 wapp）"
  else bad 'Factory 里的 EEPROM 有内容' '前 4 KiB 全零：出厂校准数据是空的？' ; fi
else
  skip 'Factory 里的 EEPROM 有内容' '找不到 Factory 分区号'
fi

aps_json=$(devq 'ubus call network.wireless status')
if [ -z "$aps_json" ]; then
  skip 'AP 接口清点' 'ubus call network.wireless status 没输出（wpad/netifd 无线没起来？）'
elif ! command -v jq >/dev/null 2>&1; then
  n_master=$(devq 'iwinfo' 2>/dev/null | grep -c 'Mode: Master')
  expect_eq 'AP 接口数量（iwinfo 粗判，本机没有 jq）' '2' "$n_master"
else
  # 24.10 的 netifd 把 AP 放在 radio.interfaces[]（每项带 ifname/config），老版本放在
  # radio.devices{}（以接口名为键）。只认 devices 形状 → 真机上 aps 全空 → 下面两条
  # 「2.4/5 GHz AP 在广播」双双误判。两种形状都吃、按 ifname 去重、滤掉 sta，
  # 解析收进 lib.sh 的 f602_wireless_aps（真机实测输出：radio0→phy0-ap0、radio1→phy1-ap0）。
  mapfile -t aps < <(printf '%s\n' "$aps_json" | f602_wireless_aps)
  note 'radio/AP 设备对' "$(printf '%s\n' "${aps[@]:-}" | tr '\t' ' ' | tr '\n' ' ' | cut -c1-140)"
  # hostapd 的 20/40 MHz 共存保护是全局日志、不区分 phy，取一次给所有降级判据共用。
  # 只喂 logread（设备端已在第 86 行收过），不为它多跑一条 ssh。
  coex_line=$(printf '%s\n' "$logread_all" \
    | grep -E '20/40 MHz operation not permitted|Fallback to [0-9]+ MHz' \
    | tail -n 2 | sed 's/.*hostapd: //' | tr '\n' ' ' | tr -s ' ')
  band24=0; band5=0; chan_bad=''; ssid_list=''
  for row in "${aps[@]:-}"; do
    [ -n "$row" ] || continue
    ifname=$(printf '%s' "$row" | cut -f2)
    [ -n "$ifname" ] || continue
    # jq 过滤器用数组 + @tsv：本机 jq 不认 @"...\(...)" 这种字符串插值写法
    # （jq: unexpected INVALID_CHARACTER），@tsv 从 jq-1.5 起都有。
    info=$(devjson "ubus call iwinfo info {\\\"device\\\":\\\"$ifname\\\"}" \
            '[(.ssid // "?"),(.mode // "?"),(.channel // 0),(.frequency // 0),(.hwmode // "?"),(.mac // "?"),(.htmode // "?")] | @tsv' 2>/dev/null)
    ssid=$(printf '%s' "$info" | cut -f1); mode=$(printf '%s' "$info" | cut -f2)
    chan=$(printf '%s' "$info" | cut -f3); freq=$(printf '%s' "$info" | cut -f4)
    got_ht=$(printf '%s' "$info" | cut -f7)                    # iwinfo：空口实测带宽
    want_ht=$(printf '%s' "$row"  | cut -f4)                   # netifd config：期望带宽
    ssid_list="$ssid_list $ifname=$ssid"
    case "$mode:$chan" in Master:0|Ap:0|':'*|'::'*) chan_bad="$chan_bad $ifname" ;; esac
    if [ "${freq:-0}" -ge 2400 ] && [ "${freq:-0}" -le 2500 ]; then band24=$((band24+1)); fi
    if [ "${freq:-0}" -ge 4900 ] && [ "${freq:-0}" -le 6000 ]; then band5=$((band5+1)); fi
    note "AP $ifname" "ssid=$ssid mode=$mode ch=$chan freq=$freq ht=$got_ht"
    # ---------------- 期望带宽 vs 实测带宽：40 MHz 被降级只出 INFO，永不 FAIL ----------------
    # 2026-12-06 真机（家里在用的一台，WAN 侧临时开 ssh）取证：uci 里 radio0 htmode=HE40、
    # hostapd conf 里 ht_capab=[HT40+]、`iw phy phy0 info` 的 HE Iftypes: AP 里带
    # HE40/2.4GHz、`iw reg get` 的 CN 给 2400-2483 @ 40 —— 硬件与法规都点头；但每次 ACS
    # 之后 hostapd 都稳定打两行「20/40 MHz operation not permitted on channel pri=1 sec=5
    # based on overlapping BSSes」+「Fallback to 20 MHz」，于是 2.4G 实际以 HE20 上线。
    # 同一时刻 5G 是货真价实的 HE160（客户端 1921.5 MBit/s 160MHz HE-MCS 9 HE-NSS 2）。
    # 结论：这是 hostapd 自己的 20/40 BSS 共存保护，取决于周边 AP 密度（现场扫到 33 颗：
    # ch1 上 17 颗、ch11 上 12 颗，最强邻居 -53 dBm；`iw dev phy0-ap0 survey dump` 实测
    # 本信道 busy/active=44%，同期 5G 只有 3.7%），与本机型补丁无关，镜像不背这个锅。
    # 所以：同宽 -> PASS，被降级 -> INFO（附降级原因与本信道拥挤度），拿不到 -> SKIP；
    # 三条都不进 FAIL，`--expect` 的通过口径不被环境问题带偏。
    want_w=$(printf '%s' "${want_ht:-}" | sed 's/[^0-9]//g')
    got_w=$(printf '%s' "${got_ht:-}"   | sed 's/[^0-9]//g')
    if [ -z "$want_w" ] || [ -z "$got_w" ] || [ "$got_ht" = '?' ]; then
      skip "AP $ifname 实际带宽 vs 期望" "拿不到可比的一侧（netifd config htmode=[$want_ht] / iwinfo htmode=[$got_ht]）：这台 iwinfo 不报 htmode，或 netifd 的 JSON 形状变了。手工核对：uci get wireless.<radio>.htmode 与 ubus call iwinfo info 的 htmode 字段"
    elif [ "$want_w" = "$got_w" ]; then
      ok "AP $ifname 实际带宽 vs 期望" "空口实测 $got_ht，与配置的 $want_ht 同宽"
    else
      # survey 在 `iw dev <if> survey dump` 下（`iw phy X survey dump` 是用法错误，只打
      # usage）。解析放在编译机侧：设备端只负责原文，BusyBox 上没有 awk 的坑要踩。
      busy_pct=''; noise=''
      if have iw; then
        # 值一律从「冒号后面第一段」取，别数 $2：真机的 survey 键是多词的
        # （\tchannel busy time:\t\t223966 ms），按默认 FS 切出来 $2 是 "busy"，
        # +0 变成 0，busy 率就静默算没了（第一版就是这么栽的）。
        busy_noise=$(devq "iw dev $ifname survey dump 2>/dev/null | sed -n '1,120p'" \
          | awk -v want="${freq:-0}" '
              function val(  t) { t = $0
                                  sub(/^[ \t]+/, "", t); sub(/^[^:]+:[ \t]*/, "", t)
                                  sub(/[ \t].*$/, "", t); return t }
              function flush() { if (f == want && a > 0) printf "%d\t%d\t%s\n", f, int(b * 100 / a), n
                                 f = 0; a = 0; b = 0; n = "" }
              /^Survey data/ { flush() }
              /frequency:/            { f = val() + 0 }
              /noise:/                { n = val() }
              /channel active time:/  { a = val() + 0 }
              /channel busy time:/    { b = val() + 0 }
              END { flush() }' | head -n1)
        busy_pct=$(printf '%s' "$busy_noise" | cut -f2)
        noise=$(printf '%s' "$busy_noise"   | cut -f3)
      fi
      # 数字放前面：详情串在两处都会被截断（终端列宽、20 的索引表），拥挤度才是结论
      occ=''; [ -n "$busy_pct" ] && occ="本信道 busy=${busy_pct}%"
      [ -n "$noise" ] && occ="$occ${occ:+、}noise=${noise} dBm"
      [ -n "$occ" ] && occ="$occ，"
      why="${occ}logread 里没有 20/40 那句：降级不是共存保护，查 iw reg get 的带宽上限与 iw phy info 的 HT40/HE40 能力位"
      [ -n "$coex_line" ] && why="${occ}hostapd 自己给的原因：[$coex_line]（20/40 BSS 共存保护，全局日志不分 phy；邻居密度见 survey 的频点数）"
      note "AP $ifname 实际带宽 vs 期望" "配置 $want_ht，空口实测 $got_ht —— 被降级。$why"
    fi
  done
  [ "$band24" -ge 1 ] && ok '2.4 GHz AP 在广播' "找到 $band24 个" || bad '2.4 GHz AP 在广播' 'iwinfo 里没有 2400-2500 MHz 的 AP'
  [ "$band5"  -ge 1 ] && ok '5 GHz AP 在广播' "找到 $band5 个" || bad '5 GHz AP 在广播' 'iwinfo 里没有 4900-6000 MHz 的 AP（MT7976C 是 dbdc，两个频段都该有）'
  if [ -n "${chan_bad// /}" ]; then bad '每个 AP 都定到了信道' "这些还是 ch=0：$chan_bad"; else ok '每个 AP 都定到了信道' 'channel 非 0 即已上线（DFS 雷达跳信道属正常）'; fi
  note 'SSID 一览' "${ssid_list# }"
fi

# --------------------------------------------------------------- 7. 网络 ---
section '网络'
lan_dev=$(uci_get 'network.lan.device' | tr -d ' \t')
wan_dev=$(uci_get 'network.wan.device' | tr -d ' \t')
expect_eq 'lan 段设备' 'br-lan' "$lan_dev"
expect_eq 'wan 段设备' 'wan' "$wan_dev"
brif=$(devq 'for p in /sys/class/net/br-lan/brif/*; do [ -e "$p" ] && basename "$p"; done' | LC_ALL=C sort | tr '\n' ' ')
brif=$(printf '%s' "$brif" | sed 's/[[:space:]]*$//')   # 尾部空格留着会变成「看着一样但不相等」
note 'br-lan 全部成员' "${brif:-（空）}"
# phy0-ap0/phy1-ap0 是两个无线 AP 的 netdev，出厂就在 lan 桥里（本机型无线本来就属 lan）。
# 剔掉无线口再比，才是「DSA 有线用户口」这条判据真正要看的集合；上一版按整份成员表比，
# 真机必然多两项 → 误判成配置错。
brif_wire=$(printf '%s\n' "$brif" | tr ' ' '\n' | grep -cE '^(phy[0-9]+-ap[0-9]+|ath[0-9]+|wlan[0-9]+|ap[0-9]+)$')
brif_lan=$(printf '%s\n' "$brif" | tr ' ' '\n' | grep -vE '^(phy[0-9]+-ap[0-9]+|ath[0-9]+|wlan[0-9]+|ap[0-9]+)$' | LC_ALL=C sort | tr '\n' ' ' | sed 's/[[:space:]]*$//')
expect_eq 'br-lan 成员（DSA 用户口）' 'lan1 lan2 lan3' "${brif_lan:-（空）}"
if [ "${brif_wire:-0}" = 2 ]; then
  note 'br-lan 里的无线口' "2 个（2.4G/5G 两个 AP 都在 lan 桥，出厂即如此）"
elif [ "${brif_wire:-0}" != 0 ]; then
  note 'br-lan 里的无线口' "${brif_wire} 个（本机型应为 2：两个 AP 都得在 lan 桥里才拿得到 lan 侧地址）"
fi
# -------------------------------- 有线 MAC 的来源：Factory nvmem cell 还是随机 ---
# 本机型镜像开着 CONFIG_NET_RANDOM_ETHADDR=y。DTS 只要没给 mac-address 的 nvmem cell，
# mtk_eth_soc 就每轮现摇一颗本地管理位为 1 的随机 MAC（dmesg 那句 generated random MAC
# address），eth0 摇了 lan1..lan3 与 br-lan 一起跟着，于是六个有线口共用一颗每轮都变的
# MAC。主机名反而不受影响：注入的 99_device_hostname 自己去 dd Factory@0x24。已在
# ixmu/immortalwrt@openwrt-24.10 的 target/linux/mediatek/dts/mt7981b-honor-fur-602.dtsi 里补上
# macaddr_factory_24（wan）/ macaddr_factory_2a（lan 侧），写法与 mt7981b-cmcc-a10.dtsi
# 同款。旧镜像上这条判 SKIP 而不是 PASS —— 「没报警」不等于「修好了」。
#
# 判红只押三件与驱动实现细节无关的事：
#   ① 两个锚点口等于出厂值：eth0（gmac0，lan 侧根地址）= Factory@0x2a、
#      wan（switch port@0）= Factory@0x24；
#   ② 六个有线口的本地管理位都为 0 —— 内核摇随机 MAC 必置该位，所以「用户口各派一颗
#      地址」这种新形态里最坏的一种（派出来的还是随机值）也照样能兜住；
#   ③ dmesg 里 generated random MAC address 为 0 条。
# 上一版另外要求 lan1/lan2/lan3 也等于 Factory@0x2a，依据只是旧镜像上「六口共用一颗随
# 机 MAC」的实测（说明用户口继承 master 地址、br-lan 再取成员里最小那颗）；补上 cell 之
# 后 mt7531 是否还走同一条继承链尚未在真机上复验。真改了口径的话上一版会判 FAIL 而不是
# 提示，所以这里把它降级成 note：①②③ 成立即通过，用户口实测形状如实记下来。DTS 修好的
# 镜像刷进去后重跑本脚本，看「lan 用户口与 eth0 的关系」那条 note 就知道继承链还在不在。
mac_cells=$(f602_dt_mac_cells)
n_mac_cell=$(printf '%s\n' "$mac_cells" | grep -c .)
mac_cell_list=$(printf '%s\n' "$mac_cells" | cut -f1 | tr '\n' ' ' | sed 's/[[:space:]]*$//')
eth_macs=$(devq 'for i in eth0 lan1 lan2 lan3 wan br-lan; do
  printf "%s %s\n" "$i" "$(cat /sys/class/net/$i/address 2>/dev/null | tr -d " \t" | tr "A-F" "a-f")"
done')
n_rand=$(printf '%s\n' "$dmesg_all" | grep -c 'generated random MAC address')
if [ "$n_mac_cell" = 0 ]; then
  skip '网卡 MAC 取自 Factory（DTS nvmem cell）' "DTB 里一个带 mac-address 的以太网节点都没有，MAC 仍在每轮重编（实测：$(printf '%s\n' "$eth_macs" | tr '\n' ' ')）。修法：刷含 macaddr_factory_24/_2a 的镜像（ixmu/immortalwrt@openwrt-24.10 的 target/linux/mediatek/dts/mt7981b-honor-fur-602.dtsi），重跑这条会自动变成真判据；在那之前 30 的「MAC 不漂移」会一直 FAIL，属已知问题、不是硬件故障。临时招：fw_setenv ethaddr 08:84:fb:0e:2a:a4（后 4 位取自己机身那颗）"
elif [ ${#wan_mac} -ne 17 ] || [ ${#lan_mac} -ne 17 ]; then
  skip '网卡 MAC 取自 Factory（DTS nvmem cell）' "DTB 里有 $n_mac_cell 个 mac-address 节点，但出厂 MAC 读不全（WAN=[$wan_mac] LAN=[$lan_mac]），没有比对基准。先确认 /proc/mtd 里有 Factory 分区、设备上 dd/hexdump 可用"
else
  mac_hard=''      # 只装「一定算坏」的三件事
  port_shape=''    # lan 用户口是否继承 eth0 —— 只进 note
  n_inherit=0
  for mif in eth0 lan1 lan2 lan3 br-lan wan; do
    got_mac=$(printf '%s\n' "$eth_macs" | awk -v k="$mif" '$1==k{print $2; exit}')
    if [ -z "$got_mac" ]; then mac_hard="$mac_hard $mif=（读不到）"; continue; fi
    case ${got_mac:1:1} in 2|3|6|7|a|b|e|f) mac_hard="$mac_hard $mif=$got_mac 本地管理位为 1（内核现摇的随机 MAC）" ;; esac
    case $mif in
      eth0) [ "$got_mac" = "$lan_mac" ] || mac_hard="$mac_hard eth0=$got_mac≠Factory@0x2a 的 $lan_mac" ;;
      wan)  [ "$got_mac" = "$wan_mac" ] || mac_hard="$mac_hard wan=$got_mac≠Factory@0x24 的 $wan_mac" ;;
    esac
  done
  [ "${n_rand:-0}" = 0 ] || mac_hard="$mac_hard dmesg 里有 $n_rand 条 generated random MAC address"
  for mif in lan1 lan2 lan3; do
    got_mac=$(printf '%s\n' "$eth_macs" | awk -v k="$mif" '$1==k{print $2; exit}')
    if [ "$got_mac" = "$lan_mac" ]; then
      n_inherit=$((n_inherit+1)); port_shape="$port_shape $mif=继承 eth0"
    else
      port_shape="$port_shape $mif=${got_mac:-（读不到）}（独立地址）"
    fi
  done
  note 'lan 用户口与 eth0 的关系' "${port_shape# } —— 判据只锚 eth0，用户口继承与否不判分（口径见上面那段注释）"
  # br-lan 的地址：内核默认取桥端口里最小那颗，除非 userspace 显式指定过（uci network.lan.macaddr）。
  # 两个无线 AP 也在 lan 桥里，算「成员最小值」必须把它们一起算进来，否则永远对不上。
  br_macs=$(devq 'for p in /sys/class/net/br-lan/brif/*; do
  [ -e "$p" ] || continue
  m=${p##*/}
  a=$(cat "/sys/class/net/$m/address" 2>/dev/null | tr -d " \t" | tr "A-F" "a-f")
  [ -n "$a" ] && printf "%s %s\n" "$m" "$a"
done')
  br_min=$(printf '%s\n' "$br_macs" | cut -d' ' -f2 | LC_ALL=C sort | head -n1)
  br_now=$(printf '%s\n' "$eth_macs" | awk '$1=="br-lan"{print $2; exit}')
  note 'br-lan 地址 vs 成员最小值' "br-lan=${br_now:-（读不到）}，成员最小=${br_min:-（无成员）}（$(printf '%s\n' "$br_macs" | tr '\n' ' ')）；相等是内核默认取法，不等通常是 network.lan.macaddr 指定过，两种都不判分"
  if [ -z "${mac_hard// /}" ]; then
    if [ "$n_inherit" = 3 ]; then
      ok '网卡 MAC 取自 Factory（DTS nvmem cell）' "lan 侧（eth0/lan1..lan3/br-lan）= $lan_mac（Factory@0x2a）、wan = $wan_mac（Factory@0x24），本地管理位全 0，dmesg 里没有 generated random MAC address；DTB 命中 $n_mac_cell 个 mac-address 节点：$mac_cell_list"
    else
      ok '网卡 MAC 取自 Factory（DTS nvmem cell）' "锚点口对上了：eth0=$lan_mac（Factory@0x2a）、wan=$wan_mac（Factory@0x24），六个有线口本地管理位全 0，dmesg 无 generated random MAC address；用户口没整片继承 eth0（${port_shape# }），继承链待真机复验，详见 note「lan 用户口与 eth0 的关系」"
    fi
  else
    bad '网卡 MAC 取自 Factory（DTS nvmem cell）' "DTB 里已经有 $n_mac_cell 个 mac-address 节点（$mac_cell_list）却仍不干净：${mac_hard# }。逐条差异在上面，下一步用 ./20-evidence.sh --only dt_mac_cells 把 DTB 那两处原样抓回来对，或确认刷进去的镜像确实是改过 DTS 的那一版"
  fi
fi
lan_ip=$(devjson 'ubus call network.interface.lan status' '[."ipv4-address"[]? | "\(.address)/\(.mask)"] | join(" ")' | head -n1)
expect_eq 'lan 侧地址' '192.168.1.1/24' "$lan_ip"
note 'wan 侧地址' "$(devjson 'ubus call network.interface.wan status' '[."ipv4-address"[]? | .address] | join(" ")' | head -n1)"
if devyes 'pidof dnsmasq >/dev/null'; then ok 'dnsmasq 在跑' "$(devq 'pidof dnsmasq' | tr '\n' ' ')"; else bad 'dnsmasq 在跑' '没进程'; fi
leases=$(devjson 'ubus call dhcp leases' 'keys | length' 2>/dev/null | head -n1)
note 'DHCP 已有租约数' "${leases:-（拿不到：dhcp ubus 对象没注册）}"
if have nft; then
  ruleset=$(devq 'nft list ruleset 2>/dev/null')
  n_chain=$(printf '%s\n' "$ruleset" | grep -cE '^[[:space:]]*(chain|bridge chain)\b')
  n_cnt=$(devq 'nft -a list ruleset 2>/dev/null' | grep -c 'counter')
  if [ "$n_chain" -ge 4 ]; then ok 'firewall4 已下发规则集' "$n_chain 条链 / $n_cnt 个计数器"
  else bad 'firewall4 已下发规则集' "只有 $n_chain 条链"; fi
  # 「有链」只说明 fw4 跑过，判不出 wan 区到底有没有独立处理：zone 拆成空链时也算
  # 「下发过」。真机 32 条链里真正要盯的是下面这三条（都在 table inet fw4 下）。
  if printf '%s\n' "$ruleset" | grep -qE '^[[:space:]]*chain input_wan\b'; then
    ok 'wan 区有独立输入链' 'chain input_wan 在位'
  else
    bad 'wan 区有独立输入链' '规则集里没有 chain input_wan：wan zone 没生效（/etc/config/firewall 的 wan 段被改过，或 fw4 没跑完）'
  fi
  if printf '%s\n' "$ruleset" | grep -qE '^[[:space:]]*jump reject_from_wan\b'; then
    ok 'wan 区默认拒绝在位' 'input_wan 末尾 jump reject_from_wan —— 外网探测拿到的是 reject 不是黑洞，能区分「服务没起」和「被防火墙挡」'
  else
    bad 'wan 区默认拒绝在位' '规则集里没有 jump reject_from_wan：wan 的 input 政策可能被改成 ACCEPT，公网侧等于裸奔'
  fi
  if printf '%s\n' "$ruleset" | grep -qE '^[[:space:]]*oifname "wan" jump srcnat_wan\b'; then
    ok '源 NAT 已下发' 'srcnat 里 oifname wan → srcnat_wan：lan 侧能出去的根因判据'
  else
    bad '源 NAT 已下发' 'srcnat 没跳 srcnat_wan：lan 出不去（wan 段没 set masq，或者压根没有 wan 段）'
  fi
  n_fc=$(printf '%s\n' "$ruleset" | grep -c fullcone)
  [ "${n_fc:-0}" -gt 0 ] && note 'fullcone NAT' "规则集里 $n_fc 处 fullcone：本机型镜像默认开全锥（BT/音视频会议友好），真机实测 2 处"
else
  skip 'firewall4 已下发规则集' '设备上没有 nft'
fi
# BusyBox 1.36 的 nslookup 用法只有 nslookup [HOST [DNSSERVER]]，没有 -t：
# 带上 -t 4 之后它把 4 当 TTL 去解析下一个参数，实测报 invalid number 并且 rc=1，
# 于是这条判据在真机上永远走「不判分」那一支。
if devyes 'nslookup openwrt.org 127.0.0.1 >/dev/null 2>&1'; then
  ok '本机 DNS 能解析' 'nslookup openwrt.org 127.0.0.1 有答'
else
  note '本机 DNS 能解析' '没解析成功。wan 没拿到上游 DNS 时这是正常的（现在网线还插在 WAN 口上就更是），先看 wan 地址再下结论'
fi
note 'br-lan/eth0 收发包计数' "$(devq 'awk "/(br-lan|eth0):/{print}" /proc/net/dev' | tr -s ' ' | cut -c1-100 | tr '\n' '|')"

# -------------------------------------------------- 8. LuCI 中文与时区 ---
section 'LuCI 中文与时区'
# "\$d" 是个真 bug：单引号片段里 bash 不吃引号，ash 在双引号内把 \$ 当字面量 $，
# 于是 -d 判断的对象是字面串 $d，i18n 目录再全也认不出来，这条在有真机的场合永远 FAIL。
lmo=$(devq 'for d in /usr/share/luci/i18n /usr/lib/lua/luci/i18n; do [ -d "$d" ] && ls "$d"; done 2>/dev/null' | grep -iE 'zh[_-]cn' | tr '\n' ' ')
if [ -n "${lmo// /}" ]; then ok '中文语言包已落地' "${lmo% }"; else bad '中文语言包已落地' '两个 i18n 目录里都没有 zh-cn 的 .lmo'; fi
expect_eq 'luci.main.lang' 'auto' "$(uci_get 'luci.main.lang' | tr -d ' \t')"
note '默认语言判据' 'lang=auto 时按浏览器 Accept-Language 走，中文浏览器进 LuCI 就是简中；要钉死：uci set luci.main.lang=zh_cn && uci commit luci'
zone=$(uci_get 'system.@system[0].zonename' | tr -d ' \t')
tzopt=$(uci_get 'system.@system[0].timezone' | tr -d ' \t')
expect_eq '系统时区（default-settings-chn）' 'Asia/Shanghai' "$zone"
expect_eq 'POSIX 时区串' 'CST-8' "$tzopt"
if devyes '[ -f /usr/share/zoneinfo/Asia/Shanghai ]'; then ok 'zoneinfo 里有 Asia/Shanghai' '/usr/share/zoneinfo/Asia/Shanghai'; else bad 'zoneinfo 里有 Asia/Shanghai' '文件不存在，zoneinfo-asia 白装了'; fi
note '设备侧 date' "$(devq 'date "+%F %T %z (%Z)"') / UTC $(devq 'date -u "+%F %T"')"
note 'NTP 服务器' "$(devq 'uci -q get system.ntp.server' | tr '\n' ' ')"

# ------------------------------------------------------------ 9. HTTPS ---
section 'HTTPS'
lhttps=$(devq "uci -q get uhttpd.main.listen_https | tr '\\n' ' '")
lhttp=$(devq "uci -q get uhttpd.main.listen_http | tr '\\n' ' '")
note 'uhttpd listen_http' "${lhttp:-（空）}"
note 'uhttpd listen_https' "${lhttps:-（空）}"
# 证书是 uhttpd 首启时「发现自己要监听 443 却没有证书」才调 px5g 生成的。出厂
# listen_https 在上游 uhttpd.config 里是注释掉的（真机 uci show uhttpd.main 里没有
# listen_https 这一项），所以没证书是正常形态，不该 FAIL。px5g 本身在不在位单独判
# —— 那才是「镜像把 CONFIG_PACKAGE_px5g-mbedtls 摘掉」这种真回归。
if devyes 'command -v px5g >/dev/null 2>&1 || [ -x /usr/sbin/px5g ]'; then
  ok '证书生成器 px5g 就位' "$(devq 'command -v px5g 2>/dev/null || echo /usr/sbin/px5g' | head -n1)"
else
  bad '证书生成器 px5g 就位' '设备上找不到 px5g：将来一开 443 就生成不出证书（config 里的 CONFIG_PACKAGE_px5g-mbedtls 被摘了？）'
fi
if devyes '[ -s /etc/uhttpd.crt ] && [ -s /etc/uhttpd.key ]'; then
  ok '自签证书已生成' "$(devq 'ls -l /etc/uhttpd.crt /etc/uhttpd.key' | tr -s ' ' | tr '\n' ' ' | cut -c1-120)"
elif [ -n "${lhttps// /}" ]; then
  bad '自签证书已生成' "listen_https 已配（$lhttps）却没有 /etc/uhttpd.crt：uhttpd 生成证书失败，443 起不来"
else
  skip '自签证书已生成' '出厂 listen_https 没配 → uhttpd 不听 443，也就没有生成证书的动机（上游 uhttpd.config 的默认形态，真机实测一致）。生成器在位已由上一条判过；要 HTTPS：uci add_list uhttpd.main.listen_https "0.0.0.0:443" && /etc/init.d/uhttpd restart'
fi
if [ -n "${lhttps// /}" ]; then
  code=''
  case $F602_ADDR in
    *:*) code=$(curl -k -m 6 -s -o /dev/null -w '%{http_code}' "https://[${F602_ADDR}]/cgi-bin/luci/" 2>/dev/null || true) ;;
    *)   code=$(curl -k -m 6 -s -o /dev/null -w '%{http_code}' "https://${F602_ADDR}/cgi-bin/luci/" 2>/dev/null || true) ;;
  esac
  case $code in
    200|303|302) ok '本机可访问 https://<设备>/cgi-bin/luci/' "HTTP $code" ;;
    *)           bad '本机可访问 https://<设备>/cgi-bin/luci/' "HTTP [${code:-连不上}]" ;;
  esac
else
  skip '本机可访问 https://<设备>/cgi-bin/luci/' \
        '出厂配置里 listen_https 是注释掉的（上游 uhttpd.config 就这样，443 不听）。要 HTTPS：uci add_list uhttpd.main.listen_https "0.0.0.0:443" && /etc/init.d/uhttpd restart'
fi
# 「本机」= 设备本机，不是编译机。三条理由不能从编译机 curl 过去：
#   ① 镜像里没编 curl（末尾工具清单实测 -curl），uclient-fetch 又会把 4xx 当错误吞掉状态码；
#   ② 出厂 wan 区只放行 22，编译机在 WAN 侧探 80 拿到的 000 是防火墙的答复，不是 uhttpd 的；
#   ③ LuCI 26.x 是 ucode CGI，未登录访问受保护页返回的是 **403 + x-luci-login-required**
#      （真机实测：403，正文 7947 字节的登录页），判据写「必须 200」本身就错。
# 所以在设备上用 busybox nc 手工喂一行请求行自探（NC_SERVER/NC_EXTRA 没编，nc 只能当客户端）。
if have nc; then
  probe=$(f602_dev_http /cgi-bin/luci)
  pcode=$(printf '%s' "$probe" | cut -f1); plogin=$(printf '%s' "$probe" | cut -f2); plen=$(printf '%s' "$probe" | cut -f3)
  case "$pcode" in
    200|302|303) ok '设备本机能访问 http://127.0.0.1/cgi-bin/luci' "HTTP $pcode，正文 ${plen:-0} 字节" ;;
    403) if [ "$plogin" = 1 ]; then   # f602_dev_http 第二列是 0/1 布尔（见 lib.sh），不是字面量 login
           ok '设备本机能访问 http://127.0.0.1/cgi-bin/luci' "HTTP 403 + x-luci-login-required，正文 ${plen:-0} 字节：LuCI 26.x（ucode CGI）未登录访问受保护页就是这个行为，等价于旧版的 302 到登录页"
         else
           bad '设备本机能访问 http://127.0.0.1/cgi-bin/luci' "HTTP 403 但没有 x-luci-login-required：不是 LuCI 的登录跳转，像 uhttpd 自己回的 403（rfc1918_filter？docroot 权限？）"
         fi ;;
    000|'') bad '设备本机能访问 http://127.0.0.1/cgi-bin/luci' "设备自己都连不上 127.0.0.1:80：uhttpd 没在 listen_http（${lhttp:-空}）上监听" ;;
    *)      bad '设备本机能访问 http://127.0.0.1/cgi-bin/luci' "HTTP [$pcode]，正文 ${plen:-0} 字节" ;;
  esac
  sprobe=$(f602_dev_http /luci-static/resources/cbi.js)
  scode=$(printf '%s' "$sprobe" | cut -f1); slen=$(printf '%s' "$sprobe" | cut -f3)
  case "$scode" in
    200) ok '静态资源能出（docroot 正常）' "/luci-static/resources/cbi.js → HTTP 200，${slen:-0} 字节：CGI 与静态两条路都通（真机实测一致）" ;;
    *)   bad '静态资源能出（docroot 正常）' "/luci-static/resources/cbi.js → HTTP [${scode:-无}]：uhttpd 的 home/rf 设置或 /www 挂载有问题（CGI 通不代表 docroot 通）" ;;
  esac
  note '编译机侧访问 http://<设备>/cgi-bin/luci' '不做判据：出厂 wan 区不放行 80，从 WAN 侧探过去拿到「连不上」是防火墙在回答。要在外面验 Web，先加一条 wan→22 那样的放行规则（或临时 uci set uhttpd.main.rfc1918_filter=0）再重跑'
elif have uclient-fetch; then
  uc=$(devq 'uclient-fetch -q -O /dev/null http://127.0.0.1/cgi-bin/luci >/dev/null 2>&1; echo $?' | tr -cd '0-9')
  if [ "${uc:-9}" = 0 ]; then
    ok '设备本机能访问 http://127.0.0.1/cgi-bin/luci' "uclient-fetch 兜底：rc=0（拿到 2xx）。这台设备上没编 nc，取不到更细的状态码"
  else
    skip '设备本机能访问 http://127.0.0.1/cgi-bin/luci' "uclient-fetch rc=${uc:-?}：4xx 会被它当错误、状态码丢掉，不判分（要细判就把 busybox NC 编上）"
  fi
else
  skip '设备本机能访问 http://127.0.0.1/cgi-bin/luci' '设备上既没有 nc 也没有 uclient-fetch，没法自探'
fi
if have uhttpd; then
  theme_list=$(devq "uci -q show luci.themes 2>/dev/null" | sed -n 's#^luci\.themes\.\([^=]*\)=.*#\1#p' | tr '\n' ' ' | sed 's/[[:space:]]*$//')
  mbase=$(devq "uci -q get luci.main.mediaurlbase" | tr -cd '/A-Za-z0-9._-')
  note 'LuCI 主题' "已注册：${theme_list:-（空）}｜出厂默认：${mbase:-（未设，走内置 bootstrap）}"
  if [ -n "$mbase" ]; then
    if devyes "[ -d /www$mbase ]"; then
      ok 'LuCI 默认主题在位' "mediaurlbase=$mbase，/www$mbase 存在"
    else
      bad 'LuCI 默认主题在位' "mediaurlbase=$mbase 但 /www$mbase 不存在：主题包已从 config 摘掉、uci-defaults 又不改用户配置，保配置升级后首页会回落/404。手动 uci set luci.main.mediaurlbase=/luci-static/bootstrap && uci commit luci，或者 firstboot 回出厂态"
    fi
  fi
fi

# --------------------------------------------------------- 10. 服务与日志 ---
section '服务与日志'
# firewall 从名单里拿出来：fw4 的 /etc/init.d/firewall 是「一次性下发器」，不是常驻进程，
# running 恒为假、status 回 active with no instances（真机实测 rc=0/1）。拿 running 判它
# 必误判；它有没有真在干活由上面 nft 那三条判据负责。
for s in network rpcd uhttpd dnsmasq log boot sysntpd; do
  if devyes "/etc/init.d/$s running"; then ok "服务 $s running" ''
  elif devyes "[ -x /etc/init.d/$s ]"; then bad "服务 $s running" '有 init 脚本但没在跑'
  else skip "服务 $s running" '设备上没这个 init 脚本'; fi
done
if devyes '[ -x /etc/init.d/firewall ]'; then
  note '服务 firewall（fw4 非常驻）' "$(devq '/etc/init.d/firewall status 2>&1; echo rc=$?' | tr '\n' ' ' | cut -c1-120) —— 只报不判：fw4 只在 reload 时活着，active with no instances 就是正常形态"
fi
if devyes '[ -x /etc/init.d/sysntpd ]' && ! devyes '/etc/init.d/sysntpd running'; then
  note '时间同步' 'sysntpd 没跑：时间会停在 1970 附近，日志时间戳、证书有效期校验都会受影响。/etc/init.d/sysntpd enable && /etc/init.d/sysntpd start'
fi
# 只认内核真正的致命串，并且**大小写敏感**（grep -cE，不带 -i）：
# 上一版带 -i、又收进了裸的 Oops / panic / error，结果真机 3 条命中全是 ramoops 噪音
# —— -i 让 ramoops 撞上了 Oops，裸 panic 撞上 pstore 那行。原文：
#   OF: reserved mem: ... map non-reusable ramoops@42ff0000
#   pstore: Registered ramoops as persistent store backend
#   ramoops: using 0x10000@0x42ff0000, ecc: 0
# 新串在这台设备上实测命中 0 条。/sys/fs/pstore 是空的（没有上一次崩溃留下的现场）。
fatal_pat='Kernel panic|Internal error: Oops|Oops - |Unable to handle kernel|kernel BUG at|Call trace:|oom-kill:|Killed process|I/O error|mtd.*read error|ubi.*: error|nmbm.*error|bmt.*error'
hits=$(printf '%s\n' "$logread_all" | grep -cE "$fatal_pat")
dmesg_hits=$(printf '%s\n' "$dmesg_all" | grep -cE "$fatal_pat")
note 'logread 行数 / dmesg 行数' "$(printf '%s\n' "$logread_all" | grep -c .) / $(printf '%s\n' "$dmesg_all" | grep -c .)"
if [ "${hits:-0}" = 0 ] && [ "${dmesg_hits:-0}" = 0 ]; then
  ok '日志里没有内核级致命错误' 'panic/Oops/BUG/Call trace/OOM/ubi-nmbm 错误 全 0（pstore 也是空的）'
else
  bad '日志里没有内核级致命错误' "logread 命中 ${hits:-0} 条、dmesg 命中 ${dmesg_hits:-0} 条，先跑 ./20-evidence.sh 收日志"
  printf '%s\n' "$logread_all" "$dmesg_all" | grep -E "$fatal_pat" | head -n 6 | sed 's/^/      /' >&2
fi
warn_hits=$(printf '%s\n' "$logread_all" | grep -icE 'failed|error|refused|denied')
note '日志里 failed/error 行数（不判分，只给个量感）' "${warn_hits:-0}"
note 'eeprom/校准相关日志' "$(printf '%s\n' "$dmesg_all" | grep -iE 'eeprom|caldata|mt79|wmac|wed|18000000' | tail -n 4 | tr '\n' '|' | cut -c1-180)"
note 'NMBM/BBT 相关日志' "$(printf '%s\n' "$dmesg_all" | grep -iE 'nmbm|bmt|spinand|spi-mem|ubi|bad' | tail -n 4 | tr '\n' '|' | cut -c1-180)"
# 上一版这里是一条只讲道理的 note：它既不会在重刷之后变红，也答不出「到底修上没修上」。
# 现在那句噪音的计数变成了「网络」分组那条 MAC 判据的输入（n_rand），这里只留一行量感。
note 'dmesg 里 generated random MAC address' "$n_rand 条（0 才说明有线 MAC 不再每轮重编）—— 判据见「网络」分组的「网卡 MAC 取自 Factory（DTS nvmem cell）」"

# ------------------------------------------------------- 11. 设备工具清单 ---
section '设备工具清单（决定后面哪些判据只能降级）'
# nc 必须列进来：设备本机的 HTTP 自探（f602_dev_http）靠它，缺了就只能降级到 uclient-fetch。
tools='curl wget uclient-fetch nc tcpdump ethtool ss ip ip-full jq pidof logread dmesg nslookup ping6 ubinfo mtdinfo nanddump fw_printenv iwinfo ubus opkg apk'
line=''
for t in $tools; do
  if have "$t"; then line="$line $t"; else line="$line -$t"; fi
done
note '有(前无横杠)/没有' "${line# }"
# 这颗 busybox 没编 busybox 这个「总控」applet（CONFIG_BUSYBOX_DEFAULT_BUSYBOX 没开），
# 所以 busybox 无参跑回 applet not found、--list 也是 —— 上一版这条 INFO 打出来的就是
# 那句报错。版本从包管理器拿，applet 数量数指向 /bin/busybox 的软链（这才是实际可用的接口面）。
bbver=$(devq "opkg list-installed 2>/dev/null" | awk '$1=="busybox"{print $3; exit}')
bbcnt=$(devq 'for d in /bin /sbin /usr/bin /usr/sbin; do ls -l "$d" 2>/dev/null; done' | grep -c 'bin/busybox')
note 'busybox 版本与 applet 数' "${bbver:-（opkg 里查不到 busybox）} / 可调用入口 $bbcnt 个（无参 busybox 与 --list 在这颗镜像里都是 applet not found，属预期）"

summary
