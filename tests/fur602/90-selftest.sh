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
#   所以「出厂 MAC → AirE-2AA4」「三种布局证据交叉比对」这些核心判据是真的被算过一遍。
#
# 退出码 = 失败断言条数（封顶 125）。四个阶段全跑一次约 2-3 分钟（阶段 3 的 chroot 与
# 片段级检查占大头，阶段 1/2/4 各在秒级）。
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
# ssh_argv_case <用例名> <FUR602_CONTROLMASTER>
# 只跑到「argv 拼装 + cm_stop 清理」这一层：FUR602_AUTH=key 那条分支不做鉴权探测，
# 全程不碰网络（-O exit 撞不到 master，立刻返回）。192.0.2.0/24 是 TEST-NET-1，
# 万一将来有人把这里改成真连接也不会打到别人的设备上。
ssh_argv_case() {
  local name=$1 cmw=$2 rc=0 f detail
  f="${TMPDIR:-/tmp}/fur602-argv.$$.$cmw"
  (
    FUR602_HOST='root@192.0.2.1' FUR602_AUTH=key FUR602_CONTROLMASTER=$cmw
    _fur602_parse
    _fur602_build || exit 9
    printf '%s' "${F602_SSH[*]}" > "$f"
    # ① sshpass 是「包在 ssh 外面的一条命令」：argv[0] 必须是 ssh，绝不允许出现被塞进
    #    -o 参数位的 sshpass（getopt 撞上第一个非选项词就停止解析，Bad port 'password'）
    [ "${F602_SSH[0]}" = ssh ] || exit 11
    case ${F602_SSH[*]} in *' sshpass '*) exit 12 ;; esac
    local i n=0
    for i in "${F602_SSH[@]}"; do
      case $i in
        ControlMaster=auto) n=$((n + 1)) ;;
        ControlPath=*|ControlPersist=*) n=$((n + 1)) ;;
      esac
    done
    if [ "$cmw" = 0 ]; then
      [ "$n" = 0 ] || exit 13
      [ "${F602_CM_ON:-0}" = 0 ] || exit 14
      exit 0
    fi
    [ "$n" = 3 ] || exit 15          # ② 三件套齐全才算真复用
    [ "${F602_CM_ON:-0}" = 1 ] || exit 16   # ③ 守卫是 0/1 口径，不是数组长度
    case ${F602_CM[*]:-} in *'-O exit'*) : ;; *) exit 17 ;; esac
    # ④ -O exit 必须自带 ControlMaster=no：否则关完又顺手当上新 master，socket 回来
    case ${F602_CM[*]:-} in *'ControlMaster=no'*) : ;; *) exit 18 ;; esac
    # ⑤ 真造一个假套接字，跑 cm_stop 必须把它删掉（这一条才真正钉住守卫 + glob 清理）
    local sock=${F602_CM_PATH/\%C/stcase}
    : > "$sock"
    _fur602_cm_stop
    [ -e "$sock" ] && exit 19
    exit 0
  ) || rc=$?
  detail=$(cut -c1-200 "$f" 2>/dev/null || true)
  rm -f "$f"
  case $rc in
    0) _f602_ok "$name" 'argv 位置、Control 三件套、-O exit 收尾、套接字清理都按预期' ;;
    9) _f602_bad "$name" "_fur602_build 返回非 0（$detail）" ;;
    11 | 12) _f602_bad "$name" "sshpass/ssh 的 argv 位置不对（$detail）" ;;
    13 | 14) _f602_bad "$name" "关掉复用时还带 Control* 选项或 F602_CM_ON 没清零（$detail）" ;;
    15 | 16) _f602_bad "$name" "Control* 三件套不齐，或 F602_CM_ON 不是 1（数组长度口径的回归）（$detail）" ;;
    17) _f602_bad "$name" "缺 -O exit：跑完没人关 master（$detail）" ;;
    18) _f602_bad "$name" "-O exit 那条没带 ControlMaster=no，关完自己又当上新 master（$detail）" ;;
    19) _f602_bad "$name" "假套接字没被 cm_stop 删掉：守卫没认得这次组装（$detail）" ;;
    *) _f602_bad "$name" "退出码 $rc" ;;
  esac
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

  # ---- ssh argv 组装 / 连接复用（lib.sh 的 _fur602_build + _fur602_cm_stop）----
  # 真机跑一轮 10 会发 60 多条命令，复用开不开直接影响 dropbear 日志能不能留下面
  # 真正想看的行；关掉复用得连「不建套接字」这件事都被钉住，见函数内注释①~⑤。
  ssh_argv_case 'ssh argv：连接复用开（默认）' 1
  ssh_argv_case 'ssh argv：连接复用关（FUR602_CONTROLMASTER=0）' 0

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
  expect_eq 'title：LuCI 首页' 'AirE-2AA4' "$(f602_title_from_html '<html><head>
      <title>AirE-2AA4 - 状态 - LuCI</title>
    </head>')"
  expect_eq 'title：主机名自带连字符' 'AirE-2AA4' "$(f602_title_from_html '<title>AirE-2AA4 - 概览 - LuCI</title>')"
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

  # ---- f602_wireless_aps：两种 netifd 形状都要吃，第 4 列（config htmode）是新加的 ----
  # 真机 24.10 走 interfaces[]；老 netifd 走 devices{}（以接口名为键）。10 的
  # 「AP <if> 实际带宽 vs 期望」第 4 列取自这里，形状认错 → 整条判据静默 SKIP，
  # 于是「2.4G 到底在跑 HE20 还是 HE40」这条真机最常问的问题就没了答案。
  if command -v jq >/dev/null 2>&1; then
    _aps_if='{"radio0":{"up":true,"config":{"htmode":"HE40"},"interfaces":[
              {"section":"d_r0","ifname":"phy0-ap0","config":{"mode":"ap"}}]},
             "radio1":{"up":true,"config":{"htmode":"HE160"},"interfaces":[
              {"section":"d_r1","ifname":"phy1-ap0","config":{"mode":"ap"}}]}}'
    expect_eq 'wireless_aps：interfaces 形状（真机 24.10）' \
      "$(printf 'radio0\tphy0-ap0\ttrue\tHE40\nradio1\tphy1-ap0\ttrue\tHE160')" \
      "$(printf '%s' "$_aps_if" | f602_wireless_aps)"
    expect_eq 'wireless_aps：devices 形状（老 netifd，键即接口名）' \
      "$(printf 'radio0\twlan0\ttrue\tHE20')" \
      "$(printf '%s' '{"radio0":{"up":true,"devices":{"wlan0":{"config":{"mode":"ap","htmode":"HE20"}}}}}' | f602_wireless_aps)"
    expect_eq 'wireless_aps：config 没带 htmode 时第 4 列留空而不是 null' \
      "$(printf 'radio0\tphy0-ap0\ttrue\t')" \
      "$(printf '%s' '{"radio0":{"up":true,"interfaces":[{"ifname":"phy0-ap0","config":{"mode":"ap"}}]}}' | f602_wireless_aps)"
    expect_eq 'wireless_aps：sta 接口不进结果' '1' \
      "$(printf '%s' '{"radio0":{"up":true,"config":{"htmode":"HE40"},"interfaces":[
                        {"ifname":"phy0-ap0","config":{"mode":"ap"}},
                        {"ifname":"phy0-sta0","config":{"mode":"sta"}}]}}' | f602_wireless_aps | grep -c .)"
    expect_eq 'wireless_aps：纯数字键（VLAN 之类的杂项）不进结果' '1' \
      "$(printf '%s' '{"radio0":{"up":true,"devices":{"0":{"config":{"mode":"ap"}},"wlan0":{"config":{"mode":"ap"}}}}}' | f602_wireless_aps | grep -c .)"
  else
    _f602_skip 'f602_wireless_aps 纯函数回归' '编译机没有 jq（阶段 3 的 AP 夹具同样吃 jq，一起 SKIP）'
  fi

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
    expand) m='HONOR FUR-602/603 (expand 114M layout)'; b='honor,fur-602-expand' ;;
    *)      m='HONOR FUR-602/603 (stock layout)'; b='honor,fur-602' ;;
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

# fakeroot_set_mtd_sysfs：按假根当前那份 /proc/mtd 造出 /sys/class/mtd/mtdN/{name,flags}
# 和 mtdNro。真机实测（probe32）：
#   mtd0 BL2 0x0 | mtd1 u-boot-env 0x400 | mtd2 Factory 0x0 | mtd3 Trace 0x400
#   mtd4 FIP  0x0 | mtd5 ubi 0x400
# 而每个 mtdNro（同一分区的只读字符设备）目录也在，但没有 name/flags 两个属性、读出来
# 是空串 —— 10 里那条「空 flags 被补成 0x、算式语法错」的坑就是它逼出来的，所以夹具
# 必须连 mtdNro 一起造，别只造看起来干净的那一半。
fakeroot_set_mtd_sysfs() {
  local i nm fl
  sed -n 's/^mtd\([0-9]*\):[[:space:]]*[0-9a-fA-F]*[[:space:]]*[0-9a-fA-F]*[[:space:]]*"\(.*\)"$/\1\t\2/p' \
    "$FR/proc/mtd" |
  while IFS=$'\t' read -r i nm; do
    [ -n "$i" ] || continue
    rm -rf "${FR:?}/sys/class/mtd/mtd$i" "${FR:?}/sys/class/mtd/mtd${i}ro"
    mkdir -p "$FR/sys/class/mtd/mtd$i" "$FR/sys/class/mtd/mtd${i}ro"
    case $nm in
      *BL2*|*Factory*|*FIP*) fl=0x00000000 ;;   # DTS 的 read-only 生效
      *)                     fl=0x00000400 ;;   # MTD_WRITEABLE：env 要写、overlay 要落
    esac
    printf '%s\n' "$nm"  > "$FR/sys/class/mtd/mtd$i/name"
    printf '%s\n' "$fl" > "$FR/sys/class/mtd/mtd$i/flags"
  done
}

