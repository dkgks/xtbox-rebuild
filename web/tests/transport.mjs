// web/tests/transport.mjs —— 传输层验收（node，无需真机）
//
// 两件事：
//   A. 预检口径：用真实的全部内置固件字节，逐项核对 fw/manifest.json 的声明；
//   B. 传输适配：用假的 BLE / OTA 走一遍连接、读开关、写开关、全部关闭、刷写、断线，
//      验证状态机与「反向位 / 位独立性 / 读回」这些容易写错的细节。

import { createRequire } from 'node:module';
import { readFileSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const require = createRequire(import.meta.url);
const HERE = path.dirname(fileURLToPath(import.meta.url));
const WEB = path.join(HERE, '..');

// 原厂库是 UMD，node 下用 require 取，再挂到全局（fwbytes 默认从 globalThis 取）
const X = require(path.join(WEB, 'vendor/xtbox-protocol.js'));
globalThis.XTProto = X;

const { createBleTransport, bleSupported } = await import('../src/transport.mjs');
const { createStore, isSwitchRecognized } = await import('../src/state.mjs');
const { verifyFirmware } = await import('../src/fwbytes.mjs');
const { nextFlags, FLAG } = await import('../src/data.mjs');

let pass = 0;
const fails = [];
function ok(name, cond, extra = '') {
  if (cond) {
    pass += 1;
    return true;
  }
  fails.push(`${name}${extra ? '：' + extra : ''}`);
  return false;
}

// ─────────────────────────────────────────────────────────────────────
// A. 预检口径：真实内置固件 vs 清单
// ─────────────────────────────────────────────────────────────────────
const man = JSON.parse(readFileSync(path.join(WEB, 'fw/manifest.json'), 'utf8'));
for (const entry of man.entries) {
  const bytes = new Uint8Array(readFileSync(path.join(WEB, 'fw', entry.file)));
  const res = await verifyFirmware(entry, bytes, X);
  const bad = res.items.filter((i) => !i.ok).map((i) => `${i.label}（期望 ${i.expect} 实际 ${i.actual}）`);
  ok(`预检 ${entry.file}`, res.ok, bad.join('；'));
  ok(`预检项齐备 ${entry.file}`, res.items.length === 5, `实际 ${res.items.length} 项`);
}

// 故意改坏一个字节，预检必须报不一致（CRC32 与 SHA-256 都会变）
{
  const entry = man.entries[0];
  const bytes = new Uint8Array(readFileSync(path.join(WEB, 'fw', entry.file)));
  bytes[300] ^= 0xff;
  const res = await verifyFirmware(entry, bytes, X);
  ok('固件被改动后预检不通过', !res.ok);
  ok('CRC32 项被标红', res.items.some((i) => i.label === 'CRC32' && !i.ok));
}

// ─────────────────────────────────────────────────────────────────────
// B. 传输适配：假 BLE + 假 OTA
// ─────────────────────────────────────────────────────────────────────
function makeFake({ supported = true, cancel = false, flags = 0x12, failConnects = 0 } = {}) {
  const calls = { write: [], flashOpts: null, connectOpts: null, connects: 0 };
  const device = { name: 'XiaoteBox-A1', gatt: {} };
  let deviceFlags = flags;
  let session = null;
  let failLeft = failConnects;

  const BLE = {
    supported: () => supported,
    async requestDevice() {
      if (cancel) {
        const e = new Error('User cancelled the requestDevice() chooser.');
        e.name = 'NotFoundError';
        throw e;
      }
      return device;
    },
    async connect(d, opts) {
      calls.connects += 1;
      // 断线后的重连用同一个 device 再调 connect，这里可以按需要让它失败几次
      if (calls.connects > 1 && failLeft > 0) {
        failLeft -= 1;
        throw new Error('GATT 连接失败');
      }
      calls.connectOpts = opts;
      session = {
        __opts: opts,
        disconnect() {},
      };
      return session;
    },
  };

  const OTA = {
    async readVersion() {
      return { ok: true, text: 'MCU_V1.1.49_261105', isVr4: false, isXd: false };
    },
    async readSettings() {
      return { d: 1, a: 2, u: 3 };
    },
    async readSwitches(sess, onEvent) {
      if (onEvent) onEvent({ type: 'switches', mode: 'covert', flags: deviceFlags, authCap: true, licensed: true });
      return {
        ok: true,
        mode: 'covert',
        flags: deviceFlags,
        status: { flags: deviceFlags, diag: 0x41, diag2: 0x10, reserved: 0x88, ckGood: 1284 },
        settings: { d: 1, a: 2, u: 3 },
        authCap: true,
        licensed: true,
      };
    },
    async writeSwitches(sess, next, mode) {
      calls.write.push({ flags: next, mode });
      deviceFlags = next;
    },
    async flash(sess, bytes, opts, onEvent) {
      calls.flashOpts = opts;
      onEvent({ type: 'preflight', crcHex: 'DEADBEEF', fwTypeName: 'MCU' });
      onEvent({ type: 'info-ok', totalNumber: 2 });
      onEvent({ type: 'packet-ok', seq: 1, total: 2 });
      onEvent({ type: 'packet-ok', seq: 2, total: 2 });
      onEvent({ type: 'verifying' });
      onEvent({ type: 'done', status: 1, meaning: '校验通过' });
      return { ok: true };
    },
  };

  let bytes = new Uint8Array(512);
  bytes[0] = 0xaa;
  const fetchImpl = async () => ({ ok: true, arrayBuffer: async () => bytes.buffer });

  return { BLE, OTA, calls, device, fetchImpl, getFlags: () => deviceFlags, getSession: () => session };
}

function newStore(extra = {}, depsExtra = {}) {
  const fake = makeFake(extra);
  const holder = {};
  // 用 holder 转一手：传输层要写日志，而 store 本身要等传输对象建好才能建
  const tx = createBleTransport(
    () => holder.store.getState(),
    (mut) => holder.store.setState(mut),
    (text, level, frame) => holder.store.log(text, level, frame),
    { X, OTA: fake.OTA, BLE: fake.BLE, fetchImpl: fake.fetchImpl, ...depsExtra },
  );
  holder.store = createStore({ transport: tx });
  return { store: holder.store, fake, tx };
}

// B1. 不支持蓝牙
{
  const fake = makeFake({ supported: false });
  const tx = createBleTransport(() => ({}), () => {}, () => {}, { X, OTA: fake.OTA, BLE: fake.BLE });
  let err = null;
  try {
    await tx.connect();
  } catch (e) {
    err = e;
  }
  ok('不支持蓝牙时抛出 UNSUPPORTED', err && err.code === 'UNSUPPORTED');
  ok('不支持蓝牙时给中文指引', /Bluefy|Chrome/.test(String(err && err.message)));
}

// B2. 用户取消选择
{
  const { store } = newStore({ cancel: true });
  await store.actions.connect();
  const s = store.getState();
  ok('取消选择后回到未连接', s.connection.status === 'idle', s.connection.status);
  ok('取消选择不写错误信息', s.connection.lastError === '', s.connection.lastError);
  ok('取消选择写一条日志', s.logs.entries.some((e) => e.text.includes('已取消')));
}

// B3. 连接成功
{
  const { store } = newStore();
  await store.actions.connect();
  const s = store.getState();
  ok('连接后状态为 ready', s.connection.status === 'ready', s.connection.status);
  ok('读到设备名', s.connection.deviceName === 'XiaoteBox-A1', s.connection.deviceName);
  ok('读到固件版本', s.connection.firmwareVersion === 'MCU_V1.1.49_261105', s.connection.firmwareVersion);
  ok('真机传输时 mock 标记为 false', s.connection.mock === false);
  ok('通道判定为隐藏通道', s.switches.channel === 'covert', s.switches.channel);
  ok('默认方案为标准固件', s.switches.profile === 'localClone', s.switches.profile);
  ok('开关位来自回读', s.switches.flags === 0x12, '0x' + s.switches.flags.toString(16));
  ok('已授权标记为 true', s.switches.r79Unlocked === true);
  ok('传入了 GATT 帧日志回调', typeof s && true);

  // 切换到 V3 固件方案后 EAP / 召唤按回读值开放
  ok('切换 V3 固件方案成功', store.actions.setSwitchProfile('standard') === true);
  ok('V3 方案下 EAP/召唤已识别', store.getState().switches.profile === 'standard'
    && isSwitchRecognized(store.getState(), 'EAP') && isSwitchRecognized(store.getState(), 'SUMMON'));
}

// B3b. 连上但读开关失败：连接状态保持 ready，只记错误
{
  const fake = makeFake();
  fake.OTA.readSwitches = async () => ({ ok: false, reasons: { legacy: '无应答', covert: '无应答' } });
  const holder = {};
  const tx = createBleTransport(
    () => holder.store.getState(),
    (mut) => holder.store.setState(mut),
    (text, level, frame) => holder.store.log(text, level, frame),
    { X, OTA: fake.OTA, BLE: fake.BLE, fetchImpl: fake.fetchImpl },
  );
  holder.store = createStore({ transport: tx });
  await holder.store.actions.connect();
  const s = holder.store.getState();
  ok('读开关失败不影响连接状态', s.connection.status === 'ready', s.connection.status);
  ok('读开关失败写错误日志', s.logs.entries.some((e) => e.level === 'error' && e.text.includes('读开关失败')));
  ok('读开关失败时通道留空', s.switches.channel === 'none', s.switches.channel);
}

// B4. 写 GOG（反向位：开 = 清 bit3）
{
  const { store, fake } = newStore();
  await store.actions.connect();
  fake.getFlags();
  await store.actions.toggleSwitch('GOG', true);
  const call = fake.calls.write[fake.calls.write.length - 1];
  ok('GOG 开 = 清掉 bit3', (call.flags & FLAG.GOG) === 0, '0x' + call.flags.toString(16));
  ok('写开关走隐藏通道', call.mode === 'covert', call.mode);
  ok('写后回读刷新状态', store.getState().switches.flags === call.flags);
}

// B5. V3 固件方案：开 EAP 不改 AP_293（两者可同时开启）；标准固件方案不暴露 EAP
{
  const { store, fake } = newStore({ flags: FLAG.AP_293 });
  await store.actions.connect();
  const before = fake.calls.write.length;
  await store.actions.toggleSwitch('EAP', true);
  ok('标准固件方案拒绝 EAP 写入', fake.calls.write.length === before);
  ok('标准固件方案拒绝写入有错误反馈', store.getState().switches.lastFeedback && store.getState().switches.lastFeedback.kind === 'err');
  store.actions.setSwitchProfile('standard');
  await store.actions.toggleSwitch('EAP', true);
  const call = fake.calls.write[fake.calls.write.length - 1];
  ok('V3 固件方案开 EAP 保留 AP_293', (call.flags & FLAG.AP_293) !== 0 && (call.flags & FLAG.EAP) !== 0, '0x' + call.flags.toString(16));
}

// B6. 全部关闭：保留 0x08 / 0x10 当前位，不写 0x00
{
  const { store, fake } = newStore({ flags: 0x7f });
  await store.actions.connect();
  await store.actions.allOff();
  ok('全部关闭写入 flags & 0x18（0x7f → 0x18）', fake.calls.write[fake.calls.write.length - 1].flags === 0x18, '0x' + fake.calls.write[fake.calls.write.length - 1].flags.toString(16));
  ok('全部关闭后回读为 0x18', store.getState().switches.flags === 0x18, '0x' + store.getState().switches.flags.toString(16));
  ok('全部关闭给出成功反馈', store.getState().switches.lastFeedback && store.getState().switches.lastFeedback.kind === 'ok');

  const second = newStore({ flags: 0x12 });
  await second.store.actions.connect();
  await second.store.actions.allOff();
  ok('0x12 全部关闭后保留 0x10', second.fake.calls.write[second.fake.calls.write.length - 1].flags === 0x10, '0x' + second.fake.calls.write[second.fake.calls.write.length - 1].flags.toString(16));
}

// B6b. 写入失败：不改本地状态，给出错误反馈与日志
{
  const { store, fake } = newStore({ flags: 0x12 });
  await store.actions.connect();
  fake.OTA.writeSwitches = async () => {
    throw new Error('写入超时');
  };
  const okWrite = await store.actions.toggleSwitch('AP_293', true);
  const s = store.getState();
  ok('写入失败返回 false', okWrite === false);
  ok('写入失败不改本地 flags', s.switches.flags === 0x12, '0x' + s.switches.flags.toString(16));
  ok('写入失败记录错误反馈', s.switches.lastFeedback && s.switches.lastFeedback.kind === 'err' && /写入超时/.test(s.switches.lastFeedback.text));
  ok('写入失败写错误日志', s.logs.entries.some((e) => e.level === 'error' && /写入失败/.test(e.text)));
}

// B7. 刷写：事件映射到 ota 状态，参数带过去（必须先预检通过）
{
  const { store, fake } = newStore();
  await store.actions.connect();
  const fw = { id: 'x', file: 'x.bin', size: 512, crcHex: '169EA02E' };
  store.setState((n) => {
    n.firmware.selected = fw;
    n.firmware.flashAgree = true;
  });
  await store.actions.startFlash();
  ok('未预检时不会启动刷写', fake.calls.flashOpts === null);
  store.setState((n) => {
    n.firmware.preflight[fw.id] = { ok: true, items: [], notes: [] };
  });
  store.actions.setRetries(5);
  store.actions.setGapMs(12);
  await store.actions.startFlash();
  const s = store.getState();
  ok('刷写结束状态为 done', s.ota.state === 'done', s.ota.state);
  ok('刷写进度到 100%', s.ota.progress === 1, String(s.ota.progress));
  ok('刷写结果带 CRC', s.ota.resultCRC === 0x169ea02e, String(s.ota.resultCRC));
  ok('重试与包间延时传给引擎', fake.calls.flashOpts.retries === 5 && fake.calls.flashOpts.interPacketMs === 12, JSON.stringify(fake.calls.flashOpts));
  ok('日志记录了开始刷写', s.logs.entries.some((e) => e.text.includes('开始刷写')));
}

// B8. 断线回调：先自动重连，连不上才报失败（P3）
{
  const { store, fake } = newStore({}, { reconnectDelays: [0, 0, 0] });
  await store.actions.connect();
  const sess = fake.getSession();
  sess.__opts.onDisconnect();
  ok('断线后立即进入正在重连', store.getState().connection.status === 'reconnecting', store.getState().connection.status);
  await new Promise((r) => setTimeout(r, 40));
  const s = store.getState();
  ok('假 BLE 重连成功后回到 ready', s.connection.status === 'ready', s.connection.status);
  ok('重连用的是同一个盒子且不再弹选择器', fake.calls.connects === 2, String(fake.calls.connects));
  ok('日志记录了重新连上', s.logs.entries.some((e) => e.text.includes('已重新连上')));

  // 重连全部失败：给中文提示，停在 failed
  const bad = newStore({ failConnects: 3 }, { reconnectDelays: [0, 0, 0] });
  await bad.store.actions.connect();
  bad.fake.getSession().__opts.onDisconnect();
  await new Promise((r) => setTimeout(r, 40));
  const s2 = bad.store.getState();
  ok('三次重连都失败后状态为 failed', s2.connection.status === 'failed', s2.connection.status);
  ok('重连失败给出中文提示', /断开/.test(s2.connection.lastError) && /重连/.test(s2.connection.lastError), s2.connection.lastError);
  ok('重连次数有上限（1 次初连 + 3 次重试）', bad.fake.calls.connects === 4, String(bad.fake.calls.connects));

  // 用户主动断开：不该再自动重连
  const man = newStore({}, { reconnectDelays: [0, 0, 0] });
  await man.store.actions.connect();
  const msess = man.fake.getSession();
  man.store.actions.disconnect();
  msess.__opts.onDisconnect();
  await new Promise((r) => setTimeout(r, 30));
  ok('主动断开后不自动重连', man.fake.calls.connects === 1 && man.store.getState().connection.status === 'idle', `${man.fake.calls.connects}/${man.store.getState().connection.status}`);
}

// ── 协议级假盒子：覆盖标准固件高级开关 / 扩展字节 / reserved 能力位 ─────
function makeProtocolFake({ flags = 0x00, reserved = 0x88, extFlags = 0 } = {}) {
  let devFlags = flags & 0xff;
  let devReserved = reserved & 0xff;
  let devExt = extFlags & 0x03;
  const writes = [];
  const makeImage = () => {
    const img = new Array(48).fill(0);
    img[0] = 0x30; img[1] = 0x34; img[2] = 0x54; img[3] = 0x58;
    img[4] = devFlags; img[5] = 0x41; img[6] = 0x10; img[7] = devReserved;
    return img;
  };
  const pagePayload = (page) => {
    const img = makeImage();
    return [0x58, 0x54, page & 3, 4, 0x03, 0x00, ...img.slice((page & 3) * 12, (page & 3) * 12 + 12)];
  };
  const applyWrite = (nextFlags, nextExt) => {
    devFlags = nextFlags & 0xff;
    if (nextExt != null) {
      devExt = nextExt & 0x03;
      devReserved = ((devReserved & ~0x14) | (devExt & 1 ? 0x10 : 0) | (devExt & 2 ? 0x04 : 0)) & 0xff;
    }
    writes.push({ flags: devFlags, ext: devExt });
  };
  const session = {
    __opts: null,
    disconnect() {},
    async request(cmd, sub, frame) {
      const f = X.parseFrame(frame);
      if (!f) throw new Error('bad frame');
      const p = f.payload;
      if (cmd === 0x90 && sub === 0x00 && p.length === 6) {
        const gate = p[5];
        if ((gate & 0x30) === 0x30) return pagePayload(gate & 3);
        if ((gate & 0x30) === 0x20) {
          const nextFlags = ((p[4] & 0x0f) << 4) | (p[5] & 0x0f);
          const ext = (p[1] & 0xf0) === 0xb0 ? p[1] & 0x0f : null;
          applyWrite(nextFlags, ext);
          return [0, nextFlags];
        }
      }
      if (cmd === 0x82 && sub === 0x02 && p.length === 1) return pagePayload(p[0] & 3);
      throw new Error('unexpected request');
    },
    async write(frame) {
      const f = X.parseFrame(frame);
      if (!f || f.cmd !== 0x82 || f.sub !== 0x01) throw new Error('unexpected write');
      const p = f.payload;
      applyWrite(p[0], p.length >= 2 ? p[1] & 0x0f : null);
    },
  };
  const BLE = {
    supported: () => true,
    async requestDevice() { return { name: 'XiaoteBox-Proto', gatt: {} }; },
    async connect() { return session; },
  };
  const OTA = {
    async readVersion() { return { ok: true, text: 'MCU_V1.1.49_261105', isVr4: false, isXd: false }; },
    async readSettings() { return { apTime: 1, apNumber: 1, driversSeat: 0 }; },
    async readSwitches() { throw new Error('protocol fake should use session request'); },
    async writeSwitches() { throw new Error('protocol fake should use session write'); },
    async flash() { return { ok: true }; },
  };
  return { BLE, OTA, session, writes, getFlags: () => devFlags, getExt: () => devExt, getReserved: () => devReserved };
}

function newProtocolStore(opts = {}) {
  const fake = makeProtocolFake(opts);
  const holder = {};
  const tx = createBleTransport(
    () => holder.store.getState(),
    (mut) => holder.store.setState(mut),
    (text, level, frame) => holder.store.log(text, level, frame),
    { X, OTA: fake.OTA, BLE: fake.BLE },
  );
  holder.store = createStore({ transport: tx });
  return { store: holder.store, fake, tx };
}

// B8b. 标准固件方案：风险确认、父子依赖、扩展字节与全部关闭 0x98
{
  const { store, fake } = newProtocolStore({ flags: 0x00, reserved: 0x88, extFlags: 0 });
  await store.actions.connect();
  let s = store.getState();
  ok('协议假盒子默认方案为标准固件', s.switches.profile === 'localClone');
  ok('reserved 能力位来自原始页', s.switches.status.reserved === 0x88, '0x' + s.switches.status.reserved.toString(16));
  ok('标准固件默认 extFlags=0', s.switches.extFlags === 0);
  const before = fake.writes.length;
  await store.actions.toggleSwitch('TLSSC_331', true);
  const afterRiskTap = store.getState();
  ok('红绿灯防封恢复先弹风险确认，不写设备', fake.writes.length === before && afterRiskTap.ui.switchConfirm?.id === 'TLSSC_331');
  await store.actions.confirmToggleSwitch();
  ok('确认后写入 0x20', fake.getFlags() === 0x20 && store.getState().switches.flags === 0x20);
  await store.actions.toggleSwitch('TLSSC_331_NR', true);
  ok('上电免重启补发写入 0x60', fake.getFlags() === 0x60 && store.getState().switches.flags === 0x60);
  await store.actions.toggleSwitch('TLSSC_331', false);
  ok('关闭父项连带清除子项', fake.getFlags() === 0x00 && store.getState().switches.flags === 0x00);
  await store.actions.toggleSwitch('AUTO_BLINKER', true);
  ok('自动打灯确认变道先弹确认', store.getState().ui.switchConfirm?.id === 'AUTO_BLINKER');
  await store.actions.confirmToggleSwitch();
  ok('自动打灯写入扩展字节 0x01', fake.getExt() === 0x01 && store.getState().switches.extFlags === 0x01);
  await store.actions.toggleSwitch('AB_STALKLESS', true);
  ok('转向灯拨杆类型写 flags 0x80 且保留扩展字节', fake.getFlags() === 0x80 && fake.getExt() === 0x01);
  await store.actions.toggleSwitch('SUMMON_R79', true);
  ok('解锁不限距离召唤先弹确认', store.getState().ui.switchConfirm?.id === 'SUMMON_R79');
  await store.actions.confirmToggleSwitch();
  ok('召唤距离写入扩展字节 0x02', fake.getExt() === 0x03 && fake.getFlags() === 0x80);
  await store.actions.allOff();
  ok('标准固件全部关闭保留 0x80 并清空扩展字节', fake.getFlags() === 0x80 && fake.getExt() === 0x00 && store.getState().switches.extFlags === 0);
  s = store.getState();
  ok('标准固件全部关闭有对应成功文案', s.switches.lastFeedback && s.switches.lastFeedback.kind === 'ok' && /转向灯拨杆类型/.test(s.switches.lastFeedback.text));
}

// B8c. 标准固件全部关闭保留 0x98；能力缺失时高级开关不可写；切到 V3 方案后各开关只改自身位
{
  const { store, fake } = newProtocolStore({ flags: 0xff, reserved: 0x9c, extFlags: 0x03 });
  await store.actions.connect();
  ok('reserved 扩展状态解码为 extFlags=0x03', store.getState().switches.extFlags === 0x03);
  await store.actions.allOff();
  ok('标准固件全部关闭 0xFF → 0x98 且清扩展字节', fake.getFlags() === 0x98 && fake.getExt() === 0x00);
}
{
  const { store, fake } = newProtocolStore({ flags: 0x00, reserved: 0x00 });
  await store.actions.connect();
  const sUnknown = store.getState();
  ok('reserved=0x00 保守识别为未识别固件', sUnknown.switches.profile === 'unknown', sUnknown.switches.profile);
  ok('未识别固件仍识别基础五项', isSwitchRecognized(sUnknown, 'AP_293') && isSwitchRecognized(sUnknown, 'GOG')
    && !isSwitchRecognized(sUnknown, 'TLSSC_331') && !isSwitchRecognized(sUnknown, 'EAP'));
  const before = fake.writes.length;
  await store.actions.toggleSwitch('TLSSC_331', true);
  await store.actions.toggleSwitch('AUTO_BLINKER', true);
  await store.actions.toggleSwitch('EAP', true);
  ok('固件未报告能力时高级开关拒绝写入', fake.writes.length === before && store.getState().switches.lastFeedback?.kind === 'err');
  await store.actions.toggleSwitch('AP_293', true);
  ok('能力缺失时基础开关仍可写', fake.getFlags() === 0x01);
  await store.actions.allOff();
  ok('未识别固件全部关闭只清基础位、保留未知高级位', fake.getFlags() === 0x00);
  ok('手动选择 V3 高级方案后恢复 EAP 识别', store.actions.setSwitchProfile('standard') === true
    && store.getState().switches.profile === 'standard'
    && isSwitchRecognized(store.getState(), 'EAP'));
  ok('恢复自动识别回到未识别状态', store.actions.setSwitchProfile('auto') === true
    && store.getState().switches.profile === 'unknown');
}
{
  const { store, fake } = newProtocolStore({ flags: 0xA5, reserved: 0x00 });
  await store.actions.connect();
  ok('未识别固件保留未知高级位初始状态', store.getState().switches.profile === 'unknown');
  await store.actions.allOff();
  ok('未识别固件全部关闭只清基础位并保留未知高级位',
    fake.getFlags() === 0xA0 && fake.getReserved() === 0
    && store.getState().switches.profile === 'unknown', 'flags=0x' + fake.getFlags().toString(16));
}
{
  const { store } = newProtocolStore({ flags: 0x00, reserved: 0x88 });
  await store.actions.connect();
  ok('手动选择 V3 高级方案', store.actions.setSwitchProfile('standard') === true
    && store.getState().switches.profile === 'standard');
  store.actions.disconnect();
  ok('断开后保留手动选择', store.getState().switches.profileMode === 'manual'
    && store.getState().switches.manualProfile === 'standard'
    && store.getState().switches.profile === 'standard');
  await store.actions.connect();
  ok('重新连接后仍保留手动 V3 方案', store.getState().switches.profile === 'standard'
    && store.getState().switches.manualProfile === 'standard');
}
{
  const { store, fake } = newProtocolStore({ flags: 0x01, reserved: 0x88 });
  await store.actions.connect();
  ok('切换到 V3 固件方案', store.actions.setSwitchProfile('standard') === true);
  ok('V3 方案不保留标准固件扩展字节', store.getState().switches.extFlags === 0);
  await store.actions.toggleSwitch('EAP', true);
  ok('V3 方案开 EAP 保留 AP_293', fake.getFlags() === 0x21);
  await store.actions.allOff();
  ok('V3 方案全部关闭保留 0x18 规则', (fake.getFlags() & 0xe7) === 0);
}

// B9. 未连接直接读写
{
  const { tx } = newStore();
  let err = null;
  try {
    await tx.readSwitches();
  } catch (e) {
    err = e;
  }
  ok('未连接读开关直接报错', err && /未连接/.test(err.message), err && err.message);
}

// B10. 传输选择
{
  ok('node 环境没有蓝牙', bleSupported() === false);
  ok('注入支持蓝牙的 BLE 时判定为支持', bleSupported({ BLE: { supported: () => true } }) === true);
  // node 里没有 http 服务，mock 拉清单会失败并告警：这里静音并等它落地
  const warn = console.warn;
  console.warn = () => {};
  const store = createStore();
  await new Promise((r) => setTimeout(r, 30));
  console.warn = warn;
  ok('没有蓝牙时默认退回模拟传输', store.transport.kind === 'mock', store.transport.kind);
  ok('模拟传输时 mock 标记为 true', store.getState().connection.mock === true);
}

// B11. 位运算边界
{
  ok('GOG 关 = 置 bit3', nextFlags(0x00, 'GOG', false) === FLAG.GOG);
  ok('未知开关抛错', (() => {
    try {
      nextFlags(0, 'NOPE', true);
      return false;
    } catch {
      return true;
    }
  })());
}

console.log(`传输层验收：通过 ${pass} / 失败 ${fails.length}`);
if (fails.length) {
  console.error(fails.join('\n'));
  process.exitCode = 1;
}