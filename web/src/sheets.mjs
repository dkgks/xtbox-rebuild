// web/src/sheets.mjs —— 五个弹层（选择固件 / 预检与固件说明 / 刷写参数 / 导入固件 / 导出日志）
// 结构照 XiaoteBox/UI/ContentView+Sheets.swift 移植；HTML 只用 web/src/ui.mjs 的助手与 base.css 既有 class。

export const ROUTES = ['selection', 'preflight', 'options', 'file', 'share'];

const TITLES = {
  selection: '选择固件',
  preflight: '预检与固件说明',
  options: '刷写参数',
  file: '导入固件',
  share: '导出日志',
};

// 删除确认与删除结果属于弹层内的临时界面状态（不进 store，随弹层关闭清空）
let pendingDelete = null;
let deleteResult = '';

function resetTransient() {
  pendingDelete = null;
  deleteResult = '';
}

// ── 1. 选择固件 ────────────────────────────────────────────────────────
function selectionBody(ctx, h) {
  const f = ctx.state.firmware || {};
  const bundled = f.bundled || [];
  if (!f.bundledLoaded) {
    return { body: h.empty('固件清单未加载'), foot: '' };
  }
  if (!bundled.length) {
    return { body: h.empty('暂无内置固件'), foot: '' };
  }
  const selectedId = f.selected && f.selected.id;
  const rows = bundled
    .map((fw) => {
      const isSel = fw.id === selectedId;
      return `<div class="list__row" role="button" tabindex="0" data-testid="firmware.choice.${h.esc(
        fw.id,
      )}" data-action="select-firmware" data-id="${h.esc(fw.id)}" aria-pressed="${
        isSel ? 'true' : 'false'
      }">
        <span class="stack">
          <span class="list__text">${h.esc(fw.label)}</span>
          <span><span class="badge">${h.esc(fw.group)}</span> <span class="mono muted">${h.esc(
            fw.size,
          )} 字节 · CRC32 ${h.esc(fw.crcHex)}</span></span>
          ${isSel ? h.status({ kind: 'ok', text: '当前选择' }) : ''}
        </span>
      </div>`;
    })
    .join('');
  const footer = `<div class="muted">共 ${bundled.length} 个内置固件，结构预检通过 ${h.esc(
    f.bundledVerified || 0,
  )} 个。选择一项即可返回，之后仍需核对车辆适配。</div>`;
  return { body: `<div class="stack">${rows}</div>${footer}`, foot: '' };
}

// ── 2. 预检与固件说明 ──────────────────────────────────────────────────
function preflightBody(ctx, h) {
  const f = ctx.state.firmware || {};
  const fw = f.selected;
  if (!fw) {
    return { body: h.empty('请先选择固件'), foot: '' };
  }
  const kvRows = [
    h.kv('名称', fw.label),
    h.kv('分组', fw.group),
    h.kv('大小', `${fw.size} 字节`),
    h.kv('CRC32', fw.crcHex, { mono: true }),
    h.kv('完整性值', fw.md5t, { mono: true }),
    h.kv('版本', fw.version, { mono: true }),
    h.kv('SHA-256', fw.sha256, { mono: true }),
  ].join('');
  const noteHtml = fw.note ? h.note(fw.note) : '';
  const p = (f.preflight && f.preflight[fw.id]) || null;
  let preHtml;
  if (p) {
    const items = (p.items || [])
      .map(
        (it) => `<div class="stack">${h.kv(it.label, `期望 ${it.expect} · 实际 ${it.actual}`)}${h.status(
          { kind: it.ok ? 'ok' : 'err', text: it.ok ? '通过' : '不一致' },
        )}</div>`,
      )
      .join('');
    const notes = (p.notes || []).map((n) => `<div class="muted">${h.esc(n)}</div>`).join('');
    preHtml = `<div class="stack" data-testid="firmware.preflight.notes">${items}${notes}</div>`;
  } else {
    preHtml = `<div class="stack" data-testid="firmware.preflight.notes">${h.empty('尚未预检')}</div>`;
  }
  const body = `<div class="stack">${kvRows}</div>${noteHtml}${preHtml}`;
  const foot =
    h.btn({
      label: '开始预检',
      kind: 'primary',
      testid: 'firmware.preflight.run',
      action: 'run-preflight',
    }) + h.btn({ label: '关闭', kind: 'secondary', action: 'close' });
  return { body, foot };
}

// ── 3. 刷写参数 ────────────────────────────────────────────────────────
function optionsBody(ctx, h) {
  const f = ctx.state.firmware || {};
  const retries = h.field({
    label: '每包重试',
    name: 'flashRetries',
    value: f.flashRetries,
    type: 'number',
    testid: 'firmware.retries',
    min: 1,
    max: 20,
  });
  const gap = h.field({
    label: '包间延时',
    name: 'flashGapMs',
    value: f.flashGapMs,
    type: 'number',
    testid: 'firmware.gap',
    min: 0,
    max: 100,
  });
  const body = `<div class="stack">
    ${retries}
    <div class="muted">单包失败后重发次数，默认 8</div>
    ${gap}
    <div class="muted">安卓丢包时可设 10–20 毫秒，默认 0</div>
  </div>`;
  return { body, foot: '' };
}

