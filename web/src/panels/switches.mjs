// web/src/panels/switches.mjs —— 「辅助功能开关」面板。
// 移植自 XiaoteBox/UI/ContentView+Switches.swift：
//   头卡（读取 / 全部关闭）→ 基础开关卡（两套固件通用）→ 高级功能卡（自动识别/手动选择方案）。
// 数据一律来自 ctx.state；写操作只经 ctx.act。

import {
  SWITCH_PROFILES,
  profileTitle,
  EXT_FLAG,
  LOCAL_FLAG_MAP,
  localSupportsExt,
} from '../data.mjs';
import {
  currentProfile,
  isSwitchRecognized,
  isSwitchOnState,
  isLocalSwitchUnsupported,
  recognizedSwitchMask,
} from '../state.mjs';

export const id = 'switches';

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

const OTA_BUSY_STATES = ['entering', 'flashing', 'verifying', 'rebooting'];

function otaBusy(state) {
  return !!(state && state.ota && OTA_BUSY_STATES.includes(state.ota.state));
}

function switchBusy(state) {
  const sw = (state && state.switches) || {};
  return otaBusy(state) || !!sw.isReading || !!sw.pendingSwitch || !!sw.allOffBusy;
}

function isReady(state) {
  return state.connection.status === 'ready';
}

function profileOf(state) {
  return currentProfile(state);
}

function reservedLabel(state) {
  const reserved = state.switches && state.switches.status && state.switches.status.reserved;
  const value = reserved != null ? reserved : 0;
  return `0x${Number(value).toString(16).padStart(2, '0').toUpperCase()}`;
}

function switchItemForProfile(item, profile) {
  if (profile === 'localClone' && item.localCloneDescription) {
    return { ...item, description: item.localCloneDescription };
  }
  return item;
}

/** 前置依赖：GOG / GOG_GATE 需要红绿灯自动启停（TLSSC_3FD）已开 */
function gateClosed(state, itemId, flag) {
  if (itemId !== 'GOG' && itemId !== 'GOG_GATE') return false;
  return !(state.switches.intentFlags & (flag.TLSSC_3FD || 0));
}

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

/** 单行开关的行内写入反馈（进行中 / 成功 / 失败），只挂在对应的开关行旁 */
function switchRowFeedback(ctx, item) {
  const h = ctx.h;
  const sw = ctx.state.switches;
  const id = item.id;
  const base = `data-feedback-id="${h.esc(id)}"`;
  if (sw.pendingSwitch === id) {
    return h.status({
      kind: 'accent',
      text: '正在写入…',
      testid: 'switch-feedback',
      extra: `${base} role="status" aria-live="polite"`,
    });
  }
  const kind = sw.feedback && sw.feedback[id];
  if (kind === 'ok') {
    const text = (sw.feedbackText && sw.feedbackText[id]) || '已写入并回读确认';
    return h.status({
      kind: 'ok',
      text,
      testid: 'switch-feedback',
      extra: `${base} role="status" aria-live="polite"`,
    });
  }
  if (kind === 'failed' || kind === 'mismatch') {
    const text = (sw.feedbackText && sw.feedbackText[id]) || '写入失败';
    return h.status({
      kind: 'err',
      text,
      testid: 'switch-feedback',
      extra: `${base} role="alert" aria-live="assertive"`,
    });
  }
  return '';
}

/** 单行开关（含实验性徽章、说明、内联提示与能力提示） */
function switchRowHtml(ctx, item, ready) {
  const h = ctx.h;
  const state = ctx.state;
  const sw = state.switches;
  const profile = profileOf(state);
  const effective = switchItemForProfile(item, profile);
  const pending = sw.pendingSwitch === item.id;
  // 写入进行中先按目标状态乐观显示，写成功/失败后回到实际状态
  const checked = pending ? !!sw.pendingOn : isSwitchOnState(state, item.id);
  const recognized = isSwitchRecognized(state, item.id);
  const disabled =
    !ready ||
    switchBusy(state) ||
    !recognized ||
    pending ||
    gateClosed(state, item.id, ctx.flag);
  const badge = item.experimental
    ? `<div class="btn-row"><span class="badge">实验性</span></div>`
    : '';
  const row = h.switchRow({
    item: effective,
    checked,
    disabled,
    busy: pending,
    testid: `feature-switch-${item.id}`,
  });
  const feedback = switchRowFeedback(ctx, item);
  const confirm = state.ui.switchConfirm && state.ui.switchConfirm.id === item.id
    ? switchConfirmCard(ctx, ready && recognizedSwitchMask(state) !== 0 && !switchBusy(state), state.ui.switchConfirm)
    : '';
  const tips = [];
  if (item.inlineTip) tips.push(`<p class="muted">${h.esc(item.inlineTip)}</p>`);
  if (profile === 'localClone' && isLocalSwitchUnsupported(state, item.id)) {
    tips.push(h.note('需内测固件', 'warn'));
  }
  return `${badge}${row}${feedback}${confirm}${tips.join('')}`;
}

