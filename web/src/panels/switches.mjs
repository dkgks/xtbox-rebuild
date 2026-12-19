// web/src/panels/switches.mjs —— 「辅助功能开关」面板。
// 移植自 XiaoteBox/UI/ContentView+Switches.swift：
//   状态徽章 → 头卡（读取当前开关 / 全部关闭 / V3 固件确认）→ 按组开关卡 → 新增功能卡。
// 数据一律来自 ctx.state；写操作只经 ctx.act。

export const id = 'switches';

/** 组卡片标题：Swift 里分组只有 id，这里给中文组名，避免与 main 的 label 重复 */
const GROUP_TITLES = {
  AP_293: '转向灯变道',
  TLSSC_3FD: '红绿灯与高速',
  DND: '辅助提醒处理',
};

const CHANNEL_LABELS = {
  v5: 'v5 通道',
  covert: '隐藏通道',
  legacy: '旧版通道',
};

const SUPPORT_LABELS = {
  unknown: '未确认',
  v3: '专属固件（V3）',
  full: '通用固件',
};

const OTA_BUSY_STATES = ['entering', 'flashing', 'verifying', 'rebooting'];

function otaBusy(state) {
  return !!(state && state.ota && OTA_BUSY_STATES.includes(state.ota.state));
}

function switchBusy(state) {
  const sw = (state && state.switches) || {};
  return otaBusy(state) || !!sw.isReading || !!sw.pendingSwitch || !!sw.allOffBusy;
}

/** 连接完成才允许读写 */
function isReady(state) {
  return state.connection.status === 'ready';
}

/** 已识别的功能位：基础五项；EAP / 召唤必须由用户确认专属固件后才开放 */
function recognizedMask(state, flag) {
  const sw = state.switches || {};
  if (!isReady(state) || !sw.status) return 0;
  if (!['v5', 'covert', 'legacy'].includes(sw.channel)) return 0;
  const basic =
    (flag.AP_293 || 0) |
    (flag.TLSSC_3FD || 0) |
    (flag.DND || 0) |
    (flag.GOG || 0) |
    (flag.GOG_GATE || 0);
  const v3 = sw.support === 'v3' ? (flag.EAP || 0) | (flag.SUMMON || 0) : 0;
  return basic | v3;
}

function isRecognized(state, id, flag) {
  const bit = flag[id] || 0;
  return !!bit && (recognizedMask(state, flag) & bit) === bit;
}

/** 反向位：GOG 的位为 0 表示「开」；其余位为 1 表示「开」 */
function switchChecked(itemId, intentFlags, flag) {
  const bit = flag[itemId] || 0;
  if (itemId === 'GOG') return !(intentFlags & bit);
  return !!(intentFlags & bit);
}

/** 前置依赖：GOG / GOG_GATE 需要红绿灯自动启停（TLSSC_3FD）已开 */
function gateClosed(itemId, intentFlags, flag) {
  if (itemId !== 'GOG' && itemId !== 'GOG_GATE') return false;
  return !(intentFlags & (flag.TLSSC_3FD || 0));
}

/** 状态徽章：未连接 → 读取中 → 通道 */
function stateBadge(h, state) {
  const sw = state.switches;
  let kind = 'dim';
  let text = '未连接';
  if (!isReady(state)) {
    kind = 'dim';
    text = '未连接';
  } else if (sw.isReading) {
    kind = 'accent';
    text = sw.readStage || '正在读取';
  } else if (!sw.channel || sw.channel === 'none') {
    kind = 'warn';
    text = '未读到开关状态';
  } else {
    kind = 'accent';
    text = CHANNEL_LABELS[sw.channel] || '已读到开关状态';
  }
  return h.status({ kind, text, testid: 'switch-state-badge' });
}

/** 单行开关（含实验性徽章、专属固件提示） */
function switchRowHtml(ctx, item, ready) {
  const h = ctx.h;
  const state = ctx.state;
  const sw = state.switches;
  const checked = switchChecked(item.id, sw.intentFlags, ctx.flag);
  const recognized = isRecognized(state, item.id, ctx.flag);
  const disabled =
    !ready ||
    switchBusy(state) ||
    !recognized ||
    sw.pendingSwitch === item.id ||
    gateClosed(item.id, sw.intentFlags, ctx.flag);
  const badge = item.experimental
    ? `<div class="btn-row"><span class="badge">实验性</span></div>`
    : '';
  const row = h.switchRow({ item, checked, disabled, testid: `feature-switch-${item.id}` });
  let fw = '';
  if (item.specialFirmware) {
    fw = h.note(
      sw.support === 'v3'
        ? '需专属固件（已确认 V3 能力）'
        : '需专属固件：请先确认专属固件',
      'warn',
    );
  }
  return `${badge}${row}${fw}`;
}

