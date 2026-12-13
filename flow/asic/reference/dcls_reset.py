#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
"""Clamp the synchronous reset of the DCLS countdown in a DC scan netlist."""
import re
import sys
from pathlib import Path


def patch(netlist):
    pattern = r'(?ms)^module m1b_dcls_guard_OFFSET2\s*\(.*?^endmodule\b'
    modules = list(re.finditer(pattern, netlist))
    if len(modules) != 1:
        raise ValueError('Expected one hierarchical OFFSET=2 guard')
    m = modules[0]
    block = m.group()
    if 'dcls_reset_' in block or not re.search(r'\binput\b[^;]*\bresetn\b', block):
        raise ValueError('Already patched or missing resetn')
    for i in range(2):
        ff = (rf'(?m)^  SDFQ\w*BWP40P140(LVT)?\s+remaining_reg_{i}_\s*'
              r'\(\s*\.D\(\s*(\w+)\s*\)')
        found = list(re.finditer(ff, block))
        if len(found) != 1:
            raise ValueError(f'Expected one scan flop for bit {i}')
        pin = found[0]
        wire = f'dcls_reset_d{i}'
        cell = 'AN2D1BWP40P140' + (pin[1] or '')
        gate = (f'  wire {wire};\n  {cell} dcls_reset_gate{i} '
                f'( .A1(resetn), .A2({pin[2]}), .Z({wire}) );\n')
        block = block[:pin.start()] + gate + block[pin.start():pin.start(2)] + wire + block[pin.end(2):]
    return netlist[:m.start()] + block + netlist[m.end():]


if __name__ == '__main__':
    src, dst = map(Path, sys.argv[1:])
    result = patch(src.read_text())
    with dst.open('x') as f:
        f.write(result)
