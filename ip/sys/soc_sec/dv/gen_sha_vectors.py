#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# Copyright (c) 2026 WiSilicon. All rights reserved.
# Magpie_M1A — see LICENSE for terms.
"""Write SHA-256 test vectors for tb_sha256_core.sv.

Output (one hex token per line):
    <nmsg>
    per message: <nblocks> <block0 (128 hex)> ... <digest (64 hex)>
Messages: FIPS 180-4 examples ("", "abc", 448-bit two-block), lengths around
the 55/56/64-byte padding edges, and random messages up to 300 bytes.
Expected digests come from hashlib (independent reference).
"""
import hashlib
import random
import sys


def pad(msg):
    ml = len(msg) * 8
    m = msg + b"\x80"
    m += b"\x00" * ((56 - len(m) % 64) % 64)
    return m + ml.to_bytes(8, "big")


def main(out, seed=1, nrand=40):
    rnd = random.Random(seed)
    msgs = [b"", b"abc",
            b"abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"]
    for n in (55, 56, 57, 63, 64, 65, 119, 120, 128):
        msgs.append(bytes(rnd.randrange(256) for _ in range(n)))
    for _ in range(nrand):
        n = rnd.randrange(301)
        msgs.append(bytes(rnd.randrange(256) for _ in range(n)))
    with open(out, "w") as f:
        f.write("%x\n" % len(msgs))
        for m in msgs:
            p = pad(m)
            f.write("%x\n" % (len(p) // 64))
            for i in range(0, len(p), 64):
                f.write(p[i:i + 64].hex() + "\n")
            f.write(hashlib.sha256(m).hexdigest() + "\n")


if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else "sha_vectors.hex")
