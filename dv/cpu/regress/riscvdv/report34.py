#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
"""Summarize audited campaigns. Per-run delay maxima are not additive."""
from collections import Counter
import csv
import json
from generate import WORK

root = WORK / 'traces'
result = []
images = set()
for stage, first in [('DV3',2026123001),('DV4',2026124001)]:
    path = root / f'audit_{first}_1000'
    if json.loads((path/'failures.json').read_text()):
        raise SystemExit(f'{stage}: unresolved failures')
    with (path/'seeds.csv').open() as f:
        rows = list(csv.DictReader(f))
    expected = set(range(first,first+1000))
    payload = {int(r['seed']):r['image_sha256'] for r in rows}
    if set(payload) != expected or len(set(payload.values())) != 1000 or images.intersection(payload.values()):
        raise SystemExit('Missing or repeated executable')
    images.update(payload.values())
    for mode in ['single','dual','wait','extra']:
        samples = [r for r in rows if r['mode']==mode]
        if mode != 'extra' and Counter(int(r['seed']) for r in samples) != Counter(expected):
            raise SystemExit(f'{stage}: incomplete {mode} results')
        if not samples:
            continue
        row = dict(stage=stage,mode=mode,passed=len(samples))
        for key in ('commits','pairs','stores','traps','compressed_mtval','mtval_reads',
                    'denials','hazard_cycles','redirects','inflight_redirects',
                    'squashes','load_replays','interrupts','debug_steps','pmp_faults','sync_exceptions'):
            row[key] = sum(int(s.get(key,0)) for s in samples)
        row['sync_exceptions'] = row['traps'] - row['interrupts']
        for key in ('i_delay','d_delay'):
            row['max_'+key] = max(int(s[key]) for s in samples)
        result.append(row)
with (WORK/'summary34.csv').open('w') as f:
    w = csv.DictWriter(f,fieldnames=list(result[0]),lineterminator='\n')
    w.writeheader()
    w.writerows(result)
