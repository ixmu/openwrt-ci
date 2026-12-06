#!/usr/bin/env bash
# ============================================================================
# 00-access.sh —— 找到真机、把 SSH 通路打通（在本编译机上跑，不改设备）
#
#   ./00-access.sh                只做发现 + 探测，不动本机网络配置
#   ./00-access.sh --lan-side     顺手给网卡加 192.168.1.2/24 别名，好摸 LAN 侧的 192.168.1.1
#   ./00-access.sh --sweep        额外做一次 ff02::1 组播邻居刷新（同网段机器多时会刷屏）
#   ./00-access.sh --test         发现之后真连一次 SSH，成功后把地址记进状态文件
#   ./00-access.sh --show         只打印状态文件里记着的地址/MAC 提示
#   ./00-access.sh --down         撤掉本脚本加过的别名/主机路由
#
# 为什么需要这一步
# ----------------
# 编译机在 10.0.0.0/24（静态 10.0.0.7），固件的 lan 是 192.168.1.1/24，两者只是同一个
# 二层广播域里的两个网段。刷完机后设备是普通路由器形态，dropbear 只在 lan 区收连接
# （wan 区 input 默认 REJECT），所以要摸 lan 侧：加个同网段别名比改默认网关干净得多。
#
# 刷完新机后邻居表里的老办法会失效，这点要提前知道：
#   * 刷之前设备跑的是 hanwckf 那套 5.4 固件，交换机走 eth0.1/eth0.2 VLAN，eth0 上的是
#     出厂 LAN MAC（08:84:fb:…），所以能拿 OUI 08:84:fb 在邻居表里认它；
#   * 刷成 24.10 之后走 mt7531 DSA，lan1/lan2/lan3/wan 才是逻辑口，br-lan 的 MAC 由内核
#     现摇（u-boot 环境里 ethaddr=2a:36:af:60:48:a9，本地管理位是 1，内核拿不到出厂 MAC），
#     OUI 一查就查不到了。
#   → 所以本脚本以「ping 192.168.1.1 然后读它的 lladdr」为主，OUI 匹配为辅，并且会把每次
#     学到的 MAC 记进 $FUR602_STATE/mac_hints，下次直接按这些 MAC 认设备。
#
# 环境变量：FUR602_IFACE(eth0)、FUR602_LAN_ALIAS(192.168.1.2/24)、FUR602_LAN_IP(192.168.1.1)、
#           FUR602_OUI(08:84:fb，逗号分隔可写多个，置空表示不按 OUI 认)
# ============================================================================
set -u
IFACE="${FUR602_IFACE:-eth0}"
LAN_ALIAS="${FUR602_LAN_ALIAS:-192.168.1.2/24}"
LAN_IP="${FUR602_LAN_IP:-192.168.1.1}"
OUI="${FUR602_OUI-08:84:fb}"
STATE="${FUR602_STATE:-$HOME/.local/state/fur602}"
HINTS="$STATE/mac_hints"
HERE=$(dirname "$(readlink -f "$0")")

DO_ALIAS=0; DO_TEST=0; DO_DOWN=0; DO_SWEEP=0; DO_SHOW=0
for a in "$@"; do
  case $a in
    --lan-side) DO_ALIAS=1 ;;
    --test)     DO_TEST=1 ;;
    --sweep)    DO_SWEEP=1 ;;
    --show)     DO_SHOW=1 ;;
    --down)     DO_DOWN=1 ;;
    -h|--help)  sed -n '2,34p' "$0"; exit 0 ;;
    *) echo "未知参数：$a（-h 看用法）" >&2; exit 2 ;;
  esac
done
mkdir -p "$STATE" 2>/dev/null || true
# 只用 lib.sh 的解析类纯函数（f602_title_from_html），不会去连设备
# shellcheck source=lib.sh
. "$HERE/lib.sh"
touch "$HINTS" 2>/dev/null || true

if [ "$DO_SHOW" = 1 ]; then
  echo "状态目录：$STATE"
  [ -s "$STATE/host" ] && echo "  上次可用的地址：$(cat "$STATE/host")" || echo "  没有记住的地址"
  echo "  学到的设备 MAC：$(tr '\n' ' ' < "$HINTS" || echo '（空）')"
  exit 0
fi

if [ "$DO_DOWN" = 1 ]; then
  ip addr del "$LAN_ALIAS" dev "$IFACE" 2>/dev/null && echo "已撤 ${LAN_ALIAS} dev ${IFACE}" || echo "${LAN_ALIAS} 本来就不在 ${IFACE} 上"
  ip route del "${LAN_IP}/32" dev "$IFACE" 2>/dev/null && echo "已撤 ${LAN_IP}/32 主机路由" || true
  exit 0
fi

# ---------------------------------------------------------------- 网卡与别名 ---
if ! ip link show dev "$IFACE" >/dev/null 2>&1; then
  echo "本机没有网卡 $IFACE（FUR602_IFACE=<网卡名> 覆盖）。现有网卡：$(ip -o link show | awk -F': ' '{print $2}' | tr '\n' ' ')" >&2
  exit 1
