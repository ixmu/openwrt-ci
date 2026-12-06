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
up=$(devq 'uptime' | sed 's/^ *//')
note 'uptime' "$up"
note '内核'   "$(devq 'uname -a')"
note 'CPU/内存' "$(devq 'awk -F: "/MemTotal/{t=\$2} END{print t}" /proc/meminfo' | tr -d ' ') kB + $(devq 'grep -c -e processor /proc/cpuinfo') 核"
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
case $board in
  honor_fur-602-expand) sysfs_layout=expand ;;
  honor_fur-602)        sysfs_layout=default ;;
  *)                    sysfs_layout=unknown ;;
esac
if [ "$sysfs_layout" = unknown ]; then
  bad 'ubus board_name 是本机型的' "实际 [$board]，期望 honor_fur-602 或 honor_fur-602-expand"
else
  ok 'ubus board_name 是本机型的' "$board"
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
  expect_eq '主机名（Air-<WAN MAC 后 4 位>）' "$exp_host" "$host"
else
  # 算不出期望值就 SKIP 而不是 FAIL：拿不到 Factory 是通路问题，不该判成机型缺陷
  skip '主机名（Air-<WAN MAC 后 4 位>）' '算不出期望值：确认设备 /proc/mtd 里有 Factory 分区、dd/hexdump 可用，或用 FUR602_EXPECT_HOST 指定'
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
# 汇总行有两代格式，都认（mtd-utils 2.x / 1.x）：
#   UBI device number 0, total 512 LEBs (65138688 bytes, 62.1 MiB), available 0 LEBs (0 bytes), LEB size 126976 bytes (124.0 KiB)
#   UBI device number 0, total 512 eraseblocks (67108864 bytes, 64.0 MiB), available 0 eraseblocks, PEB size 131072 bytes
# 注意它报的字节数按 LEB 算（126976），比 /proc/mtd 的分区大小按 PEB 算（131072）小一圈，
# 所以只能比「擦块数 × PEB 大小 == 分区大小」，直接比字节会一律判成不一致。
ubi_pebs=''; ubi_raw=''
if have ubinfo; then
  ubi_raw=$(devq 'ubinfo -a 2>/dev/null; ubinfo -d 0 2>/dev/null' |
            sed -n 's/.*total[^0-9]*\([0-9][0-9]*\) *\(LEBs\|eraseblocks\).*/\1/p' | head -n1)
  ubi_pebs=${ubi_raw:-}
fi
if [ -n "$ubi_pebs" ] && [ -n "$ubi_bytes" ]; then
  want_pebs=$(( ubi_bytes / FUR602_UBI_PEB ))
  note 'ubinfo 实测擦块数' "$ubi_pebs 个（LEB $FUR602_UBI_LEB / PEB $((FUR602_UBI_PEB)) 字节）"
  if [ "$ubi_pebs" = "$want_pebs" ]; then
    ok 'ubinfo 与 /proc/mtd 一致' "$ubi_pebs 个 PEB × 128 KiB = $ubi_bytes 字节"
  else
    bad 'ubinfo 与 /proc/mtd 一致' "ubinfo=$ubi_pebs 个擦块，按 /proc/mtd 应为 $want_pebs 个（$ubi_bytes 字节）。差值多半出在 NMBM/BMT 预留上，跑 ./20-evidence.sh --only ubi,日志 把原始输出发出来对"
  fi
elif [ -n "$ubi_pebs" ]; then
  skip 'ubinfo 与 /proc/mtd 一致' "ubinfo 报 $ubi_pebs 个擦块，但 /proc/mtd 里没有 ubi 分区可比"
else
  skip 'ubinfo 与 /proc/mtd 一致' '没有 ubinfo 或它的汇总行格式认不出来（ubi-utils 没装？）。/etc/uci-defaults 里 CONFIG_PACKAGE_ubi-utils 是本项目的必装包'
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
if have mtdinfo; then
  note 'mtdinfo flags（RO 位）' "$(devq 'mtdinfo -a' | awk '/^mtd/{n=$0} /^Flags:/{print n" "$0}' | cut -c1-100 | tr '\n' '|' | cut -c1-180)"
else
  skip 'mtdinfo flags（RO 位）' '设备上没有 mtdinfo（mtd-utils），BL2/Factory/FIP 的 read-only 只能看 DTS 与 dmesg'
