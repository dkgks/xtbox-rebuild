// web/src/sheet-motion.mjs —— 弹层拖拽关闭（Pointer Events + 弹簧物理）与退场动画。
// 仅在浏览器环境生效；Node 下 import 安全（模块顶层不访问 window/document）。

const MOTION = new WeakMap();
const DRAG_SELECTOR = '.sheet__grabber, .sheet__head';
const INTERACTIVE_SELECTOR = 'button, input, select, textarea, a, [role="button"], label';

function nowMs() {
  return typeof performance !== 'undefined' && typeof performance.now === 'function'
    ? performance.now()
    : Date.now();
}

function prefersReducedMotion() {
  try {
    return (
      typeof window !== 'undefined' &&
      typeof window.matchMedia === 'function' &&
      window.matchMedia('(prefers-reduced-motion: reduce)').matches
    );
  } catch {
    return false;
  }
}

/** Apple 的指数衰减投射：按当前速度还会滑行多远 */
function project(v, d = 0.998) {
  return ((v / 1000) * d) / (1 - d);
}

/** Apple 的橡皮筋公式：向上拖（负方向）时逐渐加阻 */
function rubberBand(overshoot, dimension) {
  const dim = dimension > 0 ? dimension : 1;
  return (overshoot * dim * 0.55) / (dim + 0.55 * Math.abs(overshoot));
}

function readTranslateY(el) {
  if (!el || typeof getComputedStyle !== 'function') return 0;
  let transform = '';
  try {
    transform = getComputedStyle(el).transform;
  } catch {
    return 0;
  }
  if (!transform || transform === 'none') return 0;
  const m = /^matrix(3d)?\((.+)\)$/.exec(transform);
  if (!m) return 0;
  const vals = m[2].split(',').map((s) => parseFloat(s));
  if (m[1]) return Number.isFinite(vals[13]) ? vals[13] : 0;
  return Number.isFinite(vals[5]) ? vals[5] : 0;
}

function applyVisual(sheet, backdrop, offset, height) {
  if (sheet) sheet.style.transform = `translateY(${offset}px)`;
  if (backdrop) {
    const dim = height > 0 ? height : 1;
    const progress = Math.min(1, Math.max(0, offset / dim));
    backdrop.style.opacity = String(1 - progress);
  }
}

function cancelRaf(id) {
  if (!id) return;
  if (typeof cancelAnimationFrame === 'function') cancelAnimationFrame(id);
  else if (typeof clearTimeout === 'function') clearTimeout(id);
}

function stateFor(sheet) {
  let st = MOTION.get(sheet);
  if (!st) {
    st = {
      ctx: null,
      backdrop: null,
      dragging: false,
      pointerId: null,
      startY: 0,
      startOffset: 0,
      offset: 0,
      height: 1,
      history: [],
      raf: 0,
      settling: false,
    };
    MOTION.set(sheet, st);
  }
  return st;
}

function pushHistory(st, t, y) {
  if (!Array.isArray(st.history)) st.history = [];
  st.history.push({ t, y });
  while (st.history.length > 1 && t - st.history[0].t > 100) st.history.shift();
}

function releaseVelocity(st) {
  const hist = st.history || [];
  if (hist.length < 2) return 0;
  const first = hist[0];
  const last = hist[hist.length - 1];
  const dt = last.t - first.t;
  if (!(dt > 0)) return 0;
  return ((last.y - first.y) / dt) * 1000;
}

function finishDismiss(st, sheet, backdrop) {
  if (st.raf) {
    cancelRaf(st.raf);
    st.raf = 0;
  }
  st.settling = false;
  st.dragging = false;
  st.pointerId = null;
  if (backdrop) {
    backdrop.setAttribute('data-dismissed', 'true');
    backdrop.style.opacity = '0';
    backdrop.style.pointerEvents = 'none';
    backdrop.removeAttribute('data-dragging');
  }
  sheet.style.transform = '';
  sheet.classList.remove('is-dragging');
  sheet.removeAttribute('data-dragging');
  const ctx = st.ctx || {};
  if (ctx.act && typeof ctx.act.closeSheet === 'function') ctx.act.closeSheet();
}

