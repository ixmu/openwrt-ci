# shellcheck shell=bash
# ============================================================================
# HONOR FUR-602 真机测试工装 —— 公共封装（被同目录 0x~5x 脚本 source）
#
# 只依赖：bash + openssh-client + sshpass（可选，没有就只走密钥）+ jq（可选，取 ubus JSON）。
# 设备端命令一律按 BusyBox ash 方言写：不用 [[ ]]、不用 grep -P、不用 bash 数组。
#
#   FUR602_HOST   要连的设备。三级取值，优先级从高到低：
#                   1) 环境变量 FUR602_HOST
#                   2) 状态文件 $FUR602_STATE/host（00-access.sh --test 成功后写）
#                   3) 内置默认 root@192.168.1.1
#                 写法支持 root@192.168.1.1、root@192.168.1.1:2222、
#                 root@fe80::a84:fbff:fe0e:2aa3%eth0、root@[fe80::…%eth0]:22
#   FUR602_PASS   root 密码（ImmortalWrt 默认 password）
#   FUR602_AUTH   auto|key|password|insecure，默认 auto（先试密钥，再退 sshpass）
#   FUR602_CONTROLMASTER
#                 0 = 关掉 ssh 连接复用（默认开）。开着以后一次脚本里所有 dev/devq
#                 共用同一条 TCP 通道，设备端只出现一次握手 —— 理由见 _fur602_sshopts
#                 上方那段真机数据，别随手关。
#   FUR602_OUT    证据落盘目录，默认 ~/fur602-results
#   FUR602_STATE  跨次运行的小状态（known_hosts / host / mac 提示），默认 ~/.local/state/fur602
#
# 主机密钥：每重刷一次 dropbear 的 host key 就变一回。这里用独立 known_hosts +
# accept-new，并在撞到「REMOTE HOST IDENTIFICATION HAS CHANGED」时自动删旧记录重试一次，
# 免得每刷一次都得手工去 ~/.ssh/known_hosts 里挖一行。
# ============================================================================

FUR602_STATE="${FUR602_STATE:-${XDG_STATE_HOME:-$HOME/.local/state}/fur602}"
FUR602_OUT="${FUR602_OUT:-$HOME/fur602-results}"
# 用 - 而不是 :-：空串是有意的（真机 root 空口令时用 FUR602_PASS= 显式声明），
# :- 会把 FUR602_PASS='' 顶成 password，等于「没有表达空口令的办法」。
FUR602_PASS="${FUR602_PASS-password}"
FUR602_AUTH="${FUR602_AUTH:-auto}"
FUR602_CONNECT_TIMEOUT="${FUR602_CONNECT_TIMEOUT:-6}"
FUR602_KNOWN_HOSTS="${FUR602_KNOWN_HOSTS:-$FUR602_STATE/known_hosts}"
# SSH 连接复用。真机实测（10.0.0.63 / r0-84a5225 / 2026-12-06）：跑完一轮
# 10-bringup-check.sh 之后 logread 1274 行里有 1272 行是 dropbear 的
# 「Best match / Accepted publickey for root / Exit status 0」——工装自己那一百多次
# 握手把开机阶段 wpad/netifd/ACS 的日志全挤出了 128 KiB 环形缓冲
# （system.@system[0].log_size='128'），等于每跑一轮就把下一轮要看的证据吃掉一轮。
# 复用之后整轮只握手一次，其余全是同一条通道上的 channel。
FUR602_CONTROLMASTER="${FUR602_CONTROLMASTER:-1}"
# 套接字路径用 %C（host:port:user 的散列）而不是 %h：v6 地址自带冒号、还可能带
# %zone，写进路径要二次转义；散列长度固定，也不会顶破 unix 套接字那 108 字节的限制。
F602_CM_PATH="${TMPDIR:-/tmp}/fur602-cm-%C"
F602_CM_GLOB="${TMPDIR:-/tmp}/fur602-cm-*"
F602_CM_ON=0

# 本机型的双布局判据写死在这里，换板子只改这几行（含义见 tests/fur602/README.md）
FUR602_UBI_SIZE_DEFAULT=0x4000000     # label "default"        -> ubi 64 MiB
FUR602_UBI_SIZE_EXPAND=0x7200000      # label "expand(114m)"   -> ubi 114 MiB
FUR602_UBI_START=0x580000
FUR602_UBI_PEB=0x20000              # SPI-NAND 擦块 128 KiB（filogic.mk: BLOCKSIZE 128k / PAGESIZE 2048）
FUR602_UBI_LEB=126976               # LEB = PEB - 2*page = 131072 - 4096，ubinfo 报的是这个

if [ -n "${FUR602_HOST:-}" ]; then
  F602_HOST_SRC='环境变量 FUR602_HOST'
elif [ -s "$FUR602_STATE/host" ]; then
  FUR602_HOST=$(head -n1 "$FUR602_STATE/host" | tr -d ' \t\r\n')
  F602_HOST_SRC="状态文件 $FUR602_STATE/host"
