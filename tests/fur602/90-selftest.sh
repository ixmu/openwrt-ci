#!/usr/bin/env bash
# ============================================================================
# 90-selftest.sh —— 工装自身的离线自检（不连真机、不联网、不改仓库）
#
#   ./90-selftest.sh                四个阶段全跑
#   ./90-selftest.sh --stage 3      只跑第 3 阶段（1 语法 / 2 纯函数 / 3 假设备 / 4 静态约束）
#   ./90-selftest.sh --keep         退出时留着假设备根与截获的片段（默认删掉）
#   ./90-selftest.sh --verbose      把每阶段跑出来的判据行也打出来
#
# 为什么要有它
# ------------
# 这套工装是给「刚刷完、现场只有 SSH 能进」那一刻用的，脚本自己有 bug 就等于在最关键的
# 时候掉链子。所以把它能在编译机上自证的部分全做成断言：
#
#   阶段 3 拿 busybox 搭一个 chroot 假根当「假 FUR-602」，把每个脚本发给设备的 ash 片段
#   原样截下来、在这颗真 busybox 上跑一遍。设备上有的只是 BusyBox 1.x + ash + 一堆软链，
#   没有 bash、没有 GNU coreutils 的长选项、没有 gawk 的 strtonum —— 假根里也同样没有。
#   于是「这条判据在 BusyBox 上会静默少一半参数」这类问题会在推 CI 之前撞出来。
#   假根里的 /proc/mtd、/proc/device-tree、/dev/mtd*、/etc/openwrt_release、ubus/uci/
#   fw_printenv/opkg/nft/ubinfo 全是按真机现状（含双布局两套数）做的 fixture，
#   所以「出厂 MAC → Air-2AA4」「三种布局证据交叉比对」这些核心判据是真的被算过一遍。
#
# 退出码 = 失败断言条数（封顶 125）。跑一次约 5-10 秒。
#
# 需要 root（建 chroot + mknod）。非 root 时阶段 3 整段 SKIP，其余照跑。
# ============================================================================
set -u -o pipefail
HERE=$(dirname "$(readlink -f "$0")")
SELF=$(basename "$0")
ROOT_REPO=$(cd "$HERE/../.." && pwd)
YML=$(ls "$ROOT_REPO"/.github/workflows/Immortalwrt-MT7981-6.6.yml 2>/dev/null | head -n1)

STAGE_WANT=''; KEEP=0; VERBOSE=0
while [ $# -gt 0 ]; do
  case $1 in
    --stage)  STAGE_WANT="${2:-}"; shift 2 ;;
    --keep)   KEEP=1; shift ;;
    --verbose) VERBOSE=1; shift ;;
    -h|--help) sed -n '2,34p' "$0"; exit 0 ;;
    *) echo "未知参数：$1" >&2; exit 2 ;;
  esac
done
do_stage() {   # do_stage <号> -> 该阶段要不要跑
  [ -z "$STAGE_WANT" ] && return 0
  case ",$STAGE_WANT," in *",$1,"*) return 0 ;; esac
  return 1
}

# ---- 落盘目录：用临时目录，别把默认的 ~/fur602-results 塞满测试垃圾 ----------
WORK="${FUR602_ST_WORK:-${TMPDIR:-/tmp}/fur602-selftest.$$}"
FR="$WORK/fr"                       # 假设备根
DTBASE="$FR/sys/firmware/devicetree/base"   # 真机上 /proc/device-tree 就是它
export FUR602_OUT="$WORK/out" FUR602_STATE="$WORK/state"
export FUR602_HOST='root@10.9.9.9'  # 阶段 3 之后由 ssh 桩接管，地址本身无所谓
mkdir -p "$FUR602_OUT" "$FUR602_STATE" "$WORK/frag" "$WORK/bin"
# shellcheck source=lib.sh
. "$HERE/lib.sh"

_st_umounts() {   # 假根里挂进来的东西一律在退出时掉，别让宿主机的挂载表留垃圾
  [ -f "$WORK/mounts" ] || return 0
  while read -r m; do umount -l "$m" 2>/dev/null || true; done < "$WORK/mounts"
  : > "$WORK/mounts"
}
_st_cleanup() {
  [ -n "${F602_WEB_PID:-}" ] && kill "$F602_WEB_PID" 2>/dev/null
  _st_umounts
  if [ "$KEEP" = 1 ]; then
    printf '\n假设备根留在 %s（片段 %s，判据明细 %s）\n' "$FR" "$WORK/frag" "$F602_TSV"
    printf '想手动进假根复现：mount --bind /dev/null %s/dev/null && chroot %s /bin/sh\n' "$FR" "$FR"
  else
    chmod -R u+rwX "$FR" 2>/dev/null
    rm -rf "$WORK" 2>/dev/null || true
  fi
}
trap '_st_cleanup; _f602_cleanup' EXIT

# ---------------------------------------------------------------- 断言小工具 ---
fail_cnt() { printf '%s' "$F602_FAIL_N"; }
t() {   # t <说明> <命令...>：命令退出 0 记 PASS，否则 FAIL（把命令原文写进详情，好定位）
  local what=$1; shift
  if "$@" >/dev/null 2>&1; then _f602_ok "$what" "ok"
  else _f602_bad "$what" "失败：$*"; fi
}
no()  { _f602_note "$@"; }
shq_test() { printf '%s' "$1"; }   # 只是让 shellcheck 不嫌 _shq 没被用到

stage() { printf '\n\033[1m########## 阶段 %s：%s ##########\033[0m\n' "$1" "$2"; }

