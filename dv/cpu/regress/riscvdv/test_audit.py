# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
"""Mutate copies of one completed DV2 run to exercise the checker."""
import json
from pathlib import Path
import shutil
import tempfile
import unittest

from audit import WORK, audit, reference


class NegativeTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.w = Path(self.temp.name)
        source = WORK / 'traces/2026122001'
        self.sym = json.loads((source / 'elf.json').read_text())['symbols']
        self.ref = reference(source, self.sym)
        shutil.copy(source / 'fw.bin', self.w)
        shutil.copytree(source / 'dual', self.w / 'dual')
        audit(self.w, 'dual', self.sym, self.ref)

    def corrupt(self, tag, field, message, file='sim.log'):
        path = self.w / 'dual' / file
        lines = path.read_text().splitlines()
        i = next(i for i, line in enumerate(lines) if line.startswith(tag))
        separator = ',' if file.endswith('.trace') else ' '
        fields = lines[i].split(separator)
        fields[field] = f'{int(fields[field], 16) ^ 1:x}'
        lines[i] = separator.join(fields)
        path.write_text('\n'.join(lines)+'\n')
        with self.assertRaisesRegex(ValueError, message):
            audit(self.w, 'dual', self.sym, self.ref)

    def test_store(self):
        self.corrupt('STORE ', 2, 'store')

    def test_trap(self):
        self.corrupt('TRAP ', 2, 'trap')

    def test_pair(self):
        self.corrupt('PAIR ', 3, 'bad pair')

    def test_writeback(self):
        self.corrupt('0,', 4, 'writeback', 'dut_commit.trace')

    def test_cycle(self):
        self.corrupt('CYCLE ', 2, 'rdcycle')


if __name__ == '__main__':
    unittest.main()