fi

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
note '启动方式' "$(devq 'cat /proc/cmdline' | cut -c1-160)"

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
expect_eq 'wiphy 数量（MT7981 WMac）' '1' "$nphys"
note 'wiphy' "$(devq 'for p in /sys/class/ieee80211/phy*; do [ -d "$p" ] && readlink -f "$p/device/driver" ; done' | tr '\n' ' ')"  # 同上：\$ 会被 ash 剥成字面量 $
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
  mapfile -t aps < <(printf '%s' "$aps_json" | jq -r '
      to_entries[] as $r
      | (($r.value.devices // {}) | to_entries[]?
         | select((.value.config.mode // "ap") == "ap" or (.value.config.mode // "") == "" or (.value.config.mode // "") == "Master")
         | "\($r.key)\t\(.key)\t\(.value.up)")' 2>/dev/null)
  note 'radio/AP 设备对' "$(printf '%s\n' "${aps[@]:-}" | tr '\t' ' ' | tr '\n' ' ' | cut -c1-140)"
  band24=0; band5=0; chan_bad=''; ssid_list=''
  for row in "${aps[@]:-}"; do
    [ -n "$row" ] || continue
    ifname=$(printf '%s' "$row" | cut -f2)
    [ -n "$ifname" ] || continue
    # jq 过滤器用数组 + @tsv：本机 jq 不认 @"...\(...)" 这种字符串插值写法
    # （jq: unexpected INVALID_CHARACTER），@tsv 从 jq-1.5 起都有。
    info=$(devjson "ubus call iwinfo info {\\\"device\\\":\\\"$ifname\\\"}" \
            '[(.ssid // "?"),(.mode // "?"),(.channel // 0),(.frequency // 0),(.hwmode // "?"),(.mac // "?")] | @tsv' 2>/dev/null)
    ssid=$(printf '%s' "$info" | cut -f1); mode=$(printf '%s' "$info" | cut -f2)
    chan=$(printf '%s' "$info" | cut -f3); freq=$(printf '%s' "$info" | cut -f4)
    ssid_list="$ssid_list $ifname=$ssid"
    case "$mode:$chan" in Master:0|Ap:0|':'*|'::'*) chan_bad="$chan_bad $ifname" ;; esac
    if [ "${freq:-0}" -ge 2400 ] && [ "${freq:-0}" -le 2500 ]; then band24=$((band24+1)); fi
    if [ "${freq:-0}" -ge 4900 ] && [ "${freq:-0}" -le 6000 ]; then band5=$((band5+1)); fi
    note "AP $ifname" "ssid=$ssid mode=$mode ch=$chan freq=$freq"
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
expect_eq 'br-lan 成员（DSA 用户口）' 'lan1 lan2 lan3' "${brif:-（空）}"
lan_ip=$(devjson 'ubus call network.interface.lan status' '[."ipv4-address"[]? | "\(.address)/\(.mask)"] | join(" ")' | head -n1)
expect_eq 'lan 侧地址' '192.168.1.1/24' "$lan_ip"
note 'wan 侧地址' "$(devjson 'ubus call network.interface.wan status' '[."ipv4-address"[]? | .address] | join(" ")' | head -n1)"
if devyes 'pidof dnsmasq >/dev/null'; then ok 'dnsmasq 在跑' "$(devq 'pidof dnsmasq' | tr '\n' ' ')"; else bad 'dnsmasq 在跑' '没进程'; fi
leases=$(devjson 'ubus call dhcp leases' 'keys | length' 2>/dev/null | head -n1)
note 'DHCP 已有租约数' "${leases:-（拿不到：dhcp ubus 对象没注册）}"
if have nft; then
  n_chain=$(devq 'nft list ruleset 2>/dev/null' | grep -cE '^\s*(chain|bridge chain)\b')
  n_cnt=$(devq 'nft -a list ruleset 2>/dev/null' | grep -c 'counter')
  if [ "$n_chain" -ge 4 ]; then ok 'firewall4 已下发规则集' "$n_chain 条链 / $n_cnt 个计数器"
  else bad 'firewall4 已下发规则集' "只有 $n_chain 条链"; fi
else
  skip 'firewall4 已下发规则集' '设备上没有 nft'
fi
if devyes 'nslookup -t 4 openwrt.org 127.0.0.1 >/dev/null 2>&1'; then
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
if devyes '[ -s /etc/uhttpd.crt ] && [ -s /etc/uhttpd.key ]'; then
  ok '自签证书已生成' "$(devq 'ls -l /etc/uhttpd.crt /etc/uhttpd.key' | tr -s ' ' | tr '\n' ' ' | cut -c1-120)"
else
  bad '自签证书已生成' '/etc/uhttpd.crt 或 .key 不在（uhttpd 启动时才生成：确认 px5g-standalone 装了、uhttpd 真的重启过）'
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
code=''
case $F602_ADDR in
  *:*) code=$(curl -m 6 -s -o /dev/null -w '%{http_code}' "http://[${F602_ADDR}]/cgi-bin/luci/" 2>/dev/null || true) ;;
  *)   code=$(curl -m 6 -s -o /dev/null -w '%{http_code}' "http://${F602_ADDR}/cgi-bin/luci/" 2>/dev/null || true) ;;
esac
case $code in
  200) ok '本机可访问 http://<设备>/cgi-bin/luci/' 'HTTP 200' ;;
  *)   bad '本机可访问 http://<设备>/cgi-bin/luci/' "HTTP [${code:-连不上}]" ;;