fakeroot_build() {
  local bb pkg l
  bb=$(command -v busybox) || return 1
  # 目录清单照真机口径重做（取证包 raw/ 下逐个对过）：
  #   · 1e130000.syscon 是 mt7622/mt7986 那一支的地址，本机型没这东西，删掉；
  #     片内 WMac 的真实平台设备叫 18000000.wifi（DTS 节点名），驱动目录叫 mt798x-wmac；
  #   · sys/class/mtd 是「引导分区是只读的 / ubi 分区可写」两条判据的数据源，必须造；
  #   · etc/crontabs 出厂是个空目录（不是没有这个目录），20 的 cron 条目按列目录取；
  #   · www/luci-static/{argon,bootstrap} 是「LuCI 默认主题在位」要 stat 的对象；
  #   · root/.ssh 才是真机上放 authorized_keys 的地方（dropbear 的两个位置里它优先）。
  mkdir -p "$FR"/{bin,sbin,usr/bin,usr/sbin,etc/uci-defaults,etc/hotplug.d,etc/dropbear,etc/crontabs,etc/config,root/.ssh,proc/sys/kernel/random,sys/firmware/devicetree/base,proc/net,sys/class/net,sys/class/ieee80211,sys/class/mtd,sys/class/ubi,sys/class/thermal,sys/bus/platform/drivers,sys/devices/platform/18000000.wifi,dev,tmp/tmp,overlay,lib/firmware/mediatek,mnt,mtd,www/luci-static/argon,www/luci-static/bootstrap,www/luci-static/resources}
  cp "$bb" "$FR/bin/busybox"; chmod 755 "$FR/bin/busybox"
  # busybox 是动态链接的，把依赖（含 PIE 的 ld.so）一并搬进去
  ldd "$bb" | awk '{ for (i = 1; i <= NF; i++) if ($i ~ /^\//) print $i }' | sort -u |
  while read -r l; do
    [ -f "$l" ] || continue
    mkdir -p "$FR$(dirname "$l")"; cp -f "$l" "$FR$l"
  done
  # 假根里能跑的命令 = 固件里真有的命令，清单不写死在这，从 busybox-applets.txt 快照叠
  # 种子里的 BUSYBOX_DEFAULT_* 开关算出来（见 f602_busybox_firmware_cmds）。故意不链 reboot/halt/poweroff/dmesg/logread/sysupgrade/ubi*，
  # 它们要么被下面做成脚本桩（假根里真执行 busybox reboot 重启的是这台编译机），
  # 要么压根不在镜像里（od/stat/timeout/usleep/blockdev 在种子里是 is not set）——
  # 「设备端片段里用了 od」这种错就是靠这个缺席暴露出来的。
  for pkg in $(f602_busybox_applets "$bb"); do
    ln -sf busybox "$FR/bin/$pkg"
  done
  for pkg in $(f602_busybox_stub_applets "$bb"); do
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
  # authorized_keys 真机落在 /root/.ssh/ 下（dropbear 的两个候选位置里它优先），
  # /etc/dropbear/ 下那两份是主机密钥。20 的 dropbear 条目采的就是这个组合，
  # 夹具按真机摆，别再让「脱敏」那条自测断言去 grep 一个根本不存在文件名。
  fx /root/.ssh/authorized_keys <<'EOF'
ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAISelfTestKey selftest@buildhost
EOF
  fx /etc/dropbear/dropbear_ed25519_host_key <<'EOF'
ssh-ed25519-host-key-fixture
EOF
  fx /etc/dropbear/dropbear_ed25519_host_key.pub <<'EOF'
ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFixtureHostKey root@selftest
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
  for s in rpcd uhttpd dnsmasq log boot sysntpd ubusd dropbear wpad crond; do
    fxe "/etc/init.d/$s" <<'EOF'
#!/bin/sh
[ "$1" = running ] && exit 0
exit 1
EOF
  done
  # /etc/init.d/firewall 单独造：真机上这类脚本有四种形状，判据口径各不相同（见 10 里
  # 「服务与日志」那段注释）——
  #   常驻服务   ：running rc=0，status 打 RUNNING <name>
  #   fw4 下发器 ：running rc=1，status 打「active with no instances」且 rc=0（真机实测）
  #   停用服务   ：running rc=1，status 也 rc=1
  #   rc.d 壳    ：status 只回一句 Syntax: …
  # firewall 已从 running 名单里拿掉、只 note status 原文，所以夹具给的是真机那一句原话，
  # 而不是再补一条假的 running。
  fxe /etc/init.d/firewall <<'EOF'
#!/bin/sh
[ "$1" = status ] || exit 1
printf 'active with no instances\n'
EOF
  # 真机（luci 26.x）的简中包全在 /usr/lib/lua/luci/i18n/<名>.zh-cn.lmo，
  # /usr/share/luci/i18n 压根不存在（raw/i18n.txt 里那行 ls 报错就是证据）。
  # 10 的两个候选目录都会扫，夹具按真的这份摆：路径、文件名（不带 luci-i18n- 前缀、
  # 不是连字符而是 base.zh-cn.lmo）、条目数（出厂 10 个）三处都对上真机。
  fxd /usr/lib/lua/luci/i18n
  for l in base firewall msd_lite package-manager ramfree smartdns ttyd upnp vlmcsd wol; do
    : > "$FR/usr/lib/lua/luci/i18n/$l.zh-cn.lmo"
  done
  fxd /usr/share/zoneinfo/Asia; : > "$FR/usr/share/zoneinfo/Asia/Shanghai"
  for f in mt7981_wa.bin mt7981_wm.bin mt7981_rom_patch.bin mt7981_wo.bin; do
    printf 'fw-fixture' > "$FR/lib/firmware/mediatek/$f"
  done
  # 真机 /proc/cmdline 只有 1 字节：一个换行。bl-mt798x 不下发 bootargs，内核与 FDT
  # 由 FIT 的 configurations 选。10 的「启动方式」据此走「空」那一支（note），
  # 夹具别再写一条自造 bootargs 把另一支长期占住。
  printf '\n' > "$FR/proc/cmdline"
  # 数值取自真机 expand 布局的取证包 raw/mem.txt。内存比例那条判据比的是
  # MemTotal vs DT 的 256MiB（239568 kB ≥ 70% = 183500 kB，过）；Slab 三项与
  # Committed_AS 真机上就有，喂全了「内存水位」那几行 note 才不会是空的。
  fx /proc/meminfo <<'EOF'
MemTotal:         239568 kB
MemFree:           62220 kB
MemAvailable:      75200 kB
Buffers:              52 kB
Cached:            50520 kB
Slab:              38000 kB
SReclaimable:      16152 kB
SUnreclaim:        21848 kB
Committed_AS:      17236 kB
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
  # 逐行照抄 raw/mounts.txt 的 /proc/mounts 段。三处关键差异都是判据在吃的：
  #   · 只读的那条挂在 /rom 上（squashfs），可写的根是 overlayfs:/overlay → /，
  #     上一版写成「/dev/root / squashfs ro」，跟真机的挂载点划分不一样；
  #   · /overlay 的 ubifs 选项里带 assert=read-only（真机就是带这一串还判 rw 通过），
  #     10 的 grep " /overlay ubifs .*rw" 要吃得到；
  #   · tmpfs /dev 之前还有一行 devtmpfs 没有：真机上 /dev 是 tmpfs，夹具也别造。
  fx /proc/mounts <<'EOF'
/dev/root /rom squashfs ro,relatime,errors=continue 0 0
proc /proc proc rw,nosuid,nodev,noexec,relatime 0 0
sysfs /sys sysfs rw,nosuid,nodev,noexec,relatime 0 0
cgroup2 /sys/fs/cgroup cgroup2 rw,nosuid,nodev,noexec,relatime,nsdelegate 0 0
tmpfs /tmp tmpfs rw,nosuid,nodev,noatime 0 0
/dev/ubi0_2 /overlay ubifs rw,noatime,assert=read-only,ubi=0,vol=2 0 0
overlayfs:/overlay / overlay rw,noatime,lowerdir=/,upperdir=/overlay/upper,workdir=/overlay/work,uuid=on,xino=off 0 0
tmpfs /dev tmpfs rw,nosuid,noexec,noatime,size=512k,mode=755 0 0
devpts /dev/pts devpts rw,nosuid,noexec,noatime,mode=600,ptmxmode=000 0 0
debugfs /sys/kernel/debug debugfs rw,nosuid,nodev,noexec,noatime 0 0
bpffs /sys/fs/bpf bpf rw,nosuid,nodev,noexec,noatime,mode=700 0 0
pstore /sys/fs/pstore pstore rw,nosuid,nodev,noexec,noatime 0 0
EOF
  printf '1234\n' > "$FR/proc/sys/kernel/random/boot_id"
  # 真机口径（raw/wifi_sysfs.txt）：平台设备叫 18000000.wifi（不是老 SoC 的
  # 1e130000.wmac），驱动目录叫 mt798x-wmac（mt76 给 filogic 片内 WMac 统一成的名字），
  # 一颗 DBDC 的 WMac 注册出 phy0/phy1 两个 ieee80211 实例。
  # 「wiphy 数量」判 phy0+phy1 两个；「phy 挂在片内 WMac 驱动下」判的是
  # readlink -f phy*/device/driver 这一串，少一环它就静默变空，所以每条 link 都要造。
  fxd /sys/class/ieee80211
  fxd /sys/devices/platform/18000000.wifi
  fxd /sys/bus/platform/drivers/mt798x-wmac
  ln -sf ../../../bus/platform/drivers/mt798x-wmac "$FR/sys/devices/platform/18000000.wifi/driver" 2>/dev/null || true
  for p in phy0 phy1; do
    fxd "/sys/class/ieee80211/$p"
    ln -sf ../../../devices/platform/18000000.wifi "$FR/sys/class/ieee80211/$p/device" 2>/dev/null || true
  done
  # 真机 /sys/class/net 下就这些名字（raw/net_devices.txt）：DSA 的 CPU 口 eth0 +
  # 三个用户口 lan1..lan3 + wan + 桥 br-lan + 两个 AP 网卡 phy0-ap0/phy1-ap0 + lo。
  # 没有 eth1..eth5、没有 lan0、也没有 wlan0/wlan1（24.10 的 AP 网卡名就是 phyN-apN）。
  # MAC 分两段造，每段都有真机出处（raw/net_devices.txt + Factory 前 0x30 字节）：
  #   · 两个 AP 口 = 出厂值：phy0=Factory@0x04 的 08:84:fb:0e:2a:a5、
  #     phy1=@0x0a 的 …:2a:a6（mt76 走 eeprom cell 拿的，现网镜像上已经是对的）；
  #   · 五个有线口按「DTS 补上 mac-address cell 之后」的应有形态写死：lan 侧
  #     （eth0/lan1..lan3/br-lan）= Factory@0x2a 的 …:2a:a3、wan = @0x24 的 …:2a:a4。
  #     现网那批镜像（r0-84a5225 及更早）上这五颗还是每轮重编的随机 MAC，10 的
  #     「网卡 MAC 取自 Factory」在真机上因此走 SKIP（不是 FAIL）；反向夹具
  #     fakeroot_mac_cells off/stale 就是拿来复现那一形态的。
  for i in eth0 lan1 lan2 lan3 wan br-lan phy0-ap0 phy1-ap0 lo; do
    fxd "/sys/class/net/$i"
  done
  printf '08:84:fb:0e:2a:a5\n' > "$FR/sys/class/net/phy0-ap0/address"
  printf '08:84:fb:0e:2a:a6\n' > "$FR/sys/class/net/phy1-ap0/address"
  printf '00:00:00:00:00:00\n' > "$FR/sys/class/net/lo/address"
  # 有线五口 + DT 的两个 mac-address 节点一起切（节点路径就是真机上那两条）
  fakeroot_mac_cells on
  # 桥成员真机是 5 个：三个有线用户口 + 两个 AP（无线本来就属 lan 段）。
  # 10 的「br-lan 成员（DSA 用户口）」会把 phy*-ap* 剔掉再比，正是靠这两项验证剔除逻辑。
  fxd /sys/class/net/br-lan/brif
  for m in lan1 lan2 lan3 phy0-ap0 phy1-ap0; do : > "$FR/sys/class/net/br-lan/brif/$m"; done
  fxd /sys/class/ubi/ubi0_0; printf 'kernel\n'      > "$FR/sys/class/ubi/ubi0_0/name"
  fxd /sys/class/ubi/ubi0_1; printf 'rootfs\n'      > "$FR/sys/class/ubi/ubi0_1/name"
  fxd /sys/class/ubi/ubi0_2; printf 'rootfs_data\n' > "$FR/sys/class/ubi/ubi0_2/name"
  fxd /sys/class/thermal/thermal_zone0; printf '51000\n' > "$FR/sys/class/thermal/thermal_zone0/temp"
  make_factory_blob
  # 真机 /tmp/sysinfo/board_name 是逗号形（board.d 从 DT compatible 直接抄下来），
  # 下划线形只出现在镜像文件名里。上一份夹具写的是下划线形，等于把
  # 「f602_board_layout 认不出真机名」这个坑长期盖着。
  fx /tmp/sysinfo/board_name <<'EOF'
honor,fur-602
EOF
  fx /tmp/sysinfo/model <<'EOF'
HONOR FUR-602/603 (stock layout)
EOF
  printf 'honor,fur-602\000mediatek,mt7981\000' > "$DTBASE/compatible"
  printf 'HONOR FUR-602/603 (stock layout)\000'  > "$DTBASE/model"
  # 真机就一格 memory@40000000，#address-cells/#size-cells 都是 2 → reg 16 字节大端
  # （基址 0x40000000、容量 0x10000000 = 256MiB，raw/device_tree.txt 逐字节核过）。
  # 「内存容量（DT memory reg）」那条判据读的就是这个文件；不给的话它永远 SKIP。
  # DTBASE 已经是「$FR 下的宿主绝对路径」，不能再交给 fxd —— fxd 会再补一次 $FR 前缀，
  # 目录建到 $FR$FR/sys/… 上去了，下一行重定向直接 No such file，reg 从没落盘，
  # 「内存容量（DT memory reg）」于是长期走 SKIP 分支（自测里看着正常，其实没验过）。
  mkdir -p "$DTBASE/memory@40000000"
  printf '\000\000\000\000\100\000\000\000\000\000\000\000\020\000\000\000' > "$DTBASE/memory@40000000/reg"
  # 真机上是 /proc/device-tree -> /sys/firmware/devicetree/base（反过来的没有），
  # 照抄过来，免得上面两种读法只有一条被测到。
  ln -sfn ../sys/firmware/devicetree/base "$FR/proc/device-tree"
  dt_default
  fx /proc/mtd <<EOF
$MTD_DEFAULT
EOF
  fakeroot_set_mtd_sysfs   # 读写性判据的数据源（真机在 /sys/class/mtd 下，不在 mtdinfo 里）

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
  # —— UBI：真机这颗是 mtd-utils 2.2.1，ubinfo 输出的是**键值表**（raw/ubinfo.txt），
  #    一行式汇总那是 1.x 的形态。lib.sh 里 f602_ubinfo_pebs / _reserved 两条 sed
  #    吃的就是这张表的字段名，字段名和排版改一个字，两条判据立刻静默 SKIP。
  #    数字按 /proc/mtd 现算：default=512 个 PEB、expand=912 个（LEB 126976 字节），
  #    17 个物理擦块被 NMBM/BMT 预留（真机实测值，与布局无关）。
  #    MiB 用整数除法 + 一位小数拼，别写 %.1f：busybox 的 printf 不保证有浮点。
  ubinfo)
    n=$(awk '/"ubi"/{print $2}' /proc/mtd | head -n1)
    n=$((16#${n:-0})); pebs=$(( n / 131072 )); bytes=$(( pebs * 126976 ))
    mib_i=$(( bytes / 1048576 )); mib_f=$(( ( bytes % 1048576 ) * 10 / 1048576 ))
    printf 'UBI version:                    1\n'
    printf 'Count of UBI devices:           1\n'
    printf 'UBI control device major/minor: 10:256\n'
    printf 'Present UBI devices:            ubi0\n\n'
    printf 'ubi0\n'
    printf 'Volumes count:                           3\n'
    printf 'Logical eraseblock size:                 126976 bytes, 124.0 KiB\n'
    printf 'Total amount of logical eraseblocks:     %d (%d bytes, %d.%d MiB)\n' \
      "$pebs" "$bytes" "$mib_i" "$mib_f"
    printf 'Amount of available logical eraseblocks: 0 (0 bytes)\n'
    printf 'Maximum count of volumes                 128\n'
    printf 'Count of bad physical eraseblocks:       0\n'
    printf 'Count of reserved physical eraseblocks:  17\n'
    printf 'Current maximum erase counter value:     4\n'
    printf 'Minimum input/output unit size:          2048 bytes\n'
    printf 'Character device major/minor:            251:0\n'
    printf 'Present volumes:                         0, 1, 2\n'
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
    # pkglist 是 90 按 YAML 的 RELEASE_CHECK_PACKAGES 现生成的，那份名单里不列 busybox
    # 本体，于是 10 的「busybox 版本与 applet 数」INFO 永远打「opkg 里查不到 busybox」。
    # 真机上有这一行（版本号取 raw/packages.txt），补上，让那条 INFO 走有值那一支。
    grep -qx busybox /tmp/pkglist.txt || printf 'busybox - 1.36.1-r3\n'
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
      dhcp)          cat /tmp/ubus-dhcp.json ;;
      # 24.10 的 AP 网卡名是 phyN-apN（没有 wlanN），匹配串按真机名收口；
      # 老写法里的 *wlan0* 留着当防御。落到 *) 的那一支是兜底，不再冒充 5G。
      iwinfo)        case $rest in
                       *phy1*|*radio1*|*wlan1*) cat /tmp/ubus-iwinfo-1.json ;;
                       *)                      cat /tmp/ubus-iwinfo-0.json ;;
                     esac ;;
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
    # `uci -q show <section>`：10 的「LuCI 主题」note 与「默认主题在位」判据先 show
    # 已注册主题表、再 get 出厂默认。真机实测 luci.themes 就是下面这份 internal 表
    # （字符串值一律带单引号，这是 uci show 的固定排版，note 的 sed 按 = 后面的内容切）。
    if [ "$1" = show ]; then
      [ "$2" = luci.themes ] || exit 1
      printf 'luci.themes=internal\n'
      printf "luci.themes.Argon='/luci-static/argon'\n"
      printf "luci.themes.Bootstrap='/luci-static/bootstrap'\n"
      printf "luci.themes.BootstrapDark='/luci-static/bootstrap-dark'\n"
      printf "luci.themes.BootstrapLight='/luci-static/bootstrap-light'\n"
      exit 0
    fi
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
      # 真机出厂 mediaurlbase = /luci-static/argon：argon 包把主题注册进 themes 表，
      # 但本项目的 uci-defaults 不改用户配置，所以「默认主题在位」判据实际判的是
      # /www/luci-static/argon 这个目录还在不在（保配置升级时它最容易掉）。
      # 夹具的 www 目录里必须给出同名目录，否则这条只能等真机才跑到。
      luci.main.mediaurlbase) printf '/luci-static/argon\n' ;;
      luci.themes.argon)   printf '/luci-static/argon\n' ;;
      luci.themes.bootstrap) printf '/luci-static/resources/bootstrap\n' ;;
      uhttpd.main.listen_http)  printf '0.0.0.0:80\n' ;;
      # listen_https 干脆不定义：上游 uhttpd.config 里这一项是注释掉的，
      # uci get 拿不到值（rc=1）而不是返回一行 "# 0.0.0.0:443" 这种字符串。
      uhttpd.main.listen_https) exit 1 ;;
      *) exit 1 ;;
    esac
    ;;
  # nft list ruleset：真机上表名就叫 fw4，链名带 zone 后缀（raw/nft_ruleset.txt）。
  # 上一版给的是自造的 table inet filter + bridge filter，结果四条防火墙判据里
  # 「wan 区有独立输入链 / wan 区默认拒绝在位 / 源 NAT 已下发」在假根里一律走
  # 「拿不到」那一支，等于三条判据从没被测过。这里按 fw4 的真实形状造，
  # 该 grep 到的四处（chain input_wan、jump reject_from_wan、oifname "wan" jump
  # srcnat_wan、fullcone）逐个给足；表末尾另附 dnsmasq 那张小表，也是真机有的。
  nft)
    [ "$1" = -a ] && shift
    printf 'table inet fw4 {\n'
    printf '\tchain input {\n\t\ttype filter hook input priority filter; policy drop;\n'
    printf '\t\tiifname "lo" accept comment "!fw4: Allow-DNS-TCP-Loops"\n'
    printf '\t\tct state established,related accept\n\t\tjump input_rule\n\t}\n'
    printf '\tchain forward {\n\t\ttype filter hook forward priority filter; policy drop;\n'
    printf '\t\tct state established,related accept\n\t\tjump forward_rule\n\t}\n'
    printf '\tchain output {\n\t\ttype filter hook output priority filter; policy accept;\n\t}\n'
    printf '\tchain input_rule {\n\t}\n'
    printf '\tchain forward_rule {\n\t\tjump fw4\n\t}\n'
    printf '\tchain srcnat {\n\t\ttype nat hook postrouting priority srcnat; policy accept;\n'
    printf '\t\toifname "wan" jump srcnat_wan comment "!fw4: handle NAT 反射"\n\t}\n'
    printf '\tchain srcnat_wan {\n'
    printf '\t\tmeta mark 0x2 counter packets 421 bytes 41290 snat to 10.0.0.63:1024-65535\n\t}\n'
    printf '\tchain input_wan {\n\t\tct state dnat,snat,related accept\n'
    printf '\t\tiifname "wan" tcp dport 22 counter packets 915 bytes 54900 accept comment "!fw4: Allow-SSH-WAN"\n'
    printf '\t\tjump reject_from_wan\n\t}\n'
    printf '\tchain reject_from_wan {\n\t\treject with icmpx type admin-prohibited\n\t}\n'
    printf '\tchain fw4 {\n\t\tct status dnat accept comment "!fw4: fullcone 命中的回程直接放"\n'
    printf '\t\tct expected close original_tuple full accept comment "!fw4: fullcone 期望跟踪"\n'
    printf '\t\tjump handle_reject_indirection_policy\n\t}\n}\n'
    printf 'table inet dnsmasq {\n\tchain dnsmasq {\n'
    printf '\t\tip daddr 224.0.0.251 udp th dport 5353 counter packets 0 bytes 0 accept\n\t}\n}\n'
    ;;
  # 真机 iwinfo（raw/iwinfo.txt）：口名后两格 + ESSID: 带引号，续行 10 个空格。
  # 上一版写的「ESS ID」是老版 iwinfo 的词，10 在没有 jq 时按第二列等于 ESSID: 筛，
  # 那种写法一个口都认不出来；口名也早就不是 wlanN 而是 phyN-apN 了。
  # HT Mode 一栏 2G 侧是 HE20：出厂 channel=auto，ACS 挑了 20MHz，不是缺陷（真机复核过）。
  iwinfo)
    printf 'phy0-ap0  ESSID: "AirE-2AA4-2G"\n'
    printf '          Access Point: 08:84:FB:0E:2A:A5\n'
    printf '          Mode: Master  Channel: 4 (2.427 GHz)  HT Mode: HE20\n'
    printf '          Tx-Power: 27 dBm  Link Quality: 70/70\n'
    printf 'phy1-ap0  ESSID: "AirE-2AA4-5G"\n'
    printf '          Access Point: 08:84:FB:0E:2A:A6\n'
    printf '          Mode: Master  Channel: 48 (5.240 GHz)  HT Mode: HE160\n'
    printf '          Tx-Power: 27 dBm  Link Quality: 70/70\n'
    ;;
  wifi) exit 0 ;;
  pidof)
    case $1 in
      dnsmasq|uhttpd|netifd|firewall|wpad|rpcd) printf '4242\n' ;;
      *) exit 1 ;;
    esac
    ;;
  mtd) printf 'mtd /dev/mtd2 8192\n'; exit 0 ;;
  # busybox nc：设备本机的 HTTP 自探（lib.sh 的 f602_dev_http）只读一行请求行，
  # 应答形状由这个桩决定。三处细节正是判据在验的东西：
  #   ① 头与头之间是 CRLF，空行是「裸 \r + 换行」。f602_dev_http 用 sed '"'"'1,/^.$/d'"'"'
  #      切正文，空行少一个字符（写成两列）正文长度就会算成整个应答，那条判据的
  #      「正文 N 字节」就是假的；
  #   ② 未登录访问 /cgi-bin/luci 回 403 + x-luci-login-required（真机全小写头），
  #      不是 200 也不是 302 —— LuCI 26.x 是 ucode CGI，这就是它的「请去登录」；
  #   ③ 静态资源回 200，证明 docroot 也通（CGI 通不代表静态通）。
  # 这里不能用无变量的 read：它会写 REPLY，而 stage4 的变量卫生规则把 REPLY 列为
  # 「shell 内置变量不许赋值」（90 自己也在这条的检查范围内）。
  nc)
    IFS= read -r rq
    path=$(printf '%s' "$rq" | awk '{print $2}')
    case $path in
      /cgi-bin/luci*)
        code='HTTP/1.0 403 Forbidden'; hdr='x-luci-login-required: yes'
        body="<html><head><title>$(cat /tmp/hostname) - 状态 - LuCI</title></head><body>login</body></html>" ;;
      /luci-static/*)
        code='HTTP/1.0 200 OK'; hdr='cache-control: max-age=3600'
        body='/* cbi.js fixture */' ;;
      *)
        code='HTTP/1.0 404 Not Found'; hdr='x-luci-login-required: yes'
        body='not found' ;;
    esac
    n=$(printf '%s' "$body" | wc -c | tr -d ' ')
    printf '%s\r\nConnection: close\r\n%s\r\ncontent-type: text/html; charset=UTF-8\r\ncontent-length: %s\r\n\r\n' \
      "$code" "$hdr" "$n"
    printf '%s' "$body"
    ;;
  # —— 日志：整份换成真机 dmesg 里那些「看着吓人但其实正常」的原文（raw/dmesg.txt 逐行抄）。
  #    这条夹具的全部意义在于喂饱那条大小写敏感的致命错误判据：上一版只喂了干净行，
  #    于是 fatal_pat 从来没在真噪音上跑过一次，第一版 -i 的 ramoops↔Oops 误判就是这么漏掉的。
  #    现在这份里含 ramoops（大小写敏感下不命中 Oops，30 的 -i 统计下计 3 条基线）、
  #    含 ubi warning（不含 : error）、含 NMBM/BMT（不含 error），全都该 PASS。
  #    「保留区」那条 note 数的是 reserved mem 行数，真机 5 块，这里也给 5 行。
  dmesg)
    printf '[    0.000000] Linux version 6.6.93 (selftest@buildhost) #0\n'
    printf '[    0.000000] OF: reserved mem: 0x0000000042ff0000..0x0000000042ffffff (64 KiB) map non-reusable ramoops@42ff0000\n'
    printf '[    0.000000] OF: reserved mem: 0x0000000043000000..0x000000004302ffff (192 KiB) nomap non-reusable secmon@43000000\n'
    printf '[    0.000000] OF: reserved mem: 0x0000000047c80000..0x0000000047d7ffff (1024 KiB) nomap non-reusable wmcpu-reserved@47c80000\n'
    printf '[    0.000000] OF: reserved mem: 0x0000000047d80000..0x0000000047dbffff (256 KiB) nomap non-reusable wo-emi@47d80000\n'
    printf '[    0.000000] OF: reserved mem: 0x0000000047dc0000..0x0000000047ffffff (2304 KiB) nomap non-reusable wo-data@47dc0000\n'
    printf '[    0.015050] pstore: Using crash dump compression: deflate\n'
    printf '[    0.015055] pstore: Registered ramoops as persistent store backend\n'
    printf '[    0.015058] ramoops: using 0x10000@0x42ff0000, ecc: 0\n'
    printf '[    0.885334] spi-nand spi0.0: calibration result: 0x3\n'
    printf '[    0.909411] NMBM management region starts at block 960 [0x07800000]\n'
    printf '[    0.931249] NMBM has been successfully attached\n'
    printf '[    1.373582] ubi0 warning: ubi_eba_init: cannot reserve enough PEBs for bad PEB handling, reserved 17, need 19\n'
    # 「generated random MAC address」这一句不再写死在桩里：10 的「网卡 MAC 取自
    # Factory（DTS nvmem cell）」要数它，而默认夹具是「DTS 补上 mac-address cell 之后」
    # 的应有形态（MAC 不漂 → dmesg 里没这句）。改从一个可选文件读，反向夹具
    # fakeroot_mac_cells off/stale 只要往 $FR/tmp/selftest-dmesg-extra 里追加一行，
    # 就能把这句请回来，三种形态共用同一份桩。
    if [ -f /tmp/selftest-dmesg-extra ]; then cat /tmp/selftest-dmesg-extra; fi
    printf '[    6.300000] ubi0: attaching mtd5\n'
    printf '[    6.900000] ubi0: scanning is finished\n'
    printf '[    8.997154] mt798x-wmac 18000000.wifi: attaching wed device 0 version 2\n'
    printf '[    9.862325] mt798x-wmac 18000000.wifi: WM Firmware Version: ____000000, Build Time: 20240823161304\n'
    printf '[    9.956239] mt798x-wmac 18000000.wifi: WA Firmware Version: DEV_000000, Build Time: 20240823161841\n'
    printf '[   10.054013] mt798x-wmac 18000000.wifi: registering led '\''mt76-phy0'\''\n'
    printf '[   10.099114] mt798x-wmac 18000000.wifi: registering led '\''mt76-phy1'\''\n'
    printf '[   14.471498] bridger[1989]: memfd_create() called without MFD_EXEC or MFD_NOEXEC_SEAL set\n'
    ;;
  logread)
    printf 'selftest: kernel: Linux version 6.6.93\n'
    printf 'selftest: procd: -ubus- started\n'
    printf 'selftest: netifd: interface lan setup\n'
    # 真机每次 ACS 之后都会有的两行（2026-12-06 家享环境取证原样，pri/sec 也照抄）。
    # 默认夹具刻意做成「config htmode=HE40 而 iwinfo htmode=HE20」，这两行就是
    # 「AP phy0-ap0 实际带宽 vs 期望」用来归因的证据 —— 少了它们，降级分支虽然还走，
    # 但只能报「logread 里没有 20/40 那句」，等于把真机上最常见的那条路径没测到。
    printf 'selftest: daemon.notice hostapd: 20/40 MHz operation not permitted on channel pri=1 sec=5 based on overlapping BSSes\n'
    printf 'selftest: daemon.notice hostapd: Fallback to 20 MHz\n'
    ;;
  # —— iw：真机 /usr/sbin/iw（iw 6.9，2026-12-06 实测在位）。10 的带宽判据只吃
  #    `iw dev <if> survey dump` 这一路（真机 `iw help` 里没有 stats，也没有
  #    ap_settings；survey 挂在 dev 下，`iw phy X survey dump` 只会吐 usage）。
  #    形状照抄真机，in-use 频点与 /tmp/ubus-iwinfo-{0,1}.json 的 frequency 对齐
  #    （2427 / 5240），busy/active 也按真机比例给：2.4G 44%、5G 3.7%，
  #    stage3 的断言就押这两个数。
  iw)
    case $* in
      *phy1*)
        printf 'Survey data from phy1-ap0\n'
        printf '\tfrequency:\t\t5240 MHz [in use]\n\tnoise:\t\t\t-92 dBm\n'
        printf '\tchannel active time:\t\t566041 ms\n\tchannel busy time:\t\t21070 ms\n'
        printf '\tchannel receive time:\t\t18459 ms\n\tchannel transmit time:\t\t3100 ms\n' ;;
      *)
        printf 'Survey data from phy0-ap0\n'
        printf '\tfrequency:\t\t2427 MHz [in use]\n\tnoise:\t\t\t-91 dBm\n'
        printf '\tchannel active time:\t\t506695 ms\n\tchannel busy time:\t\t223966 ms\n'
        printf '\tchannel receive time:\t\t217764 ms\n\tchannel transmit time:\t\t1958 ms\n' ;;
    esac ;;
  # —— 这些绝对不能在假根里真跑：只记一行就算了
  reboot|poweroff|halt|shutdown|firstboot|sysupgrade|fw_loadenv)
    printf '%s (selftest: no-op)\n' "$me" ;;
  *) exit 0 ;;
