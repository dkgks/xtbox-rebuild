// web/src/dom-patch.mjs —— 增量 DOM morph：把新 HTML 就地合入现有 DOM。
// 目标：保留节点身份（CSS 过渡、焦点、滚动位置、<details> 展开态、拖拽中的弹层），
// 而不是每次状态更新都 root.innerHTML = ... 整棵替换。

const KEY_ATTRS = ['id', 'data-testid', 'data-sheet', 'data-tab', 'data-key'];

/** 稳定的节点键：按优先级取 id / data-testid / data-sheet / data-tab / data-key */
function keyOf(node) {
  if (!node || node.nodeType !== 1 || typeof node.getAttribute !== 'function') return null;
  for (const name of KEY_ATTRS) {
    if (node.hasAttribute(name)) {
      const value = node.getAttribute(name);
      if (value !== null && value !== '') return `${name}:${value}`;
    }
  }
  return null;
}

function sameKind(a, b) {
  if (!a || !b) return false;
  if (a.nodeType !== b.nodeType) return false;
  if (a.nodeType === 1) {
    return a.tagName === b.tagName || a.tagName.toUpperCase() === b.tagName.toUpperCase();
  }
  return true;
}

function inputType(el) {
  return (el.getAttribute('type') || 'text').toLowerCase();
}

/** 正在编辑的文本控件：不要用新 HTML 覆盖用户已经敲进去的值 */
function shouldPreserveValue(el, active) {
  if (!active || active !== el) return false;
  if (el.tagName === 'TEXTAREA' || el.tagName === 'SELECT') return true;
  if (el.tagName !== 'INPUT') return false;
  const type = inputType(el);
  return type !== 'checkbox' && type !== 'radio' && type !== 'file';
}

function syncAttributes(oldEl, newEl, active, dragging) {
  const preserveValue = shouldPreserveValue(oldEl, active);
  const preserveSelect =
    !!active && active.tagName === 'SELECT' && oldEl.tagName === 'OPTION' &&
    oldEl.closest && oldEl.closest('select') === active;
  const newAttrs = new Map();
  for (const attr of Array.from(newEl.attributes)) newAttrs.set(attr.name, attr.value);

  for (const attr of Array.from(oldEl.attributes)) {
    const name = attr.name;
    if (newAttrs.has(name)) continue;
    // 拖拽中的弹层：不要动它的内联 style / class，也不要摘掉拖拽标记
    if (dragging && (name === 'class' || name === 'style' || name === 'data-dragging')) continue;
    if (preserveValue && (name === 'value' || name === 'selected')) continue;
    if (preserveSelect && name === 'selected') continue;
    // 用户手动展开的 details：不要因为新 HTML 没写 open 就收起
    if (oldEl.tagName === 'DETAILS' && name === 'open' && oldEl.open) continue;
    // 入场动画类由 app 自己用 animationend / 定时器摘掉，morph 不抢着删
    if (name === 'class' && oldEl.classList && oldEl.classList.contains('is-entering')) continue;
    oldEl.removeAttribute(name);
    if (name === 'inert') {
      try { oldEl.inert = false; } catch { /* 不支持 inert 的环境忽略 */ }
    } else if (name === 'disabled') {
      try { oldEl.disabled = false; } catch { /* 非表单控件忽略 */ }
    }
  }

  for (const [name, value] of newAttrs) {
    if (dragging && (name === 'class' || name === 'style')) continue;
    if (preserveValue && (name === 'value' || name === 'selected')) continue;
    if (preserveSelect && name === 'selected') continue;
    if (oldEl.tagName === 'INPUT' && inputType(oldEl) === 'file' && name === 'value') continue;
    if (name === 'class') {
      let nextValue = value;
      if (oldEl.classList && oldEl.classList.contains('is-entering') && !newEl.classList.contains('is-entering')) {
        nextValue = value ? `${value} is-entering` : 'is-entering';
      }
      if (oldEl.getAttribute('class') !== nextValue) oldEl.setAttribute('class', nextValue);
      continue;
    }
    if (oldEl.getAttribute(name) !== value) oldEl.setAttribute(name, value);
    if (name === 'inert') {
      try { oldEl.inert = true; } catch { /* 不支持 inert 的环境忽略 */ }
    } else if (name === 'disabled') {
      try { oldEl.disabled = true; } catch { /* 非表单控件忽略 */ }
    }
  }
}

/** 属性同步完成后，再同步表单控件的活属性（value / checked / selected / disabled / inert） */
function syncFormProperties(oldEl, newEl, active) {
  if ('disabled' in oldEl) {
    const want = newEl.hasAttribute('disabled');
    if (oldEl.disabled !== want) oldEl.disabled = want;
  }
  if ('inert' in oldEl) {
    const want = newEl.hasAttribute('inert');
    if (oldEl.inert !== want) oldEl.inert = want;
  }

  if (oldEl.tagName === 'INPUT') {
    const type = inputType(oldEl);
    if (type === 'file') return;
    if (active === oldEl && type !== 'checkbox' && type !== 'radio') return;
    if (type === 'checkbox' || type === 'radio') {
      const wantChecked = newEl.hasAttribute('checked');
      if (oldEl.checked !== wantChecked) oldEl.checked = wantChecked;
      return;
    }
    const wantValue = newEl.hasAttribute('value') ? newEl.getAttribute('value') : '';
    if (oldEl.value !== wantValue) oldEl.value = wantValue;
  } else if (oldEl.tagName === 'TEXTAREA') {
    if (active === oldEl) return;
    const wantValue = newEl.value != null ? newEl.value : newEl.textContent;
    if (oldEl.value !== wantValue) oldEl.value = wantValue;
  } else if (oldEl.tagName === 'SELECT') {
    if (active === oldEl) return;
    const wantValue = newEl.value;
    if (oldEl.value !== wantValue) oldEl.value = wantValue;
  } else if (oldEl.tagName === 'OPTION') {
    if (active && active.tagName === 'SELECT' && oldEl.closest && oldEl.closest('select') === active) return;
    const wantSelected = newEl.hasAttribute('selected');
    if (oldEl.selected !== wantSelected) oldEl.selected = wantSelected;
  }
}

