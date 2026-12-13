#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
"""Corrupt copies of real DV3/DV4 evidence to test failure detection."""
import json
import re
import shutil
import tempfile
import unittest
from pathlib import Path

from audit import WORK, audit, reference


class Checks(unittest.TestCase):
    def damage(self, pattern, replacement, expected, seed='2026124001'):
        source = WORK / 'traces' / seed
        symbols = json.loads((source / 'elf.json').read_text())['symbols']
        ref = reference(source, symbols)
        with tempfile.TemporaryDirectory() as tmp:
            w = Path(tmp)
            shutil.copy(source / 'fw.bin', w)
            shutil.copytree(source / 'wait', w / 'wait')
            audit(w, 'wait', symbols, ref)
            path = w / 'wait/sim.log'
            changed, n = re.subn(pattern, replacement, path.read_text(), count=1, flags=re.M)
            self.assertEqual(n, 1)
            path.write_text(changed)
            with self.assertRaisesRegex(ValueError, expected):
                audit(w, 'wait', symbols, ref)

    def test_exit_address(self):
        from inject_zb import inject_zb
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "exit.S"
            pair = "la x15, test_done\njalr x0, x15, 0"
            path.write_text("main:\nnop\n" + pair + "\ntest_done:\n")
            inject_zb(path, every=2, rot0=7)
            data = path.read_text()
            self.assertIn(pair, data)
            self.assertLess(data.index("reserved -> trap"), data.index(pair))

    def test_irq(self):
        self.damage(r'^IRQ (\w+) 80000007', r'IRQ \1 80000003', 'interrupt plan')

    def test_step(self):
        self.damage(r'^HALT \w+ 4', 'HALT 00000000 4', 'halt / step')

    def test_pmp(self):
        self.damage(r'^TRAP (\w+) 00000005', r'TRAP \1 00000004', 'trap')

    def test_flush(self):
        self.damage(r'^STRESS (\d+ \d+ \d+) \d+', r'STRESS \1 0',
                    'no redirect', '2026123001')

    def test_delay(self):
        self.damage(r'^STRESS (\d+ \d+ \d+ \d+) \d+', r'STRESS \1 1',
                    'missing long delay', '2026123001')


if __name__ == '__main__':
    unittest.main()
