// web/src/fwbytes.mjs —— 固件字节的取用与本地预检。
// 网页版拿不到 App 里的 bundle 资源，只能按清单里的 file 名去 fw/ 取；
// 取到之后按与 App 相同的口径自检：文件大小、CRC32、头部长度字段、完整性值、SHA-256。
// 两个传输（mock / ble）共用这一份，保证模拟与真机看到的是同一套结论。

import { firmwareUrl } from './data.mjs';

const cache = new Map();

/** 取固件字节（同一次会话内缓存，重复预检/刷写不重复下载） */
export async function loadFirmwareBytes(fw, { fetchImpl, url } = {}) {
  if (!fw || !fw.file) throw new Error('固件条目缺少 file 字段');
  if (cache.has(fw.id)) return cache.get(fw.id);
  const target = url || firmwareUrl(fw.file);
  const doFetch = fetchImpl || (typeof fetch === 'function' ? fetch : null);
  if (!doFetch) throw new Error('当前环境没有 fetch，取不到固件字节');
  const res = await doFetch(target);
  if (!res.ok) throw new Error(`取固件失败：HTTP ${res.status}（${fw.file}）`);
  const buf = new Uint8Array(await res.arrayBuffer());
  cache.set(fw.id, buf);
  return buf;
}

/** 忘掉缓存（导入本地文件后覆盖同名条目时用） */
export function forgetFirmwareBytes(id) {
  cache.delete(id);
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
 * 本地预检：把清单声明与真实字节逐项对齐。
 * 返回 { ok, items:[{label, expect, actual, ok}], notes:[...] }，直接喂给固件面板/弹层。
 */
export async function verifyFirmware(fw, bytes, X) {
  const proto = X || (typeof globalThis !== 'undefined' ? globalThis.XTProto : null);
  if (!proto || typeof proto.crc32Official !== 'function') throw new Error('协议库未加载，无法算 CRC32');

  const items = [];
  const push = (label, expect, actual, ok) => items.push({ label, expect, actual, ok });

  push('文件大小', String(fw.size), String(bytes.length), bytes.length === fw.size);

  // 头部 0x258（u16 小端）就是文件总长，与 App 侧写固件头时的口径一致
  if (bytes.length >= 0x25a) {
    const hdrLen = bytes[0x258] | (bytes[0x259] << 8);
    push('头部长度字段（0x258）', String(bytes.length), String(hdrLen), hdrLen === bytes.length);
  } else {
    push('头部长度字段（0x258）', String(bytes.length), '文件过短', false);
  }

  // 完整性值：头部 0x25A..0x269 的 16 个 ASCII，不是现算的 MD5
  if (bytes.length >= 0x26a) {
    const md5t = String.fromCharCode(...bytes.slice(0x25a, 0x26a));
    push('完整性值（0x25A..0x269）', String(fw.md5t || ''), md5t, md5t.toUpperCase() === String(fw.md5t || '').toUpperCase());
  } else {
    push('完整性值（0x25A..0x269）', String(fw.md5t || ''), '文件过短', false);
  }

  // CRC32 按官方口径：从偏移 256 起、每 256 字节、首块单独处理，前 256 字节不受保护
  const info = proto.crc32Official(bytes, 256);
  const crcHex = (info.crcData >>> 0).toString(16).toUpperCase().padStart(8, '0');
  push('CRC32', String(fw.crcHex || '').toUpperCase(), crcHex, crcHex === String(fw.crcHex || '').toUpperCase());

  if (fw.sha256) {
    const sha = await sha256Of(bytes);
    push('SHA-256', fw.sha256, sha, sha === fw.sha256);
  }

  const notes = ['CRC32 从偏移 256 起算，前 256 字节不参与（与官方一致）'];
  if (info.unprotectedPrefix) notes.push(`未受保护的前缀：${info.unprotectedPrefix} 字节`);
  notes.push(`预计 ${info.totalNumber} 包（每包 256 字节）`);

  return { ok: items.every((it) => it.ok), items, notes };
}