function finishSnap(st, sheet, backdrop) {
  if (st.raf) {
    cancelRaf(st.raf);
    st.raf = 0;
  }
  st.settling = false;
  st.dragging = false;
  st.pointerId = null;
  st.offset = 0;
  sheet.style.transform = '';
  sheet.classList.remove('is-dragging');
  sheet.removeAttribute('data-dragging');
  if (backdrop) {
    backdrop.style.opacity = '';
    backdrop.style.pointerEvents = '';
    backdrop.removeAttribute('data-dragging');
  }
}

function startSpring(st, sheet, backdrop, opts) {
  const target = opts.target;
  const from = opts.from;
  if (typeof requestAnimationFrame !== 'function') {
    if (target !== 0) finishDismiss(st, sheet, backdrop);
    else finishSnap(st, sheet, backdrop);
    return;
  }
  if (st.raf) cancelRaf(st.raf);
  st.raf = 0;
  st.settling = true;

  const response = Math.max(0.05, opts.response || 0.3);
  const dampingFraction = opts.damping == null ? 1 : opts.damping;
  const omega = (2 * Math.PI) / response;
  const stiffness = omega * omega;
  const damping = 2 * dampingFraction * omega;

  let x = from;
  let v = opts.velocity || 0;
  let last = nowMs();

  const tick = () => {
    st.raf = 0;
    if (!sheet.isConnected) {
      st.settling = false;
      return;
    }
    const t = nowMs();
    let dt = (t - last) / 1000;
    last = t;
    if (!(dt > 0)) dt = 1 / 60;
    dt = Math.min(dt, 0.032);
    const sub = Math.max(1, Math.ceil(dt / (1 / 120)));
    const h = dt / sub;
    for (let i = 0; i < sub; i++) {
      const a = -stiffness * (x - target) - damping * v;
      v += a * h;
      x += v * h;
      // 回弹到 0 时不要越过静止位（避免向上弹起）
      if (target === 0 && from >= 0 && x < 0) {
        x = 0;
        if (v < 0) v = 0;
      }
    }
    st.offset = x;
    applyVisual(sheet, backdrop, x, st.height);
    if (Math.abs(x - target) < 0.5 && Math.abs(v) < 8) {
      st.settling = false;
      st.offset = target;
      applyVisual(sheet, backdrop, target, st.height);
      if (target === 0) finishSnap(st, sheet, backdrop);
      else finishDismiss(st, sheet, backdrop);
      return;
    }
    st.raf = requestAnimationFrame(tick);
  };
  st.raf = requestAnimationFrame(tick);
}

function release(st, sheet, velocity, forceSnap) {
  const backdrop =
    st.backdrop || (sheet.closest && sheet.closest('.sheet-backdrop')) || null;
  const height =
    st.height > 0
      ? st.height
      : Math.max(1, (sheet.getBoundingClientRect && sheet.getBoundingClientRect().height) || 1);
  st.height = height;
  const offset = Number.isFinite(st.offset) ? st.offset : 0;
  const projected = offset + project(velocity);
  const dismiss = !forceSnap && (velocity > 700 || projected > 0.35 * height);

  if (prefersReducedMotion() || typeof requestAnimationFrame !== 'function') {
    if (dismiss) finishDismiss(st, sheet, backdrop);
    else finishSnap(st, sheet, backdrop);
    return;
  }

  startSpring(st, sheet, backdrop, {
    from: offset,
    velocity,
    target: dismiss ? height : 0,
    response: dismiss ? 0.28 : 0.3,
    damping: 1.0,
  });
}

