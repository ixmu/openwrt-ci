#!/usr/bin/env bash
# ============================================================================
# 20-evidence.sh —— 一次性把排查用得上的东西全打包（判据之外的「原始证据」）
#
#   ./20-evidence.sh                      抓到 $FUR602_OUT/<UTC时间戳>/ 并打 tar
#   ./20-evidence.sh --label 刷前         同一目录树里多攒几份，名字带标签好认
#   ./20-evidence.sh --no-tar             只留目录，不打包（方便就地 grep）
#   ./20-evidence.sh --only 日志,分区      只收名字里带这些字的条目
#   ./20-evidence.sh --list               只列要收的条目，不连设备
#
# 为什么值得一次收全：设备上没有 curl/tcpdump/jq，现场想「再多看一眼」就得再连一次
# SSH；128 MiB 的机器 logread+dmesg 也就几百 KB，先全拽回来再离线看更快。
#
# 脱敏：wireless 的 key=、wpa_passphrase、/etc/shadow、authorized_keys 都过一遍
# 再落盘（--show-secrets 关掉脱敏）。抓出来的包是要贴到 issue 里去的。
#
# 落盘结构：
#   <时间戳>/meta.txt            采集时间、目标地址、本机与设备端工具版本
#   <时间戳>/raw/<条目>.txt      每条一个文件，第一行注释写清楚跑的是什么命令
#   <时间戳>/INDEX.txt           条目 / 状态 / 行数 对照表
#   <时间戳>.tar.gz              整个目录（--no-tar 则不生成）
# ============================================================================
set -u -o pipefail
HERE=$(dirname "$(readlink -f "$0")")
# shellcheck source=lib.sh
. "$HERE/lib.sh"

ONLY=''; DO_LIST=0; DO_TAR=1; REDACT=1
while [ $# -gt 0 ]; do
  case $1 in
    --label)      LABEL="${2:-}"; shift 2 ;;
    --only)       ONLY="${2:-}"; shift 2 ;;
    --list)       DO_LIST=1; shift ;;
    --no-tar)     DO_TAR=0; shift ;;
    --show-secrets) REDACT=0; shift ;;
    -h|--help)    sed -n '2,32p' "$0"; exit 0 ;;
    *) echo "未知参数：$1" >&2; exit 2 ;;
  esac
done
LABEL="${LABEL:-}"
# 复用 lib.sh 的 want()：条目名和分组名都参与匹配，分隔符认 , ， ; ；
F602_ONLY="$ONLY"

