// web/src/transport.mjs —— 真实 Web Bluetooth 传输（P2）。
//
// 接口与 state.mjs 里的 mockTransport 完全一致：
//   kind / connect / disconnect / readSwitches / writeSwitch / allOff / preflight / flash
// 面板与外壳不区分两者，只认 connection.mock 决定页头文案。
//
// 依赖三个原厂库（index.html 以普通脚本先加载，挂在 window 上）：
//   vendor/xtbox-protocol.js → XTProto（帧编解码、CRC32、位表）
//   vendor/ota.js            → XTOta（读开关、写开关、读版本、刷写引擎，与传输无关）
//   vendor/ble-web.js        → XTBle（设备选择、GATT 订阅、串行写队列、拆帧）
// 这三个文件字节不改；这里只做「App 引擎里那层编排」的对应物。

import {
  nextSwitchState,
  allOffFlags,
  resolveSwitchProfile,
  localSupportsExt,
  localExtFromReserved,
} from './data.mjs';
import { loadFirmwareBytes, verifyFirmware } from './fwbytes.mjs';

const G = typeof globalThis !== 'undefined' ? globalThis : {};

function resolveVendor(deps = {}) {
  const X = deps.X || G.XTProto;
  const OTA = deps.OTA || G.XTOta;
  const BLE = deps.BLE || G.XTBle;
  return { X, OTA, BLE };
}

/** 浏览器是否具备 Web Bluetooth（iOS 需 Bluefy；页面须 HTTPS 或 localhost） */
export function bleSupported(deps = {}) {
  const BLE = deps.BLE || G.XTBle;
  try {
    return !!(BLE && typeof BLE.supported === 'function' && BLE.supported());
  } catch {
    return false;
  }
}

const UNSUPPORTED_TEXT =
  '当前浏览器不支持 Web Bluetooth：安卓请用 Chrome 或 Edge，iOS 请用 Bluefy；页面必须是 HTTPS 或 localhost。';

function cancelled(e) {
  const name = e && e.name;
  const msg = String((e && e.message) || e);
  return name === 'NotFoundError' || name === 'AbortError' || /cancel|取消|chooser|user gesture/i.test(msg);
}

/**
 * @param getState/setState 与 mockTransport 相同
 * @param log     (text, level, frame) 写诊断日志
 * @param deps    单测注入 { X, OTA, BLE }，生产不传
 */
