// web/src/state.mjs —— 单页状态与动作。
// 传输有两套：真实 Web Bluetooth（transport.mjs）与模拟（本文件 mockTransport）。
// 默认按浏览器能力选：支持蓝牙走真机，否则退回模拟（页头会写明「模拟传输」）；
// 加 ?mock=1 可强制模拟。面板与外壳不区分两者。

import {
  FLAG,
  FLAG_ALL,
  EXT_FLAG,
  EXT_ALL,
  V3_FLAG_MAP,
  LOCAL_FLAG_MAP,
  BASIC_FLAG_MAP,
  BASIC_FLAG_MASK,
  SWITCH_PROFILES,
  UNKNOWN_SWITCH_PROFILE,
  profileTitle,
  detectFirmwareProfile,
  resolveSwitchProfile,
  localFlagMask,
  localExtMask,
  localExtFromReserved,
  localSupportsExt,
  localReservedWithExt,
  nextSwitchState,
  allOffFlags,
  switchItem,
  FW_MANIFEST_URL,
  DEFAULT_FIRMWARE_ID,
  allSwitches,
} from './data.mjs';
import { createBleTransport, bleSupported } from './transport.mjs';
import { formatLogText } from './ui.mjs';
import {
  loadFirmwareBytes,
  verifyFirmware,
  inspectFirmware,
  putLocalBytes,
  removeLocalBytes,
} from './fwbytes.mjs';

const BLE_LINK = '3fc5b87c-bcc1-11ee-a506-0242ac120002';
const OTA_BUSY_STATES = ['entering', 'flashing', 'verifying', 'rebooting'];
const BASIC_SWITCH_MASK = BASIC_FLAG_MASK;
const V3_SWITCH_MASK = FLAG.EAP | FLAG.SUMMON;

export function isOtaBusy(state) {
  return !!state && !!state.ota && OTA_BUSY_STATES.includes(state.ota.state);
}

export function isSwitchBusy(state) {
  const sw = (state && state.switches) || {};
  return (
    isOtaBusy(state) ||
    !!sw.isReading ||
    !!sw.pendingSwitch ||
    !!sw.allOffBusy
  );
}

export function currentProfile(state) {
  return resolveSwitchProfile(state);
}

function syncEffectiveProfile(n) {
  n.switches.profile = currentProfile(n);
}

function hasCompleteStatus(state) {
  const sw = (state && state.switches) || {};
  const conn = (state && state.connection) || {};
  return (
    conn.status === 'ready' &&
    !!sw.status &&
    ['v5', 'covert', 'legacy'].includes(sw.channel)
  );
}

/** 已识别的功能位：基础五项始终开放；高级位按生效方案与 reserved 能力位开放 */
export function recognizedSwitchMask(state) {
  if (!hasCompleteStatus(state)) return 0;
  const sw = state.switches;
  const profile = currentProfile(state);
  if (profile === 'standard') return BASIC_SWITCH_MASK | V3_SWITCH_MASK;
  if (profile === 'localClone') {
    const reserved = sw.status.reserved != null ? sw.status.reserved : 0;
    return localFlagMask(reserved);
  }
  return BASIC_SWITCH_MASK;
}

export function isSwitchRecognized(state, id) {
  if (!hasCompleteStatus(state)) return false;
  if (BASIC_FLAG_MAP[id] != null) return true;
  const sw = state.switches;
  const profile = currentProfile(state);
  if (profile === 'standard') {
    const bit = V3_FLAG_MAP[id];
    return !!bit && (recognizedSwitchMask(state) & bit) === bit;
  }
  if (profile === 'localClone') {
    const reserved = sw.status.reserved != null ? sw.status.reserved : 0;
    if (EXT_FLAG[id] != null) {
      return localSupportsExt(reserved) && (localExtMask(reserved) & EXT_FLAG[id]) === EXT_FLAG[id];
    }
    const bit = LOCAL_FLAG_MAP[id];
    return !!bit && (recognizedSwitchMask(state) & bit) === bit;
  }
  return false;
}

/** 标准固件方案下，已读取状态但固件未报告该高级能力 */
export function isLocalSwitchUnsupported(state, id) {
  if (!hasCompleteStatus(state)) return false;
  if (currentProfile(state) !== 'localClone') return false;
  if (BASIC_FLAG_MAP[id] != null) return false;
  return !isSwitchRecognized(state, id);
}

