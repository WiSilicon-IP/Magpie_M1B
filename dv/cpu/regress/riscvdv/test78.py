#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
"""Corrupt a copy of a dual-issue trace to test event checking."""
import json
from pathlib import Path
import shutil
import tempfile
import unittest

from fault78 import FIRST, WORK, reference, verify


class EventMutation(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.w = Path(tmp.name)/'case'
        shutil.copytree(WORK/str(FIRST),self.w)
        self.s = json.loads((self.w/'symbols.json').read_text())
        self.ref = reference(self.w,self.s)
        self.log = self.w/'dual/sim.log'
        verify(self.w,self.s,self.ref,'dual')

    def mutate(self,old,new,reason):
        text = self.log.read_text()
        self.assertIn(old,text)
        self.log.write_text(text.replace(old,new,1))
        with self.assertRaisesRegex(ValueError,reason):
            verify(self.w,self.s,self.ref,'dual')

    def test_missing_nmi(self):
        self.mutate('NMI ','OMIT ','NMI count')

    def test_wrong_div_state(self):
        self.mutate('WERR 00050004 2','WERR 00050004 1','DIV cancellation')

    def test_pmp_high_half(self):
        pc = self.s['span_pc']
        self.mutate(f'TRAP {pc:08x} 00000001 {pc+2:08x}',
                    f'TRAP {pc:08x} 00000001 {pc:08x}', 'trap ')

    def test_bad_amo_write(self):
        self.mutate('BADREQ 00050008 1','BADREQ 00050008 1\nBADREQ 00050000 1','fault requests')


if __name__=='__main__':
    unittest.main()
