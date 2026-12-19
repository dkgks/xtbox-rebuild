/*
 * xtbox-protocol.js — XT盒子 协议层（独立实现，不依赖站点文件）
 *
 * 与 niumark.cn/xtbox/xtbox-core.js 的差异：这是按协议规格重写的，不是逐行移植。
 * 已经用 workbench/test/proto.test.js 与官方实现做过逐字节差分（含 CRC 那个 ceil 陷阱）。
 *
 * Node 与浏览器通用（UMD）。
 */
(function (root, factory) {
  if (typeof module === 'object' && module.exports) module.exports = factory();
  else root.XTProto = factory();
}(typeof self !== 'undefined' ? self : this, function () {
  'use strict';

  // ── UUID：设备 ATT 表里真实登记的是厂商 128bit，不是 Bluetooth-base 展开式 ──
  const UUID = {
    DATA:        '3fc5b87c-bcc1-11ee-a506-0242ac120002',
    DATA_WRITE:  '3fc5b4a0-bcc1-11ee-a506-0242ac120002',
    DATA_NOTIFY: '3fc5b5c2-bcc1-11ee-a506-0242ac120002',
    OTA:         '3fc5c678-bcc1-11ee-a506-0242ac120002',
    OTA_WRITE:   '3fc5b67c-bcc1-11ee-a506-0242ac120002',
    OTA_NOTIFY:  '3fc5b721-bcc1-11ee-a506-0242ac120002',
    NUS:         '6e400001-b5a3-f393-e0a9-e50e24dcca9e',
    NUS_RX:      '6e400002-b5a3-f393-e0a9-e50e24dcca9e',
    NUS_TX:      '6e400003-b5a3-f393-e0a9-e50e24dcca9e',
    VENDOR3:     '02f00000-0000-0000-0000-00000000fe00',
  };

  const CMD_BOX = 0x90, CMD_OTA = 0x72, CMD_DIAL = 0xFE;

  const FW_TYPE = { 0: 'MCU (N32G452)', 1: 'BLE', 2: '表盘' };

  // 授权握手（2026-11-30 新版固件引入）：走 cmd=0x90 / sub=0x00 隐道，
  // 应答与开关状态页同帧格式（18 字节、'XT' 头），靠 p[2] 区分类型。
  //   流程：读芯片 UID(p[2]=0xFE,p[3]=12) → 分块回写签名(p[2]=0xFD) → 提交(p[2]=0xFC)
  //   签名来自服务端 /xtbox-auth/activate，64 字节 = 13 块 × 5 字节（末块只用到 4 字节）。
  const AUTH_PROTO_VER = 0x03;         // 授权应答里 p[4] 必须等于它
  const AUTH_TYPE_UID = 0xFE;          // 应答类型：UID
  const AUTH_TYPE_CHUNK = 0xFD;        // 应答类型：分块确认
  const AUTH_TYPE_COMMIT = 0xFC;       // 应答类型：提交结果

  // 开关能力位（状态页 rsv 字节里）
  const SW_CAP_AUTH = 0x01;            // 盒子支持授权握手（不支持=老固件，需先升级）
  const SW_CAP_LICENSED = 0x02;        // 已授权

  // 开关位（flags 单字节）
  //
  // 位分配以固件实测为准（1130 版 dialcompat，逐条指令倒推）：
  //   bit0 0x01  0x08018360 lsls r2,r3,#0x1f   0x293 注入链闸门
  //   bit1 0x02  0x080184FC lsls r7,r3,#0x1e   0x3FD 红绿灯启停
  //   bit2 0x04  0x08017F10 ands r5,r5,#4      DND 免打扰
  //   bit3 0x08  0x08017964 tst.w r3,#8        绿灯续行信号位（反向：0=开）
  //   bit4 0x10  0x080179C0 ands r0,r0,#0x10   绿灯续行闸门使能（全固件只此一处读）
  //   bit5 0x20  0x08018AE0 tst.w r2,#0x20     EAP 界面层级注入（自动泊车版同此位）
  //   bit6 0x40  0x08018A40 tst.w r2,#0x60     召唤解锁
  //
  // ★ bit3 是「反向位」：清 0 表示绿灯续行开、置 1 表示关。
  //   固件两处消费：0x08017964 决定起步位（0x3F/0xBF），0x08018564 决定界面位（0xC0/0x40）。
  // ★ bit4 是绿灯续行的前置闸门，只在绿灯闸门函数里判一次；不开则绿灯永不催起步。
  const FLAG = {
    AP_293:     0x01,
    TLSSC_3FD:  0x02,
    DND:        0x04,
    GOG:        0x08,   // 绿灯续行（反向位，渲染时取反）
    GOG_GATE:   0x10,   // 绿灯续行使能（必须先开，绿灯才会催起步）
    // bit5 一字节两义：EAP 实验版 = EAP 层级注入；自动泊车版 = 泊车门控总开关
    EAP:        0x20,
    AUTOPARK:   0x20,
    SUMMON:     0x40,   // 召唤解锁（仅 EAP 实验版固件）
  };
  const FLAG_ALL = 0x7F;

  // ── 通用 ─────────────────────────────────────────────────────────────
  function beBytes(n, width) {
    n = Number(n) >>> 0;
    const out = [];
    const hex = n.toString(16).padStart(width * 2, '0');
    for (let i = 0; i < hex.length; i += 2) out.push(parseInt(hex.substr(i, 2), 16));
    return out.slice(-width);
  }

  /** 55 AA | cmd | sub | len(BE16) | payload | chk(=前所有字节和 & 0xFF) */
  function buildFrame(cmd, sub, payload) {
    payload = payload || [];
    const body = [0x55, 0xAA, cmd & 0xFF, sub & 0xFF, (payload.length >> 8) & 0xFF, payload.length & 0xFF];
    for (const b of payload) body.push(b & 0xFF);
    body.push(body.reduce((a, b) => a + b, 0) & 0xFF);
    return body;
  }

  function parseFrame(bytes) {
    const d = Array.prototype.slice.call(bytes);
    if (d.length < 7 || d[0] !== 0x55 || d[1] !== 0xAA) return null;
    const plen = (d[4] << 8) | d[5];
    const payload = d.slice(6, 6 + plen);
    const chk = d.length > 6 + plen ? d[6 + plen] : null;
    return {
      cmd: d[2], sub: d[3], len: plen, payload,
      chk, chkOk: chk === ((d.slice(0, 6 + plen).reduce((a, b) => a + b, 0)) & 0xFF),
    };
  }

  /** 从任意字节流里按 55AA 切帧（处理分包/粘包） */
  function FrameSplitter() {
    this.buf = [];
  }
  FrameSplitter.prototype.push = function (bytes) {
    const out = [];
    for (const b of bytes) this.buf.push(b & 0xFF);
    for (;;) {
      while (this.buf.length >= 2 && !(this.buf[0] === 0x55 && this.buf[1] === 0xAA)) this.buf.shift();
      if (this.buf.length < 7) break;
      const plen = (this.buf[4] << 8) | this.buf[5];
      const total = 6 + plen + 1;
      if (this.buf.length < total) break;
      out.push(this.buf.splice(0, total));
    }
    return out;
  };

  // ── CRC32（官方算法：★ 从 packet_len 起算，前 256 字节不参与）─────────────
  const CRC_TABLE = [
    0,1996959894,3993919788,2567524794,124634137,1886057615,3915621685,2657392035,
    249268274,2044508324,3772115230,2547177864,162941995,2125561021,3887607047,2428444049,
    498536548,1789927666,4089016648,2227061214,450548861,1843258603,4107580753,2211677639,
    325883990,1684777152,4251122042,2321926636,335633487,1661365465,4195302755,2366115317,
    997073096,1281953886,3579855332,2724688242,1006888145,1258607687,3524101629,2768942443,
    901097722,1119000684,3686517206,2898065728,853044451,1172266101,3705015759,2882616665,
    651767980,1373503546,3369554304,3218104598,565507253,1454621731,3485111705,3099436303,
    671266974,1594198024,3322730930,2970347812,795835527,1483230225,3244367275,3060149565,
    1994146192,31158534,2563907772,4023717930,1907459465,112637215,2680153253,3904427059,
    2013776290,251722036,2517215374,3775830040,2137656763,141376813,2439277719,3865271297,
    1802195444,476864866,2238001368,4066508878,1812370925,453092731,2181625025,4111451223,
    1706088902,314042704,2344532202,4240017532,1658658271,366619977,2362670323,4224994405,
    1303535960,984961486,2747007092,3569037538,1256170817,1037604311,2765210733,3554079995,
    1131014506,879679996,2909243462,3663771856,1141124467,855842277,2852801631,3708648649,
    1342533948,654459306,3188396048,3373015174,1466479909,544179635,3110523913,3462522015,
    1591671054,702138776,2966460450,3352799412,1504918807,783551873,3082640443,3233442989,
    3988292384,2596254646,62317068,1957810842,3939845945,2647816111,81470997,1943803523,
    3814918930,2489596804,225274430,2053790376,3826175755,2466906013,167816743,2097651377,
    4027552580,2265490386,503444072,1762050814,4150417245,2154129355,426522225,1852507879,
    4275313526,2312317920,282753626,1742555852,4189708143,2394877945,397917763,1622183637,
    3604390888,2714866558,953729732,1340076626,3518719985,2797360999,1068828381,1219638859,
    3624741850,2936675148,906185462,1090812512,3747672003,2825379669,829329135,1181335161,
    3412177804,3160834842,628085408,1382605366,3423369109,3138078467,570562233,1426400815,
    3317316542,2998733608,733239954,1555261956,3268935591,3050360625,752459403,1541320221,
    2607071920,3965973030,1969922972,40735498,2617837225,3943577151,1913087877,83908371,
    2512341634,3803740692,2075208622,213261112,2463272603,3855990285,2094854071,198958881,
    2262029012,4057260610,1759359992,534414190,2176718541,4139329115,1873836001,414664567,
    2282248934,4279200368,1711684554,285281116,2405801727,4167216745,1634467795,376229701,
    2685067896,3608007406,1308918612,956543938,2808555105,3495958263,1231636301,1047427035,
    2932959818,3654703836,1088359270,936918000,2847714899,3736837829,1202900863,817233897,
    3183342108,3401237130,1404277552,615818150,3134207493,3453421203,1423857449,601450431,
    3009837614,3294710456,1567103746,711928724,3020668471,3272380065,1510334235,755167117,
  ];

  /*
   * ★ 这个函数是整份代码里最容易写错的一处，别"优化"它。
   * 官方 crc32.js 是 JS 浮点 + ToInt32 的混合语义：
   *     o = t/256                       (float)
   *     if (t >= 2^31 && o < 0xFF000000) o += 0xFF000000
   *     if (!Number.isInteger(o)) o = Math[o >= 0xFF000000 ? 'ceil' : 'floor'](o)
   *     t = t << 8 >>> 0;  t ^= TBL[(255 & (o ^ b))]
   * 两个坑：
   *   1) 高位分支取的是 **ceil** 不是 floor；
   *   2) 循环里千万别写 `t &= 0xFFFFFFFF` —— JS 会把它当 `t &= -1`，
   *      结果是 ToInt32(t)，高位变负数，下一轮 t/256 为负、floor 取整全错。
   *      保持 t 在 [0, 2^32) 只用 `>>> 0`。
   */
  function crcStep(crc, block) {
    for (let i = 0; i < block.length; i++) {
      let o = crc / 256;
      if (crc >= 2147483648 && o < 4278190080) o += 4278190080;
      if (!Number.isInteger(o)) o = Math[o >= 4278190080 ? 'ceil' : 'floor'](o);
      crc = ((crc << 8) >>> 0) ^ CRC_TABLE[255 & (o ^ block[i])];
      crc = crc >>> 0;
    }
    return crc >>> 0;
  }

  /** 官方 crc32Official：★ 分块从偏移 256 起，bytes[0:256] 不参与 */
  function crc32Official(bytes, packetLen) {
    if (packetLen === undefined) packetLen = 256;
    const a = bytes.length;
    let crc = 0;
    for (let i = packetLen; i < a; i += packetLen) crc = crcStep(crc, bytes.slice(i, i + packetLen));
    return {
      packetLength: packetLen,
      totalNumber: Math.ceil(a / packetLen),
      totalLength: a,
      crcData: crc,
      unprotectedPrefix: Math.min(packetLen, a),   // ← 不受 CRC 保护的前缀长度
    };
  }

  // ── OTA 帧 ───────────────────────────────────────────────────────────
  function otaInfoFrame(type, info) {
    return buildFrame(CMD_OTA, 0x02, [type & 0xFF]
      .concat(beBytes(info.packetLength, 2))
      .concat(beBytes(info.totalNumber, 2))
      .concat(beBytes(info.totalLength, 4))
      .concat(beBytes(info.crcData, 4)));
  }
  function otaDataFrame(type, seq, chunk) {
    return buildFrame(CMD_OTA, 0x03, [type & 0xFF]
      .concat(beBytes(chunk.length, 2))
      .concat(beBytes(seq, 2))
      .concat(Array.prototype.slice.call(chunk)));
  }
  function otaVersionFrame(type) { return buildFrame(CMD_OTA, 0x00, [type & 0xFF]); }
  function otaResultFrame() { return buildFrame(CMD_OTA, 0x04, []); }

  function otaResultMeaning(status) {
    if (status === 2) return '升级失败';
    if (status === 3) return '升级超时';
    if (status === 1 || status === 0) return '升级成功';
    return '未知状态 0x' + Number(status).toString(16);
  }

  // ── 开关（状态镜像）────────────────────────────────────────────────
  const SW_IMAGE_LEN = 48, SW_PAGE_LEN = 18, SW_PAGE_DATA = 12, SW_PAGES = 4, SW_VER = 3;
  const SW_PAGES_MAX = 8;
  const SW_MAGIC = 0x58543430;

  function swSetFrame(flags) { return buildFrame(0x82, 0x01, [flags & 0xFF]); }
  function swQueryFrame(page) { return buildFrame(0x82, 0x02, [page & 0x03]); }
  function swProbeFrame(flags) { return buildFrame(0x82, 0x00, [0x58, 0x54, 0x01, flags & 0xFF]); }
  function swProbeRearmFrame() { return buildFrame(0x82, 0x00, [0x58, 0x54, 0x02, 0x00]); }

  function swCovertSaveFrame(flags, st) {
    st = st || {};
    const fl = flags & 0xFF;
    return buildFrame(CMD_BOX, 0x00, [
      0xFF, 0xFF,
      (st.apTime === undefined ? 1 : Number(st.apTime) & 0xFF),
      (st.apNumber === undefined ? 1 : Number(st.apNumber) & 0xFF),
      (0xA0 | ((fl >> 4) & 0x0F)) & 0xFF,
      (((st.driversSeat || 0) & 0x03) << 6 | 0x20 | (fl & 0x0F)) & 0xFF,
    ]);
  }
  function swCovertQueryFrame(page, st) {
    st = st || {};
    return buildFrame(CMD_BOX, 0x00, [
      0xFF, 0xFF,
      (st.apTime === undefined ? 1 : Number(st.apTime) & 0xFF),
      (st.apNumber === undefined ? 1 : Number(st.apNumber) & 0xFF),
      0xFF,
      ((((st.driversSeat || 0) & 0x03) << 6) | 0x30 | (page & 0x03)) & 0xFF,
    ]);
  }

  // ── 授权握手帧（复刻新版 core.js 的 swBuildAuth*，走 144/0 隐道）─────────
  // 三帧的最后一字节 = (seat<<6) | op：
  //   UID 查询 op=0x1F、分块 op=0x10|idx(0..12)、提交 op=0x1E
  // 前 5 字节：UID/提交帧全 0；分块帧放 5 字节签名分片。
  function swBuildAuthUidFrame(st) {
    st = st || {};
    const seat = (st.driversSeat === undefined || st.driversSeat === null) ? 0 : (Number(st.driversSeat) & 0x03);
    return buildFrame(CMD_BOX, 0x00, [0, 0, 0, 0, 0, ((seat << 6) | 0x1F) & 0xFF]);
  }
  function swBuildAuthChunkFrame(st, idx, chunkBytes) {
    st = st || {};
    const seat = (st.driversSeat === undefined || st.driversSeat === null) ? 0 : (Number(st.driversSeat) & 0x03);
    const ci = Number(idx || 0) & 0x0F;
    const x = ((seat << 6) | 0x10 | ci) & 0xFF;
    const b = [0, 0, 0, 0, 0];
    for (let i = 0; i < 5 && chunkBytes && i < chunkBytes.length; i++) b[i] = chunkBytes[i] & 0xFF;
    return buildFrame(CMD_BOX, 0x00, [b[0], b[1], b[2], b[3], b[4], x]);
  }
  function swBuildAuthCommitFrame(st) {
    st = st || {};
    const seat = (st.driversSeat === undefined || st.driversSeat === null) ? 0 : (Number(st.driversSeat) & 0x03);
    return buildFrame(CMD_BOX, 0x00, [0, 0, 0, 0, 0, ((seat << 6) | 0x1E) & 0xFF]);
  }

  /** 解析授权应答（18 字节、'XT' 头）。kind: 'uid'|'chunk'|'commit'。
   *  uid:    {kind:'uid',    uidHex(12B→24hex), authCap, licensed, rsv}
   *  chunk:  {kind:'chunk',  idx, mask, authCap, licensed, rsv}
   *  commit: {kind:'commit', rc(0=成功), authCap, licensed, rsv}
   */
  function swDecodeAuthReply(payload) {
    const p = Array.prototype.slice.call(payload || []);
    const bad = (r) => ({ ok: false, reason: r });
    if (p.length !== SW_PAGE_LEN) return bad(`授权应答长度不符(${p.length})`);
    if (p[0] !== 0x58 || p[1] !== 0x54) return bad('非 XT 帧头');
    if (p[4] !== AUTH_PROTO_VER) return bad(`协议版本不匹配(${p[4]})`);
    const rsv = p[5] & 0xFF;
    const authCap = !!(rsv & SW_CAP_AUTH);
    const licensed = !!(rsv & SW_CAP_LICENSED);
    if (p[2] === AUTH_TYPE_UID && p[3] === 12) {
      let uidHex = '';
      for (let i = 0; i < 12; i++) uidHex += ('0' + (p[6 + i] & 0xFF).toString(16)).slice(-2);
      return { ok: true, kind: 'uid', uidHex, rsv, authCap, licensed };
    }
    if (p[2] === AUTH_TYPE_CHUNK) {
      const mask = (p[6] & 0xFF) | ((p[7] & 0xFF) << 8);
      return { ok: true, kind: 'chunk', idx: p[3] & 0xFF, mask, rsv, authCap, licensed };
    }
    if (p[2] === AUTH_TYPE_COMMIT) {
      return { ok: true, kind: 'commit', rc: p[3] & 0xFF, rsv, authCap, licensed };
    }
    return bad('未知授权应答类型 0x' + p[2].toString(16));
  }

  function decodePage(payload) {
    const p = Array.prototype.slice.call(payload);
    const bad = (r) => ({ ok: false, reason: r });
    if (p.length !== SW_PAGE_LEN) return bad(`页帧长度必须 ${SW_PAGE_LEN}（实际 ${p.length}）`);
    if (p[0] !== 0x58 || p[1] !== 0x54) return bad(`标记不是 58 54（'XT'），实际 ${p[0].toString(16)} ${p[1].toString(16)}`);
    // ★ 页数自适应：老固件报 4，0x370 侦察版报 5。不再硬卡 SW_PAGES，
    //   否则新固件配旧网页会整个读不出开关。上界用 SW_PAGES_MAX 兜住。
    if (p[3] < 1 || p[3] > SW_PAGES_MAX) return bad(`总页数越界（实际 ${p[3]}，允许 1..${SW_PAGES_MAX}）`);
    if (p[4] !== SW_VER) return bad(`协议版本应为 ${SW_VER}（实际 ${p[4]}）`);
    if (p[2] >= p[3]) return bad(`页码非法 ${p[2]}（共 ${p[3]} 页）`);
    // rsv（p[5]）在新版固件里承载能力位：bit0=authCap、bit1=licensed。
    // 老固件为 0。允许 0 / 0x01 / 0x03，其它值视为非法。
    const rsv = p[5] & 0xFF;
    if (rsv !== 0x00 && rsv !== 0x01 && rsv !== 0x03) return bad(`rsv 保留位非法（实际 0x${rsv.toString(16)}）`);
    return {
      ok: true, page: p[2], pages: p[3], ver: p[4], rsv,
      authCap: !!(rsv & SW_CAP_AUTH), licensed: !!(rsv & SW_CAP_LICENSED),
      data: p.slice(6, 6 + SW_PAGE_DATA),
    };
  }

  function imageFromPages(pages) {
    const seg = {};
    let total = 0;
    for (const pg of pages) {
      if (!pg || pg.ok !== true) continue;
      if (!pg.data || pg.data.length !== SW_PAGE_DATA) continue;
      seg[pg.page] = pg.data.slice();
      if (pg.pages > total) total = pg.pages;
    }
    if (!total) return null;
    const img = [];
    for (let i = 0; i < total; i++) {
      if (!seg[i]) return null;
      img.push.apply(img, seg[i]);
    }
    return img;
  }

  const DIAG1 = [['seen399',0x01],['apOn',0x02],['tplOk',0x04],['ckOk',0x08],
                 ['tlscOn',0x10],['fused',0x20],['sw293',0x40],['sw3fd',0x80]];
  const DIAG2 = [['lenBad',0x01],['tplStaleReject',0x02],['c3cLive',0x04],['msAlive',0x08],
                 ['dndActive',0x10],['dndFired',0x20],['dndManual',0x40],['dndNoTpl',0x80]];

  function decodeStatus(img) {
    const p = Array.prototype.slice.call(img);
    if (p.length < SW_IMAGE_LEN) return { ok: false, reason: `镜像至少 ${SW_IMAGE_LEN} 字节（实际 ${p.length}）` };
    const le = (p[0] | p[1] << 8 | p[2] << 16 | p[3] << 24) >>> 0;
    const be = (p[3] | p[2] << 8 | p[1] << 16 | p[0] << 24) >>> 0;
    if (le !== SW_MAGIC && be !== SW_MAGIC) return { ok: false, reason: `magic 不匹配（0x${le.toString(16)}）` };
    const big = le !== SW_MAGIC;
    const u16 = (o) => big ? ((p[o] << 8) | p[o + 1]) : ((p[o + 1] << 8) | p[o]);
    const u32 = (o) => big
      ? ((p[o] << 24) | (p[o + 1] << 16) | (p[o + 2] << 8) | p[o + 3]) >>> 0
      : ((p[o + 3] << 24) | (p[o + 2] << 16) | (p[o + 1] << 8) | p[o]) >>> 0;
    const bits = (v, tbl) => { const o = {}; for (const [k, m] of tbl) o[k] = !!(v & m); return o; };
    // 第 5 页（0x370 侦察）：镜像 >= 60 字节时才有
    const pg5 = p.length >= 60 ? p.slice(48, 60) : null;
    const epas = pg5 ? {
      present: pg5[9] === 0x37,                 // '7' 收到过 / '-' 没收到
      cnt: (pg5[0] | (pg5[1] << 8)) & 0xFFFF,   // 收帧计数
      counter: pg5[2] & 0x0F,                   // byte6 counter 低 4 位
      status: pg5[3] & 0xFF,                    // byte0 status nibble
      torqueHi: pg5[4],                         // byte1 高字节
      torqueLo: pg5[5],                         // byte3 低字节
      ckOk: pg5[6],                             // 校验自检命中累计
      dlc: pg5[7],
      hol: pg5[8],                              // byte4 handsOnLevel 区域
    } : null;
    return {
      ok: true, bigEndian: big,
      flags: p[4], flagsBits: bits(p[4], Object.entries(FLAG).map(([k, v]) => [k, v])),
      diag: p[5], diagBits: bits(p[5], DIAG1),
      diag2: p[6], diag2Bits: bits(p[6], DIAG2),
      ckGood: u16(8), can3fdBus: u16(10),
      fltCan1Slot2: u16(12), fltCan1Slot3: u16(14),
      fltCan2Slot2: u16(16), fltCan2Slot3: u16(18),
      inj293: u32(20), inj3fdSet: u32(24), inj3fdClear: u32(28),
      txFail: u32(32), cnt293Can1: u32(36), cnt293Can2: u32(40), cnt3fdCan1: u32(44),
      epas,
    };
  }

  // ── 版本串 ───────────────────────────────────────────────────────────
  function isVrVersion(v) {
    if (!v) return false;
    const body = String(v).replace(/^MCU_V/, '').split('_')[0].toUpperCase();
    return /R3B|R3C|R3D|R4/.test(body);
  }
  function isVr4Version(v) {
    if (!v) return false;
    return String(v).replace(/^MCU_V/, '').split('_')[0].toUpperCase().indexOf('R4') >= 0;
  }

  // ── 固件版本比较与「新版通信协议」判定 ─────────────────────────────────
  // 版本串形如 MCU_V1.1.49_261105：取最后一段按 2 位一组解析成数字数组再逐段比大小。
  // 新版固件（2026-11-30 起）要求 mcuVersion >= MCU_V0.1.17_250422 才算带授权握手；
  // 更老的固件没有 authCap，网页应提示「先升级固件」。
  const MIN_NEW_PROTO_VERSION = 'MCU_V0.1.17_250422';
  function decomposeVersion(v) {
    const tail = String(v || '').split('_').pop() || '';
    const out = [];
    for (let i = 0; i < tail.length; i += 2) out.push(Number(tail.substring(i, i + 2)));
    return out.length ? out : [0];
  }
  /** a >= b 返回 true */
  function compareVersion(a, b) {
    if (a === b) return true;
    const t = decomposeVersion(a), n = decomposeVersion(b);
    for (let i = 0; i < n.length; i++) {
      const x = Number(t[i]) || 0, y = Number(n[i]) || 0;
      if (x !== y) return x > y;
    }
    return true;
  }
  function isNewDialProtocol(opts) {
    opts = opts || {};
    const dv = opts.dashboardOtaVersion || '';
    // 表盘 OTA 串里若既不是 HANCN 也不是 HUARN，视为老版表盘协议
    if (dv && dv.indexOf('HANCN') < 0 && dv.indexOf('HUARN') < 0) return false;
    return compareVersion(opts.mcuVersion || '', MIN_NEW_PROTO_VERSION);
  }

  const hex = (arr) => Array.prototype.map.call(arr, (b) => (b & 0xFF).toString(16).padStart(2, '0')).join(' ');

  return {
    UUID, CMD_BOX, CMD_OTA, CMD_DIAL, FW_TYPE, FLAG, FLAG_ALL,
    SW_IMAGE_LEN, SW_PAGE_LEN, SW_PAGE_DATA, SW_PAGES, SW_MAGIC,
    AUTH_PROTO_VER, AUTH_TYPE_UID, AUTH_TYPE_CHUNK, AUTH_TYPE_COMMIT, SW_CAP_AUTH, SW_CAP_LICENSED,
    MIN_NEW_PROTO_VERSION,
    beBytes, buildFrame, parseFrame, FrameSplitter,
    crc32Official, crcStep, CRC_TABLE,
    otaInfoFrame, otaDataFrame, otaVersionFrame, otaResultFrame, otaResultMeaning,
    swSetFrame, swQueryFrame, swProbeFrame, swProbeRearmFrame,
    swCovertSaveFrame, swCovertQueryFrame,
    swBuildAuthUidFrame, swBuildAuthChunkFrame, swBuildAuthCommitFrame, swDecodeAuthReply,
    decodePage, imageFromPages, decodeStatus,
    decomposeVersion, compareVersion, isNewDialProtocol,
    isVrVersion, isVr4Version, hex,
  };
}));