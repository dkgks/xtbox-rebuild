// web/src/app.mjs —— 页面外壳：四个板块 + 底部 Dock + 弹层。
// 面板模块只负责自己的内容；这里管状态订阅、切换、以及把 ctx 组装好交给它们。

import { createStore } from './state.mjs';
import * as h from './ui.mjs';
import * as data from './data.mjs';
import * as connection from './panels/connection.mjs';
import * as firmware from './panels/firmware.mjs';
import * as switches from './panels/switches.mjs';
import * as diagnostics from './panels/diagnostics.mjs';
import * as sheets from './sheets.mjs';

const PANELS = { connection, firmware, switches, diagnostics };

// 图标用内嵌 SVG（对应 Swift 的 SF Symbols），不依赖系统字体/emoji
const SVG = (body) =>
  `<svg viewBox="0 0 24 24" width="22" height="22" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${body}</svg>`;
const TABS = [
  {
    id: 'connection',
    label: '连接',
    icon: SVG('<path d="M5 13a10 10 0 0 1 14 0"/><path d="M8.5 16.5a5.5 5.5 0 0 1 7 0"/><circle cx="12" cy="20" r="1" fill="currentColor" stroke="none"/>'),
  },
  {
    id: 'firmware',
    label: '固件',
    icon: SVG('<circle cx="12" cy="12" r="9"/><path d="M12 7.5v8"/><path d="m8.8 12.6 3.2 3.2 3.2-3.2"/>'),
  },
  {
    id: 'switches',
    label: '开关',
    icon: SVG('<path d="M4 8h10"/><path d="M18 8h2"/><circle cx="16" cy="8" r="2"/><path d="M4 16h2"/><path d="M10 16h10"/><circle cx="8" cy="16" r="2"/>'),
  },
  {
    id: 'diagnostics',
    label: '诊断',
    icon: SVG('<path d="M3 12h4l2.3-6 3.4 12 2.2-6H21"/>'),
  },
];

function ctxFor(store) {
  return {
    state: store.getState(),
    h,
    act: store.actions,
    switchGroups: data.SWITCH_GROUPS,
    additionalSwitches: data.ADDITIONAL_SWITCHES,
    allSwitches: data.allSwitches,
    diag1: data.DIAG1,
    diag2: data.DIAG2,
    flag: data.FLAG,
  };
}

function dockHtml(state) {
  return `<nav class="dock" aria-label="板块"><div class="dock__inner">${TABS.map(
    (t) => `<button type="button" class="dock__tab" role="tab" data-tab="${t.id}" aria-selected="${
      state.ui.tab === t.id ? 'true' : 'false'
    }" data-testid="dock.${t.id}"><span class="dock__icon">${t.icon}</span><span>${h.esc(
      t.label,
    )}</span></button>`,
  ).join('')}</div></nav>`;
}

function mount(root, store) {
  const ctx = ctxFor(store);
  const panel = PANELS[ctx.state.ui.tab];
  const body = panel && typeof panel.render === 'function' ? panel.render(ctx) : '<div class="panel"></div>';

  root.innerHTML = `<div class="app">
      <header class="app__head">
        <h1 class="app__title">Xiaote Box 2.0</h1>
        <p class="app__subtitle">${h.esc(
          ctx.state.connection.mock ? '网页版 · 模拟传输（未连真机）' : '网页版',
        )}</p>
      </header>
      <main id="panel-host">${body}</main>
    </div>
    ${dockHtml(ctx.state)}
    <div id="sheet-host">${sheets.render(ctx)}</div>`;

  const host = root.querySelector('#panel-host');
  if (panel && typeof panel.bind === 'function') panel.bind(host, ctx);

  const sheetHost = root.querySelector('#sheet-host');
  if (typeof sheets.bind === 'function') sheets.bind(sheetHost, ctx);

  for (const el of root.querySelectorAll('[data-tab]')) {
    el.addEventListener('click', () => store.actions.setTab(el.dataset.tab));
  }
}

export function start(root, store) {
  const s = store || createStore();
  let raf = 0;
  const schedule = () => {
    if (raf) return;
    raf = requestAnimationFrame(() => {
      raf = 0;
      mount(root, s);
    });
  };
  s.subscribe(schedule);
  mount(root, s);
  return s;
}

if (typeof document !== 'undefined') {
  const root = document.getElementById('app');
  if (root) start(root);
}