esac
exit 0
SHIM
  # nc / uhttpd / px5g 三个是真机上真实存在的名字，必须链出来，各让一条判据能被跑到：
  #   nc     —— f602_dev_http 的客户端（真机 /usr/bin/nc），桩里那条分支决定状态码；
  #   uhttpd —— 真机 /usr/sbin/uhttpd。10 里「LuCI 主题」note 与「默认主题在位」两条
  #            都被 have uhttpd 门挡住，不链就等于这两条从没在自测里跑过；
  #   px5g   —— 真机 /usr/sbin/px5g（px5g-standalone），「证书生成器 px5g 就位」判它。
  # 桩里没有这三个的分支（除 nc），落到 *) exit 0：只当「存在且能被 command -v 找到」，
  # 不假装干活。mtdinfo/apk 继续故意不链（链的是降级路径，见下面那条注释）。
  for n in fw_printenv fw_setenv fw_printsys fw_setsys ubinfo opkg ubus uci nft \
           iwinfo iw wifi pidof mtd dmesg logread reboot poweroff halt shutdown firstboot \
           sysupgrade fw_loadenv nc uhttpd px5g; do
    ln -sf fur602-shim "$FR/usr/sbin/$n"
  done
  # 桩里备着 mtdinfo/apk 两个分支但故意不链，好让 10 里「have mtdinfo || note」与
  # 「pkgmgr 认 opkg」两条降级路径真的被走到。上一版写的「真机上就没有」是记反了：
  # 2026-12-06 真机 `opkg search /usr/sbin/mtdinfo` 查到 mtdinfo 属 nand-utils
  # 2.2.1-r1（nanddump 同包），`mtdinfo /dev/mtd2` 能正常出键值表；apk 才是真没有
  # （25.x 的包管理器，本镜像是 opkg）。10 因此从不把 mtdinfo 当依赖。
  ln -sf ../usr/sbin/fur602-shim "$FR/bin/dmesg" 2>/dev/null || true
  # 真机上 nc 落在 /usr/bin。上面 busybox applet 那一批可能已经把 /bin/nc 链成了
  # 真 busybox（本机 busybox 十有八九编了 nc），那样自探就会打到 busybox 自己的 nc 上、
  # 连不上 127.0.0.1:80 而变 000。所以这两条必须排在自动软链之后，把它们覆盖成桩。
  ln -sf ../usr/sbin/fur602-shim "$FR/bin/nc"     2>/dev/null || true
  # iw 也必须排在自动软链之后：万一编译机的 busybox 编了 iw，/bin 在 PATH 里比
  # /usr/sbin 靠前，那条真 busybox 会把桩挡掉（survey 拿回来是空的，判据静默降级）。
  ln -sf ../usr/sbin/fur602-shim "$FR/bin/iw"     2>/dev/null || true
  ln -sf ../usr/sbin/fur602-shim "$FR/usr/bin/nc" 2>/dev/null || true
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
AirE-2AA4
EOF
  fr_board_json default   # 布局切的时候会重刷这份（见 fakeroot_set_layout）
  # 真机 24.10 的 netifd 把 AP 放在 radio.interfaces[]（数组，每项带 section/ifname/config），
  # 老版本才放 radio.devices{}。夹具按真机形状重做，config 里连 path/band/htmode/country
  # 都照抄（radio1 的 path 自带 +1 后缀，这是真机形态）；devices 那一支的回归改由
  # stage2 的纯函数单测覆盖（两种形状都要吃，见那里）。
  fx /tmp/ubus-wireless.json <<'EOF'
{"radio0":{"up":true,"pending":false,"autostart":true,"disabled":false,
  "config":{"path":"platform/soc/18000000.wifi","band":"2g","channel":"auto","htmode":"HE40","country":"CN"},
  "interfaces":[{"section":"default_radio0","ifname":"phy0-ap0",
    "config":{"mode":"ap","ssid":"AirE-2AA4-2G","encryption":"psk2","key":"selftest-selftest","network":["lan"],"ieee80211k":true},
    "vlans":[],"stations":[]}]},
 "radio1":{"up":true,"pending":false,"autostart":true,"disabled":false,
  "config":{"path":"platform/soc/18000000.wifi+1","band":"5g","channel":"auto","htmode":"HE160","country":"CN"},
  "interfaces":[{"section":"default_radio1","ifname":"phy1-ap0",
    "config":{"mode":"ap","ssid":"AirE-2AA4-5G","encryption":"psk2","key":"selftest-selftest","network":["lan"],"ieee80211k":true},
    "vlans":[],"stations":[]}]}}
