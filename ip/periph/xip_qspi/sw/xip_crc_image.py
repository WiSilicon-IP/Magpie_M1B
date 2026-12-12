#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# Copyright (c) 2026 WiSilicon. All rights reserved.
# Magpie_M1A — see LICENSE for terms.
"""xip_crc_image.py -- build the flash image for xip_qspi with LINE_CRC=1 / CTRL.CRC_EN=1.

Window line L (32 bytes at window offset 32*L) is stored as a 36-byte record at
flash offset XOFS + 36*L: the 32 data bytes followed by CRC-32C (Castagnoli,
reflected, init and xorout 0xFFFFFFFF) computed over the 4-byte little-endian
line index L and then the 32 data bytes; the CRC is stored little-endian.
(HSR: HSR-XIP-03)

    xip_crc_image.py in.bin out.bin                 # binary -> binary records
    xip_crc_image.py in.bin out.hex --hex           # 32-bit little-endian words, one per line
    xip_crc_image.py in.hex out.hex --hex-in --hex  # input = hex words (e.g. from objcopy + tool)
    xip_crc_image.py --selftest

The image is written relative to XOFS (program it at flash address XOFS).
The input is padded with 0xFF to a whole number of lines.
"""
import argparse
import struct
import sys

POLY = 0x82F63B78
_T = []
for _i in range(256):
    _c = _i
    for _ in range(8):
        _c = (_c >> 1) ^ POLY if _c & 1 else _c >> 1
    _T.append(_c)


def crc32c(data, crc=0xFFFFFFFF):
    for b in data:
        crc = _T[(crc ^ b) & 0xFF] ^ (crc >> 8)
    return crc


def line_record(index, line):
    assert len(line) == 32
    c = crc32c(struct.pack("<I", index) + line) ^ 0xFFFFFFFF
    return line + struct.pack("<I", c)


def build(data):
    data = bytes(data) + b"\xff" * (-len(data) % 32)
    return b"".join(line_record(i, data[32 * i:32 * i + 32]) for i in range(len(data) // 32))


def read_hex_words(path):
    out = bytearray()
    for tok in open(path).read().split():
        if tok.startswith("@"):
            raise SystemExit("address records are not supported")
        out += struct.pack("<I", int(tok, 16))
    return bytes(out)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("inp", nargs="?")
    ap.add_argument("out", nargs="?")
    ap.add_argument("--hex", action="store_true", help="write 32-bit little-endian hex words")
    ap.add_argument("--hex-in", action="store_true", help="input is hex words")
    ap.add_argument("--selftest", action="store_true")
    a = ap.parse_args()
    if a.selftest:
        assert crc32c(b"123456789") ^ 0xFFFFFFFF == 0xE3069283          # CRC-32C check value
        r = line_record(0, bytes(range(32)))
        assert len(r) == 36
        print("selftest ok")
        return
    if not a.inp or not a.out:
        ap.error("in and out are required")
    data = read_hex_words(a.inp) if a.hex_in else open(a.inp, "rb").read()
    img = build(data)
    if a.hex:
        with open(a.out, "w") as f:
            f.write("\n".join("%08x" % w for (w,) in struct.iter_unpack("<I", img)) + "\n")
    else:
        open(a.out, "wb").write(img)
    print("lines %d, image bytes %d" % (len(img) // 36, len(img)))


if __name__ == "__main__":
    sys.exit(main())
