#!/usr/bin/env bash
# ============================================================================
# 40-layout-switch.sh —— 看/换 SPI-NAND 的两种分区布局（在本编译机上跑）
#
#   ./40-layout-switch.sh                 只读：三处取证 + 判断当前是哪套布局
#   ./40-layout-switch.sh --set expand --yes   写 mtd_layout_label 并回读
#   ./40-layout-switch.sh --dump-env      把整个 u-boot env 备份到 $FUR602_OUT
#   ./40-layout-switch.sh --restore 文件 --yes  拿备份逐条 fw_setenv 写回去
#
# 两处独立取证（少一处都算判据不成立）：
#   A) u-boot env 里的 mtd_layout_label —— 值为 default / expand(114m)，
#      没设时 u-boot 按 "default" 处理（bl-mt798x: board/mediatek/common/mtd_layout.c
#      的 get_mtd_layout_label()，取不到 env 就返回 "default"）；
#   B) 内核看到的 ubi 分区大小 —— 由刷进去的那套 DTB 决定：
#      target/linux/mediatek/dts/mt7981b-honor-fur-602.dts       0x4000000 = 64 MiB
#      target/linux/mediatek/dts/mt7981b-honor-fur-602-expand.dts 0x7200000 = 114 MiB
#   两者不一致 = env 说的和实际刷进去的镜像不是一套，bl-mt798x 会按 env 那套去挂
#   ubi 卷，很可能直接起不来（表现是「刷完变砖/回 web failsafe」）。
#
# 换布局的流程与坑（务必看完再 --set）：
#   * --set 只改 env 里的一个字符串，Flash 里的镜像不会跟着变；改完必须用
#     **对应布局的 factory.bin** 重刷（web failsafe http://192.168.1.1 上传，
#     它自己会顺手把 mtd_layout_label 设成对应值）。sysupgrade 不支持换布局：
#     filogic.mk 注释写明 ubi 卷是复用而不是重建（target/linux/mediatek/image/
#     filogic.mk 里 honor_fur-602 那段上面的说明）。
#   * u-boot env 只有 1 个副本（uboot-envtools/files/mediatek_filogic 里
#     ubootenv_add_uci_config 的最后一个参数是 1，envsize 0x20000 落在 512 KiB 的
#     u-boot-env 分区开头），写坏了没有备份可回退 —— 所以 --set 之前先自动 dump 一份，
#     恢复办法只剩重刷 bl-mt798x 的 web failsafe。
# ============================================================================
set -u
HERE=$(dirname "$(readlink -f "$0")")
# shellcheck source=lib.sh
. "$HERE/lib.sh"

DO_SET=''; ASSUME_YES=0; DO_DUMP=0; RESTORE=''
while [ $# -gt 0 ]; do
  case $1 in
    --set)      DO_SET="${2:-}"; shift 2 ;;
    --yes)      ASSUME_YES=1; shift ;;
    --dump-env) DO_DUMP=1; shift ;;
    --restore)  RESTORE="${2:-}"; shift 2 ;;
    -h|--help)  sed -n '2,32p' "$0"; exit 0 ;;
    *) echo "未知参数：$1" >&2; exit 2 ;;
  esac
done
case $DO_SET in ''|default|expand) : ;; *) echo "--set 只能是 default 或 expand" >&2; exit 2 ;; esac

_fur602_build || exit 1
banner
devq 'echo __up__' | grep -q '^__up__$' || {
  echo "SSH 连不上，先跑 ./00-access.sh --lan-side --test" >&2; exit 1; }

ENVF="$FUR602_OUT/uboot-env.$(date -u +%Y%m%dT%H%M%SZ).txt"
dump_env() {
  # 远端 stderr 丢掉：没装 uboot-envtools 时 fw_printenv 会抱怨一行，混进备份文件
  # 反倒把后面的解析弄脏；失败信息让 dev 自己按前缀倒出来。
  if dev 'fw_printenv 2>/dev/null' > "$ENVF" 2>/dev/null && [ -s "$ENVF" ]; then
    printf '  env 备份：%s（%s 行）\n' "$ENVF" "$(wc -l < "$ENVF" | tr -d ' ')"
  else
    printf '  env 备份失败（设备上 fw_printenv 不可用？看 20-evidence.sh 的 fw_env 条目）\n' >&2
    return 1
  fi
}

