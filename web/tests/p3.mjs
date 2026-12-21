// web/tests/p3.mjs —— P3 验收（node，无需真机）
//
// P3 的三件事：
//   A. 本地 .bin 真正导入：读字节、算 CRC32 与完整性值、能选中、能预检、能拿去刷；
//   B. 刷后回读：刷完读回版本与开关，确认盒子真的活着且新固件生效；
//   C. 断线自动重连：同一台盒子有限次退避重连（在 transport.mjs 的 B8 里覆盖），
//      这里额外确认「内置清单在真机模式下也会加载」这个 P2 遗留问题已修。

import { createRequire } from 'node:module';
import { readFileSync } from 'node:fs';
import { File } from 'node:buffer';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const require = createRequire(import.meta.url);
const HERE = path.dirname(fileURLToPath(import.meta.url));
const WEB = path.join(HERE, '..');

const X = require(path.join(WEB, 'vendor/xtbox-protocol.js'));
globalThis.XTProto = X;

const { createBleTransport } = await import('../src/transport.mjs');
const { createStore } = await import('../src/state.mjs');
const { loadFirmwareBytes } = await import('../src/fwbytes.mjs');

const man = JSON.parse(readFileSync(path.join(WEB, 'fw/manifest.json'), 'utf8'));
const entry0 = man.entries[0];
const EGG_ID = 'mcu_1.1.49_dialcompat_egg';
const bytes0 = new Uint8Array(readFileSync(path.join(WEB, 'fw', entry0.file)));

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

// 清单的 fetch 替身：真机模式下也得加载内置清单
const manifestFetch = async (url) => ({
  ok: true,
  status: 200,
  async json() {
    return man;
  },
  async arrayBuffer() {
    return new ArrayBuffer(0);
  },
  __url: url,
});

function makeFake() {
  const calls = { connects: 0, flashBytes: null, readVersions: 0, readSwitches: 0 };
  let flags = 0x12;
  let version = entry0.version;
  let session = null;

  const BLE = {
    supported: () => true,
    async requestDevice() {
      return { name: 'XiaoteBox-A1', gatt: {} };
    },
    async connect(d, opts) {
      calls.connects += 1;
      session = { __opts: opts, disconnect() {} };
      return session;
    },
  };

  const OTA = {
    async readVersion() {
      calls.readVersions += 1;
      return { ok: true, text: version, isVr4: false, isXd: false };
    },
    async readSettings() {
      return { d: 1, a: 2, u: 3 };
    },
    async readSwitches(sess, onEvent) {
      calls.readSwitches += 1;
      if (onEvent) onEvent({ type: 'switches', mode: 'legacy', flags, authCap: false, licensed: false });
      return {
        ok: true,
        mode: 'legacy',
        flags,
        status: { flags, diag: 0x41, diag2: 0x10, ckGood: 1284 },
        settings: { d: 1, a: 2, u: 3 },
        authCap: false,
        licensed: false,
      };
    },
    async writeSwitches(sess, next) {
      flags = next;
    },
    async flash(sess, bytes, opts, onEvent) {
      calls.flashBytes = bytes;
      onEvent({ type: 'preflight', crcHex: 'DEADBEEF', fwTypeName: 'MCU' });
      onEvent({ type: 'info-ok', totalNumber: 2 });
      onEvent({ type: 'packet-ok', seq: 1, total: 2 });
      onEvent({ type: 'packet-ok', seq: 2, total: 2 });
      onEvent({ type: 'verifying' });
      onEvent({ type: 'done', status: 1, meaning: '校验通过' });
      // 盒子里换成了新固件，版本与开关都变了：刷后回读应当看到这两样
      version = 'MCU_V1.2.00_261210';
      flags = 0x0a;
      return { ok: true };
    },
  };

  return { BLE, OTA, calls, getFlags: () => flags, getSession: () => session };
}

function newStore() {
  const fake = makeFake();
  const holder = {};
  const tx = createBleTransport(
    () => holder.store.getState(),
    (mut) => holder.store.setState(mut),
    (text, level, frame) => holder.store.log(text, level, frame),
    { X, OTA: fake.OTA, BLE: fake.BLE },
  );
  holder.store = createStore({ transport: tx, fetchImpl: manifestFetch });
  return { store: holder.store, fake, tx };
}

