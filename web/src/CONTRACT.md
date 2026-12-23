# 面板接口约定（P1）

四个板块 + 一个弹层模块，各写一个文件，**只改自己那一个文件**，不改别的、不新增 CSS。

## 文件与负责人

| 文件 | 对应 SwiftUI 源码（必读，照结构移植） | 标识前缀 |
| --- | --- | --- |
| `web/src/panels/connection.mjs` | `XiaoteBox/UI/ContentView+Connection.swift`、`ContentView.swift` 的 `pageHeader` | `connection.*` |
| `web/src/panels/firmware.mjs` | `XiaoteBox/UI/ContentView+FirmwarePage.swift` | `firmware.*` |
| `web/src/panels/switches.mjs` | `XiaoteBox/UI/ContentView+Switches.swift` | `switches.*` / `switch-*` / `feature-switch-*` |
| `web/src/panels/diagnostics.mjs` | `XiaoteBox/UI/ContentView+Diagnostics.swift`、`ContentView+RuntimeLogs.swift` | `diagnostics.*` / `log.*` |
| `web/src/sheets.mjs` | `XiaoteBox/UI/ContentView+Sheets.swift`（五个弹层） | `firmware.popup.*` / `firmware.preflight.*` / `firmware.choice.*` / `firmware.local.*` |

## 模块契约

```js
// 面板模块（四个）
export const id = 'connection';           // connection | firmware | switches | diagnostics
export function render(ctx) { return '<div class="panel">…</div>'; }  // 返回 HTML 字符串
export function bind(root, ctx) {}        // root 是本面板的容器元素（已插入文档）

// 弹层模块
export const ROUTES = ['selection', 'preflight', 'options', 'file', 'share'];
export function render(ctx) {}            // 没有打开的弹层时返回 ''
export function bind(root, ctx) {}
```

`ctx` 对象：

```js
{
  state,          // 当前状态快照（只读，字段见下）
  h,              // web/src/ui.mjs 的全部导出：esc / card / btn / status / kv / switchRow / progress / note / list / field / check / empty
  act,            // web/src/state.mjs 的 actions（见下）
  switchGroups,   // web/src/data.mjs 的 SWITCH_GROUPS
  additionalSwitches, // V3固件额外开关
  localSwitchGroups,  // 标准固件高级开关组
  switchProfiles,     // [{ id, title }]，顺序为标准固件、V3固件（手动选项；另有「自动」按钮）
  allSwitches,    // (profile?) => 扁平条目
  diag1, diag2,   // 诊断位名表
  flag,           // 位定义 FLAG
}
```

## 状态快照字段

```
state.connection = { status, deviceName, firmwareVersion, maxWriteLength, lastError, mock }
   status: idle | scanning | connecting | discovering | ready | failed
state.switches   = { flags, intentFlags, extFlags, intentExtFlags, channel, profileMode, manualProfile, profile, isVr4, isR3b,
                     status, pendingSwitch, isReading, readStage, allOffBusy, r79Unlocked, feedback, lastFeedback }
   channel: none | v5 | covert | legacy
   profileMode: auto（自动识别，默认）| manual（手动选择高级方案）
   manualProfile: null | localClone（标准固件）| standard（V3固件）
   profile: localClone（标准固件）| standard（V3固件）| unknown（未识别，仅基础五项）
   status: null 或 { flags, flagsBits, diag, diagBits, diag2, diag2Bits, reserved, ckGood, can3fdBus,
                     inj293, inj3fdSet, inj3fdClear, txFail, cnt293Can1, cnt293Can2, cnt3fdCan1, epas }
state.firmware   = { bundled[], bundledLoaded, bundledVerified, selected, preflight{}, preflighting, local[], flashAgree, flashRetries, flashGapMs }
   bundled[i] = { id, file, label, group, size, crcHex, md5t, sha256, version, note, bundled:true }
   preflight[id] = { ok, items:[{label, expect, actual, ok}], notes:[string] }
   local[i] = { id:'local:<文件名>', name, file, label, group:'本地', local:true, size, crcHex, md5t, version, sha256, ok }
state.ota        = { state, progress, message, failed, resultCRC, resultPayloadLength,
                     dangerBlocked, checksumMismatch, writeBackpressure }
   state: idle | entering | flashing | verifying | rebooting | done | failed
state.logs       = { mode: summary|detailed, follow, hasCopied, entries:[{time, level, text, frame}], detailOpen }
state.ui         = { tab, sheet, switchConfirm, allOffConfirm }
```

