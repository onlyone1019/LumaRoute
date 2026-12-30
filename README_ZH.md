<div align="center">
  <img src="Resources/AppIcon/LumaRoute-icon.png" alt="LumaRoute 图标" width="112" />
  <h1>LumaRoute</h1>
  <p><strong>为 macOS 打造的原生代理管理工具</strong></p>
  <p>订阅、节点、分流与网络接管，在一个轻巧的桌面应用里完成。</p>
  <p>
    <img alt="macOS 14 或更新版本" src="https://img.shields.io/badge/macOS-14%2B-111827?logo=apple&amp;logoColor=white" />
    <img alt="SwiftUI 原生界面" src="https://img.shields.io/badge/UI-SwiftUI-F05138?logo=swift&amp;logoColor=white" />
    <img alt="Mihomo 内核" src="https://img.shields.io/badge/Core-Mihomo-0A84FF" />
    <img alt="支持中英双语" src="https://img.shields.io/badge/Languages-EN%20%7C%20%E7%AE%80%E4%BD%93%E4%B8%AD%E6%96%87-5856D6" />
    <img alt="正式版" src="https://img.shields.io/badge/Status-Stable-34C759" />
  </p>
  <p>
    <a href="README.md">English</a> ·
    <strong>简体中文</strong> ·
    <a href="#视频介绍">视频介绍</a> ·
    <a href="#功能一览">功能一览</a> ·
    <a href="#界面展示">界面展示</a> ·
    <a href="#下载安装">下载安装</a> ·
    <a href="#构建与安装">源码构建</a> ·
    <a href="#快速上手">快速上手</a> ·
    <a href="#常见问题">常见问题</a>
  </p>
</div>

<br />

<img src="docs/images/overview.png" alt="LumaRoute 概览：连接状态、当前节点和流量趋势，使用演示数据" width="100%" />

