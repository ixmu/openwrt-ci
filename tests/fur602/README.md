# HONOR FUR-602 真机测试工装

CI 编出来的只是「看起来能刷」的镜像。这个目录负责回答另外一半问题：
**刷进真机之后，怎么在十分钟内确认它真的对了；不对的话，日志在哪、下一步查什么。**

所有脚本都跑在**编译机**上，通过 ssh 操作设备；设备端一条命令都不用装，
也不往仓库外写东西（除了你自己的证据目录 `~/fur602-results`）。
设备端命令一律按 BusyBox ash 方言写，所以脚本里看不到 `[[`、`grep -P`、bash 数组。

```
00-access.sh        找设备 + 打通 ssh（会动本机网卡，--down 可撤销）
10-bringup-check.sh 首次开机验收：12 组（11 组计分 + 1 组只出 INFO）、110 余条判据，FAIL 数即退出码
20-evidence.sh      一次性抓 42 项原始证据，脱敏后打 tar（贴 issue 用）
30-reboot-matrix.sh 反复重启做差分：MAC/主机名漂移、uci-defaults 残留、overlay 劣化
40-layout-switch.sh 双布局取证 + 改 mtd_layout_label + env 备份/恢复
50-fetch-firmware.sh 从 Release 取本次产物并强制 sha256 校验
90-selftest.sh      不上真机也能跑：造一台假 FUR-602（chroot + 命令桩）自测四阶段
lib.sh              公共封装：地址解析、known_hosts 自愈、dev/devq/devyes/have/mtd_table
```

---

## 0. 前置条件

| 项 | 要求 |
| :-- | :-- |
| 编译机 | bash + openssh-client；`00` 会 `ip addr add` 加别名，需要 root |
| 可选 | `sshpass`（没配公钥时走密码登录）、`jq`（10 里取 ubus JSON，没有就走 iwinfo 粗判分支） |
| 设备 | `root@192.168.1.1`，密码 `password`（`FUR602_PASS` 覆盖） |
| 网络 | 编译机与设备在同一个二层。本机编译机在 `10.0.0.7/24`，设备 lan 是 `192.168.1.1/24`，靠 `00 --lan-side` 加个 `192.168.1.2/24` 别名摸过去 |

刷机口接的是 **WAN 口**还是 LAN 口都行，但要清楚差别：24.10 的 firewall4 在 wan 区
`input` 默认 REJECT，**dropbear 只在 lan 侧收连接**。所以拿编译机直连 WAN 口时
`ssh root@192.168.1.1` 是连不通的，得把线插到 LAN1 或先 `./00-access.sh --lan-side`。

---

## 1. 一分钟版流程

```bash
cd tests/fur602

./50-fetch-firmware.sh --assets            # tag 上有哪些资产（CI 还在跑就 --wait）
./00-access.sh --lan-side --test           # 认设备、打通 ssh、把地址写进状态文件
./20-evidence.sh --label 刷前              # 老固件先留一份底（部分条目会空，正常）
./40-layout-switch.sh --dump-env           # u-boot env 备份：只有 1 副本，写坏了没得回退

# ……刷机（见 §2）……

./10-bringup-check.sh                      # 验收；刷的是大分区版就加 --expect expand
./20-evidence.sh --label 刷后              # 全量取证
./30-reboot-matrix.sh --count 10           # 稳定性（每轮 1-2 分钟）
./40-layout-switch.sh                      # 三处取证再核一遍布局自洽
```

`10` 的退出码就是 FAIL 条数（`echo $?`），非 0 不代表脚本坏了，代表有判据没过；
每条 FAIL 的详情里都写了下一步动作。

---

## 2. 刷机与两种 Flash 布局

U-Boot 用 **hanwckf/bl-mt798x**，靠环境变量 `mtd_layout_label` 决定下发哪套设备树，
`ubi` 卷因此有两种大小。CI 一次出两套（`CONFIG_TARGET_MULTI_PROFILE=y`），**互不通用**：