# 条目表：名字 -> 说明 + 设备端命令。名字就是 raw/ 下的文件名，只用 ASCII。
ITEMS=''
add() {   # add <文件名> <说明> <设备端命令> [secret]
  # secret：这条额外按「user:hash:」格式抹掉第二列（只有 /etc/shadow 那种用得上）
  ITEMS="$ITEMS$1"$'\t'$2$'\t'$3$'\t'${4:-}$'\n'
}
add openwrt_release   '发行版与版本'            'cat /etc/os-release 2>&1; echo ---; cat /etc/openwrt_release 2>&1; echo ---; . /etc/openwrt_release; echo "desc=$DISTRIB_DESCRIPTION"; true'  # 真机实测：/etc/openwrt_release 里没写 export，ash 里 . 进来只是本地变量，上一版 env | grep ^DISTRIB_ 于是收了个 0 行空条目；改成连 os-release 一起原样 cat，末行再把变量回显一次证明能 source
add cmdline           '内核启动参数（看得出是从哪个卷启动的）' 'cat /proc/cmdline 2>&1; echo ---; cat /proc/cmdline 2>/dev/null | grep -q "[^ ]" || echo "（只有一个换行：SPI-NAND/UBI 启动，bl-mt798x 不往内核传参数，卷身份看 fw_env 与 mtd 两条）"; true'  # 真机实测 /proc/cmdline 的 st_size 就是 1（内容只有一个换行），所以 [ -s ] 判它非空、上一版加的回退文案一个字都没出，INDEX 里仍是 EMPTY；只能按内容判，不能按 stat 判
add board_name        '/tmp/sysinfo 里的板子名与兼容表' 'cat /tmp/sysinfo/board_name; echo ---; cat /tmp/sysinfo/model'
add device_tree       'DTB model / compatible（tr 掉 NUL）' "cat /proc/device-tree/model | tr -d '\\000'; echo; cat /proc/device-tree/compatible | tr -d '\\000'; echo; ls -l /proc/device-tree/__symbols__ 2>/dev/null | head -40"
add mtd               'Flash 分区表（双布局判据的原始数据）' 'cat /proc/mtd; echo ---; cat /proc/mtd 2>/dev/null | wc -l'
add mtdinfo           '各 mtd 的读写锁与 EB 参数（BL2/Factory 的 RO 位在这儿看）' 'command -v mtdinfo >/dev/null && mtdinfo -a 2>&1 || echo "本镜像没带 mtdinfo（nand-utils 未装）：RO 位看 DTS 与 dmesg"'
add ubinfo            'UBI 总量/可用 PEB（跟 /proc/mtd 交叉比对）' 'ubinfo -a 2>&1; echo ---; ls -l /sys/class/ubi/ 2>&1; for v in /sys/class/ubi/ubi0_*/name; do [ -e "$v" ] && printf "%s=%s\n" "$v" "$(cat $v)"; done; true'
add ubi_volumes       'ubidump 之外的卷信息：卷名/对齐/可用擦块' 'ubinfo -d 0 2>&1; echo ---; ls /sys/class/ubi/ubi0/ 2>&1; for f in /sys/class/ubi/ubi0/*; do [ -f "$f" ] && printf "%s=" "${f##*/}" && cat "$f"; done; true'  # 真机实测：mtd-utils 2.2.1 的 -d 只吃设备号，写 -d ubi0 报「bad UBI device number」；max_avnes/total_ec 这两个属性在这颗内核上不存在，先列目录再逐个 cat，有就有、没有就一行都不出
add mounts            '挂载表与只读位（overlay 是不是 rw 直接看这里）' 'mount; echo ---; cat /proc/mounts'
add df                '各挂载点用量与文件系统类型'  'df -k 2>&1; echo ---; df -T 2>&1; echo ---; df -h 2>&1'  # BusyBox df 没有 -i（实测 unrecognized option: i），inode 用量拿不了
add fw_env            'U-Boot 环境变量全文（布局开关 mtd_layout_label 在这里）' 'fw_printenv 2>&1; echo ---CONFIG---; cat /etc/fw_env.config 2>&1'
add env_cfg_source    'fw_env.config 落地结果与 ubootenv 段（分区偏移对不对）' 'cat /etc/fw_env.config 2>&1; echo ---UBI---; cat /etc/fw_env.config.ubi 2>&1; echo ---UCI---; uci show ubootenv 2>&1; echo ---DEFAULTS---; ls -l /etc/uci-defaults/ 2>&1; true'  # 真机实测：配置文件落在 /etc/fw_env.config（overlay 的 upper 里也有一份），不是 /etc/libubootenv/fw_env.config；生成它的 /etc/uci-defaults/30_uboot-envtools 首启跑完就自删，刷后机手上根本看不到，所以这条改成看落地结果 + ubootenv 段，末段列目录顺带证明 uci-defaults 已清空
add netifd_status     '每个接口段的 ubus 状态（地址、路由、dns、proto）' 'for i in $(ubus list | grep ^network\.interface\. ); do echo "### $i"; ubus call $i status 2>&1; done'  # ubus 的 -t 是全局开关、必须写在命令名前面；上一版 ubus list -t network.interface 里它把 -t 当成了 timeout 参数，直接吐 usage，一个接口段都拿不到
add netifd_wireless   '无线运行时状态（radio/AP 起没起、错误码）' 'ubus call network.wireless status 2>&1'
add net_devices       '链路层设备与 MAC（刷完机 br-lan 用的是哪颗 MAC）' 'ls -l /sys/class/net/; for d in /sys/class/net/*; do printf "%s mac=%s mtu=%s carrier=%s\n" "${d##*/}" "$(cat $d/address 2>/dev/null)" "$(cat $d/mtu 2>/dev/null)" "$(cat $d/carrier 2>/dev/null)"; done; echo ---BRIF---; for b in /sys/class/net/*/brif/*; do [ -e "$b" ] && echo "${b}"; done; true'
add dt_mac_cells      '以太网 MAC 的 DT 来源（MAC 每轮重启就漂的根因证据）' 'find /sys/firmware/devicetree/base -print 2>/dev/null | grep -iE "nvmem-cell|nvmem-layout|macaddr|mac-address|partitions" | head -40; echo ---GMAC---; ls /proc/device-tree/soc/ethernet@15100000/mac@0/ 2>&1; echo ---SWITCH-PORTS---; for p in /proc/device-tree/soc/ethernet@15100000/mdio-bus/switch@1f/ports/port@*; do [ -d "$p" ] && echo "## $p" && ls "$p"; done; echo ---SYMBOLS---; ls /proc/device-tree/__symbols__/ 2>&1 | grep -iE "macaddr|factory|eeprom"; true'  # BusyBox 的 find 不跟随作为起点的符号链接：find /proc/device-tree -print 只吐 1 行（它本身），所以起点必须写 /sys/firmware/devicetree/base（真机实测 914 行）。真机结论：Factory 分区 partition@180000 的 nvmem-layout 里只有 eeprom@0、没有 macaddr@24，mac@0 只有 fixed-link/phy-mode，port@0..3 只有 label/name/reg，__symbols__ 里只有 factory 与 eeprom_factory_0 —— 内核拿不到 MAC，只能每轮编一颗随机的
add net_config        'network 段全量（lan/wan 划分、DSA 口名）' 'uci show network 2>&1'
add wireless_config   'wireless 段全量（已脱敏 key=）' 'uci show wireless 2>&1'
add firewall_config   'firewall 段全量'           'uci show firewall 2>&1'
add system_config     'system 段全量（主机名、时区、NTP）' 'uci show system 2>&1; echo ---; uci show luci 2>&1'
add routes            '路由表与邻居（wan 有没有拿到默认路由）' 'ip route 2>&1; echo ---; ip -6 route 2>&1; echo ---; ip neigh 2>&1; echo ---; cat /proc/net/fib_trie 2>/dev/null | head -40'
add dns               '解析配置与上游 DNS'       'cat /etc/resolv.conf 2>&1; echo ---; cat /tmp/resolv.conf.d/resolv.conf.auto 2>&1; echo ---; nslookup openwrt.org 127.0.0.1 2>&1; echo ---; nslookup openwrt.org 2>&1'  # BusyBox 1.36 的 nslookup 没有 -t（实测「invalid number」），带类型只能靠两次调用的差异自己看
add nft_ruleset       'firewall4 实际下发的规则集' 'nft list ruleset 2>&1'
add conntrack         '内核连接跟踪与 netfilter 计数（wan 区 REJECT 看这里）' 'cat /proc/net/nf_conntrack 2>/dev/null | head -30; echo ---; cat /proc/sys/net/netfilter/nf_conntrack_count /proc/sys/net/netfilter/nf_conntrack_max 2>&1; echo ---; nft -a list ruleset 2>&1 | grep -m 30 counter'  # 本镜像没有 iptables 命令行（fw4 只吃 nft）
add iwinfo            '每个无线口的 SSID/信道/信号（有 iwinfo 才有内容）' 'iwinfo 2>&1; for i in $(iwinfo 2>/dev/null | awk "\$2==\"ESSID:\"{print \$1}"); do echo "### $i"; iwinfo "$i" info 2>&1; iwinfo "$i" scan 2>/dev/null | head -30; done'  # AP 口在本机型叫 phy0-ap0/phy1-ap0：上一版按 ls /sys/class/net | grep -E ^wl(an|ap) 取名，一次都没匹配上，逐口 info/scan 全缺
add wifi_hw           '无线固件与 EEPROM 落点（缺哪个 bin 一目了然）' 'ls -lR /lib/firmware/mediatek 2>&1; echo ---; sha256sum /lib/firmware/mediatek/* 2>&1; echo ---; f=$(grep -m1 Factory /proc/mtd | cut -d: -f1); echo "Factory 节点=/dev/$f"; head -c 64 "/dev/$f" 2>&1 | hexdump -C | head -5'
add wifi_sysfs        'WMAC 的 platform device 与电源域（probe 失败时看这里）' 'ls -l /sys/kernel/debug/ieee80211/ 2>&1; echo ---; ls -l /sys/class/ieee80211/ 2>&1; echo ---; cat /sys/kernel/debug/ieee80211/phy0/mt76/tx_stats 2>/dev/null | head -20'
add modules           '已加载模块与 modprobe 黑名单' 'awk "{print \$1}" /proc/modules | sort; echo ---; cat /lib/modprobe.d/* /etc/modprobe.d/* 2>/dev/null | head -40'
add packages          '已安装包全清单（与 CI 名单比对用）' 'if command -v opkg >/dev/null; then opkg list-installed 2>&1 | sort; elif command -v apk >/dev/null; then apk info -vv 2>&1 | sort; else echo "没有 opkg/apk"; fi'
add logread           'logread 全文（内核+daemon，含开机早期）' 'logread 2>&1'
add dmesg             'dmesg 全文（NMBM/ubi/mt79 早期日志只有这里有）' 'dmesg 2>&1'
add dmesg_fatal       '致命关键字命中行（大小写敏感；信息性关键字另列一段）' "dmesg 2>&1 | grep -nE 'Kernel panic|Internal error: Oops|Oops - |Unable to handle kernel|kernel BUG at|Call trace:|oom-kill:|Killed process|I/O error|uncorrectable' | tail -40; echo ---INFO---; dmesg 2>&1 | grep -inE 'nmbm|bmt|bad eraseblock|eeprom|caldata|ramoops|pstore' | tail -30; true"  # 真机实测：上一版带 -i 又收进裸的 Oops/BUG/nmbm，结果 5 条命中里 3 条是 ramoops、2 条是「NMBM has been successfully attached」，全不是故障；致命段改成大小写敏感 + 完整短语，信息性段单独列出
add boot_log          '开机各阶段耗时与 uci-defaults 痕迹' 'ls -l /tmp/.uci /overlay/.uci /overlay/upper/.uci 2>&1 | head -30; echo ---; ls -l /etc/uci-defaults/ 2>&1; echo ---; dmesg | head -25; echo ---; uptime; cat /proc/uptime'  # overlay 的 upperdir 是 /overlay/upper，所以 .uci 可能落在 /overlay/upper/.uci；debugfs 里没有 last_active_report 这个文件，早期阶段直接看 dmesg 前 25 行
add services          'init 脚本运行状态'         'for s in /etc/init.d/*; do [ -x "$s" ] || continue; if "$s" running >/dev/null 2>&1; then echo "RUNNING  ${s##*/}"; else echo "stopped   ${s##*/}"; fi; done | sort'
add procs             '进程表（看 wpad/dnsmasq/uhttpd/firewall4 的真实命令行）' 'ps -w 2>&1 | head -60'
add mem               '内存与水位（256 MiB 内存的机器这条很重要）' 'head -5 /proc/meminfo; echo ---; cat /proc/buddyinfo 2>/dev/null; echo ---; grep -iE "^Slab|^SReclaimable|^SUnreclaim|^Committed_AS" /proc/meminfo 2>&1'  # 真机没有 /sys/kernel/debug/slabinfo，也没有 /proc/slabinfo（CONFIG_SLUB_DEBUG 的这路没开），Slab 水位只能从 /proc/meminfo 取
add thermal           '温度与调频（长跑会不会过热）' 'for z in /sys/class/thermal/thermal_zone*; do [ -e "$z/temp" ] && printf "%s=%s\n" "${z##*/}" "$(cat $z/temp)"; done 2>&1; true; cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_cur_freq 2>/dev/null || echo "没有 cpufreq 节点：本镜像的 mt7981 主频固定，真机实测 scaling_cur_freq 不存在"'
add luci_www          'LuCI 静态资源与主题（白屏时先看这里）' 'ls -l /www/ /www/luci-static/ 2>&1 | head -40; echo ---; ls -l /www/luci-static/argon/ 2>&1 | head -20; echo ---; ls /usr/lib/lua/luci/view/cbi 2>/dev/null | head -5'
add i18n              '已落地的翻译包（中文支持判据的原始数据）' 'for d in /usr/lib/lua/luci/i18n /usr/share/luci/i18n; do echo "### $d"; ls -l "$d" 2>&1; done; echo ---; ls /usr/lib/lua/luci/i18n/ 2>/dev/null | grep -i zh'  # 真机 24.10 + LuCI 26.x 的 .lmo 在 /usr/lib/lua/luci/i18n，/usr/share/luci/i18n 根本不存在
add uhttpd_certs      'HTTPS 证书与 uhttpd 配置' 'if [ -s /etc/uhttpd.crt ]; then ls -l /etc/uhttpd.crt /etc/uhttpd.key 2>&1; if command -v openssl >/dev/null; then openssl x509 -in /etc/uhttpd.crt -noout -subject -dates 2>&1; else echo "本镜像只带了 libopenssl（uhttpd/wpad 的依赖），没有 openssl 命令行：证书起止日期解不出来，这里只给指纹"; sha256sum /etc/uhttpd.crt 2>&1; fi; else echo "没有 /etc/uhttpd.crt：出厂 uhttpd.main.listen_https 是注释掉的，uhttpd 不听 443 就不会去生成证书（真机实测一致），不是缺生成器。生成器在不在看下一段"; fi; echo ---; ls -l /usr/sbin/px5g 2>&1; command -v px5g 2>&1; echo ---; uci show uhttpd 2>&1'
add shadow            '/etc/shadow（已脱敏，只留字段结构）' 'cat /etc/shadow 2>&1' secret
add dropbear          'dropbear 配置与授权 key（下次连不上时先看这里）' 'uci show dropbear 2>&1; echo ---; ls -l /etc/dropbear/ 2>&1; echo ---; for f in /etc/dropbear/authorized_keys /root/.ssh/authorized_keys; do echo "### $f"; cat "$f" 2>/dev/null || echo "（无）"; done; true'  # 真机实测：authorized_keys 只在 /root/.ssh/ 下，上一版 cat 不存在的 /etc/dropbear/authorized_keys 把整条 rc 拖成 1、状态被判 RC1，看着像抓坏了
add cron              '计划任务（ramfree/smartdns 之类会不会自己动）' 'ls -lR /etc/crontabs/ 2>&1; echo ---; cat /etc/crontabs/root 2>&1; echo ---; ls -ld /etc/cron.* 2>&1; true'  # 真机实测：BusyBox 的 crontab -l 在没有 /etc/crontabs/root 时报「can't open root」，改用列目录——空目录本身就是「没有计划任务」的结论