LumaRoute 使用 **SwiftUI + AppKit** 构建桌面界面，由独立的 **[Mihomo](https://github.com/MetaCubeX/mihomo)** 内核处理代理与分流。保留订阅提供的策略组和规则，同时提供本地覆盖、自动选择、多订阅组合、链式代理、离线**链路地图**与菜单栏快捷操作。

> 提供 Apple Silicon 和 Intel 安装包，也支持本机自行构建。

## 视频介绍

约 95 秒速览 LumaRoute 原生界面、菜单栏常驻、多订阅组合、链式代理、规则分组、快捷分流与局域网扫码共享（v0.1.33 演示数据录制，建议开启声音观看）：

https://github.com/user-attachments/assets/b0d5cb0a-f19a-4dfe-95ee-197c0421b20c

## 功能一览

| 功能 | 支持内容 |
| --- | --- |
| **订阅管理** | 链接、文件与拖放导入；支持 YAML、URI 和 Base64 节点配置；多配置切换、手动及定时更新 |
| **订阅兼容** | 每个订阅独立设置 User-Agent；区分网络、HTTP、格式及内核校验错误；失败保留上次可用配置 |
| **多订阅组合** | 合并去重多个订阅与节点源，仅暴露单一可见策略组 `主代理`（内置自动故障转移、自动最低延迟与国内直连分流） |
| **节点与策略组** | 单订阅保留原分组名称、顺序与引用；节点切换、分组测速、批量测速、地区筛选与延迟排序 |
| **链式代理** | 支持自动故障转移前置、指定订阅前置或手动前置节点，搭配落地节点创建独立链路出口并支持完整链路测速 |
| **局域网共享** | 可将混合代理端口共享给私网设备，强制用户名密码认证；默认关闭，控制接口仍仅监听本机 |
| **自动切换** | 保持订阅策略、最低延迟选择、故障转移；按订阅保存本地策略，支持恢复自动选择 |
| **规则订阅** | 内置 Loyalsoldier 的 13 个规则集；选择目标策略组、匹配优先级与更新周期；失败保留旧规则 |
| **自定义规则** | 域名、域名后缀、关键词、IPv4 / IPv6 网段、GEOIP 与 GEOSITE；支持排序、撤销与应用 |
| **快捷与应用分流** | 从连接右键选择出口；可选择应用，按进程名称或完整路径分流；连接详情显示命中规则、来源订阅和节点 |
| **[服务检测](docs/guides/service-checks.md)** | 匿名检查 16 项服务，按当前路由检测，或比较指定节点和完整链路。支持按服务、状态筛选和单项重测 |
| **网络诊断** | 检查控制接口、代理端口、系统代理、TUN 状态、DNS 和真实出口访问；可取消，不修改配置 |
| **更新变化** | 显示订阅节点及策略组增删、节点参数变化，提示原选中节点被移除 |
| **系统代理与 TUN** | 独立开关；可配置协议栈、路由、DNS、MTU、IPv6 与局域网排除 |
| **连接与日志** | 支持实时列表与纯离线矢量**链路地图**切换（多跳中转/落地拓扑、高并发走廊聚合与隐私起点模式）；按进程、目标、协议和策略筛选连接；关闭单条或全部连接；搜索日志、暂停及导出诊断 |
| **菜单栏常驻** | 原生级联菜单、节点切换、双行实时速率、测速、系统代理与 TUN 快捷操作 |
| **中英双语界面** | 原生支持简体中文与英文界面，默认跟随 macOS 系统语言（非中文系统自动兜底英文），可在「设置 → 通用」手动切换并平滑重启 |
| **维护与恢复** | 内核和 GEO 数据更新、校验与回退；本地备份、恢复与后台服务安装后自动刷新 |
| **应用内更新（开发版）** | 接入 Sparkle；手动检查、下载、签名校验、安装并自动重新启动，保留配置与原有网络开关 |

## 界面展示

以下为使用演示数据的真实应用截图。

<p><strong>连接 · 链路地图（纯离线矢量拓扑）</strong></p>
<img src="docs/images/chain-map.png" alt="LumaRoute 链路地图演示：纯离线矢量世界底图、多跳链式代理中转与落地节点、实时连接筛选" width="100%" />

<br /><br />

<table>
  <tr>
    <td width="50%"><strong>订阅管理</strong><br /><img src="docs/images/subscriptions.png" alt="订阅管理演示：多配置、额度与更新状态" /></td>
    <td width="50%"><strong>代理与策略组</strong><br /><img src="docs/images/proxies.png" alt="代理页演示：分组、节点选择与测速入口" /></td>
  </tr>
  <tr>
    <td><strong>规则订阅</strong><br /><img src="docs/images/rule-subscriptions.png" alt="规则订阅演示：规则集、策略映射和更新周期" /></td>
    <td><strong>系统代理与 TUN</strong><br /><img src="docs/images/tun-settings.png" alt="网络设置演示：系统代理、TUN、协议栈与 DNS" /></td>
  </tr>
  <tr>
    <td><strong>连接查看器</strong><br /><img src="docs/images/connections.png" alt="连接页演示：进程、目标、策略、流量和连接详情" /></td>
    <td><strong>运行日志</strong><br /><img src="docs/images/logs.png" alt="日志页演示：级别、来源、搜索与诊断导出" /></td>
  </tr>
</table>

<details>
  <summary>查看自定义规则界面</summary>
  <br />
  <img src="docs/images/custom-rules.png" alt="自定义规则演示：类型、匹配内容、目标策略与执行顺序" width="100%" />
</details>

## 下载安装

安装包已包含极简多订阅组合：在“订阅 → 组合订阅”勾选 2 至 16 个来源并启用后，代理页与菜单栏仅展示单一可见策略组 `主代理`（内置自动故障转移、自动最低延迟与去重节点，默认自带局域网/国内直连分流），可在“规则”页通过自定义规则或规则订阅精细分流，并在组合内配置带自动故障转移前置的链式代理。普通订阅的“启用”按钮仍可直接切回单订阅模式。

同时提供“连接 → 右键创建分流”、“规则 → 应用分流”、“概览 → 网络诊断”和订阅更新变化详情。按应用分流需规则模式和具备进程识别权限的后台服务；应用使用辅助进程联网时，优先从实际连接创建规则。详见 [快捷分流与诊断验收记录](docs/guides/routing-tools.md)。

**当前正式版：[0.3.2 · Build 77](https://github.com/onlyone1019/LumaRoute/releases/tag/v0.3.2)** · macOS 14+ · Apple Silicon / Intel

> **首次打开前请确认混合端口空闲。** 即使关闭「启动时连接」，每次冷启动也可能强制结束占用混合端口的其他服务，导致未保存的数据丢失。新安装默认使用 19790，升级保留原有端口。系统代理开启时，DNS 和 IP 设置写入可能等待，请先关闭系统代理再修改。

**从 Build 21 及以后版本更新，保留现有 SQLite 业务数据；从 Build 20 或更早版本更新不自动迁移旧 JSON、订阅文件或钥匙串数据，需重新添加订阅，旧文件原样保留。**

| 下载 | 安装方式 |
| --- | --- |
| [Apple Silicon · DMG（推荐）](https://github.com/onlyone1019/LumaRoute/releases/download/v0.3.2/LumaRoute-0.3.2-build.77-macos-arm64.dmg) | M 系列 Mac；打开后安装到应用程序 |
| [Apple Silicon · ZIP](https://github.com/onlyone1019/LumaRoute/releases/download/v0.3.2/LumaRoute-0.3.2-build.77-macos-arm64.zip) | M 系列 Mac；解压后放入“应用程序” |
| [Intel · DMG（推荐）](https://github.com/onlyone1019/LumaRoute/releases/download/v0.3.2/LumaRoute-0.3.2-build.77-macos-x86_64.dmg) | Intel Mac；解压后放入“应用程序” |
| [Intel · ZIP](https://github.com/onlyone1019/LumaRoute/releases/download/v0.3.2/LumaRoute-0.3.2-build.77-macos-x86_64.zip) | Intel Mac；解压后放入“应用程序” |
| [SHA-256 校验文件](https://github.com/onlyone1019/LumaRoute/releases/download/v0.3.2/SHA256SUMS.txt) | 核对下载文件的完整性 |

也可通过 [Homebrew](https://github.com/onlyone1019/homebrew-tap) 安装：

```bash
brew tap onlyone1019/tap
brew trust onlyone1019/tap # Homebrew 6+ 首次信任第三方 Tap
brew install --cask onlyone1019/tap/lumaroute
```

更新旧版前先关闭系统代理与 TUN，再退出并在原安装位置替换应用。重新打开后会自动判断服务是否需要同步，点击“完成更新”并在 macOS 授权窗口确认即可。安装包包含内核、GEO 数据与后台服务资源，无需另外下载编译工具。

0.3.2 修复睡眠唤醒或网络恢复后需要手动重连的问题。仅系统代理失效时，保留运行正常的内核和 TUN。点击「暂停连接」可取消恢复。

0.3.1 将 Mihomo 内核和节点解码器同步升级至 v1.19.36，改进应用自更新后的进程路径识别，并修复旧版 Shadowsocks 和 Trojan 链接导入。

0.3.0 新增流量历史与每日额度提醒、节点质量历史与标注、临时分流和规则模拟。详见 [网络管理指南](docs/guides/network-management.md)。

0.2.3 新增 16 项服务检测，可查看当前路由、对比节点和代理链，无需切换主策略。

0.2.1 将内核和节点解码器同步升级至 Mihomo v1.19.35，修复 TUN 模式下特定 UDP 直连回环问题，改进 Hysteria2 链接导入。

0.2.0 新增密码加密备份，改进配置保存失败后的回滚和网络恢复。

0.1.40 修复切网和休眠唤醒时的连接恢复，合并重合的清理请求，并加固后台服务超时处理和超长日志脱敏。

0.1.39 优化连接性能与长期常驻稳定性：默认开启 `tcp-concurrent`、`unified-delay`、懒加载健康检查（`max-failed-times: 2`）、`default-nameserver`、`fake-ip-filter` 与不改写目标地址的 `sniffer`；睡眠唤醒与真实主出口网卡/网关切换时防抖清理僵死连接；按系统代理/TUN 模式自适应 `find-process-mode` 并新增连接进程 ID 缓存与有限负缓存；控制面改用独立无代理会话（连接池上限 32），并加固 XPC 超时取消、日志单行 64 KB 上限与 SQLite 5s 锁等待。

0.1.38 优化连接页「链路地图」视角体验：在列表/地图及侧栏页面切换时持久保留当前地图视角与缩放，消除实时连接短暂归零后再恢复引起的自动跳动，打开/关闭右侧 300pt「连接详情」面板时保持地图比例稳定无缩放跳变，并确保暂停或静默态下拖拽/缩放即时重绘。

0.1.37 在连接页新增纯离线矢量「链路地图」（列表 / 链路地图切换）：内置 Natural Earth 1:50m 矢量世界底图与零依赖 `geoip.metadb` 离线查询，支持自动时区起点识别、截图隐私隐藏位置与 24 个全球城市手动选择，完整还原多跳链式代理拓扑与 `O(N)` 高并发走廊聚合，并与右侧连接详情面板双向联动（同步支持英/简中/繁中三语）。

0.1.36 将代理、概览、规则、设置与订阅页面的分段控件统一升级为中性色 `LumaSegmentedControl`，将系统强调蓝严格保留给主操作按钮，并补齐防抖定宽、减弱动态效果适配、键盘方向键导航、焦点环、窗口失焦态与 VoiceOver 原生分段语义。

0.1.35 使用标准 macOS Squircle 网格纯矢量重绘 1024×1024 微立体玻璃应用图标，并将菜单栏图标升级为与品牌统一的纯矢量 `L` 光路节点模板图标（运行时按屏幕缩放倍率直接绘制），同时在文档中补充 Homebrew Cask 安装方式。

0.1.34 新增完整繁体中文（`zh-Hant`）本地化支持（自动适配台湾/香港/澳门系统区域并在「设置 → 通用」可选切换），将三语本地化与 `.stringsdict` 复数格式校验接入 CI，并修复国际化后的回归测试与更新中英文介绍视频。

0.1.33 新增原生中英双语本地化（默认跟随系统，缺省英文）与应用内语言切换，修复语言切换/一键重启双开问题与策略组展开闪烁，并更新中英文 README 与新版界面截图。

0.1.32 自定义规则新增单层可折叠分组（文件夹）：支持整组三态启停、批量切换目标策略、组内独立策略与私有类型拖拽移入/移出，并联动应用分流徽标及连接/应用新建分流弹窗的分组选择。

0.1.31 区分局域网共享设备连接展示为「局域网 (IP)」并跳过本机扫描；修复深色切回跟随系统卡死、优化设置页暗色渲染，并批量修复切核回滚、备份导出、节点筛选与交互边界问题。

0.1.30 统一动作下拉菜单、局域网密码默认掩码、规则页主按钮与删除确认、详情栏关闭按钮及多项 macOS HIG 视觉细节，并新增自动化 UI 门禁。

0.1.29 精简局域网共享与扫码弹窗布局，压缩设置页、规则页和概览页的冗余说明文案。

0.1.28 修复局域网共享二维码弹窗标签挤压换行和端口显示千分位逗号的问题。

0.1.27 升级局域网共享：支持 `.local` 固定域名与当前 IP 一键切换、小火箭 / 通用 SOCKS5 / Surge / HTTP 多格式一键复制，以及原生二维码扫码导入（适配 iPhone 与安卓）。

0.1.26 全面优化日常使用体验：统一单击切换节点与动态地区筛选、重整设置页与局域网 IP 展示、精简菜单栏、新增规则预设与连接暂停刷新、诊断自动总结、内核自动暂退更新及备份自选目录导出。

0.1.25 将两种多订阅组合统一为「主代理」，支持自动故障转移、自动最低延迟和手选出口。

0.1.24 修复单组模式下的 DNS 规则集兼容问题。订阅页的单条「更新」会同步刷新该订阅的 HTTP 节点源。

0.1.23 新增多订阅「单组模式」。在「订阅 → 组合订阅」选择单组模式并启用后，菜单栏与代理页只显示「聚合节点」。选定出口后，新连接统一走该出口。

0.1.22 支持在「订阅 → 添加订阅」直接粘贴 `socks5h://` 或 `socks5://` 链接。导入为本地节点后，可与机场订阅组合并设为链路落地。

0.1.8 已接入应用内更新：在原有“检查更新”入口下载新版，完成后选择“安装并重新启动”，应用会自动退出、替换并重新打开，保留订阅、规则、节点选择和外观设置。下载期间继续使用；安装时短暂暂停代理，重启后按更新前的状态恢复。后台服务绑定构建，重启后可能弹出管理员授权；取消后可通过原有“完成更新”入口重试。第一版仅手动检查更新，不自动下载或安装。0.1.7 及更早版本首次迁移仍需手动安装一次；已安装带 Sparkle 版本的用户可直接检查更新。发布流程见 [应用内更新说明](docs/guides/app-updates.md)。

这是未公证的本地签名安装包，下载后可能被 macOS 阻止。确认来源后，可在“系统设置 → 隐私与安全性”按系统提示手动允许打开；系统仍不允许时，可使用下面的源码构建方式。完整说明见 [0.3.2 发布说明](docs/releases/v0.3.2.md)。

请按芯片架构选择安装包：M 系列使用 `arm64`，Intel 使用 `x86_64`。Intel 包在 Apple Silicon 上完成交叉编译、架构和签名校验，尚未完成 Intel 真机验收。

## 构建与安装

### 环境要求

- **应用运行需要 macOS 14 或更新版本**；源码构建主机需满足所用 Xcode 27 的系统要求。
- **完整 Xcode 27 工具链和 macOS 27.0、27.2 或 27.3 SDK**，包含 SwiftUI 宏插件。应用、Core、Helper、CLI 和测试 target 均使用 Swift 6 语言模式；最低运行系统仍为 macOS 14。
- **Python 3**，用于取得和校验官方内核、调度 GEO 数据离线重建。
- **Go 1.26.5 或更新版本**，用于构建节点源解码器和离线重建 GEO 数据。安装包用户无需安装 Go。
- 首次构建需联网获取 Swift、Go 依赖、Mihomo 内核和独立 GEO 附件。GEO 数据使用附件中的固定输入离线重建。

脚本根据本机架构选择 `arm64` 或 `x86_64` 内核。现有运行验收在 Apple Silicon Mac 上完成。

安装完整 Xcode 并完成首次启动。默认使用 `/Applications/Xcode.app`；如安装在其他位置，为当前终端指定开发目录：

```sh
export DEVELOPER_DIR="/path/to/Xcode.app/Contents/Developer"
```

### 从源码构建

```sh
git clone https://github.com/onlyone1019/LumaRoute.git
cd LumaRoute
./script/build_and_run.sh --build-only
```

构建脚本会下载并校验依赖、准备 GEO 数据，完成 Release 构建和本地 ad-hoc 签名。私有仓库需提供 `GH_TOKEN` 或本地 GEO 附件，见 [GEO 独立分发说明](Resources/GeoData/README.md)。生成的应用位于：

```text
dist/LumaRoute.app
```

如需构建后直接启动，可运行 `./script/build_and_run.sh`。该命令会先退出已运行的 LumaRoute；只构建时使用 `--build-only`。

指定 Intel 架构构建和打包（使用独立的编译目录和应用包）：

```sh
LUMAROUTE_ARCH=x86_64 ./script/build_and_run.sh --build-only
./script/package_release.sh dist/x86_64/LumaRoute.app
```

应用位于 `dist/x86_64/LumaRoute.app`，安装包位于 `dist/releases/<版本标签>/`。同一版本的校验文件包含两种架构已生成的 DMG 和 ZIP；在 Apple Silicon 上运行 Intel 产物需安装 Rosetta。

### 安装到“应用程序”

1. 退出正在运行的旧版 LumaRoute。
2. 在 Finder 中打开项目的 `dist` 文件夹，将 `LumaRoute.app` 拖到“应用程序”，安装路径为 `/Applications/LumaRoute.app`。
3. 从“应用程序”启动 LumaRoute。
4. 如需系统代理或 TUN，按下面的步骤安装后台服务。

**先确定应用安装位置，再安装后台服务。** 不要直接修改已经安装的 `.app` 内部文件；重新构建后，使用新应用包整体替换。

应用以普通应用身份启动，主窗口打开或最小化时保留 Dock 图标，关闭全部主窗口后隐藏；可从菜单栏重新打开控制台。更新时继续替换 `/Applications/LumaRoute.app`，无需额外创建 `LumaRoute` 文件夹。

### 安装后台服务

系统代理与 TUN 由独立的管理员后台服务管理：

以下流程适用于 Build 19 及以后版本：

1. 首次使用时，点击“启用网络功能”，或直接开启系统代理 / TUN。更新应用后如需要同步，点击自动出现的“完成更新”。
2. 在 **macOS 管理员授权窗口**中完成授权，密码不会交给应用。
3. 应用自动同步并连接后台服务，无需打开 Terminal、重启应用或手动“重新检查”。从网络开关进入授权时，完成后会继续应用刚才选择的开关状态。

取消授权后可稍后重试。需要手动同步时，可用 **设置 → 网络 → 管理服务 → 重新同步服务**；当前接管会先暂停，完成后恢复原设置。旧版的 `.command` 安装脚本仍随包提供，作为兼容入口。

安装器本身不会开启网络接管。后台服务仍绑定具体构建；替换或重新编译应用后可能需要一次授权同步，同一已授权版本正常重开不会重复安装。Build 21 起业务数据及密钥保存在本机 SQLite 数据库，不再访问钥匙串。详见 [Build 19 授权流程验收](docs/guides/service-setup.md)。

<details>
  <summary>高级构建选项</summary>

指定另一份已安装的受支持 macOS SDK（27.0 / 27.2 / 27.3）：

```sh
LUMAROUTE_SDK="/path/to/MacOSX27.2.sdk" ./script/build_and_run.sh --build-only
```

构建与验证脚本共同使用 `script/build_environment.sh`，默认选择当前完整 Xcode 的 macOS SDK（仅接受 27.0 / 27.2 / 27.3），将 `SDKROOT` 和 `--sdk` 固定为同一份 SDK，并检查最终可执行文件使用受支持的 SDK、最低版本为 14.0。其他 SDK 版本或缺少 SwiftUI 宏插件时直接报错，不退回旧 SDK，也不修改全局 Xcode 配置。

如已准备好有效的 Developer ID 身份，可指定签名身份：

```sh
LUMAROUTE_SIGNING_IDENTITY='Developer ID Application: 你的身份' \
  ./script/build_and_run.sh --build-only
```

该选项仅选择代码签名身份，**不代表已自动完成公证或具备分发条件**。

</details>

## 快速上手

### 1. 导入订阅

在 **订阅 → 添加订阅** 中填写名称和链接；也可以导入文件，或把配置文件拖到订阅页导入。

- 订阅链接保存在本机 SQLite 数据库中。
- 添加订阅时可直接粘贴 SOCKS5 链接，应用会将其保存为本地节点。可与其他订阅组合，用作链路落地。普通备份会包含该节点的认证信息。
- 默认使用 Clash Meta 兼容 User-Agent；可为每个订阅单独指定。
- 已有订阅可在 **更多 → 订阅设置** 中修改或恢复默认 User-Agent。
- 可在添加订阅或订阅设置中选择 **直连 / 系统代理 / LumaRoute 代理**，下载方式按订阅保存，手动和自动更新沿用。VPS 订阅直连超时时，可通过现有代理客户端的系统代理下载；使用 LumaRoute 下载需先启用可用配置。
- 导入、更新会经过格式与内核校验；失败时显示原因并保留已有可用配置。

导入成功后，点击该配置的 **启用**。

### 2. 选择节点或自动策略

打开 **代理**，展开策略组，选择节点并使用，或进行延迟测速。应用保留机场的分组名称、候选项与组间引用。

在分组的策略设置中，可选择：

| 策略 | 行为 |
| --- | --- |
| 保持订阅策略 | 沿用机场配置中的选择方式 |
| 自动选择最低延迟 | 根据测速结果自动选择候选节点 |
| 故障转移 | 按候选顺序选择可用节点 |

自动组手动选择节点后会进入固定状态；点击 **恢复自动** 可交回自动策略。

打开 **代理 → 链式代理 → 新建链路**（或在多订阅组合编辑器内新建链路），选择自动故障转移、前置订阅或具体代理节点作前置，再选择一个代理节点作落地。保存后，可在自定义规则、应用分流或规则订阅中选择“链式 · 链路名称”。目标网站看到的是落地节点的出口 IP；在组合模式下 `主代理`（以及全局模式）也可直接选择该链路，单订阅全局模式可在 `GLOBAL` 中选择。

链路按当前配置保存，订阅刷新后继续生效，原节点仍可单独使用。前置和落地来自不同订阅时，先创建并启用组合订阅。修改或移除被引用的节点后需重新选择；分流规则正在使用的链路须先修改对应规则，再停用、删除或改名。配置和验证说明见 [链式代理验收记录](docs/guides/proxy-chains.md)。

### 3. 开启网络接管

后台服务安装完成后，在概览、网络设置或菜单栏开启：

- **系统代理**：供遵循 macOS 系统代理设置的应用使用。
- **TUN 模式**：接管未使用系统代理的应用流量，可进一步配置路由与 DNS。

默认混合代理端口为 **19790**，控制端口为 **19791**，控制接口仅监听本机。端口可在 **设置 → 通用** 中调整；多个代理工具同时运行时，请使用不同端口，并确定由哪个工具接管系统代理。

关闭窗口后，LumaRoute 继续在菜单栏运行；退出应用会停止其管理的内核并恢复属于自己的网络设置。

### 4. 添加规则订阅

打开 **规则 → 规则订阅 → 添加规则订阅**，选择 [Loyalsoldier/clash-rules](https://github.com/Loyalsoldier/clash-rules) 的规则集，再选择直连、拦截或当前机场的策略组。

默认使用“补充机场规则”，执行顺序为：

```text
自定义规则 → 优先规则订阅 → 机场原规则 → 补充规则订阅 → 机场兜底
```

**机场已经匹配的分流优先保留，原始订阅文件不改写。** 若需要广告拦截等先于机场规则匹配，可主动选择“优先于机场规则”，界面会说明覆盖影响。

- 每条规则订阅绑定当前机场配置，切换机场时分别管理。
- 默认每 24 小时自动更新，可修改周期或关闭自动更新。
- 应用运行且内核就绪时执行到期更新；退出、休眠期间不执行，恢复后补做。
- 下载或加载失败保留旧规则；目标策略组失效时暂停对应规则订阅并提示。

更多说明见 [规则订阅文档](docs/guides/rule-subscriptions.md)。

### 5. 查看连接、日志与备份

在 **连接** 页查看请求的进程、目标、代理链和命中规则，关闭选中连接或全部连接；在 **日志** 页搜索、暂停或导出诊断信息。

在 **设置 → 更新与备份** 中创建本地备份、恢复配置，或维护内核与 GEO 数据。更新内核前需关闭系统代理与 TUN。

在同一页面的 **LumaRoute → 检查更新**，或应用菜单的 **检查更新…** 中查询应用正式版。发现新版后可查看更新说明、下载适合本机架构的安装包，再按原安装位置替换应用。

### 快捷键

| 快捷键 | 操作 |
| --- | --- |
| `⌘N` | 添加订阅 |
| `⌘⇧P` | 连接 / 暂停连接 |
| `⌘D` | 从菜单栏打开控制台 |
| `⌘T` | 从菜单栏发起延迟测速 |
| `⌘Q` | 退出应用 |

## 常见问题

<details>
  <summary><strong>自己使用也需要购买签名证书吗？</strong></summary>

不需要。默认构建使用免费的本地 ad-hoc 签名，用于本机运行和后台服务身份校验。向其他用户分发时的 Developer ID 签名与公证，需要另行准备。

</details>

<details>
  <summary><strong>为什么重新构建后需要更新后台服务？</strong></summary>

本机服务保存 root-owned 应用快照，精确匹配构建身份，防止其他程序冒用权限。新构建的身份发生变化，所以需要通过“管理服务”重新安装同步。只移动未修改的应用包不会改变构建身份。

</details>

<details>
  <summary><strong>订阅在其他客户端能导入，这里却失败怎么办？</strong></summary>

先核对错误类型，再尝试在订阅设置中使用服务商要求的 User-Agent。默认标识兼容 Clash Meta，但不能保证所有服务商都返回相同格式。若提示策略组或节点不存在，需要检查服务商返回的完整配置；应用会保留上次可用版本。

参见 [订阅兼容性说明](docs/guides/subscription-client-compatibility.md)。

</details>

<details>
  <summary><strong>能和 Clash Verge 等代理工具同时运行吗？</strong></summary>

请为不同软件分配不同端口。**每次冷启动时，即使关闭了「启动时连接」，LumaRoute 也会直接结束占用混合代理端口且符合条件的进程，不另行确认。** 当前用户运行的无关服务也可能被结束，未保存的数据可能丢失。控制端口、系统服务及其他用户的进程不在清理范围内。管理员服务仅处理身份经过专门验证的高权限代理内核。对方重新占用时会提示启动冲突。若系统代理正依赖该端口，管理员服务会先保存恢复记录。未安装管理员服务或无法安全保存时，LumaRoute 会保留占用进程并提示冲突。

开启系统代理后，后台子进程会独占 macOS 网络配置锁。其他程序修改 DNS、IP 地址或代理设置时可能需要等待，请先关闭系统代理再修改。无法获得锁时，系统代理保持关闭。关闭主窗口会继续独占，退出应用会释放锁并恢复仍由 LumaRoute 管理的配置。其他 VPN 和 TUN 的路由仍可独立生效。升级后请在「设置 → 网络」重新同步后台服务。

解锁后，其他软件排队的修改可能立即生效，仍在运行的代理守卫也可以重新接管。建议切换前先关闭另一客户端的系统代理和守卫。针对 Clash Verge 退出后遗留的特定本地 PAC 写入，LumaRoute 会在解锁前后进行核对，具体范围见[验证记录](docs/guides/proxy-exclusivity.md)。

</details>

<details>
  <summary><strong>配置和凭据保存在哪里？</strong></summary>

应用数据目录为：

```text
~/Library/Application Support/LumaRoute
```

[0.2.0](docs/releases/v0.2.0.md)默认导出密码加密的 `.lumabackup` 文件，密码遗失后无法恢复。也可选择普通目录并恢复旧版 SQLite 备份。自动备份仅保存在本机，保留最近 10 份。详见[存储与恢复指南](docs/guides/sqlite-storage.md)和[配置恢复维护指南](docs/guides/runtime-recovery.md)。

Build 21 起，应用业务数据统一保存在 `~/Library/Application Support/LumaRoute/lumaroute.sqlite`，目录权限为 `0700`、数据库为 `0600`。新库从空状态开始，不迁移旧 JSON、订阅文件或钥匙串记录，旧数据原样保留。普通备份使用 SQLite 格式，包含配置、规则缓存、策略和设置，完整订阅链接及控制密钥保留在本机数据库中，不随备份导出。恢复时选择包含 `lumaroute.sqlite` 的新版备份目录。配置文件也可能包含节点认证信息，因此备份应作为私有数据保管。

</details>

## 开发与验证

```sh
# 先生成 Release 构建产物
./script/build_and_run.sh --build-only

# 单元测试使用相同的 SDK 和完整 Xcode
source script/build_environment.sh
swift test --build-system native --sdk "$SDKROOT"

# 原生回归检查
BUILD_DIR="$(swift build --build-system native --configuration release --sdk "$SDKROOT" --triple "$(uname -m)-apple-macosx14.0" --show-bin-path)"
codesign --force --sign - "$BUILD_DIR/LumaRouteCLI"
"$BUILD_DIR/LumaRouteCLI" verify
```

连接表格的持续刷新需要额外运行 GUI 回归（需登录 macOS 图形会话，不需要辅助功能权限）：

```sh
python3 script/check_connection_table.py
# 发布前增加持续刷新与真实 60 秒页面回收验证：
python3 script/check_connection_table.py --modes container --soak-seconds 180
# 若要指定已构建的架构产物：
python3 script/check_connection_table.py --products .build/x86_64/x86_64-apple-macosx/release
```

该检查在隔离窗口中运行真实连接页和完整页面容器，使用合成连接与私有 SQLite，覆盖持续增删、清空、排序、筛选、原生行选择、右键分流、窄窗口滚动和页面重建。进程崩溃、超时、AppKit 表格重入警告或连接表格重新启用自动测高都会使检查失败；不会启动真实内核、后台服务或改动系统网络。报告与截图保存在命令输出的目录，可用 `--output` 指定位置。CI 在 Apple Silicon 构建后运行该 GUI 检查。

日志页的打开、筛选与持续追加也有隔离 GUI 回归：

```sh
python3 script/check_logs_page.py --output work/logs-page-gui
# 只构建测试宿主，供 Instruments 录制：
python3 script/check_logs_page.py --output work/logs-page-gui --prepare-only
```

检查使用 2,000 条合成日志，覆盖页面回收后重建、筛选、选择详情、暂停／继续、自动滚动、清空、深浅主题和窗口缩放；AppKit 表格重入警告会使检查失败。输出包含每次打开与刷新耗时、行高和截图。性能对比应使用相同 SDK、构建参数、测试脚本与数据；耗时包含主线程更新和布局，不代表端到端显示延迟。

架构构建使用独立的 `.build/arm64` 或 `.build/x86_64` 目录，查询其产物时增加相应的 `--scratch-path`。打包脚本第二个参数可指定独立输出目录，用于本地验证并保留已有 Release 附件。

| 文档 | 内容 |
| --- | --- |
| [功能验收](docs/archive/functional-verification.md) | 受控内核集成、网络接管与恢复 |
| [按钮与崩溃检查](docs/archive/button-audit-2026-10-14.md) | 界面操作、异常输入与失败恢复 |
| [规则订阅](docs/guides/rule-subscriptions.md) | 合并顺序、更新与隔离验证 |
| [订阅选项](docs/guides/subscription-options.md) | 独立 User-Agent 与错误提示 |
| [批量测速修复](docs/archive/latency-crash-2026-10-14.md) | 崩溃复现与回归验证 |
| [需求状态](docs/requirements.json) | 功能覆盖及尚待验收项目 |

<details>
  <summary>项目结构</summary>

```text
Sources/
├── LumaRoute/         # SwiftUI 界面、AppKit 菜单与应用状态
├── LumaRouteCore/     # 配置、存储、内核生命周期与 API
├── LumaRouteHelper/   # 管理员后台服务
└── LumaRouteCLI/      # 回归和集成验证工具
Tests/                # XCTest 源码
docs/                 # 使用说明、验证记录与界面展示
script/               # 构建、资源下载、服务安装与检查脚本
design/               # 早期七页设计稿
Resources/            # 图标、第三方许可及资源下载记录
```

</details>

## 致谢与第三方许可

LumaRoute 的自有代码、文档与素材采用 [MIT License](LICENSE)。第三方组件与数据遵循各自许可，完整声明及源码获取说明见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。

- [Mihomo](https://github.com/MetaCubeX/mihomo)：代理内核，见 [许可声明](Resources/Licenses/Mihomo-LICENSE)。
- [Yams](https://github.com/jpsim/Yams)：YAML 解析。
- [Loyalsoldier/clash-rules](https://github.com/Loyalsoldier/clash-rules)：可选的在线规则订阅来源。
- [meta-rules-dat](https://github.com/MetaCubeX/meta-rules-dat)：预置 GEO 数据，见 [GEO 许可声明](Resources/Licenses/GeoData-NOTICE.md)。

参与开发见 [贡献指南](CONTRIBUTING.md)，报告安全问题见 [安全政策](SECURITY.md)。
