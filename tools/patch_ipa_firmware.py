#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""patch_ipa_firmware.py —— 不重编译、不依赖 GitHub，直接改 IPA 里的内置固件

用途：
    IPA 内部结构是 Payload/XiaoteBox.app/Firmware/*.bin（兼容旧包的 XTBox.app），folder reference 原样复制，
    App 运行时按目录读。所以替换同名 .bin 只需重打包 zip，不用 Xcode。

    · 替换同名固件：立刻生效（App 里那一行的标题/说明不变，CRC 数字会变）
    · 新增固件：本脚本不会让它出现在「内置固件」抽屉里 —— 抽屉的清单是编译进
      XTFirmwareCatalog.swift 的。新增请走 App 内「选择固件文件（.bin）」导入，
      或改工程重编一次。

用法：
    # 看包内现有固件（含 CRC32 / md5t / 头部版本）
    python3 tools/patch_ipa_firmware.py --ipa XiaoteBox-2.0-unsigned.ipa --list

    # 替换（可多个 --replace 新文件 覆盖 包内文件名）
    python3 tools/patch_ipa_firmware.py --ipa X.app.ipa --out X.new.ipa \\
        --replace my.bin=mcu_1.1.49_dialcompat.bin

    # 只校验包内固件是否成对（长度 / md5t / 能否被 bootloader 收）
    python3 tools/patch_ipa_firmware.py --ipa X.app.ipa --check

注意：IPA 是未签名的；TrollStore 可直接装。走 Sideloadly/AltStore 的话照常重签。
替换后 App 启动会拿包内字节跟编译进去的清单对一遍，对不上会在「日志」页打 ⚠️
（只是提示，仍然可刷）——要消掉提示就改工程重编。
"""

from __future__ import annotations

import argparse
import hashlib
import os
import shutil
import sys
import tempfile
import zipfile

FW_SUBDIRS = ("Payload/XiaoteBox.app/Firmware", "Payload/XTBox.app/Firmware")

TBL = []
for _i in range(256):
    _c = _i
    for _ in range(8):
        _c = (0xEDB88320 ^ (_c >> 1)) if (_c & 1) else (_c >> 1)
    TBL.append(_c & 0xFFFFFFFF)


def crc32_official(data: bytes, packet: int = 256) -> int:
    """官方口径：高位 ceil(crc/256)、低位 floor(crc/256)"""
    crc = 0
    for b in data[packet:]:
        if crc >= 0x80000000:
            o = (crc + 255) // 256 + 0xFF000000
        else:
            o = crc // 256
        crc = ((crc << 8) & 0xFFFFFFFF) ^ TBL[(o ^ b) & 0xFF]
    return crc


def md5t_of(data: bytes) -> str:
    if len(data) < 0x26A:
        return "—"
    buf = bytearray(data)
    buf[0x25A:0x26A] = b"\x00" * 16
    return hashlib.md5(bytes(buf)).hexdigest()[8:24].upper()


def header_version(data: bytes) -> str:
    head = data[: min(0x400, len(data))]
    ascii_part = bytes(c for c in head if 0x20 <= c <= 0x7E)
    idx = ascii_part.find(b"MCU_")
    if idx < 0:
        return "—"
    out = []
    for c in ascii_part[idx: idx + 28]:
        ch = chr(c)
        if ch.isalnum() or ch in "_.":
            out.append(ch)
        else:
            break
    return "".join(out) or "—"


def fw_subdir(z: zipfile.ZipFile) -> str:
    names = z.namelist()
    matches = [root for root in FW_SUBDIRS
               if any(n.startswith(root + "/") and n.endswith(".bin") for n in names)]
    if len(matches) > 1:
        raise ValueError("IPA 同时包含两个正常应用固件目录")
    return matches[0] if matches else FW_SUBDIRS[0]


def fw_entries(z: zipfile.ZipFile) -> list[str]:
    base = fw_subdir(z)
    return sorted(n for n in z.namelist() if n.startswith(base + "/") and n.endswith(".bin"))


def describe(name: str, data: bytes) -> str:
    ok_len = "✓"
    if len(data) >= 0x25A:
        hdr = int.from_bytes(data[0x258:0x25A], "little")
        ok_len = "✓" if hdr == len(data) else f"✗ 头部 {hdr}"
    return (f"  {os.path.basename(name):<58} {len(data):>7} B  "
            f"CRC {crc32_official(data):08X}  md5t {md5t_of(data)}  "
            f"版本 {header_version(data):<22} 头长 {ok_len}")


def do_list(ipa: str) -> int:
    with zipfile.ZipFile(ipa) as z:
        names = fw_entries(z)
        print(f"{os.path.basename(ipa)}：{len(names)} 个内置固件")
        total = 0
        for n in names:
            d = z.read(n)
            total += len(d)
            print(describe(n, d))
        print(f"合计 {total} 字节")
    return 0


def do_check(ipa: str) -> int:
    bad = 0
    with zipfile.ZipFile(ipa) as z:
        names = fw_entries(z)
        if not names:
            print(f"✗ 包里没有 {fw_subdir(z)}/*.bin")
            return 1
        for n in names:
            d = z.read(n)
            problems = []
            if len(d) < 0x26A:
                problems.append("太短")
            else:
                hdr = int.from_bytes(d[0x258:0x25A], "little")
                if hdr != len(d):
                    problems.append(f"头部长度 {hdr} ≠ 文件 {len(d)}")
                if md5t_of(d) == "—":
                    problems.append("md5t 缺失")
            if problems:
                bad += 1
                print(f"  ✗ {os.path.basename(n)}：{'；'.join(problems)}")
            else:
                print(f"  ✓ {os.path.basename(n)}")
    print(f"\n{'✅ 全部通过' if bad == 0 else f'❌ {bad} 个有问题'}")
    return 0 if bad == 0 else 1


def do_replace(ipa: str, out: str, pairs: list[tuple[str, str]], strip_old: bool) -> int:
    with zipfile.ZipFile(ipa) as z:
        existing = set(fw_entries(z))
        for src, target in pairs:
            if target not in existing:
                print(f"✗ 包内没有 {target}；新增固件请用 App 内「选择固件文件（.bin）」导入，"
                      f"或改工程重编（抽屉清单是编译进去的）")
                return 2
            if not os.path.exists(src):
                print(f"✗ 找不到替换文件 {src}")
                return 2

        tmp = out + ".tmp"
        with zipfile.ZipFile(tmp, "w", zipfile.ZIP_DEFLATED) as zo:
            mapping = {target: src for src, target in pairs}
            for item in z.infolist():
                if item.filename in mapping:
                    data = open(mapping[item.filename], "rb").read()
                    zo.writestr(item, data)
                    print(f"  替换 {os.path.basename(item.filename)} ← {mapping[item.filename]}")
                else:
                    zo.writestr(item, z.read(item.filename))

    if strip_old and os.path.abspath(out) != os.path.abspath(ipa):
        pass
    os.replace(tmp, out)
    print(f"✓ 已写出 {out}（{os.path.getsize(out)} B）")
    return do_list(out)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--ipa", required=True)
    ap.add_argument("--out")
    ap.add_argument("--list", action="store_true")
    ap.add_argument("--check", action="store_true")
    ap.add_argument("--replace", action="append", default=[],
                    metavar="新文件=包内文件名")
    args = ap.parse_args()

    if not os.path.exists(args.ipa):
        print("找不到 IPA：", args.ipa)
        return 2

    with zipfile.ZipFile(args.ipa) as package:
        try:
            base = fw_subdir(package)
        except ValueError as exc:
            print(exc)
            return 2
    if args.replace:
        pairs = []
        for spec in args.replace:
            if "=" not in spec:
                print(f"✗ --replace 需要 新文件=包内文件名：{spec}")
                return 2
            src, target = spec.split("=", 1)
            pairs.append((src, (target if target.startswith("Payload/") else f"{base}/{target}")))
        out = args.out or args.ipa.replace(".ipa", "-patched.ipa")
        return do_replace(args.ipa, out, pairs, True)

    if args.check:
        return do_check(args.ipa)
    return do_list(args.ipa)


if __name__ == "__main__":
    sys.exit(main())
