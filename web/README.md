# 网页版刷写台（web/）

浏览器版「Xiaote Box 2.0」：连盒子、读状态、拨开关、刷固件。

**当前阶段：P0（协议与资产落地）已完成，UI / 传输层尚未开始（P1+）。**
本目录不参与 Xcode 构建（`project.yml` 只收 `XiaoteBox/`），也不进 App 包。

## 方案（已定）

- **界面走 A 方案**：按 App 的四个板块（连接 / 固件 / 开关 / 诊断）+ 底部 Dock 复刻，
  明暗自适应、720 宽，50 个 `accessibilityIdentifier` 映射为 `data-testid`，
  `Theme`（13 个语义色 × 明/暗/高对比）与 `AppLayout`（pageInset 16 / cardInset 16 / maxWidth 720 / 最小触控 44）
  生成 `src/tokens.json`。**不沿用**原站深色单页 UI。
- **协议与刷写引擎直接复用原厂库**（`vendor/`，字节级不改），
  它们的位定义、CRC 口径、状态页布局与 `XiaoteBox/Core/` 同代、逐项一致（见 `vendor/PROVENANCE.md`）。
- **固件用我们自己的 12 个**（与 `XiaoteBox/Resources/Firmware/` 逐字节相同，653224 字节），
  不引入原站上一代镜像的 2 个旧代固件。
- **不实现激活握手**：2026-11-30 起的新固件需服务端 `/xtbox-auth/activate` 签名，原站也留空；
  与 App 同策略——遇到需激活固件提示刷解锁版。Swift 侧 6 个 `auth*` 常量同为未使用状态。
- **iOS 走 Bluefy**（第三方浏览器提供 Web Bluetooth）；系统 Safari 不支持。
- 页面必须 HTTPS（或 localhost），否则 `navigator.bluetooth` 不存在。

## 目录

```text
web/
├─ vendor/                  原厂协议库，字节不改，带 sha256 溯源
│  ├─ xtbox-protocol.js     帧编解码 · UUID · CRC32 · 开关位 · 状态页 · 授权帧
│  ├─ ota.js                刷写引擎：预检 → info → 逐包重试 → 取校验（与传输层无关）
│  ├─ ble-web.js            Web Bluetooth 传输：设备过滤 · GATT 订阅 · 串行写队列 · 拆帧
│  └─ PROVENANCE.md         来源、sha256、与 Swift 侧对照结论
├─ fw/                      12 个固件（与 Resources/Firmware 同字节）+ manifest.json
├─ tools/
│  ├─ gen_manifest.py       从 Swift 目录 + 固件生成 fw/manifest.json
│  └─ check_web_fw.py       CI：固件三方一致 + vendor 指纹
└─ tests/
   └─ vectors.mjs           协议向量（node，直接调 vendor 库）
```

## 自检

```bash
python3 web/tools/check_web_fw.py     # 固件三方核 + vendor 指纹（CI 用）
python3 web/tools/gen_manifest.py --check
node web/tests/vectors.mjs            # 49 条协议向量
```

向量覆盖：开关帧、OTA info/数据/结果帧、隐道存读、授权三帧、官方 CRC32（12 个固件逐一）、
状态页 48 字节镜像解码（大小端 / 位表）、页帧解码（4 页与 5 页自适应 / rsv 能力位）、
拆帧器（粘包与分包）、版本判定与 OTA 结果语义。

## 尚未做（P1 起）

- P1：`src/`（tokens、四板块、5 个弹层）、mock 传输、Playwright 界面验收
- P2：真实 Web Bluetooth 传输（连接、订阅、串行写、断线）
- P3：刷写全流程 + 本地 `.bin` 导入 + 刷后回读
- P4：GitHub Pages 发布 + Preflight 网页侧步骤（已随 P0 提前接入）
