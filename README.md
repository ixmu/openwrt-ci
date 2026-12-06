<img width="768" src="https://github.com/openwrt/openwrt/blob/main/include/logo.png"/>

## 特别提示 [![](https://img.shields.io/badge/-个人免责声明-FFFFFF.svg)](#特别提示-)

- **本人不对任何人因使用本固件所遭受的任何理论或实际的损失承担责任！**
- **本固件禁止用于任何商业用途，请务必严格遵守国家互联网使用相关法律规定！**

## 项目说明 [![](https://img.shields.io/badge/-项目基本介绍-FFFFFF.svg)](#项目说明-)

- 固件默认管理地址：`192.168.1.1` 默认用户：`root` 默认密码：`password`（**MT7981 例外**：出厂就是纯 AP，地址由上级路由的 DHCP 给，没有固定的 `192.168.1.1`，见下面「出厂网络形态」一条）
- MT7981 固件默认主机名：`Air-<MAC 后 4 位>`，MAC 取 **WAN 口** 那颗（AP 的机身铭牌与网管台账登记的都是 WAN 侧 MAC，每台设备独有。MAC 没法编译进镜像，所以首次开机由 `scripts/immortalwrt.sh` 注入的 `/etc/uci-defaults/99_device_hostname` 现场生成；uci-defaults 返回 0 会被自动删除，因此只生效一次，之后自行改名不会被覆盖）。**为什么不是 LAN 口**：mt7981 这块板的 u-boot 环境里 `ethaddr` 是它自己摇出来的（真机 `fw_printenv ethaddr` = `2a:36:af:60:48:a9`，本地管理位为 1），内核拿不到出厂 MAC，只好再给交换机 CPU 口 `eth0` 摇一个（`dmesg` 里那句 `generated random MAC address c6:ad:6a:b0:17:84`），于是 `eth0` 的 MAC 每次开机都不同 —— 上一版按「物理 LAN 口」取的就是它，结果主机名后缀跟着每次重启一起变（真机一度叫 `Air-1784`，重启就换）。而 `board.d/02_network` 的 `mediatek_setup_macs()` 是从 Factory 分区读出厂 MAC、再用 `ucidef_set_interface_macaddr` 写死成 `network.@device[N].macaddr` 的（真机 fur-602：`eth0.1` = Factory@0x2a = `08:84:fb:0e:2a:a3`，`eth0.2` = Factory@0x24 = `08:84:fb:0e:2a:a4`，后缀即 `2AA4`），VLAN 口的 MAC 既稳定又每台独有，取 WAN 侧顺带绕开随机 MAC 这个坑。取值顺序：`network.wan.*` 解析到的接口（桥会展开成端口）上那条 `macaddr` → 不属于 LAN 侧的那条 `macaddr`（用户把 wan 段删成纯桥 AP 时走这条） → 直接读 `Factory@0x24`（连 `@device` 段都被删过时） → LAN 侧 `macaddr` → sysfs 里的物理口 MAC（WAN 侧优先），并且凡是本地管理位为 1 的（内核随机摇的那种）一律只当最后兜底。前缀早先是 `AP-`，改成 `Air-` 之后，保配置升级的设备上只要当前名字是 `AP-＋本机后缀`，或者形如 `Air-＋四位十六进制`（上一批镜像用随机的 `eth0` 算过后缀，必须允许覆盖），都会被顺手改名；形状对不上的一律视为用户自己起的名字，不动
- 
- 源码：[LiBwrt](https://github.com/LiBwrt/openwrt-6.x)
- 源码：[immortalwrt](https://github.com/immortalwrt/immortalwrt)
- 云编译来源：https://github.com/haiibo/OpenWrt

## CI 构建说明 [![](https://img.shields.io/badge/-工作流参数-FFFFFF.svg)](#ci-构建说明-)

| 工作流 | 触发 | 源码 / 分支 | 配置文件 | 定制脚本 | Release Tag |
| :-- | :-- | :-- | :-- | :-- | :-- |
| `Immortalwrt-MT7981-5.4.yml` | 每天 03:00（Asia/Shanghai）、push、手动 | `ixmu/immortalwrt-mt798x` @ `openwrt-21.02`（mtk-wappd / mtk-bndstrg，即 802.11k/v/r + IAPP 已合入） | `configs/mt7981-5.4.config` | `scripts/immortalwrt.sh` | `Immortalwrt-MT7981-5.4` |
| `LiBwrt-IPQ60XX-6.12.yml` | 每天 03:00（Asia/Shanghai）、手动 | `LiBwrt/openwrt-6.x` @ `25.12-nss` | `configs/ipq60xx-6.12.config` | `scripts/libwrt.sh` | `LiBwrt-IPQ60XX-6.12` |

两条工作流都带一个 `repo_branch` 输入：在 **Run workflow** 里填分支名就能临时换源码分支验证，不用为了试一个分支改文件（定时与 push 触发时输入为空，取 `env.REPO_BRANCH`）。

工作流里可调的开关：

- `CACHE_TOOLCHAIN`：是否用 `HiGarfield/cachewrtbuild` 缓存 toolchain。缓存 key 只由 `REPO_BRANCH` + 机型决定，**不含 `.config`**，改配置不会让缓存失效；反过来，换分支（含上面的 `repo_branch` 输入）必然全量重建，MT7981 实测多花约 70 分钟。
- `UPLOAD_BIN_DIR` / `FIRMWARE_RELEASE`：产物传 Artifact 还是直接发 Release。
- `CONFIG_CHECK`：`make defconfig` 之后逐项核对 `CONFIG_FILE` 里请求的 `=y`/`=m` 是否仍然生效，分两类结果：
  - **未生效**：请求过、defconfig 后连 `=y`/`=m` 都没有（上游改名、删包或依赖不满足）。`strict`（默认）下立刻失败，避免白等几个小时后才发现插件没编进去；`warn` 只在 Job Summary 与注解里报告；`off` 跳过。
  - **改值**：开关还在，只是 `=y` 和 `=m` 互换（被别的选项 `select` 成内置，或依赖被拆成模块）。只写进 Job Summary，不会让构建失败。
  - 上游改名/删包导致 nightly 突然变红时，先按 Summary 的清单清理 config，再考虑临时用 `warn`。
- `RELEASE_CHECK_PACKAGES`：编译完再拿镜像自带的 `.manifest`（`bin/targets/<target>/<subtarget>/*.manifest`）复核关键组件是否真的**装进了固件**。`.config` 里的 `=y` 只能证明「被选中」，证明不了「装进了镜像」——被别的包 select 走、只进了另一个 profile 的 rootfs、依赖被拆成 `=m`，都会让功能在 Release 里悄悄消失。空格分隔、只列关键组件（全量核对会被 busybox 小程序和 `=m` 依赖刷满噪声），留空即跳过，松紧程度跟随 `CONFIG_CHECK`。
  - 条目可以写成 `pkg`（只要求出现在清单里），也可以写成 `pkg=版本`（额外要求清单里的版本**不低于**它，按 `sort -V` 比较，同一包在多份 `.manifest` 里时有一份达标即通过）。版本下限用来守住「修了 bug 的那个 `PKG_RELEASE` 真的进了镜像」——工具链缓存复用、feeds 没更新或旧 ipk 覆盖都会让固件静默退回旧版守护进程，Release 页面看起来却一模一样。
  - 版本下限要照抄 manifest 里的写法 `<PKG_VERSION>-<PKG_RELEASE>`，**不带 `r` 前缀**：ipk 版本号本来就是 `7.6.7.3-3` 这种形式（`base-files - 1-r0-<rev>` 里的 `r` 来自 revision 字符串本身，不是通用规则）。写成 `7.6.7.3-r3` 会被 `sort -V` 判成比 `7.6.7.3-3` 更新，真装上了照样报「版本不达标」，`strict` 下白跑一趟编译。
  - MT7981 用它守 `mtk-wappd=7.6.7.3-2 mtk-bndstrg=7.6.7.3-3 mtwifi-cfg=1-7 luci-app-mtwifi-cfg=2 wifi-dats=2`：进程风暴修复（`-n` 前台模式 + 只轮询已存在的接口 + DAT 守卫）落在 `7.6.7.3-2`，`mtk-bndstrg -3` 另含真机验证出来的“`option channel auto` 会让 band steering 静默失效”守卫；`mtwifi-cfg 1-7`/`luci-app-mtwifi-cfg 2`/`wifi-dats 2` 这一组守两件事：802.11k/v 默认开启（DAT 默认 `RRMEnable=1 WNMEnable=1`、LuCI 复选框默认勾上、出厂 DAT 同步带上 `WNMEnable=1`），三条一起守，免得只装上其中一条又变成“能发版但设备上不生效”。mtwifi-cfg 单独点名，因为 wifi reload 之后重新登记漫游守护进程的就是它。（`mtwifi-cfg` 从 `1-5` 起 DAT 默认 `RRMEnable=1 WNMEnable=1`、LuCI 复选框默认勾上、出厂 DAT 同步带上 `WNMEnable=1`），以及 `1-7` 起的出厂信道/带宽（见上面「出厂信道与带宽」一条）——三条一起守，免得只装上其中一条又变成“能发版但设备上不生效”。mtwifi-cfg 单独点名，因为 wifi reload 之后重新登记漫游守护进程的就是它。
  - 下限是「不低于」，只在带新行为或新修复时才抬：源码里 bump 了 `PKG_RELEASE` 却留着旧下限，固件退回旧版守护进程照样是绿的，等于白守；反过来纯注释/文档改动不必抬，抬了只是把名单写得比实际需要更死。MT7981 的 `mtwifi-cfg` 就同时存在 `1-3`（加了 chip 级选项说明）、`1-4`（补了 11k/11v 默认值的注释）和 `1-5`（把默认值真改成 11k/11v 都开），名单写 `1-3` 时前两者都收，`1-5` 必须抬。后来的 `1-6` 只是更正 11v 开关方向的说明（纯注释，不必抬），`1-7` 把出厂信道/带宽真改了，名单抬到 `1-7`。
  - 版本号取自哪里要先看清再抬：普通包是 `<PKG_VERSION>-<PKG_RELEASE>`；没写 `PKG_VERSION` 的包（`wifi-profile`/`wifi-dats` 这种）版本就等于 `PKG_RELEASE`，抬 `PKG_RELEASE` 直接写成 `2` 即可；LuCI 包相反，`luci.mk` 里是 `VERSION := $(PKG_VERSION)`，抬 `PKG_RELEASE` 在清单上根本看不见，只能抬 `PKG_VERSION`（`luci-app-mtwifi-cfg 1 -> 2`）。抬错了会让一次几小时的编译在最后一步报「版本不达标」。
  - 改 README 或 yaml 里的注释不会触发构建：`on.push.paths` 只列了真正影响产物的文件（workflow 自身、`configs/*.config`、两条 diy 脚本），免得文档改动白烧一次几小时的编译。

其它固定行为：

- 每个工作流带 `concurrency` 排队，`timeout-minutes: 360`，`permissions: contents: write`（发布 Release 用）。
- `Organize Files` 会校验 `sha256sums`、软件包目录和镜像是否真的存在（`ipk`/`apk` 两种后缀都收，切换源码分支后不用改工作流）。run 页面的 **Job Summary** 依次列出：产物清单（文件名 + 大小）、配置改值/未生效明细、固件包校验结果。
- `MT7981` 的 push 触发带 `paths` 过滤：只有工作流、`configs/mt7981-5.4.config`、`scripts/immortalwrt.sh` 变动才会重新编译，改文档不会白烧一次构建。
- 机型靠 config 里的 `CONFIG_TARGET_BOARD` / `CONFIG_TARGET_SUBTARGET` 两行识别（工作流用它们拼缓存 key 和产物目录名）。**完整 dump 常常自带这两行**，再在文件头补一份注释版就会出现重复；工作流只取第一条，多余的重复行不会被写进 `GITHUB_ENV`。缺这两行时退回从 `CONFIG_TARGET_xxx_yyy=y` 猜机型，猜不出来直接报错。
- `ncipollo/release-action` 的 `replacesArtifacts` 默认就是 `true`：同一个 tag 反复发版时，同名资产会被替换，不会堆出重复文件。但 `removeArtifacts` 默认 `false`，**本次没再产出的资产会永远留在同一个 Release 里**——`Immortalwrt-MT7981-5.4` 那个 Release 上就长期挂着早期批次的 360-T7 镜像（机型从 `360_t7` 换成 `fur-602` 之后，旧文件名再也没被产出过，也就永远不会被替换）。现在改由发布流程末尾的 `scripts/prune-release-assets.sh` 负责清：以本次 `bin/targets/...` 目录里的文件名为 keep 清单，调 `/repos/<repo>/releases/tags/<tag>` 取现有资产，**只删不在 keep 里、且后缀属于编译产物白名单的**（`bin img itb trx elf ubi ubifs kernel rootfs manifest buildinfo sha256sum(s) ipk apk tar.gz tar.xz tgz`），别人手工贴进 Release 的 pdf/md 之类只记一笔不动。没有 Release 或没有资产时打一条 `::notice` 直接过；keep 清单为空、或者 keep 里没有任何一个名字真出现在资产上（说明 tag 传错、或这一步看到的目录和上传的不是同一批），就**一个都不删**；全部删除失败也只 `::warning`，永远 `exit 0`——清理是锦上添花，不该把已经编译好的固件卡在发布这一步。删掉的清单写进 Job Summary。之所以不用 `removeArtifacts: true`：它是**上传前无条件先删光**，一旦上传失败这个 Release 就变成空贴且没有任何日志；本步在上传之后按清单比对，比对不上就不删，宁可留下旧文件也不会把好固件删没。

- Release 正文里的内核版本取自 `.manifest` 的 `kernel` 行，只保留数字段（`ipk` 是 `5.4.284-1-<hash>`、`apk` 是 `6.12.118~<hash>-r1`，都截成 `5.4.284` / `6.12.118`）。

## 固件下载 [![](https://img.shields.io/badge/-编译状态及下载链接-FFFFFF.svg)](#固件下载-)

点击下表中 [![](https://img.shields.io/badge/下载-链接-blueviolet.svg?style=flat&logo=hack-the-box)](https://github.com/ixmu/openwrt-ci/releases) 即可跳转到该设备固件下载页面

| 平台+设备名称 | 固件编译状态 | 配置文件 | 固件下载 |
| :-------------: | :-------------: | :-------------: | :-------------: |
| [![](https://img.shields.io/badge/Libwrt-IPQ6000-32C955.svg?logo=openwrt)](https://github.com/ixmu/openwrt-ci/blob/main/.github/workflows/LiBwrt-IPQ60XX-6.12.yml) |[![LiBwrt-IPQ60XX-6.12](https://github.com/ixmu/openwrt-ci/actions/workflows/LiBwrt-IPQ60XX-6.12.yml/badge.svg)](https://github.com/ixmu/openwrt-ci/actions/workflows/LiBwrt-IPQ60XX-6.12.yml) | [![](https://img.shields.io/badge/编译-配置-orange.svg?logo=apache-spark)](https://github.com/ixmu/openwrt-ci/blob/main/configs/ipq60xx-6.12.config) | [![](https://img.shields.io/badge/下载-链接-blueviolet.svg?logo=hack-the-box)](https://github.com/ixmu/openwrt-ci/releases/tag/LiBwrt-IPQ60XX-6.12) |
| [![](https://img.shields.io/badge/Immortalwrt-MT7981-32C955.svg?logo=openwrt)](https://github.com/ixmu/openwrt-ci/blob/main/.github/workflows/Immortalwrt-MT7981-5.4.yml) |[![Immortalwrt-MT7981-5.4](https://github.com/ixmu/openwrt-ci/actions/workflows/Immortalwrt-MT7981-5.4.yml/badge.svg)](https://github.com/ixmu/openwrt-ci/actions/workflows/Immortalwrt-MT7981-5.4.yml)| [![](https://img.shields.io/badge/编译-配置-orange.svg?logo=apache-spark)](https://github.com/ixmu/openwrt-ci/blob/main/configs/mt7981-5.4.config) | [![](https://img.shields.io/badge/下载-链接-blueviolet.svg?logo=hack-the-box)](https://github.com/ixmu/openwrt-ci/releases/tag/Immortalwrt-MT7981-5.4) |

## 定制固件 [![](https://img.shields.io/badge/-项目基本编译教程-FFFFFF.svg)](#定制固件-)

1. 首先要登录 Gihub 账号，然后 Fork 此项目到你自己的 Github 仓库
2. 修改 `configs` 目录对应文件添加或删除插件，或者上传自己的 `xx.config` 配置文件
3. 插件对应名称及功能请参考恩山网友帖子：[Applications 添加插件应用说明](https://www.right.com.cn/forum/thread-3682029-1-1.html)
4. 如需修改默认 IP、添加或删除插件包以及一些其他设置请在 `diy-script.sh` 文件内修改
5. 添加或修改 `xx.yml` 文件，最后点击 `Actions` 运行要编译的 `workflow` 即可开始编译
6. 编译大概需要3-5小时，编译完成后在仓库主页 [Releases](https://github.com/ixmu/openwrt-ci/releases) 对应 Tag 标签内下载固件

如果你觉得修改 config 文件麻烦，那么你可以点击此处尝试本地提取 https://github.com/LiBwrt/openwrt-6.x

**如果看不懂编译界面可以参考 YouTube 视频：[软路由固件 OpenWrt 编译界面设置](https://www.youtube.com/watch?v=jEE_J6-4E3Y&list=WL&index=7)**

<a href="#readme">
<img src="https://img.shields.io/badge/-返回顶部-FFFFFF.svg" title="返回顶部" align="right"/>
</a>