if [ "$DO_LIST" = 1 ]; then printf '%s\n' "$ITEMS" | awk -F'\t' 'NF>1{printf "%-18s %s\n",$1,$2}'; exit 0; fi

_fur602_build || exit 1
STAMP=$(date -u +%Y%m%dT%H%M%SZ)
# 标签会变成目录名，所以只洗掉「路径分隔符/空白/shell 元字符」这几类，中文留着才认得出来。
# 别用 tr -c 'A-Za-z0-9._-...'：集合里那个 `.-\200` 会被 tr 读成「. 到 \200 的区间」，
# 结果中文全被洗掉，--label 刷前 和 --label 刷后 都落成同一个 run（实测踩过）。
TAG=$(printf '%s' "${LABEL:-run}" \
      | sed -e 's/[[:space:]\/]/-/g' -e 's/[][(){}$`!|&;<>"'"'"']*//g' -e 's/^[-.]*//' -e 's/-*$//')
[ -n "$TAG" ] || TAG=run
DIR="$FUR602_OUT/${STAMP}-${TAG}"
mkdir -p "$DIR/raw" || exit 1
INDEX="$DIR/INDEX.txt"

# 通用脱敏：只打有明确口令形态的字段。原先还带一条「抹掉每行前两个冒号之间的内容」，
# 那是给 /etc/shadow 准备的，套到全表上会把 logread 的时间戳一起洗掉，所以拆成按需开启。
SEDS=(
  -e "s/(key=')[^']*'/\1'<REDACTED>'/g"
  -e 's/(key=")[^"]*"/\1<REDACTED>"/g'
  -e 's/(key=)[^'"'"' "]+/\1<REDACTED>/g'
  -e 's/(psk[=:][[:space:]]*)[^[:space:]]+/\1<REDACTED>/g'
  -e 's/(wpa_passphrase[[:space:]]+)[^[:space:]]+/\1<REDACTED>/g'
)
redact() {   # redact <0|1 是否抹哈希列>
  if [ "$REDACT" = 1 ]; then
    if [ "$1" = 1 ]; then sed -E "${SEDS[@]}" -e 's|^([^:]*):[^:]*:|\1:<REDACTED>:|'
    else sed -E "${SEDS[@]}"; fi
  else cat; fi
}