function busyNotes(ctx) {
  const h = ctx.h;
  const sw = ctx.state.switches;
  const out = [];
  if (sw.isReading) out.push(h.note(sw.readStage || '正在读取开关状态'));
  if (sw.allOffBusy) out.push(h.note('正在关闭全部开关…'));
  // 单开关写入的进行中 / 成功 / 失败反馈已挂在对应行旁，这里只保留全局反馈
  if (sw.lastFeedback && sw.lastFeedback.text && !sw.lastFeedback.switchId) {
    const kind = sw.lastFeedback.kind === 'err' ? 'err' : sw.lastFeedback.kind === 'ok' ? 'ok' : '';
    out.push(h.note(sw.lastFeedback.text, kind, 'switch-feedback'));
  }
  return out.join('');
}

function profileSwitcher(ctx) {
  const h = ctx.h;
  const state = ctx.state;
  const sw = state.switches;
  const profile = profileOf(state);
  const mode = sw.profileMode || 'auto';
  const busy = switchBusy(state);
  const disabled = state.connection.status === 'ready' && busy;
  const autoActive = mode === 'auto';
  const buttons = [
    h.btn({
      label: '自动',
      kind: autoActive ? 'primary' : 'secondary',
      testid: 'switch-profile-auto',
      action: 'set-profile',
      disabled,
      extra: `data-profile="auto" aria-pressed="${autoActive ? 'true' : 'false'}"`,
    }),
    ...SWITCH_PROFILES.map((p) => {
      const active = mode === 'manual' && sw.manualProfile === p.id;
      return h.btn({
        label: p.title,
        kind: active ? 'primary' : 'secondary',
        testid: `switch-profile-${p.id}`,
        action: 'set-profile',
        disabled,
        extra: `data-profile="${p.id}" aria-pressed="${active ? 'true' : 'false'}"`,
      });
    }),
  ].join('');
  let hint;
  if (state.connection.status !== 'ready') {
    hint = '连接并读取后自动识别固件类型；基础五项通用，此处仅切换高级功能。';
  } else if (mode === 'manual') {
    hint = `手动选择：${profileTitle(profile)}（仅影响高级功能；基础五项通用）。`;
  } else if (profile === 'localClone') {
    hint = `已自动识别：标准固件（reserved=${reservedLabel(state)}）。基础五项通用，此处仅切换高级功能。`;
  } else if (profile === 'standard') {
    hint = `已自动识别：V3固件（reserved=${reservedLabel(state)}）。基础五项通用，此处仅切换高级功能。`;
  } else {
    hint = `无法自动识别固件类型（reserved=${reservedLabel(state)}）。为安全起见仅显示基础五项；请手动选择高级功能方案。`;
  }
  return `<div class="stack"><div class="btn-row" role="group" aria-label="高级功能方案">${buttons}</div><p class="muted" data-testid="switch-profile-hint">${h.esc(
    hint,
  )}</p></div>`;
}

function allOffConfirmMessage(profile) {
  if (profile === 'localClone') {
    return '将写入已识别的功能开关并逐项回读确认；绿灯续行、高速自动暂停与转向灯拨杆类型保持原状态。结果以盒子回读为准。';
  }
  if (profile === 'standard') {
    return '将写入已识别的功能开关并逐项回读确认；绿灯续行与高速自动暂停保持原状态。结果以盒子回读为准。';
  }
  return '将关闭已识别的基础功能开关并逐项回读确认；未识别的高级功能位保持原状态。结果以盒子回读为准。';
}

function switchConfirmCard(ctx, canBulk, pending) {
  const h = ctx.h;
  if (!pending) return '';
  return h.card({
    title: pending.title || '确认开启该开关？',
    testid: 'switch-confirm-card',
    body: `<p class="muted">${h.esc(pending.message || '')}</p>
      <div class="btn-row">${h.btn({
        label: '确认开启',
        kind: 'danger',
        testid: 'switch-confirm-ok',
        action: 'switch-confirm-ok',
        disabled: !canBulk,
      })}${h.btn({
        label: '取消',
        testid: 'switch-confirm-cancel',
        action: 'switch-confirm-cancel',
      })}</div>`,
  });
}

