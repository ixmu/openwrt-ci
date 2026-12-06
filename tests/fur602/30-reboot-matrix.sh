#!/usr/bin/env bash
# ============================================================================
# 30-reboot-matrix.sh —— 反复重启的稳定性矩阵（在本编译机上跑）
#
#   ./30-reboot-matrix.sh                        默认重启 3 次
#   ./30-reboot-matrix.sh --count 10             长跑（每轮 1-2 分钟，含等设备起来）
#   ./30-reboot-matrix.sh --count 2 --settle 60  每轮多静置 60s 再取证（查慢启动）
#   ./30-reboot-matrix.sh --no-reboot            只抓一次快照，先看字段长什么样
#   ./30-reboot-matrix.sh --only MAC,内存         只看名字里带这些字的判据
#
# 每轮抓一张「身份快照」（一次 SSH 往返取全部字段，见下面 SNAP），轮间做 diff，
# 于是这三类问题会当场现形：
#   1) 主机名/MAC 跨重启漂移 —— 本机型 u-boot 开着 CONFIG_NET_RANDOM_ETHADDR
#      （bl-mt798x: configs/mt7981_honor_fur-602_multi_layout_defconfig），env 里没有
#      ethaddr 时每次开机都是新随机 MAC；我们注入的 uci-defaults 直接读 Factory@0x24，
#      所以主机名稳不稳跟它无关，两者要分开看（本脚本正好一把测出来）；
#   2) uci-defaults 重复执行 —— /etc/uci-defaults/99_device_hostname 本该首次开机
#      自删，还在就说明它没返回 0，或者每轮都是 failsafe 启动；
#   3) overlay/内存逐轮劣化 —— rootfs_data 每次开机重建、可用内存一路下掉，
#      都是「跑一晚上就死」的前兆，所以把 MemAvailable 也记进矩阵做趋势。
#
# 原始数据都落在 $FUR602_OUT/reboot-matrix/ 下：round-N.env 是每轮快照，
# round-N.err 是那次 ash 的报错，reboot-matrix.tsv 是汇总表（column -t -s'\t' 看）。
#
# 环境变量：见 lib.sh 头部。另加
#   FUR602_REBOOT_SETTLE  重启后固定静置秒数（默认 30，等设备跑完开机脚本）
#   FUR602_REBOOT_WAIT    等 SSH 回来的上限秒数（默认 240）
# ============================================================================
set -u
HERE=$(dirname "$(readlink -f "$0")")
# shellcheck source=lib.sh
. "$HERE/lib.sh"

COUNT=3; SETTLE="${FUR602_REBOOT_SETTLE:-30}"; WAIT="${FUR602_REBOOT_WAIT:-240}"
ONLY=''; DO_REBOOT=1
while [ $# -gt 0 ]; do
  case $1 in
    --count)     COUNT="${2:-3}"; shift 2 ;;
    --settle)    SETTLE="${2:-30}"; shift 2 ;;
    --wait)      WAIT="${2:-240}"; shift 2 ;;
    --only)      ONLY="${2:-}"; shift 2 ;;
    --no-reboot) DO_REBOOT=0; shift ;;
    -h|--help)   sed -n '2,33p' "$0"; exit 0 ;;
    *) echo "未知参数：$1" >&2; exit 2 ;;
  esac
done
case $COUNT in (''|*[!0-9]*) echo "--count 要是不带符号的整数" >&2; exit 2 ;; esac
F602_ONLY="$ONLY"
OUTD="$FUR602_OUT/reboot-matrix"
TSV="$OUTD/reboot-matrix.tsv"
mkdir -p "$OUTD" || exit 1

# --only 靠 want 过滤；四个记账原语包一层，PASS/FAIL 计数与退出码都跟着过滤后的结果走
_gate() { local kind=$1; shift
          want "$1" && _f602_$kind "$@"; return 0; }
ok()   { _gate ok   "$@"; }
bad()  { _gate bad  "$@"; }
note() { _gate note "$@"; }
skip() { _gate skip "$@"; }
expect_eq() { want "$1" && { [ "$2" = "$3" ] && _f602_ok "$1" "$3" \
                           || _f602_bad "$1" "期望 [$2] / 实际 [$3]"; }; return 0; }

_fur602_build || exit 1
banner
devq 'echo __up__' | grep -q '^__up__$' || {
  echo "SSH 连不上，先跑 ./00-access.sh --lan-side --test" >&2; exit 1; }