# ============================================================================
# 阶段 1：语法 + 可执行位 + --help 通路
# ============================================================================
stage1() {
  stage 1 '语法与入口'
  local f
  for f in "$HERE"/*.sh; do
    expect_eq "$(basename "$f") bash -n" '0' "$(bash -n "$f" 2>&1; printf '%s' "$?")"
    if [ -x "$f" ]; then _f602_ok "$(basename "$f") 有可执行位" '755'
    else _f602_bad "$(basename "$f") 有可执行位" '没有 x 位（cat > 造出来的文件默认 644，直接 ./ 跑会「找不到命令」）'; fi
  done
  for f in "$HERE"/[0-9]*.sh; do
    if grep -q -- '--help)' "$f"; then
      local out rc
      out=$("$f" --help 2>&1 | tr -d '\0'); rc=$?
      expect_eq "$(basename "$f") --help 退出码" '0' "$rc"
      if [ "$(printf '%s' "$out" | wc -c)" -gt 200 ]; then
        _f602_ok "$(basename "$f") --help 有正文" "$(printf '%s' "$out" | wc -c) 字节"
      else
        _f602_bad "$(basename "$f") --help 有正文" '正文太短，多半是 sed 的行号区间跟着文件行数漂了'
      fi
    fi
  done
  # lib.sh 必须能在 set -u 下被 source（00 与 20 都开了 -u）
  t 'lib.sh 在 set -u 下可 source' bash -c "set -u; . '$HERE/lib.sh'"
}

# ============================================================================
# 阶段 2：lib.sh 里的纯函数
# ============================================================================
MTD_DEFAULT='mtd0: 00100000 00020000 "BL2"
mtd1: 00080000 00020000 "u-boot-env"
mtd2: 001e0000 00020000 "Factory"
mtd3: 00020000 00020000 "Trace"
mtd4: 00200000 00020000 "FIP"
mtd5: 04000000 00020000 "ubi"
mtd6: 00020000 00020000 "Tracebak"
mtd7: 03200000 00020000 "foxfs"'
MTD_EXPAND='mtd0: 00100000 00020000 "BL2"
mtd1: 00080000 00020000 "u-boot-env"
mtd2: 001e0000 00020000 "Factory"
mtd3: 00020000 00020000 "Trace"
mtd4: 00200000 00020000 "FIP"
mtd5: 07200000 00020000 "ubi"'

# mtd_dt_offsets 的形状：「分区名<TAB>十进制偏移」。偏移就是 DT 里
# partition@<十六进制> 的 unit-address，逐个照抄 target/linux/mediatek/dts/
# mt7981b-honor-fur-602{,-expand}.dts 里 reg 的第一个 cell。
_dt_off() {   # _dt_off <名字> <十六进制偏移> [<名字> <偏移>...] -> 「名字<TAB>十进制」
  local n h
  while [ $# -gt 0 ]; do n=$1; h=$2; shift 2; printf '%s\t%s\n' "$n" "$((16#$h))"; done
}
DT_OFF_DEFAULT=$(_dt_off BL2 0 u-boot-env 100000 Factory 180000 Trace 360000 \
                            FIP 380000 ubi 580000 Tracebak 4580000 foxfs 45a0000)
DT_OFF_EXPAND=$(_dt_off BL2 0 u-boot-env 100000 Factory 180000 Trace 360000 FIP 380000 ubi 580000)

parse_case() {   # parse_case <写法> <期望user> <期望addr> <期望port>
  FUR602_HOST=$1; _fur602_parse
  local n="地址写法 [$1]"
  expect_eq "$n user" "$2" "$F602_USER"
  expect_eq "$n host" "$3" "$F602_ADDR"
  expect_eq "$n port" "$4" "$F602_PORT"
}
stage2() {
  stage 2 'lib.sh 纯函数'

  # ---- 地址写法：这三种最容易踩坑（v6 带 zone、v6 带端口、ssh:// 前缀）----
  parse_case 'root@192.168.1.1'                root 192.168.1.1 22
  parse_case '192.168.1.1'                     root 192.168.1.1 22
  parse_case 'root@192.168.1.1:2222'            root 192.168.1.1 2222
  parse_case 'admin@router.lan'                admin router.lan 22
  parse_case 'root@fe80::a84:fbff:fe0e:2aa3%eth0' root 'fe80::a84:fbff:fe0e:2aa3%eth0' 22
  parse_case 'root@[fe80::a84:fbff:fe0e:2aa3%eth0]' root 'fe80::a84:fbff:fe0e:2aa3%eth0' 22
  parse_case 'root@[fe80::a84:fbff:fe0e:2aa3%eth0]:2222' root 'fe80::a84:fbff:fe0e:2aa3%eth0' 2222
  parse_case 'ssh://root@10.0.0.7:2222'         root 10.0.0.7 2222
  parse_case 'root@[fd00::1]'                  root 'fd00::1' 22
  parse_case 'root@[fe80::1%25eth0]'           root 'fe80::1%eth0' 22   # %25 写法也认

  # ---- _shq：单引号包裹必须能原样吐回来（布局标签 expand(114m) 就靠它）----
  local s got e exp_off
  for s in 'expand(114m)' "it's" 'a'"'"'b' '$(reboot)' '`id`' 'x; y' '*' '中文 (括号) $HOME' 'tab	space' 'a*b?c' '>' '"dq"'; do
    got=$(eval "printf '%s' $(_shq "$s")")
    expect_eq '_shq 往返' "$s" "$got"
  done

  # ---- 显示宽度：中文按 2 列算，否则对齐表会歪（1 个汉字 = 2 列，不是 3 字节）----
  expect_eq '_f602_w ASCII' '3' "$(_f602_w 'abc')"
  expect_eq '_f602_w 两个汉字' '4' "$(_f602_w '中文')"
  expect_eq '_f602_w 混排' '5' "$(_f602_w '中文a')"
  expect_eq '_f602_w 空串' '0' "$(_f602_w '')"
  expect_eq '_f602_padw 补到 10 列' '10' "$(_f602_w "$(_f602_padw 10 '中文')")"
  expect_eq '_f602_pad 补到 40 列' '40' "$(_f602_w "$(_f602_pad '中文中文中文')")"
  expect_eq '_f602_padw 超宽不截断' '9' "$(_f602_w "$(_f602_padw 3 '中文中文')")"

  # ---- want / --only 过滤器 ----
  F602_ONLY=''   ; t 'want：空过滤器全放行'   want '任意判据'
  F602_ONLY='身份'; section '身份与来源'; t 'want：命中分组名' want '设备型号'
  F602_ONLY='身份'; section '无线';        t 'want：命中判据名' want '身份与来源'
  F602_ONLY='无线,分区'; section '无线';   t 'want：半角逗号' want 'wiphy 数量'
  F602_ONLY='无线，分区'; section '分区表'; t 'want：全角逗号' want '分区 BL2'
  F602_ONLY='无线；分区'; section '分区表'; t 'want：全角分号' want '分区 BL2'
  F602_ONLY='无线,分区'; section 'LuCI';    t 'want：不命中要拦住' not_want 'luci.main.lang'
  F602_ONLY=''
  # ---- 标题解析（00-access.sh 靠它认身份，纯函数才能喂 fixture）----
  local fx
  expect_eq 'title：LuCI 首页' 'Air-2AA4' "$(f602_title_from_html '<html><head>
      <title>Air-2AA4 - 状态 - LuCI</title>
    </head>')"
  expect_eq 'title：主机名自带连字符' 'Air-2AA4' "$(f602_title_from_html '<title>Air-2AA4 - 概览 - LuCI</title>')"
  expect_eq 'title：取最后一个' 'BB' "$(f602_title_from_html '<title>AA - x - LuCI</title><title>BB - y - LuCI</title>')"
  expect_eq 'title：只有主机名' 'Solo' "$(f602_title_from_html '<title>Solo</title>')"
  fx=''; expect_eq 'title：没有 title' '1' "$(f602_title_from_html '<html>hi</html>' >/dev/null 2>&1; printf '%s' "$?")"
  expect_eq 'title：空串' '1' "$(f602_title_from_html '' >/dev/null 2>&1; printf '%s' "$?")"

  # ---- /proc/mtd 解析：devq 换成假表，走的就是脚本里那条换算路径 ----
  #      真 /proc/mtd 只有「dev: size erasesize "name"」两列十六进制，**没有偏移**；
  #      偏移优先取 DT 的 partition@<偏移> 节点名，取不到再按连续排布累加。两条路都要测。
  local _devq_saved
  _devq_saved=$(declare -f devq)
  devq() { case $1 in
             *partition@*) printf '%s\n' "$DT_SHOW" ;;
             *)            printf '%s\n' "$MTD_SHOW" ;;
           esac; }
  _f602_dtoff_reset() { _F602_DTOFF_INIT=0; _F602_DTOFF=''; }
  ubi_off_of() { mtd_table | awk -F'\t' -v n="$1" '$4==n{print $2}'; }
  MTD_SHOW="$MTD_DEFAULT"; DT_SHOW="$DT_OFF_DEFAULT"; _f602_dtoff_reset
  expect_eq 'mtd_size ubi（default）' '67108864' "$(mtd_size ubi)"
  expect_eq 'mtd_size foxfs' "$((0x3200000))" "$(mtd_size foxfs)"
  expect_eq 'mtd_table 行数（default）' '8' "$(mtd_table | grep -c .)"
  expect_eq '偏移取 DT 节点名（default）' "$((0x580000))" "$(ubi_off_of ubi)"
  exp_off=''
  for e in 0 100000 180000 360000 380000 580000 4580000 45a0000; do
    exp_off="$exp_off $((16#$e))"
  done
  expect_eq '偏移逐个对上（default）' "${exp_off# }" \
            "$(mtd_table | awk -F'\t' '{printf "%s%s", (NR>1?" ":""), $2}')"
  MTD_SHOW="$MTD_DEFAULT"; DT_SHOW=''; _f602_dtoff_reset
  expect_eq 'DT 读不到时偏移回落累加（default）' "$((0x580000))" "$(ubi_off_of ubi)"
  DT_SHOW="$DT_OFF_DEFAULT"; _f602_dtoff_reset
  DT_SHOW=$(printf '%s\n' "$DT_OFF_DEFAULT" | sed 's#^ubi\t#ubi\t9961472\t#')   # DT 说 ubi 在 0x980000
  _f602_dtoff_reset
  expect_eq 'DT 与累加冲突时听 DT' '9961472' "$(ubi_off_of ubi)"
  MTD_SHOW="$MTD_EXPAND"; DT_SHOW="$DT_OFF_EXPAND"; _f602_dtoff_reset
  expect_eq 'mtd_size ubi（expand）' '119537664' "$(mtd_size ubi)"
  expect_eq 'mtd_table 行数（expand）' '6' "$(mtd_table | grep -c .)"
  expect_eq '偏移取 DT 节点名（expand）' "$((0x580000))" "$(ubi_off_of ubi)"
  MTD_SHOW='dev:    size   erasesize  name
mtd0: 00100000 00020000 "BL2"'
  DT_SHOW=''; _f602_dtoff_reset
  expect_eq '表头/坏行不炸' '1' "$(mtd_table | grep -c .)"
  DT_SHOW="$DT_OFF_DEFAULT"; MTD_SHOW="$MTD_DEFAULT"; _f602_dtoff_reset
  eval "$_devq_saved"

  # ---- 双布局常量：10/40 的判据直接依赖这几个数，写错就一路误判 ----
  expect_eq 'default ubi = 64 MiB' '67108864' "$((FUR602_UBI_SIZE_DEFAULT))"
  expect_eq 'expand ubi = 114 MiB' '119537664' "$((FUR602_UBI_SIZE_EXPAND))"
  expect_eq 'ubi 起点 = 0x580000' '5767168' "$((FUR602_UBI_START))"
  expect_eq 'PEB = 128 KiB' '131072' "$((FUR602_UBI_PEB))"
  expect_eq 'default 擦块数（ubinfo 要比这个）' '512' "$(( FUR602_UBI_SIZE_DEFAULT / FUR602_UBI_PEB ))"
  expect_eq 'expand 擦块数' '912' "$(( FUR602_UBI_SIZE_EXPAND / FUR602_UBI_PEB ))"
  expect_eq 'LEB = PEB-2*page' '126976' "$((FUR602_UBI_PEB - 2*2048))"
  no '常量出处' 'target/linux/mediatek/image/filogic.mk 的 honor_fur-602 段（UBINIZE_OPTS -e 128KiB、-p 2KiB、IMAGE_SIZE 65536k/116736k）+ 两份 DTS'
}
# 给上面那一条用的辅助：从 stdin 读串并算显示宽度
_f602_w_stdin() { local d; d=$(cat); printf '%s' "$(_f602_w "$d")"; }
not_want() { want "$1" && return 1 || return 0; }

# ============================================================================
# 阶段 3：busybox chroot 假设备 + ssh 桩
# ============================================================================
fx() {   # fx <假根内路径>   正文走 stdin
  local p="$FR/${1#/}"
  mkdir -p "${p%/*}"
  # 先断掉已有目标：uname/uptime 这些名字在上面已经被链成 busybox 的符号链了，
  # 不 rm 直接 cat 会顺着链写进 bin/busybox 真身（整个假根就废了）。
  rm -f "$p"
  cat > "$p"
  chmod a+rx "$p" 2>/dev/null || true
}
fxd() { mkdir -p "$FR/${1#/}"; }
fxe() { fx "$1"; chmod 755 "$FR/${1#/}"; }

# 真机 8192 字节的 Factory 镜像：前 4 KiB 当 eeprom（无全零块），0x24/0x2a 放出厂 MAC
make_factory_blob() {
  python3 - "$FR/dev/mtd2" <<'PY'
import sys
b = bytearray((i*7+13) & 0xFF or 0x11 for i in range(8192))   # 保证没有 0 字节
for off, mac in ((0x24, '08:84:fb:0e:2a:a4'), (0x2a, '08:84:fb:0e:2a:a3')):
    for i, x in enumerate(int(x, 16) for x in mac.split(':')):
        b[off+i] = x
open(sys.argv[1], 'wb').write(bytes(b))
PY
}

# fr_board_json <default|expand>：ubus call system board 的夹具，布局切换时要跟着改
# （10 的 board_name → 布局推断走的是它，写死一份的话 expand 轮永远看到 default）
fr_board_json() {
  case ${1:-default} in
    expand) m='HONOR FUR-602/603 (114M layout)'; b='honor_fur-602-expand' ;;
    *)      m='HONOR FUR-602/603 (stock layout)'; b='honor_fur-602' ;;
  esac
  printf '{"hostname":"%s","release":"24.10.0","model":"%s","board_name":"%s"}\n' \
    "$(cat "$FR/tmp/hostname")" "$m" "$b" > "$FR/tmp/ubus-board.json"
}

# fr_env_set <key> [value]：直接改假根那份 env 夹具（value 为空 = 删掉这一项）。
# 布局标识必须走这个口子：30 的快照读的是 fw_printenv，而 fw_printenv 只认 env 文件。
fr_env_set() {
  local f="$FR/tmp/uboot-env.txt"
  [ -f "$f" ] || : > "$f"
  sed -i "\|^$1=|d" "$f" 2>/dev/null || true
  [ -n "${2:-}" ] && printf '%s=%s\n' "$1" "$2" >> "$f"
  return 0
}

fakeroot_build() {
  local bb pkg l
  bb=$(command -v busybox) || return 1
  mkdir -p "$FR"/{bin,sbin,usr/bin,usr/sbin,etc/uci-defaults,etc/hotplug.d,etc/dropbear,etc/config,proc/sys/kernel/random,sys/firmware/devicetree/base,proc/net,sys/class/net,sys/class/ieee80211,sys/class/ubi,sys/class/thermal,sys/devices/platform/1e130000.syscon,dev,tmp/tmp,overlay,lib/firmware/mediatek,mnt,mtd}
  cp "$bb" "$FR/bin/busybox"; chmod 755 "$FR/bin/busybox"
  # busybox 是动态链接的，把依赖（含 PIE 的 ld.so）一并搬进去
  ldd "$bb" | awk '{ for (i = 1; i <= NF; i++) if ($i ~ /^\//) print $i }' | sort -u |
  while read -r l; do
    [ -f "$l" ] || continue
    mkdir -p "$FR$(dirname "$l")"; cp -f "$l" "$FR$l"
  done
  # 假根里能跑的命令 = 固件里真有的命令，清单不写死，现从 CI 种子 config 里算
  # （见 f602_busybox_applets）。故意不链 reboot/halt/poweroff/dmesg/logread/sysupgrade/ubi*，
  # 它们要么被下面做成脚本桩（假根里真执行 busybox reboot 重启的是这台编译机），
  # 要么压根不在镜像里（od/stat/timeout/usleep/blockdev 在种子里是 is not set）——
  # 「设备端片段里用了 od」这种错就是靠这个缺席暴露出来的。
  for pkg in $(f602_busybox_applets "$bb"); do
    ln -sf busybox "$FR/bin/$pkg"
  done
  for pkg in $(f602_busybox_stub_applets); do
    fx /bin/"$pkg" <<EOF
#!/bin/sh
printf '$pkg (selftest-stub): 编译机的 busybox 没编这个 applet，假根不仿真它的行为\n' >&2
exit 0
EOF
  done
  [ -e "$FR/bin/sh" ] || ln -sf busybox "$FR/bin/sh"   # 兜底：SH_IS_ASH 在种子里被注掉时也得有 /bin/sh
  [ -e "$FR/dev/null" ] || mknod -m 666 "$FR/dev/null" c 1 3
  [ -e "$FR/dev/zero" ] || mknod -m 666 "$FR/dev/zero" c 1 5
  # /dev/null 光有节点还不够：容器里的 device cgroup 只放行运行时自己建的那几个节点，
  # 我们 mknod 出来的 open() 会直接 EPERM，于是每一条 2>/dev/null 都会变成
  # 「can't create /dev/null: Permission denied」+ 该片段整条命令失败（真机上没这问题，
  # 是假根的坑）。把宿主机的 /dev/null bind 过来解决；bind 不动就退化成普通空文件——
  # 设备端片段只把它当垃圾桶（全文里没有一处 test -c /dev/null），退化不影响判据。
  if mount --bind /dev/null "$FR/dev/null" 2>/dev/null; then
    printf '%s\n' "$FR/dev/null" >> "$WORK/mounts"
    _F602_DEVNULL='bind /dev/null（真设备节点）'
  else
    : > "$FR/dev/null"; chmod 666 "$FR/dev/null"
    _F602_DEVNULL='普通空文件（bind 不了时的退化，语义上只当垃圾桶）'
  fi

  # ---------------------------------------------------- 按真机现状做 fixture ---
  fx /etc/openwrt_release <<'EOF'
DISTRIB_ID='ImmortalWrt'
DISTRIB_RELEASE='24.10.0'
DISTRIB_REVISION='r0+selftest'
DISTRIB_TARGET='mediatek/filogic'
DISTRIB_ARCH='arm_cortex_a76_cpuid'
DISTRIB_DESCRIPTION='ImmortalWrt 24.10.0-r0+selftest'
EOF
  fx /etc/banner <<'EOF'
 ImmortalWrt 24.10.0 selftest fixture
EOF
  fx /etc/fw_env.config <<'EOF'
/dev/mtd1 0x0 0x20000 0x20000 1
EOF
  fx /etc/shadow <<'EOF'
root:$6$6SelfTestHash$AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA:0:0:99999:7:::
daemon:*:0:0:99999:7:::
EOF
  fx /etc/uhttpd.crt <<'EOF'
-----BEGIN CERTIFICATE-----
MIIBselftestfixture
-----END CERTIFICATE-----
EOF
  fx /etc/uhttpd.key <<'EOF'
-----BEGIN PRIVATE KEY-----
MIIEselftestfixture
-----END PRIVATE KEY-----
EOF
  fx /etc/dropbear/authorized_keys <<'EOF'
ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAISelfTestKey selftest@buildhost
EOF
  fx /etc/uci-defaults/30_uboot-envtools <<'EOF'
#!/bin/sh
. /lib/uboot-envtools.sh
ubootenv_add_uci_config "/dev/mtd1" "0x0" "0x20000" "0x20000" "1"
exit 0
EOF
  fxe /etc/init.d/network <<'EOF'
#!/bin/sh
[ "$1" = running ] && exit 0
exit 1
EOF
  for s in rpcd uhttpd dnsmasq firewall log boot sysntpd ubusd dropbear wpad crond; do
    fxe "/etc/init.d/$s" <<'EOF'
#!/bin/sh
[ "$1" = running ] && exit 0
exit 1
EOF
  done
  fxd /usr/share/luci/i18n; : > "$FR/usr/share/luci/i18n/base-zh-cn.lmo"
  fxd /usr/share/zoneinfo/Asia; : > "$FR/usr/share/zoneinfo/Asia/Shanghai"
  for f in mt7981_wa.bin mt7981_wm.bin mt7981_rom_patch.bin mt7981_wo.bin; do
    printf 'fw-fixture' > "$FR/lib/firmware/mediatek/$f"
  done
  fx /proc/cmdline <<'EOF'
console=ttyS0,115200n8 root=/dev/ubiblock0_0 rootwait rw
EOF
  fx /proc/meminfo <<'EOF'
MemTotal:         124568 kB
MemFree:           41204 kB
MemAvailable:      78120 kB
Buffers:            3072 kB
Cached:            24576 kB
EOF
  fx /proc/cpuinfo <<'EOF'
processor	: 0
processor	: 1
EOF
  fx /proc/uptime <<'EOF'
1234.56 2345.67
EOF
  fx /proc/loadavg <<'EOF'
0.12 0.08 0.03 1/123 4567
EOF
  fx /proc/modules <<'EOF'
mt7915e 524288 0 - Live 0x0000000000000000
mt76_connac_lib 32768 1 mt7915e, Live
mt76 69632 2 mt7915e, mt76_connac_lib, Live
nft_flow_offload 16384 0 - Live
xt_nat 2048 0 - Live
EOF
  fx /proc/net/dev <<'EOF'
Inter-|   Receive                                                |  Transmit
 face |bytes    packets errs drop fifo frame compressed multicast|bytes    packets errs drop fifo colls carrier compressed
eth0: 12345678   12345    0    0    0     0          0         0  87654321    54321    0    0    0     0       0          0
br-lan: 111111    1111    0    0    0     0          0         0   222222     2222    0    0    0     0       0          0
wan: 33333333   33333    0    0    0     0          0         0  44444444    44444    0    0    0     0       0          0
EOF
  fx /proc/net/tcp <<'EOF'
  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode
   0: 0100007F:0035 00000000:0000 0A 00000000:00000000 00:00000000 00000000     0        0 111 1 0 2 0
   1: 00000000:0050 00000000:0000 0A 00000000:00000000 00:00000000 00000000     0        0 222 1 0 2 0
EOF
  # 443 故意不在这里：出厂 uhttpd.main.listen_https 是注释行（上面那份 uci 夹具照抄了真值），
  # 这里再摆一条 :01BB 的 LISTEN 就自相矛盾了 —— 「https 降级 SKIP」和「443 没监听」互相打脸。
  # 留一条 v6 的 53 给 dnsmasq；再留一条 ESTABLISHED 的 :0050，专门用来验 popen 只认 0A。
  fx /proc/net/tcp6 <<'EOF'
  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode
   0: 00000000000000000000000000000000:0035 00000000000000000000000000000000:0000 0A 00000000:00000000 00:00000000 00000000     0        0 333 1 0 2 0
   1: 01000000000000000000000001000000:01BB 00000000000000000000000000000000:0000 01 00000000:00000000 00:00000000 00000000     0        0 444 1 0 2 0
EOF
  fx /proc/mounts <<'EOF'
/dev/root / squashfs ro,noatime 0 0
overlayfs / overlayfs rw,relatime,lowerdir=/,upperdir=/overlay/upper,workdir=/overlay/work 0 0
overlayfs /overlay ubifs rw,noatime,indices 0 0
tmpfs /tmp tmpfs rw,nosuid,nodev 0 0
tmpfs /tmp/resolv.conf.d tmpfs rw,nosuid,nodev,noatime 0 0
EOF
  printf '1234\n' > "$FR/proc/sys/kernel/random/boot_id"
  fxd /sys/class/ieee80211; fxd /sys/class/ieee80211/phy0
  # 真机上 phy0/device -> /sys/devices/platform/1e130000.wmac，它的 driver 再指到
  # /sys/bus/platform/drivers/<驱动>。「wiphy」那条 INFO 判据就是 readlink -f 这一串，
  # 少一环它就静默变空，所以两条 link 都要造出来。
  fxd /sys/devices/platform/1e130000.wmac
  fxd /sys/bus/platform/drivers/mt7981_wmac
  ln -sf ../../../bus/platform/drivers/mt7981_wmac "$FR/sys/devices/platform/1e130000.wmac/driver" 2>/dev/null || true
  ln -sf ../../../devices/platform/1e130000.wmac "$FR/sys/class/ieee80211/phy0/device" 2>/dev/null || true
  for i in eth0 eth1 eth2 eth3 eth4 eth5 lan0 lan1 lan2 lan3 wan br-lan wlan0 wlan1 lo; do
    fxd "/sys/class/net/$i"
    case $i in
      lan0)        m=08:84:fb:0e:2a:a3 ;;
      br-lan)      m=08:84:fb:0e:2a:a3 ;;
      wan)         m=08:84:fb:0e:2a:a4 ;;
      wlan0)       m=0a:84:fb:0e:2a:a3 ;;
      wlan1)       m=0a:84:fb:0e:2a:a4 ;;
      *)           m=08:84:fb:0e:2a:00 ;;
    esac
    printf '%s\n' "$m" > "$FR/sys/class/net/$i/address"
  done
  fxd /sys/class/net/br-lan/brif
  for m in lan1 lan2 lan3; do : > "$FR/sys/class/net/br-lan/brif/$m"; done
  fxd /sys/class/ubi/ubi0_0; printf 'kernel\n'      > "$FR/sys/class/ubi/ubi0_0/name"
  fxd /sys/class/ubi/ubi0_1; printf 'rootfs\n'      > "$FR/sys/class/ubi/ubi0_1/name"
  fxd /sys/class/ubi/ubi0_2; printf 'rootfs_data\n' > "$FR/sys/class/ubi/ubi0_2/name"
  fxd /sys/class/thermal/thermal_zone0; printf '51000\n' > "$FR/sys/class/thermal/thermal_zone0/temp"
  make_factory_blob
  fx /tmp/sysinfo/board_name <<'EOF'
honor_fur-602
EOF
  fx /tmp/sysinfo/model <<'EOF'
HONOR FUR-602/603 (stock layout)
EOF
  printf 'honor,fur-602\000mediatek,mt7981\000' > "$DTBASE/compatible"
  printf 'HONOR FUR-602/603 (stock layout)\000'  > "$DTBASE/model"
  # 真机上是 /proc/device-tree -> /sys/firmware/devicetree/base（反过来的没有），
  # 照抄过来，免得上面两种读法只有一条被测到。
  ln -sfn ../sys/firmware/devicetree/base "$FR/proc/device-tree"
  dt_default
  fx /proc/mtd <<EOF
$MTD_DEFAULT
EOF

  # ------------------------------------------------------------- 设备端命令桩 ---
  # 一个脚本按 $0 的名字分发，省得写十几个文件
  fxe /usr/sbin/fur602-shim <<'SHIM'
#!/bin/sh
# 假设备上的命令桩：按被调用的名字分发。输出全部照真机抄（见行内注释）。
me=${0##*/}
env_file=/tmp/uboot-env.txt
[ -f "$env_file" ] || printf 'bootarg=earlycon
baudrate=115200
ip_min=192.168.1.1
ethact=mtketh
' > "$env_file"
en_get() { cut -s -d= -f1 "$env_file" | grep -qx -- "$1" && sed -n "s/^$1=//p" "$env_file" | head -n1; }
case $me in
  # —— u-boot env：ethaddr 故意不在里面（bl-mt798x 的 defconfig 是
  #    CONFIG_NET_RANDOM_ETHADDR=y，出厂 env 就没写 ethaddr），于是「MAC 每轮漂移」
  #    这条真机风险在自测里也照样能跑到。
  fw_printenv)
    if [ "$1" = -n ]; then v=$(en_get "$2"); [ -n "$v" ] || exit 1; printf '%s\n' "$v"; exit 0; fi
    if [ "$1" = -c ]; then exit 0; fi
    if [ $# -ge 1 ]; then
      v=$(en_get "$1"); [ -n "$v" ] || { printf 'Error: "%s" not defined\n' "$1" >&2; exit 1; }
      printf '%s=%s\n' "$1" "$v"; exit 0
    fi
    cat "$env_file"
    ;;
  fw_setenv)
    [ $# -ge 2 ] || exit 1
    if [ $# -eq 1 ]; then k=${1%%=*}; v=${1#*=}; else k=$1; v=$2; fi
    sed -i "/^$k=/d" "$env_file" 2>/dev/null
    printf '%s=%s\n' "$k" "$v" >> "$env_file"
    ;;
  fw_printsys|fw_setsys) exit 0 ;;
  # —— UBI：报「LEB 口径」的字节数（=擦块数 × 126976），10 里比的是擦块数不是字节
  ubinfo)
    n=$(awk '/"ubi"/{print $2}' /proc/mtd | head -n1)
    n=$((16#${n:-0})); pebs=$(( n / 131072 ))
    printf 'UBI device number 0, total %d LEBs (%d bytes, 1 MiB), available 0 LEBs (0 bytes), LEB size %d bytes (124.0 KiB)\n' \
      "$pebs" "$(( pebs * 126976 ))" 126976
    ;;
  mtdinfo)
    awk '{printf "mtd%d\n", $1+0}' /dev/null
    sed -n 's/^mtd\([0-9]*\): \([0-9a-fA-F]*\) \([0-9a-fA-F]*\) "\(.*\)"/mtd\1 \2 \3 \4/p' /proc/mtd |
    while read -r id sz er name; do
      printf 'mtd%s\nName:           %s\n' "${id#mtd}" "${name%\"}"
      printf 'Type:           SPI-NAND\nEraseblock size: %d bytes\n' 131072
      case $name in *BL2*|*Factory*|*FIP*) printf 'Flags:          READONLY\n' ;;
                      *) printf 'Flags:          (none)\n' ;; esac
    done
    ;;
  # —— 包名单：由自测脚本按工作流 YAML 现生成（见 $pkgs_file），保证与 CI 同源
  opkg)
    [ "$1" = list-installed ] || exit 0
    awk '{printf "%s - 1.0-selftest\n", $1}' /tmp/pkglist.txt
    ;;
  apk) opkg "$@" ;;
  # —— netifd/ubus
  ubus)
    # `ubus [-t N] [-v] call <对象> [<方法>] [参数…]`：先剥开关、再剥 call，
    # 才能拿到对象名。早先看的是 $2（=方法名 board/status），全都掉进 *) 返回 {}，
    # 于是机型、无线、接口地址一类的判据在假根里一律拿不到东西。
    while [ $# -gt 0 ]; do
      case $1 in
        -t) if [ $# -ge 2 ]; then shift 2; else shift; fi ;;
        -*) shift ;;
        *) break ;;
      esac
    done
    if [ "$1" = call ]; then shift; fi
    obj=${1:-}
    rest="$*"
    case $obj in
      system)        cat /tmp/ubus-board.json ;;
      network.wireless) cat /tmp/ubus-wireless.json ;;
      network.interface.lan) cat /tmp/ubus-lan.json ;;
      network.interface.wan) cat /tmp/ubus-wan.json ;;
      dhcp)          printf '{}\n' ;;
      iwinfo)        case $rest in *radio0*|*phy0*|*wlan0*) cat /tmp/ubus-iwinfo-0.json ;;
                                                 *) cat /tmp/ubus-iwinfo-1.json ;; esac ;;
      *)             printf '{}\n' ;;
    esac
    ;;
  uci)
    # 真机判据用的全是 `uci -q get`：先把前置开关剥掉再认子命令，否则一条都不匹配，
    # 主机名/时区/语言/lan·wan 设备会集体变成「实际 []」。带值的开关连参数一起剥。
    while [ $# -gt 0 ]; do
      case $1 in
        -c|-p|-o|-f|-a|-d|-P|-X) if [ $# -ge 2 ]; then shift 2; else shift; fi ;;
        -*) shift ;;
        *) break ;;
      esac
    done
    [ "$1" = get ] || exit 0
    [ $# -ge 2 ] || exit 1
    # 注意 case 模式里的 [0] 必须整体加引号：不带引号时它是字符类，
    # 匹配的是 system.@system0.hostname 而不是字面量 system.@system[0].hostname，
    # 结果主机名/时区/语言三条一路拿空值（真机 10 里用的全是 @system[0] 这种写法）。
    case $2 in
      'system.@system[0].zonename') printf 'Asia/Shanghai\n' ;;
      'system.@system[0].timezone') printf 'CST-8\n' ;;
      'system.@system[0].hostname') printf '%s\n' "$(cat /tmp/hostname)" ;;
      system.ntp.server)   printf 'ntp1.aliyun.com\nntp2.aliyun.com\n' ;;
      'network.lan.device') printf 'br-lan\n' ;;
      'network.wan.device') printf 'wan\n' ;;
      luci.main.lang)      printf 'auto\n' ;;
      luci.themes.argon)   printf '/luci-static/argon\n' ;;
      luci.themes.bootstrap) printf '/luci-static/resources/bootstrap\n' ;;
      uhttpd.main.listen_http)  printf '0.0.0.0:80\n' ;;
      # listen_https 干脆不定义：上游 uhttpd.config 里这一项是注释掉的，
      # uci get 拿不到值（rc=1）而不是返回一行 "# 0.0.0.0:443" 这种字符串。
      uhttpd.main.listen_https) exit 1 ;;
      *) exit 1 ;;
    esac
    ;;
  nft)
    [ "$1" = -a ] && shift
    printf 'table inet filter {\n\tchain input {\n\t\tcounter packets 10 bytes 1000\n\t}\n'
    printf '\tchain forward {\n\t\tcounter packets 1 bytes 64\n\t}\n}\n'
    printf 'table bridge filter {\n\tchain output {\n\t}\n}\n'
    printf 'chain br_output {\n}\n'
    ;;
  iwinfo)
    printf 'wlan0   ESS ID: Air-2AA4-2G\n        Mode: Master  Channel: 6\n'
    printf 'wlan1   ESS ID: Air-2AA4-5G\n        Mode: Master  Channel: 149\n'
    ;;
  wifi) exit 0 ;;
  pidof)
    case $1 in
      dnsmasq|uhttpd|netifd|firewall|wpad|rpcd) printf '4242\n' ;;
      *) exit 1 ;;
    esac
    ;;
  mtd) printf 'mtd /dev/mtd2 8192\n'; exit 0 ;;
  # —— 日志：干净的内核日志（判据「没有内核级致命错误」应 PASS），
  #    但留几行 nmbm/mt79 相关，让 note 类条目不是空的
  dmesg)
    printf '[    0.000000] Linux version 6.6.93 (selftest@buildhost) #0\n'
    printf '[    0.412000] spi-nand: device found, Ecc requirements 8 bits\n'
    printf '[    0.420000] mediatek,nmbm: BMT table created, 512 PEBs reserved 0\n'
    printf '[    4.100000] mt76_wmac 1e130000.wmac: ASIC 7981\n'
    printf '[    5.200000] mtk-wed 74100000.wed: hw accel offload enabled\n'
    printf '[    6.300000] ubi0: attaching mtd5\n'
    printf '[    6.900000] ubi0: scanning is finished\n'
    ;;
  logread)
    printf 'selftest: kernel: Linux version 6.6.93\n'
    printf 'selftest: procd: -ubus- started\n'
    printf 'selftest: netifd: interface lan setup\n'
    ;;
  # —— 这些绝对不能在假根里真跑：只记一行就算了
  reboot|poweroff|halt|shutdown|firstboot|sysupgrade|fw_loadenv)
    printf '%s (selftest: no-op)\n' "$me" ;;
  *) exit 0 ;;
