<img width="768" src="https://github.com/openwrt/openwrt/blob/main/include/logo.png"/>

## 特别提示 [![](https://img.shields.io/badge/-个人免责声明-FFFFFF.svg)](#特别提示-)

- **本人不对任何人因使用本固件所遭受的任何理论或实际的损失承担责任！**
- **本固件禁止用于任何商业用途，请务必严格遵守国家互联网使用相关法律规定！**

## 项目说明 [![](https://img.shields.io/badge/-项目基本介绍-FFFFFF.svg)](#项目说明-)

- 固件默认管理地址：`192.168.1.1` 默认用户：`root` 默认密码：`password`
- MT7981 固件默认主机名：`Air-<MAC 后 4 位>`，MAC 取 **WAN 口** 那颗（AP 的机身铭牌与网管台账登记的都是 WAN 侧 MAC，每台设备独有。MAC 没法编译进镜像，所以首次开机由 `scripts/immortalwrt.sh` 注入的 `/etc/uci-defaults/99_device_hostname` 现场生成；uci-defaults 返回 0 会被自动删除，因此只生效一次，之后自行改名不会被覆盖）。**为什么不是 LAN 口**：mt7981 这块板的 u-boot 环境里 `ethaddr` 是它自己摇出来的（真机 `fw_printenv ethaddr` = `2a:36:af:60:48:a9`，本地管理位为 1），内核拿不到出厂 MAC，只好再给交换机 CPU 口 `eth0` 摇一个（`dmesg` 里那句 `generated random MAC address c6:ad:6a:b0:17:84`），于是 `eth0` 的 MAC 每次开机都不同 —— 上一版按「物理 LAN 口」取的就是它，结果主机名后缀跟着每次重启一起变（真机一度叫 `Air-1784`，重启就换）。而 `board.d/02_network` 的 `mediatek_setup_macs()` 是从 Factory 分区读出厂 MAC、再用 `ucidef_set_interface_macaddr` 写死成 `network.@device[N].macaddr` 的（真机 fur-602：`eth0.1` = Factory@0x2a = `08:84:fb:0e:2a:a3`，`eth0.2` = Factory@0x24 = `08:84:fb:0e:2a:a4`，后缀即 `2AA4`），VLAN 口的 MAC 既稳定又每台独有，取 WAN 侧顺带绕开随机 MAC 这个坑。取值顺序：`network.wan.*` 解析到的接口（桥会展开成端口）上那条 `macaddr` → 不属于 LAN 侧的那条 `macaddr`（用户把 wan 段删成纯桥 AP 时走这条） → 直接读 `Factory@0x24`（连 `@device` 段都被删过时） → LAN 侧 `macaddr` → sysfs 里的物理口 MAC（WAN 侧优先），并且凡是本地管理位为 1 的（内核随机摇的那种）一律只当最后兜底。前缀早先是 `AP-`，改成 `Air-` 之后，保配置升级的设备上只要当前名字是 `AP-＋本机后缀`，或者形如 `Air-＋四位十六进制`（上一批镜像用随机的 `eth0` 算过后缀，必须允许覆盖），都会被顺手改名；形状对不上的一律视为用户自己起的名字，不动
- MT7981 固件默认**不启用** IPv6 ULA 前缀：构建期把 `config_generate` 里的 `ula_prefix='auto'` 删掉（`12_network-generate-ula` 只在值恰好等于 `auto` 时才随机生成 `fdXX::/48`），首次开机再由 `/etc/uci-defaults/99_clear_ula_prefix` 清掉 sysupgrade 保留下来的旧前缀。`network.globals` 段保留，`firstboot` 之后也不会重新长出来
- Web 登录页高仿华为企业路由（AR / AirEngine 系列）的管理界面：`.config` 里启用了 `luci-theme-argon` 时，`scripts/argon-huawei-login.sh` 会把 `scripts/argon-huawei-login.css` 拷进主题的 `htdocs/luci-static/argon/css/huawei-login.css`，并只往**登录页**用到的模板里插一行 `<link>`（argon 2.x 改 `luasrc/view/themes/argon/header_login.htm`，3.x 改 `ucode/template/themes/argon/head.ut` 并包 `is_login` 判断），后台管理页外观完全不受影响。布局是左侧深蓝品牌栏 + 落在**右半区正中**的白色卡片（靠给 `.login-page` 加一条等于品牌栏宽度的左内边距实现，窄屏品牌栏收起时同步复位），标题直接取主机名（即 `Air-<MAC 后 4 位>`），上游那行 `Powered by LuCI / ArgonTheme vX / 固件版本` 的页脚整块隐藏（要看版本进后台），要调外观只改 CSS 那个文件即可；注入的 `<link>` 带 `?v=<样式内容哈希>`（LuCI 的 `luci.mk` 只会给不带查询参数的 URL 补一个恒定不变的 `?v=$(PKG_VERSION)`，靠内容哈希才能在改完外观后第一次就绕开浏览器旧缓存）。两条工作流都调用这个脚本：MT7981 那条吃 feeds 里的 argon 2.3.1（改 `.htm`），LiBwrt-IPQ60XX-6.12 那条吃 `scripts/libwrt.sh` 浅克隆的 argon master（改 `.ut`），共同点是 `.config` 没开 `luci-theme-argon` 就整个空操作；LiBwrt 工作流没有 `push` 触发器，外观改动由次日 19:00(UTC) 的定时构建或手动 Run workflow 带出。两点代价：装了 `luci-app-argon-config` 后「登录页样式 / 登录页壁纸 / 登录页毛玻璃」对登录页不再生效（后台照常）；上游若挪动上述模板锚点，脚本会直接 `::error` 停建并提示同步更新，而不是静默退回 argon 原样。主题没编进固件时整个脚本是空操作
- `configs/mt7981-5.4.config` 是**种子配置**，不是完整 dump：底子直接取源码仓库 `ixmu/immortalwrt-mt798x` 自带的 `defconfig/mt7981-ax3000.config`，也就是这个项目自己的默认配置（mt7981 那一大堆 `CONFIG_MTK_*` 驱动开关全靠它，自己攒一份很容易编出驱动选项不全的固件）。CI 里是 `cp 本文件 .config` 之后紧接 `make defconfig`，没写到的开关都取 kconfig 默认值，所以上游改了包名或加了新选项也不必回来重新 dump 一份几千行的配置。相对那份默认配置只有三处改动：**① 机型只留 `honor_fur-602`** —— 默认配置把 30 来块 mt7981 板子全勾上，一次编译要出几十个 rootfs，纯浪费 runner 时间；`CONFIG_TARGET_MULTI_PROFILE` 保留，但显式写上 `# CONFIG_TARGET_ALL_PROFILES is not set`（它的 kconfig 默认是 `y`，不写这一行 `make defconfig` 会把所有板子又全勾回来）。**代价：`360-t7-108M` 从这一版起不再出包**，要加回就把它的 `CONFIG_TARGET_DEVICE_...=y` 与配套的 `DEVICE_PACKAGES` 两行补上；**② 新增 `ttyd` / `vlmcsd` / `smartdns` / `msd_lite` 四组**，每组都是 daemon + `luci-app-*` + `luci-i18n-*-zh-cn`，`upnp`（`luci-app-upnp` + `miniupnpd`）和 `luci-theme-argon` 默认配置里本来就有，没有重复写；**③ 删掉 Turbo ACC 那一组**（`luci-app-turboacc-mtk` + 语言包 + 它 select 出来的 `kmod-tcp-bbr` / `kmod-nf-flow` / `kmod-ipt-offload`，见下面两条）。原来那份 8000 多行的 dump 里其它 `=y` 绝大多数是 `DEFAULT_PACKAGES` 和依赖自动选回来的 —— `include/target.mk` 的 `router` / `tweak` 两组带 `luci`、`luci-app-filetransfer`、`default-settings-chn`（它依赖 `luci-i18n-base-zh-cn`）、`dnsmasq-full`、`firewall`、`iptables`、`ipv6helper` 等，换成种子配置后 `make defconfig` 照样会填上它们，中文版 LuCI 不受影响；`CONFIG_CHECK: strict` 也只会核对种子里显式写过的开关。
- **出厂信道与带宽**（`mtwifi-cfg 1-7`，改的是 `files/mtwifi.sh` 的 `detect_mtwifi()`，也就是首次开机生成 `/etc/config/wireless` 的那段）：2.4G 固定 **信道 6 / HE20**，5G 固定 **信道 149 / HE80**，6G 仍是 `auto` / HE160。上游原本是 `channel=auto` + 2.4G `HE40` + 5G `HE160`，真机（fur-602，10.0.0.75）上表现为「网页很卡，1wan+3lan 和全桥 4lan 都卡」。逐项排查后与 Turbo ACC、硬件 NAT、CPU、桥接方式、DHCP 全都无关：`rax0 stat` 的累计 `Tx fail`/`Tx success` 是 20.7%，换成 149/HE80 之后 40 秒观察窗口里只剩 1.8%，而 RSSI `-47`/`-38`、协商速率仍是 `NSS2_MCS9 BW80`（链路本身满速）。根因是 `auto` 配 `HE160` 这一对：CN 的 5.8G（5725–5850）只有 125MHz 连续带宽，160MHz 在 5.8G 根本不可能，ACS 为了凑 160 只能落回 5.2G 的 36–64 —— 那段在国内是公共免费段，实测扫到的 8 个 BSS 全挤在 36–56，其中还有同型号的强信号邻居，同频抢半双工信道就是卡顿的主要来源；149 段实测完全空闲，80MHz 又是 5.8G 合法且免 DFS 的最大宽度。2.4G 用 20MHz 是因为本机型面向密集部署，40MHz 会把干扰面翻倍。定成静态信道的附带好处：ACS 不会在运行途中自己挪信道，客户端不会被那次切换踢掉。想改回自动选信道：`uci set wireless.MT7981_1_1.channel=auto` + `uci set wireless.MT7981_1_2.channel=auto` + `uci commit wireless` + `wifi reload`（2.4G 想回 40MHz 再加 `uci set wireless.MT7981_1_1.htmode=HE40`）。**注意** `channel auto` 会让 band steering 静默失效（`mtk-bndstrg 7.6.7.3-3` 加的那个守卫就是为此），漫游场景优先保留固定信道。
- MT7981 的转发交给 **PPE 硬件 NAT**（`hook_toggle`，`kmod-mediatek_hnat`）。软件 QoS（`sqm-scripts` / `luci-app-sqm` / `kmod-sched-cake`）在种子配置里本来就没有，软件 flow offload（`kmod-nf-flow` / `kmod-ipt-offload`）随 Turbo ACC 一起显式删掉了（见下一条）；`kmod-sched-core` + `tc-tiny` 保留，`tc` 规则还要用。顺带说明：默认配置自带 `luci-app-eqos-mtk` + `kmod-ifb`（MTK 那套 ifb+HTB 的软件限速，与硬件 offload 互斥），出厂不在后台页面里配置它就是惰性的，不影响桥接转发。驱动里 `hook_toggle`（硬件 NAT）和 `qos_toggle`（硬件 QoS）默认都是 0，真正的开关是 `mtkhqos_util` 的 `/sbin/mtkhqos` 开机时按 `/etc/config/mtkhqos` 往 `/sys/kernel/debug/hnat/*` 里写，所以「想改出厂默认」就得改这份随包配置 —— 和改 `config_generate` 是同一种做法。**但上游把这份文件写成了 `config 'global'`（老式语法）：uci 眼里那是「类型为 global 的匿名段」，真名是一串哈希（`uci show` 里显示成 `mtkhqos.@global[0]`），而 `/sbin/mtkhqos` 是按名字取值的（`config_get hqos global hqos 0`），于是 `option hqos`、`option schX_*` 一律读不到，只能吃到脚本里的兜底默认（`hnat=1`、`hqos=0`），连 `uci set mtkhqos.global.hqos=1` 都只回一句 `Invalid argument`（真机 2026-12-05 实测）。`scripts/immortalwrt.sh` 把这一行改成具名的 `config global 'global'`，值一个都不动，选项这才真的生效。顺带纠正一个此前的假象：早先那次「把出厂默认改成 `hqos=1`」的提交因为这个问题其实是空操作，`qos_toggle` 从来没被打开过。**
- 硬件 HQoS（QDMA 分层整形）出厂**保持关**（包自带的 `hqos=0`、`schX_enable=0`），段名修好之后重新判断的结论也是不开：`/sbin/mtkhqos` 走 `hqos=1` 分支时会顺手 `echo 1 > /proc/sys/net/bridge/bridge-nf-call-{iptables,ip6tables}`（它要靠 iptables 打 mark 才能把帧分进 16 个 txq），对 `br-lan` 上挂着 `eth0.1`/`eth0.2`/`ra0`/`rax0` 的纯桥 AP 等于每帧桥接流量都要再进一遍 iptables；`qdma_schX` 还会拿 `schX_bw` 当上限压住端口带宽（单位 **Kbps**，填线速等于没限速，填 940000 就是主动留 6% 余量）。硬件 NAT 是白捡的，硬件整形是主动限速，AP 上通常不想要。要整形就自己打开：`uci set mtkhqos.global.sch0_bw='2350000'`（2.5G 网的板子必须调大，否则保证带宽按 1G 算）+ `uci set mtkhqos.global.hqos='1'` + `uci commit mtkhqos`（服务注册了 reload trigger 会自己重跑，不放心可手动 `/etc/init.d/mtkhqos restart`）。看是否生效：`cat /sys/kernel/debug/hnat/qos_toggle`、`cat /proc/sys/net/bridge/bridge-nf-call-iptables`（开整形时都应为 `1`；只开硬件 NAT 时这两个是 `0`、`hook_toggle` 是 `1`）。反过来，硬件 NAT 也想关掉、退回纯 CPU 桥接（真机复现卡顿时的退路）：`uci set mtkhqos.global.hnat='0'` + `uci commit mtkhqos`。`/etc/config/mtkhqos` 是 conffile，sysupgrade 会保留用户改过的值，构建期只改镜像里那份出厂默认；老设备保留配置升级上来的那份匿名段由首次开机的 `/etc/uci-defaults/99_drop_turboacc_config` 一次性改名。上游一旦挪动 `config 'global'` 这一行（连缩进都算），脚本 `::error` 停建；`mtkhqos_util` 被整个挪走则只 `::warning`，维持「option 读不到、只有硬件 NAT」的现状
- **Turbo ACC**（`luci-app-turboacc-mtk`，LuCI 里的「网络加速」）也已拆掉，连带 `kmod-tcp-bbr`、`kmod-ipt-fullconenat`、`iptables-mod-fullconenat`，`/etc/uci-defaults/99_drop_turboacc_config` 负责清首启残留。理由：这台设备的角色是纯桥接 AP —— `network.lan.proto='dhcp'` 直接从上游拿地址，没有 WAN、没有 NAT、没有路由，而 Turbo ACC 卖的是 conntrack offload 与 NAT 加速，三件事在这里都换不来收益。① 它的 uci-defaults 一检测到 `mtkhnat.ko` 就把首启默认写成 `fastpath=mediatek_hnat`，等于替我们打开硬件 NAT，但这件事 `/etc/config/mtkhqos` 自己就会做，不需要多一个包；② `xt_FULLCONENAT` 在没有 NAT 的设备上是死代码（ImmortalWrt 21.02 的防火墙还是 firewall4/nftables，这个 iptables 扩展更没人调用）；③ `tcpcca` 只影响 AP **本机**的 TCP —— 客户端网页的 TCP 栈在客户端自己那里，改它改变的只是管理页面本身的快慢。代价倒是很直接：`/etc/init.d/turboacc` 是 `START=90`，比 `mtkhqos` 的 `START=19` 晚，会在开机时覆盖 `hook_toggle`（「快速转发引擎」选禁用时它写 `echo 0`，于是桥接流量一个连接都没 offload 进 PPE —— 真机 `BIND_PPE0` 长期 0/16384 就是这么来的）；`start()` 结尾还无条件 `uci commit firewall` + `/etc/init.d/firewall restart`，每次「保存并应用」都白拉一次防火墙重启。真机上把 Turbo ACC 关掉之后网页立刻顺畅，嫌疑落在它顺手写下的 `tcp_congestion_control=bbr` 和这次 firewall 重启上，而不是 hook 本身：A/B 实测 hook 开与关对 AP 自身的 HTTP 吞吐没有差别（禁用 922/937/935 Mbit/s，启用 935/933/936 Mbit/s，32MB 文件）。拆包之后 `hook_toggle` 只由 `/etc/config/mtkhqos` 决定（`hnat` 默认 1 → 开机即开硬件 NAT，桥接流量这才真的进 PPE 绑定表），`tcp_congestion_control` 回到内核默认的 cubic，LuCI 少一个「网络加速」菜单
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
- `ncipollo/release-action` 的 `replacesArtifacts` 默认就是 `true`：同一个 tag 反复发版时，同名资产会被替换，不会堆出重复文件。但 `removeArtifacts` 默认 `false`，**本次没再产出的资产会永远留在同一个 Release 里**——目前两个 Release 都很干净，等哪天删机型或改 profile 命名时，记得在那一步加 `removeArtifacts: true`（代价：上传失败时 Release 会短暂没有资产），必要时再配合 `artifactErrorsFailBuild: true` 让上传失败直接判红。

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

