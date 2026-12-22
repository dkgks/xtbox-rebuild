// web/src/data.mjs —— 静态数据，与 Swift 侧一一对应。
// 开关分组与文案取自 XiaoteBox/UI/ContentView.swift（standardSwitchGroups / additionalSwitches）；
// 位定义取自 XiaoteBox/Core 与 vendor/xtbox-protocol.js（同一代，数值一致）。

/** 开关位（与 Swift 的 XTSwitch / 本地克隆高级开关一致） */
export const FLAG = {
  AP_293: 0x01,
  TLSSC_3FD: 0x02,
  DND: 0x04,
  GOG: 0x08, // 反向位：0 = 开
  GOG_GATE: 0x10,
  // V3 固件方案
  EAP: 0x20,
  SUMMON: 0x40,
  // 标准固件方案（本地克隆高级开关）
  TLSSC_331: 0x20,
  TLSSC_331_NR: 0x40,
  AB_STALKLESS: 0x80,
};

export const FLAG_ALL = 0x7f;
export const LOCAL_FLAG_ALL = 0xff;

/** 基础五项：标准固件与 V3 固件共用，始终按这组位读取/写入 */
export const BASIC_FLAG_MAP = {
  AP_293: 0x01,
  TLSSC_3FD: 0x02,
  DND: 0x04,
  GOG: 0x08,
  GOG_GATE: 0x10,
};
export const BASIC_FLAG_MASK = 0x1f;

/** 标准固件方案的扩展字节（flags2） */
export const EXT_FLAG = {
  AUTO_BLINKER: 0x01,
  SUMMON_R79: 0x02,
};
export const EXT_ALL = 0x03;

export const V3_FLAG_MAP = {
  ...BASIC_FLAG_MAP,
  EAP: 0x20,
  SUMMON: 0x40,
};

export const LOCAL_FLAG_MAP = {
  ...BASIC_FLAG_MAP,
  TLSSC_331: 0x20,
  TLSSC_331_NR: 0x40,
  AB_STALKLESS: 0x80,
};

/** 两套高级功能方案：顺序 = 页面手动选择顺序；基础五项不随方案切换 */
export const SWITCH_PROFILES = [
  { id: 'localClone', title: '标准固件' },
  { id: 'standard', title: 'V3固件' },
];
export const DEFAULT_SWITCH_PROFILE = 'unknown';

export function profileTitle(profile) {
  if (profile === 'unknown' || profile == null) return '未识别';
  const p = SWITCH_PROFILES.find((x) => x.id === profile);
  return p ? p.title : profile;
}

/**
 * 保守的固件类型自动识别：
 * - 标准固件（本地克隆）会在 reserved 报告能力位 (reserved & 0xA0) == 0x80；
 * - V3 固件（测试版V3）实际报告 reserved=0x00，与旧固件/未知固件相同，
 *   不能作为正向证据，因此返回 'unknown'，由用户手动选择高级功能方案。
 */
export function detectFirmwareProfile(reserved) {
  return localSupports331(reserved) ? 'localClone' : 'unknown';
}

/**
 * 当前生效的高级功能方案：
 * - 手动选择（profileMode === 'manual'）优先；
 * - 自动模式按 ready + 完整状态 + 通道 + reserved 能力位识别；
 * - 无法识别时返回 'unknown'（仅显示基础五项）。
 */
export function resolveSwitchProfile(state) {
  const sw = (state && state.switches) || {};
  const conn = (state && state.connection) || {};
  if (sw.profileMode === 'manual') {
    if (sw.manualProfile === 'localClone' || sw.manualProfile === 'standard') {
      return sw.manualProfile;
    }
    if (sw.profile === 'localClone' || sw.profile === 'standard') return sw.profile;
  } else if (sw.profileMode == null && (sw.profile === 'localClone' || sw.profile === 'standard')) {
    return sw.profile;
  }
  if (conn.status !== 'ready' || !sw.status) return 'unknown';
  if (!['v5', 'covert', 'legacy'].includes(sw.channel)) return 'unknown';
  return detectFirmwareProfile(sw.status.reserved);
}

/** 本地克隆（标准固件）能力位：reserved 报告 (reserved & 0xA0) == 0x80 */
export function localSupports331(reserved) {
  return ((Number(reserved) || 0) & 0xa0) === 0x80;
}

/** 标准固件扩展能力：reserved 报告 (reserved & 0xA8) == 0x88 */
export function localSupportsExt(reserved) {
  return ((Number(reserved) || 0) & 0xa8) === 0x88;
}

/** 标准固件扩展状态字节：bit0 自动打灯（reserved 0x10），bit1 召唤距离（reserved 0x04） */
export function localExtFromReserved(reserved) {
  const r = Number(reserved) || 0;
  let out = 0;
  if (r & 0x10) out |= 0x01;
  if (r & 0x04) out |= 0x02;
  return out;
}