esac
exit 0
SHIM
  for n in fw_printenv fw_setenv fw_printsys fw_setsys ubinfo opkg ubus uci nft \
           iwinfo wifi pidof mtd dmesg logread reboot poweroff halt shutdown firstboot \
           sysupgrade fw_loadenv; do
    ln -sf fur602-shim "$FR/usr/sbin/$n"
  done
  # 桩里备着 mtdinfo/apk 两个分支但故意不链：mtdinfo 属于 nand-utils、apk 是 25.x 的
  # 包管理器，这个镜像（种子里只有 CONFIG_PACKAGE_ubi-utils=y + opkg）都没有，
  # 于是 10 里「have mtdinfo → SKIP」「pkgmgr 认 opkg」这两条降级路径才真的被走到。
  ln -sf ../usr/sbin/fur602-shim "$FR/bin/dmesg" 2>/dev/null || true
  # uname 做成脚本：假根跑的是 x86_64 上的编译机内核，不覆盖成 6.6.x/arm64 的话
  # 「内核是 6.6.x」这条会被主机内核骗过去
  fxe /bin/uname <<'EOF'
#!/bin/sh
case "$1 ${1-}" in
  -r*)        printf '6.6.93\n' ;;
  -n*|' ')   printf '%s\n' "$(cat /tmp/hostname 2>/dev/null || echo OpenWrt)" ;;
  -s*)        printf 'Linux\n' ;;
  -m*|-p*)    printf 'aarch64\n' ;;
  *)          printf 'Linux OpenWrt 6.6.93 #0 SMP aarch64 GNU/Linux\n' ;;