| `mtd_layout_label` | profile | `ubi` | `IMAGE_SIZE` | 资产名（tag `Immortalwrt-MT7981-6.6`） |
| :-- | :-- | :-- | :-- | :-- |
| `default`（env 没设时就是它） | `honor_fur-602` | 0x580000 起 64 MiB | `65536k` | `immortalwrt-mediatek-filogic-honor_fur-602-squashfs-{factory,sysupgrade}.bin` |
| `expand(114m)` | `honor_fur-602-expand` | 0x580000 起 114 MiB | `116736k` | 同上，多一段 `-expand-` |

习惯说的「144M 大分区」实际可用就是这 114 MiB：同一颗 128 MiB SPI-NAND，
出厂分区表本身只到 `0x77A0000`，末尾是 NMBM 保留区。

* **同一布局内升级**：`*-sysupgrade.bin`（LuCI 页面或 `sysupgrade -n`）。sysupgrade
  **复用**已有 ubi 卷（`target/linux/mediatek/image/filogic.mk` 里 `honor_fur-602` 那段
  注释写明了），所以它改不了布局。
* **换布局**：只能重刷**对应布局的 factory.bin**。流程是 `fw_setenv mtd_layout_label`
  → 立刻用那套 factory.bin 重刷；只改 env 不重刷 = 大概率起不来（`10` 里
  「env 标签与已刷镜像同 layout」专抓这一条）。
* **web failsafe**：按住 reset 上电，等 5 秒左右进刷写页 → `http://192.168.1.1` →
  上传 factory.bin 并在下拉里选目标布局（页面会顺手 `fw_setenv mtd_layout_label` +
  `saveenv`）。变砖回退也走这里，它不依赖 NAND 里的任何内核。
* 从 hanwckf 那套 5.4 老固件首次升到 expand：`sysupgrade -F` 跳过镜像兼容性检查，
  或者直接走 web failsafe 刷 factory.bin（更干净）。

`50-fetch-firmware.sh` 下载完强制过 `sha256sums`，不过就以非 0 退出：factory.bin
缺一段是变砖，不是报错。默认落在 `~/fur602-results/firmware/`。

---

## 3. 首次开机验收（`10-bringup-check.sh`）

判据分四档：`PASS`/`FAIL` 计进退出码，`INFO` 只记录现场，`SKIP` 表示设备上缺工具没法判。
分组（`--list` 可看）：

| 分组 | 抓什么 | 期望值从哪来 |
| :-- | :-- | :-- |
| 设备概况（INFO） | `uptime`、`uname -a`、内存/核数、SoC 温度 | 只出 INFO 不判分，`--only` 对它无效；「温度」为空说明 sysfs 路径没读到 |
| 身份与来源 | 发行版/版本/内核 `uname -n` | 主机名 = 现场读 `Factory@0x24` 那颗 WAN 出厂 MAC 的后 4 位（`Air-XXXX`），与机身铭牌、刷机前 LuCI 标题三方对齐 |
| 双布局自洽 | env 标签、DTB compatible、`/proc/mtd`、`ubinfo`、`/tmp/sysinfo/board_name` | 五处独立取证再交叉比对，任何一处对不上都会指名是哪处 |
| 出厂分区表 | 8/6 个分区的名字、偏移、大小、RO 位 | 偏移优先取 DTB 节点名 `partition@<hex>`（`/proc/mtd` 本身没有偏移列） |
| UBI 与 overlay | 三个卷、`/overlay` 是否 rw | LEB = PEB − 2×page = 126976（`filogic.mk`：128 KiB 擦块 / 2048 page） |
| 软件包名单 | 关键包是否真装进镜像 | 直接读 `.github/workflows/Immortalwrt-MT7981-6.6.yml` 的 `RELEASE_CHECK_PACKAGES`，与 CI 那道校验共用一个来源 |
| 无线 | wiphy 数、AP 数、SSID/信道/频段、Factory 里的 EEPROM 是否非全零 | EEPROM 由 DTS nvmem cell 读，`mt76` 不需要厂商 wapp |
| 网络 | `br-lan` 成员、lan/wan 设备、地址、DNS、firewall4 规则集 | 24.10 是 DSA：`br-lan` = `lan1 lan2 lan3`，`wan` 是独立 DSA 口 |
| LuCI 中文与时区 | zh-cn `.lmo`、`luci.main.lang=auto`、`Asia/Shanghai`/`CST-8` | `default-settings-chn` + `zoneinfo-asia` + `luci-i18n-base-zh-cn` |
| HTTPS | 自签证书、`listen_http(s)`、编译机 curl 设备 80/443 | 443 出厂不听 → 判 `SKIP` 而不是 FAIL（见 §6） |
| 服务与日志 | 8 个 init 服务 running、dmesg 致命关键字、logread 量 | — |
| 设备工具清单 | 设备上有哪些/没有哪些命令 | 提前把 `curl`/`tcpdump`/`jq` 这些没编进去的列出来，免得判据拿它们赌运气 |

