#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# Copyright (c) 2026 WiSilicon. All rights reserved.
# Magpie_M1B — see LICENSE for terms.
"""rom_ecc.py IN.bin OUT.hex [--words N] [--fill-words]

ROM image for MEM_ECC=1 SoCs: one 39-bit codeword per line, 10 hex digits,
{check[6:0], data[31:0]}, little-endian 32-bit data words. Check bits are the
SEC-DED (39,32) code of ip/sys/soc_mem (Hsiao columns with the word address
folded in): the column tables are imported from
ip/sys/soc_mem/tools/gen_secded.py, the same generator that writes the RTL
encoder, so the image and soc_secded_enc cannot drift apart.

--fill-words N writes the whole ROM (N words); unused words get the valid
codeword of 0 at their address (a mask-ROM / macro init needs every word).
"""
import argparse
import importlib.util
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
GEN = ROOT / "ip/sys/soc_mem/tools/gen_secded.py"


def load_columns():
    spec = importlib.util.spec_from_file_location("gen_secded", GEN)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    dcol, _ = mod.columns()
    import itertools
    acol = [sum(1 << i for i in c) for c in itertools.combinations(range(7), 2)][:15]
    return dcol, acol


def check_bits(data, addr, dcol, acol):
    c = 0
    for i in range(32):
        if (data >> i) & 1:
            c ^= dcol[i]
    for i in range(15):
        if (addr >> i) & 1:
            c ^= acol[i]
    return c


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("bin")
    ap.add_argument("hex")
    ap.add_argument("--words", type=int, default=4096, help="ROM size in 32-bit words (default 4096 = 16 KB)")
    ap.add_argument("--fill-words", action="store_true", help="emit all --words words")
    a = ap.parse_args()
    if not GEN.exists():
        sys.exit(f"rom_ecc: {GEN} not found (needs the MEM_ECC RTL, lane/dcls or later)")
    dcol, acol = load_columns()
    data = Path(a.bin).read_bytes()
    data += bytes((-len(data)) % 4)
    n = len(data) // 4
    if n > a.words:
        sys.exit(f"rom_ecc: image is {n} words, ROM is {a.words}")
    total = a.words if a.fill_words else n
    lines = []
    for w in range(total):
        d = int.from_bytes(data[4 * w:4 * w + 4], "little") if w < n else 0
        lines.append(f"{(check_bits(d, w, dcol, acol) << 32) | d:010x}\n")
    Path(a.hex).write_text("".join(lines))


if __name__ == "__main__":
    main()
