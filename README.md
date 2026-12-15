# Xiaote Box 2.0

**小特盒子的 iOS 固件刷写客户端。** SwiftUI 原生界面，通过低功耗蓝牙读取设备状态、读写功能开关、刷写内置或本地固件。可自行编译、签名并安装到 iPhone / iPad。

[![Build unsigned IPA](https://github.com/yige5d/XTBox-refresh/actions/workflows/build-unsigned-ipa.yml/badge.svg)](https://github.com/yige5d/XTBox-refresh/actions/workflows/build-unsigned-ipa.yml)
![Version](https://img.shields.io/badge/version-2.0%20(26)-1f6feb)
![Platform](https://img.shields.io/badge/iOS%20%7C%20iPadOS-15.0%2B-000000)
![Swift](https://img.shields.io/badge/Swift-5.0-F05138)
![UI](https://img.shields.io/badge/SwiftUI-native-0A84FF)

界面遵循 Apple 人机界面指南：原生标签导航、语义字体、随系统切换的浅深色与增强对比度、44 pt 触控区、动态字体三档验证。协议与帧格式以设备实测行为为准，由核心回归与模拟器 UI 用例持续覆盖。

---

## 能做什么

| 能力 | 说明 |
| --- | --- |
| 蓝牙连接 | CoreBluetooth 扫描与 GATT 连接，串行写队列、请求应答配对、危险帧守卫；主动作命名为「搜索并自动连接」 |
| 七项功能开关 | 按位含义显示并读写，写前读取、写后完整回读校验，只有回读匹配才报成功 |
| OTA 刷写 | 信息帧 → 数据帧 → 结果帧的完整状态机，含包拒绝重试、超时判定、断线收尾与写通道互锁 |
| 内置固件 | **12 个固件**（合计 653,224 B）随包分发，装上即可点选刷写，每个都过长度 / CRC32 / md5t 三重校验 |
| 导入本地固件 | App 内「固件 → 导入固件文件」以复制模式选取 `.bin` / `.fw` / `.img`；已有本机文件可点选或删除 |
| 诊断与日志 | 中文关键事件与原始收发分层显示，支持跟随暂停、复制与导出；「文件」App / Finder 可直接访问 App 本机目录 |

## 兼容性

| 项 | 值 |
| --- | --- |
| 系统 | iOS / iPadOS **15.0 及以上**，未设最高版本上限 |
| 设备 | iPhone 与 iPad（`UIDeviceFamily 1,2`），需支持低功耗蓝牙 |
| 构建 | Xcode 16.4 起可开；工程 `objectVersion 56` |
| 分发 | 产物为 **arm64 未签名 IPA**，安装前需自行签名 |
| Bundle | `cn.yige5d.xt`，与厂商官方 App 的标识不同，可与官方 App 共存 |

## 下载

仓库只放源码，二进制不进 Git。已交付的未签名 IPA 在 [Releases](https://github.com/yige5d/XTBox-refresh/releases)：[`v2.0.26`](https://github.com/yige5d/XTBox-refresh/releases/tag/v2.0.26) 对应提交 `a5e3d324`（run 48939045097），[`v2.0.26.1`](https://github.com/yige5d/XTBox-refresh/releases/tag/v2.0.26.1) 对应提交 `cde4a803`（run 48990736330）。产物为 arm64 未签名包，安装前需自行签名。

## 快速开始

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

没有 Xcode 只有 XcodeGen 时：`xcodegen generate && open XiaoteBox.xcodeproj`。
完全没有 Mac：见 [没有 Mac 怎么编译](docs/没有Mac怎么编译.md)。

**云端构建**走 [GitHub Actions](docs/GitHub-Actions-从零开始.md)，两种模式共用同一份源码：

- `quick`（快速生成 IPA）：核心回归 + Release 编译 + 架构与包内固件检查，约 5 分钟。
- `full`（完整 UI 验收）：再加默认字号 / XXXL / AX3 三档模拟器 UI 与交互用例，约 35 分钟。

## 仓库结构

```text
.
├─ XiaoteBox.xcodeproj/        手写 pbxproj + 共享 Scheme
├─ XiaoteBox/
│  ├─ App/XiaoteBoxApp.swift   @main
│  ├─ Core/                    UUID·帧·CRC32·开关位·状态页·OTA 帧·BLE 队列·引擎
│  ├─ UI/                      ContentView（四板块 + 底部 Dock）· 文件选择 · 日志分享
│  └─ Resources/               Info.plist · Assets.xcassets · 12 个内置固件
├─ tools/                      回归用例、固件校验、IPA 补丁与 UI 测试
├─ scripts/make-ipa.sh         本地未签名打包
├─ scripts/bump-version.sh     版本号三处一致性检查 / 批量改版本
├─ scripts/publish-release.py  发 GitHub Release（tag + 未签名 IPA + 正文），默认 dry-run
├─ .gitattributes              固件 .bin 等按二进制处理，杜绝 eol 归一改坏字节
├─ docs/                       安装使用、文档索引、参考
├─ docs/build-log/             逐版设计与修复记录（归档，回溯用）
└─ .github/workflows/          quick / full 出包流程 + 月度哨兵 + 秒级 preflight
```

## 自检

```bash
python3 tools/check_bundled_firmware.py     # 12 个内置固件的长度 / CRC32 / md5t
scripts/bump-version.sh                    # 版本号三处是否一致（Info.plist / pbxproj / project.yml）
scripts/bump-version.sh --check             # 只判定，漂移则退出码 1（CI 用的是这条）
python3 scripts/publish-release.py --dry-run  # 发版预演，只打计划不发请求；真跑加 --apply
```

CI 在构建 App 之前会编译并运行 `tools/switch_sync_regression.swift`（实际 Core / Catalog / Engine + mock BLE）和 `tools/ble_reply_regression.swift`（实际 BLE 队列）。当前共 8 组核心回归、4 项模拟器 UI 用例。软件回归不能代替实车验证。

出包流程挂了两条触发线：`workflow_dispatch`（手动，`build_mode` 选 quick / full）和 `schedule`（每月 1 号 03:00 UTC 空跑一次 quick 哨兵）。哨兵只验证工具链和流程还在跑，不发布产物；concurrency 组里带上了 `event_name`，所以哨兵运行不会把正在跑的手动出包取消掉。

## 验收状态

已交付 **2.0 (26)**。`main` 本身已跑通完整 UI 验收：[run 48939045097](https://github.com/yige5d/XTBox-refresh/actions/runs/48939045097)，提交 `a5e3d324`，云端 **29 分 01 秒**（2026-12-12）；上一轮交付验收为 [run 48927022082](https://github.com/yige5d/XTBox-refresh/actions/runs/48927022082)，34 分 39 秒。

- 8 组核心回归通过；iPhone 13 Pro Max / iOS 18.5 模拟器四项 UI 用例通过（默认字号、XXXL、AX3、本机文件删除）。
- 产物 `XiaoteBox-2.0-unsigned.ipa` 1,160,007 B，arm64 未签名，12 个内置固件共 653,224 字节与源码逐字节一致；主二进制与上一交付包相同，仅资产目录因编译时间戳不同。
- **尚未覆盖：** 实机签名安装、真机蓝牙连接与刷写效果、iOS 27 及更高版本。

## 边界

- 仅在**自己拥有的盒子**上使用；刷写有变砖风险，固件文件与刷写过程由使用者自行负责。
- 本工程为独立开发，与设备厂商无隶属关系，不含厂商授权代码；仅用于个人设备维护。
- 所有「已通过」只对应文中写明的构建与模拟器设备，不构成真机或实车结论。
- 授权分两类：**App 源码**（`XiaoteBox/` 下的 Swift 与资源声明、`XiaoteBox.xcodeproj/`、`project.yml`、`scripts/`、`tools/`）按 MIT 授权，可自由使用、修改、分发与商业使用；`XiaoteBox/Resources/Firmware/` 下的 12 个 `.bin` 固件及由其派生的任何固件产物**不随 MIT 授权**，仅限自有设备使用，不得再分发、不得商业使用，刷写风险自负。完整条款见 [LICENSE](LICENSE)。

## 文档

- [文档索引](docs/README.md) —— 全部文档一览
- [安装与使用](docs/安装与使用.md) · [GitHub Actions](docs/GitHub-Actions-从零开始.md)
- [版本记录](docs/版本记录.md) —— 逐版改动、失败定位与耗时对照
- [发版清单](docs/发版清单.md) —— 六步流程；发版前照这个走
- [已知未修问题](docs/已知未修问题.md) —— 审查发现但未修复的问题，动手前先看这份
- [LICENSE](LICENSE) —— 授权范围：App 源码 MIT、内置固件不随 MIT