# ---------------------------------------------------------------- 当前状态 ---
section '当前布局（三处独立取证）'
env_raw=$(devq 'fw_printenv mtd_layout_label 2>/dev/null | cut -d= -f2-' | tr -d '\r')
env_raw=${env_raw:-}
case $env_raw in
  default)      A=default; A_txt='"default"（env 里明写的）' ;;
  'expand(114m)') A=expand; A_txt='"expand(114m)"（env 里明写的）' ;;
  '')           A=default; A_txt='env 里没有 mtd_layout_label —— u-boot 按 default 处理' ;;
  *)            A=未知; A_txt="env 里的值认不出来：'$env_raw'" ;;
esac
note 'A. u-boot env' "$A_txt"

compat=$(devq "tr -d '\\000' < /proc/device-tree/compatible 2>/dev/null" | tr -d ' \r')
model=$(devq "tr -d '\\000' < /proc/device-tree/model 2>/dev/null" | sed 's/[[:space:]]*$//')
case $compat in
  *honor,fur-602-expand*) B=expand; B_txt='compatible=honor,fur-602-expand -> expand' ;;
  *honor,fur-602*)        B=default; B_txt='compatible=honor,fur-602 -> default' ;;
  *)                      B=未知; B_txt="compatible 认不出来：'${compat:-空}'（刷的是别的机型或没读到）" ;;
esac
note 'B. 设备树' "${B_txt}（model: ${model:-读不到}）"

ubi_dec=$(mtd_size ubi || true)
want_def=$(( FUR602_UBI_SIZE_DEFAULT )); want_exp=$(( FUR602_UBI_SIZE_EXPAND ))
case ${ubi_dec:-} in
  "$want_def") C=default; C_txt="ubi=$(( want_def / 1024 / 1024 )) MiB（0x4000000）-> default" ;;
  "$want_exp") C=expand; C_txt="ubi=$(( want_exp / 1024 / 1024 )) MiB（0x7200000）-> expand" ;;
  '')          C=未知; C_txt='/proc/mtd 里没有 ubi 分区（不在 ubi 启动的固件上跑？读不到？）' ;;
  *)           C=未知; C_txt="ubi=${ubi_dec} 字节，两套布局都不是" ;;
esac
note 'C. /proc/mtd' "$C_txt"

if [ "$A" = "$B" ] && [ "$B" = "$C" ]; then
  ok '三处证据一致' "$A"
else
  bad '三处证据一致' "env=$A / DTB=$B / mtd=$C 三者不一致：bl-mt798x 按 env 那套去挂 ubi 卷，不一致时通常直接起不来"
  note '接下来该怎么刷' "当前 env=$A / DTB=$B。换布局要重刷 factory.bin（sysupgrade 不换布局）：
      default -> immortalwrt-mediatek-filogic-honor_fur-602-squashfs-factory.bin（IMAGE_SIZE 65536k）
      expand  -> immortalwrt-mediatek-filogic-honor_fur-602-expand-squashfs-factory.bin（116736k）
      两份都在 Release 里，./50-fetch-firmware.sh 会连 sha256sums 一起拉下来校验。"
fi

section '两套布局的分区差异（抄自设备树与 bl-mt798x）'
# 表头/表体都有中文，printf 的 %-Ns 数的是字节（一个汉字 3 字节只占 2 格），
# 直接套上去整张表会歪，所以统一走 lib.sh 的宽度函数。
row_of() { { printf '  '; _f602_padw 12 "$1"; _f602_padw 11 "$2"; _f602_padw 11 "$3"; printf '%s\n' "$4"; }; }
row_of 分区 default expand 说明
row_of BL2 0x0/1MiB 同 'read-only，引导链第一级（ATF+U-Boot 的 FIP 在这儿）'
row_of u-boot-env 0x100000/512k 同 '可写。env 本体 0x20000、单副本，写坏没有第二份可退'
row_of Factory 0x180000/1875k 同 'read-only，Wi-Fi eeprom + 出厂 MAC（WAN=0x24、LAN=0x2a）'
row_of Trace 0x360000/128k 同 '可写，厂商日志区'
row_of FIP 0x380000/2MiB 同 'read-only，U-Boot 本体（换 bl-mt798x 版本刷的就是这块）'
row_of ubi 0x580000/64MiB 0x580000/114MiB 'OpenWrt 的三个卷 kernel/rootfs/rootfs_data 都在这里'
row_of Tracebak 有 无 'default 独有，128k'
row_of foxfs 有 无 'default 独有，50MiB，官方固件的数据区'
note '分区数' 'default 8 个 / expand 6 个 —— 10-bringup-check.sh 的 mtd_n 判据按这个数对'

