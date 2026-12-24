# Path ownership（App / 网页版分工）

本仓库由两个 agent 并行维护：**App/发布侧**负责 iOS、BLE/OTA、版本构建、Release 与每日巡检；**网页版 agent**负责 `web/` 前端与网页测试。以下边界避免两边抢同一工作区或互相覆盖。

## 所有权

| 归属 | 路径 | 规则 |
| --- | --- | --- |
| 网页版 agent | `web/index.html`、`web/src/**`、`web/tests/**`、`web/README.md`、`web/src/CONTRACT.md` | 网页版 UI、状态、面板、网页测试与网页说明由网页版 agent 维护；App 侧不直接改这些文件 |
| App/发布侧 | `XiaoteBox/**`、`XiaoteBox.xcodeproj/**`、`project.yml`、`tools/*.swift`、`scripts/**`、`docs/版本记录.md`、`docs/已知未修问题.md`、`docs/发版清单.md`、根 `README.md` 的版本/Release 段落 | Swift、BLE/OTA、版本号、构建脚本、Release、每日巡检由 App 侧维护 |
| 冻结 / 生成物 | `web/vendor/**`（3 个文件 sha256 冻结）；`web/fw/**`、`web/fw/manifest.json`、`web/src/tokens.json`、`web/src/styles/tokens.css` | 不手改生成物；固件或 Swift Theme 改动由 App 侧同步并跑 `web/tools/check_web_fw.py` / `gen_manifest.py --check` / `gen_tokens.py --check`；`vendor` 改动需单独约定并更新指纹 |
| 需要协调 | `CLAUDE.md`、`docs/agents/**`、`.github/**`、`docs/README.md`、`web/src/CONTRACT.md` 中与 Swift 对齐的标识/文案、根 `README.md` 功能表 | 先提 issue 或 PR；跨边界说明见下 |

## 工作区

- App/发布侧与每日巡检：`/vol1/@appshare/ClaudeCode/XTBox-refresh-repo`
- 网页版 agent：`/vol1/@appshare/ClaudeCode/XTBox-refresh-web`（独立 clone / 独立工作区；不要在同一个工作树里并行改）
- 两个 agent 都不要把未提交改动留在共享目录；网页版 agent 建议使用 `web/*` 分支并提 PR，至少只提交 `web/**`。

## 跨边界流转

- Swift 改动影响网页文案、`data-testid`、状态字段或 `CONTRACT`：App 侧更新 `web/src/CONTRACT.md` 的对应约定并提 `area:web` issue/PR；网页版 agent 跟随实现并补网页测试。
- 网页版需要 Swift 配合（协议、核心、App 文案）：网页版 agent 提 `area:ios` issue，不直接改 `XiaoteBox/**`。
- 版本记录、`docs/已知未修问题.md`、根 `README.md` Release 表格只由发布侧在发版时统一更新；网页版 agent 只改 `web/README.md`。
- 固件以 `XiaoteBox/Resources/Firmware/` 为源头；固件变更由 App 侧同步 `web/fw/` 与 `web/fw/manifest.json`，网页版 agent 只消费。
- GitHub issue 使用 `area:web` / `area:ios` / `area:shared` 标签区分归属。
- `web/**` 的 push/PR 不触发 iOS quick 构建；网页版由 Pages（`web/**` push）与 Preflight（全量）验收。需要验证 iOS 时在提交说明/issue 中注明。