else
  FUR602_HOST='root@192.168.1.1'
  F602_HOST_SRC='内置默认值'
fi
[ -n "$FUR602_HOST" ] || { FUR602_HOST='root@192.168.1.1'; F602_HOST_SRC='内置默认值（状态文件是空的）'; }

mkdir -p "$FUR602_STATE" "$(dirname "$FUR602_KNOWN_HOSTS")" "$FUR602_OUT" 2>/dev/null || true
touch "$FUR602_KNOWN_HOSTS" 2>/dev/null || true

# ------------------------------------------------------------ 目标地址规范化 ---
_fur602_parse() {
  local spec="${FUR602_HOST#ssh://}" h u p
  u=root; p=22
  case $spec in *@*) u=${spec%%@*}; h=${spec#*@} ;; *) h=$spec ;; esac
  # 实测 OpenSSH 10.6 只认裸的 `v6%zone`（带方括号或把 % 写成 %25 反而解析不了），
  # 而端口必须走 -p（v6 里全是冒号，没法用 host:port 猜），所以统一拆成「裸地址 + 端口」。
  if [[ $h =~ ^\[(.*)\](:([0-9]+))?$ ]]; then                 # [v6%zone][:port]
    p=${BASH_REMATCH[3]:-22}; h=${BASH_REMATCH[1]}
  elif [[ $h =~ ^([^:\[]+):([0-9]+)$ ]]; then                  # v4/主机名:port
    h=${BASH_REMATCH[1]}; p=${BASH_REMATCH[2]}
  fi
  h=${h//%25/%}
  F602_USER=$u; F602_ADDR=$h; F602_PORT=$p
}
_fur602_parse

# dev() 用它接远端 stderr（见 dev 里的注释）。文件名带 $$，多个脚本并发跑不串台。
F602_ERRF="${TMPDIR:-/tmp}/fur602-stderr.$$"
: > "$F602_ERRF"
_f602_cleanup() {
  rm -f "$F602_ERRF"
  # master 是故意留活的（ControlPersist=600），脚本退出时关干净：下一轮重跑时撞上的
  # 应该是真新建的连接，而不是上一轮那条已经半死不活的通道。
  _fur602_cm_stop
}
trap _f602_cleanup EXIT

_fur602_sshopts() {
  local strict=accept-new
  [ "$FUR602_AUTH" = insecure ] && strict=no
  printf '%s\0' \
    -o "UserKnownHostsFile=$FUR602_KNOWN_HOSTS" \
    -o "StrictHostKeyChecking=$strict" \
    -o "ConnectTimeout=$FUR602_CONNECT_TIMEOUT" \
    -o ServerAliveInterval=15 -o ServerAliveCountMax=4 \
    -o NumberOfPasswordPrompts=1 -o LogLevel=ERROR
  # 注意 printf 的格式串对「零个参数」也会输出一个空串，所以整条 printf 一起包进
  # 条件里；写在参数位上 [ ] 会往 opts[] 里塞一个空元素，ssh 会把它当成主机名。
  [ "$FUR602_CONTROLMASTER" = 0 ] ||
    printf '%s\0' -o ControlMaster=auto -o "ControlPath=$F602_CM_PATH" -o ControlPersist=600
}

# 关掉这台设备上的 master 连接，并把套接字文件删掉。两件事都得做：只 -O exit 的话，
# 套接字文件万一留在盘上（master 被 kill -9、机器重启前没来得及收尾），下一次 ssh 会
# 报「ControlSocket … already exists, disabling multiplexing」然后自己退化成新建连接
# ——不致命，但那一轮「这是一条新连接」的事实就没被验证过。
# 30-reboot-matrix 下发 reboot 之后必须调它一次：陈旧 master 会让 wait_dev 从
# 「上一轮还没死的通道」里拿到 __up__，把「这一轮真的重启了」钉死在旧启动上。
_fur602_cm_stop() {
  [ "${F602_CM_ON:-0}" = 1 ] || return 0
  [ "${#F602_CM[@]}" -gt 0 ] && "${F602_CM[@]}" >/dev/null 2>&1
  rm -f $F602_CM_GLOB 2>/dev/null
  return 0
}

# 组装 argv 进全局数组 F602_SSH（含鉴权方式探测）
#
# ⚠ sshpass 是「包在 ssh 外面的一条命令」，不是 ssh 的参数，所以必须拆成两个数组：
#   wrap=(sshpass -p 密码)      → 放在 argv 最前面
#   opts=(-o 选项...)           → 放在 ssh 和它的 -p/-n 之间
# 上一版把四个元素塞进同一个数组、再拼在 `ssh "${opts[@]}"` 后面，argv 变成
#   ssh -o … sshpass -p password -o PreferredAuthentications=password … -p 22 …
# getopt 撞上第一个非选项词 `sshpass` 就停止解析，把「password / -o / … / -p / 22」
# 全当成主机名列表（实测报 ssh: Bad port 'password'）。也就是说
# FUR602_AUTH=password 与 auto 的密码回退这两条路从写下来那天起就没通过一次，
# 只是本仓库一直用密钥登录，10 号脚本从没暴露过。90-selftest.sh 的 stage2 现在有
# argv 组装的回归用例，不会再退回去。
_fur602_build() {
  local -a opts=() ropts=() wrap=()
  while IFS= read -r -d '' o; do opts+=("$o"); done < <(_fur602_sshopts)
  case $FUR602_AUTH in
    password|insecure)
      command -v sshpass >/dev/null || { echo "FUR602_AUTH=$FUR602_AUTH 但本机没有 sshpass" >&2; return 1; }
      ropts+=(-o PreferredAuthentications=password -o PubkeyAuthentication=no)
      wrap=(sshpass -p "$FUR602_PASS")
      ;;
    key) : ;;
    auto)
      F602_SSH=(ssh "${opts[@]}" -o BatchMode=yes -o PreferredAuthentications=publickey \
                -p "$F602_PORT" -n "$F602_USER@$F602_ADDR" -- true)
      if "${F602_SSH[@]}" >/dev/null 2>&1; then :
      elif command -v sshpass >/dev/null; then
        ropts+=(-o PreferredAuthentications=password -o PubkeyAuthentication=no)
        wrap=(sshpass -p "$FUR602_PASS")
      else
        echo "密钥登录失败且本机没有 sshpass：装一个（apt-get install -y sshpass）或把公钥塞进设备" >&2
        return 1
      fi
      ;;
    *) echo "FUR602_AUTH 只能是 auto|key|password|insecure，当前是 $FUR602_AUTH" >&2; return 1 ;;
  esac
  F602_SSH=(${wrap[@]+"${wrap[@]}"} ssh "${opts[@]}" ${ropts[@]+"${ropts[@]}"} \
            -p "$F602_PORT" -n "$F602_USER@$F602_ADDR" --)
  # 关 master 用的 argv：同一套选项（要有 ControlPath 才找得到套接字），外加
  # ControlMaster=no —— 否则 -O exit 自己会顺手当上新 master，socket 又回来了。
  F602_CM=()
  if [ "$FUR602_CONTROLMASTER" != 0 ]; then
    F602_CM=(${wrap[@]+"${wrap[@]}"} ssh "${opts[@]}" ${ropts[@]+"${ropts[@]}"} \
             -o ControlMaster=no -O exit -p "$F602_PORT" "$F602_USER@$F602_ADDR")
  fi
  # ⚠ 这里必须赋 0/1 标志：_fur602_cm_stop 的守卫写的是 [ "$F602_CM_ON" = 1 ]，而上一版
  # 赋的是数组长度（真机口径下 ssh argv 有 12 个元素），守卫永不成立 —— 于是 master
  # 从来不关、套接字从来不删：真机跑完一轮 10 之后 /tmp/fur602-cm-* 还挂着，30 下发
  # reboot 之后拿到的「设备回来了」有可能是上一轮那条还没死的通道（这正是 cm_stop
  # 存在的理由）。回归用例见 90-selftest.sh 的 ssh_argv_case。
  F602_CM_ON=0
  [ ${#F602_CM[@]} -gt 0 ] && F602_CM_ON=1
  F602_AUTH_USED=$([ ${#wrap[@]} -gt 0 ] && echo "密码" || echo "密钥")
}

# 单引号安全转义：把任意字符串包成 ash 能原样吃下的单引号字面量。
# 不用 sed 也不用 printf 的格式串（那些写法在「外层双引号 + 命令替换 + 单引号」三层
# 套叠里极易写错），bash 的参数展开一次搞定： ' -> '\'' 。
_shq() { local s=${1//\'/\'\\\'\'}; printf "'%s'" "$s"; }

# dev '<设备端 ash 片段>' —— 非 0 退出即报错；host key 变了自动删记录重试一次。
# 片段必须作为「一个参数」交给 ssh：ssh 会把 `--` 之后的参数用空格拼成远端命令行，
# 直接写 `sh -c "$1"` 会被拼成 sh -c echo hi 这种断词，实测会静默少掉一半参数
# （第一次冒烟测试就是在这儿拿到空输出的）。所以自己转义、自己拼。
dev() {
  local out rc
  out=$("${F602_SSH[@]}" "sh -c $(_shq "$1")" 2>"$F602_ERRF"); rc=$?
  if [ $rc -ne 0 ] && grep -qi 'IDENTIFICATION HAS CHANGED\|host key verification failed' "$F602_ERRF"; then
    ssh-keygen -f "$FUR602_KNOWN_HOSTS" -R "[$F602_ADDR]:$F602_PORT" >/dev/null 2>&1
    ssh-keygen -f "$FUR602_KNOWN_HOSTS" -R "$F602_ADDR" >/dev/null 2>&1
    # 必须先把 master 关掉：host key 变了说明设备被重刷过，复用里那条通道连的还是
    # 刷之前的 sshd，光重建 argv 是白搭，下一条 dev 照样从旧 socket 里拿旧结果。
    _fur602_cm_stop
    _fur602_build || return 1
    out=$("${F602_SSH[@]}" "sh -c $(_shq "$1")" 2>"$F602_ERRF"); rc=$?
  fi
  # 先倒 stdout，再决定退不退：以前 rc!=0 就整段丢掉输出，结果 `ps -w`、`iwinfo`、
  # `head -c … /dev/xxx` 这类「有输出但退出码非 0」的命令会拿到空串，判据误判成
  # 「无输出」。输出本身就是证据，失败信息只是附加说明。
  if [ -n "$out" ]; then printf '%s\n' "$out"; fi
  # 远端 stderr 只在失败时倒出来，并且加前缀：不然「uci: not found」这种会混进判据详情，
  # 看着像判据本身在报警。
  if [ $rc -ne 0 ]; then
    sed 's|^|      ssh: |' "$F602_ERRF" >&2
    return $rc
  fi
}
# 静默版：拿不到就空串。注意它【恒返回 0】——所以别拿 devq 的退出码当布尔用
# （`if devq '[ -e /x' ; then` 永远为真）。要判存在/真假就在片段里自己 echo 标记，
# 只看输出：`[ -n "$(devq 'if [ -e /x ]; then echo y; fi')" ]`。
devq() { dev "$1" 2>/dev/null || true; }

# 设备端 ubus call 拿 JSON，本机用 jq 取字段：devjson 'ubus call x status' '.foo'
devjson() {
  local j; j=$(dev "$1" 2>/dev/null) || return 1
  if command -v jq >/dev/null 2>&1; then printf '%s' "$j" | jq -r "${2:-.}"
  else printf '%s' "$j" | tr -d '\n'; fi
}

# devyes <ash 判据片段>：判「设备上真/假」的唯一正确姿势。
# 拿 devq 的退出码判是错的（它恒 0），改成在设备端用 if 包一层，只有「真」才有输出。
devyes() { [ -n "$(devq "if $1; then echo __y__; fi")" ]; }

# 设备上有没有某个命令（BusyBox 软链接也算）。设备上没有 curl/tcpdump/ethtool/
# ip-full/jq 这些，判据要么绕开它们，要么先 note 再 skip，别拿一次性命令赌运气。
have() { [ -n "$(devq "command -v $1 2>/dev/null")" ]; }
need() {   # need <命令> <判据名> <绕开它的办法提示>
  if have "$1"; then return 0; fi
  skip "$2" "设备上没有 $1，$3"
  return 1
}

# 等 SSH 起来（刷机后、重启后都用得上）：wait_dev <总秒数> [说明]
wait_dev() {
  local deadline=$(( $(date +%s) + ${1:-60} )) why="${2:-设备}"
  while [ "$(date +%s)" -lt $deadline ]; do
    if devq 'echo __up__' | grep -q '^__up__$'; then return 0; fi
    printf '  等 %s 的 SSH……（剩 %ds）\r' "$why" $(( deadline - $(date +%s) ))
    sleep 2
  done
  printf '\n'
  return 1
}

# 判据名/分组名过滤器（脚本里 --only 用）：want <判据名> -> 返回 0 表示这条该跑
# 命中范围 = 当前分组名 或 判据名（子串匹配）。分隔符接受 , ， ; ；
F602_ONLY="${F602_ONLY:-}"
want() {
  [ -z "$F602_ONLY" ] && return 0
  local list w
  list=$(printf '%s' "$F602_ONLY" | sed "s/[，；]/,/g; s/;/,/g")
  IFS=',' read -r -a _want_words <<< "$list"
  for w in "${_want_words[@]}"; do
    [ -n "$w" ] || continue
    case "$F602_SECTION|$1" in *"$w"*) return 0 ;; esac
  done
  return 1
}

# 连通性确认 + 记到状态文件，省得每台设备每轮都要重新 export
f602_save_host() { printf '%s\n' "$FUR602_HOST" > "$FUR602_STATE/host"; }

# ------------------------------------------------------------------ 结果记账 ---
F602_PASS_N=0; F602_FAIL_N=0; F602_NOTE_N=0; F602_SKIP_N=0
F602_TSV="${FUR602_TSV:-$FUR602_OUT/checks.tsv}"
# 详情/判据名里不许带换行：一条记录必须是 TSV 的一行。多行输出的 expect_eq（比如
# f602_wireless_aps 的两行夹具）会把第二行「radio1\tphy1-ap0\t…」孤零零地写进去，
# 那行没有 STATUS，按列统计的汇总就会漏计。终端上仍然按原样显示，只有落盘压平。
_f602_rec() {
  local _nm=${2//$'\r'/} _dt=${3:-}
  _nm=${_nm//$'\n'/ }; _dt=${_dt//$'\r'/}; _dt=${_dt//$'\n'/ }
  printf '%s\t%s\t%s\t%s\n' "$(date -u +%FT%TZ)" "$1" "$_nm" "$_dt" >> "$F602_TSV"
}
F602_SECTION=''
section() { F602_SECTION=$1; printf '\n\033[1m== %s\033[0m\n' "$1"; }

# 显示宽度：ASCII 记 1 格、其余按宽字符记 2 格。printf 的 %-40s 数的是字节，中文一个
# 字符 3 字节却只占 2 格，直接套上去整列都会跑偏（冒烟测试第一版就是这么歪的）。
_f602_w() { local s=$1 n a; n=${#s}; a=${s//[^[:ascii:]]/}; a=${#a}
            printf '%d' $(( a + (n-a)*2 )); }
_f602_padw() {   # _f602_padw <目标宽度> <串>   按「显示列数」右侧补空格
  local w; w=$(_f602_w "$2")
  if [ "$w" -lt "$1" ]; then printf '%s%*s' "$2" $(( $1-w )) ''; else printf '%s ' "$2"; fi
}
_f602_pad() { _f602_padw 40 "$1"; }

_f602_mark() {   # _f602_mark <TAG> <ANSI色> <判据名> <详情>
  case $1 in
    PASS) F602_PASS_N=$((F602_PASS_N+1)) ;;
    FAIL) F602_FAIL_N=$((F602_FAIL_N+1)) ;;
    INFO) F602_NOTE_N=$((F602_NOTE_N+1)) ;;
    SKIP) F602_SKIP_N=$((F602_SKIP_N+1)) ;;
  esac
  _f602_rec "$1" "$3" "${4:-}"
  printf '  \033[%sm%s\033[0m  %s %s\n' "$2" "$1" "$(_f602_pad "$3")" "${4:-}"
}
# _f602_* 是记账原语。脚本里要按分组/判据名过滤（--only）就包一层调用它们，
# 别去改写 ok/bad/note/skip 本身——declare -F 拿不到函数体，包出来的会是空壳。
_f602_ok()   { _f602_mark PASS 32 "$@"; }
_f602_bad()  { _f602_mark FAIL 31 "$@"; }
_f602_note() { _f602_mark INFO 36 "$@"; }
_f602_skip() { _f602_mark SKIP 33 "$@"; }
ok()   { _f602_ok   "$@"; }
bad()  { _f602_bad  "$@"; }
note() { _f602_note "$@"; }
skip() { _f602_skip "$@"; }
expect_eq() { [ "$2" = "$3" ] && _f602_ok "$1" "$3" || _f602_bad "$1" "期望 [$2] / 实际 [$3]"; }
expect_cmd() { local o; o=$(devq "$2" | tr '\n' ' ' | cut -c1-110)
               [ -n "$o" ] && _f602_ok "$1" "$o" || _f602_bad "$1" "无输出：$2"; }
banner() {
  printf '\033[1m目标设备：%s（端口 %s，鉴权 %s，来源：%s，连接复用 %s）\033[0m\n' \
         "$F602_ADDR" "$F602_PORT" "${F602_AUTH_USED:-未探测}" "$F602_HOST_SRC" \
         "$([ "${FUR602_CONTROLMASTER:-1}" = 0 ] && echo 关 || echo 开)"
  printf '落盘：%s（明细 %s）\n' "$FUR602_OUT" "$F602_TSV"
}
summary() {
  printf '\n\033[1m结果：PASS %d / FAIL %d / INFO %d / SKIP %d\033[0m   明细：%s\n' \
         "$F602_PASS_N" "$F602_FAIL_N" "$F602_NOTE_N" "$F602_SKIP_N" "$F602_TSV"
  if [ "$F602_FAIL_N" -gt 0 ] && [ "$F602_FAIL_N" -le 125 ]; then return "$F602_FAIL_N"; fi
  return 0
}

# ------------------------------------------------------------ 本机解析小工具 ---
# ---------------------------------------------------------- 三个纯函数（真机口径） ---
# 这三个都是「真机 10.0.0.63 上跑出来、判据却按另一套口径写」之后补的，解析规则
# 只留这一处，10 与 90（假设备夹具）共用；改形状只改这里，两边不会又漂开。

# 真机 board_name 是**逗号形** honor,fur-602[-expand]：/tmp/sysinfo/board_name 与
# DT compatible 都由 OpenWrt 的 board.d 从 compatible 直接抄下来（scripts/config
# 里的 Device 名 honor_fur-602 只出现在文件名与镜像名里）。下划线形留着当防御，
# 真机上认的是逗号形 —— 之前只认下划线形，一条 FAIL 连带炸掉三条布局判据。
f602_board_layout() {   # f602_board_layout <board_name>  -> default|expand|unknown
  case ${1:-} in
    honor[,_-]fur-602[,_-]expand)                   printf expand ;;
    honor[,_-]fur-602)                              printf default ;;
    *)                                              printf unknown ;;
  esac
}

# mtd-utils 2.2.1（真机这颗）的 ubinfo 是**键值表**，1.x 才是一行式汇总。只认一行式
# 的那条 sed 在 2.x 上静默取空，于是「ubinfo 与 /proc/mtd 一致」只能 SKIP。两代都认。
f602_ubinfo_pebs() {   # stdin = ubinfo 任意输出  -> 逻辑擦块数（取不到输出空）
  sed -n 's/.*[Tt]otal amount of logical eraseblocks:[[:space:]]*\([0-9][0-9]*\).*/\1/p
          s/.*[Tt]otal[^0-9]*\([0-9][0-9]*\) *\(LEBs\|eraseblocks\).*/\1/p' | head -n1
}
f602_ubinfo_reserved() {   # stdin -> 被 NMBM/BMT 预留的物理擦块数（真机 17）
  sed -n 's/.*[Rr]eserved physical eraseblocks:[[:space:]]*\([0-9][0-9]*\).*/\1/p' | head -n1
}

# 24.10 的 netifd 把 AP 接口放在 radio.interfaces[]（每项带 ifname/config），
# 老版本放在 radio.devices{}（以接口名为键）。只认 devices 形状的话，真机上 aps
# 全空，「2.4/5 GHz AP 在广播」直接误判。两种形状都吃，顺带滤掉 sta 之类的非 AP。
f602_wireless_aps() {   # stdin = ubus call network.wireless status
                      # -> radio<TAB>ifname<TAB>up<TAB>radio.config 里的 htmode（期望带宽；取不到留空）
                      # 第 4 列是给 10 的「实际带宽 vs 期望」判据用的：期望值在 radio 级
                      # config 里（htmode 是 radio 选项，2026-12-06 真机 JSON 复核：
                      # radio0.config.htmode = HE40，接口级 config 里没有它，别去接口级找），
                      # iwinfo 报的是空口实测值，两个都对上才叫「按配置在跑」。
                      # 2.4G 被共存保护降级时靠的正是这两者的差。接口级 config 只当兜底。
  jq -r '[ to_entries[] as $r
          | ( ( ($r.value.devices // {}) | to_entries[]?
                | select((.value.ifname? // .key) | tostring | test("^[0-9]+$") | not)
                | { radio: $r.key, ifname: (.value.ifname? // .key),
                    mode: (.value.config? // {} | .mode),
                    htmode: ( (($r.value.config? // {}) | .htmode)
                              // ((.value.config? // {}) | .htmode) ),
                    up: (.value.up // $r.value.up // false) } ),
              ( ($r.value.interfaces // [])[]?
                | select(.ifname? != null)
                | { radio: $r.key, ifname: .ifname,
                    mode: (.config? // {} | .mode),
                    htmode: ( (($r.value.config? // {}) | .htmode)
                              // ((.config? // {}) | .htmode) ),
                    up: ( $r.value.up // false ) } ) )
          ]
          | unique_by(.ifname)[]
          | select( ( (.mode // "ap") | tostring | ascii_downcase ) as $m
                    | (["ap","master",""] | index($m)) != null )
          | "\(.radio)\t\(.ifname)\t\(.up)\t\(.htmode // "")"' 2>/dev/null
}

# LuCI/uhttpd 首页的 <title> 就是「<主机名> - 状态 - LuCI」。刷机后拿不到 SSH 时，
# 这是唯一能认出「它活成了哪台机器」的通道（00-access.sh 用它）。
# 解析拆成纯字符串函数：不联网、可喂 fixture，90-selftest.sh 就是这么回归的。
f602_title_from_html() {   # f602_title_from_html <HTML 全文>  -> 主机名；认不出返回 1
  local t
  t=$(printf '%s' "${1-}" | tr '\n\r\t' '   ' |
      # 贪婪匹配：一页里万一有多个 <title>，取最后一个（LuCI 登录页会覆盖一次）
      sed -n 's/.*<title>[[:space:]]*\([^<]*\).*/\1/p' |
      # 按带空格的「 - 」切第一刀。不能直接删 -.* —— 主机名自带连字符（AirE-2AA4），
      # 那样只剩个 AirE。
      awk -F' - ' '{ sub(/[[:space:]]+$/, "", $1); print $1; exit }')
  [ -n "$t" ] || return 1
  printf '%s\n' "$t"
}

# ------------------------------------------------------------ 设备端小工具 ---
# 24.10 用 opkg，25.x 起可能换 apk，两个都认
F602_PKGMGR=""
pkgmgr() {
  [ -n "$F602_PKGMGR" ] && { printf '%s\n' "$F602_PKGMGR"; return 0; }
  F602_PKGMGR=$(devq 'if command -v opkg >/dev/null; then echo opkg; elif command -v apk >/dev/null; then echo apk; fi' | tr -d ' \t')
  case $F602_PKGMGR in opkg|apk) printf '%s\n' "$F602_PKGMGR" ;; *) echo "设备上没有 opkg/apk" >&2; return 1 ;; esac
}
pkg_installed() {   # pkg_installed <包名>
  case "$(pkgmgr)" in
    opkg) devq "opkg list-installed 2>/dev/null" | grep -q "^$1 - " ;;
    apk)  devq "apk info -e '$1' >/dev/null 2>&1" ;;
  esac
}
uci_get() { devq "uci -q get '$1'"; }

# 设备本机的 HTTP 自探：在设备上算好「状态码\t是否要求登录\t正文长度」再回传。
# 为什么不用 curl 从编译机打过去：① 镜像里没编 curl（见 configs 的 is not set 清单）；
# ② wan 区默认拒绝，80 没放行，外部探到 000 只能说明防火墙，说明不了 uhttpd；
# ③ 443 出厂不听。为什么不用 uclient-fetch：它把 4xx 当错误吞掉正文，
# 而 LuCI 26.x 未登录访问受保护页返回的**正是** 403 + 登录页。
# 设备端只有 busybox nc 的裸客户端能用（NC_SERVER/NC_EXTRA 都没编，不能 -l/-e）。
f602_dev_http() {   # f602_dev_http <路径>  -> 「状态码<TAB>login-required<TAB>正文长度」
  devq "r=\$( { printf 'GET $1 HTTP/1.0\\r\\n\\r\\n'; sleep 1; } | nc 127.0.0.1 80 2>/dev/null | head -c 8192 ); \
c=\$(printf '%s' \"\$r\" | head -n1 | sed -n 's#^HTTP/[0-9.]* \([0-9][0-9][0-9]\).*#\1#p'); \
j=0; printf '%s' \"\$r\" | grep -qi x-luci-login-required && j=1; \
b=\$(printf '%s' \"\$r\" | sed '1,/^.\$/d' | wc -c); \
printf '%s\\t%s\\t%s\\n' \"\${c:-000}\" \"\$j\" \"\${b:-0}\""
}
# 上一批镜像里主机名前缀还是 Air-（09ccd00 起改成 AirE-），认成 legacy 而不是判坏。
F602_HOST_PREFIXES='AirE- Air- AP-'

# Factory 分区的 mtd 号（分区名在 /proc/mtd 里叫 "Factory"）
f602_factory_index() { devq "awk -F'\"' '/Factory/{split(\$1,a,\":\"); print substr(a[1],4)}' /proc/mtd" | head -n1; }
# dev_mac <十进制偏移>   36=0x24（WAN 侧出厂 MAC，主机名后缀取它）、42=0x2a（LAN 侧）
dev_mac() {
  local idx; idx=$(f602_factory_index)
  [ -n "$idx" ] || return 1
  # 设备上只有 busybox，且种子里没开 od（见下方 mtd_table 注释），所以用 hexdump。
  devq "dd if=/dev/mtd$idx bs=1 skip=$1 count=6 2>/dev/null | hexdump -v -e '1/1 \"%02x\"' | sed 's/../&:/g;s/.\$//'"
}
# f602_dt_mac_cells  ->  每行「<devicetree 下的相对节点路径>\t<它的 nvmem-cell-names>」
# 凡 nvmem-cell-names 里含 mac-address 的节点都吐出来。用途：判「有线 MAC 是不是取自
# Factory 出厂值」（10 的「网卡 MAC 取自 Factory」那条）。两个真机口径必须记住：
#   ① 起点只能写 /sys/firmware/devicetree/base —— BusyBox 的 find 不跟随「作为起点的
#      符号链接」，写 /proc/device-tree 只会吐出它自己那一行（真机实测 1 行 vs 914 行）；
#      -L 管的是节点内部的符号链接，加上没有坏处。
#   ② 深度按真机路径给：lan 侧在 soc/ethernet@15100000/mac@0（3 层），wan 侧在
#      soc/ethernet@15100000/mdio-bus/switch@1f/ports/port@0（6 层），maxdepth 8 够用。
# 现网镜像（r0-84a5225 及更早）返回空：那块 DTB 的 nvmem-layout 里只有 eeprom@0，
# mac@0 只有 compatible/fixed-link/name/phy-mode/reg，port@0..3 只有 label/name/reg，
# __symbols__ 里只有 factory 与 eeprom_factory_0 —— 内核拿不到出厂 MAC，只能每轮现摇
# 一颗随机 MAC（dmesg 里 mtk_soc_eth ...: generated random MAC address 就是这件事）。
# 补上 macaddr_factory_24/_2a 之后（见 ixmu/immortalwrt@openwrt-24.10 的
# target/linux/mediatek/dts/mt7981b-honor-fur-602.dtsi）这条会返回 2 行。
f602_dt_mac_cells() {
  devq 'B=/sys/firmware/devicetree/base
  [ -d "$B" ] || exit 0
  for f in $(find -L "$B" -maxdepth 8 -type f -name nvmem-cell-names 2>/dev/null); do
    n=$(tr -d "\000" < "$f" 2>/dev/null)
    case $n in *mac-address*) ;; *) continue ;; esac
    d=${f%/nvmem-cell-names}
    printf "%s\t%s\n" "${d#$B/}" "$n"
  done'
}
# 出厂 WAN MAC 后 4 位（大写）—— 期望主机名的判据就从这里来
f602_expect_hostname() {
  local m; m=$(dev_mac "${1:-36}")
  [ ${#m} -eq 17 ] || return 1
  printf 'AirE-%s\n' "$(printf '%s' "$m" | tr -d ':' | tr 'a-f' 'A-F' | tail -c 4)"
}

# /proc/mtd -> 「设备号<TAB>偏移<TAB>大小<TAB>分区名」，偏移/大小转成十进制好比较。
# 换算用 bash 的 16# 而不是 awk 的 strtonum：Debian 上默认那把 awk 常是 mawk，busybox awk
# 也没有 strtonum（实测 BusyBox 1.37 报「Call to undefined function」）。
#
# /proc/mtd 原文长这样（表头 + 每行「dev: size erasesize "name"」）：
#   dev:    size   erasesize  name
#   mtd5: 04000000 00020000 "ubi"
# 注意：/proc/mtd 里**没有偏移**，第二列是分区大小、第三列是擦块大小。内核 6.6 的
# drivers/mtd/mtdcore.c 里 mtd class 的 sysfs 属性只有 type/flags/size/erasesize/
# writesize/subpagesize/oobsize/oobavail/numeraseregions/name/ecc_*/corrected_bits/
# ecc_failures/bad_blocks/bbt_blocks（v6.6.91 数过），同样没有 offset。
# 所以偏移有两个来源，交叉着用：
#   ① DTB 里分区节点叫 partition@<偏移十六进制>（dtsi 的 #address-cells=<1>，
#      unit-address 就是偏移，没有前导零），节点下的 label 就是分区名 —— 直接可读，不用解 reg；
#   ② 拿不到 ①（DT 不可读 / 分区不是 fixed-partitions）时，按「SPI-NAND 上
#      fixed-partitions 连续排布、mtd0 偏移 0」把大小累加出来。
# 两种算法都只算一次：mtd_table 每次都被重新调用，所以 ① 做了缓存。
# 10 号脚本再把「算出来的偏移」和「DT 节点名」对一遍，两处独立证据不一致就报出来。
mtd_dt_offsets() {   # -> 「分区名<TAB>十进制偏移」，DT 读不到就啥也不输出
  devq 'for d in $(find -L /sys/firmware/devicetree/base -maxdepth 7 -type d -name "partition@*" 2>/dev/null); do
    l=$(tr -d "\000" < "$d/label" 2>/dev/null)
    o=${d##*/}; o=${o#partition@}
    [ -n "$l" ] || continue
    case $o in *[!0-9a-fA-F]*|"") continue ;; esac
    printf "%s\t%s\n" "$l" "$((0x$o))"
  done'
}
_F602_DTOFF_INIT=0
_F602_DTOFF=''
_f602_dtoff() {
  if [ "$_F602_DTOFF_INIT" = 0 ]; then
    _F602_DTOFF_INIT=1
    _F602_DTOFF=$(mtd_dt_offsets 2>/dev/null | tr '\r' '\n')
  fi
  printf '%s\n' "$_F602_DTOFF"
}
mtd_table() {
  local dev size esize name acc=0 off dt
  dt=$(_f602_dtoff)
  while read -r dev size esize name; do
    case $dev in mtd[0-9]*) ;; *) continue ;; esac
    case $size in *[!0-9a-fA-F]*|"") continue ;; esac
    case $esize in *[!0-9a-fA-F]*|"") continue ;; esac
    dev=${dev%:}; dev=${dev#mtd}
    name=${name%\"}; name=${name#\"}
    off=$(printf '%s\n' "$dt" | awk -F'\t' -v n="$name" '$1==n{print $2; f=1} END{exit !f}')
    [ -n "$off" ] || off=$acc
    printf '%s\t%s\t%s\t%s\n' "$dev" "$off" "$((16#$size))" "$name"
    acc=$(( acc + 16#$size ))
  done < <(devq "awk '/^mtd[0-9]+:/ {print \$1, \$2, \$3, \$4, \$5, \$6, \$7}' /proc/mtd")
}
# mtd_size <分区名>  -> 该分区的字节数（找不到返回 1）
mtd_size() { mtd_table | awk -F'\t' -v n="$1" '$4==n{print $3; f=1} END{exit !f}'; }