# ---------------------------------------------------------- 只动 env 的动作 ---
if [ -n "$DO_SET" ]; then
  section '切换布局标识（只改 env）'
  label=$DO_SET
  [ "$DO_SET" = expand ] && label='expand(114m)'
  if [ "$ASSUME_YES" != 1 ]; then
    echo "要把 mtd_layout_label 写成 '$label'。这一步只改 u-boot 环境变量，不会重刷镜像；"
    echo "改完必须用对应的 factory.bin 重刷，否则 env 与 Flash 不一致（见 --help 的说明）。"
    echo "确认执行加 --yes。"
    exit 3
  fi
  dump_env || exit 1
  # env 单副本 + 无 redund：写失败就是写坏了，所以写完立刻回读比对
  # 值里有括号（expand(114m)），必须过一遍 _shq 再交给设备端的 ash，否则
  # `fw_setenv mtd_layout_label expand(114m)` 会被 ash 当成语法错误。
  if dev "fw_setenv mtd_layout_label $(_shq "$label")" >/dev/null; then
    back=$(devq 'fw_printenv mtd_layout_label 2>/dev/null | cut -d= -f2-' | tr -d '\r')
    expect_eq 'fw_setenv 后回读一致' "$label" "$back"
    note '还差最后一步' "env 已经指向 $label 了，但 Flash 里的镜像还是旧布局。现在去 web failsafe"
    note '' "（http://192.168.1.1，设备断电按住 reset 上电）上传对应的 factory.bin；"
    note '' "刷完跑 ./10-bringup-check.sh，三处证据应该都变成 $DO_SET。"
  else
    bad 'fw_setenv 写入' '退出码非 0：确认 /etc/fw_env.config 对（见 20-evidence.sh 的 fw_env / env_cfg_source）'
  fi
fi

if [ "$DO_DUMP" = 1 ]; then
  section '备份 env'
  dump_env || exit 1
fi

if [ -n "$RESTORE" ]; then
  section '恢复 env（逐条 fw_setenv）'
  [ -s "$RESTORE" ] || { echo "备份文件 $RESTORE 不存在或是空的" >&2; exit 1; }
  [ "$ASSUME_YES" = 1 ] || { echo "这会覆盖设备上现有的 env（单副本，没有回退），确认加 --yes" >&2; exit 3; }
  n=0; nbad=0
  while IFS='=' read -r k v; do
    case $k in ''|'#'*) continue ;; esac
    # 跳过 u-boot 自己每次开机都重算的项，写回旧值反而会把布局判断带偏
    case $k in mtd_layout_label|ubi_boot_part|factory_part|sysupgrade_kernel_ubipart|sysupgrade_rootfs_ubipart|bootargs) continue ;; esac
    if dev "fw_setenv $(_shq "$k") $(_shq "$v")" >/dev/null 2>&1; then n=$((n+1)); else nbad=$((nbad+1)); fi
  done < "$RESTORE"
  if [ "$nbad" = 0 ]; then ok 'env 恢复' "写回 $n 项（跳过了 u-boot 每次开机重算的 6 项）"
  else bad 'env 恢复' "写回 $n 项、失败 $nbad 项"; fi
fi

section 'env 配置自检'
cfg=$(devq 'cat /etc/fw_env.config 2>/dev/null' | tr -s ' \t' ' ')
if [ -z "$cfg" ]; then
  skip 'fw_env.config' '设备上读不到 /etc/fw_env.config（uboot-envtools 没装？）'
else
  note 'fw_env.config' "$cfg"
  wantidx=$(devq "grep -m1 '"u-boot-env"' /proc/mtd | cut -d: -f1 | sed 's/^mtd//'" | tr -d ' \r')
  if printf '%s' "$cfg" | grep -q "/dev/mtd${wantidx:-__no__} "; then
    ok 'env 指向 u-boot-env 分区' "/dev/mtd$wantidx"
  else
    bad 'env 指向 u-boot-env 分区' "配置里没有 /dev/mtd${wantidx:-?}，fw_setenv 会写错地方（对照 uboot-envtools/files/mediatek_filogic 的 honor,fur-602 分支）"
  fi
  if printf '%s' "$cfg" | grep -q ' 0x20000 0x20000 1'; then
    ok 'env 大小/副本数符合本机型' 'envsize=0x20000 erase=0x20000 副本=1（与 bl-mt798x 的 CONFIG_ENV_SIZE 对得上）'
  else
    note 'env 大小/副本数符合本机型' "配置里不是「0x20000 0x20000 1」，核对一下：老的 uboot-mtk-20220606 用的是 0x80000"
  fi
fi
summary