export function createBleTransport(getState, setState, log = () => {}, deps = {}) {
  const { X, OTA, BLE } = resolveVendor(deps);
  let session = null;
  let device = null; // 连接用的 BluetoothDevice，断线后靠它重连（不需要再弹选择器）
  let sessionOpts = null; // 建立会话时的回调（重连要复用同一套）
  let link = 'legacy'; // 'covert' | 'legacy'，由读开关的结果决定
  let settings = null; // 144/1 的设置，隐道写入要复用
  let busy = false; // 防止两路刷写并发
  let manualDisconnect = false; // 用户主动断开时不要自动重连
  let reconnecting = false; // 重连进行中，避免断线事件重复触发

  function requireSession() {
    if (!session) throw new Error('盒子未连接');
    return session;
  }

  async function readSettingsOnce() {
    if (settings) return settings;
    try {
      settings = await OTA.readSettings(session);
    } catch {
      settings = null;
    }
    return settings;
  }

  function hasSessionProtocol(sess) {
    return !!(sess && typeof sess.request === 'function' && typeof sess.write === 'function');
  }

  function buildSetFrame(flags, extFlags) {
    const fl = Number(flags) & 0xff;
    const payload = [fl];
    if (extFlags !== null && extFlags !== undefined) payload.push(Number(extFlags) & 0x0f);
    return X.buildFrame(0x82, 0x01, payload);
  }

  function buildCovertSaveFrame(flags, extFlags, st) {
    const s0 = st || {};
    const fl = Number(flags) & 0xff;
    const apTime = s0.apTime === undefined || s0.apTime === null ? 1 : Number(s0.apTime) & 0xff;
    const apNumber = s0.apNumber === undefined || s0.apNumber === null ? 1 : Number(s0.apNumber) & 0xff;
    const seat = s0.driversSeat === undefined || s0.driversSeat === null ? 0 : Number(s0.driversSeat) & 0x03;
    const extByte =
      extFlags === null || extFlags === undefined ? 0xff : (0xb0 | (Number(extFlags) & 0x0f)) & 0xff;
    return X.buildFrame(0x90, 0x00, [
      0xff,
      extByte,
      apTime,
      apNumber,
      (0xa0 | ((fl >> 4) & 0x0f)) & 0xff,
      (((seat << 6) | 0x20 | (fl & 0x0f)) & 0xff),
    ]);
  }

  async function writeSwitchState(sess, flags, extFlags, mode) {
    if (!hasSessionProtocol(sess)) {
      await OTA.writeSwitches(sess, flags, mode, settings);
      return;
    }
    if (mode === 'covert') {
      const frame = buildCovertSaveFrame(flags, extFlags, settings || {});
      await sess.request(0x90, 0x00, frame, ['144-0'], 2500, false).catch(() => {});
    } else {
      await sess.write(buildSetFrame(flags, extFlags), false);
    }
    await new Promise((r) => setTimeout(r, 260));
  }

  /** 真机会话：自己读原始页，保留 reserved 字节供标准固件能力位与扩展字节使用 */
  async function readSwitchSnapshot(sess) {
    if (!hasSessionProtocol(sess)) {
      let mode = 'covert';
      const r = await OTA.readSwitches(sess, (ev) => {
        if (ev && ev.type === 'switches') mode = ev.mode === 'covert' ? 'covert' : 'legacy';
      });
      if (r && r.ok) {
        const reserved = r.status && r.status.reserved != null ? r.status.reserved : 0;
        if (r.status) r.status.reserved = reserved;
      }
      return r;
    }
    const reasons = {};
    const readAllPages = async (queryFn, tag) => {
      const p0 = await queryFn(0);
      const first = X.decodePage(Array.prototype.slice.call(p0 || []));
      if (!first.ok) {
        reasons[tag] = first.reason || '页 0 解码失败';
        return null;
      }
      const n = first.pages;
      const pages = [first];
      for (let page = 1; page < n; page += 1) {
        const pay = await queryFn(page);
        const pg = X.decodePage(Array.prototype.slice.call(pay || []));
        if (!pg.ok || pg.page !== page) {
          reasons[tag] = pg.reason || `页号不符 ${page}`;
          return null;
        }
        pages.push(pg);
      }
      return pages;
    };
    try {
      const st = settings || (await readSettingsOnce());
      const pages = await readAllPages(
        (page) =>
          sess.request(0x90, 0x00, X.swCovertQueryFrame(page, st || {}), ['144-0'], 2200, false),
        'covert',
      );
      if (pages) {
        const img = X.imageFromPages(pages);
        const stt = img && X.decodeStatus(img);
        if (stt && stt.ok) {
          const reserved = img[7] & 0xff;
          const pg0 = pages[0];
          return {
            ok: true,
            mode: 'covert',
            flags: stt.flags,
            status: { ...stt, reserved },
            settings: st,
            authCap: !!(pg0 && pg0.authCap),
            licensed: !!(pg0 && pg0.licensed),
          };
        }
        reasons.covert = (stt && stt.reason) || '镜像无效';
      }
    } catch (e) {
      reasons.covert = e.message;
    }
    try {
      const pages = await readAllPages(
        (page) => sess.request(0x82, 0x02, X.swQueryFrame(page), ['144-0'], 2200, false),
        'legacy',
      );
      if (pages) {
        const img = X.imageFromPages(pages);
        const stt = img && X.decodeStatus(img);
        if (stt && stt.ok) {
          const reserved = img[7] & 0xff;
          const pg0 = pages[0];
          return {
            ok: true,
            mode: 'legacy',
            flags: stt.flags,
            status: { ...stt, reserved },
            settings: null,
            authCap: !!(pg0 && pg0.authCap),
            licensed: !!(pg0 && pg0.licensed),
          };
        }
        reasons.legacy = (stt && stt.reason) || '镜像无效';
      }
    } catch (e) {
      reasons.legacy = e.message;
    }
    return { ok: false, reasons };
  }

  async function connect() {
    if (!BLE || typeof BLE.supported !== 'function' || !BLE.supported()) {
      const e = new Error(UNSUPPORTED_TEXT);
      e.code = 'UNSUPPORTED';
      throw e;
    }
    manualDisconnect = false;
    setState((n) => {
      n.connection.mock = false;
      n.connection.status = 'scanning';
      n.connection.lastError = '';
    });

    // requestDevice 必须在用户手势的同一任务里发起，这里之前不能有任何 await
    try {
      device = await BLE.requestDevice();
    } catch (e) {
      if (cancelled(e)) {
        const err = new Error('已取消选择盒子');
        err.code = 'CANCELLED';
        throw err;
      }
      const err = new Error(`打开蓝牙选择器失败：${(e && e.message) || e}`);
      err.code = 'REQUEST_FAILED';
      throw err;
    }

    setState((n) => {
      n.connection.status = 'discovering';
      n.connection.deviceName = (device && device.name) || '未命名盒子';
    });

    sessionOpts = {
      log: (dir, hex) => log(dir === 'tx' ? '发送' : '收到', 'frame', hex),
      onUnsolicited: (fr) =>
        log(`收到未请求帧 0x${fr.cmd.toString(16)}/0x${fr.sub.toString(16)}`, 'detail'),
      onDisconnect: () => onSessionLost(),
    };
    try {
      session = await BLE.connect(device, sessionOpts);
    } catch (e) {
      session = null;
      const msg = String((e && e.message) || e);
      const err = new Error(
        /SecurityError|secure|permission|NotAllowed/i.test(msg)
          ? `${msg}（请用 HTTPS 或 localhost 打开本页，并允许蓝牙权限）`
          : `连接盒子失败：${msg}`,
      );
      err.code = 'CONNECT_FAILED';
      throw err;
    }

    const ver = await OTA.readVersion(session);
    setState((n) => {
      n.connection.status = 'ready';
      n.connection.firmwareVersion = (ver && ver.ok && ver.text) || '';
      n.switches.isVr4 = !!(ver && ver.ok && ver.isVr4);
      n.switches.extFlags = 0;
      n.switches.intentExtFlags = 0;
      n.switches.profile = 'unknown';
    });
    log(
      `已连接 ${(device && device.name) || '未命名盒子'}${
        ver && ver.ok && ver.text ? `，当前固件 ${ver.text}` : '，未读到固件版本'
      }`,
    );
    // 读开关失败不算连接失败：盒子已经连上，让用户看到「已连接 + 读不到开关」比回退到「未连接」更有用
    try {
      await readSwitches();
    } catch (e) {
      log(`已连接，但读开关失败：${(e && e.message) || e}`, 'error');
    }
  }

  // 连接意外断开（盒子断电/走远/被别的设备抢走）：先试着重连，连不上再报失败。
  function onSessionLost() {
    session = null;
    settings = null;
    if (manualDisconnect) return;
    if (reconnecting) return;
    scheduleReconnect();
  }

  async function scheduleReconnect() {
    if (!device || reconnecting) return;
    reconnecting = true;
    // 退避间隔依次拉长；最后一次之后仍失败就放弃，交给用户点「重新连接」
    const delays = Array.isArray(deps.reconnectDelays) ? deps.reconnectDelays : [400, 900, 1800];
    try {
      for (let i = 0; i < delays.length; i += 1) {
        setState((n) => {
          n.connection.status = 'reconnecting';
          n.connection.lastError = '';
        });
        log(`连接断开，正在重连（第 ${i + 1}/${delays.length} 次）`, 'warn');
        if (delays[i] > 0) await new Promise((r) => setTimeout(r, delays[i]));
        if (manualDisconnect) break;
        try {
          session = await BLE.connect(device, sessionOpts);
          const ver = await OTA.readVersion(session);
          setState((n) => {
            n.connection.status = 'ready';
            n.connection.firmwareVersion =
              (ver && ver.ok && ver.text) || n.connection.firmwareVersion || '';
            n.switches.isVr4 = !!(ver && ver.ok && ver.isVr4);
            n.switches.extFlags = 0;
            n.switches.intentExtFlags = 0;
            n.switches.profile = 'unknown';
          });
          log(`已重新连上盒子${ver && ver.ok && ver.text ? `，当前固件 ${ver.text}` : ''}`);
          try {
            await readSwitches();
          } catch (e) {
            log(`重连后读开关失败：${(e && e.message) || e}`, 'error');
          }
          return;
        } catch (e) {
          log(`重连失败：${(e && e.message) || e}`, 'warn');
        }
      }
      if (!manualDisconnect) {
        setState((n) => {
          n.connection.status = 'failed';
          n.connection.lastError = '盒子已断开，自动重连失败，请重新连接';
        });
        log('自动重连失败', 'error');
      }
    } finally {
      reconnecting = false;
    }
  }

  async function readSwitches() {
    const sess = requireSession();
    setState((n) => {
      n.switches.isReading = true;
      n.switches.readStage = '读取开关状态';
    });
    try {
      const r = await readSwitchSnapshot(sess);
      if (!r || !r.ok) {
        const why =
          r && r.reasons
            ? Object.entries(r.reasons)
                .map(([k, v]) => `${k === 'covert' ? '隐藏通道' : '旧版通道'}：${v}`)
                .join('；')
            : '未知原因';
        throw new Error(`读不到开关状态（${why}）`);
      }
      link = r.mode === 'covert' ? 'covert' : 'legacy';
      settings = r.settings || settings;
      const flags = r.flags & 0xff;
      const status = r.status ? { ...r.status } : null;
      if (status && status.reserved == null) status.reserved = 0;
      const channel = link === 'covert' ? 'covert' : 'legacy';
      const reserved = status && status.reserved != null ? status.reserved : 0;
      const prev = getState();
      const profile = resolveSwitchProfile({
        ...prev,
        switches: { ...prev.switches, status, channel },
      });
      const useExt = profile === 'localClone' && localSupportsExt(reserved);
      const extFlags = useExt ? localExtFromReserved(reserved) : 0;
      setState((n) => {
        n.switches.flags = flags;
        n.switches.intentFlags = flags;
        n.switches.extFlags = extFlags;
        n.switches.intentExtFlags = extFlags;
        n.switches.status = status;
        n.switches.channel = channel;
        n.switches.profile = profile;
        n.switches.r79Unlocked = !!r.licensed;
      });
      log(
        `开关状态 0x${flags.toString(16).padStart(2, '0')}（${link === 'covert' ? '隐藏通道' : '旧版通道'}），高级功能方案：${
          profile === 'localClone' ? '标准固件' : profile === 'standard' ? 'V3固件' : '未识别'
        }（reserved=0x${reserved.toString(16).padStart(2, '0').toUpperCase()}）`,
      );
      return { ...r, status, extFlags };
    } finally {
      setState((n) => {
        n.switches.isReading = false;
        n.switches.readStage = '';
      });
    }
  }

  async function writeSwitch(id, on) {
    const sess = requireSession();
    // 写前先读取设备最新状态，不拿本地缓存当目标基准
    const before = await readSwitches();
    const profile = resolveSwitchProfile(getState());
    const cur = before.flags & 0xff;
    const curExt = before.extFlags != null ? before.extFlags : getState().switches.extFlags || 0;
    const reserved = before.status && before.status.reserved != null ? before.status.reserved : 0;
    const useExt = profile === 'localClone' && localSupportsExt(reserved);
    const next = nextSwitchState(profile, cur, useExt ? curExt : 0, id, on);
    if (!next) throw new Error('请先开启父功能开关');
    const extToSend = useExt ? next.extFlags : null;
    await readSettingsOnce();
    await writeSwitchState(sess, next.flags, extToSend, link);
    log(
      `写入开关 ${id} → ${on ? '开' : '关'}（flags 0x${next.flags
        .toString(16)
        .padStart(2, '0')}${useExt ? `，ext 0x${next.extFlags.toString(16).padStart(2, '0')}` : ''}）`,
    );
    // 写完回读：只有回读与目标一致才算成功，本地不先改状态
    const after = await readSwitches();
    const actual = after.flags & 0xff;
    const actualExt = after.extFlags != null ? after.extFlags : getState().switches.extFlags || 0;
    if (actual !== next.flags || (useExt && actualExt !== next.extFlags)) {
      throw new Error(
        `回读不一致：期望 flags=0x${next.flags.toString(16).padStart(2, '0').toUpperCase()}${
          useExt ? ` ext=0x${next.extFlags.toString(16).padStart(2, '0').toUpperCase()}` : ''
        }，实际 flags=0x${actual.toString(16).padStart(2, '0').toUpperCase()}${
          useExt ? ` ext=0x${actualExt.toString(16).padStart(2, '0').toUpperCase()}` : ''
        }`,
      );
    }
    return after;
  }

  async function allOff() {
    const sess = requireSession();
    // 先读最新 flags：标准固件保留 0x08/0x10/0x80 并清空扩展字节；V3 固件保留 0x08/0x10；未识别时只清基础 0x01/0x02/0x04
    const before = await readSwitches();
    const profile = resolveSwitchProfile(getState());
    const cur = before.flags & 0xff;
    const reserved = before.status && before.status.reserved != null ? before.status.reserved : 0;
    const useExt = profile === 'localClone' && localSupportsExt(reserved);
    const target = allOffFlags(profile, cur);
    const targetExt = useExt ? 0 : null;
    await readSettingsOnce();
    await writeSwitchState(sess, target, targetExt, link);
    log(
      `已写入全部关闭（${
        profile === 'localClone'
          ? '保留绿灯续行、高速自动暂停与转向灯拨杆类型'
          : profile === 'standard'
            ? '保留绿灯续行与高速自动暂停'
            : '仅关闭基础开关，未识别的高级位保持原状态'
      }，flags 0x${target.toString(16).padStart(2, '0')}）`,
    );
    const after = await readSwitches();
    const actual = after.flags & 0xff;
    const actualExt = after.extFlags != null ? after.extFlags : getState().switches.extFlags || 0;
    if (actual !== target || (useExt && actualExt !== 0)) {
      throw new Error(
        `全部关闭回读不一致：期望 flags=0x${target.toString(16).padStart(2, '0').toUpperCase()}${
          useExt ? ' ext=0x00' : ''
        }，实际 flags=0x${actual.toString(16).padStart(2, '0').toUpperCase()}${
          useExt ? ` ext=0x${actualExt.toString(16).padStart(2, '0').toUpperCase()}` : ''
        }`,
      );
    }
    return after;
  }

  async function preflight(fw) {
    const bytes = await loadFirmwareBytes(fw, deps.fetchImpl ? { fetchImpl: deps.fetchImpl } : {});
    const res = await verifyFirmware(fw, bytes, X);
    setState((n) => {
      n.firmware.preflight[fw.id] = res;
    });
    log(
      res.ok ? `预检通过：${fw.file}` : `预检未通过：${res.items.filter((i) => !i.ok).map((i) => i.label).join('、')}`,
      res.ok ? 'info' : 'error',
    );
    return res;
  }

  // 刷后回读：盒子重启后重新读版本与开关，确认它真的活着、新固件已生效。
  // 只写日志并把结果写回状态；读不到不算刷写失败（盒子可能还在重启）。
  async function readBackAfterFlash() {
    let ver = null;
    const pause = typeof deps.rebootDelayMs === 'number' ? deps.rebootDelayMs : 700;
    for (let i = 0; i < 3 && session; i += 1) {
      try {
        ver = await OTA.readVersion(session);
        if (ver && ver.ok) break;
      } catch {
        ver = null;
      }
      if (i < 2 && pause > 0) await new Promise((r) => setTimeout(r, pause));
    }
    if (ver && ver.ok) {
      const prevVersion = getState().connection.firmwareVersion;
      const nextVersion = ver.text || '';
      setState((n) => {
        n.connection.firmwareVersion = nextVersion;
        n.switches.isVr4 = !!ver.isVr4;
        if (prevVersion && nextVersion && prevVersion !== nextVersion) {
          n.switches.extFlags = 0;
          n.switches.intentExtFlags = 0;
        }
      });
      log(`回读版本：${nextVersion || '（空）'}`);
    } else {
      log('刷后回读版本失败：盒子可能还在重启', 'warn');
    }
    try {
      await readSwitches();
      const flags = getState().switches.flags & 0xff;
      const hexFlags = flags.toString(16).padStart(2, '0').toUpperCase();
      log(`回读开关确认：0x${hexFlags}`);
      setState((n) => {
        if (n.ota.message && !/回读/.test(n.ota.message)) {
          n.ota.message = `${n.ota.message}（回读版本 ${
            (ver && ver.ok && ver.text) || '未读到'
          }，开关 0x${hexFlags}）`;
        }
      });
    } catch (e) {
      log(`刷后回读开关失败：${(e && e.message) || e}`, 'warn');
    }
  }

  async function flash(fw) {
    const sess = requireSession();
    if (busy) throw new Error('已有刷写任务在进行');
    const pf = getState().firmware && getState().firmware.preflight && getState().firmware.preflight[fw.id];
    if (!pf || !pf.ok) throw new Error('预检未通过，不能开始刷写');
    busy = true;
    const st = getState().firmware;
    const total = Math.max(1, Math.ceil((fw.size || 1) / 256));
    try {
      const bytes = await loadFirmwareBytes(fw, deps.fetchImpl ? { fetchImpl: deps.fetchImpl } : {});
      setState((n) => {
        n.ota.state = 'entering';
        n.ota.progress = 0;
        n.ota.failed = false;
        n.ota.message = `进入升级模式（${total} 包）`;
      });
      log(`开始刷写 ${fw.file}（${bytes.length} 字节 / ${total} 包）`);

      await OTA.flash(
        sess,
        bytes,
        { retries: st.flashRetries, interPacketMs: st.flashGapMs },
        (ev) => {
          if (!ev || !ev.type) return;
          if (ev.type === 'preflight') {
            log(`设备侧预检：CRC32 ${ev.crcHex}（${ev.fwTypeName}）`);
          } else if (ev.type === 'info-ok') {
            setState((n) => {
              n.ota.state = 'flashing';
              n.ota.message = `进入升级模式成功（${ev.totalNumber} 包）`;
            });
          } else if (ev.type === 'info-retry') {
            log(`进入升级模式重试 ${ev.attempt}：${ev.error}`, 'warn');
          } else if (ev.type === 'packet-retry') {
            setState((n) => {
              n.ota.writeBackpressure += 1;
            });
            log(`第 ${ev.seq} 包重试 ${ev.attempt}：${ev.error}`, 'warn');
          } else if (ev.type === 'packet-ok') {
            setState((n) => {
              n.ota.state = 'flashing';
              n.ota.progress = ev.total ? ev.seq / ev.total : n.ota.progress;
              n.ota.message = `写入第 ${ev.seq} / ${ev.total} 包`;
            });
          } else if (ev.type === 'verifying') {
            setState((n) => {
              n.ota.state = 'verifying';
              n.ota.message = '等待盒子校验';
            });
            log('数据发完，等盒子校验');
          } else if (ev.type === 'done') {
            setState((n) => {
              n.ota.state = 'done';
              n.ota.progress = 1;
              n.ota.message = `刷写完成：${ev.meaning || '盒子已接受'}`;
              n.ota.resultCRC = parseInt(fw.crcHex, 16) || null;
              n.ota.resultPayloadLength = fw.size || bytes.length;
            });
            log(`刷写完成：${ev.meaning || '盒子已接受'}`);
          } else if (ev.type === 'done-reboot') {
            setState((n) => {
              n.ota.state = 'done';
              n.ota.progress = 1;
              n.ota.message = '刷写完成（盒子正在重启，未回报校验值）';
              n.ota.resultCRC = parseInt(fw.crcHex, 16) || null;
              n.ota.resultPayloadLength = fw.size || bytes.length;
            });
            log('盒子未回报校验结果，按「正在重启」处理', 'warn');
          } else if (ev.type === 'abort') {
            log(`刷写中止于第 ${ev.seq} 包：${ev.error}`, 'error');
          }
        },
      );
      await readBackAfterFlash();
    } catch (e) {
      const msg = String((e && e.message) || e);
      setState((n) => {
        n.ota.state = 'failed';
        n.ota.failed = true;
        n.ota.message = msg;
        if (/checksum|校验/i.test(msg)) n.ota.checksumMismatch += 1;
      });
      log(`刷写失败：${msg}`, 'error');
      throw e;
    } finally {
      busy = false;
    }
  }

  function disconnect() {
    manualDisconnect = true;
    if (session) {
      try {
        session.disconnect();
      } catch {
        /* 已断开就算了 */
      }
    }
    session = null;
    settings = null;
    busy = false;
  }

  return {
    kind: 'ble',
    get session() {
      return session;
    },
    get linkMode() {
      return link;
    },
    connect,
    disconnect,
    readSwitches,
    writeSwitch,
    allOff,
    preflight,
    flash,
  };
}