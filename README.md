<img width="768" src="https://github.com/openwrt/openwrt/blob/main/include/logo.png"/>

## 特别提示 [![](https://img.shields.io/badge/-个人免责声明-FFFFFF.svg)](#特别提示-)

- **本人不对任何人因使用本固件所遭受的任何理论或实际的损失承担责任！**
- **本固件禁止用于任何商业用途，请务必严格遵守国家互联网使用相关法律规定！**

## 项目说明 [![](https://img.shields.io/badge/-项目基本介绍-FFFFFF.svg)](#项目说明-)

- 固件默认管理地址：`192.168.1.1` 默认用户：`root` 默认密码：`password`
- 源码：[LiBwrt](https://github.com/LiBwrt/openwrt-6.x)
- 源码：[immortalwrt](https://github.com/immortalwrt/immortalwrt)
- 云编译来源：https://github.com/haiibo/OpenWrt

## CI 构建说明 [![](https://img.shields.io/badge/-工作流参数-FFFFFF.svg)](#ci-构建说明-)

| 工作流 | 触发 | 源码 / 分支 | 配置文件 | 定制脚本 | Release Tag |
| :-- | :-- | :-- | :-- | :-- | :-- |
| `Immortalwrt-MT7981-5.4.yml` | 每天 03:00（Asia/Shanghai）、push、手动 | `ixmu/immortalwrt-mt798x` @ `codex/mtk-wappd-roaming`（PR 合入后改回 `openwrt-21.02`） | `configs/mt7981-5.4.config` | `scripts/immortalwrt.sh` | `Immortalwrt-MT7981-5.4` |
| `LiBwrt-IPQ60XX-6.12.yml` | 每天 03:00（Asia/Shanghai）、手动 | `LiBwrt/openwrt-6.x` @ `25.12-nss` | `configs/ipq60xx-6.12.config` | `scripts/libwrt.sh` | `LiBwrt-IPQ60XX-6.12` |

工作流里可调的开关：

- `CACHE_TOOLCHAIN`：是否用 `HiGarfield/cachewrtbuild` 缓存 toolchain。**缓存 key 不包含 `.config`**，只由 `REPO_BRANCH` + 机型决定，改配置不会让缓存失效。
- `UPLOAD_BIN_DIR` / `FIRMWARE_RELEASE`：产物传 Artifact 还是直接发 Release。
- `CONFIG_CHECK`：`make defconfig` 之后逐项核对 `CONFIG_FILE` 里请求的 `=y`/`=m` 是否仍然生效，分两类结果：
  - **未生效**：请求过、defconfig 后连 `=y`/`=m` 都没有（上游改名、删包或依赖不满足）。`strict`（默认）下立刻失败，避免白等几个小时后才发现插件没编进去；`warn` 只在 Job Summary 与注解里报告；`off` 跳过。
  - **改值**：开关还在，只是 `=y` 和 `=m` 互换（被别的选项 `select` 成内置，或依赖被拆成模块）。只写进 Job Summary，不会让构建失败。
  - 上游改名/删包导致 nightly 突然变红时，先按 Summary 的清单清理 config，再考虑临时用 `warn`。

其它固定行为：

- 每个工作流带 `concurrency` 排队，`timeout-minutes: 360`，`permissions: contents: write`（发布 Release 用）。
- `Organize Files` 会校验 `sha256sums`、软件包目录和镜像是否真的存在（`ipk`/`apk` 两种后缀都收，切换源码分支后不用改工作流），并在 run 页面的 **Job Summary** 列出产物清单（文件名 + 大小）。
- `MT7981` 的 push 触发带 `paths` 过滤：只有工作流、`configs/mt7981-5.4.config`、`scripts/immortalwrt.sh` 变动才会重新编译。
- 新增机型时请在 config 顶部写上 `CONFIG_TARGET_BOARD` / `CONFIG_TARGET_SUBTARGET`（工作流靠它们拼缓存 key 和产物名，仓库里两个 config 都已经写好）。缺这两行时会退回从 `CONFIG_TARGET_xxx_yyy=y` 猜机型，猜不出来直接报错。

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

