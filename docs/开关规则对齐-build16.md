# build16 开关规则对齐（未构建源码候选）

本轮只准备源码；未启动云端构建，未生成 build16 IPA。已交付 build15 IPA 与同版源码 ZIP、通用交付文件保持原样。工程 `CFBundleShortVersionString=2.0`、`CFBundleVersion=16`、最低 iOS 15.0。

## 明确采用的规则

| 位 | 内部 ID | 当前名称 | 行为 |
| --- | --- | --- | --- |
| `0x01` | `AP_293` | AP自动变道 | 开启时清除 EAP `0x20` |
| `0x02` | `TLSSC_3FD` | 红绿灯自动启停 | 正向位 |
| `0x04` | `DND` | 辅助AP提醒 | 正向位 |
| `0x08` | `GOG` | 绿灯续行 | 反向位；开启时清 `0x08`，同时置 `0x10` |
| `0x10` | `GOG_GATE` | 高速自动暂停 | 正向位；沿用内部 ID |
| `0x20` | `EAP` | EAP 界面层级注入 | 开启时清除 AP `0x01` |
| `0x40` | `SUMMON` | 召唤解锁 | 沿用原有独立位，不新增自动打开 EAP 的联动 |

「全部关闭」预先读取最新 flags，再精确计算 `flags & 0x18`，只保留绿灯续行和高速自动暂停的原位值。即使未确认专属固件，也清除 EAP、召唤及 `0x80`；例如 `FF→18`、`F7→10`、`EF→08`、`E7→00`。由于 GOG 是反向位，保留 `0x08` 指保留当前状态，并非强制关闭 GOG。

AP/EAP 互斥按“后打开的生效”落实；关闭一项不会顺带关闭另一项，也不会恢复此前被清掉的项。普通 toggle 和直接位掩码入口共用计算规则，最终发送入口再拦截冲突目标。直接请求同时开启 `0x01|0x20` 会记录互斥提示，且不发送设置帧。

若真实回读已经同时含 `0x01/0x20`，读取仍原样显示；本次未增加自动修复写入。用户先关闭任一项或使用「全部关闭」消除冲突，再调整无关开关，避免无关动作替用户决定保留 AP 还是 EAP。

## 保留的识别与通信行为

- 基础识别掩码 `0x17`；用户确认当前连接的专属固件后为 `0x77`。本次未放开 GOG 的识别条件，它仍以未知项禁用。纯位规则与写入资格分别检查。
- 先读取、再写入、再完整回读；完整 flags 一致才记录成功。写失败或回读不一致维持实际状态；保存 ACK 超时只回读，不重复保存。
- 连接 / 读写 / OTA / 恢复互锁，确认随断线、版本变化、OTA 失效的规则保持原样。
- 七项顺序、accessibility ID、52×44pt 开关控件和其它布局保持原样。旧闸门依赖提示改成“高速自动暂停当前关闭”，不再声称此位关闭会使绿灯功能失效。
- BLE 传输、帧格式、OTA 逻辑、工作流和 12 个内置固件资源保持原样。

## 回归准备与本地核验范围

新增 `switchRulesRegression()`，使用独立 Boolean-cell 参考算法。预期覆盖全部 256 初值：raw-mask 131,072 个目标、命名开关 3,584 个、全部关闭 256 个、未知 key 512 个，共 135,424 个纯目标；另外覆盖 v5/covert 双通道实际 Engine 写入口，包括确认前后全部关闭、双向互斥、已有冲突与外部新冲突、写失败、回读不一致、丢 ACK。预期新标记为：

```text
SWITCH_RULES_REGRESSION_OK cases=59 assertions=... pure_targets=135424 scenarios=...
```

这是待原生运行的场景与输出格式，尚无 build16 原生成功回执。原 288 组开关快照、18 个 V3 场景及 BLE/OTA/恢复测试保留；只按新合同调整相关位目标预期。默认/XXXL UI 测试保留旧断言并追加名称、互斥和全部关闭说明检查。

本地使用冻结 build15 ZIP（SHA-256 `88dced178364438e5127c363e5061a7a2041c74adf38402b99c1ffe7e0d3f250`）作差异基线。静态检查包括 Python 语法、Swift 语法树差分、保护语料与原断言保留、UI 文案变更范围和位运算模型。11 个 Swift 文件沿用同样的 9 个解析器语法局限节点，未新增异常；语法树检查不等同 Swift 编译。12 个固件合计 653,224 字节，并通过长度/CRC/md5t 校验。

`parity_check.py` 的原版/镜像站/新增语料仍为 43/25/5，8 条新名称/说明以精确 `REVISED` 映射记录；源码文本的镜像站检查为 24/25，唯一历史缺项仍是“展开完整说明”。此为源码文本检查，未拿旧 IPA 充当新二进制验证。

本机没有 Swift/Xcode 工具链；本轮未执行 SDK 编译、Swift 回归、XCTest/模拟器或硬件验证。此前 build15 的云端通过记录仅证明 build15。后续每次云端构建仍须先选择「快速生成 IPA」或「完整 UI 验收」。

## 后续原生复现

在 Mac/Xcode 环境，从工程根目录编译实际生产 Core/Catalog/Engine 与 mock BLE：

```bash
mkdir -p check/regressions
xcrun swiftc -swift-version 5 -parse-as-library \
  XTBox/Core/XTBoxCore.swift \
  XTBox/Core/XTFirmwareCatalog.swift \
  XTBox/Core/XTBoxEngine.swift \
  tools/switch_sync_regression.swift \
  -o check/regressions/switch-sync
check/regressions/switch-sync
```

同时按既有工作流运行 BLE 队列及日志回归。选择完整 UI 验收模式时，再执行默认与 XXXL 测试及截图核验；这些待运行检查不计入本地完成结果。
