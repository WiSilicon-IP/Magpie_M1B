# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
"""Audit lint waivers and summarize SpyGlass moresimple reports, failing closed on gaps."""
from collections import Counter
from review import inventory as reviewed_warnings
from pathlib import Path
import csv
import os
import re
import sys

goals = ('lint_rtl', 'clock_reset_integrity', 'cdc_verify_struct', 'rdc_verify_struct')
if os.getenv('SG_LINT_ONLY', '0') == '1':
    goals = ('lint_rtl',)
use_waivers = os.getenv('SG_WAIVE', '1') == '1'
waived = {}
levels = ('Fatal', 'Error', 'Warning', 'Info')
root = Path(sys.argv[1])
profiles = sys.argv[2:] or ['default', 'p56', 'p78', 'safety']
lint = {}
results = []
findings = []
blocked = False
for profile in profiles:
    lint[profile] = Counter()
    for goal in goals:
        path = root / profile / (goal + '.rpt')
        text = path.read_text(errors='replace')
        counts = Counter()
        for line in text.splitlines():
            if not re.match(r'^\[[0-9A-F]+\]', line):
                continue
            tokens = line.split()
            rule = tokens[1]
            level = next(i for i, s in enumerate(tokens[2:], 2)
                         if s in levels or s in ('SynthesisWarning', 'SynthesisError'))
            severity = tokens[level].replace('Synthesis', '')
            counts[severity] += 1
            if severity == 'Info':
                continue
            file = re.sub(r'^.*/rtl/', 'rtl/', tokens[level+1])
            row = (rule, severity, file, tokens[level+2], ' '.join(tokens[level+4:]))
            findings.append((profile, goal, *row))
            if goal == 'lint_rtl':
                lint[profile][row] += 1
            if rule == 'Ac_license01':
                counts['license'] += 1
        # Match exact profile, rule, severity, file, line, message and multiplicity.
        waiver_log = path.with_suffix('.waiver.rpt').read_text(errors='replace')
        waiver_rows = [line.split() for line in waiver_log.splitlines()
                       if re.match(r'^\[[0-9A-F]+\]', line)]
        want = 43 if goal == 'lint_rtl' and profile != 'default' and use_waivers else 0
        reviewed = Counter()
        if use_waivers and goal == 'lint_rtl':
            reviewed.update((r['rule'], 'Warning', r['file'], r['line'], r['message'])
                            for r in reviewed_warnings(profile))
        observed = Counter()
        for tokens in waiver_rows:
            file = re.sub(r'^.*/rtl/', 'rtl/', tokens[3])
            msg = ' '.join(tokens[6:])
            if tokens[1:3] != ['InferLatch', 'Error']:
                observed[(tokens[1], tokens[2], file, tokens[4], msg)] += 1
                continue
            signal = re.search(r"signal '([^']+)'", msg)[1]
            waived.setdefault(profile, Counter())[(file, signal)] += 1
        if observed != reviewed or len(waiver_rows) != want + reviewed.total():
            raise ValueError(f'{path} unexpected {observed-reviewed}, missing {reviewed-observed}')
        for key, expected in [('Reported', sum(counts[k] for k in levels)),
                              ('Waived', len(waiver_rows)), ('Overlimit', 0)]:
            entry = re.search(r'Number of ' + key + r' Messages\s*:\s*(\d+)', text)
            if not entry or int(entry[1]) != expected:
                raise ValueError(f'{path} inconsistent {key} count')
        if goal == 'lint_rtl' and profile in ('p78', 'safety', 'dcls'):
            for name in ('TRIGGER_EARLY','STALL_PARALLEL'):
                if f"parameter '{name}' with value '1'" not in text:
                    raise ValueError(f'{path} missing {name}')
        results.append((profile, goal, *[counts[k] for k in levels], counts['license'], len(waiver_rows), want, observed.total()))
        blocked |= bool(counts['Warning'] or counts['Fatal'] or counts['Error'] or counts['license'])

# Cross-check exact files, rows, slices and multiplicities independently of AWL.
expected = Counter((f"rtl/rfu.v", f"\\g_latch.row[{i}].word [31:0]") for i in range(1,32))
expected.update(("rtl/p2/m1b_fetch64.v", f"{key}[{i}]{bits}") for i in range(4)
                for key,bits in (("meta","[67:36]"),("meta","[34:0]"),("data","[63:0]")))
inventory = []
for profile in profiles:
    rows = Counter()
    for (rule, severity, file, line, message), count in lint.get(profile, {}).items():
        if rule == 'InferLatch':
            signal = re.search(r"signal '([^']+)'", message)[1]
            rows[(file,signal)] += count
    target = Counter() if profile == 'default' else expected
    accepted = waived.get(profile, Counter())
    for loc in sorted(rows.keys() | target.keys() | accepted.keys()):
        inventory.append((profile,*loc,target[loc],rows[loc],accepted[loc]))
    if rows + accepted != target or (use_waivers and accepted != target):
        print('Unexpected latch inventory', profile)
        blocked = True


def write(name, header, rows):
    with (root / name).open('w', newline='') as f:
        w = csv.writer(f)
        w.writerow(header)
        w.writerows(rows)

columns = ('rule','severity','file','line','message')
write('summary.csv', ('profile','goal',*levels,'license_subset','waived','waived_latches','waived_warnings'), results)
write('latches.csv', ('profile','file','signal','expected','reported','waived'),inventory)
write('findings.csv', ('profile','goal',*columns), findings)
if {'p56','p78'} <= set(profiles):
    delta = [(direction,*row) for direction,a,b in [('added','p78','p56'),('removed','p56','p78')]
             for row in (lint[a]-lint[b]).elements()]
    write('delta.csv', ('change',*columns), delta)
    print('P56 vs P78 lint differences:',len(delta))
print((root / 'summary.csv').read_text(), end='')
sys.exit(1 if blocked else 0)