// A0. 真机模式下内置清单也会加载（P2 里清单只在 mockTransport 里拉）
{
  const { store } = newStore();
  await new Promise((r) => setTimeout(r, 20));
  const s = store.getState();
  ok('真机模式也加载内置清单', s.firmware.bundledLoaded === true && s.firmware.bundled.length === man.entries.length, `${s.firmware.bundledLoaded}/${s.firmware.bundled.length}`);
  ok('清单加载后默认选中 egg 固件', s.firmware.selected && s.firmware.selected.id === EGG_ID, String(s.firmware.selected && s.firmware.selected.id));
}

// A1. 本地固件真正导入：字节、大小、CRC32、完整性值
const file0 = new File([Buffer.from(bytes0)], 'local_test.bin');
{
  const { store } = newStore();
  const e = await store.actions.importLocal(file0);
  ok('本地条目有 local 标记', e.local === true && e.group === '本地', JSON.stringify({ local: e.local, group: e.group }));
  ok('本地条目 id 带 local: 前缀', e.id === 'local:local_test.bin', e.id);
  ok('本地固件大小等于真实字节数', e.size === bytes0.length, `${e.size}/${bytes0.length}`);
  ok('本地固件 CRC32 与清单一致', e.crcHex === entry0.crcHex, `${e.crcHex}/${entry0.crcHex}`);
  ok('本地固件完整性值与清单一致', e.md5t === entry0.md5t, `${e.md5t}/${entry0.md5t}`);
  ok('本地固件文件头自洽', e.ok === true);
  ok('本地列表里有这一条', store.getState().firmware.local.length === 1);
  ok('导入写了日志', store.getState().logs.entries.some((l) => l.text.includes('导入本地固件')));
}

// A2. 选中本地固件并预检通过
{
  const { store } = newStore();
  const e = await store.actions.importLocal(file0);
  store.actions.selectFirmware(e.id);
  ok('能选中本地固件', store.getState().firmware.selected && store.getState().firmware.selected.id === e.id);
  await store.actions.preflightFirmware();
  const pf = store.getState().firmware.preflight[e.id];
  ok('本地固件预检通过', pf && pf.ok === true, pf ? pf.items.filter((i) => !i.ok).map((i) => i.label).join('；') : '无结果');
  ok('本地预检给出四项结论', pf && pf.items.length === 4, String(pf && pf.items.length));
  ok('本地预检注明没有清单可对', pf && pf.notes.some((n) => n.includes('没有清单')));
}

// A3. 文件头被改坏：导入就标红，且不允许刷
{
  const { store, fake } = newStore();
  const bad = new Uint8Array(bytes0);
  bad[0x258] ^= 0xff; // 改头部长度字段
  const e = await store.actions.importLocal(new File([Buffer.from(bad)], 'bad_len.bin'));
  ok('头部长度不对的文件被标为不可用', e.ok === false);
  store.actions.selectFirmware(e.id);
  store.actions.setFlashAgree(true);
  await store.actions.startFlash();
  ok('不可用的本地文件不会被送去刷写', fake.calls.flashBytes === null);
  ok('不可用时给了中文日志', store.getState().logs.entries.some((l) => l.text.includes('不能刷写')));

  // 预检：同样不通过
  await store.actions.preflightFirmware();
  const pf = store.getState().firmware.preflight[e.id];
  ok('坏文件预检不通过', pf && pf.ok === false);
}

