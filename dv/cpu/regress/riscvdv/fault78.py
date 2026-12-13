#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
"""NMI, IRQ, debug and access fault campaigns with a Spike reference."""
import argparse
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
import json
from random import Random
import shutil
import subprocess

from audit import audit, check, events, reference
from generate import ROOT, WORK
from isa56 import assemble

MODES = ('single', 'dual', 'wait')
FIRST = 2026078001


def generate(seed):
    w = WORK / str(seed)
    w.mkdir(parents=True)
    rng = Random(seed)
    src = (ROOT/'events.S').read_text().replace('SEED_VALUE', str(seed))
    for key in 'ABCD':
        body = []
        for _ in range(rng.randint(4, 24)):
            op = rng.choice('xor or and add sub slt sltu sra sll srl mul'.split())
            body.append(f'{op} x{rng.randint(20,27)},x{rng.choice([5,6,20,21])},x{rng.choice([5,6,22,23])}')
        if key == 'C':
            body += ['li a0,7', 'nmi_div: div a1,t0,a0', 'after_div: add a2,a1,t0']
        if key == 'D':
            body.append((ROOT/'fault78.S').read_text())
        src = src.replace('RANDOM_'+key, '\n    '.join(body))
    assemble(w, seed, src)


def run(job):
    seed, mode = job
    w = WORK / str(seed)
    s = json.loads((w/'symbols.json').read_text())
    folder = w/mode
    folder.mkdir()
    shutil.copy(w/'firmware.hex',folder)
    binary = WORK / ('fault1' if mode=='single' else 'fault2')
    args = [binary/'simv_directed','-no_save',f'+SEED={seed}',f'+TOHOST={s["tohost"]:x}',
            f'+STOP_PC={s["write_tohost"]+4:x}', '+WATCHDOG=30000']
    for name in 'irq_timer irq_soft irq_external irq_priority debug_pair nmi_div after_div'.split():
        args.append(f'+{name}={s[name]:x}')
    if mode=='wait':
        args += ['+DGNT_DENY=70','+ILAT_MAX=24','+DLAT_MAX=64']
    if mode!='single':
        args += ['-cm','line+cond+branch+fsm+tgl','-cm_dir',binary/'design.vdb',
                 '-cm_name',f'{mode}_{seed}']
    with (folder/'sim.log').open('w') as log:
        subprocess.run(args,cwd=folder,stdout=log,stderr=subprocess.STDOUT,check=True,timeout=90)


def simulate(first, count, jobs):
    seeds = range(first, first+count)
    with ThreadPoolExecutor(jobs) as pool:
        list(pool.map(generate, seeds))
        list(pool.map(run, [(seed,m) for seed in seeds for m in MODES]))


def verify(w, s, ref, mode):
    from audit import event_reference
    log = (w/mode/'sim.log').read_text()
    rows, stores, sync, prior, extra = ref
    check(not prior and len(sync)==14, 'unexpected reference')
    i, = [i for i,r in enumerate(rows) if r[1]==0x0653272f]
    check(rows[i+1][1]==0x00032783 and stores[-2]==(s['scratch'],rows[i+1][3],4),
          'AMO completion and readback')
    check(all(sum(r[0]==s[label]+4 for r in rows)==1 for label in ('bus_work','bus_fixup')),
          'DIV replay count')
    check(sync[8:]==[(s['bus_work'],5,0x50000),(s['bus_fixup'],5,0x50004),
                     (s['bus_store'],7,0x50008),(s['bus_amo'],7,0x50000),
                     (0x50040,1,0x50040),(s['span_pc'],1,s['span_pc']+2)], 'fault plan')
    # First overlay the original four interrupt entries, then both masked-MIE NMIs.
    base = (rows,stores,sync[:8],prior,extra)
    rows,_,traps,_,_ = event_reference(base,s,log,1 if mode=='single' else 2)
    pc = s['after_div']
    check(list(events(log,'NMI',[16]))==[(pc,),(pc,)], 'NMI count or restart PC')
    idx, = [i for i,r in enumerate(rows) if r[0]==pc]
    rows[idx:idx] = [(s['irq_vector'],0x30200073,0,0)]*2
    traps[4:4] = [(pc,0x80000010,0)]*2
    traps.extend(sync[8:])
    # The asynchronous events have already been expanded above.
    symbols = {k:v for k,v in s.items() if k!='irq_vector'}
    stats, notes = audit(w, mode, symbols, (rows,stores,traps,{},extra))
    check(not notes, 'unexpected mtval deviation')
    req = list(events(log,'BADREQ',[16,10]))
    check(req==[(0x50000,0),(0x50004,0),(0x50008,1),(0x50000,0)], 'fault requests')
    err = list(events(log,'WERR',[16,10]))
    check([a for a,_ in err]==[0x50000,0x50004,0x50008], 'W stage faults')
    if mode!='wait':
        check([state for _,state in err[:2]]==[1,2], 'DIV cancellation stages')
    stats['work_flush'] = sum(state==1 for _,state in err)
    stats['fixup_flush'] = sum(state==2 for _,state in err)
    sample, = events(log,'STRESS',[10]*8)
    stats['denied'] = sample[0]
    if mode!='single':
        paired = {p for _,p,_ in events(log,'PAIR',[10,16,16])}
        issued = {p for p, in events(log,'ISSUE',[16])}
        check(s['debug_pair'] in paired and s['debug_pair']+8 not in paired, 'step serialization')
        check(s['pmp_before'] not in issued, 'PMP slot 1')
        for name in ('pmp_load','pmp_store','bus_store'):
            check(s[name] in issued and s[name] not in paired, 'faulted pair '+name)
    return stats


def report(count):
    import hashlib
    totals = {m:Counter() for m in MODES}
    failures = {}
    images = set()
    for seed in range(FIRST,FIRST+count):
        w = WORK / str(seed)
        mode = 'reference'
        try:
            s = json.loads((w/'symbols.json').read_text())
            ref = reference(w,s)
            digest = hashlib.sha256((w/'fw.bin').read_bytes()).hexdigest()
            check(digest not in images, 'duplicate image')
            result = {}
            for mode in MODES:
                result[mode] = verify(w,s,ref,mode)
            images.add(digest)
            for mode in MODES:
                totals[mode].update(result[mode])
        except Exception as exc:
            failures[seed] = (mode,repr(exc))
    data = dict(passed=len(images), failures=failures, totals=totals)
    (WORK/'results78.json').write_text(json.dumps(data,sort_keys=True,indent=2)+'\n')
    print(len(images),'matched',len(failures),'failed',list(failures.items())[:3])
    check(not failures and totals['wait']['denied']>0,'verification failed')


if __name__=='__main__':
    p = argparse.ArgumentParser()
    p.add_argument('--count',type=int,default=200)
    p.add_argument('--jobs',type=int,default=6)
    p.add_argument('--audit-only',action='store_true')
    args = p.parse_args()
    if not args.audit_only:
        simulate(FIRST,args.count,args.jobs)
    report(args.count)
