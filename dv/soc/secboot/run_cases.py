#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# Copyright (c) 2026 WiSilicon. All rights reserved.
# Magpie_M1B — see LICENSE for terms.
"""Sign sb_app.bin, run tb_soc_secboot for each case, check the outcome.
Cases run one at a time (CPU load rule)."""
import os
import re
import subprocess
import sys

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", ".."))
sys.path.insert(0, os.path.join(ROOT, "sw", "secboot", "tools"))
import ecdsa_p256 as ec  # noqa: E402
import mkimage  # noqa: E402

W = sys.argv[1]
app = open(os.path.join(W, "sb_app.bin"), "rb").read()
d, q = ec.keygen()
kh = mkimage.key_hash(q).hex()
d2, q2 = ec.keygen()


def hexfile(name, img):
    p = os.path.join(W, name + ".hex")
    img += b"\x00" * (-len(img) % 4)
    with open(p, "w") as f:
        for i in range(0, len(img), 4):
            f.write("%08x\n" % int.from_bytes(img[i:i + 4], "little"))
    return p


good, _ = mkimage.build(d, q, app, version=3, entry=0)
tamper = bytearray(good); tamper[0x200 + 0x40] ^= 0x10
other, _ = mkimage.build(d2, q2, app, version=3, entry=0)
cases = [  # name, image, lc, rot, minver, expect ("APP" + skip flag or "SAFE" + error code)
    ("prod_good", good, "5a", kh, 2, ("APP", 0)),
    ("prod_tampered", bytes(tamper), "5a", kh, 0, ("SAFE", 7)),
    ("prod_wrong_key", other, "5a", kh, 0, ("SAFE", 6)),
    ("prod_rollback", good, "5a", kh, 4, ("SAFE", 5)),
    ("dev_blank_key", bytes(tamper), "a5", "00" * 32, 0, ("APP", 1)),
]
sel = os.environ.get("SB_CASES")
if sel:
    cases = [c for c in cases if c[0] in sel.split(",")]
bad = 0
for name, img, lc, rot, minv, exp in cases:
    hx = hexfile(name, img)
    log = os.path.join(W, name + ".log")
    subprocess.run(["./simv", "+vcs+lic+wait", "+IMG=" + hx, "+LC=" + lc, "+ROT=" + rot,
                    "+MINVER=%d" % minv, "-l", log], cwd=W, capture_output=True)
    txt = open(log, errors="replace").read()
    m = re.search(r"SECBOOT (APP|SAFE) stat=([0-9a-f]{8})(?:.*?checks=(\w+))?(?:.*?jump_cycle=(\d+))?", txt)
    if not m:
        bad += 1
        print("FAIL %-16s no result (%s)" % (name, (re.findall(r"SECBOOT.*", txt) or ["?"])[-1]))
        continue
    kind, stat = m.group(1), int(m.group(2), 16)
    err, skip = (stat >> 8) & 0xFF, (stat >> 16) & 1
    ok = kind == exp[0] and ((kind == "APP" and m.group(3) == "f" and skip == exp[1] and err == 0) or
                             (kind == "SAFE" and err == exp[1]))
    bad += not ok
    extra = " jump at cycle %s (%.2f ms @500 MHz)" % (m.group(4), int(m.group(4)) / 5e5) if m.group(4) else ""
    print("%s %-16s %s stat=%08x%s" % ("PASS" if ok else "FAIL", name, kind, stat, extra))
print("SECBOOT_SOC_RESULT: %s (%d cases, %d fail)" % ("PASS" if not bad else "FAIL", len(cases), bad))
sys.exit(1 if bad else 0)