```bash
./10-bringup-check.sh --list              # 只列分组
./10-bringup-check.sh --only 分区,中文     # 只记账带这些字的条目（注意：--only 过滤的是输出与
                                          # 计数，分组里的命令照样发到设备上）
./10-bringup-check.sh --expect expand     # 本次刷的是大分区版（等价 FUR602_EXPECT_LAYOUT）
FUR602_EXPECT_HOST=Air-1234 ./10-bringup-check.sh   # 覆盖期望主机名
```

`--expect` 默认 `auto`：认设备自己是什么就是什么，但仍要求五处证据自相一致。

---

## 4. 取证（`20-evidence.sh`）

```bash
./20-evidence.sh --label 刷后          # 落到 ~/fur602-results/<UTC 时间戳>/ 并打 tar
./20-evidence.sh --no-tar --only 日志,分区   # 只收两类，留目录方便就地 grep
./20-evidence.sh --list                 # 42 项都收什么，不连设备
./20-evidence.sh --show-secrets         # 关掉脱敏（默认脱 wireless key=、/etc/shadow、authorized_keys）
```

落盘结构：`meta.txt`（时间/目标/两端命令版本）、`raw/<条目>.txt`（第一行注释写明跑的是
什么命令）、`INDEX.txt`（条目/状态/行数）、`<时间戳>.tar.gz`。
设备上没 `curl` 也没 `tcpdump`，现场想「再多看一眼」就得再连一次 ssh；128 MiB 内存的
机器 `logread`+`dmesg` 也就几百 KB，先整包拽回来离线看更快——所以默认一次收全。

## 5. 稳定性（`30-reboot-matrix.sh`）与布局（`40-layout-switch.sh`）

```bash
./30-reboot-matrix.sh --count 10              # 每轮：抓快照 → reboot → 等 ssh 回来 → diff
./30-reboot-matrix.sh --count 2 --settle 60   # 每轮多静置 60s（查慢启动/慢 DHCP）
./30-reboot-matrix.sh --no-reboot             # 只抓一次快照，先看字段长什么样
```
每轮快照落在 `~/fur602-results/reboot-matrix/round-N.env`，汇总表 `reboot-matrix.tsv`
（`column -t -s'\t'` 看）。它专抓三类问题：主机名/MAC 跨重启漂移、uci-defaults 没自删、
overlay 与可用内存逐轮劣化。相关环境变量：`FUR602_REBOOT_SETTLE`（默认 30s）、
`FUR602_REBOOT_WAIT`（等 ssh 回来上限，默认 240s）。

```bash
./40-layout-switch.sh                    # 只读：env / DTB / ubi 大小三处取证 + 结论
./40-layout-switch.sh --set expand --yes # 改 env（改之前自动 dump 一份 env）
./40-layout-switch.sh --restore <备份> --yes
```
u-boot env 只有 1 个副本（`uboot-envtools/files/mediatek_filogic` 里
`ubootenv_add_uci_config` 最后一个参数是 1，envsize `0x20000` 落在 512 KiB 的
`u-boot-env` 分区开头），写坏了没有备份可回退，只剩重刷 bl-mt798x 的 web failsafe。

---

## 6. 刷完一定会看到的四条行为变化

都不是 bug，写在这里免得当成回归：

1. **443 不听。** 上游 `uhttpd.config` 出厂就把 `list listen_https` 注释掉了，`10` 因此判
   `SKIP`。要 HTTPS：
   `uci add_list uhttpd.main.listen_https '0.0.0.0:443'; /etc/init.d/uhttpd restart`。
