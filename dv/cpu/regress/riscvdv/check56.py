#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
"""Require complete architectural agreement before counting functional bins."""
import argparse
from collections import Counter
from concurrent.futures import ProcessPoolExecutor
import csv
from hashlib import sha256
import json
import re

from audit import audit, reference, check, events
from isa56 import AMO, OPS, MULDIV
from sim56 import MODES
from generate import WORK

EXT = {op.split()[0] for op in OPS}
ATOMIC = {op+'.w' for op in AMO + ['lr','sc']}


def functional(w, ref, stage):
    commits, stores, traps, _, _ = ref
    names = {}
    for line in (w/'spike.log').read_text().splitlines():
        m = re.search(r': 0x(\w+) \(0x(\w+)\) (\S+)', line)
        if m:
            names[int(m[1],16)] = m[3].replace('rev8.rv32','rev8')
    regs = [0]*32
    counts = Counter()
    status = []
    for pc, ins, rd, val in commits:
        op = names[pc]
        if ins & 127 == 0x2f:
            op = re.sub(r'\.(aqrl|aq|rl)$','',op)
            check(op in ATOMIC, f'unknown atomic {op}')
            order = ('plain','rl','aq','aqrl')[(ins>>25)&3]
            counts[f'{op}/{order}'] += 1
            if op == 'sc.w':
                status.append(val)
                counts['sc_fail' if val else 'sc_success'] += 1
        if op in ('czero.eqz','czero.nez'):
            counts[op+('/nonzero' if regs[(ins>>20)&31] else '/zero')] += 1
        if op in MULDIV and op.startswith(('div','rem')):
            a,b = regs[(ins>>15)&31],regs[(ins>>20)&31]
            if not b:
                counts[op+'/zero'] += 1
            if a==0x80000000 and b==0xffffffff and op in ('div','rem'):
                counts[op+'/overflow'] += 1
        counts[op] += 1
        if rd:
            regs[rd] = val
    check(status==[0,1], f'LR/SC {status}')
    check(len(traps)=={'5':0,'6':1,'6c':1,'6p':3}[stage], f'unexpected exceptions {traps}')
    if stage=='5':
        check(not ((EXT|ATOMIC)-counts.keys()), f'missing {(EXT|ATOMIC)-counts.keys()}')
    else:
        for _, cause, _ in traps:
            counts['trap/'+str(cause)] += 1
        if stage=='6p':
            # Locked pmpaddr write of zero must leave the NA4 address intact.
            locked = [(ins >> 20)-0x3b0 for _,ins,_,_ in commits
                      if ins & 0xfffff == 0x01073 and 0x3b0 <= ins >> 20 < 0x3b8]
            check(len(locked)==1, 'missing PMP lock probe')
            counts[f'pmp_locked/{locked[0]}'] += 1
            check([t[1] for t in traps[1:]]==[5,7], 'PMP faults')
    return counts


def sample(job):
    stage,seed=job
    w=WORK/f'dv{stage}'/str(seed)
    mode='reference'
    try:
        s=json.loads((w/'symbols.json').read_text())
        ref=reference(w,s)
        first_writes = [r[3] for r in ref[0][:2] if r[2] == 1]
        check(ref[0][0][0]==4096 and first_writes[-1]==seed, 'wrong program')
        rows=[]
        for mode in MODES:
            counts, notes=audit(w,mode,s,ref)
            check(not notes,'unexpected mtval exception')
            log=(w/mode/'sim.log').read_text()
            stats,=events(log,'STRESS',[10]*8)
            counts.update(denied=stats[0],hazards=stats[1],redirects=stats[2])
            if mode!='single':
                check(counts['pairs']>0,'no paired retirement')
                for idx,_,_ in events(log,'PAIR',[10,16,16]):
                    check(all(r[1]&127!=0x2f for r in ref[0][idx:idx+2]),'paired atomic')
            rows.append((mode,counts))
        mode='coverage'
        return seed,sha256((w/'fw.bin').read_bytes()).hexdigest(),rows,functional(w,ref,stage),None
    except Exception as e:
        return seed,None,None,None,(mode,repr(e))


def main():
    p=argparse.ArgumentParser()
    p.add_argument('stage',choices=('5','6','6c','6p'))
    p.add_argument('--jobs',type=int,default=8)
    args=p.parse_args()
    n={'5':2000,'6':10000,'6c':200,'6p':200}[args.stage]
    first=2026000001+{'5':50000,'6':60000,'6c':70000,'6p':80000}[args.stage]
    folder=WORK/f'dv{args.stage}'
    isa=Counter()
    totals={m:Counter() for m in MODES}
    failed={}
    images=set()
    keys='commits pairs compressed_pairs waw_pairs traps stores denied hazards redirects'.split()
    with ProcessPoolExecutor(args.jobs) as pool, (folder/'results.csv').open('w') as f:
        writer=csv.writer(f,lineterminator='\n')
        writer.writerow(['seed','image_sha256','mode',*keys])
        for seed,digest,rows,bins,error in pool.map(sample,[(args.stage,first+i) for i in range(n)],chunksize=10):
            if error or digest in images:
                failed[seed]=error or 'duplicate image'
                continue
            images.add(digest)
            isa.update(bins)
            for mode,counts in rows:
                totals[mode].update(counts)
                totals[mode]['passed']+=1
                writer.writerow([seed,digest,mode,*[counts[k] for k in keys]])
    required=ATOMIC|EXT|{'sc_success','sc_fail'} | {
        f'{op}/{order}' for op in ATOMIC for order in ('plain','aq','rl','aqrl')} | {
        f'czero.{op}/{cond}' for op in ('eqz','nez') for cond in ('zero','nonzero')}
    if args.stage!='5':
        required.update(MULDIV)
        required.update('trap/'+str(i) for i in (2,3,4,6,11))
        required.update(('div/overflow','rem/overflow','div/zero','rem/zero','divu/zero','remu/zero'))
    if args.stage in ('6c','6p'):
        required.update('c.jal c.jalr c.ret c.beqz c.bnez c.addi4spn c.addi16sp c.lw c.sw'.split())
    if args.stage=='6p':
        required.update(('trap/5','trap/7'))
        required.update(f'pmp_locked/{i}' for i in range(8))
    missing=sorted(required-isa.keys())
    for name,content in [('failures',failed),('totals',totals),('retired',isa),('missing',missing)]:
        (folder/(name+'.json')).write_text(json.dumps(content,sort_keys=True,indent=2)+'\n')
    print(args.stage,len(images),'matched',len(failed),'failed',list(failed.items())[:3],'missing',missing)
    raise SystemExit(int(bool(failed or missing)))


if __name__=='__main__':
    main()
