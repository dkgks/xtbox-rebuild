// web/src/app.mjs —— 页面外壳：四个板块 + 底部 Dock + 弹层。
// 面板模块只负责自己的内容；这里管状态订阅、切换、以及把 ctx 组装好交给它们。

import { createStore, isOtaBusy } from './state.mjs';
import * as h from './ui.mjs';
import * as data from './data.mjs';
import * as connection from './panels/connection.mjs';
import * as firmware from './panels/firmware.mjs';
import * as switches from './panels/switches.mjs';
import * as diagnostics from './panels/diagnostics.mjs';
import * as sheets from './sheets.mjs';
import { patch } from './dom-patch.mjs';
import * as sheetMotion from './sheet-motion.mjs';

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

// 单页应用只有一份外壳；这些变量记录跨渲染需要保留的界面状态
let lastSheet = null;
let lastTab = null;
let lastFocusedTestId = null;
let lastFocusedTab = null;
let keyHandlerInstalled = false;
let unloadGuardInstalled = false;

function ctxFor(store) {
  return {
    state: store.getState(),
    h,
    act: store.actions,
    switchGroups: data.SWITCH_GROUPS,
    additionalSwitches: data.ADDITIONAL_SWITCHES,
    localSwitchGroups: data.LOCAL_SWITCH_GROUPS,
    switchProfiles: data.SWITCH_PROFILES,
    allSwitches: data.allSwitches,
    diag1: data.DIAG1,
    diag2: data.DIAG2,
    flag: data.FLAG,
  };
}

function dockHtml(state) {
  return `<nav class="dock" aria-label="板块"><div class="dock__inner" role="tablist">${TABS.map(
    (t) => `<button type="button" class="dock__tab" role="tab" data-tab="${t.id}" aria-selected="${
      state.ui.tab === t.id ? 'true' : 'false'
    }" data-testid="dock.${t.id}"><span class="dock__icon">${t.icon}</span><span>${h.esc(
      t.label,
    )}</span></button>`,
  ).join('')}</div></nav>`;
}

function focusableIn(container) {
  if (!container || !container.querySelectorAll) return [];
  return [...container.querySelectorAll('button, [href], input, select, textarea, [tabindex]')].filter(
    (el) => !el.disabled && el.getAttribute('tabindex') !== '-1' && el.offsetParent !== null,
  );
}