/** 当前方案下某开关的显示值（按 intentFlags / intentExtFlags） */
export function isSwitchOnState(state, id) {
  const sw = (state && state.switches) || {};
  const basicBit = BASIC_FLAG_MAP[id];
  if (basicBit != null) {
    return id === 'GOG' ? !(sw.intentFlags & basicBit) : !!(sw.intentFlags & basicBit);
  }
  const profile = currentProfile(state);
  if (profile === 'localClone') {
    if (EXT_FLAG[id] != null) return !!(sw.intentExtFlags & EXT_FLAG[id]);
    const bit = LOCAL_FLAG_MAP[id];
    if (!bit) return false;
    return !!(sw.intentFlags & bit);
  }
  if (profile === 'standard') {
    const bit = V3_FLAG_MAP[id];
    if (!bit) return false;
    return !!(sw.intentFlags & bit);
  }
  return false;
}

function applyExtFromStatus(n) {
  const sw = n.switches;
  syncEffectiveProfile(n);
  if (sw.profile === 'localClone' && sw.status && localSupportsExt(sw.status.reserved)) {
    sw.extFlags = localExtFromReserved(sw.status.reserved);
  } else {
    sw.extFlags = 0;
  }
  sw.intentExtFlags = sw.extFlags;
}

function switchLabel(id) {
  const item = allSwitches().find((x) => x.id === id);
  return item ? item.label : id;
}

function errorMessage(e) {
  return String(e && e.message ? e.message : e);
}

