// web/src/state.mjs —— 单页状态与动作。
// P1 阶段用模拟传输（MOCK）：不连真机也能走完全部界面；P2 会把 openBleTransport() 换成真实实现，
// 面板与外壳不需要改动。

import { FLAG, EXCLUSIVE, allSwitches } from './data.mjs';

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

export function createStore({ state, transport } = {}) {
  let s = state || initialState();
  const subs = new Set();
  const tx = transport || mockTransport(getState, setState);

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
    selectFirmware(id) {
      setState((n) => {
        n.firmware.selected = n.firmware.bundled.find((f) => f.id === id) || null;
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
    async importLocal(name, size) {
      setState((n) => {
        n.firmware.local.push({ name, size, ok: true });
      });
      log(`导入本地固件：${name}（${size} 字节）`);
    },
    deleteLocal(name) {
      setState((n) => {
        n.firmware.local = n.firmware.local.filter((f) => f.name !== name);
      });
      log(`已删除本地固件：${name}`);
    },
    async startFlash() {
      const fw = s.firmware.selected;
      if (!fw || !s.firmware.flashAgree) return;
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
export function mockTransport(getState, setState, { speed = 1, autoLoadFirmware = true } = {}) {
  const wait = (ms) => new Promise((r) => setTimeout(r, ms / speed));
  let flashing = false;

  async function loadFirmware() {
    try {
      const mod = await import('./data.mjs');
      const res = await fetch(mod.FW_MANIFEST_URL, { cache: 'no-cache' });
      if (!res.ok) throw new Error(`清单 HTTP ${res.status}`);
      const man = await res.json();
      setState((n) => {
        n.firmware.bundled = man.entries.map((e) => ({ ...e, bundled: true }));
        n.firmware.bundledLoaded = true;
        n.firmware.bundledVerified = man.entries.length;
        if (!n.firmware.selected) n.firmware.selected = n.firmware.bundled[0] || null;
      });
    } catch (e) {
      setState((n) => {
        n.firmware.bundledLoaded = false;
      });
      console.warn('加载固件清单失败：', e && e.message ? e.message : e);
    }
  }

  if (autoLoadFirmware && typeof fetch === 'function') loadFirmware();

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
      const bit = FLAG[id];
      if (bit == null) throw new Error(`未知开关 ${id}`);
      setState((n) => {
        const invert = id === 'GOG';
        const onBit = (v) => (invert ? (v & ~bit) & 0xff : (v | bit) & 0xff);
        const offBit = (v) => (invert ? (v | bit) & 0xff : (v & ~bit) & 0xff);
        let next = on ? onBit(n.switches.flags) : offBit(n.switches.flags);
        for (const [a, b] of EXCLUSIVE) {
          if (on && id === a) {
            const other = allSwitches().find((x) => x.id === b);
            const ob = other ? FLAG[other.id] : null;
            if (ob) next &= ~ob & 0xff;
          }
          if (on && id === b) {
            const other = allSwitches().find((x) => x.id === a);
            const ob = other ? FLAG[other.id] : null;
            if (ob) next &= ~ob & 0xff;
          }
        }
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
