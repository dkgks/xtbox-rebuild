// web/src/state.mjs —— 单页状态与动作。
// 传输有两套：真实 Web Bluetooth（transport.mjs）与模拟（本文件 mockTransport）。
// 默认按浏览器能力选：支持蓝牙走真机，否则退回模拟（页头会写明「模拟传输」）；
// 加 ?mock=1 可强制模拟。面板与外壳不区分两者。

import { FLAG, nextFlags, FW_MANIFEST_URL } from './data.mjs';
import { createBleTransport, bleSupported } from './transport.mjs';
import {
  loadFirmwareBytes,
  verifyFirmware,
  inspectFirmware,
  putLocalBytes,
  removeLocalBytes,
} from './fwbytes.mjs';

const BLE_LINK = '3fc5b87c-bcc1-11ee-a506-0242ac120002';

/** 初始状态：与 Swift 引擎的 @Published 字段一一对应（字段名保持英文，值是界面用的中文） */
export function initialState() {
  return {
    connection: {
      status: 'idle', // idle | scanning | connecting | discovering | ready | failed
      deviceName: '',
      firmwareVersion: '',
      maxWriteLength: 20,
      lastError: '',
      mock: true,
      serviceUuid: BLE_LINK,
    },
    switches: {
      flags: 0,
      intentFlags: 0,
      channel: 'none', // none | v5 | covert | legacy
      support: 'unknown', // unknown | v3 | full
      isVr4: false,
      isR3b: false,
      status: null,
      pendingSwitch: null,
      isReading: false,
      readStage: '',
      allOffBusy: false,
      r79Unlocked: false,
      feedback: {}, // id -> idle | busy | ok | mismatch | failed
    },
    firmware: {
      bundled: [],
      bundledLoaded: false,
      bundledVerified: 0,
      selected: null,
      preflight: {}, // id -> { ok, items:[{label, expect, actual, ok}], notes:[...] }
      local: [], // { name, size, ok }
      flashAgree: false,
      flashRetries: 8,
      flashGapMs: 0,
    },
    ota: {
      state: 'idle', // idle | entering | flashing | verifying | rebooting | done | failed
      progress: 0,
      message: '',
      failed: false,
      resultCRC: null,
      resultPayloadLength: 0,
      dangerBlocked: 0,
      checksumMismatch: 0,
      writeBackpressure: 0,
    },
    logs: {
      mode: 'summary', // summary | detailed
      follow: true,
      hasCopied: false,
      entries: [],
      detailOpen: false,
    },
    ui: {
      tab: 'connection',
      sheet: null, // selection | preflight | options | file | share | null
      v3Confirm: false,
    },
  };
}

function now() {
  const d = new Date();
  const p = (n) => String(n).padStart(2, '0');
  return `${p(d.getHours())}:${p(d.getMinutes())}:${p(d.getSeconds())}`;
}

function clone(o) {
  return typeof structuredClone === 'function' ? structuredClone(o) : JSON.parse(JSON.stringify(o));
}

/** 默认传输：能蓝牙就用真机，否则退回模拟；?mock=1 强制模拟 */
function pickTransport(getState, setState, log) {
  let forcedMock = false;
  try {
    if (typeof location !== 'undefined' && location.search) {
      const q = new URLSearchParams(location.search);
      forcedMock = q.get('mock') === '1' || q.get('transport') === 'mock';
    }
  } catch {
    /* 没有 location（node 环境）就当没强制 */
  }
  if (!forcedMock && bleSupported()) return createBleTransport(getState, setState, log);
  return mockTransport(getState, setState);
}

