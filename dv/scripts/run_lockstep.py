#!/usr/bin/env python3.12
"""m1b lockstep regression: the M1A random + directed Spike lockstep set on the m1b core.

Reuses dv/cpu/regress/run_regression.py lockstep() (same generator, Spike, comparison) with REGRESS_WORK
pointing at a work dir that holds the m1b simv (build_lockstep.sh). Writes <work>/results.json in the
leanflow test_results format.
  run_lockstep.py <work> [--seeds N] [--jobs J]
"""
import argparse
import json
import os
import sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]   # repo root (works in any worktree)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('work')
    ap.add_argument('--seeds', type=int, default=20)
    ap.add_argument('--jobs', type=int, default=4)
    ap.add_argument('--arch', action='store_true', help='also run the 74 riscv-arch-test RV32IMC signature tests')
    a = ap.parse_args()
    work = Path(a.work).resolve()
    os.environ['REGRESS_WORK'] = str(work)
    os.environ.setdefault('REGRESS_REPORT', str(work / 'report'))
    sys.path.insert(0, str(ROOT / 'dv/cpu/regress'))
    import run_regression as rr  # noqa: E402
    jobs = [(f'random_{s}', dict(seed=s)) for s in range(20260607, 20260607 + a.seeds)]
    jobs += [(n, dict(source=ROOT / 'dv/cpu/tests' / f'{n}.S'))
             for n in ('smoke_directed', 'load_bypass_directed', 'fence_directed', 'wfi_directed', 'smc_directed')]
    with ThreadPoolExecutor(a.jobs) as ex:
        rows = list(ex.map(lambda j: rr.lockstep(j[0], **j[1]), jobs))
    tests = [{'test': r['test'], 'status': r['status'], 'rc': 0 if r['status'] == 'PASS' else 1,
              'retired': r.get('retired'), 'divergences': r.get('divergences'),
              'detail': str(r.get('detail', ''))[:300],
              'log': str(Path('lockstep') / r['test'] / 'sim.log')} for r in rows]
    if a.arch:
        for r in rr.arch():
            tests.append({'test': 'arch/' + r['test'], 'status': r['status'], 'rc': 0 if r['status'] == 'PASS' else 1,
                          'detail': str(r.get('detail', ''))[:300], 'log': 'arch/' + r['test']})
    passed = sum(t['status'] == 'PASS' for t in tests)
    (work / 'results.json').write_text(json.dumps({'passed': passed, 'total': len(tests), 'tests': tests}, indent=1) + '\n')
    for t in tests:
        if t['status'] != 'PASS':
            print('FAIL', t['test'], t['detail'][:160])
    print(f'm1b lockstep: {passed}/{len(tests)} PASS, retired {sum(t.get("retired") or 0 for t in tests)}')
    return 0 if passed == len(tests) else 1


if __name__ == '__main__':
    raise SystemExit(main())
