// web/src/panels/diagnostics.mjs —— 诊断页（盒子回报 + 运行日志）。
// 对应 Swift：ContentView+Diagnostics.swift、ContentView+RuntimeLogs.swift。
// 纯函数渲染，全部数据来自 ctx.state；交互在 bind() 里通过 data-testid 绑定。

import { card, btn, kv, list, empty, esc } from '../ui.mjs';

export const id = 'diagnostics';

/** flags 逐位中文名（与需求约定一致） */
const FLAG_ROWS = [
  ['AP_293', 'AP 自动变道'],
  ['TLSSC_3FD', '红绿灯自动启停'],
  ['DND', '免打扰'],
  ['GOG', '绿灯续行'],
  ['GOG_GATE', '绿灯闸门'],
  ['EAP', 'EAP 层级'],
  ['SUMMON', '召唤解锁'],
];

/** 计数器中文标签（数字原样展示） */
const COUNTER_ROWS = [
  ['ckGood', '校验正常计数'],
  ['inj293', '0x293 注入计数'],
  ['inj3fdSet', '3FD 设位计数'],
  ['inj3fdClear', '3FD 清位计数'],
  ['txFail', '发送失败计数'],
  ['cnt293Can1', '0x293 CAN1 计数'],
  ['cnt293Can2', '0x293 CAN2 计数'],
  ['cnt3fdCan1', '3FD CAN1 计数'],
];

function hex(v, width = 2) {
  const n = Number(v) || 0;
  return '0x' + (n >>> 0).toString(16).toUpperCase().padStart(width, '0');
}

function levelLabel(level) {
  switch (level) {
    case 'info':
      return '信息';
    case 'success':
      return '成功';
    case 'warn':
    case 'warning':
      return '警告';
    case 'error':
      return '错误';
    default:
      return level || '信息';
  }
}

/** 诊断分组：一组键值行 + 标题 */
function diagGroup(title, rows) {
  return `<div class="diag-group"><h3 class="diag-group__title">${title}</h3>${rows.join('')}</div>`;
}

/** 诊断卡片：把 state.switches.status 渲染成中文键值行 */
function diagnosticsCard(ctx) {
  const state = ctx.state;
  const st = state.switches && state.switches.status;
  if (!st) {
    return card({ title: '盒子回报', body: empty('尚未读取开关状态') });
  }

  // 开关位：固件 flags + 各开关标志位
  const flagRows = [];
  const flags = st.flags != null ? st.flags : state.switches.flags || 0;
  flagRows.push(kv('固件 flags', hex(flags), { mono: true }));
  flagRows.push(kv('固件 reserved', hex(st.reserved || 0), { mono: true }));

  const bits = st.flagsBits || {};
  for (const [key, label] of FLAG_ROWS) {
    const mask = ctx.flag ? ctx.flag[key] : undefined;
    const on = bits[key] != null ? !!bits[key] : !!(mask && (flags & mask));
    flagRows.push(kv(label, on ? '已置位' : '未置位'));
  }

  // 诊断位：diag / diag2，只列出已置位的项，中文名取自 ctx.diag1 / ctx.diag2
  const diagRows = [];
  const diagBits = st.diagBits || {};
  diagRows.push(kv('diag', hex(st.diag || 0), { mono: true }));
  const d1 = (ctx.diag1 || []).filter(([key]) => diagBits[key]);
  if (d1.length) for (const [, label] of d1) diagRows.push(kv(label, '已置位'));
  else diagRows.push(kv('diag 置位项', '无'));

  const diag2Bits = st.diag2Bits || {};
  diagRows.push(kv('diag2', hex(st.diag2 || 0), { mono: true }));
  const d2 = (ctx.diag2 || []).filter(([key]) => diag2Bits[key]);
  if (d2.length) for (const [, label] of d2) diagRows.push(kv(label, '已置位'));
  else diagRows.push(kv('diag2 置位项', '无'));

  // 计数器
  const counterRows = [];
  for (const [key, label] of COUNTER_ROWS) {
    counterRows.push(kv(label, st[key] == null ? '未读取' : String(st[key])));
  }

  // 刷写健康
  const ota = state.ota || {};
  const otaRows = [];
  otaRows.push(kv('校验和策略', '观察（告警放行）'));
  otaRows.push(kv('写缓冲区未排空', `${ota.writeBackpressure || 0} 次`));
  otaRows.push(
    kv(
      '上次结果帧 CRC',
      ota.resultCRC != null ? `${hex(ota.resultCRC, 8)}（仅记录）` : '未回报',
      { mono: ota.resultCRC != null },
    ),
  );
  otaRows.push(kv('危险帧拦截', `${ota.dangerBlocked || 0} 次`));

  const body = [
    diagGroup('开关位', flagRows),
    diagGroup('诊断位', diagRows),
    diagGroup('计数器', counterRows),
    diagGroup('刷写健康', otaRows),
  ].join('');

  return card({ title: '盒子回报', badge: '已同步', body });
}

/** 扩展诊断：未接入字段默认折叠，避免干扰主诊断信息 */
function extendedDiagnostics(ctx) {
  const { h } = ctx;
  return `<details class="card disclosure" data-testid="diagnostics.extended">
    <summary class="disclosure__summary">扩展诊断</summary>
    <div class="card__body disclosure__body">
      <p class="muted">未接入的扩展字段</p>
      ${h.kv('D1 固件调试帧', '未接入')}
      ${h.kv('0x370 EPAS 数据', '未接入')}
    </div>
  </details>`;
}

