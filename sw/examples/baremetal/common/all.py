#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# Copyright (c) 2026 WiSilicon. All rights reserved.
# Magpie_M1B — see LICENSE for terms.
import pathlib, subprocess, sys, time
root = pathlib.Path(__file__).resolve().parents[1]
results = []
for makefile in sorted(root.glob('*/*/Makefile')):
    start = time.monotonic()
    proc = subprocess.run(['make','--no-print-directory','-s','-C',str(makefile.parent)], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    elapsed = time.monotonic()-start
    name = str(makefile.parent.relative_to(root))
    lines = proc.stdout.strip().splitlines()
    status = 'FAIL' if proc.returncode else ('SKIP' if any('SKIPPED (not configured)' in s for s in lines) else 'PASS')
    results.append((name,status,elapsed))
    print(next((s for s in reversed(lines) if s.startswith('TEST ')), 'TEST %s FAILED (no result)' % name), flush=True)
print('\n%-28s %-6s %s' % ('TEST','RESULT','SECONDS'))
for name,status,elapsed in results: print('%-28s %-6s %.2f' % (name,status,elapsed))
sys.exit(any(s == 'FAIL' for _,s,_ in results))
