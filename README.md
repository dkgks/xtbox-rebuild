# 网页版刷写台（web/）

浏览器版「Xiaote Box 2.0」：连盒子、读状态、拨开关、刷固件。

**在线地址：<https://yige5d.github.io/XTBox-refresh/>**（GitHub Pages，`main` 上 `web/**` 有改动就自动发布）。

**当前阶段：v2.0.28 已发布，网页版已同步并部署（含方案自动识别、手动兜底与诊断字段）。**
页面按浏览器能力选传输：支持 Web Bluetooth 就连真机，不支持则退回模拟演示（页头与连接页明示「模拟演示（不连接真机）」）；
加 `?mock=1` 可强制模拟。**真机尚未实测**——蓝牙链路按原厂库与 App 同代逻辑编排，等有盒子再收。
P5 已按 App 现状补齐安全门禁与交互细节，并同步 App 的两套高级功能开关方案：基础五项固定通用；高级区自动识别标准固件能力位（`reserved & 0xA0 == 0x80`）后显示标准固件 5 个高级项与扩展字节，识别不到时按保守策略只显示基础五项并允许手动选择「标准固件」或「V3固件」。V3 固件实际报告 `reserved=0x00`，不会自动识别，手动选择后显示 EAP/召唤实验性开关（无专属固件确认流程）。其余包括预检门禁、写失败反馈、刷写离开保护、真实剪贴板复制、日志跟随、诊断扩展折叠、桌面悬浮 Dock 等。
本目录不参与 Xcode 构建（`project.yml` 只收 `XiaoteBox/`），也不进 App 包。

## 方案（已定）

- **界面走 A 方案**：按 App 的四个板块（连接 / 固件 / 开关 / 诊断）+ 底部 Dock 复刻，
  明暗自适应、720 宽，46 个唯一 `accessibilityIdentifier` 映射为 `data-testid`，
  `Theme`（15 个语义色 × 明/暗/高对比四态）与 `AppLayout`（pageInset 16 / cardInset 16 / maxWidth 720 / 最小触控 44）
  由脚本生成 `src/tokens.json` 与 `src/styles/tokens.css`。**不沿用**原站深色单页 UI。
- **协议与刷写引擎直接复用原厂库**（`vendor/`，字节级不改），
  它们的位定义、CRC 口径、状态页布局与 `XiaoteBox/Core/` 同代、逐项一致（见 `vendor/PROVENANCE.md`）。
- **固件用我们自己的 14 个**（与 `XiaoteBox/Resources/Firmware/` 逐字节相同，791348 字节；主列表 5 个 + 归档 9 个），
  不引入原站上一代镜像的 2 个旧代固件。
- **不实现激活握手**：2026-11-30 起的新固件需服务端 `/xtbox-auth/activate` 签名，原站也留空；
  与 App 同策略——遇到需激活固件提示刷解锁版。Swift 侧 6 个 `auth*` 常量同为未使用状态。
- **传输两套，接口一致**：`transport.mjs`（真机）与 `mockTransport`（模拟）都实现
  `connect / disconnect / readSwitches / writeSwitch / allOff / preflight / flash`，
  面板与外壳不区分两者。选哪套由 `navigator.bluetooth` 决定，`?mock=1` 强制模拟。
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
├─ fw/                     14 个固件（与 Resources/Firmware 同字节）+ manifest.json
├─ src/
│  ├─ tokens.json          Theme/AppLayout 的结构化镜像（gen_tokens.py 生成）
│  ├─ styles/tokens.css    CSS 变量（gen_tokens.py 生成，勿手改）
│  ├─ styles/base.css      基础样式，颜色全部走 var(--xt-*)
│  ├─ ui.mjs               小助手：转义 / 卡片 / 按钮 / 状态 / 键值 / 开关行 / 进度 / 输入
│  ├─ data.mjs             文案与位表：FLAG、开关分组、诊断字段、固件清单地址
│  ├─ state.mjs            状态树 + actions + mockTransport（模拟连接 / 读写 / 刷写）
│  ├─ transport.mjs        真机传输：设备选择 / GATT 会话 / 读版本 / 读写开关 / 刷写事件映射
│  ├─ fwbytes.mjs          固件字节取用与预检（大小 / 0x258 / 完整性值 / CRC32 / SHA-256）
│  ├─ app.mjs              外壳：四板块路由、Dock、挂载与局部更新
│  ├─ dom-patch.mjs        增量 DOM morph：保留节点身份、焦点、滚动与 details 展开态
│  ├─ sheet-motion.mjs     弹层拖拽关闭（指针追踪 / 橡皮筋 / 速度投射 / 弹簧）与退场动画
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
   ├─ ui_smoke.mjs         界面字符串级验收（node，103 条）
   ├─ transport.mjs        传输与预检验收（node，116 条；假 BLE/OTA + 14 个真实固件）
   └─ p3.mjs               本地固件导入、刷后回读、复制日志验收（node，39 条）
