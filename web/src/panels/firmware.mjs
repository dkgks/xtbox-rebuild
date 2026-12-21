// web/src/panels/firmware.mjs —— 固件页：当前固件 / 刷写准备 / 刷写须知 / 阻断原因
// 结构照 SwiftUI：XiaoteBox/UI/ContentView+FirmwarePage.swift（firmwareSummary + firmwareOperations + flashWarning）
// 只读 ctx.state 产 HTML，所有外部文本过 ui.mjs 的 esc()。

export const id = 'firmware';

/** Swift 侧 otaBusy：进升级模式后到重启前都不接受操作 */
const BUSY_STATES = ['entering', 'flashing', 'verifying', 'rebooting'];

function isBusy(ota) {
  return BUSY_STATES.includes(ota.state);
}

/** Swift 的 otaStatusText（补上 done / failed 两个终态） */
function otaStatusText(ota) {
  switch (ota.state) {
    case 'idle':
      return ota.failed ? '上次未完成' : '待刷写';
    case 'entering':
      return '准备刷写';
    case 'flashing':
      return `刷写中 ${Math.round((ota.progress || 0) * 100)}%`;
    case 'verifying':
      return '正在校验';
    case 'rebooting':
      return '等待重启';
    case 'done':
      return '刷写完成';
    case 'failed':
      return '刷写失败';
    default:
      return '待刷写';
  }
}

/** 字节数：与 Swift `size.formatted()` 一致的分组显示 */
function sizeText(n) {
  const v = Number(n);
  return Number.isFinite(v) ? `${v.toLocaleString('en-US')} 字节` : '—';
}

/** 结果区 CRC 取十六进制：0x 前缀 + 大写 8 位 */
function crcText(crc) {
  if (crc == null || Number.isNaN(Number(crc))) return '—';
  return `0x${(Number(crc) >>> 0).toString(16).toUpperCase().padStart(8, '0')}`;
}

/** 当前固件卡片：Card(title: "当前固件", badge: verdict) */
function summaryCard(ctx, fw) {
  const { card, btn, status, kv, empty } = ctx.h;
  const fwState = ctx.state.firmware;
  const busy = isBusy(ctx.state.ota);
  const pf = fw ? fwState.preflight[fw.id] : null;
  const badge = !fw ? undefined : pf ? (pf.ok ? '预检通过' : '预检未通过') : '待预检';

  const rows = fw
    ? [
        kv('固件', fw.label || '—'),
        kv('文件名', fw.file || '—', { mono: true }),
        kv('大小', sizeText(fw.size)),
        kv('CRC32', fw.crcHex || '—', { mono: true }),
        kv('md5t', fw.md5t || '—', { mono: true }),
        kv('版本', fw.version || '—', { mono: true }),
      ].join('')
    : empty('尚未选择固件，请先选择一个固件再开始刷写。');

  const list = fwState.bundled || [];
  const archived = list.filter((x) => x.group === '归档').length;
  const loaded =
    list.length > 0
      ? status({
          kind: 'accent',
          text: `内置固件清单已加载 ${list.length} 个（主列表 ${list.length - archived} + 归档 ${archived}）`,
        })
      : '';

  const body = `<div class="stack">
    ${rows}
    ${loaded}
    <div class="btn-row">
      ${btn({
        label: '选择固件',
        kind: 'secondary',
        testid: 'firmware.trigger.selection',
        disabled: busy || !!fwState.preflighting,
      })}
    </div>
  </div>`;

  return card({ title: '当前固件', badge, body });
}

/** 结果区：按 ota.state 渲染 */
function resultRegion(h, ota) {
  const { progress, status, kv, note, empty } = h;
  const wrap = (html, alert = false) =>
    `<div role="${alert ? 'alert' : 'status'}" aria-live="${alert ? 'assertive' : 'polite'}">${html}</div>`;
  switch (ota.state) {
    case 'idle':
      return wrap(`<div data-testid="firmware.result">${empty('尚未开始刷写')}</div>`);
    case 'entering':
    case 'flashing':
      return wrap(progress({ value: ota.progress || 0, label: ota.message, testid: 'firmware.result' }));
    case 'verifying':
    case 'rebooting':
      return wrap(`<div data-testid="firmware.result">${status({ kind: 'accent', text: ota.message })}</div>`);
    case 'done':
      return wrap(`<div class="stack" data-testid="firmware.result">
        ${status({ kind: 'ok', text: '刷写完成' })}
        ${kv('校验 CRC32', crcText(ota.resultCRC), { mono: true })}
        ${kv('有效载荷', sizeText(ota.resultPayloadLength))}
      </div>`);
    case 'failed':
      return wrap(`<div class="stack" data-testid="firmware.result">
        ${status({ kind: 'err', text: ota.message })}
        ${note('刷写未完成，请确认盒子仍在升级模式后重新开始；连续失败请更换固件或恢复回滚固件。', 'err')}
      </div>`, true);
    default:
      return wrap(`<div data-testid="firmware.result">${empty('尚未开始刷写')}</div>`);
  }
}