2. **`br-lan` 的 MAC 每次开机都可能变。** bl-mt798x 本机型开着
   `CONFIG_NET_RANDOM_ETHADDR`，env 里又没有 `ethaddr`（真机见过 `2a:36:af:60:48:a9`，
   本地管理位为 1），内核拿不到出厂 MAC 就现摇一颗。主机名不受影响——注入的
   `99_device_hostname` 直接读 `Factory@0x24`。想让 MAC 也稳：
   `fw_setenv ethaddr 08:84:fb:0e:2a:a4`（WAN 侧出厂 MAC，`00-access.sh` 会把你自己的值算出来打出来）。
3. **口名换了。** 老固件是交换机 VLAN 子接口，24.10 走 mt7531 DSA，逻辑口是
   `lan1 lan2 lan3` + `wan`，`br-lan` 成员就是这三个。别按老口名写脚本。
4. **`mtd_layout_label` 出厂没设。** u-boot 按 `default` 处理
   （bl-mt798x `board/mediatek/common/mtd_layout.c` 的 `get_mtd_layout_label()`）。

## 7. 手工调试速查

设备端命令都是 BusyBox ash + BusyBox applet，**这些没有**：
`curl`、`tcpdump`、`ethtool`、`jq`、`ss`、`od`、`xxd`、`realpath`、`timeout`、`usleep`、
`blockdev`、`mtdinfo`（mtd-utils 没选）、`iptables`（fw4 只吃 nft）、`openssl` 命令行
（只有 `libopenssl` 这个库）。**有**：`uclient-fetch`（同时是 `/usr/bin/wget`）、`ip`、
`netstat`、`nft`、`iw`、`iwinfo`、`logread`、`dmesg`、`nslookup`、`hexdump`、`awk`/`sed -E`、
`fw_printenv`/`fw_setenv`、`ubinfo`、`mtd`。

```bash
H=root@192.168.1.1; P=password
ssh $H 'logread | tail -60'                       # 全量日志（含开机早期）
ssh $H 'dmesg | grep -iE "nmbm|ubi|mt79|eeprom|error|oops"'
ssh $H 'fw_printenv'                              # 布局开关、ethaddr
ssh $H 'cat /proc/mtd; ubinfo -a'
ssh $H 'ubinfo; ubidetach -p /dev/mtd5 2>/dev/null; true'   # 卷不对时先看 detach 再重来
ssh $H 'for s in network rpcd uhttpd dnsmasq firewall sysntpd; do /etc/init.d/$s running && echo "RUN $s"; done'
ssh $H 'uci show network; uci show wireless; uci show luci'
ssh $H 'iwinfo | head -40'                        # SSID/信道/Mode
ssh $H 'ls -l /www/luci-static/; ls /usr/share/luci/i18n'    # 白屏/没中文先看这两处
ssh $H 'cat /proc/net/tcp /proc/net/tcp6 | awk "\$4==\"0A\"{print \$2}"'  # 在听哪些端口
ssh $H 'head -5 /proc/meminfo; cat /proc/buddyinfo'
ssh -o UserKnownHostsFile=/dev/null $H 'sh -c "echo hi"'     # host key 每次重刷都变
```

`00-access.sh` 学到过设备 MAC？它在 `~/.local/state/fur602/mac_hints`，`--show` 能看。
`10`/`30`/`40` 都优先读环境变量 `FUR602_HOST`，其次读这个状态文件，最后才用
`root@192.168.1.1`，所以每次重刷后只要 `00 --test` 一次，后面几条就不用再敲地址。

## 8. 不上真机的自测（`90-selftest.sh`）

```bash
./90-selftest.sh                 # 四阶段全跑（约 2-3 分钟）
./90-selftest.sh --stage 3 --keep    # 只跑假设备判据，跑完保留假根
./90-selftest.sh -v              # 把 10 在假设备上的完整判据输出贴出来
```

