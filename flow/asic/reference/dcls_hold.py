#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
"""Delay only failing register D pins from a PT constraint report."""
from pathlib import Path
import re
import sys


def patch(netlist, report):
    section = re.search(r"(?ms)^   min_delay/hold .*?\n\n(?=\s*Endpoint)(.*?)(?:\n\n|\Z)", report)
    if not section:
        raise ValueError('No hold section')
    modules = {m[1]:m[0] for m in re.finditer(r'(?ms)^ *module\s+(\w+)\b.*?^endmodule', netlist)}
    targets = set()
    for row in section[1].splitlines():
        if 'VIOLATED' not in row:
            continue
        path = row.split()[0]
        *steps, reg, pin = path.split('/')
        if pin != 'D' or not re.fullmatch(r'\w+',reg):
            raise ValueError(f'Unexpected endpoint {path}')
        mod = 'm1b_dcls_syn'
        for step in steps:
            inst = re.search(r'\n\s*(\w+)\s+' + re.escape(step) + r'\s*\(', modules[mod])
            if not inst or inst[1] not in modules:
                raise ValueError((path,mod,step,inst and inst[1]))
            mod = inst[1]
        targets.add((mod,reg))
    if not targets:
        raise ValueError('No failing shift registers')
    pattern = (r'(?m)^  (?:S)?DFQ\w*BWP40P140(LVT)?\s+(\w+)'
               r'\s*\(\s*\.D\(\s*([\w\[\]]+)\s*\)')
    seen = set()

    def delay(m):
        vt, reg, d = m.groups()
        if (mod,reg) not in targets:
            return m[0]
        if (mod,reg) in seen or d.startswith('dcls_hold_'):
            raise ValueError(f'Duplicate endpoint {reg}')
        seen.add((mod,reg))
        pin = 'dcls_hold_' + reg
        drive = 'BUFFD1' if reg.startswith(('head_reg_', 'available_reg_')) else 'DEL050MD1'
        cell = drive + 'BWP40P140' + (vt or '')
        return (f'  wire {pin};\n  {cell} delay_{reg} ( .I({d}), .Z({pin}) );\n'
                + m[0][:m.start(3)-m.start()] + pin + m[0][m.end(3)-m.start():])

    result = netlist
    for mod in sorted({m for m,_ in targets}):
        original = modules[mod]
        result = result.replace(original, re.sub(pattern, delay, original), 1)
    if targets != seen:
        raise ValueError(f'Unmatched endpoints {targets - seen}')
    print(f'Inserted {len(seen)} delay cells')
    return result


if __name__ == '__main__':
    src, rpt, dst = map(Path, sys.argv[1:])
    result = patch(src.read_text(), rpt.read_text())
    with dst.open('x') as f:
        f.write(result)
