// web/src/sheets.mjs —— 五个弹层（选择固件 / 预检与固件说明 / 刷写参数 / 导入固件 / 导出日志）
// 结构照 XiaoteBox/UI/ContentView+Sheets.swift 移植；HTML 只用 web/src/ui.mjs 的助手与 base.css 既有 class。

import * as sheetMotion from './sheet-motion.mjs';

export const ROUTES = ['selection', 'preflight', 'options', 'file', 'share'];

const TITLES = {
  selection: '选择固件',
  preflight: '预检与固件说明',
  options: '刷写参数',
  file: '导入固件',
  share: '导出日志',
};

// 删除确认与删除结果属于弹层内的临时界面状态（不进 store，随弹层关闭清空）。
// pendingDelete 存条目的稳定键（优先 id），这样同名不同批次的条目不会互相顶掉确认态。
let pendingDelete = null;
let deleteResult = '';

function resetTransient() {
  pendingDelete = null;
  deleteResult = '';
}

/** 本地条目的稳定键：有 id 用 id（local:<文件名>），没有就退回名字 */
function localKey(fw) {
  return (fw && (fw.id || fw.name)) || '';
}

// ── 1. 选择固件 ────────────────────────────────────────────────────────
// 一个固件行：内置与本地共用同一结构，只有徽章文案与状态来自条目自身
function selectionRow(fw, selectedId, h) {
  const id = fw.id || '';
  const isSel = id !== '' && id === selectedId;
  // 内容没读到的本地固件：留在列表里让人看见问题所在，但不给点（刷写前 state 侧也会拦）
  const unusable = fw.ok === false;
  const label = fw.label || fw.name || '';
  // 本地条目可能拿不到 CRC32（内容没读到时是空串），空值就不硬拼一个假值
  const crc = fw.crcHex ? ` · CRC32 ${h.esc(fw.crcHex)}` : '';
  const tid = id ? ` data-testid="firmware.choice.${h.esc(id)}"` : '';
  const stateHtml = unusable
    ? h.status({ kind: 'err', text: '文件内容未取到，请先重新导入' })
    : isSel
      ? h.status({ kind: 'ok', text: '当前选择' })
      : '';
  const inner = `<span class="stack">
      <span class="list__text">${h.esc(label)}</span>
      <span class="mono muted">${h.esc(fw.size)} 字节${crc}</span>
      ${stateHtml}
    </span>`;
  if (unusable) {
    return `<div class="list__row"${tid} aria-disabled="true">${inner}</div>`;
  }
  const ariaLabel = `${label}${isSel ? '，当前选择' : ''}`;
  return `<button type="button" class="list__row list__row--selectable"${tid} data-action="select-firmware" data-id="${h.esc(
    id,
  )}" aria-pressed="${isSel ? 'true' : 'false'}" aria-label="${h.esc(ariaLabel)}">${inner}</button>`;
}

function selectionBody(ctx, h) {
  const f = ctx.state.firmware || {};
  const bundled = f.bundled || [];
  const local = f.local || [];
  // 内置清单没加载、本地也一条都没有，才算清单未就绪
  if (!f.bundledLoaded && !local.length) {
    return { body: h.empty('固件清单未加载'), foot: '' };
  }
  // 两份清单都空：确实没有可选固件
  if (!bundled.length && !local.length) {
    return { body: h.empty('暂无内置固件'), foot: '' };
  }
  const selectedId = (f.selected && f.selected.id) || '';
  const active = bundled.filter((fw) => fw.group !== '归档');
  const archived = bundled.filter((fw) => fw.group === '归档');
  // 主列表平铺，不再按旧分类分组；旧固件统一收进一个「归档固件」入口
  const activeRows = [...active, ...local].map((fw) => selectionRow(fw, selectedId, h)).join('');
  const archivedRows = archived.map((fw) => selectionRow(fw, selectedId, h)).join('');
  const archiveHtml = archived.length
    ? `<details class="disclosure" data-testid="firmware.archive.entry">
    <summary class="disclosure__summary">归档固件（${archived.length}）</summary>
    <div class="stack disclosure__body">${archivedRows}</div>
  </details>`
    : '';
  const unusable = local.filter((fw) => fw.ok === false).length;
  const hint = unusable ? `其中 ${unusable} 个本地固件文件内容没取到，不能选，请重新导入。` : '';
  const okCount = h.esc(f.bundledVerified || 0);
  const footer = `<div class="muted">共 ${active.length} 个主固件、${archived.length} 个归档固件、${local.length} 个本地固件，结构预检通过 ${okCount} 个。${hint}选择一项即可返回，之后仍需核对车辆适配。</div>`;
  return { body: `<div class="stack">${activeRows}</div>${archiveHtml}${footer}`, foot: '' };
}