export function localReservedWithExt(reserved, extFlags) {
  const ext = Number(extFlags) || 0;
  return (
    ((Number(reserved) || 0) & ~0x14) |
    (ext & 0x01 ? 0x10 : 0) |
    (ext & 0x02 ? 0x04 : 0)
  ) & 0xff;
}

export function localFlagMask(reserved) {
  let mask = 0x1f;
  if (localSupports331(reserved)) mask |= 0x60;
  if (localSupportsExt(reserved)) mask |= 0x80;
  return mask;
}

export function localExtMask(reserved) {
  return localSupportsExt(reserved) ? EXT_ALL : 0;
}

/** 主开关分组：每组的 main + additions 各自独立成条目，分组只影响卡片排布 */
export const SWITCH_GROUPS = [
  {
    id: 'AP_293',
    main: {
      id: 'AP_293',
      label: 'AP 自动变道',
      description:
        '标准 AP 激活期间，打转向灯拨杆到底即可自动变道；开启时会自动关闭 EAP 界面层级注入',
      localCloneDescription: '标准 AP 激活期间，打转向灯拨杆到底即可自动变道',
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

/** V3 固件方案的额外开关（实验性） */
export const ADDITIONAL_SWITCHES = [
  {
    id: 'EAP',
    label: 'EAP 界面层级注入',
    description: '启用界面层级注入与自动泊车；开启时会自动关闭 AP 自动变道。',
    experimental: true,
  },
  {
    id: 'SUMMON',
    label: '召唤解锁',
    description: '单独控制召唤解锁，实际效果取决于当前固件与车辆条件。',
    experimental: true,
  },
];

/** 标准固件方案（本地克隆网页版）的高级开关组 */
export const LOCAL_SWITCH_GROUPS = [
  {
    id: 'TLSSC_331',
    main: {
      id: 'TLSSC_331',
      label: '红绿灯防封恢复',
      description:
        '尝试恢复被限制的红绿灯识别与启停提示（仅适配高级内测固件）；首次开启可能触发车机黑屏重启，请务必在 P 档静止且封闭场地操作',
      confirmMessage:
        '开启红绿灯防封恢复后，在车辆网关接受配置时可能触发车机黑屏重启。\n请务必确认当前车辆处于【P 档静止】且在封闭场地！\n\n确认开启吗？',
    },
    additions: [
      {
        id: 'TLSSC_331_NR',
        label: '↳ 上电免重启补发',
        description:
          '下次上电/唤醒时使用缓存数据短窗抢先补发；需先开启上方的「红绿灯防封恢复」才生效；仅用于辅助减少概率，即使开启仍会有几率触发车机重启，无法完全避免',
        inlineTip:
          '提示：车辆休眠后，先在 Tesla App 打开空调唤醒全车，可大幅减少上车重启，并立即激活手机召唤入口。',
        requiresId: 'TLSSC_331',
        requiresTitle: '红绿灯防封恢复',
      },
    ],
  },
  {
    id: 'AUTO_BLINKER',
    main: {
      id: 'AUTO_BLINKER',
      label: '自动打灯确认变道',
      description:
        '领航辅助激活期间监听变道规划并自动拨转向灯确认（手扶方向盘可随时触碰拨杆取消，限封闭场地实测，默认关闭）',
      experimental: true,
      inlineTip:
        '提示：请在车机设置里把「自定义辅助导航驾驶」中的「变道确认」选项设为「是」，否则自动打灯确认变道不会生效。',
      confirmMessage:
        '开启自动打灯确认变道后，请全程手扶方向盘并随时准备触碰拨杆取消或接管。\n限封闭场地使用，确认开启吗？',
    },
    additions: [
      {
        id: 'AB_STALKLESS',
        label: '↳ 转向灯拨杆类型',
        description:
          '请按实际车型选择：有物理转向拨杆（老款 Model 3/Y、焕新 Model Y、Model Y L、加装标准拨杆的焕新 3）选「有拨杆」；原厂方向盘按键转向（无拨杆焕新 Model 3）选「无拨杆」',
        offLabel: '有拨杆',
        onLabel: '无拨杆',
      },
    ],
  },
  {
    id: 'SUMMON_R79',
    main: {
      id: 'SUMMON_R79',
      label: '解锁不限距离召唤',
      description:
        '同步车机侧手机定位至车身位置以解除近场召唤距离限制（车辆本身需具备召唤功能，限封闭场地实测，默认关闭）',
      experimental: true,
      confirmMessage:
        '开启不限距离召唤后，仍需车辆本身具备召唤功能并全程保持目视监督。\n限封闭场地使用，确认开启吗？',
    },
    additions: [],
  },
];

function flattenGroups(groups) {
  const out = [];
  for (const g of groups) {
    out.push(g.main, ...(g.additions || []));
  }
  return out;
}

/** 扁平化的全部开关条目（顺序 = 界面出现顺序）；不传 profile 时返回两套方案的全部条目 */
export function allSwitches(profile) {
  const base = flattenGroups(SWITCH_GROUPS);
  if (profile === 'standard') return [...base, ...ADDITIONAL_SWITCHES];
  if (profile === 'localClone') return [...base, ...flattenGroups(LOCAL_SWITCH_GROUPS)];
  if (profile === 'unknown') return base;
  return [...base, ...ADDITIONAL_SWITCHES, ...flattenGroups(LOCAL_SWITCH_GROUPS)];
}

/** 某套方案的额外条目（不含基础五项） */
export function extraSwitchesForProfile(profile) {
  if (profile === 'standard') return ADDITIONAL_SWITCHES;
  if (profile === 'localClone') return flattenGroups(LOCAL_SWITCH_GROUPS);
  return [];
}

/** 查找某方案下的开关条目 */
export function switchItem(profile, id) {
  return allSwitches(profile).find((x) => x.id === id) || null;
}

/** 互斥规则（V3 固件方案）：开启 EAP 关 AP_293，反之亦然 */
export const EXCLUSIVE = [['EAP', 'AP_293']];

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

/** 默认固件：与 iOS App 保持一致（XiaoteBoxEngine.defaultFirmwareID） */
export const DEFAULT_FIRMWARE_ID = 'mcu_1.1.49_dialcompat_egg';

/** 固件清单（运行时从 fw/manifest.json 拉取；这里只是默认值，便于离线预览） */
export const FW_MANIFEST_URL = new URL('../fw/manifest.json', import.meta.url).href;

/** 固件 .bin 的绝对地址（与清单同目录，浏览器与 node 都用 import.meta.url 拼） */
export function firmwareUrl(file) {
  return new URL('../fw/' + file, import.meta.url).href;
}

/**
 * 按当前方案计算拨动后的 flags / 扩展字节。
 * 标准固件方案（本地克隆）支持扩展字节、依赖联动与 0x80；V3 固件方案保留 AP/EAP 互斥。
 * 返回 null 表示依赖条件不满足（例如上电免重启补发需要先开父项）。
 */
export function nextSwitchState(profile, flags, extFlags, id, on) {
  const base = Number(flags || 0) & 0xff;
  const extBase = Number(extFlags || 0) & EXT_ALL;
  if (profile === 'localClone') {
    if (EXT_FLAG[id] != null) {
      const bit = EXT_FLAG[id];
      const ext = on ? (extBase | bit) & EXT_ALL : extBase & ~bit & EXT_ALL;
      return { flags: base, extFlags: ext };
    }
    const bit = LOCAL_FLAG_MAP[id];
    if (bit == null) throw new Error(`未知开关 ${id}`);
    if (on && id === 'TLSSC_331_NR' && !(base & LOCAL_FLAG_MAP.TLSSC_331)) return null;
    let next = on
      ? (id === 'GOG' ? base & ~bit : base | bit) & 0xff
      : (id === 'GOG' ? base | bit : base & ~bit) & 0xff;
    if (!on && id === 'TLSSC_331') next = next & ~LOCAL_FLAG_MAP.TLSSC_331_NR & 0xff;
    return { flags: next, extFlags: extBase };
  }
  if (profile === 'standard') {
    const bit = V3_FLAG_MAP[id];
    if (bit == null) throw new Error(`未知开关 ${id}`);
    const invert = id === 'GOG';
    let next = on ? (invert ? base & ~bit : base | bit) & 0xff : (invert ? base | bit : base & ~bit) & 0xff;
    if (on) {
      for (const [a, b] of EXCLUSIVE) {
        const other = id === a ? b : id === b ? a : null;
        if (!other) continue;
        const ob = V3_FLAG_MAP[other];
        if (ob) next = next & ~ob & 0xff;
      }
    }
    return { flags: next, extFlags: 0 };
  }
  // 未识别固件类型：只允许基础五项，只改自己的位，不碰未知的高级位。
  const bit = BASIC_FLAG_MAP[id];
  if (bit == null) throw new Error(`当前未识别固件类型，不能写入 ${id}`);
  const invert = id === 'GOG';
  const next = on
    ? (invert ? base & ~bit : base | bit) & 0xff
    : (invert ? base | bit : base & ~bit) & 0xff;
  return { flags: next, extFlags: extBase };
}

/** 全部关闭目标：基础模式位 0x08/0x10 始终保留；0x80 仅 V3 方案会清 */
export function allOffFlags(profile, flags) {
  const base = Number(flags || 0) & 0xff;
  if (profile === 'standard') return base & 0x18;
  if (profile === 'localClone') return base & 0x98;
  return base & 0xf8; // unknown：只清基础 0x01/0x02/0x04，保留未知高级位
}

/** 兼容旧调用：默认按 V3 固件方案的 flags 规则计算 */
export function nextFlags(current, id, on) {
  const result = nextSwitchState('standard', current, 0, id, on);
  if (!result) throw new Error(`开关 ${id} 当前不可写`);
  return result.flags;
}
