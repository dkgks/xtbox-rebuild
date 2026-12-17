// web/src/panels/connection.mjs —— 「连接」面板。
// 移植自 XiaoteBox/UI/ContentView+Connection.swift（连接卡片 + 使用须知），
// 状态标识沿用 ContentView.swift 页头的 connection.status。

export const id = 'connection';

// Swift XTConnState 的网页侧状态文案与配色
const STATUS = {
  idle: { kind: 'dim', text: '未连接' },
  scanning: { kind: 'accent', text: '正在搜索' },
  connecting: { kind: 'accent', text: '正在连接' },
  discovering: { kind: 'accent', text: '正在发现服务' },
  reconnecting: { kind: 'accent', text: '正在重连' },
  ready: { kind: 'ok', text: '已连接' },
  failed: { kind: 'err', text: '连接失败' },
};

// Swift 的 connectionBusy / otaBusy
const BUSY = new Set(['scanning', 'connecting', 'discovering', 'reconnecting']);
const OTA_BUSY = new Set(['entering', 'flashing', 'verifying', 'rebooting']);

// 各状态下的说明文案，取自 Swift 的 linkHint（失败态由 lastError 单独提示）
function hintFor(status) {
  switch (status) {
    case 'scanning':
      return '正在搜索附近的盒子，将自动连接第一个匹配设备。';
    case 'connecting':
    case 'discovering':
      return '正在准备通信，请保持 App 在前台。';
    case 'reconnecting':
      return '连接意外断开，正在用同一台盒子重试；保持盒子通电并靠近手机。';
    case 'ready':
      return '开关改动即时写入盒子，并自动回读核对。更换盒子前请先断开。';
    case 'failed':
      return '';
    default:
      return '给盒子通电并靠近手机，点击搜索即可自动连接。附近有多个盒子时，请仅给目标盒子通电。';
  }
}

export function render(ctx) {
  const { state, h } = ctx;
  const c = (state && state.connection) || {};
  const ota = (state && state.ota) || {};
  const status = STATUS[c.status] ? c.status : 'idle';
  const badge = STATUS[status];
  const busy = BUSY.has(status);
  const isReady = status === 'ready';
  const otaBusy = OTA_BUSY.has(ota.state);

  // ── 连接卡片 ────────────────────────────────────────────────────────
  let body = h.status({ kind: badge.kind, text: badge.text, testid: 'connection.status' });

  if (isReady) {
    body += h.kv('设备', c.deviceName || '—');
    body += h.kv('固件版本', c.firmwareVersion || '未读取');
    body += h.kv(
      '写入长度',
      `${c.maxWriteLength != null ? c.maxWriteLength : '—'} 字节`,
      { mono: true },
    );
    body += h.kv('服务 UUID', c.serviceUuid || '—', { mono: true });
  }

  if (status === 'failed') {
    // 失败原因：用错误提示块展示，位置在 connection.content 面板内
    body += h.note(c.lastError || '连接失败', 'err');
  }

  const hint = hintFor(status);
  if (hint) body += h.note(hint);

  if (isReady) {
    body += h.btn({
      label: '断开连接',
      kind: 'secondary',
      testid: 'connection.search',
      action: 'disconnect',
      disabled: otaBusy,
    });
  } else {
    body += h.btn({
      label: '选择盒子并连接',
      kind: 'primary',
      testid: 'connection.search',
      action: 'connect',
      disabled: busy || otaBusy,
    });
  }

  // ── 说明卡片 ────────────────────────────────────────────────────────
  const help = h.card({
    title: '说明',
    body:
      h.note('需在支持 Web Bluetooth 的浏览器中打开：安卓请使用 Chrome 或 Edge，iOS 请使用 Bluefy。') +
      h.note('页面必须通过 HTTPS 访问，或在 localhost 下打开；否则浏览器不会提供蓝牙连接能力。'),
  });

  return `<div class="panel" data-testid="connection.content">${h.card({
    title: '连接',
    body,
  })}${help}</div>`;
}

export function bind(root, ctx) {
  if (!root) return;
  const buttons = root.querySelectorAll('[data-testid="connection.search"]');
  for (const button of buttons) {
    button.addEventListener('click', () => {
      if (button.disabled) return;
      const act = (ctx && ctx.act) || {};
      const current =
        (ctx && ctx.state && ctx.state.connection && ctx.state.connection.status) || 'idle';
      const action =
        button.dataset.action || (current === 'ready' ? 'disconnect' : 'connect');
      if (action === 'disconnect') {
        if (typeof act.disconnect === 'function') act.disconnect();
      } else if (action === 'connect') {
        if (typeof act.connect === 'function') act.connect();
      }
    });
  }
}