function headerCard(ctx, ready) {
  const h = ctx.h;
  const state = ctx.state;
  const sw = state.switches;
  const profile = profileOf(state);
  const badge = stateBadge(h, state);
  const busy = switchBusy(state);
  const canBulk = ready && recognizedSwitchMask(state) !== 0 && !busy;

  const meta = ready
    ? `<div class="grid">${h.kv('通道', CHANNEL_LABELS[sw.channel] || '未知')}${h.kv(
        '高级方案',
        profile === 'unknown' ? '未识别' : profileTitle(profile),
      )}</div>`
    : '';

  const allOffConfirm = state.ui.allOffConfirm
    ? h.card({
        title: '确认关闭全部功能开关？',
        testid: 'switch-all-off-confirm-card',
        body: `<p class="muted">${h.esc(allOffConfirmMessage(profile))}</p>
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
  ].join('');

  return h.card({ title: '辅助功能开关', testid: 'switches.header-card', body });
}

function groupCard(ctx, group, ready) {
  const rows = [switchRowHtml(ctx, group.main, ready)];
  if (group.additions && group.additions.length) {
    rows.push(...group.additions.map((item) => switchRowHtml(ctx, item, ready)));
    rows.push(`<p class="muted">附加设置分别保存，切换时仅修改当前项。</p>`);
  }
  return ctx.h.card({
    title: GROUP_TITLES[group.id] || group.id,
    testid: `switch-card-${group.id}`,
    body: rows.join(''),
  });
}

function extraCard(ctx, ready) {
  const h = ctx.h;
  const profile = profileOf(ctx.state);
  const rows = [];
  let title = '高级功能（未识别固件类型）';
  if (profile === 'localClone') {
    title = '标准固件高级功能';
    const groups = ctx.localSwitchGroups || [];
    for (const g of groups) {
      rows.push(switchRowHtml(ctx, g.main, ready));
      for (const item of g.additions || []) rows.push(switchRowHtml(ctx, item, ready));
    }
  } else if (profile === 'standard') {
    title = 'V3固件高级功能';
    const items = ctx.additionalSwitches || [];
    for (const item of items) rows.push(switchRowHtml(ctx, item, ready));
  } else {
    rows.push(
      h.note(
        '未识别固件类型：为安全起见暂不显示高级开关。请在上方手动选择「标准固件」或「V3固件」；基础五项始终可用。',
        'warn',
      ),
    );
  }
  return h.card({
    title,
    testid: 'switch-card-extra',
    body: profileSwitcher(ctx) + rows.join(''),
  });
}

export function render(ctx) {
  const h = ctx.h;
  const ready = isReady(ctx.state);
  const profile = profileOf(ctx.state);
  const parts = [];

  parts.push(`<div class="panel" data-testid="switches.content">`);
  if (!ready) parts.push(h.note('请先在「连接」里连上盒子', 'warn'));
  parts.push(headerCard(ctx, ready));
  parts.push(`<p class="muted" data-testid="switch-basic-note">基础五项为两种固件通用，不随高级功能方案切换。</p>`);
  parts.push(...ctx.switchGroups.map((g) => groupCard(ctx, g, ready)));
  parts.push(extraCard(ctx, ready));
  parts.push(
    `<p class="muted">${
      profile === 'localClone'
        ? '标准固件高级开关是否生效，取决于当前盒子固件报告的能力与车辆条件；全部关闭会保留绿灯续行、高速自动暂停与转向灯拨杆类型。'
        : profile === 'standard'
          ? 'V3固件高级功能是否实际生效，取决于当前固件和车辆条件。状态已保存不代表已完成实车验证。'
          : '固件类型未识别时仅开放基础五项；高级功能需手动选择方案后才会显示和写入。'
    }</p>`,
    `</div>`,
  );
  return parts.join('\n');
}

export function bind(root, ctx) {
  if (!root || !root.querySelectorAll) return;
  const act = ctx.act || {};
  // 用 onclick 属性赋值而不是 addEventListener：DOM morph 后每次渲染都会重新 bind，不能叠加监听
  const onAction = (action, fn) => {
    for (const el of root.querySelectorAll(`[data-action="${action}"]`)) {
      el.onclick = () => {
        if (el.disabled) return;
        fn(el);
      };
    }
  };

  for (const el of root.querySelectorAll('[data-switch-id]')) {
    el.onclick = () => {
      if (el.disabled) return;
      if (typeof act.toggleSwitch !== 'function') return;
      const next = el.getAttribute('aria-checked') !== 'true';
      act.toggleSwitch(el.dataset.switchId, next);
    };
  }

  onAction('set-profile', (el) => act.setSwitchProfile && act.setSwitchProfile(el.dataset.profile));
  onAction('refresh', () => act.refreshSwitches && act.refreshSwitches());
  onAction('all-off-request', () => act.requestAllOff && act.requestAllOff());
  onAction('all-off-confirm', () => act.allOff && act.allOff());
  onAction('all-off-cancel', () => act.cancelAllOff && act.cancelAllOff());
  onAction('switch-confirm-ok', () => act.confirmToggleSwitch && act.confirmToggleSwitch());
  onAction('switch-confirm-cancel', () => act.cancelToggleSwitch && act.cancelToggleSwitch());
}