/** 头卡里的轻提示（读取中 / 写入中 / 全部关闭中 / 最近一次操作反馈） */
function busyNotes(ctx) {
  const h = ctx.h;
  const sw = ctx.state.switches;
  const out = [];
  if (sw.isReading) out.push(h.note(sw.readStage || '正在读取开关状态'));
  if (sw.allOffBusy) out.push(h.note('正在关闭全部开关…'));
  if (sw.pendingSwitch) {
    const all = typeof ctx.allSwitches === 'function' ? ctx.allSwitches() : [];
    const item = all.find((x) => x.id === sw.pendingSwitch);
    out.push(h.note(`正在写入：${item ? item.label : sw.pendingSwitch}…`));
  }
  if (sw.lastFeedback && sw.lastFeedback.text) {
    const kind = sw.lastFeedback.kind === 'err' ? 'err' : sw.lastFeedback.kind === 'ok' ? 'ok' : '';
    out.push(h.note(sw.lastFeedback.text, kind, 'switch-feedback'));
  }
  return out.join('');
}

/** V3 专属固件确认区：support = v3 → 清除确认；support = unknown → 请求确认 + 内联确认卡 */
function v3Controls(ctx, ready) {
  const h = ctx.h;
  const sw = ctx.state.switches;
  const busy = switchBusy(ctx.state);
  const out = [];

  if (sw.support === 'v3') {
    out.push(
      `<div class="btn-row">${h.btn({
        label: '清除固件确认',
        testid: 'switch-v3-reset',
        action: 'v3-reset',
        disabled: !ready || busy,
      })}</div>`,
    );
    out.push(`<p class="muted">本次连接的专属固件类型已由你确认。</p>`);
    return `<div class="stack">${out.join('')}</div>`;
  }

  if (sw.support !== 'unknown') return '';

  out.push(
    `<div class="btn-row">${h.btn({
      label: '确认专属固件',
      testid: 'switch-v3-entry',
      action: 'v3-request',
      disabled: !ready || busy,
    })}</div>`,
  );
  out.push(
    `<p class="muted">EAP 与召唤需先确认盒子实际安装了专属固件；选择待刷文件不会确认设备能力。</p>`,
  );

  const confirmCard = h.card({
    title: '确认专属固件',
    testid: 'switch-v3-confirm-card',
    body: `<p class="muted">仅当盒子实际安装的是支持 EAP 与召唤的专属固件时才确认；确认后本次连接内按位点亮对应项。</p>
      <div class="btn-row">${h.btn({
        label: '确认该固件支持 V3 能力',
        kind: 'primary',
        testid: 'switch-v3-confirm',
        action: 'v3-confirm',
        disabled: !ready || busy,
      })}${h.btn({
        label: '取消',
        testid: 'switch-v3-cancel',
        action: 'v3-cancel',
      })}</div>`,
  });
  // hidden 只在无 class 的普通 div 上可靠（.card / .stack 的 display 会覆盖 UA 规则）
  out.push(
    `<div data-role="v3-confirm-area"${ctx.state.ui.v3Confirm ? '' : ' hidden'}>${confirmCard}</div>`,
  );

  return `<div class="stack">${out.join('')}</div>`;
}