function testIdSelector(id) {
  const safe = typeof CSS !== 'undefined' && typeof CSS.escape === 'function' ? CSS.escape(id) : id.replace(/"/g, '\\"');
  return `[data-testid="${safe}"]`;
}

function installGlobalHandlers(store) {
  if (typeof document !== 'undefined' && !keyHandlerInstalled) {
    keyHandlerInstalled = true;
    document.addEventListener('keydown', (e) => {
      const state = store.getState();
      if (!state.ui.sheet) return;
      if (e.key === 'Escape') {
        e.preventDefault();
        store.actions.closeSheet();
        return;
      }
      if (e.key !== 'Tab') return;
      const sheet =
        document.querySelector('.sheet-backdrop:not([data-exiting]) .sheet') ||
        document.querySelector('.sheet');
      if (!sheet) return;
      const items = focusableIn(sheet);
      if (!items.length) return;
      const first = items[0];
      const last = items[items.length - 1];
      const active = document.activeElement;
      if (e.shiftKey && (active === first || !sheet.contains(active))) {
        e.preventDefault();
        last.focus();
      } else if (!e.shiftKey && (active === last || !sheet.contains(active))) {
        e.preventDefault();
        first.focus();
      }
    });
  }
  if (typeof window !== 'undefined' && !unloadGuardInstalled) {
    unloadGuardInstalled = true;
    window.addEventListener('beforeunload', (e) => {
      if (isOtaBusy(store.getState())) {
        e.preventDefault();
        e.returnValue = '';
        return '';
      }
    });
  }
}

function mount(root, store) {
  const ctx = ctxFor(store);
  const panel = PANELS[ctx.state.ui.tab];
  const body = panel && typeof panel.render === 'function' ? panel.render(ctx) : '<div class="panel"></div>';
  const sheetRoute = ctx.state.ui.sheet || null;
  const openingSheet = !!sheetRoute && sheetRoute !== lastSheet;
  const closingSheet = !sheetRoute && !!lastSheet;
  const tabChanged = lastTab !== null && lastTab !== ctx.state.ui.tab;

  // 记录重绘前的焦点、滚动与输入选区，重绘后恢复，避免状态刷新把用户位置弹回顶部
  const active = typeof document !== 'undefined' ? document.activeElement : null;
  const activeTestId = active && active.dataset ? active.dataset.testid || null : null;
  const activeTab = active && active.dataset ? active.dataset.tab || null : null;
  const activeSelStart = active && typeof active.selectionStart === 'number' ? active.selectionStart : null;
  const activeSelEnd = active && typeof active.selectionEnd === 'number' ? active.selectionEnd : null;
  const winY = typeof window !== 'undefined' ? window.scrollY : 0;
  const oldSheetBody = root.querySelector('.sheet__body');
  const sheetScroll = oldSheetBody ? oldSheetBody.scrollTop : 0;
  const oldLogScroll = root.querySelector('.log-scroll');
  const logScroll = oldLogScroll ? oldLogScroll.scrollTop : 0;

  if (openingSheet) {
    lastFocusedTestId = activeTestId;
    lastFocusedTab = activeTab;
  }

  // 关闭弹层：先把旧 backdrop 摘出去播退场动画，避免它被 morph 直接删掉
  if (closingSheet) {
    const oldBackdrop = root.querySelector('.sheet-backdrop');
    if (oldBackdrop) {
      if (oldBackdrop.getAttribute('data-dismissed') === 'true') {
        if (oldBackdrop.parentNode) oldBackdrop.parentNode.removeChild(oldBackdrop);
      } else {
        sheetMotion.animateSheetExit(oldBackdrop);
      }
    }
  }

  const html = `<div class="app">
      <header class="app__head">
        <h1 class="app__title">Xiaote Box 2.0</h1>
        <p class="app__subtitle">${h.esc(
          ctx.state.connection.mock ? '网页版 · 模拟演示（不连接真机）' : '网页版',
        )}</p>
      </header>
      <main id="panel-host" role="tabpanel">${body}</main>
    </div>
    ${dockHtml(ctx.state)}
    <div id="sheet-host">${sheets.render(ctx)}</div>`;
  patch(root, html);

  const host = root.querySelector('#panel-host');
  if (panel && typeof panel.bind === 'function') panel.bind(host, ctx);

  const sheetHost = root.querySelector('#sheet-host');
  if (typeof sheets.bind === 'function') sheets.bind(sheetHost, ctx);

  // 弹层打开时把背景设为 inert，键盘焦点限制在弹层内；关闭时显式清除
  const appEl = root.querySelector('.app');
  const dockEl = root.querySelector('.dock');
  for (const el of [appEl, dockEl]) {
    if (!el) continue;
    if (sheetRoute) {
      el.setAttribute('inert', '');
      try { el.inert = true; } catch { /* 不支持 inert 的环境忽略 */ }
    } else {
      el.removeAttribute('inert');
      try { el.inert = false; } catch { /* 不支持 inert 的环境忽略 */ }
    }
  }

  // 弹层首次打开才播放入场动画；同一弹层内部状态刷新不重复播放
  const backdrop = root.querySelector('.sheet-backdrop');
  if (backdrop) {
    if (openingSheet) {
      backdrop.classList.add('is-entering');
      const clear = () => {
        backdrop.classList.remove('is-entering');
        backdrop.onanimationend = null;
      };
      backdrop.onanimationend = clear;
      if (typeof setTimeout === 'function') setTimeout(clear, 400);
    }
    const sheetBody = root.querySelector('.sheet__body');
    if (sheetBody && !openingSheet) sheetBody.scrollTop = sheetScroll;
    if (openingSheet) {
      const first = focusableIn(root.querySelector('.sheet'))[0];
      if (first) first.focus();
    } else if (activeTestId) {
      const again = root.querySelector(testIdSelector(activeTestId));
      if (again && typeof again.focus === 'function') {
        again.focus();
        if (activeSelStart != null && typeof again.setSelectionRange === 'function') {
          try {
            again.setSelectionRange(activeSelStart, activeSelEnd);
          } catch {
            /* 非文本输入忽略 */
          }
        }
      }
    }
  } else if (closingSheet) {
    const target = lastFocusedTestId
      ? root.querySelector(testIdSelector(lastFocusedTestId))
      : lastFocusedTab
        ? root.querySelector(`[data-tab="${lastFocusedTab}"]`)
        : null;
    if (target && typeof target.focus === 'function') target.focus();
    lastFocusedTestId = null;
    lastFocusedTab = null;
  } else if (activeTestId) {
    const again = root.querySelector(testIdSelector(activeTestId));
    if (again && typeof again.focus === 'function') {
      again.focus();
      if (activeSelStart != null && typeof again.setSelectionRange === 'function') {
        try {
          again.setSelectionRange(activeSelStart, activeSelEnd);
        } catch {
          /* 非文本输入忽略 */
        }
      }
    }
  }

  // 日志跟随：自动滚到最新一条
  if (ctx.state.ui.tab === 'diagnostics') {
    const logEl = root.querySelector('.log-scroll');
    if (logEl) {
      if (ctx.state.logs.follow) logEl.scrollTop = logEl.scrollHeight;
      else if (!tabChanged) logEl.scrollTop = logScroll;
    }
  }

  if (typeof window !== 'undefined') {
    if (tabChanged) window.scrollTo(0, 0);
    else window.scrollTo(0, winY);
  }

  // 节点会被 morph 保留：用 onclick / onkeydown 属性赋值保证幂等，不重复堆监听器
  for (const el of root.querySelectorAll('[data-tab]')) {
    el.onclick = () => store.actions.setTab(el.dataset.tab);
    el.onkeydown = (e) => {
      if (e.key !== 'ArrowLeft' && e.key !== 'ArrowRight') return;
      e.preventDefault();
      const tabs = [...root.querySelectorAll('[data-tab]')];
      const idx = tabs.indexOf(el);
      const next = tabs[(idx + (e.key === 'ArrowRight' ? 1 : -1) + tabs.length) % tabs.length];
      if (next) {
        store.actions.setTab(next.dataset.tab);
        requestAnimationFrame(() => {
          const again = root.querySelector(`[data-tab="${next.dataset.tab}"]`);
          if (again) again.focus();
        });
      }
    };
  }

  lastSheet = sheetRoute;
  lastTab = ctx.state.ui.tab;
}

export function start(root, store) {
  const s = store || createStore();
  installGlobalHandlers(s);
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