```

## 自检

```bash
python3 web/tools/check_web_fw.py      # 固件三方核 + vendor 指纹（CI 用）
python3 web/tools/gen_manifest.py --check
python3 web/tools/gen_tokens.py --check  # 令牌与 Swift Theme 一致
node web/tests/vectors.mjs             # 49 条协议向量
node web/tests/ui_smoke.mjs            # 103 条界面验收
node web/tests/transport.mjs           # 116 条传输与预检验收（无需真机）
node web/tests/p3.mjs                  # 39 条本地固件与刷后回读验收
```

本地看页面（任选其一，须在 localhost 或 HTTPS 下）：

```bash
cd web && python3 -m http.server 8123 --bind 127.0.0.1
# 打开 http://127.0.0.1:8123/index.html
```

界面验收覆盖：46 个 `data-testid` 全部出现；`base.css` 无字面色值（颜色只走令牌）；
GOG 反向位（bit3 为 0 时开关显示为开）；刷写进度 42%；诊断原始帧在详细模式出现；
未连接时开关/刷写按钮禁用；未预检时「开始刷写」被拦截；基础五项固定显示；自动识别到标准固件时渲染标准高级开关，`reserved=0x00` 时保守只显示基础五项并可手动切换「标准固件」/「V3固件」，V3 方案渲染 EAP/召唤且无专属固件确认 UI；
全部关闭确认卡与扩展诊断折叠区正常渲染；无占位文案。

## P2 做了什么

- **真机传输**（`src/transport.mjs`）：`requestDevice` 在点击的同一任务里同步发起（否则浏览器拒绝弹选择器）；
  连上后读版本串、读开关（隐道 144/0 优先，失败退旧版 0x82/0x02）、写开关后**回读确认**、
  全部关闭、刷写时把引擎事件映射成进度与日志。断线由 `gattserverdisconnected` 统一回调（P3 起先自动重连，见下）。
- **真实预检**（`src/fwbytes.mjs`）：按清单取 `.bin` 后逐项核对——文件大小、头部 `0x258` 长度字段、
  完整性值（`0x25A..0x269` 的 16 个 ASCII，**不是现算 MD5**）、官方口径 CRC32（偏移 256 起、前 256 字节不参与）、SHA-256。
  结果直接进固件面板的徽章与预检弹层。模拟传输用同一份校验代码，所以两边结论一致。
- **错误口径**：用户在选择器点取消 → 回「未连接」并记一条日志，不算失败；
  不支持蓝牙 / 非安全上下文 → 中文提示指出该用哪个浏览器。

## P3 做了什么

- **本地 `.bin` 真正导入**：选文件后 `file.arrayBuffer()` 读进内存，用同一套口径算出大小、CRC32、
  完整性值（`0x25A..0x269` 那 16 个 ASCII），在导入弹层与选择弹层里都能看到；能选中、能预检、能拿去刷。
  字节只存在当前页面内存里，**刷新页面或换标签页就要重新导入**；同名再导入是覆盖。
  本地文件没有清单可比对，预检只校验「文件头自洽」：`0x258` 长度字段等于文件长度、完整性值是 16 位十六进制，
  再加上现场算出的 CRC32 与 SHA-256；头部自检不通过的文件在界面上标红，且不允许送去刷写。
  读取失败的条目（老浏览器没有 `arrayBuffer()`、或读文件抛错）会留在列表里标红说明原因，
  在「选择固件」弹层里**不可点选**，避免把一份没读到内容的条目当成能刷的东西。
- **刷后回读**：刷写事件走完 `done` / `done-reboot` 后，自动再读一次版本串与开关位（版本读不到会重试两次），
  结果写回「连接」面板的固件版本与「开关」面板的状态，并在完成文案与日志里留下「回读确认」。
  读不到不算刷写失败——盒子可能还在重启。
- **断线自动重连**：`gattserverdisconnected` 触发后先进入「正在重连」，用**同一台设备**（不再弹选择器，
  无需用户手势）按 400ms / 900ms / 1800ms 退避重试三次；成功则回到「已连接」并重新读版本与开关，
  三次都失败才转「连接失败」并提示重新连接。用户自己点「断开」时不会自动重连。
- **顺带修掉 P2 的一处遗留**：内置固件清单此前只在模拟传输里加载，真机模式下选择弹层会显示「固件清单未加载」。
  现在清单加载在 `createStore` 里做，与传输无关。

## 发布（P4）

- `.github/workflows/pages.yml`：`main` 上 `web/**` 或该工作流自身有改动时，把 `web/` 用 rsync 摊到 `public/`
  （附 `.nojekyll`），再以孤儿提交强推到 `gh-pages` 分支。只给 `contents: write`，不依赖 Pages 专用动作。
- 仓库侧的 Pages Source 已设为 `gh-pages` 分支（一次性设置，之后工作流自己维护内容）。
- 页面全部用相对路径（`./src/...`、`./fw/manifest.json` 经 `import.meta.url` 解析），所以 `/XTBox-refresh/` 子路径下可用。
- 已在公网地址用无头浏览器验过：页面渲染、三个原厂库加载、内置清单 11 条、预检跑通。
  线上没有 Web Bluetooth 时自动退回模拟传输（页头会写「模拟传输」）。

## P5 做了什么

- **安全与协议对齐**：全部关闭先读最新 flags，按生效方案只清已识别基础位（V3 `flags & 0x18`、标准固件 `flags & 0x98`、未识别 `flags & 0xF8`），带确认框与回读校验；
  开始刷写强制要求预检通过；高级功能方案支持自动识别与手动选择（自动 / 标准固件 / V3固件），基础五项通用，V3 固件方案下 EAP/召唤为实验性开关；
  开关操作统一串行锁，写前读取、写后回读一致才算成功，失败有中文反馈与日志；刷写期间关闭/刷新页面会触发离开确认。
- **模拟模式显式化**：不支持 Web Bluetooth 或 `?mock=1` 时，页头与连接页明确写「模拟演示（不连接真机）」，主按钮改为「开始模拟演示」。
- **交互与可访问性**：弹层支持 Escape 关闭、焦点陷阱与关闭后焦点归还，背景设为 inert；重绘保留输入焦点、输入选区与滚动位置；
  日志「跟随」会真正自动滚到最新；复制日志真的写入剪贴板；按钮/开关补按压与 `:focus-visible` 反馈，开关热区扩到 44px；
  弹层首次打开有进场动画并尊重 `prefers-reduced-motion`；桌面端 Dock 收成限宽悬浮条。
- **界面补齐**：连接页新增「刷新状态」、重连/连接中「取消连接」与完整测试须知；诊断页新增校验和策略、写缓冲区未排空、
  上次结果帧 CRC、危险帧拦截与「扩展诊断」折叠；本地固件导入支持 `.bin` / `.fw` / `.img`；进度条改用 `transform` 动画。

## 开关方案自动识别（v2.0.28）

- **基础五项固定通用**：转向灯变道 / 红绿灯自动启停 / 辅助提醒处理 / 绿灯续行 / 高速自动暂停始终显示与可写，不随高级功能方案切换。
- **自动识别**：读取状态后按 `reserved` 能力位识别，`(reserved & 0xA0) == 0x80` 判为标准固件并显示对应高级功能与扩展位；识别不到时返回「未识别」，只显示基础五项，不自动暴露任何高级开关。
- **保守回退**：V3 固件实际报告 `reserved=0x00`，与旧固件相同，不能正向识别，因此不会自动切到 V3；高级区提供「自动 / 标准固件 / V3固件」手动选择，手动选择只影响高级功能，基础五项不变。
- **未知方案写入边界**：仅基础项可写，只改自身位；全部关闭只清 `0x01/0x02/0x04`，保留 `0x08/0x10` 与未知高级位 `0x20/0x40/0x80`。
- 状态字段新增 `profileMode`（`auto | manual`）、`manualProfile`（`null | localClone | standard`），`profile` 增加 `unknown`；方案控件使用 `switch-profile-picker` / `switch-profile-option-*`、`switch-profile-hint` 与 `switch-profile-reading`。

## 还没做的

- 真机实测：蓝牙链路按原厂库与 App 同代逻辑编排，等有盒子再收紧。
- 本地固件字节只在当前页面内存里，刷新即丢；如需跨刷新保留，要另做 IndexedDB 存储。
- 真机重连/刷写中途关闭页面的保护只做了浏览器 `beforeunload` 提示，不能阻止系统强杀标签页。
