#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
"""Batch RTL runs, splitting stdout into one evidence file per reset."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import re
import shutil
import subprocess as sp
from generate import WORK

MODES = ('single','dual','wait')
CM = os.environ.get('DV_CM','line+cond+branch+fsm+tgl')


def run(job):
    mode, ids = job
    batch = f'dv{args.stage}_{ids[0]}_{mode}'
    root = WORK / f'dv{args.stage}'
    w = WORK / 'batches' / batch
    w.mkdir(parents=True, exist_ok=False)
    cases = [str(len(ids))]
    for seed in ids:
        d = root / str(seed)
        s = json.loads((d/'symbols.json').read_text())
        out = d/mode
        out.mkdir()
        shutil.copy(d/'firmware.hex',out)
        cases.append(f'{seed} {s["tohost"]:x} {s["write_tohost"]+4:x} {out}')
    (w/'cases.txt').write_text('\n'.join(cases)+'\n')
    prefix = 'pmp' if args.stage == '6p' else 'isa'
    binary = WORK / (prefix + ('1' if mode=='single' else '2'))
    cmd = [binary/'simv_directed','-no_save','+WATCHDOG=30000']
    if mode == 'wait':
        cmd += ['+DGNT_DENY=65','+ILAT_MAX=15','+DLAT_MAX=32']
    if mode != 'single' and CM:
        cmd += ['-cm',CM,'-cm_dir',binary/'design.vdb','-cm_name',batch]
    with (w/'sim.log').open('w') as log:
        sp.run(cmd, cwd=w, stdout=log, stderr=sp.STDOUT, check=True, timeout=240)
    text = (w/'sim.log').read_text()
    parts = re.split(r'^START (\d+)\s*$',text,flags=re.M)
    if 'BATCH PASS' not in text or 'Fatal:' in text or list(map(int,parts[1::2])) != list(ids):
        raise ValueError(f'incomplete {batch}, see {w}/sim.log')
    for seed, data in zip(ids,parts[2::2]):
        if data.count('TOHOST PASS') != 1:
            raise ValueError(f'missing exit: {seed}')
        (root / str(seed) / mode / 'sim.log').write_text(data)
    print(batch,len(ids),flush=True)


if __name__ == '__main__':
    p=argparse.ArgumentParser()
    p.add_argument('stage',choices=('5','6','6c','6p'))
    p.add_argument('first',type=int)
    p.add_argument('count',type=int)
    p.add_argument('--batch',type=int,default=50)
    p.add_argument('--jobs',type=int,default=6)
    args=p.parse_args()
    stop=args.first+args.count
    jobs=[(mode,range(i,min(i+args.batch,stop))) for i in range(args.first,stop,args.batch)
          for mode in MODES]
    with ThreadPoolExecutor(args.jobs) as pool:
        list(pool.map(run,jobs))