// ── 4. 导入固件 ────────────────────────────────────────────────────────
function fileBody(ctx, h) {
  const f = ctx.state.firmware || {};
  const local = f.local || [];
  const input = `<label class="field">
    <span class="field__label">选择本地固件文件（.bin）</span>
    <input class="input" type="file" accept=".bin" data-testid="firmware.import.file">
  </label>`;
  let listHtml;
  if (!local.length) {
    listHtml = h.empty('尚未导入');
  } else {
    const rows = local
      .map((fw) => {
        const name = fw.name;
        const en = h.esc(name);
        const confirming = pendingDelete === name;
        const confirmHtml = confirming
          ? h.btn({
              label: '确认删除',
              kind: 'danger',
              testid: 'firmware.local.delete.confirm',
              action: 'local-delete-confirm',
              extra: `data-name="${en}"`,
            }) + h.btn({ label: '取消', kind: 'ghost', action: 'local-delete-cancel' })
          : '';
        return `<div class="list__row" data-testid="firmware.local.${en}">
          <span class="list__text">${en}</span>
          <span class="mono muted">${h.esc(fw.size)} 字节</span>
          ${h.btn({
            label: '删除',
            kind: 'danger',
            testid: `firmware.local.delete.${en}`,
            action: 'local-delete',
            extra: `data-name="${en}"`,
          })}
          ${confirmHtml}
        </div>`;
      })
      .join('');
    listHtml = `<div class="stack">${rows}</div>`;
  }
  const resultHtml = deleteResult
    ? `<div class="muted" data-testid="firmware.local.delete-result">已删除 ${h.esc(deleteResult)}</div>`
    : '';
  return { body: `${input}${listHtml}${resultHtml}`, foot: '' };
}

// ── 5. 导出日志 ────────────────────────────────────────────────────────
function shareBody(ctx, h) {
  const desc = h.note('日志只在本机生成，导出会下载一个 .txt 文件');
  const foot =
    h.btn({
      label: '下载日志',
      kind: 'primary',
      testid: 'firmware.popup.share.download',
      action: 'download-log',
    }) + h.btn({ label: '复制到剪贴板', kind: 'secondary', action: 'copy-log' });
  return { body: desc, foot };
}

const BODIES = {
  selection: selectionBody,
  preflight: preflightBody,
  options: optionsBody,
  file: fileBody,
  share: shareBody,
};

// ── 渲染 ──────────────────────────────────────────────────────────────
export function render(ctx) {
  const state = ctx && ctx.state;
  const route = state && state.ui && state.ui.sheet;
  if (!route || !ROUTES.includes(route)) return '';
  const h = ctx.h;
  const { body, foot } = BODIES[route](ctx, h);
  const title = TITLES[route];
  const closeBtn = h.btn({
    label: '关闭',
    kind: 'ghost',
    testid: `firmware.popup.close.${route}`,
    action: 'close',
  });
  return `<div class="sheet-backdrop" data-sheet="${route}">
  <section class="sheet" role="dialog" aria-modal="true" aria-labelledby="sheet-title" data-testid="firmware.popup.${route}">
    <div class="sheet__head">
      <h2 class="sheet__title" id="sheet-title">${h.esc(title)}</h2>
      <span class="sheet__close">${closeBtn}</span>
    </div>
    <div class="sheet__body">${body}</div>
    ${foot ? `<div class="sheet__foot">${foot}</div>` : ''}
  </section>
</div>`;
}

// ── 日志导出辅助 ──────────────────────────────────────────────────────
function formatEntry(e) {
  const time = e && e.time ? e.time : '';
  const text = e && e.text ? e.text : '';
  const frame = e && e.frame ? `\t${e.frame}` : '';
  return `${time}\t${text}${frame}`;
}

function logFilename(d = new Date()) {
  const p = (n) => String(n).padStart(2, '0');
  return `xtbox-log-${d.getFullYear()}${p(d.getMonth() + 1)}${p(d.getDate())}-${p(d.getHours())}${p(
    d.getMinutes(),
  )}.txt`;
}

function downloadLog(text, filename) {
  if (typeof Blob === 'undefined' || typeof URL === 'undefined' || typeof document === 'undefined') return;
  if (typeof URL.createObjectURL !== 'function') return;
  const blob = new Blob([text], { type: 'text/plain;charset=utf-8' });
  const url = URL.createObjectURL(blob);
  const a = document.createElement('a');
  a.href = url;
  a.download = filename;
  a.rel = 'noopener';
  document.body.appendChild(a);
  a.click();
  if (typeof a.remove === 'function') a.remove();
  if (typeof URL.revokeObjectURL === 'function') {
    setTimeout(() => URL.revokeObjectURL(url), 0);
  }
}