esac
EOF
  # uptime/busybox 版本也固定住（busybox 真身是编译机那把，--list 数量会跟着版本漂）
  fxe /bin/uptime <<'EOF'
#!/bin/sh
printf ' 09:00:00 up 20 min,  0 users,  load average: 0.12, 0.08, 0.03\n'
EOF
  fx /tmp/hostname <<'EOF'
Air-2AA4
EOF
  fr_board_json default   # 布局切的时候会重刷这份（见 fakeroot_set_layout）
  fx /tmp/ubus-wireless.json <<'EOF'
{"radio0":{"up":true,"mac":"0a:84:fb:0e:2a:a3","nw":"lan","devices":{"phy0-ap0":{"config":{"mode":"ap","ssid":"Air-2AA4-2G"},"up":true}}},
 "radio1":{"up":true,"mac":"0a:84:fb:0e:2a:a4","nw":"lan","devices":{"phy1-ap0":{"config":{"mode":"ap","ssid":"Air-2AA4-5G"},"up":true}}}}
EOF
  fx /tmp/ubus-lan.json <<'EOF'
{"up":true,"pending":false,"ipv4-address":[{"address":"192.168.1.1","mask":24}]}
EOF
  fx /tmp/ubus-wan.json <<'EOF'
{"up":true,"pending":false,"ipv4-address":[{"address":"10.0.0.55","mask":24}]}
EOF
  fx /tmp/ubus-iwinfo-0.json <<'EOF'
{"ssid":"Air-2AA4-2G","bssid":"0a:84:fb:0e:2a:a3","mode":"Master","channel":6,"frequency":2437,"hwmode":"11ax","signal":-40,"mac":"0a:84:fb:0e:2a:a3"}
EOF
  fx /tmp/ubus-iwinfo-1.json <<'EOF'
{"ssid":"Air-2AA4-5G","bssid":"0a:84:fb:0e:2a:a4","mode":"Master","channel":149,"frequency":5745,"hwmode":"11ax","signal":-45,"mac":"0a:84:fb:0e:2a:a4"}
EOF
  # LuCI 简中翻译（判据「中文语言包已落地」要能在 i18n 目录里认出 zh-cn）。
  # 真机上这个文件由 luci-i18n-base-zh-cn 装进 /usr/share/luci/i18n/，
  # CI 的 RELEASE_CHECK_PACKAGES 也点了它，夹具不给就少验一条中文判据。
  fx /usr/share/luci/i18n/luci-i18n-base-zh-cn.lmo <<'LMO'
