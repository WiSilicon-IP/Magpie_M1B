#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
"""Compare each M1B commit stream against Spike through the first tohost store."""
import argparse
from collections import Counter
import csv
import hashlib
import json
from pathlib import Path
import re

from generate import WORK

CAUSE = dict(trap_instruction_access_fault=1, trap_load_access_fault=5,
             trap_store_access_fault=7, trap_machine_ecall=11, trap_breakpoint=3, trap_illegal_instruction=2,
             trap_load_address_misaligned=4, trap_store_address_misaligned=6)
MODES = ('single', 'dual', 'wait')
PROBES = ('alu', 'waw', 'raw', 'store', 'load', 'mul', 'x_taken', 'x_fall',
          'y_taken', 'y_fall', 'boundary')


def check(condition, reason):
    if not condition:
        raise ValueError(reason)


def reference(w, symbols):
    rows, stores, traps, prior = [], [], [], {}
    lines = (w / 'spike.log').read_text().splitlines()
    for i, line in enumerate(lines):
        exc = re.search(r'exception (\w+), epc 0x(\w+)', line)
        if exc:
            tval = re.search(r'tval 0x(\w+)', lines[i+1])
            traps.append((int(exc[2], 16), CAUSE[exc[1]], int(tval[1], 16) if tval else 0))
            continue
        m = re.search(r': 3 0x(\w+) \(0x(\w+)\)(.*)', line)
        if not m:
            continue
        pc, ins, tail = int(m[1], 16), int(m[2], 16), m[3]
        wr = re.search(r' x\s*(\d+)\s+0x(\w+)', tail)
        rd = int(wr[1]) if wr else 0
        if ins == 0x34302373 and traps:
            prior[len(rows)] = len(traps)-1
        rows.append((pc, ins, rd, int(wr[2], 16) if rd else 0))
        store = re.search(r'mem 0x(\w+) 0x(\w+)', tail)
        if store:
            addr, data = int(store[1], 16), int(store[2], 16)
            size = 4 if ins & 3 != 3 else 1 << ((ins >> 12) & 7)
            stores.append((addr, data, size))
            if addr == symbols['tohost'] and data:
                check(data == 1 and size == 4 and pc == symbols['write_tohost'] + 4,
                      'unexpected Spike exit')
                # The exit store can retire together with the back edge of
                # the HTIF loop. Read the next Spike commit, if present.
                extra = None
                for following in lines[i+1:]:
                    if "exception " in following:
                        break
                    nxt = re.search(r': 3 0x(\w+) \(0x(\w+)\)(.*)', following)
                    if nxt:
                        if not nxt[3].strip() and int(nxt[1], 16) == pc+4 and int(nxt[2], 16) == 0xbfe5:
                            extra = (pc+4, 0xbfe5, 0, 0)
                        break
                return rows, stores, traps, prior, extra
    raise ValueError('Spike did not complete')


def events(log, tag, fields):
    for line in log.splitlines():
        if line.startswith(tag + ' '):
            tokens = line.split()[1:]
            check(len(tokens) == len(fields), line)
            yield tuple(int(v, base) for v, base in zip(tokens, fields))


def event_reference(ref, symbols, log, width):
    """Overlay four prescribed asynchronous MRET events on the Spike trace."""
    rows, stores, sync, prior, extra = ref
    plan = [('irq_timer',7), ('irq_soft',3), ('irq_external',11), ('irq_priority',11)]
    irq = [(symbols[name], 0x80000000 | cause) for name, cause in plan]
    check(list(events(log, 'IRQ', [16,16])) == irq, 'interrupt plan')
    check([(pc,cause) for pc,cause,_ in sync] ==
          [(symbols['pmp_load'],5), (symbols['pmp_store'],7), (symbols['pmp_exec'],1),
           (symbols['bad_load'],4), (symbols['bad_store'],6), (symbols['bad_op'],2),
           (symbols['bad_op']+4,11), (symbols['bad_op']+8,3)], 'synchronous trap plan')
    dpc = symbols['debug_pair'] + 4*width
    check(list(events(log, 'HALT', [16,10])) == [(dpc,3), (dpc+4,4)], 'halt / step DPC')
    expanded = []
    for row in rows:
        if row[0] in dict(irq):
            expanded.append((symbols['irq_vector'], 0x30200073, 0, 0))
        expanded.append(row)
    check(len(expanded) == len(rows)+4 and not prior, 'unexpected IRQ program')
    return expanded, stores, [(pc,cause,0) for pc,cause in irq] + sync, {}, extra


