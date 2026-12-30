# Path ownership（App / 发布）

本仓库为 App/发布单仓。网页版与 `web/` 工作区已于 2026-12-26 移除；不再保留独立网页版 agent、网页版分支或 GitHub Pages。

## 所有权

| 归属 | 路径 | 规则 |
| --- | --- | --- |
| App/发布侧 | `XiaoteBox/**`、`XiaoteBox.xcodeproj/**`、`project.yml`、`tools/*.swift`、`scripts/**`、`.github/**`、`docs/**`、根 `README.md` | Swift、BLE/OTA、固件目录、版本号、构建脚本、Release 与每日巡检均由 App/发布侧维护 |
| 固件 | `XiaoteBox/Resources/Firmware/**`、`XiaoteBox/Resources/DialFirmware/**`、`XiaoteBox/Core/XTFirmwareCatalog.swift` | 固件元数据与内置固件逐项一致；固件二进制（盒子 + 表盘）不随 MIT 授权 |

## 工作区

- App/发布与每日巡检：`/vol1/@appshare/ClaudeCode/XTBox-refresh-repo`
- 不保留网页版独立 clone 或 `web/*` 分支。

## 验证与发版

- `quick`：核心回归 + Release 编译 + 架构/包内固件检查；`full` 追加模拟器 UI 验收；发版必须走 `full`。
- Preflight 只做版本一致性、内置固件一致性、内部目录/凭据检查。
- 版本记录、`docs/已知未修问题.md`、根 `README.md` 与 Release 由发布侧统一维护。
- 需要协调的事项通过 `area:ios` / `area:shared` 标签区分。
