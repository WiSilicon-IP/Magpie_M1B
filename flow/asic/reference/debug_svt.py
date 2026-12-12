# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
"""Resize select drivers on the measured X-stall path of this SVT mapping."""
import hashlib
import re
import sys
from pathlib import Path

src, dst = map(Path, sys.argv[1:])
raw = src.read_bytes()
if hashlib.sha256(raw).hexdigest() != 'd23d27267672eb0758da300df529b893f4ad9b2109f2cebde6dbd4a14992c120':
    raise ValueError('mapping changed, recheck debug state timing')
text = raw.decode()
for module, gate, kind in [
    ('rfu_RF_LATCH1_DBG_PARALLEL1', 'U67', 'NR2'),
    ('rfu_RF_LATCH1_DBG_PARALLEL1', 'U68', 'INV'),
    ('alu', 'U90', 'INV'),
]:
    block = re.search(r'^module ' + module + r' .*?^endmodule', text, re.M | re.S)[0]
    suffix = 'BWP40P140 ' + gate + ' ('
    old = kind + 'D0P7' + suffix
    if block.count(old) != 1:
        raise ValueError(gate)
    text = text.replace(block, block.replace(old, kind + 'D2' + suffix))
with dst.open('x') as f:
    f.write(text)
