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
function hintFor(status, mock) {
  if (mock) {
    if (status === 'ready') {
      return '模拟演示中：写入只改变演示状态，不会操作真实盒子。需要真机请用支持 Web Bluetooth 的 Chrome / Edge 或 iOS 的 Bluefy 打开。';
    }
    if (status === 'failed') return '';
    return '当前为模拟演示模式：不会连接真实盒子。需要真机请用支持 Web Bluetooth 的 Chrome / Edge 或 iOS 的 Bluefy 打开。';
  }
  switch (status) {
    case 'scanning':
      return '正在搜索附近的盒子，将自动连接第一个匹配设备。';
    case 'connecting':
    case 'discovering':
      return '正在准备通信，请保持页面在前台。';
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
  const mock = !!c.mock;

  // ── 连接卡片 ────────────────────────────────────────────────────────
  let body = `<div role="status" aria-live="polite">${h.status({
    kind: badge.kind,
    text: badge.text,
    testid: 'connection.status',
  })}</div>`;

  if (mock) {
    body += h.note(
      isReady
        ? '模拟演示模式：以下设备与数据均为演示，不会连接真实盒子。'
        : '当前为模拟演示模式：不会连接真实盒子。',
      'warn',
      'connection.mock-note',
    );
  }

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

  const hint = hintFor(status, mock);
  if (hint) body += h.note(hint);

  if (isReady) {
    body += `<div class="btn-row">${h.btn({
      label: '断开连接',
      kind: 'secondary',
      testid: 'connection.search',
      action: 'disconnect',
      disabled: otaBusy,
    })}${h.btn({
      label: '刷新状态',
      kind: 'secondary',
      testid: 'connection.refresh',
      action: 'refresh',
      disabled: otaBusy || !!state.switches.isReading,
    })}</div>`;
  } else if (busy) {
    body += `<div class="btn-row">${h.btn({
      label: badge.text + '…',
      kind: 'primary',
      testid: 'connection.search',
      disabled: true,
    })}${h.btn({
      label: status === 'reconnecting' ? '停止重连' : '取消连接',
      kind: 'secondary',
      testid: 'connection.cancel',
      action: 'disconnect',
      disabled: otaBusy,
    })}</div>`;
  } else {
    body += h.btn({
      label: mock ? '开始模拟演示' : '选择盒子并连接',
      kind: 'primary',
      testid: 'connection.search',
      action: 'connect',
      disabled: otaBusy,
    });
  }

  // ── 使用须知卡片 ────────────────────────────────────────────────────
  const safety = `<details class="disclosure">
    <summary>查看完整测试须知</summary>
    <div class="stack disclosure__body">
      <p class="muted">测试前必做：① 车辆停稳、挂 P 档、空载；② 选封闭场地或空旷路段，不要在公共道路或车流密集处测试；③ 车上不要坐人（尤其不要坐后排）；④ 先确认原厂功能与仪表显示一切正常，再逐项开启。</p>
      <p class="muted">测试中：① 一次只开一个功能，确认表现正常再开下一个；② 行车中禁止操作手机、禁止刷写固件，需要操作请先停车；③ 任何一步出现异常，立即停止测试，关闭对应开关并回退固件。</p>
      <p class="muted">红绿灯自动启停、绿灯续行等辅助驾驶实验功能，仅限在封闭场地内做功能验证。实际效果取决于固件与车辆条件。需要恢复官方原版时，使用官方 App 或官方小程序恢复原厂版本。</p>
      <p class="muted">建议每次测试前后记录一次车辆状态，便于核对仪表、报警与续航变化。</p>
    </div>
  </details>`;
  const help = h.card({
    title: '使用须知',
    body:
      safety +
      h.note('操作前先停稳车辆、挂 P 档。刷写时保持页面在前台，等待盒子完成并重连。') +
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
  const act = (ctx && ctx.act) || {};
  for (const button of root.querySelectorAll('[data-action]')) {
    // 属性赋值幂等：morph 保留节点后重复 bind 不会叠加监听器
    button.onclick = () => {
      if (button.disabled) return;
      const action = button.dataset.action;
      if (action === 'disconnect') {
        if (typeof act.disconnect === 'function') act.disconnect();
      } else if (action === 'connect') {
        if (typeof act.connect === 'function') act.connect();
      } else if (action === 'refresh') {
        if (typeof act.refreshSwitches === 'function') act.refreshSwitches();
      }
    };
  }
}