export function createStore({ state, transport, fetchImpl, manifestUrl } = {}) {
  let s = state || initialState();
  const subs = new Set();
  const tx = transport || pickTransport(getState, setState, log);
  // 页头与连接面板靠这个字段区分「模拟传输 / 真机」
  s.connection.mock = tx.kind !== 'ble';

  // 内置固件清单与传输无关：模拟与真机都要加载。
  // P2 之前这一步只在 mockTransport 里做，真机模式下清单一直是空的。
  async function loadBundledManifest() {
    const doFetch = fetchImpl || (typeof fetch === 'function' ? fetch : null);
    if (!doFetch) return;
    try {
      const res = await doFetch(manifestUrl || FW_MANIFEST_URL, { cache: 'no-cache' });
      if (!res.ok) throw new Error(`清单 HTTP ${res.status}`);
      const man = await res.json();
      const entries = Array.isArray(man && man.entries) ? man.entries : [];
      setState((n) => {
        n.firmware.bundled = entries.map((e) => ({ ...e, bundled: true }));
        n.firmware.bundledLoaded = true;
        n.firmware.bundledVerified = entries.length;
        if (!n.firmware.selected) n.firmware.selected = n.firmware.bundled[0] || null;
      });
    } catch (e) {
      setState((n) => {
        n.firmware.bundledLoaded = false;
      });
      if (typeof console !== 'undefined') console.warn('加载固件清单失败：', (e && e.message) || e);
    }
  }
  // node 测试没有页面环境，未注入 fetchImpl 时不自动加载，避免相对 URL 报错
  const hasBrowserEnv = typeof location !== 'undefined' && typeof document !== 'undefined';
  if (fetchImpl || hasBrowserEnv) loadBundledManifest();

  function getState() {
    return s;
  }

  function setState(mut) {
    const next = clone(s);
    mut(next);
    s = next;
    for (const fn of subs) fn(s);
  }

  function subscribe(fn) {
    subs.add(fn);
    return () => subs.delete(fn);
  }

  function log(text, level = 'info', frame = '') {
    setState((n) => {
      n.logs.entries.push({ time: now(), level, text, frame });
      if (n.logs.entries.length > 400) n.logs.entries.splice(0, n.logs.entries.length - 400);
    });
  }

  const actions = {
    setTab(tab) {
      setState((n) => {
        n.ui.tab = tab;
      });
    },
    openSheet(route) {
      setState((n) => {
        n.ui.sheet = route;
      });
    },
    closeSheet() {
      setState((n) => {
        n.ui.sheet = null;
      });
    },
    logDetail(open) {
      setState((n) => {
        n.logs.detailOpen = !!open;
      });
    },

    // ── 连接 ──────────────────────────────────────────────────────────
    async connect() {
      setState((n) => {
        n.connection.status = 'scanning';
        n.connection.lastError = '';
      });
      log('开始选择盒子…');
      try {
        await tx.connect();
      } catch (e) {
        // 用户在选择器里点了取消：回到未连接，不算失败
        if (e && e.code === 'CANCELLED') {
          setState((n) => {
            n.connection.status = 'idle';
            n.connection.lastError = '';
          });
          log('已取消选择盒子');
          return;
        }
        setState((n) => {
          n.connection.status = 'failed';
          n.connection.lastError = String(e && e.message ? e.message : e);
        });
        log(`连接失败：${e && e.message ? e.message : e}`, 'error');
      }
    },
    disconnect() {
      tx.disconnect();
      setState((n) => {
        n.connection.status = 'idle';
        n.connection.deviceName = '';
        n.connection.firmwareVersion = '';
        n.switches.status = null;
        n.switches.flags = 0;
        n.switches.intentFlags = 0;
        n.switches.channel = 'none';
        n.switches.support = 'unknown';
      });
      log('已断开连接');
    },

    // ── 开关 ──────────────────────────────────────────────────────────
    async refreshSwitches() {
      if (s.connection.status !== 'ready') return;
      setState((n) => {
        n.switches.isReading = true;
        n.switches.readStage = '读取开关状态';
      });
      try {
        await tx.readSwitches();
      } finally {
        setState((n) => {
          n.switches.isReading = false;
          n.switches.readStage = '';
        });
      }
    },
    async toggleSwitch(id, on) {
      setState((n) => {
        n.switches.pendingSwitch = id;
        n.switches.feedback[id] = 'busy';
      });
      try {
        await tx.writeSwitch(id, on);
      } finally {
        setState((n) => {
          n.switches.pendingSwitch = null;
        });
      }
    },
    async allOff() {
      setState((n) => {
        n.switches.allOffBusy = true;
      });
      try {
        await tx.allOff();
      } finally {
        setState((n) => {
          n.switches.allOffBusy = false;
        });
      }
    },
    confirmV3(ok) {
      setState((n) => {
        n.ui.v3Confirm = false;
        if (ok) {
          n.switches.support = 'v3';
          n.switches.channel = 'v5';
        }
      });
      if (ok) log('已确认该固件支持 V3 能力，按位点亮 EAP / 召唤');
    },

    // ── 固件与刷写 ────────────────────────────────────────────────────
    /** 取字节并逐项核对清单：大小 / 头部长度 / 完整性值 / CRC32 / SHA-256 */
    async preflightFirmware() {
      const fw = s.firmware.selected;
      if (!fw) return;
      try {
        if (typeof tx.preflight !== 'function') throw new Error('当前传输不支持预检');
        await tx.preflight(fw);
      } catch (e) {
        const msg = String(e && e.message ? e.message : e);
        setState((n) => {
          n.firmware.preflight[fw.id] = { ok: false, items: [], notes: [`预检失败：${msg}`] };
        });
        log(`预检失败：${msg}`, 'error');
      }
    },
    selectFirmware(id) {
      setState((n) => {
        n.firmware.selected =
          n.firmware.bundled.find((f) => f.id === id) ||
          n.firmware.local.find((f) => f.id === id) ||
          null;
        n.firmware.flashAgree = false;
      });
    },
    setFlashAgree(v) {
      setState((n) => {
        n.firmware.flashAgree = !!v;
      });
    },
    setRetries(v) {
      setState((n) => {
        n.firmware.flashRetries = Math.max(1, Math.min(20, Number(v) || 1));
      });
    },
    setGapMs(v) {
      setState((n) => {
        n.firmware.flashGapMs = Math.max(0, Math.min(100, Number(v) || 0));
      });
    },
    /**
     * 导入本地固件。
     * 新签名：importLocal(file) —— file 是 File-like（有 name / size / arrayBuffer()），会真读字节；
     * 旧签名 importLocal(name, size) 仍保留，但只记名字与大小、标为不可刷。
     */
    async importLocal(fileOrName, sizeArg) {
      const file =
        typeof fileOrName === 'string'
          ? { name: fileOrName, size: sizeArg, arrayBuffer: null }
          : fileOrName;
      const name = (file && file.name) || '未命名.bin';
      const id = `local:${name}`;
      let bytes = null;
      if (file && typeof file.arrayBuffer === 'function') {
        try {
          bytes = new Uint8Array(await file.arrayBuffer());
        } catch (e) {
          log(`读取本地固件失败：${name}（${(e && e.message) || e}）`, 'error');
        }
      }
      let entry;
      if (bytes && bytes.length >= 0x26a) {
        const X = typeof globalThis !== 'undefined' ? globalThis.XTProto : null;
        const info = inspectFirmware(bytes, X);
        putLocalBytes(id, bytes);
        entry = {
          id,
          name,
          file: name,
          label: name,
          group: '本地',
          local: true,
          size: bytes.length,
          crcHex: info.crcHex,
          md5t: info.md5t,
          version: '',
          sha256: '',
          ok: info.ok,
        };
      } else {
        entry = {
          id,
          name,
          file: name,
          label: name,
          group: '本地',
          local: true,
          size: bytes ? bytes.length : (file && file.size) || 0,
          crcHex: '',
          md5t: '',
          version: '',
          sha256: '',
          ok: false,
        };
      }
      setState((n) => {
        n.firmware.local = [...n.firmware.local.filter((f) => f.id !== id), entry];
        delete n.firmware.preflight[id];
      });
      log(`导入本地固件：${name}（${entry.size} 字节${entry.ok ? '' : '，文件头未通过自检'}）`);
      return entry;
    },
    deleteLocal(name) {
      const id = String(name).startsWith('local:') ? String(name) : `local:${name}`;
      removeLocalBytes(id);
      setState((n) => {
        n.firmware.local = n.firmware.local.filter((f) => f.name !== name && f.id !== id);
        delete n.firmware.preflight[id];
        if (n.firmware.selected && n.firmware.selected.id === id) {
          n.firmware.selected = n.firmware.bundled[0] || null;
          n.firmware.flashAgree = false;
        }
      });
      log(`已删除本地固件：${name}`);
    },
    async startFlash() {
      const fw = s.firmware.selected;
      if (!fw || !s.firmware.flashAgree) return;
      if (fw.local && fw.ok === false) {
        log('这个本地固件的文件头没通过自检，不能刷写', 'error');
        return;
      }
      setState((n) => {
        n.ota.state = 'entering';
        n.ota.progress = 0;
        n.ota.failed = false;
        n.ota.message = '正在进入升级模式';
      });
      await tx.flash(fw);
    },

    // ── 日志 ──────────────────────────────────────────────────────────
    setLogMode(mode) {
      setState((n) => {
        n.logs.mode = mode;
      });
    },
    setFollow(v) {
      setState((n) => {
        n.logs.follow = !!v;
      });
    },
    copyLog() {
      setState((n) => {
        n.logs.hasCopied = true;
      });
      log('日志已复制到剪贴板');
    },
    openShare() {
      setState((n) => {
        n.ui.sheet = 'share';
      });
    },
  };

  return { getState, setState, subscribe, actions, transport: tx, log };
}