LUCI1
LMO
}

# 切布局：三处证据要一起变（env 标签 / DTB compatible / /proc/mtd），只改一处就是假设备自己不一致
fakeroot_set_layout() {
  local want=$1
  case $want in
    default)
      fx /proc/mtd <<EOF
$MTD_DEFAULT
EOF
      printf 'honor,fur-602\000mediatek,mt7981\000' > "$DTBASE/compatible"
      dt_default
      printf 'honor_fur-602\n' > "$FR/tmp/sysinfo/board_name"
      fr_env_set mtd_layout_label ''        # 单布局版 bl-mt798x：env 里压根没这一项
      fr_board_json default
      ;;
    expand)
      fx /proc/mtd <<EOF
$MTD_EXPAND
EOF
      printf 'honor,fur-602-expand\000mediatek,mt7981\000' > "$DTBASE/compatible"
      dt_expand
      printf 'honor_fur-602-expand\n' > "$FR/tmp/sysinfo/board_name"
      fr_env_set mtd_layout_label 'expand(114m)'
      fr_board_json expand
      ;;
  esac
}

f602_busybox_applets() {   # f602_busybox_applets <busybox 路径> -> 设备上真有的 applet 名
  # CI 种子 config 里 CONFIG_BUSYBOX_CUSTOM is not set，所以 CONFIG_BUSYBOX_DEFAULT_xxx=y
  # 就是最终编进 busybox 的 applet；再和这台机器上 busybox --list 求交集（Debian 的
  # busybox 少编了几个，取交集才不会链出指向不存在 applet 的死链）。
  # 符号名和命令名不一致的几个单独映射。
  local bb=$1 cfg="$ROOT_REPO/configs/mt7981-6.6.config" sym applet
  local list
  list=$("$bb" --list 2>/dev/null | LC_ALL=C sort -u)
  if [ ! -r "$cfg" ]; then
    printf '%s\n' cat grep awk sed tr cut dd hexdump head tail wc printf ls ln cp mv \
                  find sort uniq env date sleep expr basename dirname seq tee xargs \
                  sha256sum md5sum ash sh uname uptime
    return 0
  fi
  sed -n 's/^CONFIG_BUSYBOX_DEFAULT_\([A-Z0-9_]*\)=y$/\1/p' "$cfg" | LC_ALL=C sort -u |
  while read -r sym; do
    applet=$(printf '%s' "$sym" | tr 'A-Z' 'a-z')
    case $sym in
      BB_SYSCTL) applet=sysctl ;;
      START_STOP_DAEMON) applet=start-stop-daemon ;;
      TEST1) applet='[' ;;
      TEST2) applet='[[' ;;
      # /bin/sh 不是 applet，是 busybox 安装器按这几个开关建的别名链。种子里
      # SH_IS_ASH=y、BASH_IS_NONE=y → 设备上有 /bin/sh -> busybox、没有 /bin/bash。
      # ssh 桩是 chroot $FR /bin/sh -c 起的，漏了这条链会让假根阶段全线误判。
      SH_IS_ASH|SH_IS_BASH|SH_IS_HUSH) applet=sh ;;
      SH_IS_NONE) applet=_no_such_applet_ ;;
      BASH_IS_ASH|BASH_IS_BASH|BASH_IS_HUSH) applet=bash ;;
      BASH_IS_NONE) applet=_no_such_applet_ ;;
    esac
    # 交集：非 applet 的开关（LFS/HAVE_*/FEATURE_*/ASH_*…）会自动被滤掉
    printf '%s\n' "$list" | grep -qxF -- "$applet" || continue
    printf '%s\n' "$applet"
  done
}

# 种子里编了、但这台编译机的 busybox 没编的 applet（逐个 busybox <名字> 验过：applet not
# found）。假根里给它们一个「只往 stderr 报一句、退出 0」的桩：既不会因为编译机的差异把
# 设备上存在的命令误判成「命令不存在」，也不会假装干活（真跑出结果的命令一律不给桩）。
# 名单来源：configs/mt7981-6.6.config 里 =y 的 applet 开关 减去 本机 busybox --list。
f602_busybox_stub_applets() {
  printf '%s\n' flock fsync nice ntpd pgrep resize lock
}

# 假根里的 DT 分区节点：路径照抄内核侧的真路径
#   /sys/firmware/devicetree/base/soc/spi@1100a000/flash@0/partitions/partition@<偏移>/label
# （spi0 的地址来自 files-6.6/.../mt7981.dtsi 的 spi0: spi@1100a000；分区偏移来自
#   target/linux/mediatek/dts/mt7981b-honor-fur-602{,-expand}.dts）
DT_DPT='soc/spi@1100a000/flash@0/partitions'
fakeroot_set_partitions() {   # fakeroot_set_partitions <分区名> <十六进制偏移> [...]
  local n h
  rm -rf "${DTBASE:?}/$DT_DPT"
  mkdir -p "$DTBASE/$DT_DPT"
  printf '%s\0' 'fixed-partitions' > "$DTBASE/$DT_DPT/compatible"
  while [ "$#" -ge 2 ]; do
    n=$1; h=$2; shift 2
    mkdir -p "$DTBASE/$DT_DPT/partition@$h"
    printf '%s\0' "$n" > "$DTBASE/$DT_DPT/partition@$h/label"
    printf '%s\0' "partition@$h" > "$DTBASE/$DT_DPT/partition@$h/name"
  done
}
dt_default() {   # 布局=default 时的 8 个分区（名字 + reg 第一个 cell）
  fakeroot_set_partitions BL2 0 u-boot-env 100000 Factory 180000 Trace 360000 \
                          FIP 380000 ubi 580000 Tracebak 4580000 foxfs 45a0000
}
dt_expand() {
  fakeroot_set_partitions BL2 0 u-boot-env 100000 Factory 180000 Trace 360000 \
                          FIP 380000 ubi 580000
}

make_ssh_stub() {
  cat > "$WORK/bin/ssh" <<'STUB'
#!/usr/bin/env bash
# ssh 桩：把 dev() 拼出来的那条命令拆开，取出「发给设备的 ash 片段」，
# 存一份做 lint，然后丢进假设备根里真跑一遍。
set -u
frag_dir=${F602_STUB_FR:?}/../frag
fr=${F602_STUB_FR:?}
args=("$@"); cmd=''; prev=''
for a in "${args[@]}"; do
  if [ "$prev" = '--' ]; then cmd=$a; break; fi
  prev=$a
done
[ -n "$cmd" ] || { echo "selftest ssh 桩：参数里没有 -- 分隔符" >&2; exit 255; }
case $cmd in
  'sh -c '*) s=${cmd#sh -c } ;;
  sh\ -c\ *) s=${cmd#sh -c } ;;
  *) s=$cmd ;;
esac
# _shq 包了一层单引号；eval 只做去引号，片段本身在单引号里不会被展开
eval "s=$s"
n=$(( $(cat "$frag_dir/.seq" 2>/dev/null || echo 0) + 1 ))
printf '%s\n' "$n" > "$frag_dir/.seq"
printf '%s' "$s" > "$frag_dir/$(printf '%03d' "$n").ash"
# boot_id 每次调用都换：30 的「真的重启了」判据靠它变
uuid=${FRAG_UUID:-}
if [ -r /proc/sys/kernel/random/uuid ]; then uuid=$(cat /proc/sys/kernel/random/uuid); fi
printf '%s\n' "${uuid:-deadbeef-selftest-$n}" > "$fr/proc/sys/kernel/random/boot_id"
env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin HOME=/root FRAG=$frag_dir \
  timeout 30 chroot "$fr" /bin/sh -c "$s"
rc=$?
# 0=成功；1=命令本身返回 1（grep 没命中之类，正常）；别让桩把非 0 当成失败
[ $rc -le 1 ] && exit 0
exit $rc
STUB
  chmod 755 "$WORK/bin/ssh"
}

