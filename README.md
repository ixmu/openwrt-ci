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
- Web 服务：MT7981 与 LiBwrt IPQ60XX 都用 `nginx-mod-luci` 提供 nginx + uwsgi + ubus 的 LuCI 接入；主题为 `luci-theme-argon`，用上游原版外观，登录页不做定制。
- 固件源码：
  - [ixmu/immortalwrt](https://github.com/ixmu/immortalwrt) @ `master` —— MT7981 / FUR-602
    （内核 6.18，无线走主线 mt76，追上游用 rebase，见[历史沿革](#历史沿革-)）
  - [LiBwrt/openwrt-6.x](https://github.com/LiBwrt/openwrt-6.x) @ `25.12-nss` —— IPQ60xx
  - 上游参考：[immortalwrt](https://github.com/immortalwrt/immortalwrt)、云编译写法参考 [haiibo/OpenWrt](https://github.com/haiibo/OpenWrt)

## NETGEAR R6800（MT7621）

- 使用 `ixmu/immortalwrt` 的 `master` 分支和 6.18 内核，目标为 `ramips/mt7621`。
- 配置文件：[`configs/mt7621-6.18-r6800.config`](configs/mt7621-6.18-r6800.config)；工作流：[`Immortalwrt-MT7621-6.18-R6800.yml`](.github/workflows/Immortalwrt-MT7621-6.18-R6800.yml)。
- 编译设备：`netgear_r6800`，固件空间为 40960 KiB；刷机前请核对 factory/sysupgrade 镜像与当前分区布局。
- WebUI 使用 `nginx`、`nginx-ssl` 和 `nginx-mod-luci`，明确关闭 `uhttpd`；中文初始化保留 `default-settings-chn`。
- MT7621 的内置无线和 MT7615 无线固件、USB3 及 USB LED 触发器按设备定义纳入配置。插件集合参考 FUR-602，但未复制 MT7981 专属组件。

## HONOR FUR-602 [![](https://img.shields.io/badge/-本机适配说明-FFFFFF.svg)](#honor-fur-602-)

适配的机器是 **HONOR FUR-602**（同一块板子也标为 FUR-603 / XT50 / XU50 / XC50，对应 `DEVICE_ALT0..3`）。
源码侧的适配在 [ixmu/immortalwrt](https://github.com/ixmu/immortalwrt) 的 `master` 分支，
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
**口名与 hanwckf 那套 5.4 老固件（`swconfig` + VLAN 子接口）完全不同**，老脚本和 LuCI 里的
口名都要按新写法换。

### Flash 布局：只编 144M 大分区

U-Boot 用 **hanwckf/bl-mt798x**，它靠环境变量 `mtd_layout_label` 决定设备树里的 `ubi` 卷有多大。
两个布局它都认，但本仓库从本版起**只编 expand 一套**（`CONFIG_TARGET_MULTI_PROFILE=y` 加一行
`CONFIG_TARGET_DEVICE_mediatek_filogic_DEVICE_honor_fur-602-expand=y`），两套固件**互不通用**：

| `mtd_layout_label` | profile | `ubi` 卷 | `IMAGE_SIZE` | 本仓库 |
| :-- | :-- | :-- | :-- | :-- |
| `default` | `honor_fur-602` | 0x580000 起，64 MiB | `65536k` | 不编 |
| `expand(114m)` | `honor_fur-602-expand` | 0x580000 起，114 MiB | `116736k` | **只编这个** |

代价：出厂 64M 布局的镜像不再发布，发版清理、`.manifest` 校验、真机验收都只看一套；
要刷回出厂分区形状就自己把 `configs/mt7981-6.18.config` 里
`# CONFIG_TARGET_DEVICE_mediatek_filogic_DEVICE_honor_fur-602=y` 那行的注号去掉重编。

**「144M 大分区」实际可用是 114 MiB**，别按名字里的 144 去理解：出厂分区表本身只到
`0x77A0000`，末尾 8 MiB 出头是 NMBM 保留区；expand 布局把 `Tracebak` 和 `foxfs` 并进 `ubi`，
卷长 `0x7200000` = 114 MiB。

### 分区表

两套布局共用 `mt7981b-honor-fur-602.dtsi` 里的前半段，只有 `ubi` 往后不同。

| 偏移 | 大小 | 标签 | 备注 |
| :-- | :-- | :-- | :-- |
| `0x0` | 1 MiB | `BL2` | 只读 |
| `0x100000` | 512 KiB | `u-boot-env` | bl-mt798x（uboot-mtk-20230718）的 `CONFIG_ENV_SIZE` 是 `0x20000`，`uboot-envtools` 配的是单副本（`numsec=1`）；换回 uboot-mtk-20220606（`0x80000`）要同步改这一行 |
| `0x180000` | 1.875 MiB | `Factory` | 只读，EEPROM 在偏移 `0x0`（长 4 KiB），出厂 MAC 在 `0x24`（WAN）/`0x2a`（LAN） |
| `0x360000` | 128 KiB | `Trace` | |
| `0x380000` | 2 MiB | `FIP` | 只读，U-Boot 本体 |
| `0x580000` | 64 / 114 MiB | `ubi` | 随布局不同，`compatible = "linux,ubi"` |
| `0x4580000` | 128 KiB | `Tracebak` | **仅出厂 default 布局**，expand 下被 `ubi` 吃掉。本仓库不编 default 镜像，这两格只当出厂分区形状参考 |
| `0x45a0000` | 50 MiB | `foxfs` | 同上，**仅出厂 default 布局** |

### 固件产物与文件名

配置里开了 `CONFIG_IMAGEOPT=y`、`CONFIG_VERSIONOPT=y`、`CONFIG_VERSION_FILENAMES=y`、
`CONFIG_VERSION_CODE_FILENAMES=y`，所以镜像名带版本前缀（`include/image.mk` 的 `IMG_PREFIX`）：

```
immortalwrt-snapshot-r<rev>-<sha>-mediatek-filogic-honor_fur-602-expand-squashfs-factory.bin
immortalwrt-snapshot-r<rev>-<sha>-mediatek-filogic-honor_fur-602-expand-squashfs-sysupgrade.bin
```

外加一份 `-expand-initramfs-kernel.bin`（U-Boot 里直接 `bootm` 试启用；本机型不产 `.itb`）、
`.manifest`、`sha256sums`、`build.config`/`config.buildinfo`/`profiles.json`/`Packages.tar.gz`，
以及 MT7981 的两颗 BL2 `mt7981-ram-ddr3-bl2.bin` / `mt7981-ram-ddr4-bl2.bin`（这两个不带版本
前缀；UART 救砖按内存颗粒挑一个，FUR-602 颗粒类型没实测，DDR3/DDR4 各留一份）。
configs 里 mt7986/mt7988 的五个 TF-A 变体被显式关掉，省 5 次交叉编译。
换版本后旧文件名会被发版后的清理步骤删掉，这是正常现象。不想要版本前缀就把那四行 `CONFIG_*` 从
`configs/mt7981-6.18.config` 里删掉，名字会退回 `immortalwrt-mediatek-filogic-…`。

### 刷机与升级

- 日常升级：`sysupgrade` 上 `*-expand-squashfs-sysupgrade.bin`（LuCI 或 `sysupgrade -n`），
  前提是设备当前就跑在 expand 布局上。
- **出厂布局（default）的设备首次刷本固件必须刷 `*-expand-squashfs-factory.bin`**：进 bl-mt798x
  的网页 failsafe（`http://192.168.1.1`），上传 factory.bin 并在下拉里选 expand（页面会顺手
  `fw_setenv mtd_layout_label 'expand(114m)'` 再 `saveenv`）；跨布局刷 sysupgrade 会把旧分区形状
  和新的 `ubi` 卷长搅在一起。命令行改法：
  `fw_setenv mtd_layout_label 'expand(114m)' && fw_printenv mtd_layout_label`。
- 从 hanwckf 的老固件（分区形状不同）首次升到 expand，需要 `sysupgrade -F` 跳过镜像兼容性检查。
- 设备还停在出厂 64M 布局、又不想动分区形状：本仓库不再发布 default 镜像，自己解注释重编一套即可。
- rootfs 固定是 squashfs-on-UBI，`KERNEL_IN_UBI := 1`，`ubinize` 参数 `BLOCKSIZE=128k` / `PAGESIZE=2048` / `-E 5`。

### 默认主机名 `AirE-<MAC 后 4 位>`

MAC 没法编译进镜像，所以 `scripts/immortalwrt.sh` 往源码树塞一个
`/etc/uci-defaults/99_device_hostname`，首次开机现场生成。`/etc/init.d/boot` 会先跑
`config_generate` 再按文件名顺序 source 这些脚本，**返回 0 就把它删掉**，因此只生效一次，
之后自行改名不会被覆盖。

后缀取 **WAN 侧**那颗出厂 MAC（`Factory@0x24`），不取 LAN 侧：这块板 u-boot 环境里的 `ethaddr`
是它自己摇出来的（真机 `2a:36:af:60:48:a9`，本地管理位为 1），内核因此拿不到出厂 MAC，只好给
交换机 CPU 口 `eth0` 再摇一个 —— `eth0` 的 MAC **每次开机都不同**，按物理 LAN 口取后缀就会跟着
重启一起变（真机一度叫 `Air-1784`）。出厂 MAC 就躺在 `Factory` 分区里：WAN 侧 `@0x24`
= `08:84:fb:0e:2a:a4`（后缀即 `2AA4`）、LAN 侧 `@0x2a` = `08:84:fb:0e:2a:a3`，都烧死且每台独有，
机身铭牌和网管台账登记的也是 WAN 侧那颗。

要留意：`board.d/02_network` 的 `mediatek_setup_macs()` 里**并没有 fur-602 分支**，DTS 的交换端口
也没写 MAC 的 nvmem cell，所以首次开机时 `network.@device` 里压根没有 `macaddr` 可抄——
**实际生效的是第 3 级**（直接 `mtd_get_mac_binary Factory 0x24`）。前两级留着，是为了兼容哪天
DTS 补上 nvmem cell、或者用户自己给 `wan` 段写了 `macaddr` 的情况。

取值顺序（可信度从高到低，前一级落空才走下一级）：

1. `network.wan` 解析到的接口（桥会展开成端口）上那条 `macaddr`；
2. 不属于 LAN 侧的那条 `macaddr`（用户把 `wan` 段删成纯桥时走这条）；
3. 直接读 `Factory@0x24`（`mtd_get_mac_binary`，连 `@device` 段都被删过时）；
4. LAN 侧 `macaddr`（稳定、仍每台独有，只是后缀和 WAN 口对不上）；
5. sysfs 里的物理口 MAC（WAN 侧优先）。

凡是**本地管理位为 1** 的 MAC（内核摇出来的那种：第一字节的 `0x02` 位被置上）一律只当最后
兜底，否则主机名会跟着每次重启一起变。

改名规则：只有当前值属于下面这批「出厂默认形状」时才会被动 —— 空值、`ImmortalWrt`、`OpenWrt`、
`openwrt`、`AP-<本机后缀>`、`Air-<四位十六进制>`、`AirE-<四位十六进制>`（前两代是历史前缀，必须
允许覆盖）。形状对不上的一律视为用户自己起的名字，不动。全部落空时脚本返回非 0，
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

- 刷机口接 WAN 还是 LAN 都行，但 firewall4 在 wan 区 `input` 默认 REJECT，
  **dropbear 只听 lan 侧**，直连 WAN 口 ssh 不进去（详见工装 README §0）。
- 本固件只有 expand 一套镜像，日常用 `--expect expand`；设备还停在出厂布局时先用
  `--expect default` 取证（工装按设备现状判，两套数都留着）。`40-layout-switch.sh` 负责切布局
  和 env 备份/恢复（u-boot env 只有 1 个副本，写坏了没得回退）。
- 刷完必然看到的几条行为变化（443 不听、`br-lan` 的 MAC 每次开机漂移、口名换 DSA、
  `mtd_layout_label` 出厂未设即 default）列在工装 README §6，不是 bug。

### 中文与运维组件

- 中文支持：`default-settings-chn` + `zoneinfo-asia`/`zoneinfo-core` + `CONFIG_LUCI_LANG_zh_Hans=y`
  （`luci-i18n-base-zh-cn`）。时区数据和翻译包平时由目标默认带上，一旦默认值变了界面会静默
  变回英文且编译不报错，所以它们被写进 `RELEASE_CHECK_PACKAGES` 点名看守。
- NAND / 布局运维底子：`uboot-envtools`（切布局要写 env）、`ubi-utils`（扩容要 `resize`）、
  `nand-utils` + `kmod-mtd-rw`（failsafe 下要能写 mtd）、`fitblk`（itb 找 UBI 卷）。
- 漫游：`usteer` + `luci-app-usteer`（含 `luci-i18n-usteer-zh-cn`），提供
  802.11k/v 引导、负载均衡与 LuCI 配置页。
- VPN：`openconnect` + `vpnc-scripts`、`wireguard-tools` + `kmod-wireguard` 及对应 LuCI proto。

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
| `Immortalwrt-MT7621-6.18-R6800.yml` | 每天 03:00（Asia/Shanghai）、手动 | `ixmu/immortalwrt` @ `master` | `configs/mt7621-6.18-r6800.config` | `scripts/immortalwrt-mt7621.sh` | `Immortalwrt-MT7621-6.18-R6800` |
| `Immortalwrt-MT7981-6.18.yml` | 每天 03:00（Asia/Shanghai）、push、手动 | `ixmu/immortalwrt` @ `master` | `configs/mt7981-6.18.config` | `scripts/immortalwrt.sh` | `Immortalwrt-MT7981-6.18`（与工作流同名；曾用名 `Immortalwrt-MT7981-5.4`、`Immortalwrt-MT7981-6.6`，见[历史沿革](#历史沿革-)） |
| `LiBwrt-IPQ60XX-6.12.yml` | 每天 03:00（Asia/Shanghai）、手动 | `LiBwrt/openwrt-6.x` @ `25.12-nss` | `configs/ipq60xx-6.12.config` | `scripts/libwrt.sh` | `LiBwrt-IPQ60XX-6.12` |

两条工作流都带一个 `repo_branch` 输入：在 **Run workflow** 里填分支名就能临时换源码分支验证，
不用为了试一个分支改文件（定时与 push 触发时输入为空，取 `env.REPO_BRANCH`）。

### 可调开关

- `CACHE_TOOLCHAIN`：是否用 `HiGarfield/cachewrtbuild` 缓存 toolchain（本仓库 MT7981 传 `ccache: false`，
  只缓存工具链）。缓存 key 只由 `REPO_BRANCH` + 机型决定，**不含 `.config`**，改配置不会让缓存失效；
  反过来，换分支（含 `repo_branch` 输入）必然全量重建，MT7981 实测多花约 70 分钟。
- `UPLOAD_BIN_DIR` / `FIRMWARE_RELEASE`：产物传 Artifact 还是直接发 Release。
- `CONFIG_CHECK`：`make defconfig` 之后逐项核对 `CONFIG_FILE` 里请求的 `=y`/`=m` 是否仍然生效：
  - **未生效**（请求过、defconfig 后连 `=y`/`=m` 都没有：上游改名、删包或依赖不满足）——
    `strict`（默认）下立刻失败，避免白等几小时后才发现插件没编进去；`warn` 只报告；`off` 跳过。
  - **改值**（开关还在，只是 `=y` 和 `=m` 互换）——只写进 Job Summary，不判红。
  - 上游改名/删包导致 nightly 突然变红时，先按 Summary 的清单清理 config，再考虑临时用 `warn`。
- `RELEASE_CHECK_PACKAGES`：编译完再拿镜像自带的 `.manifest`（`bin/targets/<target>/<subtarget>/*.manifest`）
  复核关键组件是否真的**装进了固件**。`.config` 里的 `=y` 只能证明「被选中」，证明不了「装进了镜像」。
  - 条目写成 `pkg`（只要求出现在清单里）或 `pkg=版本`（额外要求版本**不低于**它，按 `sort -V` 比较）。
    多 profile 下命中任意一份 `.manifest` 就算通过。
  - 版本下限照抄 manifest 里的 `<PKG_VERSION>-<PKG_RELEASE>`，**不带 `r` 前缀**；下限是「不低于」，
    只在带新行为或新修复时才抬，纯注释/文档改动不必抬。
  - MT7981 当前名单：
    `kmod-mt7915e mt7981-wo-firmware wpad-openssl usteer luci-app-usteer`、
    `uboot-envtools ubi-utils nand-utils kmod-mtd-rw fitblk`、
    `firewall4 nftables-json`、
    `openconnect vpnc-scripts kmod-wireguard wireguard-tools luci-proto-openconnect luci-proto-wireguard`、
    `nginx-mod-luci`、`default-settings-chn zoneinfo-asia luci-i18n-base-zh-cn`。

  - MT7621/R6800 当前名单：`kmod-mt7615-firmware kmod-mt7603 kmod-usb3 kmod-usb-ledtrig-usbport wpad-openssl`, `nginx-mod-luci default-settings-chn luci-i18n-base-zh-cn`, `firewall4 nftables-json` 以及 VPN 组件。

### 固定行为

- 每个工作流带 `concurrency` 排队，`timeout-minutes: 360`，`permissions: contents: write`（发 Release 用）。
- `Organize Files` 会校验 `sha256sums`、软件包目录和镜像是否真的存在（用哪个由源码分支的 `USE_APK` 决定，
  主干默认 y；`ipk`/`apk` 两种后缀都收，切换源码分支后不用改工作流）。run 页面的 **Job Summary** 依次列出：产物清单（文件名 + 大小）、
  配置改值/未生效明细、固件包校验结果。
- MT7981 的 push 触发带 `paths` 过滤：只有工作流本身、`configs/mt7981-6.18.config`、
  `scripts/immortalwrt.sh` 变动才会重新编译，改文档不会白烧一次构建。
  `scripts/prune-release-assets.sh` 故意不列：它只影响发版最后一步的清理，不影响镜像内容。
- 机型靠 config 里的 `CONFIG_TARGET_BOARD` / `CONFIG_TARGET_SUBTARGET` 两行识别（工作流用它们拼缓存 key
  和产物目录名），这两行在任何一份 `.config` 里都自带，缺了构建会直接失败并提示。
- 编哪几个 profile 由 `CONFIG_TARGET_MULTI_PROFILE=y` 加一行
  `CONFIG_TARGET_DEVICE_mediatek_filogic_DEVICE_honor_fur-602-expand=y` 决定；出厂 default 布局的那一行
  以注释形式留在原地，想两套一起出就解注释。
- `configs/mt7981-6.18.config` 是**意图种子而不是 defconfig dump**（文件头写明依据与回填方法）：删的都是
  这一轮构建里可以证明「kconfig 会算出同一个值」的行（`is not set` 负向行、`CONFIG_DEFAULT_*` 抄写、
  源码默认就开的包子选项、父包没选中的死符号），构建结果不变；好处是上游改默认值不会被这里钉死、
  `CONFIG_CHECK: strict` 不会被抄写绊倒、真正的定制点看得见。
  busybox 的 applet 开关同属这批，所以「固件里真有哪些命令」的清单落在
  `tests/fur602/busybox-applets.txt`（文件头带重生成配方），种子里显式钉住
  `# CONFIG_BUSYBOX_CUSTOM is not set`（它一旦被点着，快照和「设备端有没有这条命令」的判据都会失真）。
- `ncipollo/release-action` 的 `replacesArtifacts` 默认 `true`，但 `removeArtifacts` 默认 `false`，
  **本次没再产出的资产会永远留在同一个 Release 里**，所以最后一步用 `scripts/prune-release-assets.sh`
  拿本次固件目录当清单，删掉不在清单里的历史文件。它的语义：keep 清单来自本次产物，后缀白名单是
  `bin img itb trx elf ubi ubifs kernel rootfs manifest buildinfo sha256sum(s) ipk apk tar.gz tar.xz tgz`；
  keep 为空或一个都不命中时**一个都不删**，且永远 `exit 0`（清理失败不判红）。
  这也是没有直接用 `removeArtifacts: true` 的理由——那会把本次没上传成功的东西一起删掉。
- Release 正文里的内核版本取自 `.manifest` 的 `kernel` 行，只保留数字段。

## 历史沿革 [![](https://img.shields.io/badge/-历史沿革-FFFFFF.svg)](#历史沿革-)

- **无线驱动栈**：这一支最早跑在 [hanwckf/immortalwrt-mt798x](https://github.com/hanwckf/immortalwrt-mt798x)
  的 `openwrt-21.02` 上，用闭源的 `mtk-wappd`/`mtk-bndstrg`/`mtwifi-cfg`/`wifi-dats` 一整套；现在是
  ImmortalWrt 主干（内核 6.18）+ **主线 mt76（`kmod-mt7915e`）**，EEPROM 改由 DTS nvmem cell 从 `Factory` 读，
  那一整套闭源包和它们的历史结论一起作废，仍然成立的只有 bl-mt798x 的双布局、`Factory` 的 MAC
  偏移、`eth0` 随机 MAC 这个坑。
- 纯 AP 化 / IPv6 ULA / sqm / turboacc / argon 登录页这些首次开机定制，在 `16346b2` 精简
  `scripts/immortalwrt.sh` 时整体摘掉，本版只把「默认主机名」接了回来。想取回其余几项：
  `git show 16346b2^:scripts/immortalwrt.sh`（658 行，那些块都带真机实测过的注释，粘回来仍能用，
  但要重新过一遍编译和刷机验证）。
- **默认主机名前缀换过三代**（`AP-` → `Air-` → `AirE-`），注入的 uci-defaults 认这三代自家形状，
  刷机或保配置升级时老名会被改写，形状对不上的当用户自命名不动。
- **Release tag 跟着内核大版本改名**：`Immortalwrt-MT7981-5.4` → `Immortalwrt-MT7981-6.6` →
  `Immortalwrt-MT7981-6.18`，每次都是老名不符实。老 tag 上已有的历史 asset 不会自动搬走、也
  不再被这条工作流更新，改名后第一次成功构建之前，本页的下载链接指向一个还不存在的 tag；
  确认不需要那段历史后可以手动删掉旧 tag。
- **固件源码两次搬家**：`ixmu/immortalwrt-24.10@main` → `ixmu/immortalwrt@openwrt-24.10`
  （2026-12-06，当时追的是 24.10 维护分支）→ `ixmu/immortalwrt@master`（2026-12-11，改追主干）。
  仓库是 ImmortalWrt 的 fork，追上游用 rebase，**不要点页面上的 "Sync fork"**：这条分支同时是
  给上游提 PR 的 head 分支，那个按钮只做 merge，同步一次就往 PR 里灌一笔无关的 merge commit。
  ```bash
  git fetch upstream master
  git rebase upstream/master
  git push --force-with-lease origin master
  ```
  `REPO_URL` 和 `REPO_BRANCH` 都进了工具链缓存的 mixkey，每次搬家后的第一次构建都会冷启动重编工具链。
  FUR-602 的适配压在主干顶上，是一笔独立提交（`mediatek: filogic: add support for HONOR FUR-602`）；
  按 24.10 提的那次上游 PR [#2542](https://github.com/immortalwrt/immortalwrt/pull/2542) 已关闭，
  改到主干后重提。
- `scripts/ap-lag-probe.sh` 是排查「下挂设备连内网其它机器掉线」留下的只读取证脚本（七个物理口 MIB
  增量、PPE 表项、无线 assoc/deauth 计数、ping 网关，十几秒跑完）。现在没有东西调用它，还能手工用：
  `wget -qO- https://raw.githubusercontent.com/ixmu/openwrt-ci/main/scripts/ap-lag-probe.sh | sh`。

## 固件下载 [![](https://img.shields.io/badge/-编译状态及下载链接-FFFFFF.svg)](#固件下载-)

点击下表中 [![](https://img.shields.io/badge/下载-链接-blueviolet.svg?style=flat&logo=hack-the-box)](https://github.com/ixmu/openwrt-ci/releases) 即可跳转到该设备固件下载页面

| 平台+设备名称 | 固件编译状态 | 配置文件 | 固件下载 |
| :-------------: | :-------------: | :-------------: | :-------------: |
| [![](https://img.shields.io/badge/Immortalwrt-MT7981-32C955.svg?logo=openwrt)](https://github.com/ixmu/openwrt-ci/blob/main/.github/workflows/Immortalwrt-MT7981-6.18.yml) | [![Immortalwrt-MT7981-6.18](https://github.com/ixmu/openwrt-ci/actions/workflows/Immortalwrt-MT7981-6.18.yml/badge.svg)](https://github.com/ixmu/openwrt-ci/actions/workflows/Immortalwrt-MT7981-6.18.yml) | [![](https://img.shields.io/badge/编译-配置-orange.svg?logo=apache-spark)](https://github.com/ixmu/openwrt-ci/blob/main/configs/mt7981-6.18.config) | [![](https://img.shields.io/badge/下载-链接-blueviolet.svg?logo=hack-the-box)](https://github.com/ixmu/openwrt-ci/releases/tag/Immortalwrt-MT7981-6.18) |
| [![](https://img.shields.io/badge/Libwrt-IPQ6000-32C955.svg?logo=openwrt)](https://github.com/ixmu/openwrt-ci/blob/main/.github/workflows/LiBwrt-IPQ60XX-6.12.yml) | [![LiBwrt-IPQ60XX-6.12](https://github.com/ixmu/openwrt-ci/actions/workflows/LiBwrt-IPQ60XX-6.12.yml/badge.svg)](https://github.com/ixmu/openwrt-ci/actions/workflows/LiBwrt-IPQ60XX-6.12.yml) | [![](https://img.shields.io/badge/编译-配置-orange.svg?logo=apache-spark)](https://github.com/ixmu/openwrt-ci/blob/main/configs/ipq60xx-6.12.config) | [![](https://img.shields.io/badge/下载-链接-blueviolet.svg?logo=hack-the-box)](https://github.com/ixmu/openwrt-ci/releases/tag/LiBwrt-IPQ60XX-6.12) |

## 定制固件 [![](https://img.shields.io/badge/-项目基本编译教程-FFFFFF.svg)](#定制固件-)

1. 首先要登录 GitHub 账号，然后 Fork 此项目到你自己的 GitHub 仓库
2. 修改 `configs` 目录里对应文件添加或删除插件，或者上传自己的 `xx.config` 配置文件。
   两份 config 都接受精简写法（只写与默认值不同的行），可以直接拿 `./scripts/diffconfig.sh`
   的输出整份替换（替换后确认 `CONFIG_TARGET_BOARD`/`CONFIG_TARGET_SUBTARGET` 还在）
3. 插件对应名称及功能请参考恩山网友帖子：[Applications 添加插件应用说明](https://www.right.com.cn/forum/thread-3682029-1-1.html)
4. 如需修改默认 IP、添加首次开机脚本等，加到 `scripts/immortalwrt.sh` 这类 diy 脚本里。
   它们只改源码树里的文件、不碰 `.config`，而且是在 **`make defconfig` 之前**跑的；只能在
   OpenWrt 源码根执行（带守卫，在 CI 仓库根手跑会直接报错而不是静默造出一堆空目录）
5. 添加或修改 `.github/workflows/` 下的 `xx.yml`，最后点击 `Actions` 运行要编译的 workflow 即可开始编译
6. 编译大概需要 2-5 小时，编译完成后在仓库主页 [Releases](https://github.com/ixmu/openwrt-ci/releases) 对应 Tag 标签内下载固件

如果你觉得修改 config 文件麻烦，那么你可以点击此处尝试本地提取 https://github.com/immortalwrt/immortalwrt

**如果看不懂编译界面可以参考 YouTube 视频：[软路由固件 OpenWrt 编译界面设置](https://www.youtube.com/watch?v=jEE_J6-4E3Y&list=WL&index=7)**

<a href="#readme">
<img src="https://img.shields.io/badge/-返回顶部-FFFFFF.svg" title="返回顶部" align="right"/>
</a>