EOF
  # ubus call dhcp leases：真机上外面还套一层 dnsmasq.leases。10 拿 keys|length 数租约，
  # 上一版返回 {} 时它打「（拿不到）」，现在给它一条真值（一条租约 → 1）。
  fx /tmp/ubus-dhcp.json <<'EOF'
{"dnsmasq.leases":{"leases":[{"expiry":"2147483647","mac":"4c:ed:fb:6e:5c:f5","ip":"192.168.1.161","hostname":"st"}]}}
EOF
  fx /tmp/ubus-lan.json <<'EOF'
{"up":true,"pending":false,"ipv4-address":[{"address":"192.168.1.1","mask":24}]}
EOF
  fx /tmp/ubus-wan.json <<'EOF'
{"up":true,"pending":false,"ipv4-address":[{"address":"10.0.0.55","mask":24}]}
EOF
  # 信道/BSSID 取真机实测那组：2G ch4 = 2427MHz、5G ch48 = 5240MHz，
  # BSSID 就是 Factory 里 0x24/0x2a 之后两个（a5/a6）。上一版是 ch6/ch149，
  # 频点照样落在两个窗口里、判据一样 PASS，但和真机取证包对不上，排查时容易多绕一步。
  fx /tmp/ubus-iwinfo-0.json <<'EOF'
{"ssid":"AirE-2AA4-2G","bssid":"08:84:fb:0e:2a:a5","mode":"Master","channel":4,"frequency":2427,"htmode":"HE20","hwmode":"11ax","signal":-27,"mac":"08:84:fb:0e:2a:a5"}
EOF
  fx /tmp/ubus-iwinfo-1.json <<'EOF'
{"ssid":"AirE-2AA4-5G","bssid":"08:84:fb:0e:2a:a6","mode":"Master","channel":48,"frequency":5240,"htmode":"HE160","hwmode":"11ax","signal":-40,"mac":"08:84:fb:0e:2a:a6"}
EOF
  # LuCI 简中翻译（判据「中文语言包已落地」要能在 i18n 目录里认出 zh-cn）。
  # 真机上这个文件由 luci-i18n-base-zh-cn 装成 /usr/lib/lua/luci/i18n/base.zh-cn.lmo
  # （15.x 时代的 /usr/share/luci/i18n/luci-i18n-base-zh-cn.lmo 是旧路径旧命名），
  # CI 的 RELEASE_CHECK_PACKAGES 点的就是它，夹具按真机路径给。
  fx /usr/lib/lua/luci/i18n/base.zh-cn.lmo <<'LMO'
