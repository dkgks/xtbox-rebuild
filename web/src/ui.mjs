// web/src/ui.mjs —— 共享渲染助手。所有面板只能通过这里产 HTML，保证样式与标识一致。
// 纯字符串拼接，无框架；所有外部文本都过 esc()。

export function esc(s) {
  return String(s == null ? '' : s)
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&#39;');
}

/** 卡片：等价于 SwiftUI 的 Card(title:badge:content:) */
export function card({ title, badge, body, testid, cls = '' }) {
  const head = title
    ? `<div class="card__head"><h2 class="card__title">${esc(title)}</h2>${
        badge ? `<span class="card__badge">${esc(badge)}</span>` : ''
      }</div>`
    : '';
  return `<section class="card ${cls}"${testid ? ` data-testid="${esc(testid)}"` : ''}>${head}<div class="card__body">${body}</div></section>`;
}

/**
 * 按钮。action 会写成 data-action，由面板的 bind() 接管；也可用 data-* 传参。
 * kind: primary | secondary | danger | ghost
 */
export function btn({ label, kind = 'secondary', testid, action, disabled, extra = '', ariaLabel }) {
  return `<button type="button" class="btn btn--${kind}"${
    testid ? ` data-testid="${esc(testid)}"` : ''
  }${action ? ` data-action="${esc(action)}"` : ''}${disabled ? ' disabled' : ''}${
    ariaLabel ? ` aria-label="${esc(ariaLabel)}"` : ''
  }${extra ? ' ' + extra : ''}>${esc(label)}</button>`;
}

/** 状态标签。kind: ok | warn | err | dim | accent */
export function status({ kind = 'dim', text, testid, extra = '' }) {
  return `<span class="status status--${kind}"${testid ? ` data-testid="${esc(testid)}"` : ''}${
    extra ? ' ' + extra : ''
  }>${esc(text)}</span>`;
}

/** 键值行 */
export function kv(k, v, { testid, mono = false } = {}) {
  return `<div class="kv"${testid ? ` data-testid="${esc(testid)}"` : ''}><span class="kv__k">${esc(
    k,
  )}</span><span class="kv__v${mono ? ' mono' : ''}">${esc(v)}</span></div>`;
}

/** 开关行（含可访问的 switch 语义）；busy 时附加 aria-busy */
export function switchRow({ item, checked, disabled, testid, busy = false }) {
  const tid = testid || `feature-switch-${item.id}`;
  const value =
    item.offLabel && item.onLabel
      ? `<span class="switch-row__desc">当前：${esc(checked ? item.onLabel : item.offLabel)}</span>`
      : '';
  return `<div class="switch-row">
    <div class="switch-row__text" data-switch-id="${esc(item.id)}" data-switch-next="${
      checked ? 'false' : 'true'
    }"${disabled ? ' data-switch-disabled="true"' : ''}>
      <span class="switch-row__label">${esc(item.label)}</span>
      <span class="switch-row__desc">${esc(item.description)}</span>
      ${value}
    </div>
    <button type="button" class="switch-row__toggle" role="switch" aria-checked="${
      checked ? 'true' : 'false'
    }" aria-label="${esc(item.label)}" data-testid="${esc(tid)}" data-switch-id="${esc(item.id)}"${
    busy ? ' aria-busy="true"' : ''
  }${disabled ? ' disabled' : ''}></button>
  </div>`;
}

/** 进度条 */
export function progress({ value, label, testid }) {
  const pct = Math.max(0, Math.min(100, Math.round(value * 100)));
  return `<div class="progress"${testid ? ` data-testid="${esc(testid)}"` : ''}>
    <div class="progress__track"><div class="progress__bar" style="--progress:${pct / 100}"></div></div>
    <div class="progress__label"><span>${esc(label || '')}</span><span>${pct}%</span></div>
  </div>`;
}

/** 提示块。kind: '' | warn | err | ok */
export function note(text, kind = '', testid) {
  return `<div class="note${kind ? ' note--' + kind : ''}"${
    testid ? ` data-testid="${esc(testid)}"` : ''
  }>${esc(text)}</div>`;
}

/** 日志/诊断列表 */
export function list(rows, testid) {
  const body = rows
    .map(
      (r) => `<div class="list__row">
        ${r.time ? `<span class="list__time">${esc(r.time)}</span>` : ''}
        <span class="list__text${r.mono ? ' mono' : ''}">${esc(r.text)}</span>
      </div>`,
    )
    .join('');
  return `<div class="list"${testid ? ` data-testid="${esc(testid)}"` : ''}>${
    body || '<div class="muted">暂无记录</div>'
  }</div>`;
}

/** 文本输入 */
export function field({ label, name, value = '', placeholder = '', type = 'text', testid, min, max }) {
  return `<label class="field">
    <span class="field__label">${esc(label)}</span>
    <input class="input" type="${esc(type)}" name="${esc(name)}"${
    testid ? ` data-testid="${esc(testid)}"` : ''
  } value="${esc(value)}" placeholder="${esc(placeholder)}"${
    min != null ? ` min="${min}"` : ''
  }${max != null ? ` max="${max}"` : ''}>
  </label>`;
}

/** 勾选框（同意条款等） */
export function check({ label, name, checked, testid, disabled }) {
  return `<label class="check">
    <input type="checkbox" name="${esc(name)}"${checked ? ' checked' : ''}${
    testid ? ` data-testid="${esc(testid)}"` : ''
  }${disabled ? ' disabled' : ''}>
    <span class="check__text">${esc(label)}</span>
  </label>`;
}

/** 空态 */
export function empty(text) {
  return `<div class="muted">${esc(text)}</div>`;
}

/** 导出 / 复制日志用的纯文本：时间、文案、原始帧以制表符分隔 */
export function formatLogText(entries) {
  return (entries || [])
    .map((e) => {
      const time = e && e.time ? e.time : '';
      const text = e && e.text ? e.text : '';
      const frame = e && e.frame ? `\t${e.frame}` : '';
      return `${time}\t${text}${frame}`;
    })
    .join('\n');
}