def stress_stats(log, mode, symbols, rows, issues, pairs):
    names = 'denials hazard_cycles redirects inflight_redirects d_delay i_delay squashes load_replays'
    sample, = events(log, 'STRESS', [10]*8)
    counts = Counter(dict(zip(names.split(),sample)))
    check(counts['redirects'] > 0, 'no redirect')
    if mode in ('wait', 'extra'):
        check(counts['inflight_redirects'] > 0, 'no redirect with pending fetch')
        if mode == 'extra' or 'dv_dep' in symbols:
            check(counts['denials'] > 0, 'missing pressure')
    if 'dv_dep' in symbols:
        pcs = {r[0] for r in rows}
        for name in ('dv_dep','dv_bypass','dv_lbranch','dv_blocked','dv_squash','dv_resume'):
            check(symbols[name] in pcs, f'missing {name}')
        check(counts['hazard_cycles'] > 0, 'no load hazard')
        if mode == 'wait':
            check(counts['d_delay'] >= 32 and counts['i_delay'] >= 12, 'missing long delay')
        if mode != 'single':
            pc = symbols['dv_squash']
            check(issues[pc] and not pairs[pc] and pc+4 not in pcs and counts['squashes'],
                  'missing branch squash')
    else:
        counts.update(interrupts=4, debug_steps=1, pmp_faults=3, sync_exceptions=8)
        if mode != 'single':
            check(pairs[symbols['debug_pair']] and not pairs[symbols['debug_pair']+8],
                  'step failed to serialize')
            check(all(issues[symbols[k]] and not pairs[symbols[k]]
                      for k in ('pmp_load','pmp_store')), 'exception pair cancellation')
            check(not issues[symbols['pmp_before']], 'PMP allowed younger instruction')
    return counts