function morphElement(oldEl, newEl, active, doc) {
  const dragging = oldEl.getAttribute('data-dragging') === 'true';
  const wasDetailsOpen = oldEl.tagName === 'DETAILS' && !!oldEl.open;
  syncAttributes(oldEl, newEl, active, dragging);
  // 聚焦中的 textarea 的文本子节点就是用户当前输入，不能覆盖
  if (!(oldEl.tagName === 'TEXTAREA' && active === oldEl)) {
    morphChildren(oldEl, newEl, active, doc);
  }
  if (wasDetailsOpen) oldEl.open = true;
  syncFormProperties(oldEl, newEl, active);
  return oldEl;
}

function morphNode(oldNode, newNode, active, doc) {
  if (oldNode.nodeType === 1) return morphElement(oldNode, newNode, active, doc);
  if (oldNode.nodeType === 3 || oldNode.nodeType === 8) {
    if (oldNode.nodeValue !== newNode.nodeValue) oldNode.nodeValue = newNode.nodeValue;
    return oldNode;
  }
  const replacement = doc.importNode(newNode, true);
  if (oldNode.parentNode) oldNode.parentNode.replaceChild(replacement, oldNode);
  return replacement;
}

function morphChildren(parent, newParent, active, doc) {
  const oldKids = Array.from(parent.childNodes);
  const newKids = Array.from(newParent.childNodes);
  if (!oldKids.length && !newKids.length) return;

  const keyedOld = new Map();
  oldKids.forEach((node, i) => {
    const k = keyOf(node);
    if (!k) return;
    let list = keyedOld.get(k);
    if (!list) {
      list = [];
      keyedOld.set(k, list);
    }
    list.push(i);
  });

  const usedOld = new Set();
  const matches = new Array(newKids.length).fill(-1);
  let cursor = 0;

  for (let ni = 0; ni < newKids.length; ni++) {
    const newKid = newKids[ni];
    const key = keyOf(newKid);
    let found = -1;
    let replace = false;

    if (key && keyedOld.has(key)) {
      const candidates = keyedOld.get(key);
      let diff = -1;
      for (const oi of candidates) {
        if (usedOld.has(oi)) continue;
        if (sameKind(oldKids[oi], newKid)) {
          found = oi;
          break;
        }
        if (diff === -1) diff = oi;
      }
      if (found === -1 && diff !== -1) {
        // 同一个键但标签换了：删旧建新
        usedOld.add(diff);
        replace = true;
      }
    }

    if (found === -1 && !replace) {
      // 无键或键没匹配上：按标签/位置匹配未使用的旧节点（跳过有键的旧节点）
      for (let oi = cursor; oi < oldKids.length; oi++) {
        if (usedOld.has(oi)) continue;
        const oldKid = oldKids[oi];
        if (keyOf(oldKid) !== null) continue;
        if (sameKind(oldKid, newKid)) {
          found = oi;
          break;
        }
      }
    }

    if (replace) {
      matches[ni] = -2;
    } else if (found >= 0) {
      matches[ni] = found;
      usedOld.add(found);
      if (found >= cursor) cursor = found + 1;
    }
  }

  const targetNodes = new Array(newKids.length);
  for (let ni = 0; ni < newKids.length; ni++) {
    const m = matches[ni];
    if (m >= 0) targetNodes[ni] = morphNode(oldKids[m], newKids[ni], active, doc);
    else targetNodes[ni] = newKids[ni];
  }

  const kept = new Set();
  for (const m of matches) if (m >= 0) kept.add(m);

  for (let oi = oldKids.length - 1; oi >= 0; oi--) {
    if (kept.has(oi)) continue;
    const node = oldKids[oi];
    if (node.parentNode === parent) parent.removeChild(node);
  }

  let ref = parent.firstChild;
  for (let ni = 0; ni < targetNodes.length; ni++) {
    const node = targetNodes[ni];
    if (node === ref) {
      ref = ref.nextSibling;
    } else {
      parent.insertBefore(node, ref);
    }
  }
  while (ref) {
    const next = ref.nextSibling;
    parent.removeChild(ref);
    ref = next;
  }
}

/** 把 html 增量合入 root 的现有子树，而不是替换整棵 DOM */
export function patch(root, html) {
  if (!root) return;
  const doc = root.ownerDocument || (typeof document !== 'undefined' ? document : null);
  if (!doc) return;
  const template = doc.createElement('template');
  template.innerHTML = html == null ? '' : String(html);
  const active = doc.activeElement || null;
  morphChildren(root, template.content, active, doc);
}
