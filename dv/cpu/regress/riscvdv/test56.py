#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
"""Mutation tests against copies of a campaign sample."""
from pathlib import Path
import shutil
import tempfile
import unittest

import check56


class Mutation(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.addCleanup(setattr, check56, 'WORK', check56.WORK)
        base = check56.WORK
        check56.WORK = Path(tmp.name)
        self.job = ('5',2026050001)
        self.seed = check56.WORK/'dv5'/str(self.job[1])
        shutil.copytree(base/'dv5'/self.seed.name,self.seed)
        self.assertIsNone(check56.sample(self.job)[-1])

    def test_failed_sc(self):
        trace = self.seed/'wait/dut_commit.trace'
        old = trace.read_text()
        trace.write_text(old.replace(',1871262f,12,00000001',',1871262f,12,00000000'))
        self.assertIn('writeback',str(check56.sample(self.job)[-1]))

    def test_store(self):
        log = self.seed/'dual/sim.log'
        log.write_text(log.read_text().replace('STORE ','OMIT ',1))
        self.assertIn('store count',str(check56.sample(self.job)[-1]))

    def test_short_trace(self):
        trace = self.seed/'single/dut_commit.trace'
        trace.write_text(trace.read_text().rsplit('\n',2)[0]+'\n')
        self.assertIsNotNone(check56.sample(self.job)[-1])


if __name__ == '__main__':
    unittest.main()