function cancelMotionFor(backdrop) {
  if (!backdrop || !backdrop.querySelector) return;
  const sheet = backdrop.querySelector('.sheet');
  if (!sheet) return;
  const st = MOTION.get(sheet);
  if (!st) return;
  if (st.raf) {
    cancelRaf(st.raf);
    st.raf = 0;
  }
  st.settling = false;
  st.dragging = false;
  if (st.pointerId != null) {
    try {
      if (
        sheet.releasePointerCapture &&
        sheet.hasPointerCapture &&
        sheet.hasPointerCapture(st.pointerId)
      ) {
        sheet.releasePointerCapture(st.pointerId);
      }
    } catch {
      /* 指针已释放 */
    }
  }
  st.pointerId = null;
  sheet.style.transform = '';
  sheet.classList.remove('is-dragging');
  sheet.removeAttribute('data-dragging');
  backdrop.style.opacity = '';
  backdrop.style.pointerEvents = '';
  backdrop.removeAttribute('data-dragging');
}

/** 把当前弹层绑定拖拽关闭手势（幂等：节点上使用 onpointer* 属性赋值，状态存在 WeakMap 里） */
export function bind(root, ctx) {
  if (!root || !root.querySelector) return;
  const backdrop =
    root.classList && root.classList.contains('sheet-backdrop')
      ? root
      : root.querySelector('.sheet-backdrop');
  if (!backdrop) return;
  const sheet = backdrop.querySelector('.sheet');
  if (!sheet) return;

  const st = stateFor(sheet);
  st.ctx = ctx;
  st.sheet = sheet;
  st.backdrop = backdrop;

  sheet.onpointerdown = (e) => {
    if (!e) return;
    if (e.button != null && e.button !== 0) return;
    const target = e.target;
    if (!target || !target.closest) return;
    if (!target.closest(DRAG_SELECTOR)) return;
    if (target.closest(INTERACTIVE_SELECTOR)) return;
    if (st.dragging) return;

    if (st.raf) {
      cancelRaf(st.raf);
      st.raf = 0;
    }
    st.settling = false;
    const bd = sheet.closest('.sheet-backdrop') || backdrop;
    if (bd && bd.classList) bd.classList.remove('is-entering');
    const current = readTranslateY(sheet);
    const height = Math.max(
      1,
      (sheet.getBoundingClientRect && sheet.getBoundingClientRect().height) ||
        sheet.offsetHeight ||
        (typeof window !== 'undefined' ? window.innerHeight : 0) ||
        1,
    );
    st.dragging = true;
    st.pointerId = e.pointerId;
    st.startY = e.clientY;
    st.startOffset = current;
    st.offset = current;
    st.height = height;
    st.backdrop = sheet.closest('.sheet-backdrop') || backdrop;
    st.history = [{ t: nowMs(), y: e.clientY }];

    sheet.classList.add('is-dragging');
    sheet.setAttribute('data-dragging', 'true');
    if (st.backdrop) st.backdrop.setAttribute('data-dragging', 'true');
    applyVisual(sheet, st.backdrop, current, height);
    try {
      if (typeof sheet.setPointerCapture === 'function') sheet.setPointerCapture(e.pointerId);
    } catch {
      /* 某些环境不支持指针捕获 */
    }
    if (e.cancelable) e.preventDefault();
  };

  sheet.onpointermove = (e) => {
    if (!st.dragging || !e || e.pointerId !== st.pointerId) return;
    const raw = st.startOffset + (e.clientY - st.startY);
    const offset = raw >= 0 ? raw : rubberBand(raw, st.height);
    st.offset = offset;
    applyVisual(sheet, st.backdrop, offset, st.height);
    pushHistory(st, nowMs(), e.clientY);
    if (e.cancelable) e.preventDefault();
  };

  sheet.onpointerup = (e) => {
    if (!st.dragging || !e || e.pointerId !== st.pointerId) return;
    const pid = e.pointerId;
    const hist = st.history || [];
    const y = Number.isFinite(e.clientY) ? e.clientY : hist.length ? hist[hist.length - 1].y : 0;
    pushHistory(st, nowMs(), y);
    const velocity = releaseVelocity(st);
    st.dragging = false;
    st.pointerId = null;
    try {
      if (
        typeof sheet.releasePointerCapture === 'function' &&
        sheet.hasPointerCapture &&
        sheet.hasPointerCapture(pid)
      ) {
        sheet.releasePointerCapture(pid);
      }
    } catch {
      /* 指针已释放 */
    }
    release(st, sheet, velocity, false);
    if (e.cancelable) e.preventDefault();
  };

  sheet.onpointercancel = (e) => {
    if (!st.dragging || !e || e.pointerId !== st.pointerId) return;
    const pid = e.pointerId;
    st.dragging = false;
    st.pointerId = null;
    try {
      if (
        typeof sheet.releasePointerCapture === 'function' &&
        sheet.hasPointerCapture &&
        sheet.hasPointerCapture(pid)
      ) {
        sheet.releasePointerCapture(pid);
      }
    } catch {
      /* 指针已释放 */
    }
    release(st, sheet, 0, true);
  };

  sheet.onlostpointercapture = (e) => {
    if (!st.dragging) return;
    if (e && e.pointerId != null && st.pointerId != null && e.pointerId !== st.pointerId) return;
    st.dragging = false;
    st.pointerId = null;
    release(st, sheet, 0, true);
  };
}

