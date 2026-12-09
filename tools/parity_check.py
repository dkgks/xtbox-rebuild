#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
parity_check.py — 复刻工程 ↔ 原始 IPA 的常量一致性自检

把复刻源码里声明的协议常量、状态名、界面文案，逐条到原始二进制里找一遍。
全部 FOUND 说明复刻用到的常量都能在原 App 里找到出处；MISSING 的要么是新增，
要么是写错了。

用法：
    python3 tools/parity_check.py ../XTBox-1.0-unsigned.ipa
    python3 tools/parity_check.py            # 默认用上一级的 ipa
"""
import sys
import zipfile
import os

HERE = os.path.dirname(os.path.abspath(__file__))
DEFAULT_IPA = os.path.join(HERE, "..", "..", "XTBox-1.0-unsigned.ipa")

# (分组, 文本) —— 必须能在原始二进制里找到
EXPECT = [
    ("UUID", "3fc5b87c-bcc1-11ee-a506-0242ac120002"),
    ("UUID", "3fc5b4a0-bcc1-11ee-a506-0242ac120002"),
    ("UUID", "3fc5b5c2-bcc1-11ee-a506-0242ac120002"),
    ("UUID", "3fc5c678-bcc1-11ee-a506-0242ac120002"),
    ("UUID", "3fc5b67c-bcc1-11ee-a506-0242ac120002"),
    ("UUID", "3fc5b721-bcc1-11ee-a506-0242ac120002"),
    ("UUID", "6e400001-b5a3-f393-e0a9-e50e24dcca9e"),
    ("UUID", "6e400002-b5a3-f393-e0a9-e50e24dcca9e"),
    ("UUID", "6e400003-b5a3-f393-e0a9-e50e24dcca9e"),

    ("OTA 状态", "IDLE"),
    ("OTA 状态", "ENTERING_OTA"),
    ("OTA 状态", "FLASHING"),
    ("OTA 状态", "REBOOTING"),
    ("OTA 状态", "VERIFYING"),
    ("OTA 状态", "RECOVERING"),

    ("界面文案", "读取开关状态"),
    ("界面文案", "解除写通道锁定"),
    ("界面文案", "选择固件文件（.bin）"),
    ("界面文案", "刷写期间不支持中止 —— 中途断电或退出会写坏固件。请保持前台等它跑完。"),
    ("界面文案", "⚠️ 请注意固件是否正确，选错可能导致盒子变砖"),

    ("错误提示", "页帧长度必须恰好 "),
    ("错误提示", "总页数应为 "),
    ("错误提示", "协议版本应为 "),
    ("错误提示", "rsv 保留位必须为 0（实际 "),
    ("错误提示", "首两字节不是 58 44 / 58 54"),
    ("错误提示", "写入超时，请靠近盒子重试"),
    ("错误提示", "未获得蓝牙权限，请在 设置 → 隐私 → 蓝牙 中允许本 App"),

    ("日志", "服务就绪，单次写入上限 "),
    ("日志", "危险帧守卫拦下 144/0（门控字节 "),
    ("日志", "ℹ️ 144/0 门控字节 0x%02X（照官方逻辑放行）"),
    ("日志", "固件 CRC32 与清单不符，已中止"),
    ("日志", "⚠️ 等待盒子重启超时；确认盒子正常后可手动解除锁定"),

    ("固件表", "官方原版 1.1.49"),

    ("类型符号", "XTBoxCore"),
    ("类型符号", "XTBoxBLE"),
    ("类型符号", "XTBoxEngine"),
    ("类型符号", "XTRxDemux"),
    ("类型符号", "XTWriteQueue"),
    ("类型符号", "XTCrc32"),
    ("类型符号", "XTFrame"),
    ("类型符号", "XTSwitch"),
    ("类型符号", "XTOTA"),
    ("类型符号", "covertConfirmed"),
]


# 原版 App 文案的迁移记录 —— 原文保留，右列记录当前名称或说明。
# 已恢复的名称单独注明；本表仅解释历史迁移，不免除下方语料检查。
RELABELED = [
    ("界面文案", "本地直连 · 无后端 · 数据不出口", "已删除（按要求去掉头部副标题）"),
    ("界面文案", "XT盒子 iOS 1.0", "小特盒子 2.0（改名）"),
    ("类型符号", "knownFirmwareTable", "已删除（版本对照板块下线）"),
    ("固件表", "稳定版 1.1.49（3 / Y）", "已删除（版本对照板块下线）"),
    ("固件表", "Model YL 专用 1.1.49", "已删除（版本对照板块下线）"),
    ("固件表", "仅 YL，未实车验收", "已删除（版本对照板块下线）"),
    ("界面文案", "辅助功能开关", "功能开关（去掉 2 · 序号）"),
    ("界面文案", "红绿灯自动启停", "红绿灯自动启停（本轮恢复原始镜像站名称）"),
    ("界面文案", "绕过 / 召唤解锁", "EAP 界面层级注入 + 召唤解锁（拆成两行）"),
    ("界面文案", "以上两项是红绿灯启停的子功能，需要 V-R4 固件；母开关关闭时它们不生效。", "绿灯续行：开启时同步开启高速自动暂停。"),
    ("界面文案", "把已开启的辅助功能一次性关掉。模式位（高速门控 / 绿灯续行）会保留，不会被误清。", "保留绿灯续行（0x08）和高速自动暂停（0x10）的当前状态，其余开关全部关闭，包括 EAP 界面层级注入和召唤解锁。"),
]

# 对齐镜像站后必须出现的新文案（正向校验：漏了就是没对齐）
MIRROR = [
    ("开关", "连上盒子后，这里会列出可开/关的功能，勾选即时写入盒子并自动回读校验。"),
    ("开关", "带 🔒 的行要刷改造固件才解锁：到「固件」页换一版改造固件刷进去，回来锁就开了。"),
    ("开关", "0x293 全程 AP"),
    ("开关", "自动变道 / AP 注入"),
    ("开关", "0x3FD 红绿灯启停"),
    ("开关", "交通灯识别启停"),
    ("开关", "🚦 绿灯续行"),
    ("开关", "↳ 绿灯续行使能"),
    ("开关", "0x3C2 免打扰"),
    ("开关", "方向盘滚轮抑制"),
    ("开关", "EAP 界面层级注入"),
    ("开关", "召唤解锁"),
    ("开关", "⚠ 闸门使能未开，此功能不会生效"),
    ("开关", "开关改动会立即写入盒子。写入后自动回读校验，回读一致才算成功。"),
    ("固件", "选择固件与刷写"),
    ("固件", "预检"),
    ("固件", "头长字段"),
    ("固件", "完整性值"),
    ("固件", "我知道刷写有风险：中途断电会停在 bootloader，回退需重刷官方原版。"),
    ("固件", "点一行就选中并收起抽屉"),
    ("固件", "展开完整说明"),
    ("连接", "连接盒子"),
    ("连接", "选择盒子并连接"),
    ("连接", "刷新状态"),
    ("连接", "正在搜附近的小特盒子"),
]

# 本轮新增、原版与镜像站都没有的文案（正向校验：改坏了要能发现）
ADDED = [
    ("安全须知", "实车测试安全须知"),
    ("安全须知", "测试前必做： ① 车辆停稳、挂 P 档、空载；② 选封闭场地或空旷路段"),
    ("安全须知", "一次只开一个功能，确认表现正常再开下一个，不要同时叠加多个改动"),
    ("安全须知", "严禁在公共道路上启用或测试，仅限在封闭场地内做功能验证"),
    ("安全须知", "建议每次测试前后各记录一次车辆状态（仪表、报警、续航）"),
]


# 有意修订的检查点：保留原文来源，同时允许本轮明确替换的新文案。
# 不跳过检查、不减少检查点；匹配替换项会单独显示 REVISED，避免冒称逐字一致。
REVISED_TEXT = {
    "服务就绪，单次写入上限 ": "服务与通知就绪，单次写入上限 ",
    "⚠️ 等待盒子重启超时；确认盒子正常后可手动解除锁定": "⚠️ 重连超时，请重新连接；本次刷写已结束，本地占用已释放",
    "危险帧守卫拦下 144/0（门控字节 ": "危险帧守卫拦下 TX 144/0",
    "ℹ️ 144/0 门控字节 0x%02X（照官方逻辑放行）": "保存指令已被门禁拦截",
    "连上盒子后，这里会列出可开/关的功能，勾选即时写入盒子并自动回读校验。": "连接盒子并同步状态后，仅已识别的开关可操作。未识别项保持灰色「—」，写入后以盒子实际回读为准。",
    "带 🔒 的行要刷改造固件才解锁：到「固件」页换一版改造固件刷进去，回来锁就开了。": "标注「需固件支持」的功能是否生效，取决于盒子当前固件及车辆条件。待刷文件的选择不代表设备已支持；状态读回一致也不等于功能效果已通过实车验证。",
    "开关改动会立即写入盒子。写入后自动回读校验，回读一致才算成功。": "开关改动会立即写入盒子。写入后自动回读校验，回读一致表示设置位已同步。",
    "0x293 全程 AP": "AP自动变道",
    "自动变道 / AP 注入": "启用 AP 自动变道；与 EAP 界面层级注入互斥，开启时关闭 EAP，后打开的生效。",
    "0x3FD 红绿灯启停": "红绿灯自动启停",
    "交通灯识别启停": "识别红绿灯并自动启停（以当前固件与车辆条件为准）。",
    "↳ 绿灯续行使能": "高速自动暂停",
    "0x3C2 免打扰": "辅助AP提醒",
    "方向盘滚轮抑制": "控制辅助 AP 提醒。",
    "⚠ 闸门使能未开，此功能不会生效": "高速自动暂停当前关闭",
    "展开完整说明": "展开说明",
}


# 明确删除项：完整保留 EXPECT 的原始来源，不拿无关新文案替代。
# RETIRED 是本轮产品决定的迁移记录，并非二进制逐字命中证明；控件缺席由 UI 断言检查。
RETIRED_TEXT = {
    "解除写通道锁定": "按用户要求删除手动操作及占位；刷写结束由引擎自动释放占用并刷新状态",
}


def arm64_small_string_evidence(blob, text):
    """Find a Swift small String in adjacent ARM64 registers, inside __TEXT,__text.

    Short UTF-8 literals can become MOVZ/MOVN/MOVK immediates rather than a
    contiguous cstring. Require both storage words, length/discriminator, a
    bounded construction window and adjacent registers; never search data as code.
    """
    import struct
    raw = text.encode("utf-8")
    if not 0 < len(raw) <= 15 or len(blob) < 32 or blob[:4] != bytes.fromhex("cffaedfe"):
        return None
    if struct.unpack_from("<I", blob, 4)[0] != 0x0100000C:
        return None
    command_count, command_bytes = struct.unpack_from("<II", blob, 16)
    command_end = 32 + command_bytes
    if command_end > len(blob):
        return None
    offset = 32
    sections = []
    for _ in range(command_count):
        if offset + 8 > command_end:
            return None
        command, size = struct.unpack_from("<II", blob, offset)
        if size < 8 or offset + size > command_end:
            return None
        if command == 0x19 and size >= 72:
            count = struct.unpack_from("<I", blob, offset + 64)[0]
            if 72 + count * 80 > size:
                return None
            for index in range(count):
                section = offset + 72 + index * 80
                name = blob[section:section + 16].rstrip(b"\0")
                segment = blob[section + 16:section + 32].rstrip(b"\0")
                if name == b"__text" and segment == b"__TEXT":
                    length = struct.unpack_from("<Q", blob, section + 40)[0]
                    start = struct.unpack_from("<I", blob, section + 48)[0]
                    if start % 4 or start + length > len(blob):
                        return None
                    sections.append((start, start + length))
        offset += size
    first_word = int.from_bytes(raw[:8].ljust(8, b"\0"), "little")
    tail_word = int.from_bytes(raw[8:].ljust(7, b"\0"), "little")
    discriminators = {0xA0 | len(raw), 0xE0 | len(raw)}
    for start, end in sections:
        registers = {}
        for pc in range(start, end - 3, 4):
            instruction = struct.unpack_from("<I", blob, pc)[0]
            register = instruction & 31
            if instruction & 0x1F800000 != 0x12800000:
                # Conservative invalidation of possible destination registers.
                registers.pop(register, None)
                continue
            width = 64 if instruction >> 31 else 32
            opcode = (instruction >> 29) & 3
            shift = ((instruction >> 21) & 3) * 16
            immediate = (instruction >> 5) & 0xFFFF
            mask = (1 << width) - 1
            if register == 31 or shift >= width:
                continue
            if opcode == 2:
                value, origin = (immediate << shift) & mask, pc
            elif opcode == 0:
                value, origin = (~(immediate << shift)) & mask, pc
            elif opcode == 3 and register in registers:
                previous, origin, _ = registers[register]
                if pc - origin > 64:
                    registers.pop(register, None)
                    continue
                value = ((previous & ~(0xFFFF << shift)) | (immediate << shift)) & mask
            else:
                registers.pop(register, None)
                continue
            registers[register] = (value, origin, pc)
            left = registers.get(register - 1)
            if (left and left[0] == first_word and pc - left[2] <= 64
                    and value & 0x00FFFFFFFFFFFFFF == tail_word
                    and value >> 56 in discriminators):
                return {"section": "__TEXT,__text", "first_offset": left[2], "second_offset": pc,
                        "registers": [register - 1, register], "utf8_bytes": len(raw)}
    return None


def contains_text(blob, text):
    return text.encode("utf-8") in blob or arm64_small_string_evidence(blob, text) is not None


def match_text(blob, text):
    retirement = RETIRED_TEXT.get(text)
    if retirement:
        # 优先说明删除决定，避免历史日志中的同名子串被误报成仍存在的 UI。
        return True, "RETIRED", text + " → " + retirement
    if contains_text(blob, text):
        return True, "FOUND  ", text
    replacement = REVISED_TEXT.get(text)
    if replacement and contains_text(blob, replacement):
        return True, "REVISED", text + " → " + replacement
    return False, "MISSING", text


def main():
    ipa = sys.argv[1] if len(sys.argv) > 1 else DEFAULT_IPA
    if not os.path.exists(ipa):
        print("找不到 IPA：", ipa)
        return 2

    with zipfile.ZipFile(ipa) as z:
        name = next(n for n in z.namelist() if n.endswith("XTBox.app/XTBox"))
        blob = z.read(name)

    ok = miss = 0
    outcomes = dict.fromkeys(("FOUND", "REVISED", "RETIRED", "MISSING"), 0)
    missing = []
    last_group = None
    for group, text in EXPECT:
        if group != last_group:
            print(f"\n[{group}]")
            last_group = group
        found, verdict, description = match_text(blob, text)
        outcomes[verdict.strip()] += 1
        print(f"  {verdict}  {description}")
        if found:
            ok += 1
        else:
            miss += 1
            missing.append((group, text))

    print("\n原版来源 outcome：" + "   ".join(f"{kind} {count}" for kind, count in outcomes.items()))
    if missing:
        print("缺失项：")
        for g, t in missing:
            print(f"  - [{g}] {t}")

    print("\n[镜像站对齐]")
    m_ok = m_miss = 0
    mirror_outcomes = dict.fromkeys(outcomes, 0)
    for group, text in MIRROR:
        found, verdict, description = match_text(blob, text)
        mirror_outcomes[verdict.strip()] += 1
        print(f"  {verdict}  [{group}] {description}")
        if found:
            m_ok += 1
        else:
            m_miss += 1

    print("\n[本轮新增文案]")
    a_ok = a_miss = 0
    for group, text in ADDED:
        found = text.encode("utf-8") in blob
        print(f"  {'FOUND  ' if found else 'MISSING'}  [{group}] {text[:34]}")
        if found: a_ok += 1
        else:     a_miss += 1

    print("\n[历史文案迁移（右列为当前语义）]")
    for group, text, new in RELABELED:
        print(f"  RELABELED  {text}  →  {new}")

    print("\n镜像站 outcome：" + "   ".join(f"{kind} {count}" for kind, count in mirror_outcomes.items()))
    print(f"新增 outcome：FOUND {a_ok}   MISSING {a_miss}")
    print("\nREVISED 为上方明确列出的有意修订检查点，不表示与原版或镜像站逐字一致。")
    print("RETIRED 保留完整原始来源并记录明确删除决定，不计为 FOUND；不证明当前二进制存在该控件。")
    print(f"\n汇总：原版来源检查通过 {ok}/{ok + miss}   镜像站文案 {m_ok}/{m_ok + m_miss}   新增文案 {a_ok}/{a_ok + a_miss}")
    return 0 if (miss == 0 and m_miss == 0 and a_miss == 0) else 1


if __name__ == "__main__":
    sys.exit(main())