/** 简洁模式行：仅 time + text；详细模式额外 level 与原始 frame（等宽） */
function logRows(entries, mode) {
  if (mode === 'detailed') {
    return entries.map((e) => ({
      time: e.time,
      text: [levelLabel(e.level), e.text, e.frame].filter((x) => x != null && x !== '').join('  '),
      mono: true,
    }));
  }
  return entries.map((e) => ({ time: e.time, text: e.text }));
}

/** 列表容器：为空时也要保留 data-testid="log.latest"，内部渲染 empty('暂无日志')；用 polite 播报新日志 */
function logList(rows, isEmpty) {
  if (isEmpty) {
    return `<div class="list" data-testid="log.latest" aria-live="polite">${empty('暂无日志')}</div>`;
  }
  return list(rows, 'log.latest').replace(
    'data-testid="log.latest"',
    'data-testid="log.latest" aria-live="polite"',
  );
}

function logBody(ctx) {
  const logs = ctx.state.logs;
  const entries = logs.entries || [];
  const mode = logs.mode || 'summary';

  if (logs.detailOpen) {
    const latest = entries.length ? entries[entries.length - 1] : null;
    const previewText = latest
      ? latest.text
      : '连接盒子后，这里会记录连接、操作结果和异常。';
    const detailRows = entries.map((e) => ({
      time: e.time,
      text: [levelLabel(e.level), e.text, e.frame]
        .filter((x) => x != null && x !== '')
        .join('  '),
      mono: true,
    }));
    return (
      `<div class="btn-row">${btn({
        label: '返回',
        kind: 'secondary',
        testid: 'log.detail.back',
      })}</div>` +
      `<div class="note" data-testid="log.preview.message">${esc(previewText)}</div>` +
      `<div class="log-scroll">${logList(detailRows, entries.length === 0)}</div>`
    );
  }

  return (
    btn({ label: '展开详情', kind: 'secondary', testid: 'log.disclosure' }) +
    `<div class="log-scroll">${logList(logRows(entries, mode), entries.length === 0)}</div>`
  );
}

function logPanel(ctx) {
  const logs = ctx.state.logs;
  const mode = logs.mode === 'detailed' ? 'detailed' : 'summary';
  const follow = !!logs.follow;
  const copied = !!logs.hasCopied;

  const modeBtn = (value, label) =>
    btn({
      label,
      kind: mode === value ? 'primary' : 'ghost',
      extra: `data-mode="${value}" aria-pressed="${mode === value ? 'true' : 'false'}"`,
    });

  const actions = `<div class="btn-row" data-testid="log.actions">${btn({
    label: '导出',
    kind: 'secondary',
    testid: 'log.export',
  })}${btn({
    label: copied ? '已复制' : '复制',
    kind: 'secondary',
    testid: 'log.copy',
  })}</div>`;

  const head =
    `<div class="log-head" data-testid="log.panel.header">` +
    `<h2 class="card__title">运行日志</h2>` +
    `<div class="log-controls">` +
    `<div class="log-mode" data-testid="log.mode">${modeBtn('summary', '简洁')}${modeBtn(
      'detailed',
      '详细',
    )}</div>` +
    btn({
      label: '跟随',
      kind: follow ? 'primary' : 'ghost',
      testid: 'log.follow',
      extra: `role="switch" aria-checked="${follow ? 'true' : 'false'}" aria-label="跟随"`,
    }) +
    `</div></div>`;

  return `<section class="card" data-testid="log.panel">${head}<div class="card__body">${logBody(
    ctx,
  )}${actions}</div></section>`;
}

export function render(ctx) {
  return (
    `<div class="panel" data-testid="diagnostics.list">` +
    diagnosticsCard(ctx) +
    extendedDiagnostics(ctx) +
    logPanel(ctx) +
    `<span class="sr-only" data-testid="uiTest.dynamicTypeSize"></span>` +
    `</div>`
  );
}

export function bind(root, ctx) {
  if (!root) return;

  // 模式切换：容器 log.mode 内每个 [data-mode]
  root.querySelectorAll('[data-testid="log.mode"] [data-mode]').forEach((el) => {
    el.onclick = () => ctx.act.setLogMode(el.dataset.mode);
  });

  // 跟随开关：基于渲染出的 aria-checked 取反，不依赖可能过期的快照
  const follow = root.querySelector('[data-testid="log.follow"]');
  if (follow) {
    follow.onclick = () => {
      const cur = follow.getAttribute('aria-checked') === 'true';
      ctx.act.setFollow(!cur);
    };
  }

  const exportBtn = root.querySelector('[data-testid="log.export"]');
  if (exportBtn) exportBtn.onclick = () => ctx.act.openShare();

  const copyBtn = root.querySelector('[data-testid="log.copy"]');
  if (copyBtn) copyBtn.onclick = () => ctx.act.copyLog();

  const disclosure = root.querySelector('[data-testid="log.disclosure"]');
  if (disclosure) disclosure.onclick = () => ctx.act.logDetail(true);

  const back = root.querySelector('[data-testid="log.detail.back"]');
  if (back) back.onclick = () => ctx.act.logDetail(false);
}