| 阶段 | 断言什么 |
| :-- | :-- |
| 1 | 八个脚本 `bash -n` 过、有可执行位、`--help` 通路在 |
| 2 | `lib.sh` 的地址解析（v4/v6/带端口/`%zone`）、`mtd_table` 偏移取自 DTB、known_hosts 自愈命令拼装 |
| 3 | 造一台假 FUR-602（chroot + busybox 软链 + `ssh` 桩 + `ubus`/`uci`/`fw_printenv`/`iwinfo`/`nft` 桩 + DTB/`/proc/mtd`/i18n/sysfs `device/driver` 夹具），把 10/20/30/40 真跑一遍；740 余条断言，含 default / expand / env 与镜像不一致 三种布局形态，外加「截获到的每条设备端片段先过 `ash -n`，再查它在设备上不存在」的片段级检查（约 540 条片段） |
| 4 | 静态约束：不给 bash 内置变量赋值、不带引号的 heredoc 只喂一行展开、设备端不用 gawk 专属函数、不调没编进镜像的 applet、README 交叉引用不漂 |

已知**不仿真**的部分（这些只能靠真机）：

* 假根是 chroot，设备的 device cgroup 拦 `open()`——本机容器里要靠
  `mount --bind /dev/null $FR/dev/null` 绕过，脚本自己会处理；
* 桩清单是有限的：`ubus`/`uci`/`fw_printenv`/`iwinfo`/`nft`/`wifi`/`mtd`/`dmesg`/`logread`
  之外的一律返回 `{}` 或空串，判据走到没桩的分支就只会拿到空值；
* `30` 在假根里不会真重启（`reboot` 桩只换 `boot_id`），等设备回来的那段时间没测；
* `10` 的「编译机有 jq / 没 jq」是两条分支，自测用 `A|B` 任一命中判定；v6 地址的
  `[addr]` URL 拼装分支只在真机测；
* 假根里 python `http.server` 顶 uhttpd，让「编译机 curl 设备 80」那条判据真跑（跑一次自测
  会临时占本机 80 端口，退出时 trap 里杀掉；TLS 那条只能保持 SKIP，出厂 `listen_https` 本来是
  注释行）。本机 80 已被占用、或缺 python3/curl 时不硬来：那条自测记成 INFO，判据只在真机上验。
* 概况分组里的 `温度` / `wiphy` 两条 INFO 有专门的夹具断言钉着（假根里造了
  `thermal_zone0/temp` 与 `phy0/device/driver` 链，断言它们必须被读出值）。这两条是为了锁死
  一类静默失效：**单引号交给 `sh -c` 的片段里写 `"\$z"`，ash 会在双引号内把 `\$` 剥成字面量
  `$`**，于是 `[ -e "$z/temp" ]` 变成判断字面路径、永远为假，INFO 空值又不判红，真机上完全看不出来
  （`"\$1"` 交给 awk 当程序文本时才需要，那种场合照旧写反斜杠）。

## 9. 验收表（真机刷完照这个打勾）

| # | 检查 | 命令 | 通过标准 |
| :-- | :-- | :-- | :-- |
| 1 | 能进系统 | `./00-access.sh --test` | ssh 通，地址写进状态文件 |
| 2 | 布局自洽 | `./10-bringup-check.sh --expect <布局>` | `双布局自洽` 分组全 PASS，FAIL 数为 0 |
| 3 | 分区表 | 同上（`--only 分区`） | default 8 区 / expand 6 区，偏移与 DTB 节点名一致 |
| 4 | overlay 可写 | 同上（`--only overlay`） | `/overlay` rw、三卷齐、LEB=126976 |
| 5 | 无线起没起 | 同上（`--only 无线`） | 2.4G + 5G 各 1 个 AP、channel≠0、Factory EEPROM 非全零 |
| 6 | 中文与时区 | 同上（`--only 中文`） | zh-cn `.lmo` 在、`lang=auto`、`Asia/Shanghai`/`CST-8` |
| 7 | LuCI 可访问 | 浏览器 `http://192.168.1.1/cgi-bin/luci/` | 登录页正常、非白屏 |
| 8 | 包名单 | 同上（`--only 包`） | `RELEASE_CHECK_PACKAGES` 全命中（CI 里也有一道同样的校验） |
| 9 | 重启 10 次不劣化 | `./30-reboot-matrix.sh --count 10` | `boot_id` 每轮变、`udef_present=no`、`root_ro=rw`、`mem_avail` 不掉趋势、`https=closed`（除非自己开了） |
| 10 | 证据齐 | `./20-evidence.sh --label 刷后` | `INDEX.txt` 里没有 `FAIL` 条目，tar 包能解开 |

