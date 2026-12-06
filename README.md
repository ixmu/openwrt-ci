<img width="768" src="https://github.com/openwrt/openwrt/blob/main/include/logo.png"/>

## 目录

- [特别提示](#特别提示-)
- [项目说明](#项目说明-)
- [HONOR FUR-602](#honor-fur-602-)
- [CI 构建说明](#ci-构建说明-)
- [历史沿革](#历史沿革-)
- [固件下载](#固件下载-)
- [定制固件](#定制固件-)

## 特别提示 [![](https://img.shields.io/badge/-个人免责声明-FFFFFF.svg)](#特别提示-)

- **本人不对任何人因使用本固件所遭受的任何理论或实际的损失承担责任！**
- **本固件禁止用于任何商业用途，请务必严格遵守国家互联网使用相关法律规定！**

## 项目说明 [![](https://img.shields.io/badge/-项目基本介绍-FFFFFF.svg)](#项目说明-)

- 本仓库只做两件事：放 `.config` 种子配置、放 Actions 工作流和 diy 脚本。固件源码在别处，编译在 Actions 里跑。
- 固件默认管理地址：`192.168.1.1`，默认用户：`root`，默认密码：`password`。
  MT7981 这一支自本版起是**普通路由器形态**（未做纯 AP 化），刷机后直接访问 `http://192.168.1.1` 即可。
- 默认主机名：`AirE-<MAC 后 4 位>`，原因和取值顺序见 [HONOR FUR-602 → 默认主机名](#默认主机名-aire-mac-后-4-位)。
- Web 界面主题：`luci-theme-argon`，用上游原版外观（登录页不做定制，logo、主机名和底部版本信息照常显示，
  标签页标题也带主机名）。定制过的两版都已撤下，见 [历史沿革](#历史沿革-)。
- 固件源码：
  - [ixmu/immortalwrt](https://github.com/ixmu/immortalwrt) @ `openwrt-24.10` —— MT7981 / FUR-602
    （内核 6.6，无线走主线 mt76。它就是 immortalwrt/immortalwrt 的 fork，追上游用 rebase，
    见[历史沿革](#历史沿革-)）
  - [LiBwrt/openwrt-6.x](https://github.com/LiBwrt/openwrt-6.x) @ `25.12-nss` —— IPQ60xx
  - 上游参考：[immortalwrt](https://github.com/immortalwrt/immortalwrt)、云编译写法参考 [haiibo/OpenWrt](https://github.com/haiibo/OpenWrt)

## HONOR FUR-602 [![](https://img.shields.io/badge/-本机适配说明-FFFFFF.svg)](#honor-fur-602-)

适配的机器是 **HONOR FUR-602**（同一块板子也标为 FUR-603 / XT50 / XU50 / XC50，对应 `DEVICE_ALT0..3`）。
源码侧的适配在 [ixmu/immortalwrt](https://github.com/ixmu/immortalwrt) 的 `openwrt-24.10` 分支
（2026-12-06 从独立仓库 `ixmu/immortalwrt-24.10@main` 整体并过来的，见[历史沿革](#历史沿革-)），
本仓库只负责把它编出来。

### 硬件

| 项 | 值 | 出处 |
| :-- | :-- | :-- |
| SoC | MediaTek MT7981（Filogic 820，双核 Cortex-A53） | `mt7981b-honor-fur-602.dtsi` |
| 内存 | 256 MiB（`memory@40000000`，`reg` 长度 `0x10000000`） | 同上 |
| 存储 | 128 MiB SPI NAND（`spi-nand`，带 NMBM 坏块管理） | 同上 |
| 无线 | mt7915e（主线驱动，DBDC 2.4G + 5G），EEPROM 由 DTS nvmem cell 从 `Factory` 分区读 | `DEVICE_PACKAGES` |
| 交换 | MT7531，`port0=wan`、`port1=lan3`、`port2=lan2`、`port3=lan1`、`port6=CPU（2500base-x，2.5G）` | `&switch ports` |
| 按键 | `mesh`（gpio0，`BTN_9`/`EV_SW`）、`reset`（gpio1，`KEY_RESTART`） | `gpio-keys` |
| 指示灯 | `green:status`（gpio8）、`red:status`（gpio13），boot/failsafe/running/upgrade 走 DT 别名，无需 `01_leds` 条目 | `gpio-leds`、`aliases` |

出厂网络划分走 `board.d/02_network` 的 `ucidef_set_interfaces_lan_wan "lan1 lan2 lan3" wan`：
`wan` 是 DSA 逻辑口（对应 `&switch` 的 `port@0`），`lan` 是 `br-lan`，成员 `lan1 lan2 lan3`
（分别是 `port@3`、`port@2`、`port@1`），`lan` 静态 `192.168.1.1`，DHCP/DNS 默认开启。
24.10 走的是内核 DSA：交换机每个端口都是一个独立 netdev，**口名与 hanwckf 那套 5.4 老固件
（`swconfig` + CPU 口上的 VLAN 子接口）完全不同**，老脚本和 LuCI 里的口名都要按新写法换。

### Flash 布局：只编 144M 大分区

U-Boot 用 **hanwckf/bl-mt798x**，它靠环境变量 `mtd_layout_label` 决定设备树里的 `ubi` 卷有多大。
两个布局它都认，但本仓库从本版起**只编 expand 一套**（`CONFIG_TARGET_MULTI_PROFILE=y` 加一行
`CONFIG_TARGET_DEVICE_mediatek_filogic_DEVICE_honor_fur-602-expand=y`），两套固件本来就**互不通用**：

| `mtd_layout_label` | profile | `ubi` 卷 | `IMAGE_SIZE` | 本仓库 |
| :-- | :-- | :-- | :-- | :-- |
| `default` | `honor_fur-602` | 0x580000 起，64 MiB | `65536k` | 不编 |
| `expand(114m)` | `honor_fur-602-expand` | 0x580000 起，114 MiB | `116736k` | **只编这个** |

少编一套换来什么、代价是什么，摆在这里：固件目录和 Release 资产少一半名字，发版清理清单、
`.manifest` 校验、真机验收都只看一套，也不再出现「拿错另一套的 sysupgrade 去升级」；代价是
出厂 64M 布局的镜像不再发布，要刷回出厂分区形状就自己把 `configs/mt7981-6.6.config` 里
`# CONFIG_TARGET_DEVICE_mediatek_filogic_DEVICE_honor_fur-602=y` 那行的注号去掉重编（同一份
rootfs 再打一遍镜像，多一套 factory/sysupgrade 资产），或者一直用 factory.bin 停在 expand。

**「144M 大分区」实际可用是 114 MiB**，别按名字里的 144 去理解：同一颗 128 MiB 颗粒，
出厂分区表本身只到 `0x77A0000`（约 119.6 MiB），末尾 8 MiB 出头是 NMBM 的保留区；
expand 布局把 `Tracebak` 和 `foxfs` 并进 `ubi`：卷长 `0x7200000` = 114 MiB，卷尾落在 `0x7780000`，
比出厂分区表的末尾 `0x77A0000` 还少 128 KiB（一次 `BLOCKSIZE := 128k` 的对齐余量）。

### 分区表

两套布局共用 `mt7981b-honor-fur-602.dtsi` 里的前半段，只有 `ubi` 往后不同。出厂布局的 DTB
仍在源码树里（U-Boot 两个布局都要能起），只是本仓库不再编出它的镜像：

| 偏移 | 大小 | 标签 | 备注 |
| :-- | :-- | :-- | :-- |
| `0x0` | 1 MiB | `BL2` | 只读 |
| `0x100000` | 512 KiB | `u-boot-env` | bl-mt798x（uboot-mtk-20230718）的 `CONFIG_ENV_SIZE` 是 `0x20000`；`uboot-envtools` 写进 `/etc/config/ubootenv` 的是 `offset=0x0`、`envsize=0x20000`、`secsize=0x20000`、`numsec=1`（单副本）。老的 uboot-mtk-20220606 用的是 `0x80000`，换回那版就得同步改这一行 |
| `0x180000` | 1.875 MiB | `Factory` | 只读，EEPROM 在偏移 `0x0`（长 4 KiB），出厂 MAC 在 `0x24`（WAN）/`0x2a`（LAN） |
| `0x360000` | 128 KiB | `Trace` | |
| `0x380000` | 2 MiB | `FIP` | 只读，U-Boot 本体 |
| `0x580000` | 64 / 114 MiB | `ubi` | 随布局不同，`compatible = "linux,ubi"` |
| `0x4580000` | 128 KiB | `Tracebak` | **仅出厂 default 布局**，expand 下被 `ubi` 吃掉。本仓库不编 default 镜像，这两格只当出厂分区形状参考 |
| `0x45a0000` | 50 MiB | `foxfs` | 同上，**仅出厂 default 布局** |

### 固件产物与文件名

配置里开了 `CONFIG_IMAGEOPT=y`、`CONFIG_VERSIONOPT=y`、`CONFIG_VERSION_FILENAMES=y`、
`CONFIG_VERSION_CODE_FILENAMES=y`，
所以镜像名带版本前缀（`include/image.mk` 的 `IMG_PREFIX`）：

```
immortalwrt-24.10-snapshot-r<rev>-<sha>-mediatek-filogic-honor_fur-602-expand-squashfs-factory.bin
immortalwrt-24.10-snapshot-r<rev>-<sha>-mediatek-filogic-honor_fur-602-expand-squashfs-sysupgrade.bin
```

外加一份 `-initramfs-kernel.bin`/`-initramfs.itb`（U-Boot 里直接 `bootm` 试启用）、`.manifest`、
`sha256sums`，以及 MT7981 的两颗 BL2 `*-mt7981-ram-ddr3-bl2.bin` / `*-mt7981-ram-ddr4-bl2.bin`
（UART 救砖按内存颗粒挑一个；FUR-602 颗粒类型没实测，DDR3/DDR4 各留一份）。
configs 里 mt7986/mt7988 的五个 TF-A 变体被显式关掉，省 5 次交叉编译。
换版本后旧文件名会被发版后的清理步骤删掉，这是正常现象。不想要版本前缀就把那四行 `CONFIG_*` 从
`configs/mt7981-6.6.config` 里删掉，名字会退回 `immortalwrt-mediatek-filogic-…`。

### 刷机与升级

- 日常升级：`sysupgrade` 上 `*-expand-squashfs-sysupgrade.bin`（LuCI 或 `sysupgrade -n`），
  前提是设备当前就跑在 expand 布局上。
- **出厂布局（default）的设备首次刷本固件必须刷 `*-expand-squashfs-factory.bin`**：进 bl-mt798x
  的网页 failsafe（`http://192.168.1.1`），上传 factory.bin 并在下拉里选 expand，页面会顺手
  `fw_setenv mtd_layout_label 'expand(114m)'` 再 `saveenv`；用 sysupgrade 跨布局刷会把旧分区形状
  和新的 `ubi` 卷长搅在一起。命令行改法：
  `fw_setenv mtd_layout_label 'expand(114m)' && fw_printenv mtd_layout_label`。
- 从 hanwckf 的老固件（分区形状不同）首次升到 expand，需要 `sysupgrade -F` 跳过镜像兼容性检查。
- 设备还停在出厂 64M 布局、又不想动分区形状：本仓库不再发布 default 镜像，自己解注释重编一套即可。
- rootfs 固定是 squashfs-on-UBI，`KERNEL_IN_UBI := 1`，`ubinize` 参数 `BLOCKSIZE=128k` / `PAGESIZE=2048` / `-E 5`。

### 默认主机名 `AirE-<MAC 后 4 位>`

MAC 没法编译进镜像，所以 `scripts/immortalwrt.sh` 往源码树塞一个
`/etc/uci-defaults/99_device_hostname`，首次开机现场生成。`/etc/init.d/boot` 会先跑
`config_generate`（board.d 在这一步写 `/etc/config/network`）再按文件名顺序 source 这些脚本，
**返回 0 就把它删掉**，因此只生效一次，之后自行改名不会被覆盖。

后缀取 **WAN 侧**那颗出厂 MAC，不取 LAN 侧：

- 这块板 u-boot 环境里的 `ethaddr` 是它自己摇出来的（真机 `2a:36:af:60:48:a9`，本地管理位为 1），
  内核因此拿不到出厂 MAC，只好给交换机 CPU 口 `eth0` 再摇一个
  （`dmesg: generated random MAC address …`）—— `eth0` 的 MAC **每次开机都不同**。
  上一版按「物理 LAN 口」取的就是它，结果后缀跟着重启一起变（真机一度叫 `Air-1784`）。
- 出厂 MAC 就躺在 `Factory` 分区里：WAN 侧 `Factory@0x24` = `08:84:fb:0e:2a:a4`（后缀即 `2AA4`），
  LAN 侧 `Factory@0x2a` = `08:84:fb:0e:2a:a3`，两者都是烧死的、稳定且每台独有，取 WAN 侧顺带
  绕开了随机 MAC 这个坑；机身铭牌和网管台账上登记的也是 WAN 侧 MAC。
- 但要说明：`board.d/02_network` 的 `mediatek_setup_macs()` 里**并没有 fur-602 分支**
  （那个 case 只覆盖 acer/h3c/qihoo/xiaomi 等几家），DTS 的交换端口也没写 MAC 的 nvmem cell
  （整机只有 `label-mac-device = &gmac0;`），所以 fur-602 首次开机时 `network.@device` 里
  压根没有 `macaddr` 可抄。上面取值顺序的第 1、2 级在这块板上必然落空，**实际生效的是第 3 级**
  —— 直接 `mtd_get_mac_binary Factory 0x24`。前两级留着，是为了兼容哪天 DTS 补上 nvmem cell、
  或者用户自己给 `wan` 段写了 `macaddr` 的情况。

取值顺序（可信度从高到低，前一级落空才走下一级）：

1. `network.wan` 解析到的接口（桥会展开成端口）上那条 `macaddr`；
2. 不属于 LAN 侧的那条 `macaddr`（用户把 `wan` 段删成纯桥时走这条）；
3. 直接读 `Factory@0x24`（`mtd_get_mac_binary`，连 `@device` 段都被删过时）；
4. LAN 侧 `macaddr`（稳定、仍每台独有，只是后缀和 WAN 口对不上）；
5. sysfs 里的物理口 MAC（WAN 侧优先）。

凡是**本地管理位为 1** 的 MAC（内核摇出来的那种：第一字节的 `0x02` 位被置上，也就是第二个十六进制
字符落在 `2/3/6/7/a/b/e/f`）一律只当最后兜底，否则主机名会跟着每次重启一起变。

改名规则：只有当前值属于下面这批「出厂默认形状」时才会被动 —— 空值、`ImmortalWrt`、`OpenWrt`、`openwrt`、
`AP-<本机后缀>`（第一代前缀，且只认后缀对得上的那一个）、`Air-<四位十六进制>`（第二代前缀，上一批镜像用
随机的 `eth0` 算过后缀，必须允许覆盖）、以及 `AirE-<四位十六进制>`（当前前缀，覆盖它是为了在取值口径变化后
重新对齐铭牌）。形状对不上的一律视为用户自己起的名字，不动。全部落空时脚本返回非 0，
uci-defaults 文件被留下，下次开机再试。

### 真机验收与取证（tests/fur602）

编译通过不等于刷进去能跑。`tests/fur602/` 是一整套跑在编译机上、通过 ssh 操作设备的验收工装，
设备端什么都不用装，细节见 [tests/fur602/README.md](tests/fur602/README.md)。一分钟流程：

```bash
cd tests/fur602
./50-fetch-firmware.sh --assets        # 从 Release 取本次产物（带 sha256 强制校验）
./00-access.sh --lan-side --test      # 认设备（OUI 08:84:fb）+ 打通 ssh
./20-evidence.sh --label 刷前          # 老固件先留一份底；u-boot env 也要备份
# ……刷机……
./10-bringup-check.sh --expect default # 12 组、110 余条判据，FAIL 数即退出码
./20-evidence.sh --label 刷后          # 42 项原始证据，脱敏后打 tar
./30-reboot-matrix.sh 3                # 反复重启查 MAC/主机名漂移、uci-defaults 残留
./90-selftest.sh                       # 不上真机也能跑：假根 + 命令桩自测这套脚本本身
```

- 刷机口接 WAN 还是 LAN 都行，但 24.10 的 firewall4 在 wan 区 `input` 默认 REJECT，
  **dropbear 只听 lan 侧**，直连 WAN 口 ssh 不进去（详见工装 README §0）。
- 本固件只有 expand 一套镜像，日常用 `--expect expand`；设备还停在出厂布局时先用
  `--expect default` 取证（工装按设备现状判，两套数都留着）。`40-layout-switch.sh` 负责切布局
  和 env 备份/恢复（u-boot env 只有 1 个副本，写坏了没得回退）。
- 刷完必然看到的 4 条行为变化（443 不听、`br-lan` 的 MAC 每次开机漂移、口名换 DSA、
  `mtd_layout_label` 出厂未设即 default）列在工装 README §6，不是 bug。

### 中文与运维组件

- 中文支持：`default-settings-chn` + `zoneinfo-asia`/`zoneinfo-core` + `CONFIG_LUCI_LANG_zh_Hans=y`
  （`luci-i18n-base-zh-cn`）。时区数据和翻译包平时是目标默认顺手带的，一旦哪天默认值变了，
  界面会静默变回英文、编译不报错，所以它们被写进 `RELEASE_CHECK_PACKAGES` 点名看守。
- NAND / 布局运维底子：`uboot-envtools`（切布局要写 env）、`ubi-utils`（扩容要 `resize`）、
  `nand-utils` + `kmod-mtd-rw`（failsafe 下要能写 mtd）、`fitblk`（itb 找 UBI 卷）。
- VPN：`openconnect` + `vpnc-scripts`、`wireguard-tools` + `kmod-wireguard` 及对应 LuCI proto。
- `px5g-standalone`：uhttpd 自签证书，缺了首次开 HTTPS 会失败。

### 已知限制

- **有线 MAC 仍未固化**：DTS 里只有 `label-mac-device = &gmac0;`，没有 `mac-address`/`mac-base`
  的 nvmem cell，`eth0` 的 MAC 每次开机随机。彻底修法是给 dtsi 的 `gmac0` 加出厂 MAC 的 nvmem
  引用，但会影响所有走同一 dtsi 的机型，目前先靠主机名脚本的取值顺序绕开。
- 主机名后缀依赖 `Factory@0x24` 里的 MAC 与实际接线一致；换过 WAN 口或改过 `@device.macaddr`
  的设备，后缀可能对不上铭牌。

## CI 构建说明 [![](https://img.shields.io/badge/-工作流参数-FFFFFF.svg)](#ci-构建说明-)

### 工作流一览

| 工作流 | 触发 | 源码 / 分支 | 配置文件 | 定制脚本 | Release Tag |
| :-- | :-- | :-- | :-- | :-- | :-- |
| `Immortalwrt-MT7981-6.6.yml` | 每天 03:00（Asia/Shanghai）、push、手动 | `ixmu/immortalwrt` @ `openwrt-24.10` | `configs/mt7981-6.6.config` | `scripts/immortalwrt.sh` | `Immortalwrt-MT7981-6.6`（与工作流同名；曾用名 `Immortalwrt-MT7981-5.4`，见[历史沿革](#历史沿革-)） |
| `LiBwrt-IPQ60XX-6.12.yml` | 每天 03:00（Asia/Shanghai）、手动 | `LiBwrt/openwrt-6.x` @ `25.12-nss` | `configs/ipq60xx-6.12.config` | `scripts/libwrt.sh` | `LiBwrt-IPQ60XX-6.12` |

两条工作流都带一个 `repo_branch` 输入：在 **Run workflow** 里填分支名就能临时换源码分支验证，
不用为了试一个分支改文件（定时与 push 触发时输入为空，取 `env.REPO_BRANCH`）。

### 可调开关

- `CACHE_TOOLCHAIN`：是否用 `HiGarfield/cachewrtbuild` 缓存 toolchain（本仓库 MT7981 传 `ccache: false`，
  只缓存工具链）。缓存 key 只由 `REPO_BRANCH` + 机型决定，**不含 `.config`**，改配置不会让缓存失效；
  反过来，换分支（含 `repo_branch` 输入）必然全量重建，MT7981 实测多花约 70 分钟。
- `UPLOAD_BIN_DIR` / `FIRMWARE_RELEASE`：产物传 Artifact 还是直接发 Release。
- `CONFIG_CHECK`：`make defconfig` 之后逐项核对 `CONFIG_FILE` 里请求的 `=y`/`=m` 是否仍然生效，分两类结果：
  - **未生效**：请求过、defconfig 后连 `=y`/`=m` 都没有（上游改名、删包或依赖不满足）。
    `strict`（默认）下立刻失败，避免白等几小时后才发现插件没编进去；`warn` 只报告；`off` 跳过。
  - **改值**：开关还在，只是 `=y` 和 `=m` 互换（被别的选项 `select` 成内置，或依赖被拆成模块）。
    只写进 Job Summary，不会让构建失败。
  - 上游改名/删包导致 nightly 突然变红时，先按 Summary 的清单清理 config，再考虑临时用 `warn`。
- `RELEASE_CHECK_PACKAGES`：编译完再拿镜像自带的 `.manifest`（`bin/targets/<target>/<subtarget>/*.manifest`）
  复核关键组件是否真的**装进了固件**。`.config` 里的 `=y` 只能证明「被选中」，证明不了「装进了镜像」——
  被别的包 select 走、只进了另一个 profile 的 rootfs、依赖被拆成 `=m`，都会让它悄悄消失。
  - 条目可以写成 `pkg`（只要求出现在清单里），也可以写成 `pkg=版本`（额外要求版本**不低于**它，
    按 `sort -V` 比较）。多 profile（default + expand）下命中任意一份 `.manifest` 就算通过。
  - 版本下限要照抄 manifest 里的写法 `<PKG_VERSION>-<PKG_RELEASE>`，**不带 `r` 前缀**：ipk 版本号本来就是
    `7.6.7.3-3` 这种形式（`base-files - 1-r0-<rev>` 里的 `r` 来自 revision 字符串本身，不是通用规则）。
  - 版本号取自哪里要先看清再抬：普通包是 `<PKG_VERSION>-<PKG_RELEASE>`；没写 `PKG_VERSION` 的包
    （`wifi-profile`/`wifi-dats` 这种）版本就等于 `PKG_RELEASE`；LuCI 包相反，版本由 `luci.mk` 从
    `PKG_VERSION`/`PKG_MIRROR_VERSION` 拼，抬 `PKG_RELEASE` 不改版本号。
  - 下限是「不低于」，只在带新行为或新修复时才抬；纯注释/文档改动不必抬。
  - MT7981 当前名单（本 fork 是 24.10 + 主线 mt76，hanwckf 时代的 `mtk-wappd`/`mtk-bndstrg`/
    `mtwifi-cfg`/`wifi-dats` 在本仓库根本不存在，连同 `7.6.7.3-2`、`1-7` 那些下限一起作废）：
    `kmod-mt7915e mt7981-wo-firmware wpad-openssl`、
    `uboot-envtools ubi-utils nand-utils kmod-mtd-rw fitblk`、
    `firewall4 nftables-json`、
    `openconnect vpnc-scripts kmod-wireguard wireguard-tools luci-proto-openconnect luci-proto-wireguard`、
    `px5g-standalone`、`default-settings-chn zoneinfo-asia luci-i18n-base-zh-cn`。

### 固定行为

- 每个工作流带 `concurrency` 排队，`timeout-minutes: 360`，`permissions: contents: write`（发 Release 用）。
- `Organize Files` 会校验 `sha256sums`、软件包目录和镜像是否真的存在（`ipk`/`apk` 两种后缀都收，
  切换源码分支后不用改工作流）。run 页面的 **Job Summary** 依次列出：产物清单（文件名 + 大小）、
  配置改值/未生效明细、固件包校验结果。
- MT7981 的 push 触发带 `paths` 过滤：只有工作流本身、`configs/mt7981-6.6.config`、
  `scripts/immortalwrt.sh` 变动才会重新编译，改文档不会白烧一次构建。
  `scripts/prune-release-assets.sh` 故意不列：它只影响发版最后一步的清理，不影响镜像内容。
- 机型靠 config 里的 `CONFIG_TARGET_BOARD` / `CONFIG_TARGET_SUBTARGET` 两行识别（工作流用它们拼缓存 key
  和产物目录名），这两行在任何一份 `.config` 里都自带，缺了构建会直接失败并提示。
- 编哪几个 profile 由 `CONFIG_TARGET_MULTI_PROFILE=y` 加一行
  `CONFIG_TARGET_DEVICE_mediatek_filogic_DEVICE_honor_fur-602-expand=y` 决定；出厂 default 布局的那一行以
  注释形式留在原地，想两套一起出就解注释。完整 dump 里还有一整块旧式单 profile 符号的镜像
  `# CONFIG_TARGET_mediatek_filogic_DEVICE_<机型> is not set`（每台机器都有一条，在 `MULTI_PROFILE=y`
  下全是死符号，也不参与配置校验），本文件连它一起删了，按机型名搜 config 时先命中的是真正的 `=y` 行。
- `configs/mt7981-6.6.config` 是**意图种子而不是 defconfig dump**（文件头写明依据与回填方法）：
  上一版 6947 行（901 条赋值 + 6046 条 `is not set`），这一版只剩 319 条赋值 + 26 条刻意保留的
  负向行。删掉的 6601 行逐条对过源码里的默认值定义（`Config-kernel.in`/`Config-build.in`/
  `Config-images.in`、busybox `Config-defaults.in`、hostapd/gnutls/openconnect/fstools/openssl/
  wolfssl/dropbear 的 `Config.in`），构建结果应当不变。好处是上游改默认值不会被这里钉死、
  `CONFIG_CHECK: strict` 不再被 `CONFIG_DEFAULT_*` 那 46 条抄写绊倒，冷启动时也少抄几千行。
  busybox 的 applet 开关（316 条 `BUSYBOX_DEFAULT_*`）同属「源码默认就开」那一批，一起删了；
  `tests/fur602/90-selftest.sh` 造假根时要的那份「固件里真有哪些命令」清单因此挪到
  `tests/fur602/busybox-applets.txt`（同口径快照，文件头带重生成配方）。
- `ncipollo/release-action` 的 `replacesArtifacts` 默认 `true`：同 tag 反复发版时同名资产会被替换。
  但 `removeArtifacts` 默认 `false`，**本次没再产出的资产会永远留在同一个 Release 里**（换过机型留下的
  `360-t7` 之类就是这么堆出来的），所以最后一步用 `scripts/prune-release-assets.sh` 拿本次固件目录当清单，
  删掉不在清单里的历史文件。它的语义：keep 清单来自本次产物，后缀白名单是
  `bin img itb trx elf ubi ubifs kernel rootfs manifest buildinfo sha256sum(s) ipk apk tar.gz tar.xz tgz`；
  keep 为空或一个都不命中时**一个都不删**，且永远 `exit 0`（清理失败不判红）。
  这也是没有直接用 `removeArtifacts: true` 的理由——那会把本次没上传成功的东西一起删掉。
- Release 正文里的内核版本取自 `.manifest` 的 `kernel` 行，只保留数字段
  （`ipk` 是 `6.6.xx-1-<hash>`、`apk` 是 `6.12.118~<hash>-r1`，都截成 `6.6.xx` / `6.12.118`）。

## 历史沿革 [![](https://img.shields.io/badge/-历史沿革-FFFFFF.svg)](#历史沿革-)

- **无线驱动栈**：MT7981 这一支最早跑在 [hanwckf/immortalwrt-mt798x](https://github.com/hanwckf/immortalwrt-mt798x)
  的 `openwrt-21.02` 上，用闭源的 `mtk-wappd`/`mtk-bndstrg`/`mtwifi-cfg`/`wifi-dats` 一整套（802.11k/v/r + IAPP
  已经合在里面），配套还做过纯 AP 化、PPE 硬件 NAT 的 `hnat` 开关、硬件 HQoS、Turbo ACC 的取舍、
  出厂信道 6/HE20 + 149/HE80 等调整。现在换到 ImmortalWrt 24.10 + **主线 mt76（`kmod-mt7915e`）**，
  EEPROM 改由 DTS nvmem cell 从 `Factory` 读，那一整套闭源包和它们的历史结论一起作废，只留下仍然成立的部分：
  bl-mt798x 的双布局、`Factory` 分区的 MAC 偏移、`eth0` 随机 MAC 这个坑。
- **纯 AP 化 / IPv6 ULA / sqm / turboacc / argon 登录页** 这些首次开机定制，在 `16346b2` 那次精简
  `scripts/immortalwrt.sh` 时被整体摘掉（当时是为了切到主线 mt76 后先保住编译能过），脚本只剩一个空文件。
  本版只把「默认主机名」这一项接了回来。想取回其余几项：
  `git show 16346b2^:scripts/immortalwrt.sh`（658 行，含 owut `sysupgrade.conf`、`99_clear_ula_prefix`、
  `99_drop_sqm_config`、`99_drop_turboacc_config`、`99_net_ap_mode` 和 argon 登录页调用）。
  那些块都带真机实测过的注释，直接粘回来仍能用，但要重新过一遍编译和刷机验证。
  argon 登录页的定制前后有过两版，这一版起都不再打进固件：华为风格那版（`scripts/argon-huawei-login.sh`
  / `.css`）连布局一起改（左品牌栏右卡片、输入框换样式），上游 argon 一改登录页就有风险；换成只藏不切的
  窄版（`scripts/argon-login-clean.{sh,css}`：logo、主机名和底部版本页脚 `display:none`，浏览器标题换成
  固定文案）之后仍然觉得不值当——为了少显示几行字去改上游模板的 `<head>` 与 `<title>`，主题一升级就得再
  对一遍锚点。登录页回到 argon 原版外观：logo、主机名、`Powered by LuCI` + 版本号的页脚都会显示，
  标签页标题也照旧是「主机名 - 登录 - LuCI」。想取回：
  `git show 92f2ac8:scripts/argon-huawei-login.sh`（华为版）、`git show 09ccd00:scripts/argon-login-clean.sh`（窄版）。
- **只编 144M 大分区（expand）一套镜像，`configs/mt7981-6.6.config` 同时从完整 defconfig dump
  精简成「意图种子」**。default 布局的 profile 从 config 里去掉（注释行留在原地，解注释即回），
  出厂 64M 那套镜像从此不在 Release 里出现；换布局本来就要重刷 factory.bin，U-Boot 两个布局都还认，
  少编一套只是少一半镜像产物，不影响救砖与回退路径。config 侧删的是同一轮构建里可以证明「kconfig
  会算出同一个值」的行：6025 条 `# …… is not set`、46 条 `CONFIG_DEFAULT_*`（filogic/target.mk 的
  DEFAULT_PACKAGES 抄写）、target.mk/工具链派生符号、349 条源码默认就开的 `BUSYBOX_DEFAULT_*`
  （316）与 `OPENSSL_WITH_*`/`WOLFSSL_HAS_*`/`DROPBEAR_*` 包子选项、16 条父包没选中的死符号；
  901 条赋值 + 6046 条负向 → 319 + 26。理由有三条：
  `CONFIG_CHECK: strict` 会被 `CONFIG_DEFAULT_*` 那批抄写绊倒；把包子选项钉死会让上游的版本升级
  悄悄改不掉；几千行 dump 让真正的定制点看不见。ATF 只留 MT7981 的两颗 BL2，mt7986/mt7988 的五个
  变体显式写成 `is not set`（它们的 Makefile 里有 `DEFAULT := TARGET_mediatek_filogic`，光删 `=y`
  会被默认值拉回来），一次构建少 5 遍 TF-A 交叉编译。删掉的 applet 开关让 `90-selftest.sh` 的假设备根
  失去命令清单，同一笔改动里把清单落成 `tests/fur602/busybox-applets.txt` 快照，并在种子里显式
  钉住 `# CONFIG_BUSYBOX_CUSTOM is not set`（它一旦被点着，快照和「设备端有没有这条命令」的判据都会失真）。
  回归判据：新 `.manifest` 与上一轮只差 profile 少一套，包列表逐字不变。

- **默认主机名前缀换成了 `AirE-`**（`AP-` → `Air-` → `AirE-`，第三代：`Air-` 是随华为界面那套定制一起
  取得的名，定制废弃后前缀也换个形状）。
  注入的 uci-defaults 认这三代自家形状：刷机或保配置升级时，空值/出厂名、`AP-<本机后缀>`、
  `Air-<四位十六进制>`、`AirE-<四位十六进制>` 都会被改写成 `AirE-<本机后缀>`；形状对不上的一律当用户
  自命名处理，不动。注入文件名本身早在换成 `99_device_hostname` 时就不再绑定前缀，因此这次不用改文件名，
  脚本里那条 `rm -f /etc/uci-defaults/99_ap_hostname` 也照旧留着。
- **Release tag 已从 `Immortalwrt-MT7981-5.4` 改名为 `Immortalwrt-MT7981-6.6`**。老名字诞生于源码还在
  5.4 内核的时期，内核升到 6.6 后一直没改，名不符实。改名的代价说清楚：发版落到新 tag 页，
  `Immortalwrt-MT7981-5.4` 上已有的历史 asset 不会自动搬走，也不再被这条工作流更新
  （`Prune Stale Release Assets` 只清同一个 tag 上的残留），本页的下载链接在改名后**第一次成功构建之前**
  会指向一个还不存在的 tag。确认不需要那段历史后，可以在
  [Releases](https://github.com/ixmu/openwrt-ci/releases) 上手动删掉旧 tag 的 Release。
- **固件源码从 `ixmu/immortalwrt-24.10@main` 迁到 `ixmu/immortalwrt@openwrt-24.10`**（2026-12-06）。
  原仓库是独立仓库（不是 fork），靠自带的 `.github/workflows/sync-upstream.yml` 每天把上游
  `openwrt-24.10` merge 进来；新仓库本身就是 ImmortalWrt 的 fork，那 75 行 workflow 一并删掉。
  追上游用 rebase，**不要点页面上的 "Sync fork"**：这条分支同时是上游 PR 的 head 分支，而那个
  按钮只会做 merge，同步一次就往 PR 里灌一笔与 FUR-602 无关的 merge commit。
  ```bash
  git fetch upstream openwrt-24.10
  git rebase upstream/openwrt-24.10        # 上游已有自家改动时会自动丢掉那几笔
  git push --force-with-lease origin openwrt-24.10
  ```
  要在页面上看到「落后多少」，先确认 fork 的**默认分支**已设成 `openwrt-24.10`
  （Settings → Branches），否则比较的是 `master`。
  连带影响两条：`SOURCE_REPO` 和 `REPO_BRANCH` 都进了工具链缓存的 mixkey，迁移后的第一次构建
  会冷启动重编工具链；`SOURCE_REPO` 又是 artifact zip 的名字前缀，于是
  `immortalwrt-24.10-firmware-*` 变成 `immortalwrt-firmware-*`。镜像文件名不受影响（来自
  `CONFIG_VERSION_DIST` + `VERSION_NUMBER`，仍是 `immortalwrt-24.10-snapshot-mediatek-filogic-*`），
  上文[固件产物与文件名](#固件产物与文件名)那串名字照旧。同一批 FUR-602 改动以 3 笔签名提交
  发往上游：<https://github.com/immortalwrt/immortalwrt/pull/2542>，head 就是本仓库编译的这条
  `openwrt-24.10`。先前从临时分支 `codex/fur602-mt7981` 发的
  [#2541](https://github.com/immortalwrt/immortalwrt/pull/2541) 与它逐字节相同（两个分支的 tree
  都是 `93fc5669aa`），已关闭并删掉那条分支——不另养一份没人编译的副本。
- `scripts/ap-lag-probe.sh` 是当时排查「下挂设备连内网其它机器掉线」留下的只读取证脚本
  （七个物理口 MIB 增量、PPE 表项、无线 assoc/deauth 计数、ping 网关，十几秒跑完）。
  现在没有东西调用它，还能手工用：
  `wget -qO- https://raw.githubusercontent.com/ixmu/openwrt-ci/main/scripts/ap-lag-probe.sh | sh`。

## 固件下载 [![](https://img.shields.io/badge/-编译状态及下载链接-FFFFFF.svg)](#固件下载-)

点击下表中 [![](https://img.shields.io/badge/下载-链接-blueviolet.svg?style=flat&logo=hack-the-box)](https://github.com/ixmu/openwrt-ci/releases) 即可跳转到该设备固件下载页面

| 平台+设备名称 | 固件编译状态 | 配置文件 | 固件下载 |
| :-------------: | :-------------: | :-------------: | :-------------: |
| [![](https://img.shields.io/badge/Immortalwrt-MT7981-32C955.svg?logo=openwrt)](https://github.com/ixmu/openwrt-ci/blob/main/.github/workflows/Immortalwrt-MT7981-6.6.yml) | [![Immortalwrt-MT7981-6.6](https://github.com/ixmu/openwrt-ci/actions/workflows/Immortalwrt-MT7981-6.6.yml/badge.svg)](https://github.com/ixmu/openwrt-ci/actions/workflows/Immortalwrt-MT7981-6.6.yml) | [![](https://img.shields.io/badge/编译-配置-orange.svg?logo=apache-spark)](https://github.com/ixmu/openwrt-ci/blob/main/configs/mt7981-6.6.config) | [![](https://img.shields.io/badge/下载-链接-blueviolet.svg?logo=hack-the-box)](https://github.com/ixmu/openwrt-ci/releases/tag/Immortalwrt-MT7981-6.6) |
| [![](https://img.shields.io/badge/Libwrt-IPQ6000-32C955.svg?logo=openwrt)](https://github.com/ixmu/openwrt-ci/blob/main/.github/workflows/LiBwrt-IPQ60XX-6.12.yml) | [![LiBwrt-IPQ60XX-6.12](https://github.com/ixmu/openwrt-ci/actions/workflows/LiBwrt-IPQ60XX-6.12.yml/badge.svg)](https://github.com/ixmu/openwrt-ci/actions/workflows/LiBwrt-IPQ60XX-6.12.yml) | [![](https://img.shields.io/badge/编译-配置-orange.svg?logo=apache-spark)](https://github.com/ixmu/openwrt-ci/blob/main/configs/ipq60xx-6.12.config) | [![](https://img.shields.io/badge/下载-链接-blueviolet.svg?logo=hack-the-box)](https://github.com/ixmu/openwrt-ci/releases/tag/LiBwrt-IPQ60XX-6.12) |

## 定制固件 [![](https://img.shields.io/badge/-项目基本编译教程-FFFFFF.svg)](#定制固件-)

1. 首先要登录 GitHub 账号，然后 Fork 此项目到你自己的 GitHub 仓库
2. 修改 `configs` 目录里对应文件添加或删除插件，或者上传自己的 `xx.config` 配置文件。
   两份 config 都接受精简写法（只写与默认值不同的行），所以可以直接拿自己 `make menuconfig`
   之后的 `./scripts/diffconfig.sh` 输出整份替换（替换后确认 `CONFIG_TARGET_BOARD`/`CONFIG_TARGET_SUBTARGET`
   还在）。MT7981 那份就是精简种子，文件头列了它删了哪几类行、以及回填时要手工补回的 26 条负向行
3. 插件对应名称及功能请参考恩山网友帖子：[Applications 添加插件应用说明](https://www.right.com.cn/forum/thread-3682029-1-1.html)
4. 如需修改默认 IP、添加首次开机脚本等，加到 `scripts/immortalwrt.sh` 这类 diy 脚本里。
   它们只改源码树里的文件、不碰 `.config`，而且是在 **`make defconfig` 之前**跑的；
   脚本只能在 OpenWrt 源码根执行 —— 它带一道「找不到 `package/base-files/files` 就退出」的守卫，
   在 CI 仓库根目录手跑会直接报错，而不是静默造出一堆空目录
5. 添加或修改 `.github/workflows/` 下的 `xx.yml`，最后点击 `Actions` 运行要编译的 workflow 即可开始编译
6. 编译大概需要 2-5 小时，编译完成后在仓库主页 [Releases](https://github.com/ixmu/openwrt-ci/releases) 对应 Tag 标签内下载固件

如果你觉得修改 config 文件麻烦，那么你可以点击此处尝试本地提取 https://github.com/immortalwrt/immortalwrt

**如果看不懂编译界面可以参考 YouTube 视频：[软路由固件 OpenWrt 编译界面设置](https://www.youtube.com/watch?v=jEE_J6-4E3Y&list=WL&index=7)**

<a href="#readme">
<img src="https://img.shields.io/badge/-返回顶部-FFFFFF.svg" title="返回顶部" align="right"/>
</a>