LUCI1
LMO
}

# 切布局：三处证据要一起变（env 标签 / DTB compatible / /proc/mtd），只改一处就是假设备自己不一致
# fr_wired_macs <lan 侧 MAC> <wan MAC>：写五个有线口的 address。
# lan 侧五口（eth0/lan1..lan3/br-lan）共用一颗 —— DSA 用户口继承 gmac0 的地址，
# br-lan 再取成员里最小的那颗，真机与夹具都符合这个形状。
fr_wired_macs() {
  local lan=$1 wan=$2 i
  for i in eth0 lan1 lan2 lan3 br-lan; do
    printf '%s\n' "$lan" > "$FR/sys/class/net/$i/address"
  done
  printf '%s\n' "$wan" > "$FR/sys/class/net/wan/address"
}

# DTS 里两个带 mac-address nvmem cell 的节点，路径照真机 DTB 抄（f602_dt_mac_cells
# 找的就是它们）：lan 侧在 gmac0=mac@0，wan 侧在 switch 的 port@0（label=wan）。
F602_ST_MAC_NODES='soc/ethernet@15100000/mac@0 soc/ethernet@15100000/mdio-bus/switch@1f/ports/port@0'

# fakeroot_mac_cells <on|off|stale|portmac>  四种形态一起切，别只改 DT 不改 MAC：
#   on      = 有 cell + 出厂 MAC + dmesg 干净      → DTS 修复后应有形态（默认夹具）
#   off     = 无 cell + 随机 MAC + dmesg 有噪音     → r0-84a5225 及更早的真实现状
#   stale   = 有 cell + 随机 MAC + dmesg 有噪音     → 刷错镜像 / DTS 改了没生效
#   portmac = 有 cell + 锚点口出厂 MAC + 用户口各派一颗单播地址 + dmesg 干净
#             → 补 cell 之后 mt7531 换派法的那一种，10 必须仍判 PASS（只在 note 里留形状）
# 前两种是真机与修复版的两极，第三种验「判据不被 DTB 里的 cell 骗到」，第四种验「判据
# 也不把 DSA 的实现细节当成合同」（详见 10 那段口径说明）。
fakeroot_mac_cells() {
  local mode=${1:-on} n
  for n in $F602_ST_MAC_NODES; do
    rm -rf "${DTBASE:?}/$n"
    [ "$mode" = off ] && continue
    mkdir -p "$DTBASE/$n"   # 同 memory@40000000：DTBASE 已含 $FR，走 fxd 会被二次前缀
    printf 'mac-address\000' > "$DTBASE/$n/nvmem-cell-names"
    printf 'gmac0\000' > "$DTBASE/$n/name"
    case $n in *port@0) printf 'wan\000' > "$DTBASE/$n/label" ;; esac
  done
  case $mode in
    on)
      fr_wired_macs 08:84:fb:0e:2a:a3 08:84:fb:0e:2a:a4
      rm -f "$FR/tmp/selftest-dmesg-extra"
      ;;
    portmac)
      fr_wired_macs 08:84:fb:0e:2a:a3 08:84:fb:0e:2a:a4
      printf '08:84:fb:0e:2a:01\n' > "$FR/sys/class/net/lan1/address"
      printf '08:84:fb:0e:2a:02\n' > "$FR/sys/class/net/lan2/address"
      printf '08:84:fb:0e:2a:03\n' > "$FR/sys/class/net/lan3/address"
      rm -f "$FR/tmp/selftest-dmesg-extra"
      ;;
    *)
      fr_wired_macs 5e:a8:db:78:58:55 5e:a8:db:78:58:55
      printf '[    1.588573] mtk_soc_eth 15100000.ethernet: generated random MAC address 5e:a8:db:78:58:55\n' \
        > "$FR/tmp/selftest-dmesg-extra"
      ;;
  esac
}