// ── 2. 预检与固件说明 ──────────────────────────────────────────────────
function preflightBody(ctx, h) {
  const f = ctx.state.firmware || {};
  const fw = f.selected;
  if (!fw) {
    return { body: h.empty('请先选择固件'), foot: '' };
  }
  // 本地固件没有清单里的版本与 SHA-256：这两行空着就不显示，别留两行空值
  const kvRows = [
    h.kv('名称', fw.label),
    h.kv('大小', `${fw.size} 字节`),
    h.kv('CRC32', fw.crcHex || '—', { mono: true }),
    h.kv('完整性值', fw.md5t || '—', { mono: true }),
    fw.version ? h.kv('版本', fw.version, { mono: true }) : '',
    fw.sha256 ? h.kv('SHA-256', fw.sha256, { mono: true }) : '',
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
  const running = !!ctx.state.firmware.preflighting;
  const foot = h.btn({
    label: running ? '预检中…' : p ? '重新预检' : '开始预检',
    kind: 'primary',
    testid: 'firmware.preflight.run',
    action: 'run-preflight',
    disabled: running,
  });
  return { body, foot };
}

// ── 3. 刷写参数 ────────────────────────────────────────────────────────
function optionsBody(ctx, h) {
  const f = ctx.state.firmware || {};
  const retries = h.field({ label: '每包重试', name: 'flashRetries', value: f.flashRetries, type: 'number',
    testid: 'firmware.retries', min: 1, max: 20 });
  const gap = h.field({ label: '包间延时', name: 'flashGapMs', value: f.flashGapMs, type: 'number',
    testid: 'firmware.gap', min: 0, max: 100 });
  const body = `<div class="stack">${retries}<div class="muted">单包失败后重发次数，默认 8</div>${gap}<div class="muted">安卓丢包时可设 10–20 毫秒，默认 0</div></div>`;
  return { body, foot: '' };
}

// ── 4. 导入固件 ────────────────────────────────────────────────────────
function fileBody(ctx, h) {
  const f = ctx.state.firmware || {};
  const local = f.local || [];
  const input = `<label class="field">
    <span class="field__label">选择本地固件文件（.bin / .fw / .img）</span>
    <input class="input" type="file" accept=".bin,.fw,.img" data-testid="firmware.import.file">
  </label>`;
  let listHtml;
  if (!local.length) {
    listHtml = h.empty('尚未导入');
  } else {
    const rows = local
      .map((fw) => {
        const en = h.esc(fw.name);
        const key = h.esc(localKey(fw));
        const confirming = pendingDelete === localKey(fw);
        // 内容没读到时 CRC32 为空串，不显示假值；同时给一条重新导入的提示
        const crc = fw.crcHex ? ` · CRC32 ${h.esc(fw.crcHex)}` : '';
        const bad =
          fw.ok === false ? h.status({ kind: 'err', text: '文件内容未取到，请重新导入' }) : '';
        // 状态标签放进竖排的 stack 里：窄屏只会让这一行变高，不会把右侧按钮挤到没地方
        const buttons = confirming
          ? h.btn({ label: '确认删除', kind: 'danger', testid: 'firmware.local.delete.confirm',
              action: 'local-delete-confirm', extra: `data-delete-key="${key}"` }) +
            h.btn({ label: '取消', kind: 'ghost', action: 'local-delete-cancel' })
          : h.btn({ label: '删除', kind: 'danger', testid: `firmware.local.delete.${en}`,
              action: 'local-delete', extra: `data-delete-key="${key}"` });
        return `<div class="list__row" data-testid="firmware.local.${en}">
      <span class="stack">
        <span class="list__text">${en}</span>
        <span class="mono muted">${h.esc(fw.size)} 字节${crc}</span>
        ${bad}
      </span>
      ${buttons}
    </div>`;
      })
      .join('');
    listHtml = `<div class="stack">${rows}</div>`;
  }
  const resultHtml = deleteResult
    ? `<div class="muted" data-testid="firmware.local.delete-result">已删除 ${h.esc(deleteResult)}</div>` : '';
  return { body: `${input}${listHtml}${resultHtml}`, foot: '' };
}

// ── 5. 导出日志 ────────────────────────────────────────────────────────
function shareBody(ctx, h) {
  const desc = h.note('日志只在本机生成，导出会下载一个 .txt 文件');
  const copied = !!(ctx.state.logs && ctx.state.logs.hasCopied);
  const foot =
    h.btn({ label: '下载日志', kind: 'primary', testid: 'firmware.popup.share.download',
      action: 'download-log' }) + h.btn({ label: copied ? '已复制' : '复制到剪贴板', kind: 'secondary',
      testid: 'firmware.popup.share.copy', action: 'copy-log' });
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
  const closeBtn = h.btn({ label: '关闭', kind: 'ghost', testid: `firmware.popup.close.${route}`,
    action: 'close' });
  return `<div class="sheet-backdrop" data-sheet="${route}">
  <section class="sheet" role="dialog" aria-modal="true" aria-labelledby="sheet-title" data-testid="firmware.popup.${route}">
    <div class="sheet__grabber" aria-hidden="true"></div>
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
  const backdrop = root.classList && root.classList.contains('sheet-backdrop')
    ? root : root.querySelector && root.querySelector('.sheet-backdrop');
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

  // 拖拽关闭手势与退场动画（属性赋值幂等，状态存在 sheet-motion 的 WeakMap 里）
  sheetMotion.bind(root, ctx);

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

  // 选择固件：选中后关闭（内容没取到的本地条目没有这个动作，点了也不会进这里）
  // 可用行是原生 button，Enter / Space 由浏览器处理，不再需要自定义 onkeydown
  root.querySelectorAll('[data-action="select-firmware"]').forEach((el) => {
    el.onclick = () => {
      if (ctx.act && typeof ctx.act.selectFirmware === 'function') ctx.act.selectFirmware(el.dataset.id);
      if (ctx.act && typeof ctx.act.closeSheet === 'function') ctx.act.closeSheet();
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

  // 导入本地固件：优先把整个文件交给状态层真读字节，没有 arrayBuffer 时退回旧签名
  const importInput = root.querySelector('[data-testid="firmware.import.file"]');
  if (importInput) {
    importInput.onchange = async () => {
      const file = importInput.files && importInput.files[0];
      if (!file) return;
      if (!ctx.act || typeof ctx.act.importLocal !== 'function') return;
      try {
        // 老浏览器没有 arrayBuffer()：只能记名字与大小，条目会被标为不可刷
        if (typeof file.arrayBuffer === 'function') await ctx.act.importLocal(file);
        else ctx.act.importLocal(file.name, file.size);
      } catch {
        // 读取失败由状态层记日志并产出 ok:false 的条目，这里不留未处理异常
      }
      // 清空 value：同一个文件再选一次也要能触发 change
      importInput.value = '';
    };
  }

  // 本机固件删除：先确认，再删除。确认态以稳定键为准，同名条目不会互相顶掉。
  root.querySelectorAll('[data-action="local-delete"]').forEach((el) => {
    el.onclick = () => {
      pendingDelete = el.dataset.deleteKey || '';
      deleteResult = '';
      refresh(root, ctx);
    };
  });
  root.querySelectorAll('[data-action="local-delete-confirm"]').forEach((el) => {
    el.onclick = () => {
      const key = el.dataset.deleteKey || '';
      const local = (ctx.state && ctx.state.firmware && ctx.state.firmware.local) || [];
      const hit = local.find((fw) => localKey(fw) === key);
      // 找不到条目（状态已变）就按 local:<文件名> 反推名字，交给状态层再判一次
      const name = (hit && hit.name) || key.replace(/^local:/, '');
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
      const text = ctx.h && typeof ctx.h.formatLogText === 'function'
        ? ctx.h.formatLogText(entries)
        : entries.map((e) => `${e.time || ''}\t${e.text || ''}${e.frame ? `\t${e.frame}` : ''}`).join('\n');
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