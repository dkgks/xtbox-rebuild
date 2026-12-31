#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""check_bundled_firmware.py —— 校验 App 内置固件与内置目录代码是否一致

做两件事：
  1. 解析 XiaoteBox/Core/XTFirmwareCatalog.swift 里的 14 条盒子固件元数据
     与 2 条圆形表盘 UI 固件元数据
  2. 盒子固件按官方口径重算 CRC32 / md5t / 长度；
     圆形表盘固件核对长度 / SHA-256（XiaoteBox/Resources/DialFirmware/*.bin）

CRC32 口径（与 XTCrc32.swift、官方 crc32.js 一致）：
    表 0xEDB88320；从偏移 256 起、按 256 字节分块；无初始取反、无末尾取反
    crc = ((crc << 8) ^ T[((crc >> 8) ^ b) & 0xFF]) & 0xFFFFFFFF
md5t：把 0x25A..0x269 这 16 字节清零后取整包 MD5，再取 hex[8:24] 大写

用法：
    python3 tools/check_bundled_firmware.py
退出码 0 = 全部一致。
"""

from __future__ import annotations

import hashlib
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CATALOG = os.path.join(ROOT, "XiaoteBox", "Core", "XTFirmwareCatalog.swift")
FW_DIR = os.path.join(ROOT, "XiaoteBox", "Resources", "Firmware")
DIAL_DIR = os.path.join(ROOT, "XiaoteBox", "Resources", "DialFirmware")

EXPECTED_BOX_COUNT = 14
EXPECTED_BOX_BYTES = 791348
EXPECTED_DIAL_COUNT = 2
EXPECTED_DIAL_BYTES = 11707280


def crc_table() -> list[int]:
    t = []
    for i in range(256):
        c = i
        for _ in range(8):
            c = (0xEDB88320 ^ (c >> 1)) if (c & 1) else (c >> 1)
        t.append(c & 0xFFFFFFFF)
    return t


T = crc_table()


def crc32_official(data: bytes, packet_length: int = 256) -> int:
    """官方口径：高位 ceil(crc/256)、低位 floor(crc/256)，两个分支取整方向不同"""
    crc = 0
    for b in data[packet_length:]:
        if crc >= 0x80000000:
            o = (crc + 255) // 256 + 0xFF000000
        else:
            o = crc // 256
        crc = ((crc << 8) & 0xFFFFFFFF) ^ T[(o ^ b) & 0xFF]
    return crc


def md5t_of(data: bytearray) -> str:
    if len(data) < 0x26A:
        return "—"
    buf = bytearray(data)
    buf[0x25A:0x26A] = b"\x00" * 16
    return hashlib.md5(bytes(buf)).hexdigest()[8:24].upper()


def parse_catalog(path: str) -> list[dict]:
    src = open(path, encoding="utf-8").read()
    items = []
    for block in re.finditer(r"XTFirmwareMeta\((.*?)\n        \)", src, re.S):
        body = block.group(1)
        rec = {}
        for key in ("id", "file", "label", "group", "crcHex", "md5t", "note"):
            m = re.search(rf'{key}: "(.*?)"(?:,\n|$)', body, re.S)
            if m:
                rec[key] = m.group(1).encode().decode("unicode_escape")
        m = re.search(r"size: (\d+)", body)
        if m:
            rec["size"] = int(m.group(1))
        items.append(rec)
    return items


def parse_dial_catalog(path: str) -> list[dict]:
    src = open(path, encoding="utf-8").read()
    start = src.find("enum XTDialFirmwareCatalog")
    if start == -1:
        return []
    section = src[start:]
    items = []
    for block in re.finditer(r"XTDialFirmwareMeta\((.*?)\n        \)", section, re.S):
        body = block.group(1)
        rec = {}
        for key in ("file", "version", "sha256", "note"):
            m = re.search(rf'{key}: "(.*?)"(?:,\n|$)', body, re.S)
            if m:
                rec[key] = m.group(1)
        m = re.search(r"size: ([\d_]+)", body)
        if m:
            rec["size"] = int(m.group(1).replace("_", ""))
        items.append(rec)
    return items


def main() -> int:
    if not os.path.exists(CATALOG):
        print(f"找不到 {CATALOG}")
        return 2
    items = parse_catalog(CATALOG)
    print(f"内置目录条目：{len(items)}")

    bad = 0
    total = 0

    for rec in items:
        fwd = os.path.join(FW_DIR, rec["file"])
        if not os.path.exists(fwd):
            print(f"  ✗ {rec['file']} 文件不存在")
            bad += 1
            continue
        data = open(fwd, "rb").read()
        total += len(data)
        crc = f"%08X" % crc32_official(data)
        mt = md5t_of(bytearray(data))
        problems = []
        if len(data) != rec["size"]:
            problems.append(f"长度 清单 {rec['size']} / 实测 {len(data)}")
        if crc != rec["crcHex"]:
            problems.append(f"CRC 清单 {rec['crcHex']} / 实测 {crc}")
        if mt != rec["md5t"]:
            problems.append(f"md5t 清单 {rec['md5t']} / 实测 {mt}")
        if problems:
            bad += 1
            print(f"  ✗ {rec['file']}： " + "；".join(problems))
        else:
            print(f"  ✓ {rec['file']}  {len(data)} B  CRC {crc}  md5t {mt}")

    print(f"\n盒子固件合计 {len(items)} 个 / {total} 字节")
    if items and len(items) != EXPECTED_BOX_COUNT:
        print(f"⚠️ 盒子固件条目数不是 {EXPECTED_BOX_COUNT}")
        bad += 1
    if items and total != EXPECTED_BOX_BYTES:
        print(f"⚠️ 盒子固件总字节不是 {EXPECTED_BOX_BYTES}")
        bad += 1
    extra = set(f for f in os.listdir(FW_DIR) if f.endswith(".bin")) - {r["file"] for r in items}
    if extra:
        print(f"⚠️ 目录里有未登记的固件：{sorted(extra)}")
        bad += 1

    dial_items = parse_dial_catalog(CATALOG)
    print(f"\n圆形表盘固件目录条目：{len(dial_items)}")
    dial_total = 0
    if not os.path.isdir(DIAL_DIR):
        print(f"  ✗ 找不到目录 {DIAL_DIR}")
        bad += 1
    else:
        for rec in dial_items:
            fwd = os.path.join(DIAL_DIR, rec["file"])
            if not os.path.exists(fwd):
                print(f"  ✗ {rec['file']} 文件不存在")
                bad += 1
                continue
            data = open(fwd, "rb").read()
            dial_total += len(data)
            digest = hashlib.sha256(data).hexdigest()
            problems = []
            if len(data) != rec.get("size"):
                problems.append(f"长度 清单 {rec.get('size')} / 实测 {len(data)}")
            if digest != rec.get("sha256", "").lower():
                problems.append(f"SHA-256 清单 {rec.get('sha256')} / 实测 {digest}")
            if problems:
                bad += 1
                print(f"  ✗ {rec['file']}： " + "；".join(problems))
            else:
                print(f"  ✓ {rec['file']}  {len(data)} B  SHA-256 {digest[:16]}…")
        if dial_items and len(dial_items) != EXPECTED_DIAL_COUNT:
            print(f"⚠️ 圆形表盘固件条目数不是 {EXPECTED_DIAL_COUNT}")
            bad += 1
        if dial_items and dial_total != EXPECTED_DIAL_BYTES:
            print(f"⚠️ 圆形表盘固件总字节不是 {EXPECTED_DIAL_BYTES}")
            bad += 1
        dial_extra = set(f for f in os.listdir(DIAL_DIR) if f.endswith(".bin")) - {r["file"] for r in dial_items}
        if dial_extra:
            print(f"⚠️ 圆形表盘固件目录里有未登记的文件：{sorted(dial_extra)}")
            bad += 1
    print(f"\n圆形表盘固件合计 {len(dial_items)} 个 / {dial_total} 字节")

    if bad:
        print(f"\n❌ {bad} 处不一致")
        return 1
    print("\n✅ 内置固件与目录代码完全一致")
    return 0


if __name__ == "__main__":
    sys.exit(main())