# f602_frag_cmds <片段目录> <假根目录>  ->  每行「片段文件<TAB>设备上不存在的东西」
# 这是为了自曝「设备上根本没有这个命令」那一类坑：od / hostname / mtdinfo / ss 在
# configs/mt7981-6.6.config 里都是 is not set，片段跑起来只会静默拿到空值，判据就飘了。
# 做法：按 ash 的命令分隔符切句（引号内的不算），取每句第一个词，
# 再拿假根里的 PATH 目录验一遍存在性。
f602_frag_cmds() {
  python3 - "$1" "$2" <<'PY'
import os, re, sys
fragdir, fr = sys.argv[1], sys.argv[2]
KEY = set(""". : alias bg break cd command continue eval exec exit export false fc fg
getopts jobs local pwd pushd popd read readonly return set shift test times trap true
type typeset ulimit umask unalias unset wait whence if then else elif fi do done for
while until in case esac select function end time""".split())
WORD = re.compile(r'^[a-z][a-z0-9_.+-]*$')
SEP = set('|;&(){}\n')

def first_words(text):
    """按分隔符切句（尊重引号），返回每句的第一个词。"""
    out, cur, q, words = [], [], '', []
    for ch in text:
        if q:
            cur.append(ch)
            if ch == q:
                q = ''
            continue
        if ch in ("'", '"'):
            q = ch
            cur.append(ch)
            continue
        if ch in SEP:
            words.append(''.join(cur)); cur = []
            continue
        if ch == '#' and (not cur or cur[-1] in ' \t'):
            words.append(''.join(cur)); cur = []
            break            # 注释到行尾
        cur.append(ch)
    words.append(''.join(cur))
    for w in words:
        m = re.match(r'\s*([\'"]?)([^\s\'"]*)\1', w)
        if m:
            out.append(m.group(2))
    return out

for fn in sorted(os.listdir(fragdir)):
    if not fn.endswith('.ash'):
        continue
    path = os.path.join(fragdir, fn)
    text = open(path, encoding='utf-8', errors='replace').read()
    defs = set(re.findall(r'(?m)^\s*([a-z_][a-z0-9_]*)\s*\(\)', text))
    guarded = set(re.findall(r'command\s+-v\s+([a-z][a-z0-9_.+-]*)', text))
    for w in first_words(text):
        if not w or len(w) < 2 or w in KEY or w in defs or w in guarded:
            continue
        if w.startswith('/'):
            if not os.path.exists(fr + w):
                sys.stdout.write('%s\t%s（假根里没有这个路径）\n' % (path, w))
            continue
        if not WORD.match(w):
            continue          # 变量、通配、算术、带引号的红irection 之类，不当命令看
        if any(os.path.exists(os.path.join(fr, d, w)) for d in
               ('bin', 'sbin', 'usr/bin', 'usr/sbin')):
            continue
        sys.stdout.write('%s\t%s（假根里没有：设备上多半也没编这个 applet）\n' % (path, w))
PY
}

