// web/src/data.mjs —— 静态数据，与 Swift 侧一一对应。
// 开关分组与文案取自 XiaoteBox/UI/ContentView.swift（standardSwitchGroups / additionalSwitches）；
// 位定义取自 XiaoteBox/Core 与 vendor/xtbox-protocol.js（同一代，数值一致）。

/** 开关位（与 vendor 的 FLAG 及 Swift 的 XTSwitch.flags 一致） */
export const FLAG = {
  AP_293: 0x01,
  TLSSC_3FD: 0x02,
  DND: 0x04,
  GOG: 0x08, // 反向位：0 = 开
  GOG_GATE: 0x10,
  EAP: 0x20,
  SUMMON: 0x40,
};

export const FLAG_ALL = 0x7f;

/** 主开关分组：每组的 main + additions 各自独立成条目，分组只影响卡片排布 */
export const SWITCH_GROUPS = [
  {
    id: 'AP_293',
    main: {
      id: 'AP_293',
      label: 'AP 自动变道',
      description:
        '标准 AP 激活期间，打转向灯拨杆到底即可自动变道；开启时会自动关闭 EAP 界面层级注入',
    },
    additions: [],
  },
  {
    id: 'TLSSC_3FD',
    main: {
      id: 'TLSSC_3FD',
      label: '红绿灯自动启停',
      description: 'AP 激活期间支持红绿灯自动识别启停',
    },
    additions: [
      {
        id: 'GOG_GATE',
        label: '高速自动暂停',
        description: '仅对红绿灯自动启停生效：驶入封闭高速自动暂停，下高速后恢复',
      },
      {
        id: 'GOG',
        label: '绿灯续行',
        description: '行驶中遇绿灯且前方有引导车时，尝试免确认跟车通过（红灯刹停后仍需手动起步）',
        experimental: true,
      },
    ],
  },
  {
    id: 'DND',
    main: {
      id: 'DND',
      label: '辅助AP提醒',
      description: '自动辅助处理AP开启时的提醒',
    },
    additions: [],
  },
];

/** 额外开关（需专属固件） */
export const ADDITIONAL_SWITCHES = [
  {
    id: 'EAP',
    label: 'EAP 界面层级注入',
    description:
      '需已安装支持此功能的专属固件。启用界面层级注入与自动泊车；开启时会自动关闭 AP 自动变道。',
    specialFirmware: true,
  },
  {
    id: 'SUMMON',
    label: '召唤解锁',
    description: '需已安装支持此功能的专属固件。单独控制召唤解锁，实际效果取决于当前固件与车辆条件。',
    specialFirmware: true,
  },
];

/** 扁平化的全部开关条目（顺序 = 界面出现顺序） */
export function allSwitches() {
  const out = [];
  for (const g of SWITCH_GROUPS) {
    out.push(g.main, ...g.additions);
  }
  out.push(...ADDITIONAL_SWITCHES);
  return out;
}

/** 互斥规则（与 Swift 的开关规则回归一致）：开启 EAP 关 AP_293，反之亦然 */
export const EXCLUSIVE = [
  ['EAP', 'AP_293'],
];

/** 诊断面板里的 diag / diag2 位名，取自 vendor decodeStatus */
export const DIAG1 = [
  ['seen399', '收到 0x399'],
  ['apOn', 'AP 已开'],
  ['tplOk', '模板正常'],
  ['ckOk', '校验正常'],
  ['tlscOn', '红绿灯已开'],
  ['fused', '已融合'],
  ['sw293', '开关 0x293'],
  ['sw3fd', '开关 0x3FD'],
];

export const DIAG2 = [
  ['lenBad', '长度异常'],
  ['tplStaleReject', '模板过期被拒'],
  ['c3cLive', '0x3C2 活跃'],
  ['msAlive', '主状态活跃'],
  ['dndActive', '免打扰生效'],
  ['dndFired', '免打扰已触发'],
  ['dndManual', '免打扰手动'],
  ['dndNoTpl', '免打扰无模板'],
];

/** 固件清单（运行时从 fw/manifest.json 拉取；这里只是默认值，便于离线预览） */
export const FW_MANIFEST_URL = new URL('../fw/manifest.json', import.meta.url).href;

/** 固件 .bin 的绝对地址（与清单同目录，浏览器与 node 都用 import.meta.url 拼） */
export function firmwareUrl(file) {
  return new URL('../fw/' + file, import.meta.url).href;
}

/**
 * 单个开关拨动后的 flags 字节。
 * GOG 是反向位（位为 0 才表示"开"）；EXCLUSIVE 里成对的开关互斥，开一个要关另一个。
 * mock 与真实传输共用这一份，避免两处算得不一样。
 */
export function nextFlags(current, id, on) {
  const bit = FLAG[id];
  if (bit == null) throw new Error(`未知开关 ${id}`);
  const invert = id === 'GOG';
  const base = current & 0xff;
  let next = on ? (invert ? base & ~bit : base | bit) & 0xff : (invert ? base | bit : base & ~bit) & 0xff;
  if (on) {
    for (const [a, b] of EXCLUSIVE) {
      const other = id === a ? b : id === b ? a : null;
      if (!other) continue;
      const ob = FLAG[other];
      if (ob) next = next & ~ob & 0xff;
    }
  }
  return next;
}
