// web/tests/vectors.mjs —— 协议向量自检（纯 node，无第三方依赖）
//
// 用 web/vendor/ 的原厂协议库算一遍，与固定向量比对。
// 覆盖：帧构造（开关/OTA/隐道/授权）、官方 CRC32、状态页解码、拆帧器、版本判定。
// 帧字节来源：原厂刷写台逆向报告 §4 的实帧样例；固件向量来自 web/fw/*.bin。
//
// 运行：node web/tests/vectors.mjs

import { createRequire } from 'node:module';
import { readFileSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const require = createRequire(import.meta.url);
const P = require('../vendor/xtbox-protocol.js');
const O = require('../vendor/ota.js');

const here = path.dirname(fileURLToPath(import.meta.url));
const FW = path.join(here, '..', 'fw');
const hex = (a) => Array.from(a, (b) => (b & 0xFF).toString(16).padStart(2, '0')).join('');

let pass = 0;
let fail = 0;
const bad = [];

function eq(name, actual, expected) {
  const a = typeof actual === 'string' ? actual : hex(actual);
  const e = typeof expected === 'string' ? expected : hex(expected);
  if (a === e) {
    pass += 1;
    return true;
  }
  fail += 1;
  bad.push(`${name}\n    实际 ${a}\n    期望 ${e}`);
  return false;
}

function ok(name, cond, detail) {
  if (cond) {
    pass += 1;
    return true;
  }
  fail += 1;
  bad.push(`${name}${detail ? '\n    ' + detail : ''}`);
  return false;
}

// ── 1. 开关帧 ──────────────────────────────────────────────────────────
eq('写 flags=0x7F', P.swSetFrame(0x7f), '55aa820100017f02');
eq('读状态页 2', P.swQueryFrame(2), '55aa820200010286');

// ── 2. OTA 帧 ──────────────────────────────────────────────────────────
eq('OTA 版本查询', P.otaVersionFrame(0), '55aa720000010072');
eq('OTA 取校验结果', P.otaResultFrame(), '55aa7204000075');

// A1_stock 1.1.49：48572 B / CRC 0x0BF2721F / 190 包
eq(
  'OTA info(A1_stock)',
  P.otaInfoFrame(0, { packetLength: 256, totalNumber: 190, totalLength: 48572, crcData: 0x0bf2721f }),
  '55aa7202000d00010000be0000bdbc0bf2721f46',
);

// 数据包 #1（A1_stock 前 4 字节 08 e2 01 20）——与报告样例前缀一致
const a1 = new Uint8Array(readFileSync(path.join(FW, 'A1_stock_1.1.49.bin')));
const pkt1 = P.otaDataFrame(0, 1, a1.slice(0, 256));
eq('OTA 数据包 #1 前缀', hex(pkt1.slice(0, 15)), '55aa72030105000100000108e20120');
eq('OTA 数据包 #1 总长', pkt1.length, 4 + 2 + 261 + 1);
eq('OTA 数据包 #1 校验和', pkt1[pkt1.length - 1], pkt1.slice(0, -1).reduce((x, y) => (x + y) & 0xff, 0));

// ── 3. 隐道（开关落盘 / 读回）──────────────────────────────────────────
eq('隐道存开关 0x7F', P.swCovertSaveFrame(0x7f, { apTime: 1, apNumber: 1 }), '55aa90000006ffff0101a72f6b');
eq('隐道读开关 p1', P.swCovertQueryFrame(1, { apTime: 1, apNumber: 1 }), '55aa90000006ffff0101ff31c5');

// ── 4. 授权握手帧 ──────────────────────────────────────────────────────
eq('授权 UID 查询', P.swBuildAuthUidFrame({}), '55aa9000000600000000001fb4');
eq('授权 分块#0', P.swBuildAuthChunkFrame({}, 0, [0xaa, 0xbb, 0xcc, 0xdd, 0xee]), '55aa90000006aabbccddee10a1');
eq('授权 提交', P.swBuildAuthCommitFrame({}), '55aa9000000600000000001eb3');
eq('授权 seat=1 UID', P.swBuildAuthUidFrame({ driversSeat: 1 }).slice(-2), [0x5f, 0xf4]);
eq('授权 seat=2 分块#12', P.swBuildAuthChunkFrame({ driversSeat: 2 }, 12, [1, 2, 3, 4, 5]).slice(6, 12), [1, 2, 3, 4, 5, 0x9c]);

// ── 5. 官方 CRC32 ──────────────────────────────────────────────────────
const crcA1 = P.crc32Official(a1);
eq('CRC32(A1_stock)', crcA1.crcData, 0x0bf2721f);
eq('CRC32(A1_stock).totalNumber', crcA1.totalNumber, 190);
eq('CRC32(A1_stock).totalLength', crcA1.totalLength, 48572);
eq('CRC32(A1_stock).unprotectedPrefix', crcA1.unprotectedPrefix, 256);

// 所有内置固件 CRC 与清单一致
const man = JSON.parse(readFileSync(path.join(FW, 'manifest.json'), 'utf8'));
let crcOk = 0;
for (const ent of man.entries) {
  const data = new Uint8Array(readFileSync(path.join(FW, ent.file)));
  const r = P.crc32Official(data);
  if (r.crcData === parseInt(ent.crcHex, 16)) crcOk += 1;
  else bad.push(`CRC 不符 ${ent.file}：算出 ${r.crcData.toString(16)}，清单 ${ent.crcHex}`);
  const hdr = String.fromCharCode(...data.slice(0x25a, 0x25a + 16));
  if (hdr !== ent.md5t) bad.push(`md5t 不符 ${ent.file}：头 ${hdr}，清单 ${ent.md5t}`);
  if (data.length !== ent.size) bad.push(`size 不符 ${ent.file}`);
}
ok(`${man.entries.length} 个固件 CRC 全部一致`, crcOk === man.entries.length, `一致 ${crcOk}/${man.entries.length}`);

// ── 6. 状态页解码（48 字节镜像）────────────────────────────────────────
const img = new Array(48).fill(0);
img[0] = 0x30; img[1] = 0x34; img[2] = 0x54; img[3] = 0x58; // LE magic 0x58543430
img[4] = 0x7f; // flags 全开
img[5] = 0x41; // diag: seen399 | sw293
img[6] = 0x10; // diag2: dndActive

const st = P.decodeStatus(img);
ok('decodeStatus 成功', st.ok === true, st.reason);
eq('decodeStatus.flags', st.flags, 0x7f);
eq('decodeStatus.bigEndian', st.bigEndian, false);
eq('decodeStatus.diag', st.diag, 0x41);
ok('decodeStatus.flagsBits.SUMMON', st.flagsBits.SUMMON === true);
ok('decodeStatus.flagsBits.EAP', st.flagsBits.EAP === true);
ok('decodeStatus.flagsBits.GOG', st.flagsBits.GOG === true);
ok('decodeStatus.diagBits.seen399', st.diagBits.seen399 === true);
ok('decodeStatus.diagBits.sw293', st.diagBits.sw293 === true);
ok('decodeStatus.diagBits.apOn 为假', st.diagBits.apOn === false);
ok('decodeStatus.diag2Bits.dndActive', st.diag2Bits.dndActive === true);

// 大端 magic（镜像按 magic 出现方向判定）
const img2 = img.slice();
img2[0] = 0x58; img2[1] = 0x54; img2[2] = 0x34; img2[3] = 0x30;
const st2 = P.decodeStatus(img2);
ok('decodeStatus 大端', st2.ok === true && st2.bigEndian === true, st2.reason);

// 坏 magic 被拒
const badMagic = img.slice();
badMagic[0] = 0;
ok('decodeStatus 坏 magic 拒绝', P.decodeStatus(badMagic).ok === false);

// ── 7. 页帧解码 + 拼镜像 ──────────────────────────────────────────────
const pages = [];
for (let i = 0; i < 4; i++) {
  const p = [0x58, 0x54, i, 4, 3, 0].concat(img.slice(i * 12, i * 12 + 12));
  pages.push(P.decodePage(p));
}
ok('decodePage 4 页全成功', pages.every((p) => p.ok === true));
const back = P.imageFromPages(pages);
eq('imageFromPages 还原 48 字节', back, img);

// 第 5 页（0x370 侦察）自适应：pages=5 必须能解
const p5 = P.decodePage([0x58, 0x54, 4, 5, 3, 0].concat(new Array(12).fill(0)));
ok('decodePage pages=5 自适应', p5.ok === true && p5.pages === 5, p5.reason);

// rsv 只允许 0/1/3
ok('decodePage rsv=2 拒绝', P.decodePage([0x58, 0x54, 0, 4, 3, 2].concat(new Array(12).fill(0))).ok === false);
const pAuth = P.decodePage([0x58, 0x54, 0, 4, 3, 3].concat(new Array(12).fill(0)));
ok('decodePage rsv=3 → authCap+licensed', pAuth.ok === true && pAuth.authCap === true && pAuth.licensed === true);

// ── 8. 拆帧器（粘包/分包）─────────────────────────────────────────────
const sp = new P.FrameSplitter();
const f1 = P.swSetFrame(0x7f);
const f2 = P.swQueryFrame(1);
const out = [];
out.push(...sp.push([0x00, 0x55, 0x55, 0xaa, ...f1.slice(2), ...f2.slice(0, 3)]));
out.push(...sp.push([...f2.slice(3)]));
eq('FrameSplitter 粘包 → 2 帧', out.length, 2);
eq('FrameSplitter 帧 1', out[0], f1);
eq('FrameSplitter 帧 2', out[1], f2);

// ── 9. 版本判定 ────────────────────────────────────────────────────────
ok('isVr4Version(VR4B)', P.isVr4Version('MCU_VR4B1.1_261105') === true);
ok('isVrVersion(VR4B)', P.isVrVersion('MCU_VR4B1.1_261105') === true);
ok('isVrVersion(1.1.49) 为假', P.isVrVersion('MCU_V1.1.49_261105') === false);
ok('compareVersion(1.1.49 >= 1.1.17)', P.compareVersion('MCU_V1.1.49_261105', 'MCU_V0.1.17_250422') === true);
ok(
  'isNewDialProtocol 需 HANCN/HUARN',
  P.isNewDialProtocol({ mcuVersion: 'MCU_V1.1.49_261105', dashboardOtaVersion: 'x-HANCN-1' }) === true &&
    P.isNewDialProtocol({ mcuVersion: 'MCU_V1.1.49_261105', dashboardOtaVersion: 'x-OTHER' }) === false,
);
ok('otaResultMeaning 0=成功', P.otaResultMeaning(0) === '升级成功' && P.otaResultMeaning(1) === '升级成功');
ok('otaResultMeaning 2=失败', P.otaResultMeaning(2) === '升级失败');
ok('otaResultMeaning 3=超时', P.otaResultMeaning(3) === '升级超时');

// ── 汇总 ───────────────────────────────────────────────────────────────
console.log(`协议向量：通过 ${pass} / 失败 ${fail}`);
if (fail) {
  console.error(bad.join('\n'));
  process.exit(1);
}