/**
 * 模拟传输：按真实时序推进状态，只为界面开发与自动化测试服务。
 * P2 换成 Web Bluetooth 实现时，接口（connect/disconnect/readSwitches/writeSwitch/allOff/flash）不变。
 */
export function mockTransport(getState, setState, { speed = 1 } = {}) {
  const wait = (ms) => new Promise((r) => setTimeout(r, ms / speed));
  let flashing = false;

  // 固件清单由 createStore 统一加载（与传输无关），这里不再重复拉取。

  return {
    kind: 'mock',
    async connect() {
      setState((n) => {
        n.connection.status = 'connecting';
      });
      await wait(220);
      setState((n) => {
        n.connection.status = 'discovering';
        n.connection.deviceName = 'XiaoteBox-A1（模拟）';
      });
      await wait(260);
      setState((n) => {
        n.connection.status = 'ready';
        n.connection.firmwareVersion = 'MCU_V1.1.49_261105';
        n.connection.maxWriteLength = 20;
        n.switches.channel = 'v5';
        n.switches.support = 'full';
        n.switches.isVr4 = false;
        n.switches.flags = 0x02 | 0x10;
        n.switches.intentFlags = n.switches.flags;
        n.switches.status = sampleStatus(n.switches.flags);
      });
      await this.readSwitches();
    },
    disconnect() {
      flashing = false;
    },
    async readSwitches() {
      await wait(180);
      setState((n) => {
        n.switches.status = sampleStatus(n.switches.flags);
        n.switches.intentFlags = n.switches.flags;
      });
    },
    async writeSwitch(id, on) {
      await wait(160);
      if (FLAG[id] == null) throw new Error(`未知开关 ${id}`);
      setState((n) => {
        // 反向位与互斥规则只写在 data.mjs 的 nextFlags 里，真机与模拟共用
        const next = nextFlags(n.switches.flags, id, on);
        n.switches.flags = next;
        n.switches.intentFlags = next;
        n.switches.status = sampleStatus(next);
        n.switches.feedback[id] = 'ok';
      });
    },
    async allOff() {
      await wait(220);
      setState((n) => {
        n.switches.flags = 0;
        n.switches.intentFlags = 0;
        n.switches.status = sampleStatus(0);
      });
    },
    /** 预检不连盒子：字节来自 fw/，校验口径与真机传输完全一样 */
    async preflight(fw) {
      const bytes = await loadFirmwareBytes(fw);
      const res = await verifyFirmware(fw, bytes);
      setState((n) => {
        n.firmware.preflight[fw.id] = res;
      });
      return res;
    },
    async flash(fw) {
      if (flashing) return;
      flashing = true;
      const total = Math.ceil(fw.size / 256);
      try {
        setState((n) => {
          n.ota.state = 'entering';
          n.ota.message = `进入升级模式（${total} 包）`;
        });
        await wait(600);
        for (let i = 1; i <= total; i++) {
          if (!flashing) throw new Error('已中断');
          if (total <= 40 || i % Math.ceil(total / 40) === 0 || i === total) {
            setState((n) => {
              n.ota.state = 'flashing';
              n.ota.progress = i / total;
              n.ota.message = `写入第 ${i} / ${total} 包`;
            });
            await wait(12);
          }
        }
        setState((n) => {
          n.ota.state = 'verifying';
          n.ota.message = '等待盒子校验';
        });
        await wait(500);
        setState((n) => {
          n.ota.state = 'done';
          n.ota.progress = 1;
          n.ota.message = '刷写完成';
          n.ota.resultCRC = parseInt(fw.crcHex, 16);
          n.ota.resultPayloadLength = fw.size;
        });
      } catch (e) {
        setState((n) => {
          n.ota.state = 'failed';
          n.ota.failed = true;
          n.ota.message = String(e && e.message ? e.message : e);
        });
      } finally {
        flashing = false;
      }
    },
  };
}