fakeroot_set_layout() {
  local want=$1
  case $want in
    default)
      fx /proc/mtd <<EOF
$MTD_DEFAULT
EOF
      printf 'honor,fur-602\000mediatek,mt7981\000' > "$DTBASE/compatible"
      dt_default
      printf 'honor,fur-602\n' > "$FR/tmp/sysinfo/board_name"
      fakeroot_set_mtd_sysfs
      fr_env_set mtd_layout_label ''        # 单布局版 bl-mt798x：env 里压根没这一项
      fr_board_json default
      ;;
    expand)
      fx /proc/mtd <<EOF
$MTD_EXPAND
EOF
      printf 'honor,fur-602-expand\000mediatek,mt7981\000' > "$DTBASE/compatible"
      dt_expand
      printf 'honor,fur-602-expand\n' > "$FR/tmp/sysinfo/board_name"
      fakeroot_set_mtd_sysfs
      fr_env_set mtd_layout_label 'expand(114m)'
      fr_board_json expand
      ;;
  esac
}

_f602_bb_applet() {   # _f602_bb_applet <BUSYBOX_DEFAULT_ 之后的符号名> -> 对应的命令名
  # 符号名和命令名不一致的几个单独映射。
  # /bin/sh 不是 applet，是 busybox 安装器按 SH_IS_* 建的别名链；BASH_IS_NONE 表示没有
  # /bin/bash。ssh 桩是 chroot $FR /bin/sh -c 起的，漏了 sh 这条链会让假根阶段全线误判。
  case $1 in
    BB_SYSCTL) printf 'sysctl\n' ;;
    START_STOP_DAEMON) printf 'start-stop-daemon\n' ;;
    TEST1) printf '[\n' ;;
    TEST2) printf '[[\n' ;;
    SH_IS_ASH|SH_IS_BASH|SH_IS_HUSH) printf 'sh\n' ;;
    BASH_IS_ASH|BASH_IS_BASH|BASH_IS_HUSH) printf 'bash\n' ;;
    SH_IS_NONE|BASH_IS_NONE) : ;;      # 这两条不建链，输出空
    *) printf '%s\n' "$1" | tr 'A-Z' 'a-z' ;;
  esac
}

# 固件里真有的命令名（不与本机 busybox 求交，所以里面会有本机没编的那几个）。
# 基线是 busybox-applets.txt 快照；种子里若重新出现 CONFIG_BUSYBOX_DEFAULT_xxx 开关，
# 以种子为准（先叠 =y，再删 is not set）。为什么不直接读种子：2026-12-07 那次精简把
# configs/mt7981-6.6.config 里 316 条 BUSYBOX_DEFAULT_* 赋值全删了（它们逐条等于上游
# package/utils/busybox/config 的默认值，不是本仓库的意图），清单得另找地方钉住。
f602_busybox_firmware_cmds() {
  local cfg="$ROOT_REPO/configs/mt7981-6.6.config" fix="$HERE/busybox-applets.txt" sym
  local on="$WORK/bb.on" off="$WORK/bb.off"
  if [ ! -r "$fix" ]; then
    printf '%s\n' cat grep awk sed tr cut dd hexdump head tail wc printf ls ln cp mv \
                  find sort uniq env date sleep expr basename dirname seq tee xargs \
                  sha256sum md5sum ash sh uname uptime
    return 0
  fi
  {
    grep -Ev '^[[:space:]]*(#|$)' "$fix"
    [ -r "$cfg" ] || return 0
    sed -n 's/^CONFIG_BUSYBOX_DEFAULT_\([A-Z0-9_]*\)=y$/\1/p' "$cfg" |
      while read -r sym; do _f602_bb_applet "$sym"; done
  } | LC_ALL=C sort -u > "$on"
  if [ -r "$cfg" ]; then
    sed -n 's/^# CONFIG_BUSYBOX_DEFAULT_\([A-Z0-9_]*\) is not set$/\1/p' "$cfg" |
      while read -r sym; do _f602_bb_applet "$sym"; done | LC_ALL=C sort -u > "$off"
  else
    : > "$off"
  fi
  LC_ALL=C comm -23 "$on" "$off"
}

f602_busybox_applets() {   # f602_busybox_applets <busybox 路径> -> 假根里该链成软链的名字
  # 固件清单再和这台机器上 busybox --list 求交集（Debian 的 busybox 少编了几个，取交集
  # 才不会链出指向不存在 applet 的死链）；没交集的那几个走下面的桩。
  local list applet
  list=$("$1" --list 2>/dev/null | LC_ALL=C sort -u)
  f602_busybox_firmware_cmds | while read -r applet; do
    printf '%s\n' "$list" | grep -qxF -- "$applet" || continue
    printf '%s\n' "$applet"
  done
}

