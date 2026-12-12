# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
"""Replay measured, mapping-specific M1B latch ECOs on reset-guarded netlists."""
import argparse
import hashlib
from pathlib import Path
import re

from hold import endpoints, insert

# Exact snapshots, including DC headers. Never edit an unrelated mapping by instance number.
INPUTS = {
    "svt": "7925c93d7633c578f6d78f941f566d8fb25cd4ae265ac9cc43f549e31dc2b546",
    "lvt": "1b19db42b63d5b368b96e232ce2a0fd6a0e30d530e0094e115567c1f8e9e5119",
}
OUTPUTS = {
    "svt": "1ba46381ec0b97caaa709bc0d5b304ef789691ce403902f96162e70a9699467c",
    "lvt": "3ca8b4897bb6da1b8af6b7593bb0d783c6bf0a1ea67a060c705672c52ff6aed8",
}


def resize_debug(text):
    block = re.search(r'^module csr\w* .*?^endmodule', text, re.M | re.S)[0]
    original = block
    for name, old, new in (
        ('U1480', 'IND2D1', 'IND2D2'),
        ('U1844', 'INVD3', 'INVD6'),
        ('U2441', 'AO21D1', 'AO21D2'),
        ('U434', 'ND3D0P7', 'ND3D1'),
        ('U1841', 'ND2D1', 'ND2D2'),
    ):
        key = old + 'BWP40P140LVT ' + name + ' ('
        if block.count(key) != 1:
            raise ValueError(key)
        block = block.replace(key, new + 'BWP40P140LVT ' + name + ' (')
    return text.replace(original, block)


def optimize_carry(text):
    text, count = re.subn(
        r'FA1D1BWP40P140 (intadd_1_U\d+ \( \.A\(x_pc\[\d+\]\), \.B\(id_imm\[\d+\]\))',
        r'FA1OPTCD1BWP40P140 \1', text)
    if count != 30:
        raise ValueError('unexpected PC adder')
    return text


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("vt", choices=INPUTS)
    parser.add_argument("guarded", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("reports", type=Path, nargs="*")
    args = parser.parse_args()
    data = args.guarded.read_bytes()
    if hashlib.sha256(data).hexdigest() != INPUTS[args.vt]:
        parser.error("DC mapping changed. Re-analyze and select cells again.")
    if args.vt == "lvt":
        if len(args.reports) != 4:
            parser.error("supply both fast corners at 30 ps and 40 ps hold uncertainty")
        result = resize_debug(insert(data.decode(), endpoints(args.reports)))
    else:
        if args.reports:
            parser.error("no hold reports expected for SVT")
        result = optimize_carry(data.decode())
    if hashlib.sha256(result.encode()).hexdigest() != OUTPUTS[args.vt]:
        parser.error("output differs from the STA-tested netlist")
    with args.output.open("xb") as out:
        out.write(result.encode())


if __name__ == "__main__":
    main()
