# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
"""Replace SVT full adders on reported multiplier carry arcs, keeping all pins.
Use the PrimeTime limit report for this exact reset-guarded DC netlist.
Re-run all corners, gate regression and power analysis on the new output.
"""
from pathlib import Path
import argparse
import re


def optimize(netlist, report):
    if 'Design : cpu_m1b_top' not in report or 'slack (VIOLATED)' not in report:
        raise ValueError('need a full CPU setup limit report')
    names = set(re.findall(r'^\s*u_core/u_mul/(\w+)/CO\s+\(FA1D1BWP40P140\)', report, re.M))
    if not names:
        raise ValueError('no matching SVT multiplier carry arcs')
    modules = re.findall(r'^module mul\s*\(.*?^endmodule', netlist, re.M | re.S)
    if len(modules) != 1 or not re.search(r'\bmul u_mul\s*\(', netlist):
        raise ValueError('expected hierarchical mul instance')
    original = modules[0]
    block = original
    for name in sorted(names):
        pattern = r'\bFA1D1BWP40P140(\s+' + re.escape(name) + r'\s*\([^;]*\);)'
        cells = re.findall(pattern, block)
        if len(cells) != 1 or set(re.findall(r'\.(\w+)\s*\(', cells[0])) != {'A','B','CI','S','CO'}:
            raise ValueError('unexpected mapping for ' + name)
        block = re.sub(pattern, r'FA1OPTCD1BWP40P140\1', block)
    return netlist.replace(original, block), sorted(names)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    for arg in ('input', 'report', 'output'):
        parser.add_argument(arg, type=Path)
    args = parser.parse_args()
    updated, cells = optimize(args.input.read_text(), args.report.read_text())
    with args.output.open('x') as f:
        f.write(updated)
    print(len(cells), 'SVT multiplier carry cells:', *cells)