## 可调用的动作

```
act.setTab(tab)            act.openSheet(route)      act.closeSheet()
act.connect()              act.disconnect()
act.refreshSwitches()      act.toggleSwitch(id, on, opts)  act.confirmToggleSwitch()  act.cancelToggleSwitch()
act.setSwitchProfile(profile)  // profile: auto | localClone | standard
act.requestAllOff()  act.cancelAllOff()  act.allOff()
act.selectFirmware(id)     act.setFlashAgree(bool)   act.setRetries(n)  act.setGapMs(n)
act.importLocal(file)      act.deleteLocal(name)     act.startFlash()
   // importLocal 收 File-like（name / size / arrayBuffer()），旧签名 (name, size) 仍兼容但条目不可刷
act.setLogMode(mode)       act.setFollow(bool)       act.copyLog()  act.openShare()
act.logDetail(bool)
```

## 硬性要求

1. **只用 `ui.mjs` 的助手或下列既有 class 产 HTML**，不写 `<style>`、不加新 class、不改 `base.css`：
   `panel card card__head card__title card__badge card__body btn btn--primary btn--secondary btn--danger btn--ghost btn-row status status--ok|warn|err|dim|accent kv kv__k kv__v field field__label field__row input check check__text switch-row switch-row__text switch-row__label switch-row__desc switch-row__toggle progress progress__track progress__bar progress__label list list__row list__time list__text note note--warn|err|ok sheet sheet__head sheet__title sheet__head .sheet__close sheet__body sheet__foot stack grid muted mono badge sr-only disclosure disclosure__summary disclosure__body log-head log-controls log-mode log-scroll`
2. **所有用户可见文案用简体中文**，与 Swift 原文案一致（不要自己润色改写）；只有协议标识（UUID、`0x293`、CRC 十六进制、文件名）保留原文。
3. **标识必须与 Swift 一致**（`data-testid`），按下表逐条落实，名字一个字符都不能变：
   - connection：`connection.search`、`connection.status`、`connection.content`
   - firmware：`firmware.content`、`firmware.trigger.selection`、`firmware.trigger.preflight`、`firmware.trigger.options`、`firmware.import`、`firmware.result`、`firmware.consent`、`firmware.start`、`firmware.block-reason`、`firmware.warning`
   - switches：`switches.header-card`、`switches.content`、`switch-state-badge`、`switch-state-refresh`、`switch-all-off`、`switch-profile-picker`、`switch-profile-option-auto`、`switch-profile-option-localClone`、`switch-profile-option-standard`、`switch-profile-hint`、`switch-profile-reading`、`switch-confirm-ok`、`switch-confirm-cancel`、`switch-card-<groupId>`、`feature-switch-<id>`
   - diagnostics：`diagnostics.list`、`log.panel`、`log.panel.header`、`log.mode`、`log.follow`、`log.latest`、`log.export`、`log.copy`、`log.actions`、`log.disclosure`、`log.preview.message`、`log.detail.back`、`uiTest.dynamicTypeSize`
   - 弹层：`firmware.popup.<route>`、`firmware.popup.close.<route>`、`firmware.preflight.notes`、`firmware.retries`、`firmware.gap`、`firmware.local.<文件名>`、`firmware.local.delete.<文件名>`、`firmware.local.delete-result`、`firmware.local.delete.confirm`、`firmware.choice.<固件id>`
4. **无真机**：一切数据来自 `ctx.state`，不要自己发起 BLE 调用（传输层由 `state.mjs` 提供）。
5. **纯函数优先**：`render()` 不得有副作用、不得读 `Date.now()` 以外的全局状态；`bind()` 用 `root.querySelector` 绑定 `click`/`change`。
6. 文件行数上限 400 行；不引第三方库；ES module 语法。