fi
echo "本机网卡：$IFACE  $(ip -4 -o addr show dev "$IFACE" | awk '{printf "%s ", $4}' | sed 's/ $//')"

if [ "$DO_ALIAS" = 1 ]; then
  echo
  echo "== 加同网段别名 ${LAN_ALIAS} dev ${IFACE} =="
  if ip addr show dev "$IFACE" | grep -q "inet ${LAN_ALIAS%/*}/"; then echo "  已存在，跳过"
  elif ip addr add "$LAN_ALIAS" dev "$IFACE" 2>/dev/null; then echo "  已加（撤销：$0 --down）"
  else echo "  加失败：要 root，或接口名不对" >&2; fi
  echo "  注意：设备的 lan 里有 DHCP，.2 这个地址它也可能发给别人。撞了就 FUR602_LAN_ALIAS=192.168.1.201/24 换一个。"
fi

# 想摸到 192.168.1.1 得先让它进邻居表：没有别名也没有路由时这条 ping 必失败，不算异常
ping -c 2 -W 1 "$LAN_IP" >/dev/null 2>&1 \
  || ping6 -c 2 -W 1 "fe80::a84:fbff:fe0e:2aa3%$IFACE" >/dev/null 2>&1 || true
[ "$DO_SWEEP" = 1 ] && ping6 -c 2 -W 1 "ff02::1%$IFACE" >/dev/null 2>&1

# ------------------------------------------------------------ 邻居表里认设备 ---
neigh_lines() {   # 输出：地址 lladdr（lladdr 可能为空）
  ip -o neigh show dev "$IFACE" 2>/dev/null | awk -v oui="$OUI" -v hints="$(tr '\n' '|' < "$HINTS" 2>/dev/null | sed 's/|$//')" '
    {
      p = ($1 ~ /^(inet|inet6)$/) ? 2 : 1          # `ip -o neigh` 的地址在 $1；万一带 inet 前缀就挪一格
      a = $p; l = ""
      for (i = p + 1; i <= NF; i++) if ($i == "lladdr") l = $(i + 1)
      lc = tolower(l)
      hit = 0
      if (oui != "") { n = split(tolower(oui), o, ","); for (j = 1; j <= n; j++) if (index(lc, o[j]) == 1) hit = 1 }
      if (!hit && hints != "" && lc != "") { m = split(hints, H, "|"); for (j = 1; j <= m; j++) if (H[j] != "" && lc == tolower(H[j])) hit = 1 }
      if (hit) print a, l
    }'
}
CAND4=""; CAND6=""
learn_mac() {   # learn_mac <lladdr>  记进 mac_hints，最多留 8 条
  [ -n "$1" ] || return 0
  grep -qix "$1" "$HINTS" 2>/dev/null && return 0
  printf '%s\n' "$1" >> "$HINTS"
  tail -n 8 "$HINTS" > "$HINTS.tmp" && mv "$HINTS.tmp" "$HINTS"
}
add_cand() {   # add_cand <地址> [lladdr]  归到 v4/v6 两堆，v6 链路本地址补上 zone id
  local a=$1 l=${2:-}
  [ -n "$a" ] || return 0
  learn_mac "$l"
  case $a in
    *:*) case $a in
           fe80:*%*) : ;;                                  # 已经带 zone
           fe80:*)  a="${a}%${IFACE}" ;;                    # 链路本地址必须有 zone
         esac
         case " $CAND6 " in *" $a "*) return 0 ;; esac
         CAND6="$CAND6 $a" ;;
    *)   case " $CAND4 " in *" $a "*) return 0 ;; esac
         CAND4="$CAND4 $a" ;;
  esac
}

echo
echo "== 邻居表里认出来的设备（OUI=${OUI:-不按 OUI}，另加 ${HINTS} 里记着的 MAC）=="
found=""
while read -r addr ll; do
  [ -n "$addr" ] || continue
  printf '  %-42s lladdr=%s\n' "$addr" "${ll:-（还没学到，邻居项是 FAILED）}"
  add_cand "$addr" "$ll"; found=yes
done <<NEIGH
$(neigh_lines)
NEIGH
# lan IP 就算没进邻居表也照旧试一把（用户可能改了 IP，也可能只给了 /32 路由）
add_cand "$LAN_IP" ""
if [ -z "$found" ]; then
  echo "  （没认出来。设备可能没上电、不在同一二层、或者刷完机换了随机 MAC。"
  echo "    下一步：./00-access.sh --lan-side --test 靠 ping ${LAN_IP} 兜底；"
  echo "    或者 FUR602_OUI=<新的出厂前缀> 再来一次。）"
fi
[ "$DO_ALIAS" = 1 ] && add_cand "$LAN_IP" ""

