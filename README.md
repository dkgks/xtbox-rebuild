<div align="center">

<img src="XiaoteBox/Resources/Assets.xcassets/AppIcon.appiconset/Icon-1024.png" width="112" alt="Xiaote Box">

# Xiaote Box 2.0

**小特盒子的 iOS 固件刷写客户端**

SwiftUI 原生界面 · 低功耗蓝牙读写 · OTA 刷写 · 可自行编译签名

[![Build unsigned IPA](https://github.com/yige5d/XTBox-refresh/actions/workflows/build-unsigned-ipa.yml/badge.svg)](https://github.com/yige5d/XTBox-refresh/actions/workflows/build-unsigned-ipa.yml)
[![Release](https://img.shields.io/github/v/release/yige5d/XTBox-refresh?label=release&color=1f6feb)](https://github.com/yige5d/XTBox-refresh/releases)
[![Last commit](https://img.shields.io/github/last-commit/yige5d/XTBox-refresh?label=last%20commit&color=6e7781)](https://github.com/yige5d/XTBox-refresh/commits/main)
[![Open issues](https://img.shields.io/github/issues/yige5d/XTBox-refresh?label=open%20issues&color=d73a4a)](https://github.com/yige5d/XTBox-refresh/issues)

![Platform](https://img.shields.io/badge/iOS%20%7C%20iPadOS-15.0%2B-000000)
![Swift](https://img.shields.io/badge/Swift-5.0-F05138)
![UI](https://img.shields.io/badge/SwiftUI-native-0A84FF)
![Source](https://img.shields.io/badge/%E6%BA%90%E7%A0%81-MIT-3da639)
![Firmware](https://img.shields.io/badge/%E5%86%85%E7%BD%AE%E5%9B%BA%E4%BB%B6-%E4%BB%85%E9%99%90%E8%87%AA%E6%9C%89%E8%AE%BE%E5%A4%87-d73a4a)
![Firmware source](https://img.shields.io/badge/%E5%9B%BA%E4%BB%B6%E6%9D%A5%E6%BA%90-%E7%BD%91%E4%B8%8A%E6%94%B6%E9%9B%86-d73a4a)

</div>

<p align="center">
  <img src="docs/assets/screenshots/01-连接.jpg" width="23%" alt="首页">
  <img src="docs/assets/screenshots/02-开关.jpg" width="23%" alt="开关设置">
  <img src="docs/assets/screenshots/03-固件.jpg" width="23%" alt="固件升级">
  <img src="docs/assets/screenshots/04-诊断.jpg" width="23%" alt="设备诊断">
</p>

<p align="center"><sub>首页 · 开关设置 · 固件升级 · 设备诊断 —— iPhone 13 Pro Max / iOS 18.5 模拟器实拍，取自 <a href="https://github.com/yige5d/XTBox-refresh/actions/runs/52787156434">run 52787156434</a></sub></p>

---

## 目录

- [它是什么](#它是什么)
- [能做什么](#能做什么)
- [界面一览](#界面一览)
- [结构](#结构)
- [兼容性](#兼容性)
- [下载与安装](#下载与安装)
- [从源码构建](#从源码构建)
- [质量保障](#质量保障)
- [已知限制](#已知限制)
- [授权](#授权)
- [文档](#文档)

## 它是什么

盒子的官方 App 之外的一个独立客户端：用低功耗蓝牙读设备状态、按位读写功能开关、把固件刷进去。全部代码公开，你可以自己编译、自己签名、自己装到自己的手机上，不必等任何人的分发。

界面遵循 Apple 人机界面指南：原生导航与子页面、语义字体、随系统切换的浅深色与增强对比度、44 pt 触控区、动态字体三档验证。协议与帧格式以设备实测行为为准，由核心回归与模拟器 UI 用例持续覆盖。

三条硬规则贯穿全工程：

| 原则 | 落地方式 |
| --- | --- |
| **读到的不算数，回读一致才算数** | 写开关前先读，写完整体回读比对，只有回读匹配才提示成功 |
| **刷写失败比误报成功便宜** | OTA 应答状态走白名单，未定义值一律按失败重试，宁可多刷一次也不谎报完成 |
| **不拿模拟器结论冒充真机** | 所有「已通过」都写明是哪台设备、哪一次构建；未覆盖的项目单列在[已知限制](#已知限制) |

> **固件来源说明：** 仓库与安装包中的 16 个内置固件文件（14 个盒子固件 + 2 个圆形表盘 UI 固件）来自**网络公开收集**，不是本工程原创作品，也未获得厂商授权或背书。它们仅用于自有设备的学习、测试与刷写，请勿再分发、打包或商业使用。

## 能做什么

| 能力 | 说明 |
| --- | --- |
| **蓝牙连接** | CoreBluetooth 扫描与 GATT 连接，串行写队列、请求应答配对、危险帧守卫；主动作命名为「搜索并自动连接」 |
| **两套高级功能开关方案（自动识别 + 手动兜底）** | 基础五项（转向灯变道 / 红绿灯自动启停 / 辅助提醒处理 / 绿灯续行 / 高速自动暂停）为两套固件通用、始终显示，不随方案切换；高级区自动识别：读取到标准固件能力位 `(reserved & 0xA0) == 0x80` 时切到「标准固件」（红绿灯防封恢复/上电免重启补发/自动打灯确认变道/转向灯拨杆类型/解锁不限距离召唤 + 扩展字节），识别不到时保守只显示基础五项并可手动选择「标准固件」或「V3固件」。V3 固件实际报告 `reserved=0x00`，无法与旧固件正向区分，因此不会自动切到 V3，需手动选择后才显示 EAP/召唤（实验性）。按位显示并读写，写前读取、写后完整回读校验（含扩展字节），只有回读匹配才报成功 |
| **OTA 刷写** | 信息帧 → 数据帧 → 结果帧的完整状态机，含包拒绝重试、超时判定、断线收尾与写通道互锁 |
| **内置盒子固件** | **固件文件来自网络公开收集**（非本工程原创，也未获厂商授权）；**5 个主固件 + 9 个归档固件**（合计 791,348 B）随包分发；主列表只保留 V3 固件和本地克隆 4 个固件，旧固件统一收进「归档固件」入口，每个都过长度 / CRC32 / md5t 三重校验；仅限自有设备使用，请勿再分发或商业使用 |
| **圆形表盘 UI 固件（离线）** | 固件升级页底部「圆形表盘」子页：蓝牙查询当前表盘版本（新/旧协议回退），按版本串自动识别华锐（A）/瀚彩（B）或手动选择；内置 2 个表盘 UI 固件（合计 11,707,280 B，来自网络公开收集），仅支持保存 / 分享为 `update.bin` 后手动安装，不通过蓝牙刷写；完全离线，不请求云端版本 |
| **导入本地固件** | App 内「固件 → 导入固件文件」以复制模式选取 `.bin` / `.fw` / `.img`；已有本机文件可点选或删除 |
| **诊断与日志** | 中文关键事件与原始收发分层显示，支持跟随暂停、复制与导出；「文件」App / Finder 可直接访问 App 本机目录 |

## 界面一览

首页 + 子页面（开关设置 / 固件升级 / 设备诊断 / 设置），全部原生控件。

<table>
<tr>
<td width="25%" align="center"><img src="docs/assets/screenshots/01-连接.jpg" alt="首页"><br><sub><b>首页</b><br>连接状态 + 功能入口</sub></td>
<td width="25%" align="center"><img src="docs/assets/screenshots/02-开关.jpg" alt="开关设置"><br><sub><b>开关设置</b><br>基础开关 + 高级功能子页，写后回读</sub></td>
<td width="25%" align="center"><img src="docs/assets/screenshots/03-固件.jpg" alt="固件升级"><br><sub><b>固件升级</b><br>设备版本 + 待刷固件 + 圆形表盘入口</sub></td>
<td width="25%" align="center"><img src="docs/assets/screenshots/04-诊断.jpg" alt="设备诊断"><br><sub><b>设备诊断</b><br>连接状态 / 盒子回报 / 本机记录</sub></td>
</tr>
</table>

<p align="center">
  <img src="docs/assets/screenshots/05-刷写预检.jpg" width="30%" alt="刷写预检">
  <br><sub>刷写前预检：文件名、大小、头长字段、完整性值、CRC32、向量表逐项比对，全绿才允许开始刷写</sub>
</p>

## 结构

```mermaid
flowchart LR
  UI["SwiftUI 界面<br/>ContentView + 首页/子页面"] --> Engine["XiaoteBoxEngine<br/>状态与流程编排"]
  Engine --> BLE["XiaoteBoxBLE<br/>串行写队列 · 应答配对 · 分帧"]
  Engine --> OTA["XTOTA<br/>信息帧 → 数据帧 → 结果帧"]
  Engine --> CAT["XTFirmwareCatalog<br/>长度 · CRC32 · md5t 三重校验"]
  BLE --> DEV[("设备<br/>BLE GATT")]
  OTA --> DEV
  CAT --> OTA
  LOG["XTLogStore<br/>中文事件 / 原始帧分层"] --- Engine
```

<details>
<summary><b>源码目录</b></summary>

```text
.
├─ XiaoteBox.xcodeproj/        手写 pbxproj + 共享 Scheme
├─ XiaoteBox/
│  ├─ App/XiaoteBoxApp.swift   @main
│  ├─ Core/                    UUID·帧·CRC32·开关位·状态页·OTA 帧·BLE 队列·引擎
│  ├─ UI/                      ContentView（首页 + 子页面）· 文件选择 · 日志分享
│  └─ Resources/               Info.plist · Assets.xcassets · 14 个盒子固件（5 主 + 9 归档）· DialFirmware 2 个表盘固件
├─ tools/                      回归用例、固件校验、IPA 补丁与 UI 测试
├─ scripts/make-ipa.sh         本地未签名打包
├─ scripts/bump-version.sh     版本号三处一致性检查 / 批量改版本
├─ scripts/publish-release.py  发 GitHub Release，默认 dry-run
├─ .gitattributes              固件 .bin 等按二进制处理，杜绝 eol 归一改坏字节
├─ docs/                       安装使用、文档索引、参考
├─ docs/build-log/             逐版设计与修复记录（归档，回溯用）
└─ .github/workflows/          quick / full 出包流程 + 月度哨兵 + 秒级 preflight
```

</details>

## 兼容性

| 项 | 值 |
| --- | --- |
| 系统 | iOS / iPadOS **15.0 及以上**，未设最高版本上限 |
| 设备 | iPhone 与 iPad（`UIDeviceFamily 1,2`），需支持低功耗蓝牙 |
| 构建 | Xcode 16.4 起可开；工程 `objectVersion 56` |
| 分发 | 产物为 **arm64 未签名 IPA**，安装前需自行签名 |
| Bundle | `cn.yige5d.xt`，与厂商官方 App 的标识不同，可与官方 App 共存 |

## 下载与安装

仓库只放源码，二进制不进 Git。已签出的未签名 IPA 在 [Releases](https://github.com/yige5d/XTBox-refresh/releases)：

| 版本 | 提交 | 构建 | 体积 | 说明 |
| --- | --- | --- | --- | --- |
| [`v2.0.31`](https://github.com/yige5d/XTBox-refresh/releases/tag/v2.0.31) | `f2f14d0` | run 52787156434 | 9,176,117 B | 最新发布（圆形表盘离线固件 + 三页简化） |
| [`v2.0.30`](https://github.com/yige5d/XTBox-refresh/releases/tag/v2.0.30) | `7f23277` | run 52446288315 | 1,512,263 B | 上一版（审查整改） |
| [`v2.0.29`](https://github.com/yige5d/XTBox-refresh/releases/tag/v2.0.29) | `822eb57` | run 51640709338 | 1,518,596 B | 历史版本（UI 重做） |
| [`v2.0.28`](https://github.com/yige5d/XTBox-refresh/releases/tag/v2.0.28) | `e078795` | run 51237048666 | 1,469,569 B | 历史版本 |
| [`v2.0.27`](https://github.com/yige5d/XTBox-refresh/releases/tag/v2.0.27) | `3a651c0` | run 50829885435 | 1,448,783 B | 历史版本 |
| [`v2.0.26.3`](https://github.com/yige5d/XTBox-refresh/releases/tag/v2.0.26.3) | `ccb59e8` | run 50449897148 | 1,283,794 B | 历史版本 |
| [`v2.0.26.2`](https://github.com/yige5d/XTBox-refresh/releases/tag/v2.0.26.2) | `42cfac7a` | run 49489757377 | 1,299,264 B | 历史版本 |
| [`v2.0.26.1`](https://github.com/yige5d/XTBox-refresh/releases/tag/v2.0.26.1) | `cde4a803` | run 48990736330 | 1,291,180 B | 历史版本 |
| [`v2.0.26`](https://github.com/yige5d/XTBox-refresh/releases/tag/v2.0.26) | `a5e3d324` | run 48939045097 | 1,160,007 B | 首个发布 |

都是 arm64 未签名包，装之前要自己签名 —— 见 [安装与使用](docs/安装与使用.md)。签名需要一台 Mac 或一台能跑 AltStore / Sideloadly 的电脑；完全没有 Mac 的话看 [没有 Mac 怎么编译](docs/没有Mac怎么编译.md)。

## 从源码构建

```bash
# Xcode 打开
open XiaoteBox.xcodeproj

# 或命令行出未签名 App
xcodebuild -project XiaoteBox.xcodeproj -scheme XiaoteBox \
  -configuration Release -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO DEVELOPMENT_TEAM="" \
  -derivedDataPath build
```

签名到真机：Xcode → `XiaoteBox` target → **Signing & Capabilities**，换成自己的 Bundle ID 与开发者 Team（免费 Apple ID 也可，7 天有效），然后 `⌘R`。

本地打包 IPA（需 macOS + Xcode，输出到交付批次目录）：

```bash
bash scripts/make-ipa.sh '/path/to/交付批次目录'
```

只有 XcodeGen 没有 Xcode 时：`xcodegen generate && open XiaoteBox.xcodeproj`。

**云端构建**走 [GitHub Actions](docs/GitHub-Actions-从零开始.md)，两种模式共用同一份源码：

| 模式 | 内容 | 实测耗时 |
| --- | --- | --- |
| `quick` **快速生成 IPA** | 核心回归 + Release 编译 + 架构与包内固件检查 | 3–5 分钟 |
| `full` **完整 UI 验收** | 再加默认字号 / XXXL / AX3 三档模拟器 UI 与交互用例 | 15–29 分钟 |

## 质量保障

### 回归

```bash
python3 tools/check_bundled_firmware.py     # 14 个盒子固件（长度/CRC32/md5t）+ 2 个表盘固件（长度/SHA-256）
scripts/bump-version.sh --check             # 版本号三处是否一致（CI 用的是这条）
python3 scripts/publish-release.py --dry-run  # 发版预演，只打计划不发请求
```

CI 在编译 App 之前会编译并运行 `tools/switch_sync_regression.swift`（实际 Core / Catalog / Engine + mock BLE）和 `tools/ble_reply_regression.swift`（实际 BLE 队列）。当前共 **8 组核心回归、4 项模拟器 UI 用例**。软件回归不能代替实车验证。

<details>
<summary><b>8 组核心回归覆盖面</b></summary>

| 组 | 实际覆盖（用例数） |
| --- | --- |
| `BLE_REPLY_REGRESSION` | 应答配对、路由、序列化、断线、过期 token、恰好一次 |
| `LOG_SUMMARY_REGRESSION` | 日志归并、分层、跟随与暂停（79 例 / 403 断言） |
| `SWITCH_SYNC_REGRESSION` | 开关快照 288 组、位模式全枚举 256 种、回读比对；含标准固件（本地克隆）方案纯目标、依赖、确认门禁、扩展字节与全部关闭 `0x98`；含自动识别（标准固件能力位 → 标准固件方案）与保守回退（`reserved=0x00` 仅基础五项、不写未知高级位、手动选择与恢复自动）（10,745 断言） |
| `V3_FIRMWARE_REGRESSION` | V3 能力确认：用户声明后按位点亮 EAP/召唤，**不发查询/设置/激活指令**；隐道与 v5 双通道、版本变化、读失败重连、与 OTA 复位互锁（18 例） |
| `SWITCH_RULES_REGRESSION` | 开关位规则（只改目标位，AP/EAP 可同时开启）；59 例覆盖 135,424 组纯目标态（273,448 断言） |
| `OPERATION_FEEDBACK_REGRESSION` | 操作结果反馈：回读不符、读失败、旧任务跨会话（4 例） |
| `OTA_REGRESSION` | 包接受/拒绝、**未定义应答**、超时、断线收尾（22 例） |
| `AUTO_FLASH_CLEANUP_REGRESSION` | 自动刷写收尾：传输代际替换、换设备、延时器失效、失败后重试、普通读取与延时交叠（57 例 / 248 断言） |

</details>

### 触发线

出包流程挂了两条触发线：`workflow_dispatch`（手动，`build_mode` 选 quick / full）和 `schedule`（每月 1 号 03:00 UTC 空跑一次 quick 哨兵）。哨兵只验证工具链和流程还在跑，不发布产物；concurrency 组里带上了 `event_name`，所以哨兵运行不会把正在跑的手动出包取消掉。此外 `push` 与 `pull_request` 都会跑核心回归与秒级 preflight；只改 `**.md` 或 `docs/**` 的提交不触发 App quick 构建（仍跑 Preflight）。发版只走本地 `scripts/publish-release.py`，工作流里没有发版 job。

### 最近一次验收

v2.0.31 构建自 `f2f14d0`，2.0 (31)。相对 `v2.0.30`（`7f23277`）的变化：新增离线圆形表盘 UI 固件流程（蓝牙读取当前表盘版本、自动识别华锐 A / 瀚彩 B 或手动选择、内置 2 个表盘固件、保存 / 分享 `update.bin`，不通过蓝牙刷写、不联网）；简化固件升级页（设备当前固件压缩为一行、「待刷固件」主卡合并选择/导入/预检/参数、圆形表盘移入底部子页入口）；简化设备诊断页（连接状态与通道合并为一行、删除独立通信通道与扩展诊断卡片、「App 本地记录」默认折叠）；简化开关设置页（删除断开连接整卡、基础开关与底部「高级功能」子页入口）；审查整改（表盘固件长度 + SHA-256 校验、版本关系文案、共用信息行与胶囊样式、CI 与文档同步 16 个内置固件均来自网络公开收集）。

- **完整 UI 验收** [run 52787156434](https://github.com/yige5d/XTBox-refresh/actions/runs/52787156434)：`f2f14d0`，`build` 任务 24 分 53 秒（核心回归 150 s / UI 编译 239 s / UI 本体 891 s / Release 编译 122 s）；8 组核心回归 + 4 项模拟器 UI 用例（iPhone 13 Pro Max / iOS 18.5：默认字号、XXXL、AX3、本机文件删除）全部通过。产物 9,176,117 B，即 [`v2.0.31`](https://github.com/yige5d/XTBox-refresh/releases/tag/v2.0.31)。
- 产物 arm64 未签名，主二进制 4,796,832 B；14 个盒子固件（791,348 B）+ 2 个圆形表盘固件（11,707,280 B）共 16 个与源码逐字节一致。
- 期间 full 两次因 macOS runner 容量不足被取消后重跑成功；README 截图已由本 run 整批重取（`docs/assets/screenshots/README.md`）。
- 上一轮完整验收 [`v2.0.30`](https://github.com/yige5d/XTBox-refresh/releases/tag/v2.0.30) [run 52446288315](https://github.com/yige5d/XTBox-refresh/actions/runs/52446288315)：`7f23277`，24 分 29 秒，产物 1,512,263 B。

## 已知限制

诚实列出来，动手前先看。[已知未修问题](docs/已知未修问题.md) 里有完整清单和追踪链接，这里只挑要紧的：

- **真机未覆盖**：实机签名安装、真机蓝牙连接与刷写效果、iOS 27 及更高版本，都没验证过。所有「已通过」只对应文中写明的构建与模拟器设备，不构成真机结论。
- **固件类型自动识别只正向识别标准固件**：对内置固件的分析确认 V3 固件状态页 `reserved` 恒为 `0x00`，与旧固件相同，无法可靠区分；按保守策略，V3 固件不会被自动识别，连接后只显示基础五项，需要在高级区手动选择「V3固件」后才显示 EAP/召唤。
- **帧校验和保持观察期**：`XTFrame.checksumEnforcement` 保持 `.observe` —— 校验和不符会累计计数并在诊断页显示「接收帧校验和不符」，但**不丢帧**。已核对原厂镜像站实现：原厂同样按精确长度切帧、不硬丢校验和错误帧；源码中的 `XTFrame.inspect` 已无条件要求精确长度 `6 + len + 1`。若未来拿到真机日志并希望启用 `.enforce`，再单独评估（[#2](https://github.com/yige5d/XTBox-refresh/issues/2)）。
- 其余审查发现已全部收口并关闭：[#1](https://github.com/yige5d/XTBox-refresh/issues/1) OTA 未定义应答、[#3](https://github.com/yige5d/XTBox-refresh/issues/3) push 不跑回归、[#4](https://github.com/yige5d/XTBox-refresh/issues/4) IPA 内固件逐文件哈希、[#5](https://github.com/yige5d/XTBox-refresh/issues/5) Release 同名资产只看大小、[#6](https://github.com/yige5d/XTBox-refresh/issues/6) UI 测试字号未证明生效、[#7](https://github.com/yige5d/XTBox-refresh/issues/7) 其余卫生项；现只剩上面第 2 条保留观察期（已按上游口径收口）。

## 授权

授权分两类：

| 范围 | 授权 |
| --- | --- |
| **App 源码**：`XiaoteBox/` 下的 Swift 与资源声明、`XiaoteBox.xcodeproj/`、`project.yml`、`scripts/`、`tools/` | **MIT**，可自由使用、修改、分发与商业使用 |
| **内置固件**：`XiaoteBox/Resources/Firmware/` 下 14 个 `.bin` 与 `XiaoteBox/Resources/DialFirmware/` 下 2 个 `.bin`（合计 16 个 / 12,498,628 B），及由其派生的任何固件产物（**网上收集**，非本工程原创） | **不随 MIT**，仅限自有设备使用，不得再分发、不得商业使用，刷写风险自负 |

完整条款见 [LICENSE](LICENSE)。内置固件来自网络公开收集，本工程为独立开发，与设备厂商无隶属关系，不含厂商授权代码；仅在**自己拥有的盒子**上使用，固件文件与刷写过程由使用者自行负责。

## 文档

- [文档索引](docs/README.md) —— 全部文档一览
- [安装与使用](docs/安装与使用.md) · [GitHub Actions](docs/GitHub-Actions-从零开始.md) · [没有 Mac 怎么编译](docs/没有Mac怎么编译.md)
- [版本记录](docs/版本记录.md) —— 逐版改动、失败定位与耗时对照
- [发版清单](docs/发版清单.md) —— 六步流程，发版前照这个走
- [已知未修问题](docs/已知未修问题.md) —— 审查发现但未修复的问题，动手前先看这份
- [UI 适配评审](docs/UI适配评审.md) · [设计过程记录](docs/build-log/) —— 逐版设计与修复归档
- [贡献指引](CONTRIBUTING.md) · [安全策略](SECURITY.md) · [LICENSE](LICENSE)

<div align="center"><sub>Xiaote Box 2.0 · 独立客户端 · 源码 MIT / 固件网上收集，仅限自有设备</sub></div>