/** 弹层关闭时的退场动画：脱离 morph 管辖，挂到 body 上播完即删 */
export function animateSheetExit(backdrop, options = {}) {
  if (!backdrop) return;
  const doc = backdrop.ownerDocument || (typeof document !== 'undefined' ? document : null);
  const remove = () => {
    if (backdrop.parentNode) backdrop.parentNode.removeChild(backdrop);
  };
  if (backdrop.getAttribute && backdrop.getAttribute('data-dismissed') === 'true') {
    remove();
    return;
  }

  cancelMotionFor(backdrop);
  if (backdrop.classList) backdrop.classList.remove('is-entering');

  const reduced = prefersReducedMotion();
  const sheet = backdrop.querySelector ? backdrop.querySelector('.sheet') : null;
  const canAnimate = !reduced && !!doc && typeof backdrop.animate === 'function';
  if (!canAnimate) {
    remove();
    return;
  }

  if (backdrop.parentNode) backdrop.parentNode.removeChild(backdrop);
  if (doc && doc.body) doc.body.appendChild(backdrop);
  backdrop.setAttribute('data-exiting', 'true');
  backdrop.style.pointerEvents = 'none';
  backdrop.setAttribute('aria-hidden', 'true');
  backdrop.setAttribute('inert', '');
  try {
    backdrop.inert = true;
  } catch {
    /* 不支持 inert 的环境忽略 */
  }

  const duration = options.duration != null ? options.duration : 200;
  const timing = { duration, easing: 'cubic-bezier(0.2, 0, 1, 1)', fill: 'forwards' };
  const anims = [];
  try {
    anims.push(backdrop.animate([{ opacity: 1 }, { opacity: 0 }], timing));
    if (sheet && typeof sheet.animate === 'function') {
      anims.push(
        sheet.animate(
          [
            { transform: 'translateY(0)', opacity: 1 },
            { transform: 'translateY(24px)', opacity: 0.6 },
          ],
          timing,
        ),
      );
    }
  } catch {
    remove();
    return;
  }

  let done = false;
  let timer = 0;
  const finish = () => {
    if (done) return;
    done = true;
    if (timer && typeof clearTimeout === 'function') clearTimeout(timer);
    remove();
  };
  const withFinished = anims.filter((a) => a && a.finished && typeof a.finished.then === 'function');
  if (withFinished.length) {
    Promise.all(withFinished.map((a) => a.finished.catch(() => null))).then(finish, finish);
  }
  if (typeof setTimeout === 'function') {
    timer = setTimeout(finish, duration + 100);
  } else if (!withFinished.length) {
    finish();
  }
}