# ---------- 由出厂 MAC 推链路本地址（EUI-64：首字节翻本地管理位 + 中间插 ff:fe）----------
eui64_ll() {   # eui64_ll <冒号分隔的 MAC>
  local raw fb e64
  raw=$(printf '%s' "$1" | tr -d ':' | tr 'A-F' 'a-f')
  [ ${#raw} -eq 12 ] || return 1
  fb=$(printf '%02x' $(( 0x${raw:0:2} ^ 0x02 )))
  e64="${fb}${raw:2:4}fffe${raw:6:6}"
  printf 'fe80::%s:%s:%s:%s%%%s\n' "${e64:0:4}" "${e64:4:4}" "${e64:8:4}" "${e64:12:4}" "$IFACE"
}
LL=$(neigh_lines | awk '{print $2}' | while read -r m; do [ -n "$m" ] && eui64_ll "$m" && break; done | head -n1)
if [ -n "$LL" ]; then
  printf '  %-42s （由出厂 MAC 推出来的链路本地址）\n' "$LL"
  add_cand "$LL"
fi

# ------------------------------------------------------------------ 端口探测 ---
echo
echo "== 端口探测（22 关着 = 这个口不在 lan 区，把网线挪到 lan1~lan3 再来，或者 --lan-side）=="
probe() {   # probe <地址>
  local a=$1 fam=4 p out
  case $a in *:*) fam=6 ;; esac
  for p in 22 80 443; do
    if out=$(nc "-$fam" -z -w2 "$a" "$p" 2>/dev/null); then out=open; else out=closed; fi
    printf '  %-42s :%-4s %s\n' "$a" "$p" "$out"
  done
}
for a in $CAND4; do probe "$a"; done
for a in $CAND6; do probe "$a"; done

# ------------------------------------------- 摸不到 22 也能认身份：HTTP 首页 ---
echo
echo "== HTTP 身份（uhttpd 首页 <title> 就是「主机名 - …- LuCI」）=="
title_of() {   # title_of <host[:port]>  —— 只负责取页面，解析交给 lib.sh 里的纯函数
  local h=$1 body base
  case $h in fe80:*|*:*) base="http://[${h}]" ;; *) base="http://${h}" ;; esac
  for path in / /cgi-bin/luci/; do
    body=$(curl -m 5 -s "${base}${path}" 2>/dev/null)
    [ -n "$body" ] || continue
    f602_title_from_html "$body" && return 0
  done
  return 1
}
for a in $CAND4 $CAND6; do
  t=$(title_of "$a") || continue
  printf '  %-42s 主机名=%s\n' "$a" "$t"
done
printf '  （刷机后期望的主机名 = AirE-<WAN 侧出厂 MAC 后 4 位>。这台真机是 AirE-2AA4，\n'
printf '    因为 Factory@0x24 = 08:84:fb:0e:2a:a4；换设备就重新算，见 10-bringup-check.sh）\n'

# --------------------------------------------------------------------- 试连 ---
if [ "$DO_TEST" = 1 ]; then
  echo
  echo "== 试连 =="
  for host in "$LAN_IP" $CAND4 $CAND6; do
    [ -n "$host" ] || continue
    # 探针正文用带引号的 heredoc 写：反斜杠原样送进设备端，不在这儿叠第四层转义。
    probe=$(cat <<'PROBE'
echo CONN_OK
uname -n
. /etc/openwrt_release
printf '%s\n' "$DISTRIB_DESCRIPTION"
uname -r
tr -d '\000' < /proc/device-tree/model
PROBE
)
    out=$(FUR602_HOST="root@${host}" FUR602_STATE="$STATE" FUR602_PROBE="$probe" bash -c ". '$HERE/lib.sh'
      _fur602_build || exit 1
      dev \"\$FUR602_PROBE\"" 2>&1)
    if printf '%s' "$out" | grep -q 'CONN_OK'; then
      echo "  root@${host} 可连："
      printf '%s\n' "$out" | grep -v 'CONN_OK' | sed 's/^/    /'
      printf 'root@%s\n' "$host" > "$STATE/host"
      echo
      echo "  已记住地址：$STATE/host"
      echo "  其它脚本直接跑就行；想指定别的写法：export FUR602_HOST='root@${host}'"
      exit 0
    fi
    printf '  root@%s 连不上：%s\n' "$host" "$(printf '%s' "$out" | tr '\n' ' ' | cut -c1-140)"
  done
  echo "  都没连上。常见原因："
  echo "    * 网线插在 WAN 口上 —— 挪到 lan1~lan3，或者加 --lan-side 走 192.168.1.1"
  echo "    * 密码不是出厂默认 —— FUR602_PASS=<密码> 覆盖（出厂值 password）"
  echo "    * 本机没有 sshpass —— apt-get install -y sshpass（否则只认公钥）"
  echo "    * 还没刷完/正在重启 —— 等 60s 再跑，或先 ping $LAN_IP 看有没有回"
  exit 1
fi

echo
echo "下一步：./00-access.sh --lan-side --test（加别名 + 真连一次，成功后地址会记住）"
