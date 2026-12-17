// web/src/fwbytes.mjs —— 固件字节的取用与本地预检。
// 网页版拿不到 App 里的 bundle 资源：内置固件按清单里的 file 名去 fw/ 取，
// 本地固件由导入弹层读入内存（同一会话有效）。
// 取到之后按与 App 相同的口径自检：文件大小、头部长度字段、完整性值、CRC32、SHA-256。
// 两个传输（mock / ble）共用这一份，保证模拟与真机看到的是同一套结论。

import { firmwareUrl } from './data.mjs';

const cache = new Map(); // fw.id -> Uint8Array（内置与本地都放这里）

/** 记下一份通过「导入本地固件」读进来的字节；同名覆盖 */
export function putLocalBytes(id, bytes) {
  const u8 = bytes instanceof Uint8Array ? bytes : new Uint8Array(bytes);
  cache.set(id, u8);
  return u8;
}

/** 删除本地固件的字节（删条目时一起清掉） */
export function removeLocalBytes(id) {
  cache.delete(id);
}

/** 忘掉缓存（覆盖同名条目时用） */
export function forgetFirmwareBytes(id) {
  cache.delete(id);
}

/** 取固件字节（同一次会话内缓存，重复预检/刷写不重复下载） */
export async function loadFirmwareBytes(fw, { fetchImpl, url } = {}) {
  if (!fw || !fw.id) throw new Error('固件条目缺少 id');
  if (cache.has(fw.id)) return cache.get(fw.id);
  if (fw.local) throw new Error('本地固件的文件内容不在内存里了，请重新导入');
  if (!fw.file) throw new Error('固件条目缺少 file 字段');
  const target = url || firmwareUrl(fw.file);
  const doFetch = fetchImpl || (typeof fetch === 'function' ? fetch : null);
  if (!doFetch) throw new Error('当前环境没有 fetch，取不到固件字节');
  const res = await doFetch(target);
  if (!res.ok) throw new Error(`取固件失败：HTTP ${res.status}（${fw.file}）`);
  const buf = new Uint8Array(await res.arrayBuffer());
  cache.set(fw.id, buf);
  return buf;
}

function hex(bytes) {
  let s = '';
  for (const b of bytes) s += b.toString(16).padStart(2, '0');
  return s;
}

async function sha256Of(bytes) {
  const subtle = typeof globalThis !== 'undefined' && globalThis.crypto && globalThis.crypto.subtle;
  if (subtle) {
    const d = await subtle.digest('SHA-256', bytes);
    return hex(new Uint8Array(d));
  }
  const { createHash } = await import('node:crypto');
  return createHash('sha256').update(bytes).digest('hex');
}

/**
 * 只看字节本身能读出的事实（不依赖清单）：大小、0x258 长度字段、0x25A..0x269 完整性值、CRC32。
 * 导入本地固件时用它填列表里显示的一行摘要。
 */
export function inspectFirmware(bytes, proto) {
  const X = proto || (typeof globalThis !== 'undefined' ? globalThis.XTProto : null);
  const size = bytes.length;
  const hdrLen = size >= 0x25a ? bytes[0x258] | (bytes[0x259] << 8) : -1;
  const md5t = size >= 0x26a ? String.fromCharCode(...bytes.slice(0x25a, 0x26a)) : '';
  let crcHex = '';
  if (X && typeof X.crc32Official === 'function') {
    crcHex = (X.crc32Official(bytes, 256).crcData >>> 0).toString(16).toUpperCase().padStart(8, '0');
  }
  return { size, hdrLen, md5t, crcHex, ok: size >= 0x26a && hdrLen === size };
}

/**
 * 本地预检：把清单声明与真实字节逐项对齐。
 * 返回 { ok, items:[{label, expect, actual, ok}], notes:[...] }，直接喂给固件面板/弹层。
 */
export async function verifyFirmware(fw, bytes, X) {
  const proto = X || (typeof globalThis !== 'undefined' ? globalThis.XTProto : null);
  if (!proto || typeof proto.crc32Official !== 'function') throw new Error('协议库未加载，无法算 CRC32');

  const items = [];
  const push = (label, expect, actual, ok) => items.push({ label, expect, actual, ok });
  const size = bytes.length;
  const hdrLen = size >= 0x25a ? bytes[0x258] | (bytes[0x259] << 8) : -1;
  const md5t = size >= 0x26a ? String.fromCharCode(...bytes.slice(0x25a, 0x26a)) : '';
  const crcHex = (proto.crc32Official(bytes, 256).crcData >>> 0).toString(16).toUpperCase().padStart(8, '0');
  const notes = [];

  if (fw.local) {
    // 本地文件没有清单可比对：看头部是否自洽、值是否成形状
    push('文件大小', `${hdrLen >= 0 ? hdrLen : '—'} 字节（0x258 字段）`, `${size} 字节`, hdrLen === size);
    push('完整性值（0x25A..0x269）', '16 位十六进制', md5t || '缺失', /^[0-9A-Fa-f]{16}$/.test(md5t));
    push('CRC32', '现场计算', crcHex, true);
    const shaLocal = await sha256Of(bytes);
    push('SHA-256', '现场计算', shaLocal, true);
    notes.push('本地文件没有清单记录可核对，只校验文件头自洽与各项数值的形状');
    notes.push('CRC32 从偏移 256 起算，前 256 字节不参与（与官方一致）');
    notes.push(`预计 ${Math.ceil(size / 256)} 包（每包 256 字节）`);
    return { ok: items.every((it) => it.ok), items, notes };
  }

  push('文件大小', String(fw.size), String(size), size === fw.size);
  push('头部长度字段（0x258）', String(size), String(hdrLen), hdrLen === size);
  push(
    '完整性值（0x25A..0x269）',
    String(fw.md5t || ''),
    md5t || '缺失',
    !!md5t && md5t.toUpperCase() === String(fw.md5t || '').toUpperCase(),
  );
  push('CRC32', String(fw.crcHex || '').toUpperCase(), crcHex, crcHex === String(fw.crcHex || '').toUpperCase());

  if (fw.sha256) {
    const sha = await sha256Of(bytes);
    push('SHA-256', fw.sha256, sha, sha === fw.sha256);
  }

  notes.push('CRC32 从偏移 256 起算，前 256 字节不参与（与官方一致）');
  notes.push(`预计 ${Math.ceil(size / 256)} 包（每包 256 字节）`);

  return { ok: items.every((it) => it.ok), items, notes };
}