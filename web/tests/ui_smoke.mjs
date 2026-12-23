// web/tests/ui_smoke.mjs —— 界面结构验收（无浏览器，纯字符串渲染 + 静态不变式）
//
// 验收三件事：
//   1. Swift 侧的 accessibilityIdentifier 全部落到 data-testid（含动态展开项）
//   2. base.css 里不出现字面色值（颜色必须来自 tokens.css）
//   3. 关键结构：四个板块都渲染得出、开关反向位按 bit3=0 → 开、进度按百分比显示
//
// 运行：node web/tests/ui_smoke.mjs

import { readFileSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

import * as h from '../src/ui.mjs';
import * as data from '../src/data.mjs';
import { initialState, sampleStatus } from '../src/state.mjs';
import * as connection from '../src/panels/connection.mjs';
import * as firmware from '../src/panels/firmware.mjs';
import * as switches from '../src/panels/switches.mjs';
import * as diagnostics from '../src/panels/diagnostics.mjs';
import * as sheets from '../src/sheets.mjs';

const here = path.dirname(fileURLToPath(import.meta.url));
const WEB = path.join(here, '..');

let pass = 0;
const fails = [];

function ctxFor(state) {
  return {
    state,
    h,
    act: new Proxy({}, { get: () => () => {} }),
    switchGroups: data.SWITCH_GROUPS,
    additionalSwitches: data.ADDITIONAL_SWITCHES,
    localSwitchGroups: data.LOCAL_SWITCH_GROUPS,
    switchProfiles: data.SWITCH_PROFILES,
    allSwitches: data.allSwitches,
    diag1: data.DIAG1,
    diag2: data.DIAG2,
    flag: data.FLAG,
  };
}

function renderAll(state) {
  const ctx = ctxFor(state);
  return {
    connection: connection.render(ctx),
    firmware: firmware.render(ctx),
    switches: switches.render(ctx),
    diagnostics: diagnostics.render(ctx),
    sheets: ROUTES.map((r) => {
      state.ui.sheet = r;
      return sheets.render(ctx);
    }).join('\n'),
    ctx,
  };
}

const ROUTES = sheets.ROUTES || [];

/** 模块源码，用于「点击后才出现」的标识（例如删除确认按钮）做存在性核对 */
const SOURCES = ['panels/connection.mjs', 'panels/firmware.mjs', 'panels/switches.mjs', 'panels/diagnostics.mjs', 'sheets.mjs']
  .map((p) => {
    try {
      return readFileSync(path.join(WEB, 'src', p), 'utf8');
    } catch {
      return '';
    }
  })
  .join('\n');

function must(id, html, note) {
  if (html.includes(id)) {
    pass += 1;
    return;
  }
  if (SOURCES.includes(id)) {
    pass += 1;
    return;
  }
  fails.push(`缺标识 ${id}${note ? '（' + note + '）' : ''}`);
}

// ── 构造状态 ──────────────────────────────────────────────────────────
const st = initialState();
st.connection.status = 'ready';
st.connection.deviceName = 'XiaoteBox-A1';
st.connection.firmwareVersion = 'MCU_V1.1.49_261105';
st.switches.channel = 'v5';
st.switches.flags = 0x02 | 0x10; // TLSSC_3FD + GOG_GATE，GOG(bit3)=0 → 反向位显示为开
st.switches.intentFlags = st.switches.flags;
st.switches.extFlags = 0;
st.switches.intentExtFlags = 0;
st.switches.status = sampleStatus(st.switches.flags, 0x88);
st.firmware.bundledLoaded = true;
st.firmware.bundledVerified = 14;
st.firmware.bundled = [
  {
    id: 'mcu_1.1.49_dialcompat_unlocked',
    file: 'mcu_1.1.49_dialcompat_unlocked.bin',
    label: '★★ 解锁版·新版稳定（无需激活）｜3/Y｜官方表盘兼容｜AP自动变道+红绿灯',
    group: '解锁版',
    size: 61248,
    crcHex: '169EA02E',
    md5t: '676F63B63DE55FCF',
    sha256: 'e04b48e4608f3684',
    version: 'MCU_V1.1.49_261105',
    note: '未实车验证，刷前留回滚。',
    bundled: true,
  },
  {
    id: 'A1_stock_1.1.49',
    file: 'A1_stock_1.1.49.bin',
    label: '官方原版 1.1.49（回退出入口｜刷出问题刷回它｜不带 AP 免打扰）',
    group: '官方原版',
    size: 48572,
    crcHex: '0BF2721F',
    md5t: '030788716432B472',
    sha256: 'e3560b8ce08166d8',
    version: 'MCU_V1.1.49_261105',
    note: '官方原版固件，完全未改动。',
    bundled: true,
  },
  {
    id: 'archive_mcu_1.1.49_dialcompat',
    file: 'mcu_1.1.49_dialcompat.bin',
    label: '稳定版·表盘兼容（归档）',
    group: '归档',
    size: 53816,
    crcHex: '4FF374E3',
    md5t: 'D86F5188700A0F6F',
    sha256: 'archive-test',
    version: 'MCU_V1.1.49_261105',
    note: '归档测试固件',
    bundled: true,
  },
];
st.firmware.selected = st.firmware.bundled[0]; // 解锁版：note 含「未实车验证」→ 用于验 firmware.warning
st.firmware.preflight = {
  'A1_stock_1.1.49': {
    ok: true,
    items: [
      { label: '文件长度', expect: '48572', actual: '48572', ok: true },
      { label: 'CRC32', expect: '0BF2721F', actual: '0BF2721F', ok: true },
    ],
    notes: ['前 256 字节不参与 CRC 校验'],
  },
};
st.firmware.local = [
  // 一条可用的本地固件（带 id，删除确认以 id 为键）
  { id: 'local:my-local.bin', name: 'my-local.bin', size: 53816, ok: true, crcHex: 'ABCD1234' },
  // 一条内容没取到的（只可能是老浏览器或读失败）：要留在列表里但不可选
  { id: 'local:broken.bin', name: 'broken.bin', size: 3, ok: false, crcHex: '' },
];
st.logs.mode = 'detailed';
st.logs.detailOpen = true;
st.logs.hasCopied = true;
st.logs.entries = [
  { time: '10:00:01', level: 'info', text: '已连接 XiaoteBox-A1', frame: '' },
  { time: '10:00:02', level: 'warn', text: '写回读不一致', frame: '55 aa 82 02 00 01 02 86' },
];
st.ota.state = 'flashing';
st.ota.progress = 0.42;
st.ota.message = '写入第 80 / 190 包';
st.ui.switchConfirm = {
  id: 'TLSSC_331',
  on: true,
  title: '确认开启「红绿灯防封恢复」？',
  message: '开启红绿灯防封恢复后可能触发车机黑屏重启。',
};
st.ui.allOffConfirm = true;

const out = renderAll(st);
const stV3 = {
  ...st,
  switches: {
    ...st.switches,
    profileMode: 'manual',
    manualProfile: 'standard',
    profile: 'standard',
    extFlags: 0,
    intentExtFlags: 0,
  },
  ui: { ...st.ui, switchConfirm: null, allOffConfirm: false },
};
const outV3 = renderAll(stV3);
const stUnknown = {
  ...st,
  switches: {
    ...st.switches,
    profileMode: 'auto',
    manualProfile: null,
    profile: 'unknown',
    status: sampleStatus(st.switches.flags, 0x00),
  },
  ui: { ...st.ui, switchConfirm: null, allOffConfirm: false },
};
const outUnknown = renderAll(stUnknown);
const stReading = {
  ...st,
  switches: { ...st.switches, profileMode: 'auto', manualProfile: null, profile: 'unknown', isReading: true, status: null },
  ui: { ...st.ui, switchConfirm: null, allOffConfirm: false },
};
const outReading = renderAll(stReading);
const all = [out.connection, out.firmware, out.switches, out.diagnostics, out.sheets, outV3.switches, outUnknown.switches, outReading.switches].join('\n');

// ── 1. Swift 侧标识全覆盖 ─────────────────────────────────────────────
const STATIC_IDS = [
  'connection.search',
  'connection.content',
  'connection.status',
  'diagnostics.list',
  'uiTest.dynamicTypeSize',
  'firmware.content',
  'firmware.trigger.selection',
  'firmware.trigger.preflight',
  'firmware.trigger.options',
  'firmware.import',
  'firmware.result',
  'firmware.consent',
  'firmware.start',
  'firmware.block-reason',
  'firmware.warning',
  'log.preview.message',
  'log.disclosure',
  'log.export',
  'log.copy',
  'log.actions',
  'log.panel.header',
  'log.mode',
  'log.follow',
  'log.latest',
  'log.panel',
  'log.detail.back',
  'switches.header-card',
  'switches.content',
  'switch-state-badge',
  'switch-state-refresh',
  'switch-all-off',
  'switch-profile-picker',
  'switch-profile-option-auto',
  'switch-profile-option-localClone',
  'switch-profile-option-standard',
  'switch-profile-hint',
  'switch-profile-reading',
  'switch-confirm-ok',
  'switch-confirm-cancel',
  'firmware.preflight.notes',
  'firmware.retries',
  'firmware.gap',
  'firmware.local.delete-result',
  'firmware.local.delete.confirm',
];
for (const id of STATIC_IDS) must(id, all);

// 动态展开：分组卡、开关条目、固件行、弹层
for (const g of data.SWITCH_GROUPS) must(`switch-card-${g.id}`, all);
for (const s of data.allSwitches()) must(`feature-switch-${s.id}`, all);
for (const r of ROUTES) {
  must(`firmware.popup.${r}`, all);
  must(`firmware.popup.close.${r}`, all);
}
for (const f of st.firmware.bundled) must(`firmware.choice.${f.id}`, all);
for (const f of st.firmware.local) {
  must(`firmware.local.${f.name}`, all);
  must(`firmware.local.delete.${f.name}`, all);
}

// 方案切换器：自动在前，标准固件、V3固件在后；reserved=0x88 自动识别标准固件，V3 手动方案显示 EAP/召唤（实验性）
{
  const iAuto = out.switches.indexOf('data-testid="switch-profile-option-auto"');
  const iStd = out.switches.indexOf('data-testid="switch-profile-option-localClone"');
  const iV3 = out.switches.indexOf('data-testid="switch-profile-option-standard"');
  if (iAuto >= 0 && iStd > iAuto && iV3 > iStd) pass += 1;
  else fails.push('高级功能方案切换器顺序错误：自动 → 标准固件 → V3固件');
  if (out.switches.includes('feature-switch-TLSSC_331')
      && out.switches.includes('feature-switch-AUTO_BLINKER') && out.switches.includes('feature-switch-SUMMON_R79')) pass += 1;
  else fails.push('自动识别的标准固件方案未渲染高级开关');
  if (!out.switches.includes('data-testid="feature-switch-EAP"') && !out.switches.includes('data-testid="feature-switch-SUMMON"')) pass += 1;
  else fails.push('标准固件方案不应渲染 EAP/召唤');
  if (outV3.switches.includes('data-testid="feature-switch-EAP"')
      && outV3.switches.includes('data-testid="feature-switch-SUMMON"')) pass += 1;
  else fails.push('V3固件方案未渲染 EAP/召唤');
  if (!outV3.switches.includes('feature-switch-TLSSC_331') && !outV3.switches.includes('feature-switch-AUTO_BLINKER')) pass += 1;
  else fails.push('V3固件方案不应渲染标准固件高级开关');
  if (!out.switches.includes('需确认当前固件') && !out.switches.includes('确认专属固件')
      && !out.switches.includes('switch-v3-')) pass += 1;
  else fails.push('仍存在已移除的专属固件确认 UI');
  if (out.switches.includes('data-testid="switch-confirm-card"')) pass += 1;
  else fails.push('标准固件风险开关确认卡未渲染');
  if (!out.switches.includes('基础功能（标准固件') && !out.switches.includes('基础五项为两种固件通用')) pass += 1;
  else fails.push('基础功能通用说明文案仍被渲染');
  if (outUnknown.switches.includes('无法自动识别固件类型') && !outUnknown.switches.includes('reserved=')
      && !outUnknown.switches.includes('基础五项通用')
      && !outUnknown.switches.includes('feature-switch-TLSSC_331')
      && !outUnknown.switches.includes('feature-switch-EAP')
      && outUnknown.switches.includes('feature-switch-AP_293')
      && outUnknown.switches.includes('固件类型未识别；高级功能需手动选择方案后才会显示和写入。')) pass += 1;
  else fails.push('未识别固件保守回退未只显示基础五项');
  if (outReading.switches.includes('正在读取固件信息') && outReading.switches.includes('读取完成后将自动识别高级功能方案。')
      && !outReading.switches.includes('未识别固件类型') && !outReading.switches.includes('固件类型未识别')) pass += 1;
  else fails.push('读取状态仍误显未识别固件类型');
}

// 归档入口：主列表不按旧分类展示，归档固件收进「归档固件」入口
if (out.sheets.includes('data-testid="firmware.archive.entry"') && out.sheets.includes('归档固件（1）')
    && out.sheets.includes('data-testid="firmware.choice.archive_mcu_1.1.49_dialcompat"')) pass += 1;
else fails.push('归档固件入口未渲染归档条目');
if (!out.sheets.includes('<span class="badge">解锁版</span>') && !out.sheets.includes('<span class="badge">官方原版</span>')) pass += 1;
else fails.push('固件选择列表仍显示旧分类徽章');

// 全部关闭确认卡与扩展诊断折叠区
if (out.switches.includes('switch-all-off-confirm-card') && out.switches.includes('switch-all-off-confirm')) pass += 1;
else fails.push('全部关闭确认卡未渲染');
if (out.diagnostics.includes('data-testid="diagnostics.extended"')) pass += 1;
else fails.push('扩展诊断折叠区未渲染');

// 未预检时不允许开始刷写
{
  const gate = initialState();
  gate.connection.status = 'ready';
  gate.firmware.bundledLoaded = true;
  gate.firmware.selected = { id: 'fw1', file: 'fw1.bin', label: '测试固件', group: '测试', size: 1000 };
  gate.firmware.flashAgree = true;
  const g = renderAll(gate);
  if (g.firmware.includes('请先完成预检') && /data-testid="firmware.start"[^>]*disabled/.test(g.firmware)) pass += 1;
  else fails.push('未预检时开始刷写没有被拦截');
}

// ── 2. base.css 不得出现字面色值 ──────────────────────────────────────
const css = readFileSync(path.join(WEB, 'src/styles/base.css'), 'utf8');
const hex = css.match(/#[0-9a-fA-F]{3,8}\b/g) || [];
if (hex.length) {
  fails.push(`base.css 出现字面色值：${[...new Set(hex)].join(' ')}（颜色必须来自 tokens.css）`);
} else {
  pass += 1;
}

// ── 3. 关键结构断言 ───────────────────────────────────────────────────
// 反向位：GOG(bit3)=0 时界面应为「开」
const gog = out.switches.match(/aria-checked="(\w+)"[^>]*data-testid="feature-switch-GOG"/) ||
  out.switches.match(/data-testid="feature-switch-GOG"[^>]*aria-checked="(\w+)"/);
if (gog && gog[1] === 'true') pass += 1;
else fails.push(`GOG 反向位渲染错误：期望 aria-checked="true"（bit3=0），实际 ${gog ? gog[1] : '未找到'}`);

// 非反向位：TLSSC_3FD(bit1)=1 → 开
const tlsc = out.switches.match(/aria-checked="(\w+)"[^>]*data-testid="feature-switch-TLSSC_3FD"/) ||
  out.switches.match(/data-testid="feature-switch-TLSSC_3FD"[^>]*aria-checked="(\w+)"/);
if (tlsc && tlsc[1] === 'true') pass += 1;
else fails.push(`TLSSC_3FD 渲染错误：期望 true，实际 ${tlsc ? tlsc[1] : '未找到'}`);

// 进度百分比
if (out.firmware.includes('42%')) pass += 1;
else fails.push('刷写进度未按 42% 渲染');

// 原始帧只在详细模式出现
if (out.diagnostics.includes('55 aa 82 02 00 01 02 86')) pass += 1;
else fails.push('详细模式未显示原始帧');

// 本地固件：删除按钮必须带稳定键（删除确认以 id 为键，同名条目不会互相顶掉）
if (/data-delete-key="local:my-local\.bin"/.test(out.sheets)) pass += 1;
else fails.push('本地固件删除按钮缺少 data-delete-key');

// 内容没取到的本地固件：留在列表里给人看见，但不许点选
{
  const broken = out.sheets.match(
    /<(?:div|button)\b(?=[^>]*\bclass="[^"]*\blist__row\b[^"]*")(?=[^>]*data-testid="firmware\.choice\.local:broken\.bin")[^>]*>/,
  );
  if (!broken) {
    fails.push('内容没取到的本地固件在选择弹层里没渲染出来');
  } else if (!/aria-disabled="true"/.test(broken[0]) || /data-action/.test(broken[0])) {
    fails.push(`内容没取到的本地固件仍可点选：${broken[0].slice(0, 140)}`);
  } else {
    pass += 1;
  }
  const good = out.sheets.match(
    /<button\b(?=[^>]*data-testid="firmware\.choice\.local:my-local\.bin")[^>]*>/,
  );
  if (good && /data-action="select-firmware"/.test(good[0]) && !/aria-disabled/.test(good[0])) pass += 1;
  else fails.push(`可用的本地固件行不能选择：${good ? good[0].slice(0, 140) : '未找到'}`);
}

// 中文文案抽查（防止出现英文占位）
for (const [label, html] of Object.entries({ 连接: out.connection, 固件: out.firmware, 开关: out.switches, 诊断: out.diagnostics })) {
  if (/TODO|Lorem|undefined|null/.test(html)) fails.push(`${label}面板出现占位或空值文本`);
  else pass += 1;
}

// ── 汇总 ───────────────────────────────────────────────────────────────
console.log(`界面结构验收：通过 ${pass} / 失败 ${fails.length}`);
if (fails.length) {
  console.error(fails.join('\n'));
  process.exit(1);
}
