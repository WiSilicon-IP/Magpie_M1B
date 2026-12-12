# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
"""Apply selected CSR read driver changes to the measured hold-fixed LVT mapping."""
import hashlib
from pathlib import Path
import re
import sys

source, output = sys.argv[1:]
raw = Path(source).read_bytes()
if hashlib.sha256(raw).hexdigest() != '613abea4fc9dac8b23210c936bae2d9231d22016d28deffafd5ce22513934ee7':
    raise ValueError('recheck CSR timing on the new mapping')
text = raw.decode()
original = re.search(r'^module csr_\w+ .*?^endmodule', text, re.S | re.M)[0]
block = original
for inst, before, after in [
    ('U1669','INR2D1','INR2D2'),
    ('U1663','NR3D0P7','NR3D1'),
    ('U287','ND2D3','ND2D4'),
]:
    suffix = 'BWP40P140LVT ' + inst + ' ('
    if block.count(before + suffix) != 1:
        raise ValueError(inst)
    block = block.replace(before + suffix, after + suffix)
with Path(output).open('x') as f:
    f.write(text.replace(original, block))
