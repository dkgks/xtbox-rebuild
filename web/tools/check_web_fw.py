#!/usr/bin/env python3
"""CI 校验：web/ 侧的固件清单、固件字节与原厂协议库。

检查三件事：
  1. web/fw/*.bin 与 XiaoteBox/Resources/Firmware/ 同名文件逐字节相同（sha256），
     且 size / crcHex / md5t 与 XTFirmwareCatalog.swift、web/fw/manifest.json 三方一致；
     0x258 头长 == 文件长度；总数 14（主列表 5 + 归档 9）、总字节 791348。
  2. web/fw/manifest.json 与 XTFirmwareCatalog.swift 逐字段一致（标签/备注/分组/顺序）。
  3. web/vendor/ 三个文件 sha256 与原厂镜像一致（未被改动）。

纯 python3 标准库，不依赖 node / 第三方包。
"""
import hashlib
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]  # web/
REPO = ROOT.parent  # 工程根
CATALOG = REPO / "XiaoteBox/Core/XTFirmwareCatalog.swift"
SRC_FW = REPO / "XiaoteBox/Resources/Firmware"
WEB_FW = ROOT / "fw"
MANIFEST = WEB_FW / "manifest.json"
VENDOR = ROOT / "vendor"

EXPECT_COUNT = 14
EXPECT_BYTES = 791348

# 与镜像 SUMS256.txt 一致的 vendor 指纹
VENDOR_SHA256 = {
    "xtbox-protocol.js": "4f518566d42c5f08f3f9e350e6229b93c130dcc2e9618bb70b83a28169ad3f9c",
    "ota.js": "04f309b5a8d0d99e43b89abad7ee41e1f08e97ed26dbc828b5a80572bc3a2169",
    "ble-web.js": "6fd9f09729860722160ba8fb688727a5c700844abd2f4ae566c82b4777886e56",
}

HEX16 = re.compile(r"^[0-9A-F]{16}$")


def crc_table():
    tbl = []
    for i in range(256):
        c = i
        for _ in range(8):
            c = (c >> 1) ^ 0xEDB88320 if c & 1 else c >> 1
        tbl.append(c)
    return tbl


TBL = crc_table()


def crc_step(crc, block):
    for b in block:
        o = ((crc + 255) // 256 + 0xFF000000) if crc >= 0x80000000 else (crc // 256)
        crc = (((crc << 8) & 0xFFFFFFFF) ^ TBL[(o ^ b) & 0xFF]) & 0xFFFFFFFF
    return crc


def crc32_official(data, pk=256):
    crc = 0
    for i in range(pk, len(data), pk):
        crc = crc_step(crc, data[i:i + pk])
    return crc


def parse_catalog(text):
    body = text.split("static let all:", 1)[1]
    out = []
    for m in re.finditer(r"XTFirmwareMeta\((.*?)\n\s*\)", body, re.S):
        blk = m.group(1)

        def s(name):
            mm = re.search(name + r':\s*"((?:[^"\\]|\\.)*)"', blk)
            return mm.group(1).replace('\\"', '"').replace("\\n", "\n") if mm else None

        def i(name):
            mm = re.search(name + r':\s*(\d+)', blk)
            return int(mm.group(1)) if mm else None

        out.append({
            "id": s("id"), "file": s("file"), "label": s("label"), "group": s("group"),
            "size": i("size"), "crcHex": s("crcHex"), "md5t": s("md5t"), "note": s("note"),
        })
    return out


def main():
    fails = []

    def bad(msg):
        fails.append(msg)
        print(f"::error::{msg}")

    # 1) vendor 指纹
    for name, want in VENDOR_SHA256.items():
        p = VENDOR / name
        if not p.is_file():
            bad(f"缺少 vendor/{name}")
            continue
        got = hashlib.sha256(p.read_bytes()).hexdigest()
        if got != want:
            bad(f"vendor/{name} 被改动：{got}")
    print(f"vendor：{len(VENDOR_SHA256)} 个文件 sha256 已核")

    catalog = parse_catalog(CATALOG.read_text(encoding="utf-8"))
    if not MANIFEST.is_file():
        bad("缺少 web/fw/manifest.json")
        print(f"失败 {len(fails)} 项")
        sys.exit(1)
    man = json.loads(MANIFEST.read_text(encoding="utf-8"))
    entries = man.get("entries", [])

    if len(entries) != EXPECT_COUNT or len(catalog) != EXPECT_COUNT:
        bad(f"条目数不对：manifest {len(entries)} / 目录 {len(catalog)} / 期望 {EXPECT_COUNT}")
    if man.get("count") != len(entries):
        bad("manifest.count 与 entries 长度不一致")
    if man.get("totalBytes") != sum(e.get("size", 0) for e in entries):
        bad("manifest.totalBytes 与 entries 之和不一致")

    for idx, (meta, ent) in enumerate(zip(catalog, entries)):
        f = meta["file"]
        for k in ("id", "file", "label", "group", "size", "crcHex", "md5t", "note"):
            if ent.get(k) != meta[k]:
                bad(f"manifest 第 {idx + 1} 条 {k} 与 Swift 目录不一致：{ent.get(k)!r} != {meta[k]!r}")
        wb, sb = WEB_FW / f, SRC_FW / f
        if not wb.is_file():
            bad(f"web/fw/{f} 缺失")
            continue
        if not sb.is_file():
            bad(f"Resources/Firmware/{f} 缺失")
            continue
        data = wb.read_bytes()
        src = sb.read_bytes()
        if data != src:
            bad(f"web/fw/{f} 与 Resources/Firmware 字节不同")
        if len(data) != meta["size"]:
            bad(f"{f} 长度 {len(data)} ≠ 目录 {meta['size']}")
        crc = crc32_official(data)
        if f"{crc:08X}" != meta["crcHex"]:
            bad(f"{f} CRC32 {crc:08X} ≠ 目录 {meta['crcHex']}")
        md5t = data[0x25A:0x26A].decode("ascii", "replace")
        if md5t != meta["md5t"] or not HEX16.match(md5t):
            bad(f"{f} 头部 md5t {md5t} ≠ 目录 {meta['md5t']}")
        hdr_len = int.from_bytes(data[0x258:0x25A], "little")
        if hdr_len != len(data):
            bad(f"{f} 头长 0x258={hdr_len} ≠ 文件长度 {len(data)}")
        if not re.search(rb"MCU_[A-Za-z0-9_.]{3,24}", data[:0x400]):
            bad(f"{f} 前 0x400 字节没有版本串")
        if hashlib.sha256(data).hexdigest() != ent.get("sha256"):
            bad(f"{f} sha256 与 manifest 不一致")

    total = sum((WEB_FW / m["file"]).stat().st_size for m in catalog if (WEB_FW / m["file"]).is_file())
    if total != EXPECT_BYTES:
        bad(f"web/fw 总字节 {total} ≠ {EXPECT_BYTES}")
    print(f"固件：{len(catalog)} 个 / {total} 字节 / CRC32·md5t·头长·sha256 已逐项核")

    if fails:
        print(f"失败 {len(fails)} 项")
        sys.exit(1)
    print("全部通过")


if __name__ == "__main__":
    main()
