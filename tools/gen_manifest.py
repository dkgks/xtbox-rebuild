#!/usr/bin/env python3
"""从 Swift 固件目录与随包固件生成 web/fw/manifest.json。

字段与 XiaoteBox/Core/XTFirmwareCatalog.swift 的 XTFirmwareMeta 一一对应：
id / file / label / group / size / crcHex / md5t / note，
另加 sha256 与 version（固件头版本串）。

校验口径（与原站、与 Swift 侧一致）：
  size    文件字节数
  crcHex  crc32Official：从偏移 256 起、每 256 字节一块、无最终取反
  md5t    固件头 0x25A..0x269 的 16 个 ASCII 字符（不是算整文件 MD5）
  0x258   u16 小端 == 文件长度

用法：python3 web/tools/gen_manifest.py [--check]
  --check 只比对不写盘；不一致退出 1。
"""
import hashlib
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]  # web/
REPO = ROOT.parent  # 工程根（含 XiaoteBox/）
CATALOG = REPO / "XiaoteBox/Core/XTFirmwareCatalog.swift"
FW_SRC = REPO / "XiaoteBox/Resources/Firmware"
FW_OUT = ROOT / "fw"
MANIFEST = FW_OUT / "manifest.json"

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

        meta = {
            "id": s("id"),
            "file": s("file"),
            "label": s("label"),
            "group": s("group"),
            "size": i("size"),
            "crcHex": s("crcHex"),
            "md5t": s("md5t"),
            "note": s("note"),
        }
        if not all(meta[k] is not None for k in ("id", "file", "label", "group", "size", "crcHex", "md5t")):
            raise SystemExit(f"Swift 目录解析失败：{meta}")
        out.append(meta)
    return out


def inspect_bin(path):
    data = path.read_bytes()
    crc = crc32_official(data)
    md5t = data[0x25A:0x26A].decode("ascii", "replace")
    hdr_len = int.from_bytes(data[0x258:0x25A], "little")
    ver = re.search(rb"MCU_[A-Za-z0-9_.]{3,24}", data[:0x400])
    return {
        "size": len(data),
        "crcHex": f"{crc:08X}",
        "md5t": md5t,
        "hdrLen": hdr_len,
        "sha256": hashlib.sha256(data).hexdigest(),
        "version": ver.group(0).decode() if ver else "",
    }


def build_manifest():
    catalog = parse_catalog(CATALOG.read_text(encoding="utf-8"))
    entries = []
    for meta in catalog:
        bin_path = FW_SRC / meta["file"]
        if not bin_path.is_file():
            raise SystemExit(f"缺少固件：{bin_path}")
        info = inspect_bin(bin_path)
        if info["size"] != meta["size"]:
            raise SystemExit(f"{meta['file']}：目录登记 {meta['size']}，实际 {info['size']}")
        if info["crcHex"] != meta["crcHex"]:
            raise SystemExit(f"{meta['file']}：目录 CRC {meta['crcHex']}，实际 {info['crcHex']}")
        if info["md5t"] != meta["md5t"] or not HEX16.match(info["md5t"]):
            raise SystemExit(f"{meta['file']}：目录 md5t {meta['md5t']}，头部 {info['md5t']}")
        if info["hdrLen"] != info["size"]:
            raise SystemExit(f"{meta['file']}：0x258 头长 {info['hdrLen']} ≠ 文件长 {info['size']}")
        entries.append({
            "id": meta["id"],
            "file": meta["file"],
            "label": meta["label"],
            "group": meta["group"],
            "size": meta["size"],
            "crcHex": meta["crcHex"],
            "md5t": meta["md5t"],
            "sha256": info["sha256"],
            "version": info["version"],
            "note": meta["note"],
        })
    return {
        "schema": 1,
        "generatedBy": "web/tools/gen_manifest.py",
        "source": "XiaoteBox/Core/XTFirmwareCatalog.swift",
        "crc": {"offset": 256, "block": 256, "trailingXor": False},
        "md5t": {"offset": "0x25A", "length": 16},
        "count": len(entries),
        "totalBytes": sum(e["size"] for e in entries),
        "entries": entries,
    }


def main():
    check = "--check" in sys.argv
    man = build_manifest()
    text = json.dumps(man, ensure_ascii=False, indent=2) + "\n"
    if check:
        if not MANIFEST.is_file():
            raise SystemExit(f"缺少 {MANIFEST}")
        if MANIFEST.read_text(encoding="utf-8") != text:
            raise SystemExit("web/fw/manifest.json 与 Swift 目录/固件不一致，请重跑 gen_manifest.py")
        print(f"manifest 一致：{man['count']} 条 / {man['totalBytes']} 字节")
        return
    FW_OUT.mkdir(parents=True, exist_ok=True)
    MANIFEST.write_text(text, encoding="utf-8")
    print(f"已写入 {MANIFEST.relative_to(REPO)}：{man['count']} 条 / {man['totalBytes']} 字节")


if __name__ == "__main__":
    main()