/** 合成一份开关状态镜像（结构同 vendor decodeStatus 的输出） */
export function sampleStatus(flags) {
  const bit = (v, m) => !!(v & m);
  return {
    flags,
    flagsBits: {
      AP_293: bit(flags, FLAG.AP_293),
      TLSSC_3FD: bit(flags, FLAG.TLSSC_3FD),
      DND: bit(flags, FLAG.DND),
      GOG: bit(flags, FLAG.GOG),
      GOG_GATE: bit(flags, FLAG.GOG_GATE),
      EAP: bit(flags, FLAG.EAP),
      AUTOPARK: bit(flags, FLAG.EAP),
      SUMMON: bit(flags, FLAG.SUMMON),
    },
    diag: 0x41,
    diagBits: { seen399: true, apOn: false, tplOk: false, ckOk: true, tlscOn: false, fused: false, sw293: true, sw3fd: false },
    diag2: 0x10,
    diag2Bits: { lenBad: false, tplStaleReject: false, c3cLive: false, msAlive: false, dndActive: true, dndFired: false, dndManual: false, dndNoTpl: false },
    ckGood: 1284,
    can3fdBus: 0,
    inj293: 57,
    inj3fdSet: 12,
    inj3fdClear: 12,
    txFail: 0,
    cnt293Can1: 57,
    cnt293Can2: 0,
    cnt3fdCan1: 12,
    epas: null,
  };
}
