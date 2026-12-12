# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
"""Apply a drive-strength ECO to the measured dual issue LVT mapping."""
import hashlib
import re
import sys
from pathlib import Path

src, dst = map(Path, sys.argv[1:])
raw = src.read_bytes()
if hashlib.sha256(raw).hexdigest() != '7f2a06c32c68d491dedd547993455e622586a3bd13ae976fdb9c4b2914fcaf36':
    raise ValueError('mapping changed, recheck debug cone')
s = raw.decode()
before = re.search(r'^module csr\w* .*?^endmodule', s, re.M | re.S)[0]
block = before
for gate, old, new in [("U2027", "INVD2", "INVD4")]:
    suffix = "BWP40P140LVT " + gate + " ("
    if block.count(old + suffix) != 1:
        raise ValueError(gate)
    block = block.replace(old + suffix, new + suffix)
with dst.open('x') as f:
    f.write(s.replace(before, block))