{
  printf '采集时间(UTC)：%s\n' "$STAMP"
  printf '标签：%s\n' "$TAG"
  printf '目标设备：%s@%s:%s（鉴权 %s）\n' "$F602_USER" "$F602_ADDR" "$F602_PORT" "${F602_AUTH_USED:-?}"
  printf '来源：%s\n' "$F602_HOST_SRC"
  printf '本机：%s %s / openssh %s\n' "$(uname -s)" "$(uname -r)" "$(ssh -V 2>&1 | head -n1)"
  printf '工装：commit %s（%s）\n' \
         "$(git -C "$HERE/../.." rev-parse --short HEAD 2>/dev/null || echo '未提交')" \
         "$(git -C "$HERE/../.." rev-parse --abbrev-ref HEAD 2>/dev/null || echo '?')"
  printf '脱敏：%s\n' "$([ "$REDACT" = 1 ] && echo '开（--show-secrets 可关）' || echo '关！包里有明文口令')"
} > "$DIR/meta.txt"

: > "$INDEX"
{ _f602_padw 18 条目; _f602_padw 7 状态; _f602_padw 7 行数; printf '说明\n'; } >> "$INDEX"
n_ok=0; n_empty=0; n_skip=0
# 不能用 <<ITEMS 这种「不带引号的 heredoc」喂循环：heredoc 会先把反斜杠当转义符剥一层，
# 于是设备端的 awk "{print \$1}" 变成 awk "{print \}"，命令静默跑错且不报错。
while IFS=$'\t' read -r name desc cmd flags; do
  [ -n "${name:-}" ] || continue
  if ! want "$name" && ! want "$desc"; then
    printf '%-18s %-6s %6s  %s\n' "$name" skip '-' "$desc" >> "$INDEX"; n_skip=$((n_skip+1)); continue
  fi
  # dev 的 stderr 只在失败时倒出来，这里用 2>&1 一起收进证据（错误本身也是证据）
  case ",${flags:-}," in *,secret,*) sec=1 ;; *) sec=0 ;; esac
  body=$(dev "$cmd" 2>&1 | redact "$sec"); rc=$?
  printf '%s\n' "$body" > "$DIR/raw/$name.txt"
  # 命令本身记在文件头，离线看的时候不用回来翻脚本
  { printf '# 设备端命令：%s\n# 采集：%s UTC，退出码 %s\n\n' "$cmd" "$STAMP" "$rc"; cat "$DIR/raw/$name.txt"; } > "$DIR/raw/$name.txt.new"
  mv -f "$DIR/raw/$name.txt.new" "$DIR/raw/$name.txt"
  # 行数算正文，不算刚贴上去的 3 行表头
  if [ -n "$body" ]; then lines=$(printf '%s\n' "$body" | awk 'END{print NR}'); else lines=0; fi
  if [ "$lines" -eq 0 ]; then st=EMPTY; n_empty=$((n_empty+1))
  else st=OK; n_ok=$((n_ok+1)); fi
  [ "$rc" = 0 ] || st="RC$rc"
  printf '%-18s %-6s %6s  %s\n' "$name" "$st" "$lines" "$desc" >> "$INDEX"
done < <(printf '%s' "$ITEMS")

{
  echo
  echo "采到内容 $n_ok 项，空条目 $n_empty 项，按 --only 跳过 $n_skip 项"
  echo "目录：$DIR"
} >> "$INDEX"
cat "$INDEX"

if [ "$DO_TAR" = 1 ]; then
  ( cd "$FUR602_OUT" && tar czf "${STAMP}-${TAG}.tar.gz" "$STAMP-${TAG}" ) || {
    echo '打包失败（证据还在目录里，不影响）' >&2; exit 0; }
  echo
  echo "已打包：$FUR602_OUT/${STAMP}-${TAG}.tar.gz  ($(du -h "$FUR602_OUT/${STAMP}-${TAG}.tar.gz" | cut -f1))"
  echo "这个包整个贴到 issue / 群里就够定位了。"
fi