// 删除确认需要即时刷新弹层内容（不依赖外部再次渲染）
function refresh(root, ctx) {
  const html = render(ctx);
  const backdrop =
    root.classList && root.classList.contains('sheet-backdrop')
      ? root
      : root.querySelector && root.querySelector('.sheet-backdrop');
  if (!backdrop) return;
  const parent = backdrop.parentNode;
  if (parent && 'outerHTML' in backdrop) {
    backdrop.outerHTML = html;
    bind(parent, ctx);
  } else if (root.querySelector) {
    root.innerHTML = html;
    bind(root, ctx);
  }
}

// ── 绑定 ──────────────────────────────────────────────────────────────
export function bind(root, ctx) {
  if (!root || !root.querySelector || !ctx) return;
  const backdrop =
    root.classList && root.classList.contains('sheet-backdrop')
      ? root
      : root.querySelector('.sheet-backdrop');
  if (!backdrop) return;
  const route = backdrop.dataset.sheet || '';
  if (route !== 'file') {
    resetTransient();
  }

  const close = () => {
    resetTransient();
    if (ctx.act && typeof ctx.act.closeSheet === 'function') ctx.act.closeSheet();
  };

  // 点击 backdrop 空白处关闭
  backdrop.onclick = (e) => {
    if (e.target === backdrop) close();
  };

  // 头部关闭按钮 + 底部关闭按钮
  root.querySelectorAll('[data-action="close"]').forEach((el) => {
    el.onclick = close;
  });

  // 预检：取固件字节并按清单逐项核对（结果写回 firmware.preflight，本弹层随即重绘）
  root.querySelectorAll('[data-action="run-preflight"]').forEach((el) => {
    el.onclick = async () => {
      const label = el.textContent;
      el.disabled = true;
      el.textContent = '预检中…';
      try {
        if (ctx.act && typeof ctx.act.preflightFirmware === 'function') await ctx.act.preflightFirmware();
      } finally {
        if (el.isConnected) {
          el.disabled = false;
          el.textContent = label;
        }
      }
    };
  });

  // 选择固件：选中后关闭
  root.querySelectorAll('[data-action="select-firmware"]').forEach((el) => {
    const pick = () => {
      if (ctx.act && typeof ctx.act.selectFirmware === 'function') ctx.act.selectFirmware(el.dataset.id);
      if (ctx.act && typeof ctx.act.closeSheet === 'function') ctx.act.closeSheet();
    };
    el.onclick = pick;
    el.onkeydown = (e) => {
      if (e.key === 'Enter' || e.key === ' ' || e.key === 'Spacebar') {
        e.preventDefault();
        pick();
      }
    };
  });

  // 刷写参数
  const retries = root.querySelector('[data-testid="firmware.retries"]');
  if (retries) {
    retries.onchange = () => {
      if (ctx.act && typeof ctx.act.setRetries === 'function') ctx.act.setRetries(retries.value);
    };
  }
  const gap = root.querySelector('[data-testid="firmware.gap"]');
  if (gap) {
    gap.onchange = () => {
      if (ctx.act && typeof ctx.act.setGapMs === 'function') ctx.act.setGapMs(gap.value);
    };
  }

  // 导入本地固件（只取文件名与大小，不读文件内容）
  const importInput = root.querySelector('[data-testid="firmware.import.file"]');
  if (importInput) {
    importInput.onchange = () => {
      const file = importInput.files && importInput.files[0];
      if (!file) return;
      if (ctx.act && typeof ctx.act.importLocal === 'function') ctx.act.importLocal(file.name, file.size);
    };
  }

  // 本机固件删除：先确认，再删除
  root.querySelectorAll('[data-action="local-delete"]').forEach((el) => {
    el.onclick = () => {
      pendingDelete = el.dataset.name;
      deleteResult = '';
      refresh(root, ctx);
    };
  });
  root.querySelectorAll('[data-action="local-delete-confirm"]').forEach((el) => {
    el.onclick = () => {
      const name = el.dataset.name;
      pendingDelete = null;
      deleteResult = name;
      if (ctx.act && typeof ctx.act.deleteLocal === 'function') ctx.act.deleteLocal(name);
    };
  });
  root.querySelectorAll('[data-action="local-delete-cancel"]').forEach((el) => {
    el.onclick = () => {
      pendingDelete = null;
      refresh(root, ctx);
    };
  });

  // 导出日志：下载 .txt / 复制到剪贴板
  const downloadBtn = root.querySelector('[data-testid="firmware.popup.share.download"]');
  if (downloadBtn) {
    downloadBtn.onclick = () => {
      const entries = (ctx.state && ctx.state.logs && ctx.state.logs.entries) || [];
      const text = entries.map(formatEntry).join('\n');
      downloadLog(text, logFilename());
    };
  }
  const copyBtn = root.querySelector('[data-action="copy-log"]');
  if (copyBtn) {
    copyBtn.onclick = () => {
      if (ctx.act && typeof ctx.act.copyLog === 'function') ctx.act.copyLog();
    };
  }
}