// A4. 刷本地固件：送进引擎的是导入的那份字节；刷后回读版本与开关
{
  const { store, fake } = newStore();
  await store.actions.connect();
  const e = await store.actions.importLocal(file0);
  store.actions.selectFirmware(e.id);
  store.actions.setFlashAgree(true);
  // 没预检时不能开始刷写
  await store.actions.startFlash();
  ok('未预检不能开始刷写', fake.calls.flashBytes === null);
  ok('未预检时写中文日志', store.getState().logs.entries.some((l) => l.text.includes('预检未通过，不能开始刷写')));
  await store.actions.preflightFirmware();
  const beforeVersions = fake.calls.readVersions;
  await store.actions.startFlash();
  const s = store.getState();

  ok('送给引擎的是导入的文件字节', fake.calls.flashBytes && fake.calls.flashBytes.length === bytes0.length);
  let same = !!fake.calls.flashBytes;
  if (same) {
    for (let i = 0; i < bytes0.length; i += 1) {
      if (fake.calls.flashBytes[i] !== bytes0[i]) {
        same = false;
        break;
      }
    }
  }
  ok('字节逐位一致', same);
  ok('刷写完成状态为 done', s.ota.state === 'done', s.ota.state);
  ok('刷后回读到了新版本', s.connection.firmwareVersion === 'MCU_V1.2.00_261210', s.connection.firmwareVersion);
  ok('刷后回读了开关位', s.switches.flags === 0x0a, String(s.switches.flags));
  ok('回读确实又读了版本', fake.calls.readVersions > beforeVersions, `${fake.calls.readVersions}/${beforeVersions}`);
  ok('日志里有回读记录', s.logs.entries.some((l) => l.text.includes('回读版本')));
  ok('完成文案补上了回读确认', /回读/.test(s.ota.message), s.ota.message);
}

// A5. 删除本地固件：清缓存、选中回落到内置
{
  const { store } = newStore();
  await new Promise((r) => setTimeout(r, 20));
  const e = await store.actions.importLocal(file0);
  store.actions.selectFirmware(e.id);
  store.actions.deleteLocal(e.name);
  const s = store.getState();
  ok('本地列表清空', s.firmware.local.length === 0);
  ok('选中回落到默认 egg 固件', s.firmware.selected && s.firmware.selected.id === EGG_ID, String(s.firmware.selected && s.firmware.selected.id));
  let threw = false;
  try {
    await loadFirmwareBytes({ id: e.id, local: true, file: e.name });
  } catch {
    threw = true;
  }
  ok('删掉后字节缓存也没了', threw);
}

// A6. 旧签名 importLocal(name, size) 仍可用，但明确不可刷
{
  const { store } = newStore();
  const e = await store.actions.importLocal('old.bin', 4096);
  ok('旧签名仍能记下条目', e && e.name === 'old.bin' && e.size === 4096);
  ok('旧签名条目标为不可用', e.ok === false);
}

// A7. 同名再导入：覆盖旧条目，不重复
{
  const { store } = newStore();
  await store.actions.importLocal(file0);
  await store.actions.importLocal(file0);
  ok('同名导入覆盖而不是累加', store.getState().firmware.local.length === 1);
  ok('同名导入 id 不变', store.getState().firmware.local[0].id === 'local:local_test.bin');
}

// A8. 空文件 / 太短的文件：不崩，标为不可用
{
  const { store } = newStore();
  const e = await store.actions.importLocal(new File([Buffer.from([1, 2, 3])], 'tiny.bin'));
  ok('太短的文件标为不可用', e.ok === false && e.size === 3);
}

// A9. 复制日志：真的写入剪贴板，而不是只改按钮文案
{
  const { store } = newStore();
  let copied = null;
  const prevDesc = Object.getOwnPropertyDescriptor(globalThis, 'navigator');
  Object.defineProperty(globalThis, 'navigator', {
    value: { clipboard: { writeText: async (text) => { copied = text; } } },
    configurable: true,
  });
  store.log('复制测试日志', 'info', '55 aa');
  const okCopy = await store.actions.copyLog();
  ok('复制日志返回成功', okCopy === true);
  ok('剪贴板收到日志文本', typeof copied === 'string' && copied.includes('复制测试日志') && copied.includes('55 aa'));
  ok('复制后 hasCopied 为 true', store.getState().logs.hasCopied === true);
  if (prevDesc) Object.defineProperty(globalThis, 'navigator', prevDesc);
  else delete globalThis.navigator;
}

console.log(`P3 验收：通过 ${pass} / 失败 ${fails.length}`);
if (fails.length) {
  console.error('失败项：');
  for (const f of fails) console.error(' - ' + f);
  process.exit(1);
}