# 一次往返抓全字段。用带引号的 heredoc：反斜杠原样送进设备端，ash 才拿得到 '\000'。
SNAP=$(cat <<'SNAP_EOF'
k() { printf '%s=%s\n' "$1" "$2"; }
U=$(cat /proc/uptime 2>/dev/null); k uptime "${U%% *}"
k boot_id "$(cat /proc/sys/kernel/random/boot_id 2>/dev/null)"
k host "$(uname -n)"
k kernel "$(uname -r)"
k model "$(tr -d '\000' < /proc/device-tree/model 2>/dev/null)"
k compat "$(tr -d '\000' < /proc/device-tree/compatible 2>/dev/null)"
k board "$(cat /tmp/sysinfo/board_name 2>/dev/null)"
k layout_env "$(fw_printenv mtd_layout_label 2>/dev/null | cut -d= -f2-)"
k env_ethaddr "$(fw_printenv ethaddr 2>/dev/null | cut -d= -f2-)"
fi=$(grep -m1 '"Factory"' /proc/mtd 2>/dev/null | cut -d: -f1 | sed 's/^mtd//')
k factory_mac "$(dd if=/dev/mtd$fi bs=1 skip=36 count=6 2>/dev/null | hexdump -v -e '1/1 "%02x"' | sed 's/../&:/g; s/:$//')"
# 接口名按 24.10 的 DSA + mac80211 现实来：wan/lan1..lan3 是 dsa 用户口（没有 eth0.1
# 这种子接口），AP 网卡叫 phy0-ap0/phy1-ap0（不是老固件那套 wlan0/wlan1）。真机
# r0-84a5225 上 /sys/class/net 里压根没有 wlan0，老写法那条 k 一行都不输出，于是
# 汇总表里 mac_wlan0 永远是 unknown、wlan_ifaces 永远是 0——看着像「无线没起来」。
for m in eth0 wan br-lan lan1 lan2 lan3 phy0-ap0 phy1-ap0; do
  if [ -e "/sys/class/net/$m/address" ]; then k "mac_$m" "$(cat /sys/class/net/$m/address)"; fi
done
k wiphy "$(ls /sys/class/ieee80211 2>/dev/null | wc -l | tr -d ' ')"
k wlan_ifaces "$(ls -d /sys/class/net/wl* /sys/class/net/phy*-ap* 2>/dev/null | grep -c .)"
k ubi_bytes "$(awk '/"ubi"/ {print $2}' /proc/mtd 2>/dev/null | head -n1)"
k mtd_n "$(grep -c '^mtd[0-9]' /proc/mtd 2>/dev/null)"
# 别取第一条 /：真机 squashfs 那条 ro 排在 overlay 那条 rw 前面，取首行永远判成 ro。
# 任一条 / 是 rw 就算可写（overlay 挂载后正是这种两条并存的形态）。
if awk '$2 == "/" && $4 ~ /(^|,)rw(,|$)/ { f = 1 } END { exit !f }' /proc/mounts 2>/dev/null; then
  k root_ro rw
else
  k root_ro ro
fi
k overlay_opts "$(awk '$2 == "/overlay" {print $4}' /proc/mounts 2>/dev/null | head -n1)"
k mem_avail "$(awk '/MemAvailable/ {print $2}' /proc/meminfo 2>/dev/null)"
k loadavg "$(cut -d' ' -f1-3 /proc/loadavg 2>/dev/null)"
n=0
for s in /etc/init.d/*; do
  if [ -x "$s" ] && "$s" running >/dev/null 2>&1; then n=$((n+1)); fi
done
k svcs_running "$n"
k udef_present "$(if [ -e /etc/uci-defaults/99_device_hostname ]; then echo yes; else echo no; fi)"
# popen <4 位十六进制端口>：只认 LISTEN（st=0A），否则一条拨出去没收的对端连接就能误报开着。
# 逐文件先判可读再喂给 awk：busybox awk 撞上不存在的 tcp6 会 fatal 退出、整段输出空。
popen() {
  _p=":$1"
  for _f in /proc/net/tcp /proc/net/tcp6; do
    if [ -r "$_f" ] &&
       awk -v w="$_p" '$2 ~ (w "$") && $4 == "0A" { hit = 1 } END { exit !hit }' "$_f" 2>/dev/null; then
      echo open; return 0
    fi
  done
  echo closed
}
k https "$(popen 01BB)"
k http "$(popen 0050)"
k dmesg_hits "$(dmesg 2>/dev/null | grep -ciE 'fail|error|panic|oops|unable to handle|bad eraseblock')"
k logread_lines "$(logread 2>/dev/null | wc -l | tr -d ' ')"
SNAP_EOF
)

snap() {   # snap <轮号>：落盘 + 回显；空快照算失败（ash 的报错单独留档）
  local f="$OUTD/round-$1.env"
  : > "$OUTD/round-$1.err"
  dev "$SNAP" > "$f" 2>>"$OUTD/round-$1.err" || { [ -s "$f" ] && return 0; return 1; }
  [ -s "$f" ] || return 1
  cat "$f"
}
g() {   # g <轮号> <键> -> 值（取不到就 unknown，别让后面算式炸）
  local v; v=$(sed -n "s/^$2=//p" "$OUTD/round-$1.env" | head -n1)
  printf '%s\n' "${v:-unknown}"
}
row() {   # row <轮号>
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
    "$1" "$(date -u +%FT%TZ)" "$(g "$1" uptime)" "$(g "$1" boot_id)" "$(g "$1" host)" \
    "$(g "$1" layout_env)" "$(g "$1" ubi_bytes)" "$(g "$1" mac_br-lan)" "$(g "$1" mac_wan)" \
    "$(g "$1" mac_phy0-ap0)" "$(g "$1" mac_phy1-ap0)" \
    "$(g "$1" wiphy)" "$(g "$1" svcs_running)" "$(g "$1" https)" \
    "$(g "$1" udef_present)" "$(g "$1" mem_avail)" "$(g "$1" dmesg_hits)" "$(g "$1" root_ro)" \
    >> "$TSV"
}

if [ ! -s "$TSV" ]; then
  printf 'round\tts_utc\tuptime_s\tboot_id\thost\tlayout_env\tubi_bytes\tmac_br-lan\tmac_wan\tmac_phy0-ap0\tmac_phy1-ap0\twiphy\tsvcs\thttps\tudef\tmem_avail_kb\tdmesg_hits\troot_ro\n' > "$TSV"
fi
printf '\n重启矩阵：%s 轮，每轮静置 %ss，SSH 等待上限 %ss，快照目录 %s\n' "$COUNT" "$SETTLE" "$WAIT" "$OUTD"

snap 0 > /dev/null || { echo "开局就抓不到快照（设备没答话）" >&2; exit 1; }
base_host=$(g 0 host); base_wiphy=$(g 0 wiphy); base_http=$(g 0 http)
base_https=$(g 0 https); base_svcs=$(g 0 svcs_running)
base_mem=$(g 0 mem_avail); base_hits=$(g 0 dmesg_hits)
section '第 0 轮基线（INFO）'
for key in host board model compat layout_env factory_mac env_ethaddr mac_eth0 mac_wan \
           mac_br-lan mac_lan1 mac_lan2 mac_lan3 mac_phy0-ap0 mac_phy1-ap0 wlan_ifaces \
           ubi_bytes mtd_n http https udef_present root_ro; do
  note "基线 $key" "$(g 0 "$key")"
done
row 0

if [ "$DO_REBOOT" != 1 ]; then
  note '--no-reboot' "只抓了基线快照（$OUTD/round-0.env），没下发 reboot，也不做轮间比对"
  note '汇总表' "$TSV"
  summary; exit "$?"
fi

i=1
while [ "$i" -le "$COUNT" ]; do
  section "第 $i 轮"
  if [ "$DO_REBOOT" = 1 ]; then
    # 后台化 + 关掉 fd：否则 ssh 一直等管道关闭，reboot 把网络抽走之后就永久挂在那儿
    dev 'sync; ( sleep 1; reboot ) >/dev/null 2>&1 &' >/dev/null 2>&1 || true
    printf '  已下发 reboot，静置 %ss……\n' "$SETTLE"
    # 下发成功就把复用的 master 关掉（lib.sh 默认开）。设备重启后那条通道要么被 RST、
    # 要么超时才发现对端没了，全看运气；套接字留在盘上的话，下面「先等它真的下去」
    # 那一步会从旧 master 里拿到 __up__，把「这一轮真的重启了」判成上一轮的启动。
    _fur602_cm_stop
    sleep "$SETTLE"
    # 先等它真的下去（probe 失败），再等它上来。反过来的话，reboot 还没生效就被
    # 「还连得上」骗过去，抓到的其实是重启前的快照。
    deadline=$(( $(date +%s) + 45 ))
    while [ "$(date +%s)" -lt $deadline ]; do
      devq 'echo __up__' | grep -q '^__up__$' || break
      sleep 2
    done
    if ! wait_dev "$WAIT" "设备（第 $i 轮重启后）"; then
      bad "第 $i 轮 SSH 回来" "reboot 后 ${WAIT}s 内连不上：先看串口，或跑 ./00-access.sh 重新找地址（可能换了 MAC）"
      break
    fi
    ok "第 $i 轮 SSH 回来" "$(date -u +%H:%M:%S) 起得来（开机耗时看下一条的 uptime）"
  fi
  if ! snap "$i" > /dev/null; then
    bad "第 $i 轮抓快照" "SSH 通了但快照是空的（ash 报错见 $OUTD/round-$i.err）"
    break
  fi
  if [ "$i" -gt 0 ] && [ "$(g "$i" boot_id)" = "$(g $(( i - 1 )) boot_id)" ]; then
    bad "第 $i 轮真的重启了" "boot_id 与上一轮相同（$(g "$i" boot_id)）——reboot 没生效，或被 watchdog 拦下"
  else
    ok "第 $i 轮真的重启了" "boot_id $(g "$i" boot_id)（上一轮 $(g $(( i - 1 )) boot_id)）"
  fi
  expect_eq "第 $i 轮主机名稳定" "$base_host" "$(g "$i" host)"
  if [ "$(g "$i" mac_br-lan)" = "$(g $(( i - 1 )) mac_br-lan)" ] \
     && [ "$(g "$i" mac_wan)" = "$(g $(( i - 1 )) mac_wan)" ]; then
    ok "第 $i 轮 MAC 不漂移" "br-lan=$(g "$i" mac_br-lan) wan=$(g "$i" mac_wan)"
  else
    bad "第 $i 轮 MAC 不漂移" "$(g $(( i - 1 )) mac_br-lan)/$(g $(( i - 1 )) mac_wan) -> $(g "$i" mac_br-lan)/$(g "$i" mac_wan)。修法：fw_setenv ethaddr $(g 0 factory_mac)（出厂 WAN MAC = Factory@0x24），env 里没有 ethaddr 时 bl-mt798x 按 CONFIG_NET_RANDOM_ETHADDR 每次开机现摇一颗"
  fi
  expect_eq "第 $i 轮布局标识不变" "$(g $(( i - 1 )) layout_env)" "$(g "$i" layout_env)"
  expect_eq "第 $i 轮 ubi 容量不变" "$(g $(( i - 1 )) ubi_bytes)" "$(g "$i" ubi_bytes)"
  expect_eq "第 $i 轮根仍可写" "rw" "$(g "$i" root_ro)"
  expect_eq "第 $i 轮 wiphy 数量不变" "$base_wiphy" "$(g "$i" wiphy)"
  expect_eq "第 $i 轮 http 状态不变" "$base_http" "$(g "$i" http)"
  expect_eq "第 $i 轮 https 状态不变" "$base_https" "$(g "$i" https)"
  expect_eq "第 $i 轮 uci-defaults 不重跑" "no" "$(g "$i" udef_present)"
  if [ "$(g "$i" svcs_running)" -ge "$base_svcs" ]; then
    ok "第 $i 轮服务数量不减" "$(g "$i" svcs_running) >= 基线 $base_svcs"
  else
    bad "第 $i 轮服务数量不减" "$(g "$i" svcs_running) < 基线 $base_svcs：跑 ./20-evidence.sh --label 第${i}轮 收 services 条目对一下"
  fi
  # +2 的余量：每次开机 ubi/内核自己都会打几条带 error 字样的行，只涨两三行不算劣化，
  # 涨多了才当真（真机首轮基线一般 10-20 条）
  if [ "$(g "$i" dmesg_hits)" -le $(( base_hits + 2 )) ]; then
    ok "第 $i 轮 dmesg 命中数不涨" "$(g "$i" dmesg_hits) 条（基线 $base_hits）"
  else
    bad "第 $i 轮 dmesg 命中数不涨" "$(g "$i" dmesg_hits) 条 > 基线 $base_hits，看 $OUTD/round-$i.env 和 20-evidence.sh 的 dmesg_fatal"
  fi
  row "$i"
  i=$(( i + 1 ))
done

section '趋势'
last=$COUNT
m0=$base_mem; m1=$(g "$last" mem_avail)
if [ "$m0" != unknown ] && [ "$m1" != unknown ] && [ "$m0" -gt 0 ]; then
  loss=$(( (m0 - m1) * 100 / m0 ))
  if [ "$loss" -gt 20 ]; then
    bad '可用内存逐轮劣化' "${m0}kB -> ${m1}kB（掉 ${loss}%）：疑似泄漏或 overlay 异常"
  else
    ok '可用内存逐轮劣化' "${m0}kB -> ${m1}kB（波动 ${loss}%，20% 以内）"
  fi
else
  skip '可用内存逐轮劣化' "取不到 MemAvailable（基线 $m0 / 末轮 $m1）"
fi
note '每轮快照' "$OUTD/round-*.env"
note '汇总表' "$TSV"
printf '\n汇总表（制表符分隔，直接看排版）：\n'
column -t -s"$(printf '\t')" "$TSV" | sed 's/^/  /'
summary