/** 头卡：标题 + 状态徽章 + 说明 + 读取 / 全部关闭 + V3 区 */
function headerCard(ctx, ready) {
  const h = ctx.h;
  const state = ctx.state;
  const sw = state.switches;
  const badge = stateBadge(h, state);
  const busy = switchBusy(state);
  const canBulk = ready && recognizedMask(state, ctx.flag) !== 0 && !busy;

  const meta = ready
    ? `<div class="grid">${h.kv('通道', CHANNEL_LABELS[sw.channel] || '未知')}${h.kv(
        '固件能力',
        SUPPORT_LABELS[sw.support] || '未确认',
      )}</div>`
    : '';

  const allOffConfirm = state.ui.allOffConfirm
    ? h.card({
        title: '确认关闭全部功能开关？',
        testid: 'switch-all-off-confirm-card',
        body: `<p class="muted">将写入已识别的功能开关并逐项回读确认；绿灯续行与高速自动暂停保持原状态。结果以盒子回读为准。</p>
          <div class="btn-row">${h.btn({
            label: '全部关闭',
            kind: 'danger',
            testid: 'switch-all-off-confirm',
            action: 'all-off-confirm',
            disabled: !canBulk,
          })}${h.btn({
            label: '取消',
            testid: 'switch-all-off-cancel',
            action: 'all-off-cancel',
          })}</div>`,
      })
    : '';

  const body = [
    `<div class="btn-row">${badge}</div>`,
    meta,
    `<p class="muted">小特盒子原有功能不受影响；不同车型及车机软件版本可能存在差异，不保证所有车辆的功能均可用。</p>`,
    `<div class="btn-row">${h.btn({
      label: sw.isReading ? '正在读取…' : '读取当前开关',
      kind: 'primary',
      testid: 'switch-state-refresh',
      action: 'refresh',
      disabled: !ready || busy,
    })}${h.btn({
      label: sw.allOffBusy ? '正在关闭…' : '全部关闭',
      kind: 'danger',
      testid: 'switch-all-off',
      action: 'all-off-request',
      disabled: !canBulk,
    })}</div>`,
    `<p class="muted">读取状态后再调整开关；写入结果以小特盒子回读为准。</p>`,
    busyNotes(ctx),
    allOffConfirm,
    v3Controls(ctx, ready),
  ].join('');

  return h.card({ title: '辅助功能开关', testid: 'switches.header-card', body });
}

/** 一组开关一张卡：main + additions 各自独立成条目 */
function groupCard(ctx, group, ready) {
  const rows = [switchRowHtml(ctx, group.main, ready)];
  if (group.additions.length) {
    rows.push(...group.additions.map((item) => switchRowHtml(ctx, item, ready)));
    rows.push(`<p class="muted">附加设置分别保存，切换时仅修改当前项。</p>`);
  }
  return ctx.h.card({
    title: GROUP_TITLES[group.id] || group.id,
    testid: `switch-card-${group.id}`,
    body: rows.join(''),
  });
}

/** 新增功能卡：EAP / 召唤（需专属固件） */
function extraCard(ctx, ready) {
  const rows = ctx.additionalSwitches.map((item) => switchRowHtml(ctx, item, ready));
  return ctx.h.card({ title: '新增功能', testid: 'switch-card-extra', body: rows.join('') });
}

export function render(ctx) {
  const h = ctx.h;
  const ready = isReady(ctx.state);
  const parts = [];

  parts.push(`<div class="panel" data-testid="switches.content">`);
  if (!ready) parts.push(h.note('请先在「连接」里连上盒子', 'warn'));
  parts.push(headerCard(ctx, ready));
  parts.push(...ctx.switchGroups.map((g) => groupCard(ctx, g, ready)));
  parts.push(extraCard(ctx, ready));
  parts.push(
    `<p class="muted">功能是否实际生效，取决于当前固件和车辆条件。状态已保存不代表已完成实车验证。</p>`,
    `</div>`,
  );
  return parts.join('\n');
}

export function bind(root, ctx) {
  const act = ctx.act || {};
  const onAction = (action, fn) => {
    if (!root || !root.querySelectorAll) return;
    for (const el of root.querySelectorAll(`[data-action="${action}"]`)) {
      el.addEventListener('click', () => {
        if (el.disabled) return;
        fn();
      });
    }
  };

  // 开关行：读 aria-checked 取反后交给 store
  for (const el of root.querySelectorAll('[data-switch-id]')) {
    el.addEventListener('click', () => {
      if (el.disabled) return;
      if (typeof act.toggleSwitch !== 'function') return;
      const next = el.getAttribute('aria-checked') !== 'true';
      act.toggleSwitch(el.dataset.switchId, next);
    });
  }

  onAction('refresh', () => act.refreshSwitches && act.refreshSwitches());
  onAction('all-off-request', () => act.requestAllOff && act.requestAllOff());
  onAction('all-off-confirm', () => act.allOff && act.allOff());
  onAction('all-off-cancel', () => act.cancelAllOff && act.cancelAllOff());
  onAction('v3-request', () => act.requestV3 && act.requestV3());
  onAction('v3-confirm', () => act.confirmV3 && act.confirmV3(true));
  onAction('v3-cancel', () => act.confirmV3 && act.confirmV3(false));
  onAction('v3-reset', () => act.clearV3 && act.clearV3());
}