## 10. 现象 → 先查哪里

| 现象 | 先跑 | 大概率原因 |
| :-- | :-- | :-- |
| 刷完完全连不上 | `./00-access.sh --lan-side` 后再 `--test`；`40 --dump-env` | 线在 WAN 口（dropbear 不听）；或 env 说的布局和刷进去的镜像不是一套 |
| 起不来/掉回 web failsafe | 断电按 reset 上电 → 刷对应布局的 factory.bin | 换布局只改了 env；或 `u-boot-env` 分区写坏（只有 1 副本） |
| `ubi` 挂不上、`/overlay` 只读 | `./20-evidence.sh --only ubi,分区` 后翻 `raw/` | rootfs_data 太小（default 64 MiB 挤）、NMBM 标了坏块 |
| 无线起不来 / 只有一频段 | `./20-evidence.sh --only 无线` + `dmesg \| grep -i mt79` | EEPROM nvmem 没读到（Factory RO 位/偏移错）、`mt7981-wo-firmware` 没装、`mt7915e` 被 blacklist |
| 主机名不是 `Air-XXXX` | `./10-bringup-check.sh --only 主机名`；`ls /etc/uci-defaults/` | `Factory@0x24` 读出全零；uci-defaults 被上一版镜像的 `AP-*` 值挡住；用户自己改过名（脚本只动出厂默认值） |
| LuCI 白屏 | `./20-evidence.sh --only luci` | `luci-lib-base`/主题没落地、`/www` 权限 |
| 没有中文 | `ls /usr/share/luci/i18n` | `luci-i18n-base-zh-cn` 没进镜像（`RELEASE_CHECK_PACKAGES` 里有点它） |
| wan 拿不到 IP | `./20-evidence.sh --only netifd,routes,dns` | WAN/LAN 口接反（板子只有一处 `ucidef_set_interfaces_lan_wan "lan1 lan2 lan3" wan`）、上游要求 VLAN |
| 跑一晚就死 | `./30-reboot-matrix.sh --count 30 --settle 120` + `raw/thermal`、`raw/mem` | 128 MiB 内存 + 无散热：先看 `MemAvailable` 趋势和 `thermal_zone*/temp` |

## 11. 环境变量总表

| 变量 | 默认 | 用在 |
| :-- | :-- | :-- |
| `FUR602_HOST` | 状态文件 → `root@192.168.1.1` | 全部连设备脚本。支持 `root@ip`、`root@ip:2222`、`root@fe80::…%eth0`、`root@[fe80::…%eth0]:22` |
| `FUR602_PASS` | `password` | `sshpass` 走密码登录时 |
| `FUR602_AUTH` | `auto` | `auto`/`key`/`password`/`insecure`（后者等于 `-o StrictHostKeyChecking=no`） |
| `FUR602_OUT` | `~/fur602-results` | 证据、env 备份、固件下载、重启矩阵落盘 |
| `FUR602_STATE` | `~/.local/state/fur602` | `known_hosts`、`host`、`mac_hints` |
| `FUR602_EXPECT_LAYOUT` | `auto` | `10`：`default`/`expand` 时按指定布局校 DTB compatible、分区数、env 标签 |
| `FUR602_EXPECT_HOST` | 现场算 | `10`：覆盖期望主机名 |
| `FUR602_REBOOT_SETTLE` / `_WAIT` | `30` / `240` | `30`：静置秒数 / 等 ssh 回来上限 |
| `FUR602_IFACE` / `_LAN_ALIAS` / `_LAN_IP` / `_OUI` | `eth0` / `192.168.1.2/24` / `192.168.1.1` / `08:84:fb` | `00`：本机网卡、别名、按出厂 OUI 认设备（置空则不按 OUI 认） |
