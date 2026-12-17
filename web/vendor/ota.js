/*
 * ota.js — OTA 刷写引擎（传输层无关，Node / 浏览器通用）
 *
 * 与站点页面 user.html 的 OTA 段行为保持一致，但补齐了它缺的东西：
 *   · 逐包重试可配置（默认 8 次，官方写死 5）
 *   · 包间延时可配置（默认 0，解决安卓 writeWithoutResponse 丢包）
 *   · 刷写前本地 CRC 预校验，且明确提示「前 256 字节不受 CRC 保护」
 *   · 全过程事件回调，供 CLI 打日志 / 页面画进度
 */
(function (root, factory) {
  if (typeof module === 'object' && module.exports) {
    module.exports = factory(require('./xtbox-protocol'));
  } else {
    root.XTOta = factory(root.XTProto);
  }
}(typeof self !== 'undefined' ? self : this, function (X) {
  'use strict';




const DEFAULTS = {
  fwType: 0,
  packetLength: 256,
  retries: 8,
  retryDelayMs: 120,
  interPacketMs: 0,
  infoTimeoutMs: 3000,
  packetTimeoutMs: 3000,
  resultTimeoutMs: 15000,
  startSeq: 1,
};

/**
 * @param session 需实现 request(cmd, sub, frame, keys, timeoutMs, preferOta)
 * @param firmware Uint8Array
 */
async function flash(session, firmware, opts = {}, onEvent = () => {}) {
  const o = Object.assign({}, DEFAULTS, opts);
  const bytes = firmware instanceof Uint8Array ? firmware : new Uint8Array(firmware);
  const info = X.crc32Official(bytes, o.packetLength);
  const crcHex = (info.crcData >>> 0).toString(16).toUpperCase().padStart(8, '0');

  onEvent({
    type: 'preflight',
    info,
    crcHex,
    fwTypeName: X.FW_TYPE[o.fwType] || ('type ' + o.fwType),
    unprotectedPrefix: info.unprotectedPrefix,
  });

  const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

  // ── 1. 进升级模式 ────────────────────────────────────────────────────
  const infoFrame = X.otaInfoFrame(o.fwType, info);
  let infoResp = null, lastErr = null;
  for (let attempt = 1; attempt <= o.retries; attempt++) {
    try {
      infoResp = await session.request(0x72, 0x02, infoFrame, ['114-4', '114-1'], o.infoTimeoutMs, true);
      if (infoResp[0] === 1) break;
      throw new Error('sendInfo 状态=0x' + infoResp[0].toString(16));
    } catch (e) {
      lastErr = e;
      onEvent({ type: 'info-retry', attempt, error: e.message });
      await sleep(o.retryDelayMs);
    }
  }
  if (!infoResp || infoResp[0] !== 1) {
    throw new Error('设备拒绝进入升级模式：' + (lastErr ? lastErr.message : '无应答'));
  }
  onEvent({ type: 'info-ok', totalNumber: info.totalNumber });

  // ── 2. 逐包 ─────────────────────────────────────────────────────────
  let lastResp = null;
  for (let seq = o.startSeq; seq <= info.totalNumber; seq++) {
    const off = (seq - 1) * o.packetLength;
    const chunk = bytes.slice(off, off + o.packetLength);
    const df = X.otaDataFrame(o.fwType, seq, chunk);
    let ok = false;
    for (let attempt = 1; attempt <= o.retries; attempt++) {
      try {
        const r = await session.request(0x72, 0x03, df, ['114-4'], o.packetTimeoutMs, true);
        if (r[0] === 2 || r[0] === 3) throw new Error('设备回报包失败 status=0x' + r[0].toString(16));
        lastResp = r;
        ok = true;
        break;
      } catch (e) {
        onEvent({ type: 'packet-retry', seq, attempt, error: e.message });
        await sleep(o.retryDelayMs);
      }
    }
    if (!ok) {
      const err = new Error(`数据包 #${seq} 连续 ${o.retries} 次失败，已中止（可用 --start-seq ${seq} 续刷）`);
      err.abortSeq = seq;
      onEvent({ type: 'abort', seq, error: err.message });
      throw err;
    }
    onEvent({
      type: 'packet-ok', seq,
      total: info.totalNumber,
      percent: Math.floor((seq / info.totalNumber) * 100),
    });
    if (o.interPacketMs) await sleep(o.interPacketMs);
  }

  // ── 3. 等校验 ───────────────────────────────────────────────────────
  onEvent({ type: 'verifying' });
  try {
    const res = await session.request(0x72, 0x04, X.otaResultFrame(), ['114-4'], o.resultTimeoutMs, true);
    if (res && (res[0] === 2 || res[0] === 3)) {
      throw new Error(X.otaResultMeaning(res[0]) + `（status=0x${res[0].toString(16)}）`);
    }
    onEvent({ type: 'done', status: res ? res[0] : null, meaning: X.otaResultMeaning(res ? res[0] : 1) });
    return { ok: true, info, result: res };
  } catch (e) {
    // 官方页面接受「最后一包 0x00 + 超时」作为成功（盒子已重启，应答收不到）
    const benign = lastResp && lastResp[0] === 0 && /超时|断开|未就绪|连接已断开/.test(String(e.message));
    if (benign) {
      onEvent({ type: 'done-reboot', message: '盒子未回报校验结果，已按「正在重启」处理' });
      return { ok: true, info, reboot: true };
    }
    throw e;
  }
}

/** 读 144/1 的设置（covert 写入/查询要复用 D/A/U 字节） */
async function readSettings(session) {
  try {
    const sd = await session.request(0x90, 0x01, X.buildFrame(0x90, 0x01, []), ['144-1'], 2500, false);
    const p = Array.prototype.slice.call(sd);
    return {
      raw: p,
      D: p[2], A: p[3],
      apTime: p[4], apNumber: p[5], U: p[6], X: p[7],
      driversSeat: p[7] === undefined ? 0 : (p[7] >> 6) & 0x03,
    };
  } catch (e) {
    return null;
  }
}

/**
 * 授权握手 / 设备激活同步（移植自新版 user.html 的 swSilentSyncDevice）。
 *
 * 新版固件（2026-11-30 起）读状态页时 rsv 带 authCap / licensed 位：
 *   · authCap=false  → 老固件，根本不会走到这里（调用方应先提示升级固件）
 *   · authCap=true, licensed=false → 需要向服务端换签名并写回盒子完成激活
 *
 * ⚠ 本部署没有服务端。要做激活，必须显式传入 activateUrl —— 那是 niumark 原站
 * 的 /xtbox-auth/activate（需要 k + sessionToken + 已绑定设备）。不传就跳过，
 * 并在结果里标记 needsActivation，让页面提示用户。
 *
 * @param session      BLE 会话
 * @param opts.activateUrl  激活接口绝对地址（如 https://niumark.cn/xtbox-auth/activate）
 * @param opts.creds         {k, sessionToken, hwHash, hwHashLegacy, hwTraits}
 * @param opts.settings      144/1 读到的设置（含 driversSeat）
 * @param onEvent            事件回调（licensed / activation-needed / activation-failed）
 */
async function activateDevice(session, opts, onEvent = () => {}) {
  opts = opts || {};
  const settings = opts.settings || {};
  const hex = (a) => Array.prototype.map.call(a, (b) => (b & 0xFF).toString(16).padStart(2, '0')).join(' ');

  // 1) 读芯片 UID（144/0 隐道）
  const uidPay = await session.request(0x90, 0x00, X.swBuildAuthUidFrame(settings), ['144-0'], 2500, false);
  const uidRep = X.swDecodeAuthReply(Array.prototype.slice.call(uidPay || []));
  if (!uidRep || !uidRep.ok || uidRep.kind !== 'uid' || !uidRep.uidHex) {
    throw new Error('读取芯片 UID 失败：' + ((uidRep && uidRep.reason) || '无应答'));
  }
  onEvent({ type: 'uid', uidHex: uidRep.uidHex });

  // 2) 换签名（需要服务端；没配置就上报 needsActivation 并中止）
  if (!opts.activateUrl || !opts.creds || !opts.creds.sessionToken) {
    onEvent({ type: 'activation-needed', uidHex: uidRep.uidHex, reason: '未配置激活服务' });
    const e = new Error('需要在线激活服务（未配置 activateUrl / sessionToken）');
    e.code = 'NO_ACTIVATOR';
    throw e;
  }
  const body = Object.assign({}, opts.creds, { mcuUid: uidRep.uidHex });
  let resp, data;
  try {
    resp = await fetch(opts.activateUrl, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(body),
    });
    data = await resp.json().catch(function () { return {}; });
  } catch (netErr) {
    onEvent({ type: 'activation-failed', reason: '网络错误：' + netErr.message });
    const e = new Error('激活请求失败：' + netErr.message); e.code = 'SYNC_SRV_ERR'; throw e;
  }
  if (!resp.ok || !data || !data.ok || typeof data.sigHex !== 'string' || data.sigHex.length !== 128) {
    onEvent({ type: 'activation-failed', code: (data && data.code) || '', reason: (data && data.msg) || '激活被拒' });
    const e = new Error((data && data.msg) || '激活失败'); e.code = (data && data.code) || 'SYNC_SRV_ERR'; throw e;
  }
  const sigBytes = [];
  for (let si = 0; si < 64; si++) sigBytes.push(parseInt(data.sigHex.slice(si * 2, si * 2 + 2), 16) & 0xFF);

  // 3) 13 × 5 字节分块回写
  for (let ci = 0; ci < 13; ci++) {
    const chunk = sigBytes.slice(ci * 5, ci * 5 + 5);
    const ckPay = await session.request(0x90, 0x00, X.swBuildAuthChunkFrame(settings, ci, chunk), ['144-0'], 2000, false);
    const ckRep = X.swDecodeAuthReply(Array.prototype.slice.call(ckPay || []));
    if (!ckRep || !ckRep.ok || ckRep.kind !== 'chunk' || ckRep.idx !== ci) {
      onEvent({ type: 'activation-failed', reason: '分块 ' + ci + ' 写入失败' });
      const e = new Error('签名分块 ' + ci + ' 写入失败'); e.code = 'SYNC_WRITE_ERR'; throw e;
    }
  }

  // 4) 提交
  const cmPay = await session.request(0x90, 0x00, X.swBuildAuthCommitFrame(settings), ['144-0'], 4000, false);
  const cmRep = X.swDecodeAuthReply(Array.prototype.slice.call(cmPay || []));
  if (!cmRep || !cmRep.ok || cmRep.kind !== 'commit' || cmRep.rc !== 0) {
    onEvent({ type: 'activation-failed', reason: '提交失败 rc=' + (cmRep && cmRep.rc) });
    const e = new Error('激活提交失败 rc=' + (cmRep && cmRep.rc)); e.code = 'SYNC_COMMIT_ERR'; throw e;
  }

  onEvent({ type: 'licensed' });
  return { ok: true, uidHex: uidRep.uidHex };
}

async function readSwitches(session, onEvent = () => {}) {
  const reasons = {};

  // 页数自适应：先读第 0 页问固件报几页，再按实际页数读完。
  // 老固件报 4，0x370 侦察版报 5。硬编码 4 会在新固件上少读一页（丢 epas），
  // 硬编码 5 会在老固件上因 p[3]!==5 整条失败。
  async function readAllPages(queryFn, tag) {
    const p0 = await queryFn(0);
    const first = X.decodePage(Array.prototype.slice.call(p0 || []));
    if (!first.ok) { reasons[tag] = first.reason || '页 0 解码失败'; return null; }
    const n = first.pages;
    const pages = [first];
    for (let page = 1; page < n; page++) {
      const pay = await queryFn(page);
      const pg = X.decodePage(Array.prototype.slice.call(pay || []));
      if (!pg.ok || pg.page !== page) { reasons[tag] = pg.reason || ('页号不符 ' + page); return null; }
      pages.push(pg);
    }
    return pages;
  }

  // A. v5.1 隐道：144/0 查询，每页一次
  try {
    const st = await readSettings(session);
    const pages = await readAllPages(
      (page) => session.request(0x90, 0x00, X.swCovertQueryFrame(page, st || {}), ['144-0'], 2200, false),
      'covert');
    if (pages) {
      const img = X.imageFromPages(pages);
      const s = img && X.decodeStatus(img);
      if (s && s.ok) {
        const pg0 = pages[0];
        const authCap = !!(pg0 && pg0.authCap), licensed = !!(pg0 && pg0.licensed);
        onEvent({ type: 'switches', mode: 'covert', flags: s.flags, authCap, licensed, epas: s.epas });
        return { ok: true, mode: 'covert', flags: s.flags, status: s, settings: st, authCap, licensed };
      }
      reasons.covert = (s && s.reason) || '镜像无效';
    }
  } catch (e) { reasons.covert = e.message; }

  // B. legacy 0x82/0x02
  try {
    const pages = await readAllPages(
      (page) => session.request(0x82, 0x02, X.swQueryFrame(page), ['144-0'], 2200, false),
      'legacy');
    if (pages) {
      const img = X.imageFromPages(pages);
      const s = img && X.decodeStatus(img);
      if (s && s.ok) {
        const pg0 = pages[0];
        const authCap = !!(pg0 && pg0.authCap), licensed = !!(pg0 && pg0.licensed);
        onEvent({ type: 'switches', mode: 'legacy', flags: s.flags, authCap, licensed, epas: s.epas });
        return { ok: true, mode: 'legacy', flags: s.flags, status: s, authCap, licensed };
      }
      reasons.legacy = (s && s.reason) || '镜像无效';
    }
  } catch (e) { reasons.legacy = e.message; }

  return { ok: false, reasons };
}

/** 写开关：covert 走 144/0 隐道，legacy 走 0x82/0x01 */
async function writeSwitches(session, flags, mode, settings) {
  flags = flags & X.FLAG_ALL;
  if (mode === 'covert') {
    await session.request(0x90, 0x00, X.swCovertSaveFrame(flags, settings || {}), ['144-0'], 2500, false)
      .catch(() => {});
  } else {
    await session.write(X.swSetFrame(flags), false);
  }
  await new Promise((r) => setTimeout(r, 260));
}

/** 读 MCU 版本串（114/1 的 ACK 里 payload[1..] 是 ASCII；也可能是 XD 健康串） */
async function readVersion(session) {
  try {
    const pay = await session.request(0x72, 0x00, X.otaVersionFrame(0), ['114-1'], 2500, true);
    const p = Array.prototype.slice.call(pay);
    let s = '';
    for (let i = 0; i < p.length; i++) {
      const c = p[i];
      if (c >= 32 && c < 127) s += String.fromCharCode(c);
    }
    return { ok: true, raw: p, text: s, isXd: /^XD/.test(s), isVr: X.isVrVersion(s), isVr4: X.isVr4Version(s) };
  } catch (e) {
    return { ok: false, error: e.message };
  }
}

return { flash, readSwitches, writeSwitches, readSettings, readVersion, activateDevice, DEFAULTS };}));
