#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
"""Check every injected site, configuration, selftest and alarm."""
import sys
from pathlib import Path
from itertools import product


def verify(path):
    configs = set(product(range(1,4), [(0,0),(1,0),(0,1)]))
    boundaries = set(product(configs, range(2)))
    rf = set(product(configs, range(2), range(32)))
    completed = set()
    latency = {c: [[], []] for c in configs}
    lines = Path(path).read_text().splitlines()
    if lines.count('DV10 PASS') != 1 or any('Fatal:' in line for line in lines):
        raise ValueError('bad simulation exit')
    for line in lines:
        kind, *tokens = line.split() or ['']
        if kind not in ('RF','PASS','INJECT'):
            continue
        row = dict(t.split('=') for t in tokens)
        cfg = d, _ = int(row['D']), (int(row['BP']),int(row['W']))
        if kind=='PASS':
            if cfg in completed or int(row['selftest'])!=508:
                raise ValueError(line)
            completed.add(cfg)
            continue
        side = int(row['side'])
        cycles = int(row['latency'])
        if kind=='INJECT':
            boundaries.remove((cfg,side))
            if int(row['bits'])!=508 or cycles!=(1 if side else d+1):
                raise ValueError(line)
            continue
        bit = int(row['bit'])
        rf.remove((cfg,side,bit))
        latency[cfg][side].append(cycles)
    for d in range(1,4):
        if lines.count(f"GUARD D={d} blocked=149 grants=1")!=1:
            raise ValueError("missing request guard test")
    if completed!=configs or boundaries or rf:
        raise ValueError('missing cases')
    print('offset,shadow_bp_setting,fetch64,side,rf_cases,min_cycles,max_cycles')
    for cfg in sorted(configs):
        for side,timing in enumerate(latency[cfg]):
            print(cfg[0],*cfg[1],side,len(timing),min(timing),max(timing),sep=',')


if __name__=='__main__':
    verify(sys.argv[1])