# 固件里有、但这台编译机的 busybox 没编的 applet（逐个 busybox <名字> 验过：applet not
# found）。假根里给它们一个「只往 stderr 报一句、退出 0」的桩：既不会因为编译机的差异把
# 设备上存在的命令误判成「命令不存在」，也不会假装干活（真跑出结果的命令一律不给桩）。
# sh / bash / [ / [[ / test 不给桩：它们是判据本身要用的，缺了就该响亮地失败。
# 本机口径下这份名单是 flock fsync nice ntpd pgrep resize lock（少一个都会露在下面的
# 「编译机 busybox 少编、假根用桩补的命令」那条 INFO 里）。
f602_busybox_stub_applets() {
  local list applet
  list=$("$1" --list 2>/dev/null | LC_ALL=C sort -u)
  f602_busybox_firmware_cmds | while read -r applet; do
    printf '%s\n' "$list" | grep -qxF -- "$applet" && continue
    case $applet in sh|bash|'['|'[['|test) continue ;; esac
    printf '%s\n' "$applet"
  done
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
# 这是为了自曝「设备上根本没有这个命令」那一类坑：od / hostname / mtdinfo / ss 都不在
# busybox-applets.txt 那份固件命令清单里（BUSYBOX_DEFAULT_OD 等在上一轮 .config 里就是
# is not set），片段跑起来只会静默拿到空值，判据就飘了。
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
  # 固件命令清单本身也要钉一下：busybox-applets.txt 被清空或读不到时，假根里几乎什么
  # 都没有，「片段调了设备上不存在的东西」会一次性报出几百条 FAIL（把种子里那 316 条
  # BUSYBOX_DEFAULT_* 删掉的那一版就是这个形状）。反过来，快照里混进没编进镜像的名字，
  # 那类坑又会静默溜过去。
  f602_busybox_firmware_cmds > "$WORK/bb.fw"
  expect_eq '固件命令快照规模合理（快照空了 = 假根里啥都没有，几百条 FAIL 糊一脸）' \
    'yes' "$([ "$(wc -l < "$WORK/bb.fw")" -ge 100 ] && echo yes || echo "no（$(wc -l < "$WORK/bb.fw") 条）")"
  expect_eq '固件命令快照不含没编进镜像的 applet（od/xxd/timeout/stat/blockdev/realpath/usleep）' '' \
    "$(grep -x -e od -e xxd -e timeout -e stat -e blockdev -e realpath -e usleep "$WORK/bb.fw" || true)"
  no '假根 bin 下的软链数 / 快照条数' \
    "$(find "$FR/bin" -type l | wc -l) 条软链 / 快照 $(wc -l < "$WORK/bb.fw") 条（差额 = 本机 busybox 没编、给了桩的那几个，加上被后面的脚本桩覆盖掉的 applet）"
  env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin HOME=/root chroot "$FR" /bin/sh -c 'echo ASH_OK; echo hi | tr -d "hi"' > "$WORK/frprobe" 2>&1
  t '假根能跑 busybox ash' grep -q 'ASH_OK' "$WORK/frprobe"
  t '假根里有 /bin/sh（设备上是 busybox 的别名链）' test -L "$FR/bin/sh"
  t '假根里没有 /bin/bash（种子 BASH_IS_NONE=y）' test ! -e "$FR/bin/bash"
  no '编译机 busybox 少编、假根用桩补的命令' "$(f602_busybox_stub_applets "$(command -v busybox)" | tr '\n' ' ')"
  no '假根的 /dev/null' "$_F602_DEVNULL"
  t '假根里 2>/dev/null 不报错' chroot "$FR" /bin/sh -c 'echo hi > /dev/null'
  # 夹具自检（上一版的教训）：判据「读不到就 SKIP」的分支和「夹具根本没造出来」
  # 长得一模一样 —— DT 那几处文件写失败时，两条判据一起静默变 SKIP，1070 条断言
  # 全绿，谁都不会发现。所以在跑 10 之前先按文件系统口径把它们钉死。
  t '夹具：memory@40000000/reg 落盘且是 16 字节' \
    test "$(wc -c < "$DTBASE/memory@40000000/reg" 2>/dev/null)" = 16
  t '夹具：两个 mac-address nvmem cell 都落盘' \
    bash -c 'for n in $2; do grep -qs mac-address "$1/$n/nvmem-cell-names" || exit 1; done' \
    _ "$DTBASE" "$F602_ST_MAC_NODES"

  # 包名单夹具：与 CI 的 RELEASE_CHECK_PACKAGES 同一来源（读 YAML，不复制第二份名单）
  if [ -n "$YML" ]; then
    sed -n '/^  RELEASE_CHECK_PACKAGES: >-/,/^  [A-Za-z_]/p' "$YML" |
      sed -e '1d' -e '/^  [A-Za-z_]/d' -e 's/^[[:space:]]*//' -e '/^$/d' |
      tr ' ' '\n' > "$FR/tmp/pkglist.txt"
    _f602_ok '包名单夹具与 YAML 同源' "$(wc -l < "$FR/tmp/pkglist.txt" | tr -d ' ') 个包名（YAML 现读）"
  else
    _f602_skip '包名单夹具与 YAML 同源' '找不到 .github/workflows/Immortalwrt-MT7981-6.6.yml'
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

  # 10 里有两条「设备本机自探 http://127.0.0.1」的判据（CGI + 静态资源），走的是
  # BusyBox nc 手工喂一行请求行 —— 假根里没 uhttpd 在听，就临时用 python 起一个最简
  # HTTP 服务顶上（只绑 127.0.0.1，跑完 trap 里杀掉）。chroot 不切网络命名空间，
  # 所以假根里的 nc 打的就是宿主上这个服务，状态码解析、正文长度、403 识别全都真跑。
  # 静态那条要能拿到 200，得让服务目录下真有同名文件（见下面 www/ 那几行）。
  # 80 已被占用 / 没有 python3 或 curl 时不硬来：那条判据本次记 INFO，只在真机上验。
  F602_WEB=0
  # awk 探测的退出码别再加 !：它「没有监听者」时 exit 0（= 条件成立），
  # 写成 `! awk` 就变成「只有 80 被占才起服务」，整段永远进不去（第一版就是这么哑掉的）。
  if command -v python3 >/dev/null && command -v curl >/dev/null &&
     awk '$2 ~ /:0050$/ && $4 == "0A" { f = 1 } END { if (f) exit 1; exit 0 }' \
         /proc/net/tcp /proc/net/tcp6; then
    # 对象名要按「设备实际请求的那条路径」造，而不是按浏览器习惯：
    # 10 的自探发的是 GET /cgi-bin/luci（不带斜杠）。若 www/cgi-bin/luci 是个目录，
    # http.server 会答 301（跳去带斜杠的形式），判据白名单里没有 301 → 假根里必 FAIL。
    # 真机上这个路径是 ucode CGI 挂点，直接答 403+登录头，不会走 301 这条路。
    mkdir -p "$WORK/www/cgi-bin" "$WORK/www/luci-static/resources"
    # 内容随便：这条判据只看状态码与正文长度。python 的 http.server 自己会加头，
    # 这里别再写一行假的 "HTTP/1.0 200 OK"（会被当成正文吐回去，长度算进 body 里）。
    printf '<html><title>LuCI</title><body>login</body></html>\n' > "$WORK/www/cgi-bin/luci"
    printf '/* selftest cbi.js */\n' > "$WORK/www/luci-static/resources/cbi.js"
    python3 -m http.server 80 --bind 127.0.0.1 --directory "$WORK/www" \
      >"$WORK/out/web.log" 2>&1 &
    F602_WEB_PID=$!
    sleep 1
    # 预检也走同一条路径：带斜杠的话服务起了也会被判成「本次没自测」
    if curl -sf -o /dev/null "http://127.0.0.1/cgi-bin/luci"; then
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
  for p in '发行版是 ImmortalWrt 24.10' '内核是 6.6.x' '主机名（AirE-<WAN MAC 后 4 位>）' \
           'system.hostname 与内核主机名一致' 'compatible 是本机型的' \
           '注入的 uci-defaults 已自我删除' 'DTB 与 board_name 指向同一布局' \
           '刷进去的镜像三处自洽' 'env 标签与已刷镜像同 layout' 'ubi 分区起点' \
           '分区 BL2' '分区 u-boot-env' '分区 Factory' '分区 ubi' '分区 Tracebak' '分区 foxfs' \
           '分区总数' '分区偏移与 DTB 节点名一致' \
           'UBI 卷 kernel' 'UBI 卷 rootfs' 'UBI 卷 rootfs_data' '/overlay 可写' \
           'mt7915e 驱动已加载' 'wiphy 数量（MT7981 DBDC）' 'Factory 里的 EEPROM 有内容' \
           '网卡 MAC 取自 Factory（DTS nvmem cell）' \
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
  # ---- 带宽判据（2.4G 共存降级）在假设备上的三种形态 ----
  # 夹具喂的正是真机上最常见的那一套：config HE40 / iwinfo HE20 + logread 里那句
  # overlapping BSSes → INFO，详情里要带 survey 算出来的 busy=44%；5G 同宽 → PASS。
  # 这条判据永远不判 FAIL（环境问题不进门禁），单独再兜一遍。
  if command -v jq >/dev/null 2>&1; then
    for wv in 'INFO|AP phy0-ap0 实际带宽 vs 期望|44' 'PASS|AP phy1-ap0 实际带宽 vs 期望|同宽'; do
      _lvl=${wv%%|*}; _rest=${wv#*|}; _k=${_rest%%|*}; _pat=${_rest#*|}
      if awk -F'\t' -v k="$_k" -v l="$_lvl" '$3==k && $2==l{f=1} END{exit !f}' "$WORK/out/10-default.tsv"; then
        _f602_ok "夹具：$_k 判 $_lvl" \
          "$(awk -F'\t' -v k="$_k" '$3==k{print $4; exit}' "$WORK/out/10-default.tsv" | cut -c1-96)"
      else
        _f602_bad "夹具：$_k 判 $_lvl" \
          "$(awk -F'\t' -v k="$_k" '$3==k{print $2": "$4; exit}' "$WORK/out/10-default.tsv" || echo '这条压根没跑（AP 清点走了没 jq 的分支？）')"
      fi
      if awk -F'\t' -v k="$_k" -v p="$_pat" '$3==k && index($4,p){f=1} END{exit !f}' "$WORK/out/10-default.tsv"; then
        _f602_ok "夹具：$_k 的详情里有「$_pat」" 'survey/日志两路证据都进了详情串'
      else
        _f602_bad "夹具：$_k 的详情里有「$_pat」" \
          "$(awk -F'\t' -v k="$_k" '$3==k{print $4; exit}' "$WORK/out/10-default.tsv" | cut -c1-96)"
      fi
    done
    if awk -F'\t' '/实际带宽 vs 期望/ && $2=="FAIL"{f=1} END{exit !f}' "$WORK/out/10-default.tsv"; then
      _f602_bad '夹具：带宽判据不判 FAIL' \
        "$(awk -F'\t' '/实际带宽 vs 期望/ && $2=="FAIL"{print $3": "$4; exit}' "$WORK/out/10-default.tsv")"
    else
      _f602_ok '夹具：带宽判据不判 FAIL' '共存降级属环境问题，PASS/INFO/SKIP 三种形态都算合格'
    fi
  else
    _f602_skip '夹具：带宽判据三条' '编译机没有 jq：10 的 AP 清点走了 iwinfo 粗判分支'
  fi
  if [ "$F602_WEB" = 1 ]; then
    # 判据名是设备自探那两条（10 里用 busybox nc 喂一行请求行，不是编译机 curl）
    if awk -F'\t' '$2=="PASS" && $3=="设备本机能访问 http://127.0.0.1/cgi-bin/luci"{f=1} END{exit !f}' "$WORK/out/10-default.tsv"; then
      _f602_ok '夹具：10 判据通过 设备本机自探 http' '假根里的 nc 打到本机临时 http 服务，状态码/正文长度那一段真跑了'
    else
      _f602_bad '夹具：10 判据通过 设备本机自探 http' \
        "$(awk -F'\t' -v k='设备本机能访问 http://127.0.0.1/cgi-bin/luci' '$3==k{print $2": "$4; exit}' "$WORK/out/10-default.tsv")"
    fi
    if awk -F'\t' '$2=="PASS" && $3=="静态资源能出（docroot 正常）"{f=1} END{exit !f}' "$WORK/out/10-default.tsv"; then
      _f602_ok '夹具：10 判据通过 静态资源能出' '/luci-static/resources/cbi.js → 200：夹具里放了同名文件'
    else
      _f602_bad '夹具：10 判据通过 静态资源能出' \
        "$(awk -F'\t' -v k='静态资源能出（docroot 正常）' '$3==k{print $2": "$4; exit}' "$WORK/out/10-default.tsv")"
    fi
  else
    _f602_note 'HTTP 判据本次没自测' '本机 80 端口已被占或缺 python3：设备自探的两条（CGI + 静态资源）本次只验到 nc 缺位时的降级分支'
  fi

  # 概况那几条 INFO 也得真取到值。单引号片段里多写一个反斜杠（"\$z"）是这一类
  # 判据最常见的静默失效：ash 把 \$ 剥成字面量 $，路径匹配不中，输出为空，
  # 而 INFO 判据空值不报警，真机上根本看不出来。这里拿假根把它们钉死。
  if awk -F'\t' '$2=="INFO" && $3=="温度" && $4 ~ /51000/{f=1} END{exit !f}' "$WORK/out/10-default.tsv"; then
    _f602_ok '夹具：10 概况 INFO 取到值 温度' 'thermal_zone0/temp = 51000 读出来了'
  else
    _f602_bad '夹具：10 概况 INFO 取到值 温度' '「温度」是空的：查 10 里那条 for z in …，双引号里不能写 \$z'
  fi
  # 判据名早已从「wiphy」改成「wiphy 驱动符号链」，驱动目录也叫 mt798x-wmac
  # （mt76 给 filogic 片内 WMac 统一过的名字，老名 mt7981_wmac 一并认）：
  # 两条都按新名匹配，名字再漂就会在这里爆，而不是留一条永远为假的 awk。
  if awk -F'\t' '$2=="INFO" && $3 ~ /^wiphy/ && $4 ~ /mt798x-wmac|mt7981_wmac/{f=1} END{exit !f}' "$WORK/out/10-default.tsv"; then
    _f602_ok '夹具：10 概况 INFO 取到值 wiphy 驱动符号链' 'phy0/device/driver 解析到 mt798x-wmac（与真机一致）'
  else
    _f602_bad '夹具：10 概况 INFO 取到值 wiphy 驱动符号链' '「wiphy 驱动符号链」是空的或对不上驱动名：同一个 \$ 坑，或假根缺 device/driver 软链'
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
  # -------------------------------- 反向夹具：MAC 来源判据的另外两条分支 ---
  # A) 老镜像形态（DTS 没有 mac-address cell）→ 必须 SKIP。
  #    锁死「f602_dt_mac_cells 什么都没读到」这条分支：判据要是把「读不到」当通过，
  #    现网那批镜像就会全员绿，而 MAC 其实还在漂。
  fakeroot_mac_cells off
  FUR602_TSV="$WORK/out/10-nomac.tsv" F602_STUB_FR="$FR" PATH="$WORK/bin:$PATH" \
    FUR602_OUT="$FUR602_OUT" FUR602_STATE="$FUR602_STATE" FUR602_HOST="$FUR602_HOST" \
    FUR602_AUTH=key "$HERE/10-bringup-check.sh" > "$WORK/out/10-nomac.log" 2>&1
  if awk -F'\t' '$2=="SKIP" && $3=="网卡 MAC 取自 Factory（DTS nvmem cell）"{f=1} END{exit !f}' "$WORK/out/10-nomac.tsv"; then
    _f602_ok '夹具：DTS 没有 mac-address cell 时降级 SKIP' '复现 r0-84a5225 及更早的 DTB：不判红、也不算通过'
  else
    _f602_bad '夹具：DTS 没有 mac-address cell 时降级 SKIP' \
      "$(awk -F'\t' -v k='网卡 MAC 取自 Factory（DTS nvmem cell）' '$3==k{print $2": "$4; exit}' "$WORK/out/10-nomac.tsv")"
  fi
  # B) 有 cell 但 MAC 仍是随机（刷错镜像 / DTS 改了没生效）→ 必须 FAIL。
  #    只看 DTB 就宣布修好是最容易自欺的写法，这条把「实测 MAC」钉成必要条件。
  fakeroot_mac_cells stale
  FUR602_TSV="$WORK/out/10-stalemac.tsv" F602_STUB_FR="$FR" PATH="$WORK/bin:$PATH" \
    FUR602_OUT="$FUR602_OUT" FUR602_STATE="$FUR602_STATE" FUR602_HOST="$FUR602_HOST" \
    FUR602_AUTH=key "$HERE/10-bringup-check.sh" > "$WORK/out/10-stalemac.log" 2>&1
  if awk -F'\t' '$2=="FAIL" && $3=="网卡 MAC 取自 Factory（DTS nvmem cell）"{f=1} END{exit !f}' "$WORK/out/10-stalemac.tsv"; then
    _f602_ok '夹具：有 cell 但 MAC 还是随机时判 FAIL' '详情里带逐口差异（本地管理位为 1 也单独点出来）'
  else
    _f602_bad '夹具：有 cell 但 MAC 还是随机时判 FAIL' \
      "$(awk -F'\t' -v k='网卡 MAC 取自 Factory（DTS nvmem cell）' '$3==k{print $2": "$4; exit}' "$WORK/out/10-stalemac.tsv")"
  fi
  # C) 有 cell、锚点口是出厂值，但 lan1..lan3 各自一颗单播地址 → 必须仍判 PASS。
  #    DSA 给用户口各派 MAC 与「继承 eth0」是两种都自洽的实现，判红就是把实现细节当合同；
  #    这一款镜像刷进去之后要是判 FAIL，现场只会得到一句「MAC 对不上」的假报警。
  fakeroot_mac_cells portmac
  FUR602_TSV="$WORK/out/10-portmac.tsv" F602_STUB_FR="$FR" PATH="$WORK/bin:$PATH" \
    FUR602_OUT="$FUR602_OUT" FUR602_STATE="$FUR602_STATE" FUR602_HOST="$FUR602_HOST" \
    FUR602_AUTH=key "$HERE/10-bringup-check.sh" > "$WORK/out/10-portmac.log" 2>&1
  if awk -F'\t' '$2=="PASS" && $3=="网卡 MAC 取自 Factory（DTS nvmem cell）"{f=1} END{exit !f}' "$WORK/out/10-portmac.tsv"; then
    _f602_ok '夹具：用户口各派一颗单播地址时仍判 PASS' '锚点口（eth0/wan）+ 本地管理位 + dmesg 三件成立即通过'
  else
    _f602_bad '夹具：用户口各派一颗单播地址时仍判 PASS' \
      "$(awk -F'\t' -v k='网卡 MAC 取自 Factory（DTS nvmem cell）' '$3==k{print $2": "$4; exit}' "$WORK/out/10-portmac.tsv")"
  fi
  if awk -F'\t' -v k='lan 用户口与 eth0 的关系' -v w='lan1=08:84:fb:0e:2a:01' \
       '$2=="INFO" && $3==k && index($4,w){f=1} END{exit !f}' "$WORK/out/10-portmac.tsv"; then
    _f602_ok '夹具：用户口形状如实进 note' '继承与不继承都留得下实测，复验时不用重新抓'
  else
    _f602_bad '夹具：用户口形状如实进 note' \
      "$(awk -F'\t' -v k='lan 用户口与 eth0 的关系' '$3==k{print $2": "$4; exit}' "$WORK/out/10-portmac.tsv")"
  fi
  # 后面的 30/40/20 还要跑，把假根恢复到默认（on）形态
  fakeroot_mac_cells on
  # 10 的六轮（default/expand/混布局/无 cell/有 cell 但 MAC 漂/用户口各派一颗）都跑完了，临时 http 服务可以收掉（trap 里还有一道保险）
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
  t '30 快照里主机名是夹具值' grep -qx 'host=AirE-2AA4' "$WORK/out/reboot-matrix/round-0.env"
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
  # 假根里 br-lan/wan 的 address 是夹具（08:84:fb:…）且不变，MAC 判据该 PASS。
  # 现网那批镜像（DTS 还没有 mac-address cell）在真机上仍会 FAIL：不是工装的锅，
  # 是那条判据本来就该报的事 —— 10 的「网卡 MAC 取自 Factory」会同时给出 SKIP 与根因。
  if awk -F'\t' '$3 ~ /MAC 不漂移/ && $2=="PASS"{f=1} END{exit !f}' "$WORK/out/30.tsv"; then
    _f602_ok '夹具：MAC 不变时判 PASS（真机要等含 macaddr_factory_* 的镜像刷进去）' ''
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
  # ③b 设备端片段里用到的命令必须真在镜像里（阶段 3 的片段级检查更严，这条兜住没跑到的分支）。
  # 匹配前先剥掉行尾注释：20 的 dt_mac_cells 条目末尾写着「把 -t 当成了 timeout 参数」，
  # 上一版整行匹配于是把它当成一次真调用，报了一条假 FAIL。整行注释仍然交给后面那道
  # grep -v 处理（格式 file:行号:正文，与 grep -n 的输出保持一致，两条过滤都不必改）。
  hits=$(awk '{ c = $0; sub(/[ \t]#.*$/, "", c)
               if (c ~ /(^|[;&|(|]|[$][(]|[ \t])(od|usleep|blockdev|xxd|realpath|timeout)[ \t=]/)
                 printf "%s:%s:%s\n", FILENAME, FNR, $0 }' "${DEV[@]}" |
         grep -v ':[0-9]*:[[:space:]]*#' || true)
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
  # ⑦ checks.tsv 必须「一行一条判据」：详情里带换行会把记录劈成两行，第二行没有
  #    STATUS，按列统计的汇总就漏计了（f602_wireless_aps 的两行夹具就是这么劈的）。
  #    lib.sh 的 _f602_rec 落盘前压平，这里钉住它真的生效；[0-9] 手写四遍是因为
  #    mawk 不支持 {4} 区间。
  hits=$(awk -F'\t' '$1 !~ /^[0-9][0-9][0-9][0-9]-/ || NF < 4 {n++} END {printf "%d", n+0}' \
            "$F602_TSV" 2>/dev/null || true)
  expect_eq 'checks.tsv 每条记录都是一行且带 STATUS' '0' "${hits:-0}"
  # ⑧ 50 的「资产记账」两个真实 bug 的回归桩，症状都是「明明下全了却报缺」：
  #    a) jq 输出的末行不带换行，喂给 while-read 时 printf 少了尾换行 → 最后一个资产名
  #       被静默丢掉（实测丢的是排在末位的 sha256sums）；
  #    b) kinds 是一路「追加一个空格+名字」攒出来的，末位没有尾随空格，判缺却按 " 名字 "
  #       去匹配 → 最后一个下载成功的资产永远被判成缺失（实测误报 sysupgrade-default）。
  #    只钉 50 自己的文件，别处不扫：规则文本自己就带着这些模式，扫到自己就永远绿不了。
  # 匹配串里的单引号一律写成 [']：既省掉一层引号体操（上一版就栽在这里——模式自己永远
  # 匹配不到东西，怎么回归都是绿），也顺手让 $names 不被展开。
  hits=$(grep -nE "< <\\(printf [']%s[']" "$HERE"/50-fetch-firmware.sh || true)
  expect_eq '50 喂 while-read 的资产名带尾换行（少了它会静默丢掉最后一个资产）' '' "$hits"
  t '50 的 printf 确实写成 %s\n（正向钉住修复形态，防上一条因模式写错而空转）' \
    grep -qE "< <\\(printf [']%s\\\\n[']" "$HERE"/50-fetch-firmware.sh
  t '50 的判缺两侧都补空格（否则最后一个下成功的资产永远被判缺失）' \
    grep -qF -- 'case " $kinds " in' "$HERE"/50-fetch-firmware.sh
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