/** 阻断原因：逐条对应 Swift 的 fwBlockReason，全满足时返回 null */
function blockReason(state) {
  const ota = state.ota;
  const fwState = state.firmware;
  if (isBusy(ota)) return '正在刷写，请等待完成。';
  if (state.connection.status !== 'ready') return '先连接盒子，再开始刷写。';
  if (fwState.preflighting) return '正在预检，请等待完成。';
  const fw = fwState.selected;
  if (!fw) return '请先选择固件。';
  const pf = fwState.preflight[fw.id];
  if (!pf) return '请先完成预检，再开始刷写。';
  if (!pf.ok) return '预检未通过，请查看详情或更换固件。';
  if (!fwState.flashAgree) return '请先核对适配并确认刷写须知。';
  return null;
}

/** 实验固件警告：note 里写「未实车验证」或分组含「实验」时提示原文 */
function warningText(fw) {
  if (!fw) return null;
  const note = String(fw.note || '');
  if (note.includes('未实车验证') || note.includes('实验')) {
    return note || '实验固件，请先核对车辆适配并保留回滚固件。';
  }
  return null;
}

/** 刷写准备卡片：三个触发按钮 + 导入 + 结果 + 同意 + 开始 + 阻断原因 + 须知 */
function opsCard(ctx) {
  const { card, btn, note, check } = ctx.h;
  const state = ctx.state;
  const ota = state.ota;
  const fw = state.firmware.selected;
  const busy = isBusy(ota);
  const reason = blockReason(state);
  const warn = warningText(fw);

  const body = `<div class="stack">
    <div class="btn-row">
      ${btn({
        label: state.firmware.preflighting ? '正在预检…' : '预检与说明',
        kind: 'secondary',
        testid: 'firmware.trigger.preflight',
        disabled: busy || !!state.firmware.preflighting,
      })}
      ${btn({
        label: '刷写参数',
        kind: 'secondary',
        testid: 'firmware.trigger.options',
        disabled: busy,
      })}
      ${btn({
        label: '导入本地固件',
        kind: 'secondary',
        testid: 'firmware.import',
        disabled: busy,
      })}
    </div>
    ${resultRegion(ctx.h, ota)}
    ${check({
      label: '我已了解刷写风险：刷写中断可能导致盒子无法启动，我已保留回滚固件',
      name: 'flashAgree',
      checked: !!state.firmware.flashAgree,
      testid: 'firmware.consent',
      disabled: busy,
    })}
    ${btn({
      label: '开始刷写',
      kind: 'primary',
      testid: 'firmware.start',
      disabled: reason != null,
    })}
    ${reason != null ? note(reason, '', 'firmware.block-reason') : ''}
    ${warn != null ? note(warn, 'warn', 'firmware.warning') : ''}
    ${note('刷写期间不支持中止 —— 中途断电或退出会写坏固件。请保持前台等它跑完。')}
    ${note('刷写时保持前台。完成后盒子会重启并短暂断开，页面将自动重连并刷新状态。')}
  </div>`;

  return card({
    title: busy ? '正在刷写' : '刷写准备',
    badge: otaStatusText(ota),
    body,
  });
}

export function render(ctx) {
  const fw = ctx.state.firmware.selected;
  return `<div class="panel" data-testid="firmware.content">
    ${summaryCard(ctx, fw)}
    ${opsCard(ctx)}
  </div>`;
}

export function bind(root, ctx) {
  const act = ctx.act || {};
  const q = (tid) => root.querySelector(`[data-testid="${tid}"]`);

  // 属性赋值幂等：morph 保留节点后重复 bind 不会叠加监听器
  const on = (tid, prop, fn) => {
    const el = q(tid);
    if (el) el[prop] = fn;
  };
  const call = (fn, ...args) => {
    if (typeof act[fn] === 'function') act[fn](...args);
  };

  on('firmware.trigger.selection', 'onclick', () => call('openSheet', 'selection'));
  on('firmware.trigger.preflight', 'onclick', () => call('openSheet', 'preflight'));
  on('firmware.trigger.options', 'onclick', () => call('openSheet', 'options'));
  on('firmware.import', 'onclick', () => call('openSheet', 'file'));
  on('firmware.consent', 'onchange', (e) => call('setFlashAgree', !!e.target.checked));
  on('firmware.start', 'onclick', () => call('startFlash'));
}