async function writeClipboard(text) {
  try {
    if (
      typeof navigator !== 'undefined' &&
      navigator.clipboard &&
      typeof navigator.clipboard.writeText === 'function'
    ) {
      await navigator.clipboard.writeText(text);
      return true;
    }
  } catch {
    /* 没有剪贴板权限时回落到旧接口 */
  }
  if (typeof document !== 'undefined' && document.body) {
    try {
      const ta = document.createElement('textarea');
      ta.value = text;
      ta.setAttribute('readonly', '');
      ta.style.position = 'fixed';
      ta.style.opacity = '0';
      document.body.appendChild(ta);
      ta.select();
      const ok = typeof document.execCommand === 'function' && document.execCommand('copy');
      ta.remove();
      return !!ok;
    } catch {
      return false;
    }
  }
  return false;
}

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
      profileMode: 'auto', // auto（按固件能力自动识别）| manual（手动选择高级方案）
      manualProfile: null, // null | localClone（标准固件）| standard（V3固件）
      profile: UNKNOWN_SWITCH_PROFILE, // 生效方案：localClone | standard | unknown（未识别）
      extFlags: 0,
      intentExtFlags: 0,
      isVr4: false,
      isR3b: false,
      status: null,
      pendingSwitch: null,
      pendingOn: null, // 正在写入的目标状态（乐观显示用）
      isReading: false,
      readStage: '',
      allOffBusy: false,
      r79Unlocked: false,
      feedback: {}, // id -> idle | busy | ok | mismatch | failed
      feedbackText: {}, // id -> 行内反馈文案（失败原因等）
      lastFeedback: null, // { kind: 'ok' | 'err' | 'info', text, switchId? }
    },
    firmware: {
      bundled: [],
      bundledLoaded: false,
      bundledVerified: 0,
      selected: null,
      preflight: {}, // id -> { ok, items:[{label, expect, actual, ok}], notes:[...] }
      preflighting: false,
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
      switchConfirm: null, // { id, on, title, message } | null
      allOffConfirm: false,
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

/** 默认固件选择：按 id 命中 iOS App 同款默认固件，找不到时回落到清单第一项 */
export function pickDefaultFirmware(bundled) {
  const list = Array.isArray(bundled) ? bundled : [];
  return list.find((f) => f && f.id === DEFAULT_FIRMWARE_ID) || list[0] || null;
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
        if (!n.firmware.selected) n.firmware.selected = pickDefaultFirmware(n.firmware.bundled);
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
        n.ui.allOffConfirm = false;
        n.ui.switchConfirm = null;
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
        n.switches.lastFeedback = null;
        n.switches.extFlags = 0;
        n.switches.intentExtFlags = 0;
        n.ui.switchConfirm = null;
        n.ui.allOffConfirm = false;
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
          n.connection.lastError = errorMessage(e);
        });
        log(`连接失败：${errorMessage(e)}`, 'error');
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
        n.switches.extFlags = 0;
        n.switches.intentExtFlags = 0;
        n.switches.isReading = false;
        n.switches.readStage = '';
        n.switches.pendingSwitch = null;
        n.switches.pendingOn = null;
        n.switches.allOffBusy = false;
        n.switches.feedback = {};
        n.switches.feedbackText = {};
        n.switches.lastFeedback = null;
        n.ui.switchConfirm = null;
        n.ui.allOffConfirm = false;
        syncEffectiveProfile(n);
      });
      log('已断开连接');
    },

    // ── 开关 ──────────────────────────────────────────────────────────
    async refreshSwitches() {
      if (s.connection.status !== 'ready') return false;
      if (isSwitchBusy(s)) return false;
      setState((n) => {
        n.switches.isReading = true;
        n.switches.readStage = '读取开关状态';
        n.switches.feedback = {};
        n.switches.feedbackText = {};
      });
      try {
        await tx.readSwitches();
        setState((n) => {
          n.switches.lastFeedback = { kind: 'ok', text: '已读取当前开关状态' };
        });
        return true;
      } catch (e) {
        const msg = errorMessage(e);
        setState((n) => {
          n.switches.lastFeedback = { kind: 'err', text: `读取失败：${msg}` };
        });
        log(`读取开关失败：${msg}`, 'error');
        return false;
      } finally {
        setState((n) => {
          n.switches.isReading = false;
          n.switches.readStage = '';
        });
      }
    },
    setSwitchProfile(profile) {
      const auto = profile === 'auto';
      if (!auto && !SWITCH_PROFILES.some((p) => p.id === profile)) return false;
      if (s.connection.status === 'ready' && isSwitchBusy(s)) return false;
      setState((n) => {
        n.switches.profileMode = auto ? 'auto' : 'manual';
        n.switches.manualProfile = auto ? null : profile;
        n.switches.feedback = {};
        n.switches.feedbackText = {};
        n.switches.lastFeedback = null;
        n.ui.allOffConfirm = false;
        n.ui.switchConfirm = null;
        applyExtFromStatus(n);
      });
      log(
        auto
          ? `高级功能方案恢复自动识别：${profileTitle(currentProfile(s))}`
          : `高级功能方案手动选择为：${profileTitle(profile)}`,
      );
      return true;
    },
    async toggleSwitch(id, on, opts = {}) {
      if (s.connection.status !== 'ready') return false;
      if (isSwitchBusy(s)) return false;
      if (!isSwitchRecognized(s, id)) {
        const text = `${switchLabel(id)} 当前方案未开放，不能写入`;
        setState((n) => {
          n.switches.lastFeedback = { kind: 'err', text };
        });
        log(text, 'warn');
        return false;
      }
      const profile = currentProfile(s);
      const item = switchItem(profile, id);
      if (profile === 'localClone' && on && item && item.confirmMessage && !(opts && opts.confirmed)) {
        setState((n) => {
          n.ui.switchConfirm = {
            id,
            on: true,
            title: `确认开启「${item.label}」？`,
            message: item.confirmMessage,
          };
        });
        return false;
      }
      if (profile === 'localClone' && on && item && item.requiresId) {
        const parentOn = isSwitchOnState(s, item.requiresId);
        if (!parentOn) {
          const text = `请先开启上方的「${item.requiresTitle || '主功能开关'}」`;
          setState((n) => {
            n.switches.feedback = { [id]: 'failed' };
            n.switches.feedbackText = { [id]: text };
            n.switches.lastFeedback = { kind: 'err', text, switchId: id };
          });
          log(text, 'warn');
          return false;
        }
      }
      setState((n) => {
        n.switches.pendingSwitch = id;
        n.switches.pendingOn = !!on;
        n.switches.feedback = { [id]: 'busy' };
        n.switches.feedbackText = {};
        n.switches.lastFeedback = null;
        n.ui.switchConfirm = null;
      });
      try {
        await tx.writeSwitch(id, on);
        const text = `已写入并回读确认：${switchLabel(id)}`;
        setState((n) => {
          n.switches.feedback = { [id]: 'ok' };
          n.switches.feedbackText = { [id]: '已写入并回读确认' };
          n.switches.lastFeedback = { kind: 'ok', text, switchId: id };
        });
        return true;
      } catch (e) {
        const msg = errorMessage(e);
        const text = `写入失败：${switchLabel(id)}（${msg}）`;
        setState((n) => {
          n.switches.feedback = { [id]: 'failed' };
          n.switches.feedbackText = { [id]: `写入失败：${msg}` };
          n.switches.lastFeedback = { kind: 'err', text, switchId: id };
        });
        log(text, 'error');
        return false;
      } finally {
        setState((n) => {
          n.switches.pendingSwitch = null;
          n.switches.pendingOn = null;
        });
      }
    },
    requestAllOff() {
      if (s.connection.status !== 'ready' || isSwitchBusy(s)) return;
      if (recognizedSwitchMask(s) === 0) return;
      setState((n) => {
        n.ui.allOffConfirm = true;
      });
    },
    cancelAllOff() {
      setState((n) => {
        n.ui.allOffConfirm = false;
      });
    },
    async allOff() {
      if (s.connection.status !== 'ready') return false;
      if (isSwitchBusy(s)) return false;
      if (recognizedSwitchMask(s) === 0) {
        log('状态未同步，暂时无法执行批量关闭', 'error');
        return false;
      }
      setState((n) => {
        n.ui.allOffConfirm = false;
        n.switches.allOffBusy = true;
        n.switches.feedback = {};
        n.switches.feedbackText = {};
        n.switches.lastFeedback = null;
      });
      try {
        await tx.allOff();
        const profile = currentProfile(s);
        const text =
          profile === 'localClone'
            ? '全部关闭完成（仅保留绿灯续行、高速自动暂停与转向灯拨杆类型）'
            : profile === 'standard'
              ? '全部关闭完成（仅保留绿灯续行和高速自动暂停状态）'
              : '全部关闭完成（仅关闭已识别的基础开关，未识别的高级位保持原状态）';
        setState((n) => {
          n.switches.lastFeedback = { kind: 'ok', text };
        });
        log(text);
        return true;
      } catch (e) {
        const msg = errorMessage(e);
        const text = `全部关闭失败：${msg}`;
        setState((n) => {
          n.switches.lastFeedback = { kind: 'err', text };
        });
        log(text, 'error');
        return false;
      } finally {
        setState((n) => {
          n.switches.allOffBusy = false;
        });
      }
    },
    confirmToggleSwitch() {
      const pending = s.ui.switchConfirm;
      if (!pending) return false;
      setState((n) => {
        n.ui.switchConfirm = null;
      });
      return actions.toggleSwitch(pending.id, pending.on, { confirmed: true });
    },
    cancelToggleSwitch() {
      setState((n) => {
        n.ui.switchConfirm = null;
      });
    },

    // ── 固件与刷写 ────────────────────────────────────────────────────
    /** 取字节并逐项核对清单：大小 / 头部长度 / 完整性值 / CRC32 / SHA-256 */
    async preflightFirmware() {
      const fw = s.firmware.selected;
      if (!fw) return null;
      setState((n) => {
        n.firmware.preflighting = true;
      });
      try {
        if (typeof tx.preflight !== 'function') throw new Error('当前传输不支持预检');
        const res = await tx.preflight(fw);
        if (res && res.ok) log(`预检通过：${fw.file}`);
        else if (res) {
          const bad = (res.items || []).filter((i) => !i.ok).map((i) => i.label).join('、');
          log(`预检未通过：${fw.file}${bad ? `（${bad}）` : ''}`, 'error');
        }
        return res;
      } catch (e) {
        const msg = errorMessage(e);
        setState((n) => {
          n.firmware.preflight[fw.id] = { ok: false, items: [], notes: [`预检失败：${msg}`] };
        });
        log(`预检失败：${msg}`, 'error');
        return null;
      } finally {
        setState((n) => {
          n.firmware.preflighting = false;
        });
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
          log(`读取本地固件失败：${name}（${errorMessage(e)}）`, 'error');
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
          n.firmware.selected = pickDefaultFirmware(n.firmware.bundled);
          n.firmware.flashAgree = false;
        }
      });
      log(`已删除本地固件：${name}`);
    },
    async startFlash() {
      const fw = s.firmware.selected;
      if (!fw || !s.firmware.flashAgree) return false;
      if (isOtaBusy(s)) {
        log('已有刷写任务在进行', 'warn');
        return false;
      }
      if (fw.local && fw.ok === false) {
        log('这个本地固件的文件头没通过自检，不能刷写', 'error');
        return false;
      }
      if (s.connection.status !== 'ready') {
        log('请先连接盒子，再开始刷写', 'error');
        return false;
      }
      const pf = s.firmware.preflight[fw.id];
      if (!pf || !pf.ok) {
        log('预检未通过，不能开始刷写', 'error');
        return false;
      }
      setState((n) => {
        n.ota.state = 'entering';
        n.ota.progress = 0;
        n.ota.failed = false;
        n.ota.message = '正在进入升级模式';
        n.switches.extFlags = 0;
        n.switches.intentExtFlags = 0;
        n.ui.switchConfirm = null;
      });
      try {
        await tx.flash(fw);
        return true;
      } catch (e) {
        // 传输层已经写入失败态并记日志；这里兜底避免未处理 rejection
        setState((n) => {
          if (n.ota.state !== 'failed') {
            n.ota.state = 'failed';
            n.ota.failed = true;
            n.ota.message = errorMessage(e);
          }
        });
        log(`刷写失败：${errorMessage(e)}`, 'error');
        return false;
      }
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
    async copyLog() {
      const ok = await writeClipboard(formatLogText(s.logs.entries || []));
      setState((n) => {
        n.logs.hasCopied = ok;
      });
      log(ok ? '日志已复制到剪贴板' : '复制日志失败，请使用导出', ok ? 'info' : 'error');
      return ok;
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
        n.switches.isVr4 = false;
        n.switches.flags = 0x02 | 0x10;
        n.switches.intentFlags = n.switches.flags;
        n.switches.extFlags = 0;
        n.switches.intentExtFlags = 0;
        n.switches.status = sampleStatus(n.switches.flags, 0x88);
        syncEffectiveProfile(n);
      });
      await this.readSwitches();
    },
    disconnect() {
      flashing = false;
    },
    async readSwitches() {
      await wait(180);
      let out = null;
      setState((n) => {
        const baseReserved = n.switches.status && n.switches.status.reserved != null
          ? n.switches.status.reserved : 0x88;
        const reserved = localReservedWithExt(baseReserved, n.switches.extFlags);
        n.switches.status = sampleStatus(n.switches.flags, reserved);
        n.switches.intentFlags = n.switches.flags;
        n.switches.intentExtFlags = n.switches.extFlags;
        syncEffectiveProfile(n);
        out = { ok: true, flags: n.switches.flags, extFlags: n.switches.extFlags, status: n.switches.status };
      });
      return out;
    },
    async writeSwitch(id, on) {
      await wait(160);
      let result = null;
      setState((n) => {
        const profile = currentProfile(n);
        const next = nextSwitchState(profile, n.switches.flags, n.switches.extFlags, id, on);
        if (!next) throw new Error('请先开启父功能开关');
        n.switches.flags = next.flags;
        n.switches.intentFlags = next.flags;
        n.switches.extFlags = next.extFlags;
        n.switches.intentExtFlags = next.extFlags;
        const baseReserved = n.switches.status && n.switches.status.reserved != null
          ? n.switches.status.reserved : 0x88;
        const reserved = profile === 'localClone'
          ? localReservedWithExt(baseReserved, next.extFlags) : baseReserved;
        n.switches.status = sampleStatus(next.flags, reserved);
        syncEffectiveProfile(n);
        result = { ok: true, flags: next.flags, extFlags: next.extFlags };
      });
      return result;
    },
    async allOff() {
      await wait(220);
      let result = null;
      setState((n) => {
        const profile = currentProfile(n);
        const target = allOffFlags(profile, n.switches.flags);
        const baseReserved = n.switches.status && n.switches.status.reserved != null
          ? n.switches.status.reserved : 0x88;
        const useExt = profile === 'localClone' && localSupportsExt(baseReserved);
        const reserved = useExt ? localReservedWithExt(baseReserved, 0) : baseReserved;
        const nextExt = useExt ? 0 : n.switches.extFlags;
        n.switches.flags = target;
        n.switches.intentFlags = target;
        n.switches.extFlags = nextExt;
        n.switches.intentExtFlags = nextExt;
        n.switches.status = sampleStatus(target, reserved);
        syncEffectiveProfile(n);
        result = { ok: true, flags: target, extFlags: nextExt };
      });
      return result;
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
export function sampleStatus(flags, reserved = 0x88) {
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
      TLSSC_331: bit(flags, FLAG.TLSSC_331),
      TLSSC_331_NR: bit(flags, FLAG.TLSSC_331_NR),
      AB_STALKLESS: bit(flags, FLAG.AB_STALKLESS),
    },
    reserved: reserved & 0xff,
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