esac
if have uhttpd; then
  theme=$(devq 'uci -q get luci.themes.argon | tr -d "\\n"')
  note 'LuCI 主题' "argon -> ${theme:-（没注册）} / bootstrap -> $(devq 'uci -q get luci.themes.bootstrap')"
fi

# --------------------------------------------------------- 10. 服务与日志 ---
section '服务与日志'
for s in network rpcd uhttpd dnsmasq firewall log boot sysntpd; do
  if devyes "/etc/init.d/$s running"; then ok "服务 $s running" ''
  elif devyes "[ -x /etc/init.d/$s ]"; then bad "服务 $s running" '有 init 脚本但没在跑'
  else skip "服务 $s running" '设备上没这个 init 脚本'; fi
done
if devyes '[ -x /etc/init.d/sysntpd ]' && ! devyes '/etc/init.d/sysntpd running'; then
  note '时间同步' 'sysntpd 没跑：时间会停在 1970 附近，日志时间戳、证书有效期校验都会受影响。/etc/init.d/sysntpd enable && /etc/init.d/sysntpd start'
fi
# fatal_pat 里不许出现单引号：整段要塞进设备端 grep 的单引号参数里
fatal_pat='Oops|kernel BUG|Unable to handle kernel|Internal error|out of memory|OOM|oom-killer|Call trace|panic|I/O error|mtd.*read error|ubi.*error|bmt.*error|nmbm.*error'
hits=$(devq "logread 2>/dev/null | grep -icE '$fatal_pat'" | tr -d ' \t')
dmesg_hits=$(devq "dmesg 2>/dev/null | grep -icE '$fatal_pat'" | tr -d ' \t')
note 'logread 行数 / dmesg 行数' "$(devq 'logread 2>/dev/null | wc -l') / $(devq 'dmesg 2>/dev/null | wc -l')"
if [ "${hits:-0}" = 0 ] && [ "${dmesg_hits:-0}" = 0 ]; then
  ok '日志里没有内核级致命错误' "Oops/BUG/Call trace/OOM/ubi-nmbm 错误 全 0"
else
  bad '日志里没有内核级致命错误' "logread 命中 ${hits:-0} 条、dmesg 命中 ${dmesg_hits:-0} 条，先跑 ./20-evidence.sh 收日志"
  devq "logread 2>/dev/null | grep -iE '$fatal_pat' | head -n 6" | sed 's/^/      /' >&2
fi
warn_hits=$(devq "logread 2>/dev/null | grep -icE 'failed|error|refused|denied' " | tr -d ' \t')
note '日志里 failed/error 行数（不判分，只给个量感）' "${warn_hits:-0}"
note 'eeprom/校准相关日志' "$(devq "dmesg 2>/dev/null | grep -iE 'eeprom|caldata|mt79|wmac|wed' | tail -n 4" | tr '\n' '|' | cut -c1-180)"
note 'NMBM/BBT 相关日志' "$(devq "dmesg 2>/dev/null | grep -iE 'nmbm|bmt|spinand|spi-mem|ubi|scsi|bad' | tail -n 4" | tr '\n' '|' | cut -c1-180)"

# ------------------------------------------------------- 11. 设备工具清单 ---
section '设备工具清单（决定后面哪些判据只能降级）'
tools='curl wget uclient-fetch tcpdump ethtool ss ip ip-full jq pidof logread dmesg nslookup ping6 ubinfo mtdinfo nanddump fw_printenv iwinfo ubus opkg apk'
line=''
for t in $tools; do
  if have "$t"; then line="$line $t"; else line="$line -$t"; fi
done
note '有(前无横杠)/没有' "${line# }"
note 'busybox 版本与 applet 数' "$(devq 'busybox | head -n1' | tr -s '\n' ' ') / $(devq 'busybox --list 2>/dev/null | wc -l') 个"

summary