def audit(w, mode, symbols, ref):
    d = w / mode
    log = (d / 'sim.log').read_text()
    width = 1 if mode == 'single' else 2
    if 'irq_vector' in symbols:
        ref = event_reference(ref, symbols, log, width)
    rows, stores, traps, prior, extra = ref
    raw_bytes = (w / 'fw.bin').read_bytes()
    memory = b''.join(int(word, 16).to_bytes(4, 'little')
                      for word in (d / 'firmware.hex').read_text().split())
    check(memory == raw_bytes + bytes(-len(raw_bytes) % 4), 'wrong memory image')
    check('TOHOST PASS' in log and f'M1B_CORE ISSUE_WIDTH={width}' in log, 'incomplete simulation')
    pair_events = list(events(log, 'PAIR', [10, 16, 16]))
    exit_pair = bool(pair_events and pair_events[-1][0] == len(rows)-1)
    if exit_pair:
        check(extra is not None, 'missing Spike exit-loop instruction')
        rows = rows + [extra]
    actual_stores = []
    for a, v, be in events(log, 'STORE', [16]*3):
        size = be.bit_count()
        off = (be & -be).bit_length()-1
        check(0 < size <= 4 and be == ((1 << size)-1) << off and off+size <= 4, 'byte enables')
        actual_stores.append(((a & ~3)+off, (v >> (8*off)) & ((1 << (8*size))-1), size))
    check(len(stores) == len(actual_stores), 'store count')
    for i, (a, b) in enumerate(zip(actual_stores, stores)):
        check(a == b, f'store {i}: {a} != {b}')
    actual_traps = list(events(log, 'TRAP', [16]*3))
    check(len(traps) == len(actual_traps), 'trap count')
    image = raw_bytes
    exceptions = {}
    for i, (a, b) in enumerate(zip(actual_traps, traps)):
        if a == b:
            continue
        pc, cause, bits = b
        # Only illegal compressed instructions whose exact encoding is in the ELF.
        raw = int.from_bytes(image[pc-4096:pc-4094], 'little')
        check(a == (pc, 2, 0) and cause == 2 and bits == raw and 0 < bits < 65536
              and bits & 3 != 3, f'trap {i}: {a} != {b}')
        exceptions[i] = (pc, bits)
    clocks = dict(events(log, 'CYCLE', [10, 10]))
    stats = Counter(exit_pairs=int(exit_pair), commits=len(rows), stores=len(stores), traps=len(traps),
                    compressed_mtval=len(exceptions), cycle_reads=len(clocks))
    with (d / 'dut_commit.trace').open() as stream:
        reader = csv.reader(stream)
        check(next(reader) == ['idx','pc','instr','rd','wdata'], 'invalid header')
        for index, gold in enumerate(rows):
            idx, pc, ins, rd, data = next(reader)
            rd = int(rd)
            got = (int(pc, 16), int(ins, 16), rd, int(data, 16) if rd else 0)
            check(int(idx) == index and got[:3] == gold[:3], f'commit {index}: {got} != {gold}')
            if gold[1] == 0xc0002373:
                check(got[3] == clocks.pop(index)-1, f'rdcycle {index} vs elapsed clocks')
            elif got[3] != gold[3]:
                t = prior.get(index)
                check(t in exceptions and got[3] == 0 and gold[3] == exceptions[t][1],
                      f'writeback {index}: {got} != {gold}')
                stats['mtval_reads'] += 1
        check(next(reader, None) is None and not clocks, 'extra commits or clock samples')
    issues = Counter(pc for pc, in events(log, 'ISSUE', [16]))
    raw = Counter(pc for pc, in events(log, 'RAW', [16]))
    pairs = Counter()
    last = -2
    for idx, pc, pc1 in pair_events:
        first, second = rows[idx:idx+2]
        check(width == 2 and idx > last+1 and pc == first[0] and pc1 == second[0]
              and pc1 == pc + (4 if first[1]&3 == 3 else 2), f'bad pair {idx}')
        last = idx
        pairs[pc] += 1
        stats['pairs'] += 1
        stats['waw_pairs'] += int(first[2] != 0 and first[2] == second[2])
        stats['compressed_pairs'] += int(first[1]&3 != 3 or second[1]&3 != 3)
    check(not (pairs - issues), 'retired more pairs than issued')
    stats['issued'] = issues.total()
    stats['raw_candidates'] = raw.total()
    if width == 2 and 'dv_raw' in symbols:
        pcs = {r[0] for r in rows}
        for name in PROBES:
            pc = symbols['dv_'+name]
            hit = pc in pcs
            if name == "waw":
                hit &= any(p == pc and rows[idx][2] == rows[idx+1][2] != 0
                           for idx, p, _ in pair_events)
            if name == 'boundary':
                hit &= pc+6 in pcs and (pc+6) % 8 == 6
            elif name == 'raw':
                hit &= pc+4 in pcs and not pairs[pc] and bool(raw[pc])
            elif name == 'x_taken':
                hit &= pc+4 not in pcs and bool(issues[pc]) and not pairs[pc]
            else:
                hit &= bool(pairs[pc])
            stats['probe_'+name] = int(hit)
    if 'irq_vector' in symbols or 'dv_dep' in symbols:
        stats.update(stress_stats(log, mode, symbols, rows, issues, pairs))
    return stats, exceptions


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('first', type=int)
    parser.add_argument('count', type=int)
    parser.add_argument('--output', default='traces')
    parser.add_argument('--probes', action='store_true')
    parser.add_argument('--profile', choices=['normal','stress','events'], default='normal')
    args = parser.parse_args()
    if args.profile == 'stress':
        args.probes = True
    if args.count < 1:
        parser.error("count must be positive")
    root = WORK / args.output
    totals = {mode: Counter() for mode in MODES}
    errors, results, deviations, hashes = [], [], [], set()
    for seed in range(args.first, args.first+args.count):
        w = root / str(seed)
        try:
            info = json.loads((w / 'elf.json').read_text())
            elf = WORK / 'runs' / f'seed_{seed}' / 'firmware.elf'
            digest = hashlib.sha256(elf.read_bytes()).hexdigest()
            check(info['seed'] == seed and digest == info['sha256'] and digest not in hashes,
                  'wrong seed or duplicate ELF')
            payload = hashlib.sha256((w / 'fw.bin').read_bytes()).hexdigest()
            check(payload not in hashes, 'duplicate executable image')
            hashes.update((digest, payload))
            symbols = info['symbols']
            check(('dv_raw' in symbols) == args.probes, 'wrong test family')
            check(('irq_vector' in symbols) == (args.profile == 'events') and
                  ('dv_dep' in symbols) == (args.profile == 'stress'), 'wrong profile')
            ref = reference(w, symbols)
        except Exception as e:
            errors.append((seed, 'reference', repr(e)))
            continue
        modes = MODES
        if args.profile == 'events' and (w / 'extra').is_dir():
            modes += ('extra',)
            totals.setdefault('extra', Counter())
        for mode in modes:
            try:
                counts, notes = audit(w, mode, symbols, ref)
                if mode == 'wait' and args.profile == 'events' and not counts['denials']:
                    check('extra' in modes, 'no grant denial, run supplement.py')
                totals[mode].update(counts)
                totals[mode]['passed'] += 1
                results.append(dict(seed=seed, mode=mode, sha256=digest, image_sha256=payload, **counts))
                deviations.extend((seed, mode, i, hex(pc), hex(bits)) for i,(pc,bits) in notes.items())
            except Exception as e:
                errors.append((seed, mode, repr(e)))
    for mode in ('dual', 'wait'):
        for label in (PROBES if args.probes else ['pairs']):
            key = 'probe_'+label if args.probes else label
            if totals[mode][key] < (args.count if args.probes else 1):
                errors.append(('coverage',mode,key))
    out = root / f'audit_{args.first}_{args.count}'
    out.mkdir(exist_ok=True)
    (out / 'failures.json').write_text(json.dumps(errors, indent=2))
    (out / 'coverage.json').write_text(json.dumps(totals, indent=2))
    with (out / 'mtval.csv').open('w') as f:
        csv.writer(f).writerows([('seed','mode','trap','pc','spike_encoding'), *deviations])
    with (out / 'seeds.csv').open('w') as f:
        fields = ['seed','mode','sha256','image_sha256'] + sorted(set().union(*totals.values())-{'passed'})
        writer = csv.DictWriter(f, fields, restval=0)
        writer.writeheader()
        writer.writerows(results)
    print(out, len(errors), 'errors', errors[:3])
    print(json.dumps(totals, indent=2))
    raise SystemExit(int(bool(errors)))


if __name__ == '__main__':
    main()