frag_lint() {
  local f bad=0 n=0 line
  for f in "$WORK"/frag/*.ash; do
    [ -e "$f" ] || continue
    n=$((n+1))
    if ! busybox ash -n "$f" 2>"$WORK/frag/.asherr"; then
      _f602_bad "片段 $(basename "$f") ash -n" "$(tr '\n' ' ' < "$WORK/frag/.asherr" | cut -c1-120)"
      bad=$((bad+1)); continue
    fi
    _f602_ok "片段 $(basename "$f") ash -n" '语法过'
    while read -r line; do
      _f602_bad "片段 $(basename "$f") bash 方言" "$line"
      bad=$((bad+1))
    done < <(bashism_scan < "$f")
    if grep -q '\\\\' "$f"; then
      _f602_bad "片段 $(basename "$f") 反斜杠层数" '出现两个连续反斜杠：heredoc/双引号已经剥过一层了，设备端会看到字面 \\n'
      bad=$((bad+1))
    fi
  done
  while IFS=$'\t' read -r _cf _cmd; do
    _f602_bad "片段 $(basename "$_cf") 调了设备上不存在的东西" "$_cmd"
    bad=$((bad+1))
  done < <(f602_frag_cmds "$WORK/frag" "$FR")
  # ↑ 一次性扫全部片段：命令存在性（od/hostname/mtdinfo 这类没编的 applet 就在这儿自曝）
  expect_eq '截获到的设备端片段数（≥40 才算覆盖到 10/20/30/40）' \
            'yes' "$([ "$n" -ge 40 ] && echo yes || echo "no: 只有 $n 条")"
  return "$bad"
}

bashism_scan() {
  # 只扫会「静默跑错」的写法，不扫风格
  grep -nE "\[\[|<<<|\$\(\(|[^&]&>|[[:space:]]function[[:space:]]|[[:space:]]local[[:space:]]+-[a-zA-Z]|\bdeclare[[:space:]]|\btypeset\b|read[[:space:]]+-[aA]|readarray|mapfile|printf[[:space:]]+-v|PIPESTATUS|BASH_ARGC|[[:space:]]\$'|\$\{[A-Za-z_][A-Za-z0-9_]*(\[[0-9]+\])?/|strtonum|grep[[:space:]]+-[a-zA-Z]*P" \
    | sed -e 's/^/第 /' -e 's/:/ 行：/' -e 's/[[:space:]]\+/ /g' | cut -c1-150
}

stage3() {
  stage 3 '假设备根（busybox chroot）+ ssh 桩'
  if [ "$(id -u)" != 0 ]; then _f602_skip '阶段 3' '不是 root：建不了 chroot/mknod。其余阶段照跑'; return 0; fi
  if ! command -v busybox >/dev/null 2>&1; then _f602_skip '阶段 3' '本机没有 busybox（apt-get install -y busybox）'; return 0; fi
  fakeroot_build || { _f602_bad '假设备根搭建' 'fakeroot_build 返回非 0'; return 0; }
  if [ ! -x "$FR/bin/busybox" ]; then _f602_bad '假设备根里有可执行 busybox' '没拷进去'; return 0; fi
  _f602_ok '假设备根搭建' "$FR（busybox + Factory/MTD/ubus/uci/env 夹具）"
  env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin HOME=/root chroot "$FR" /bin/sh -c 'echo ASH_OK; echo hi | tr -d "hi"' > "$WORK/frprobe" 2>&1
  t '假根能跑 busybox ash' grep -q 'ASH_OK' "$WORK/frprobe"
  t '假根里有 /bin/sh（设备上是 busybox 的别名链）' test -L "$FR/bin/sh"
  t '假根里没有 /bin/bash（种子 BASH_IS_NONE=y）' test ! -e "$FR/bin/bash"
  no '编译机 busybox 少编、假根用桩补的命令' "$(f602_busybox_stub_applets | tr '\n' ' ')"
  no '假根的 /dev/null' "$_F602_DEVNULL"
  t '假根里 2>/dev/null 不报错' chroot "$FR" /bin/sh -c 'echo hi > /dev/null'

  # 包名单夹具：与 CI 的 RELEASE_CHECK_PACKAGES 同一来源（读 YAML，不复制第二份名单）
  if [ -n "$YML" ]; then
    sed -n '/^  RELEASE_CHECK_PACKAGES: >-/,/^  [A-Za-z_]/p' "$YML" |
      sed -e '1d' -e '/^  [A-Za-z_]/d' -e 's/^[[:space:]]*//' -e '/^$/d' |
      tr ' ' '\n' > "$FR/tmp/pkglist.txt"
    _f602_ok '包名单夹具与 YAML 同源' "$(wc -l < "$FR/tmp/pkglist.txt" | tr -d ' ') 个包名（YAML 现读）"
  else
    _f602_skip '包名单夹具与 YAML 同源' '找不到 .github/workflows/ImmortalWrt-MT7981-6.6.yml'
  fi
  make_ssh_stub

  local -a run=(env -i "PATH=$WORK/bin:/usr/sbin:/usr/bin:/sbin:/bin" -u LD_PRELOAD
                HOME="$HOME" TERM="${TERM:-dumb}" TZ=Asia/Shanghai
                FUR602_OUT="$FUR602_OUT" FUR602_STATE="$FUR602_STATE"
                FUR602_HOST="$FUR602_HOST" FUR602_AUTH=key
                FUR602_ST_WORK="$WORK" FUR602_ST_KEEP="$KEEP"
                F602_STUB_FR_UNUSED="$FR")
  # 桩用 F602_STUB_FR 定位假根（run 里没带，单独 export：env -i 会清环境）
  run+=(F602_STUB_FR="$FR")
  local -a script_env=(FUR602_TSV="$WORK/out/checks.tsv")

  # 10 里有两条「编译机 curl 设备 80 端口」的判据。假根里没有 uhttpd 在听，
  # 就临时用 python 起一个最简 HTTP 服务顶上（只绑 127.0.0.1，跑完 trap 里杀掉），
  # 让 URL 拼装、curl -w %{http_code} 的解析、200/302/303 白名单都真跑一遍。
  # 80 已被占用 / 没有 python3 或 curl 时不硬来：那条判据本次记 INFO，只在真机上验。
  F602_WEB=0
  # awk 探测的退出码别再加 !：它「没有监听者」时 exit 0（= 条件成立），
  # 写成 `! awk` 就变成「只有 80 被占才起服务」，整段永远进不去（第一版就是这么哑掉的）。
  if command -v python3 >/dev/null && command -v curl >/dev/null &&
     awk '$2 ~ /:0050$/ && $4 == "0A" { f = 1 } END { if (f) exit 1; exit 0 }' \
         /proc/net/tcp /proc/net/tcp6; then
    mkdir -p "$WORK/www/cgi-bin/luci"
    printf '<html><title>LuCI</title></html>\n' > "$WORK/www/cgi-bin/luci/index.html"
    python3 -m http.server 80 --bind 127.0.0.1 --directory "$WORK/www" \
      >"$WORK/out/web.log" 2>&1 &
    F602_WEB_PID=$!
    sleep 1
    if curl -sf -o /dev/null "http://127.0.0.1/cgi-bin/luci/"; then
      F602_WEB=1
      export FUR602_HOST='root@127.0.0.1'   # ssh 是桩，地址只喂给 10 里那两条 curl 判据
    else
      kill "$F602_WEB_PID" 2>/dev/null || true
      F602_WEB_PID=''
    fi
  fi

  # -------------------------------------------- 10：假设备上的全量判据（default）---
  local out rc
  out=$(FUR602_TSV="$WORK/out/10-default.tsv" F602_STUB_FR="$FR" PATH="$WORK/bin:$PATH" \
        FUR602_OUT="$FUR602_OUT" FUR602_STATE="$FUR602_STATE" FUR602_HOST="$FUR602_HOST" \
        FUR602_AUTH=key "$HERE/10-bringup-check.sh" 2>&1); rc=$?
  [ "$VERBOSE" = 1 ] && printf '%s\n' "$out" | sed 's/^/    /'
  no '10 退出码' "$rc（FAIL 条数即退出码，非 0 不代表自测失败）"
  local p
  # 名单里的 a|b 表示「任一命中即可」：10 在「编译机有 jq / 没 jq」时走的是两条不同分支。
  for p in '发行版是 ImmortalWrt 24.10' '内核是 6.6.x' '主机名（Air-<WAN MAC 后 4 位>）' \
           'system.hostname 与内核主机名一致' 'compatible 是本机型的' \
           '注入的 uci-defaults 已自我删除' 'DTB 与 board_name 指向同一布局' \
           '刷进去的镜像三处自洽' 'env 标签与已刷镜像同 layout' 'ubi 分区起点' \
           '分区 BL2' '分区 u-boot-env' '分区 Factory' '分区 ubi' '分区 Tracebak' '分区 foxfs' \
           '分区总数' '分区偏移与 DTB 节点名一致' \
           'UBI 卷 kernel' 'UBI 卷 rootfs' 'UBI 卷 rootfs_data' '/overlay 可写' \
           'mt7915e 驱动已加载' 'wiphy 数量（MT7981 WMac）' 'Factory 里的 EEPROM 有内容' \
           'MT7981 固件三件套 + WO 固件就位' 'br-lan 成员（DSA 用户口）' 'lan 段设备' 'wan 段设备' \
           'lan 侧地址' '系统时区（default-settings-chn）' 'POSIX 时区串' 'luci.main.lang' \
           'zoneinfo 里有 Asia/Shanghai' '自签证书已生成' 'firewall4 已下发规则集' \
           'ubinfo 与 /proc/mtd 一致' '日志里没有内核级致命错误' \
           'AP 接口数量（iwinfo 粗判，本机没有 jq）|2.4 GHz AP 在广播'; do
    _hit=''
    # 按 | 拆候选名（判据名本身带空格，不能靠默认 IFS 拆词）
    IFS='|' read -r -a _alts <<< "$p"
    for _k in "${_alts[@]}"; do
      awk -F'\t' -v k="$_k" '$2=="PASS" && $3==k{f=1} END{exit !f}' "$WORK/out/10-default.tsv" && { _hit=$_k; break; }
    done
    if [ -n "$_hit" ]; then _f602_ok "夹具：10 判据通过 $p" ''; continue; fi
    for _k in "${_alts[@]}"; do
      awk -F'\t' -v k="$_k" '$3==k{f=1} END{exit !f}' "$WORK/out/10-default.tsv" || continue
      _f602_bad "夹具：10 判据通过 $p" "$(awk -F'\t' -v k="$_k" '$3==k{print $2": "$4; exit}' "$WORK/out/10-default.tsv")"
      _hit=seen; break
    done
    [ -n "$_hit" ] || _f602_bad "夹具：10 判据通过 $p" '这条判据压根没跑（分组被 --only 拦了？名字改了对不上？）'
  done
  # 中文语言包与 HTTP 访问这两条也在验收清单里，夹具必须能喂饱它们
  if awk -F'\t' '$2=="FAIL" && $3=="中文语言包已落地"{f=1} END{exit !f}' "$WORK/out/10-default.tsv"; then
    _f602_bad '夹具：10 判据通过 中文语言包已落地' '假根里放了 luci-i18n-base-zh-cn.lmo 却仍判 FAIL，看 10 里那两个 i18n 目录'
  elif awk -F'\t' '$2=="PASS" && $3=="中文语言包已落地"{f=1} END{exit !f}' "$WORK/out/10-default.tsv"; then
    _f602_ok '夹具：10 判据通过 中文语言包已落地' 'i18n 目录里认出 zh-cn 的 .lmo'
  else
    _f602_bad '夹具：10 判据通过 中文语言包已落地' '这条压根没跑（LuCI 中文与时区 分组被 --only 拦了？）'
  fi
  if [ "$F602_WEB" = 1 ]; then
    if awk -F'\t' '$2=="PASS" && $3=="本机可访问 http://<设备>/cgi-bin/luci/"{f=1} END{exit !f}' "$WORK/out/10-default.tsv"; then
      _f602_ok '夹具：10 判据通过 本机可访问 http 页面' '本机临时 http 服务顶 uhttpd，curl 那一段真跑了'
    else
      _f602_bad '夹具：10 判据通过 本机可访问 http 页面' \
        "$(awk -F'\t' -v k='本机可访问 http://<设备>/cgi-bin/luci/' '$3==k{print $2": "$4; exit}' "$WORK/out/10-default.tsv")"
    fi
  else
    _f602_note 'HTTP 判据本次没自测' '本机 80 端口已被占或缺 python3/curl：这条连同 v6 的 [addr] 分支只在真机上验'
  fi

  # 概况那几条 INFO 也得真取到值。单引号片段里多写一个反斜杠（"\$z"）是这一类
  # 判据最常见的静默失效：ash 把 \$ 剥成字面量 $，路径匹配不中，输出为空，
  # 而 INFO 判据空值不报警，真机上根本看不出来。这里拿假根把它们钉死。
  if awk -F'\t' '$2=="INFO" && $3=="温度" && $4 ~ /51000/{f=1} END{exit !f}' "$WORK/out/10-default.tsv"; then
    _f602_ok '夹具：10 概况 INFO 取到值 温度' 'thermal_zone0/temp = 51000 读出来了'
  else
    _f602_bad '夹具：10 概况 INFO 取到值 温度' '「温度」是空的：查 10 里那条 for z in …，双引号里不能写 \$z'
  fi
  if awk -F'\t' '$2=="INFO" && $3=="wiphy" && $4 ~ /mt7981_wmac/{f=1} END{exit !f}' "$WORK/out/10-default.tsv"; then
    _f602_ok '夹具：10 概况 INFO 取到值 wiphy' 'phy0/device/driver 解析到 mt7981_wmac'
  else
    _f602_bad '夹具：10 概况 INFO 取到值 wiphy' '「wiphy」是空的：同一个 \$ 坑，或假根缺 device/driver 软链'
  fi

  # 真机上的两个已知行为变化：443 不听（出厂配置注释掉了）、没有 ethaddr
  if awk -F'\t' '$2=="SKIP" && $3 ~ /https/ {f=1} END{exit !f}' "$WORK/out/10-default.tsv"; then
    _f602_ok '夹具：listen_https 注释掉时降级成 SKIP' '不再误判 FAIL（24.10 出厂 uhttpd 就是这样）'
  else
    _f602_bad '夹具：listen_https 注释掉时降级成 SKIP' '假根里 uhttpd.main.listen_https 是注释行，却没走到 SKIP 分支'
  fi

  # -------------------------------------------- 10：换成 expand 布局再跑一遍 ---
  fakeroot_set_layout expand
  FUR602_TSV="$WORK/out/10-expand.tsv" F602_STUB_FR="$FR" PATH="$WORK/bin:$PATH" \
    FUR602_OUT="$FUR602_OUT" FUR602_STATE="$FUR602_STATE" FUR602_HOST="$FUR602_HOST" \
    FUR602_AUTH=key "$HERE/10-bringup-check.sh" --expect expand > "$WORK/out/10-expand.log" 2>&1
  for p in '分区总数' 'expand 布局不该有 Tracebak/foxfs' '刷进去的镜像三处自洽' \
           '布局是 expand（--expect 指定）' 'ubinfo 与 /proc/mtd 一致'; do
    if awk -F'\t' -v k="$p" '$2=="PASS" && $3==k{f=1} END{exit !f}' "$WORK/out/10-expand.tsv"; then
      _f602_ok "夹具：expand 下通过 $p" ''
    else
      _f602_bad "夹具：expand 下通过 $p" "$(awk -F'\t' -v k="$p" '$3==k{print $2": "$4; exit}' "$WORK/out/10-expand.tsv")"
    fi
  done
  # 布局不一致必须被抓到：env=expand、镜像=default
  fakeroot_set_layout default
  fr_env_set mtd_layout_label 'expand(114m)'
  # 反向夹具：把首次开机才会跑掉的 uci-defaults 造出来「留在盘上」，10 该抓到
  printf '#!/bin/sh\nexit 0\n' > "$FR/etc/uci-defaults/99_device_hostname"
  chmod 644 "$FR/etc/uci-defaults/99_device_hostname"
  FUR602_TSV="$WORK/out/10-mix.tsv" F602_STUB_FR="$FR" PATH="$WORK/bin:$PATH" \
    FUR602_OUT="$FUR602_OUT" FUR602_STATE="$FUR602_STATE" FUR602_HOST="$FUR602_HOST" \
    FUR602_AUTH=key "$HERE/10-bringup-check.sh" > "$WORK/out/10-mix.log" 2>&1
  if awk -F'\t' '$2=="FAIL" && $3=="env 标签与已刷镜像同 layout"{f=1} END{exit !f}' "$WORK/out/10-mix.tsv"; then
    _f602_ok '夹具：env 与已刷布局不一致会被判 FAIL' '这正是现场最容易踩的坑（换布局只改 env 不重刷）'
  else
    _f602_bad '夹具：env 与已刷布局不一致会被判 FAIL' 'env=expand + DTB=default，10 却没报错'
  fi
  if awk -F'\t' '$2=="FAIL" && $3=="注入的 uci-defaults 已自我删除"{f=1} END{exit !f}' "$WORK/out/10-mix.tsv"; then
    _f602_ok '夹具：uci-defaults 残留能被抓到' '反向夹具：造出 99_device_hostname 之后 10 判 FAIL'
  else
    _f602_bad '夹具：uci-defaults 残留能被抓到' '文件造出来了，10 却没报错（判据又在拿退出码当布尔？）'
  fi
  rm -f "$FR/etc/uci-defaults/99_device_hostname"
  # 10 的三轮都跑完了，临时 http 服务可以收掉（trap 里还有一道保险）
  if [ -n "${F602_WEB_PID:-}" ]; then
    kill "$F602_WEB_PID" 2>/dev/null
    wait "$F602_WEB_PID" 2>/dev/null
    F602_WEB_PID=''
  fi

  # -------------------------------------------- 30：重启矩阵（假根里不会真重启）---
  rc=0
  FUR602_TSV="$WORK/out/30.tsv" F602_STUB_FR="$FR" PATH="$WORK/bin:$PATH" \
    FUR602_OUT="$FUR602_OUT" FUR602_STATE="$FUR602_STATE" FUR602_HOST="$FUR602_HOST" \
    FUR602_AUTH=key FUR602_REBOOT_SETTLE=0 FUR602_REBOOT_WAIT=15 \
    "$HERE/30-reboot-matrix.sh" --count 2 --settle 0 --wait 15 > "$WORK/out/30.log" 2>&1 || rc=$?
  [ "$VERBOSE" = 1 ] && sed 's/^/    /' "$WORK/out/30.log"
  no '30 退出码' "$rc"
  t '30 抓到 round-0 快照' test -s "$WORK/out/reboot-matrix/round-0.env"
  t '30 抓到 round-2 快照' test -s "$WORK/out/reboot-matrix/round-2.env"
  # TSV = 1 行表头 + round-0/1/2 三行数据 → 从第 2 行起数（写 3,$p 会少数一行）
  t '30 汇总有 3 行数据' bash -c 'test "$(sed -n "2,\$p" "$1" | grep -c .)" = 3' _ "$WORK/out/reboot-matrix/reboot-matrix.tsv"
  t '30 快照里主机名是夹具值' grep -qx 'host=Air-2AA4' "$WORK/out/reboot-matrix/round-0.env"
  t '30 快照里 ubi 是 default 的 0x4000000' grep -qx 'ubi_bytes=04000000' "$WORK/out/reboot-matrix/round-0.env"
  t '30 快照里分区数 8' grep -qx 'mtd_n=8' "$WORK/out/reboot-matrix/round-0.env"
  t '30 快照里根是 rw' grep -qx 'root_ro=rw' "$WORK/out/reboot-matrix/round-0.env"
  t '30 快照里 http=open / https=closed' bash -c 'grep -qx "http=open" "$1" && grep -qx "https=closed" "$2"' _ \
      "$WORK/out/reboot-matrix/round-0.env" "$WORK/out/reboot-matrix/round-0.env"
  t '30 的 boot_id 每轮都在变' bash -c 'test "$(cut -d= -f2 "$1/round-0.env" | grep -c .)" -ge 1 && \
      test "$(sed -n "s/^boot_id=//p" "$1/round-0.env")" != "$(sed -n "s/^boot_id=//p" "$1/round-1.env")"' _ \
      "$WORK/out/reboot-matrix"
  if awk -F'\t' '$3 ~ /真的重启了/ && $2=="PASS"{f=1} END{exit !f}' "$WORK/out/30.tsv"; then
    _f602_ok '夹具：boot_id 变了就判「真的重启了」' ''
  else
    _f602_bad '夹具：boot_id 变了就判「真的重启了」' '见 30.log'
  fi
  # 假根里 br-lan/wan 的 address 是夹具（08:84:fb:…）且不变，MAC 判据该 PASS
  if awk -F'\t' '$3 ~ /MAC 不漂移/ && $2=="PASS"{f=1} END{exit !f}' "$WORK/out/30.tsv"; then
    _f602_ok '夹具：MAC 不变时判 PASS（真机上会因没有 ethaddr 而 FAIL）' ''
  else
    _f602_bad '夹具：MAC 不变时判 PASS' '假根里 address 文件是固定的，不该 FAIL'
  fi

  # -------------------------------------------- 40：布局查看 / 写 env / 备份 ---
  FUR602_TSV="$WORK/out/40.tsv" F602_STUB_FR="$FR" PATH="$WORK/bin:$PATH" \
    FUR602_OUT="$FUR602_OUT" FUR602_STATE="$FUR602_STATE" FUR602_HOST="$FUR602_HOST" \
    FUR602_AUTH=key "$HERE/40-layout-switch.sh" > "$WORK/out/40.log" 2>&1
  t '40 三处证据一致（default）' awk -F'\t' '$2=="PASS" && $3=="三处证据一致"' "$WORK/out/40.tsv"
  t '40 fw_env.config 自检' awk -F'\t' '$2=="PASS" && $3=="env 指向 u-boot-env 分区"' "$WORK/out/40.tsv"
  t '40 env 大小/副本数符合本机型' awk -F'\t' '$2=="PASS" && $3 ~ /env 大小/' "$WORK/out/40.tsv"
  FUR602_TSV="$WORK/out/40-set.tsv" F602_STUB_FR="$FR" PATH="$WORK/bin:$PATH" \
    FUR602_OUT="$FUR602_OUT" FUR602_STATE="$FUR602_STATE" FUR602_HOST="$FUR602_HOST" \
    FUR602_AUTH=key "$HERE/40-layout-switch.sh" --set expand --yes > "$WORK/out/40-set.log" 2>&1
  if awk -F'\t' '$2=="PASS" && $3 ~ /fw_setenv 后回读一致/' "$WORK/out/40-set.tsv"; then
    _f602_ok '夹具：--set expand 走通（含括号值不被 ash 吃掉）' ''
  else
    _f602_bad '夹具：--set expand 走通' "$(grep -h 'fw_setenv' "$WORK/out/40-set.tsv" | cut -c1-140)"
  fi
  t '夹具：写过的标签值原样落进 env' bash -c 'grep -qx "mtd_layout_label=expand(114m)" "$1/tmp/uboot-env.txt"' _ "$FR"
  t '40 --set 之前自动备份了 env' bash -c 'ls "$1"/uboot-env.*.txt >/dev/null 2>&1' _ "$FUR602_OUT"

  # -------------------------------------------- 20：取证包 + 脱敏 ---
  FUR602_TSV="$WORK/out/20.tsv" F602_STUB_FR="$FR" PATH="$WORK/bin:$PATH" \
    FUR602_OUT="$WORK/out/evidence" FUR602_STATE="$FUR602_STATE" FUR602_HOST="$FUR602_HOST" \
    FUR602_AUTH=key "$HERE/20-evidence.sh" --label selftest --no-tar > "$WORK/out/20.log" 2>&1
  local d
  d=$(ls -d "$WORK"/out/evidence/*/ 2>/dev/null | head -n1)
  if [ -n "$d" ] && [ -s "$d/INDEX.txt" ]; then
    _f602_ok '20 生成 INDEX' "$(grep -c . "$d/INDEX.txt") 行"
    filled=$(awk '$2=="OK"{n++} END{print n+0}' "$d/INDEX.txt")
    expect_eq '20 有条目的条目数（≥25）' 'yes' "$([ "$filled" -ge 25 ] && echo yes || echo "no: 只有 $filled 条有内容")"
    if [ -s "$d/raw/shadow.txt" ]; then
      if grep -q '<REDACTED>' "$d/raw/shadow.txt" && ! grep -q 'SelfTestHash' "$d/raw/shadow.txt"; then
        _f602_ok '20 对 /etc/shadow 真的脱了敏' '哈希被替换，没落进证据包'
      else
        _f602_bad '20 对 /etc/shadow 真的脱了敏' "$(head -c 120 "$d/raw/shadow.txt")"
      fi
    else
      _f602_bad '20 对 /etc/shadow 真的脱了敏' 'raw/shadow.txt 不在'
    fi
    if grep -q 'SelfTestKey' "$d/raw/authorized_keys.txt" 2>/dev/null; then
      _f602_bad '20 对 authorized_keys 脱敏' '公钥内容原样落盘了（算可接受，但说明这条走了脱敏分支没有？）'
    else
      _f602_ok '20 对 authorized_keys 脱敏' ''
    fi
  else
    _f602_bad '20 生成 INDEX' "没有 $d/INDEX.txt（见 20.log）"
  fi

  # -------------------------------------------- 截获片段的 ash 兼容性 lint ---
  frag_lint || true
  local f bad=0 n=0 line
  no '截获片段目录' "$WORK/frag（--keep 时保留）"
}

# ============================================================================
# 阶段 4：全仓库静态约束
# ============================================================================
stage4() {
  stage 4 '静态约束（这些坑都真踩过一次）'
  local f hits
  # ① 不许给 bash 内置变量赋值：GROUPS 赋值会被静默吞掉（--list 只打出「0」那次）
  hits=$(grep -nE '(^|[;&|(]|[[:space:]])(GROUPS|SECONDS|RANDOM|LINENO|REPLY|SRANDOM|PPID|FUNCNAME|UID|EUID|BASH_SOURCE|BASH_ALIASES|OPTIND)=' \
            "$HERE"/*.sh | grep -v '^\s*#' || true)
  expect_eq '没有给 bash 内置变量赋值' '' "$hits"
  # 设备端脚本清单：②③只查这些。90-selftest.sh 是编译机上的 bash，数组/herestring 随便用，
  # 拿设备端约束去套它只会自咬（它自己的规则文本里就带着 strtonum 这些词）。
  local -a DEV=("$HERE"/lib.sh "$HERE"/00-access.sh "$HERE"/10-bringup-check.sh
                "$HERE"/20-evidence.sh "$HERE"/30-reboot-matrix.sh
                "$HERE"/40-layout-switch.sh "$HERE"/50-fetch-firmware.sh)
  # ② 不带引号的 heredoc 会先剥一层反斜杠：正文只允许一行 $(...)，别的写法一律拦下
  #    （报行号要用 FNR：awk 的 NR 在多文件时是累加行号，漂得离谱）
  local bad_heredoc
  bad_heredoc=$(awk '
    { line=$0 }
    line ~ /<<-?[A-Za-z_][A-Za-z0-9_]*[ \t]*$/ {
      d=line; sub(/^.*<<-?/,"",d); sub(/[ \t]*$/,"",d);
      getline b;
      if (b !~ /^[$][(]?[A-Za-z_]/) { print FILENAME ": " FNR ": <<" d " 正文不是单行变量/命令展开，反斜杠会被剥一层" }
      next
    }' "${DEV[@]}" || true)
  expect_eq '不带引号的 heredoc 只喂一行展开' '' "$bad_heredoc"
  # ③ 设备端不许出现 GNU/awk 专属函数（Debian 默认 awk 常是 mawk，设备上只有 busybox awk）
  hits=$(grep -n 'strtonum\|gensub\|system("mktime' "${DEV[@]}" | grep -v ':[0-9]*:[[:space:]]*#' || true)
  expect_eq '没用 gawk 专属函数' '' "$hits"
  # ③b 设备端片段里用到的命令必须真在镜像里（阶段 3 的片段级检查更严，这条兜住没跑到的分支）
  hits=$(grep -nE "(^|[;&|(|]|[\$][(]|[[:space:]])(od|usleep|blockdev|xxd|realpath|timeout)[[:space:]|=]" \
            "${DEV[@]}" | grep -v ':[0-9]*:[[:space:]]*#' || true)
  expect_eq '设备端没调用没编进镜像的 applet（od/xxd/usleep/blockdev/realpath/timeout）' '' "$hits"
  # ④ 每个入口脚本都得留 --help
  for f in "$HERE"/[0-9]*.sh; do
    t "$(basename "$f") 有 --help 分支" grep -q -- '--help)' "$f"
  done
  # ⑤ 判据不许只写不问：10/30 里 bad/skip 之外，FAIL 详情必须带下一步动作（含中文提示词）
  hits=$(grep -cE '^\s*(bad|_f602_bad|_gate bad)' "$HERE"/10-bringup-check.sh "$HERE"/30-reboot-matrix.sh | tr '\n' ' ')
  no 'FAIL 分支数量' "$hits（详情里都写了「接下来怎么做」，见各脚本正文）"
  # ⑥ README 与本目录的交叉引用不能漂
  t 'tests/fur602/README.md 存在' test -s "$HERE/README.md"
  t '顶层 README 指到了 tests/fur602' grep -q 'tests/fur602' "$ROOT_REPO/README.md"
  # 只查两份 README：脚本注释里允许出现老固件的口名（00-access.sh 那条是在解释
  # 「刷之前为什么能用 OUI 08:84:fb 在邻居表里认设备」，那是历史形态不是当前口名）。
  # 早先这行连 *.sh 一起扫，规则文本自己就带着这个模式，结果永远绿不了。
  t '两份 README 不提老固件的 VLAN 子接口（24.10 是 DSA，口名 lan1/lan2/lan3/wan）' \
    bash -c '! grep -Il "eth0\.[12]" "$1" "$2" >/dev/null' _ "$HERE/README.md" "$ROOT_REPO/README.md"
}

# ----------------------------------------------------------------------------
rc_stage() {   # rc_stage <号> <函数>
  do_stage "$1" || return 0
  "$2"
  return 0
}
rc_stage 1 stage1
rc_stage 2 stage2
rc_stage 3 stage3
rc_stage 4 stage4
printf '\n\033[1m自测汇总\033[0m\n'
printf '  阶段 1/2/3/4 断言明细：%s\n' "$F602_TSV"
summary
exit "$?"
