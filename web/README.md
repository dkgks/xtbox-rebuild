# 网页版刷写台（web/）

浏览器版「Xiaote Box 2.0」：连盒子、读状态、拨开关、刷固件。

**当前阶段：P1（界面与模拟传输）已完成；真实 Web Bluetooth 传输与刷写尚未接入（P2+）。**
页面现在用 `mockTransport` 模拟设备，标题旁明示「网页版 · 模拟传输（未连真机）」。
本目录不参与 Xcode 构建（`project.yml` 只收 `XiaoteBox/`），也不进 App 包。

## 方案（已定）

- **界面走 A 方案**：按 App 的四个板块（连接 / 固件 / 开关 / 诊断）+ 底部 Dock 复刻，
  明暗自适应、720 宽，46 个唯一 `accessibilityIdentifier` 映射为 `data-testid`，
  `Theme`（15 个语义色 × 明/暗/高对比四态）与 `AppLayout`（pageInset 16 / cardInset 16 / maxWidth 720 / 最小触控 44）
  由脚本生成 `src/tokens.json` 与 `src/styles/tokens.css`。**不沿用**原站深色单页 UI。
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
├─ index.html              页面壳：tokens.css + base.css + src/app.mjs
├─ vendor/                 原厂协议库，字节不改，带 sha256 溯源
│  ├─ xtbox-protocol.js    帧编解码 · UUID · CRC32 · 开关位 · 状态页 · 授权帧
│  ├─ ota.js               刷写引擎：预检 → info → 逐包重试 → 取校验（与传输层无关）
│  ├─ ble-web.js           Web Bluetooth 传输：设备过滤 · GATT 订阅 · 串行写队列 · 拆帧
│  └─ PROVENANCE.md        来源、sha256、与 Swift 侧对照结论
├─ fw/                     12 个固件（与 Resources/Firmware 同字节）+ manifest.json
├─ src/
│  ├─ tokens.json          Theme/AppLayout 的结构化镜像（gen_tokens.py 生成）
│  ├─ styles/tokens.css    CSS 变量（gen_tokens.py 生成，勿手改）
│  ├─ styles/base.css      基础样式，颜色全部走 var(--xt-*)
│  ├─ ui.mjs               小助手：转义 / 卡片 / 按钮 / 状态 / 键值 / 开关行 / 进度 / 输入
│  ├─ data.mjs             文案与位表：FLAG、开关分组、互斥、诊断字段、固件清单地址
│  ├─ state.mjs            状态树 + actions + mockTransport（模拟连接 / 读写 / 刷写）
│  ├─ app.mjs              外壳：四板块路由、Dock、挂载与重渲染
│  ├─ panels/              四个板块
│  │  ├─ connection.mjs    连接
│  │  ├─ firmware.mjs      固件
│  │  ├─ switches.mjs      开关
│  │  └─ diagnostics.mjs   诊断
│  ├─ sheets.mjs           五个弹层（选择固件 / 刷写参数 / 预检确认 / 分享 / 日志详情）
│  └─ CONTRACT.md          面板接口约定（ctx、状态字段、class 白名单、标识清单）
├─ tools/
│  ├─ gen_manifest.py      从 Swift 目录 + 固件生成 fw/manifest.json
│  ├─ check_web_fw.py      CI：固件三方一致 + vendor 指纹
│  └─ gen_tokens.py        从 Swift Theme/AppLayout 生成 tokens（支持 --check）
└─ tests/
   ├─ vectors.mjs          协议向量（node，直接调 vendor 库）
   └─ ui_smoke.mjs         界面字符串级验收（node，72 条）
```

## 自检

```bash
python3 web/tools/check_web_fw.py      # 固件三方核 + vendor 指纹（CI 用）
python3 web/tools/gen_manifest.py --check
python3 web/tools/gen_tokens.py --check  # 令牌与 Swift Theme 一致
node web/tests/vectors.mjs             # 49 条协议向量
node web/tests/ui_smoke.mjs            # 72 条界面验收
```

本地看页面（任选其一，须在 localhost 或 HTTPS 下）：

```bash
cd web && python3 -m http.server 8123 --bind 127.0.0.1
# 打开 http://127.0.0.1:8123/index.html
```

界面验收覆盖：46 个 `data-testid` 全部出现；`base.css` 无字面色值（颜色只走令牌）；
GOG 反向位（bit3 为 0 时开关显示为开）；刷写进度 42%；诊断原始帧在详细模式出现；
未连接时开关/刷写按钮禁用；`block-reason` 在条件齐备后消失；无占位文案。

## 尚未做（P2 起）

- P2：真实 Web Bluetooth 传输（连接、订阅、串行写、断线重连），替换 `mockTransport`
- P3：刷写全流程 + 本地 `.bin` 导入 + 刷后回读
- P4：GitHub Pages 发布
