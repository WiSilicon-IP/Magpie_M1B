#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# Copyright (c) 2026 WiSilicon. All rights reserved.
# Magpie_M1B — see LICENSE for terms.
"""Customer open-source flow check: Verilator --lint-only and --cc on the delivered tops.

Usage: python3 tools/check_verilator.py [tree] [--json out.json] [--html out.html]

Runs in an exported tree (or the repo). Each top must elaborate with no %Error under both
--lint-only and --cc (C++ generation only, no compile). Warnings are counted, not failed.
Verilator binary: $VERILATOR, else `verilator` on PATH, else ~/tools/src/verilator/bin/verilator.
Exit 1 on any error or when no Verilator is found.
"""
import argparse
import collections
import html
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

# (top, sources) — sources are filelists (-f) or files, relative to the tree root
TOPS = [
    ('cpu_m1b_top', ['-f', 'rtl/filelist.f']),
    ('cpu_m1b_axil_top', ['-f', 'rtl/filelist.f', 'rtl/axil_bridge.v', 'rtl/cpu_m1b_axil_top.v']),
    ('magpie_m1b_soc_top', ['-f', 'soc/rtl/magpie_soc.f']),
]


def find_verilator():
    for c in (os.environ.get('VERILATOR'), shutil.which('verilator'),
              str(Path.home() / 'tools/src/verilator/bin/verilator')):
        if c and Path(c).is_file() and os.access(c, os.X_OK):
            return c
    return None


def run(exe, root, top, srcs, mode, mdir):
    cmd = [exe, mode, '-Wno-fatal', '--top-module', top] + srcs
    if mode == '--cc':
        cmd += ['--Mdir', mdir]
    p = subprocess.run(cmd, cwd=str(root), stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                       universal_newlines=True)
    errors = [l for l in p.stdout.splitlines() if l.startswith('%Error')]
    warns = dict(collections.Counter(re.findall(r'%Warning-([A-Za-z0-9_]+):', p.stdout)))
    ok = p.returncode == 0 and not errors
    return dict(top=top, mode=mode.strip('-'), command=' '.join(cmd[1:]).replace(mdir, 'obj_dir'), exit=p.returncode,
                errors=errors[:10], warnings=warns, verdict='PASS' if ok else 'FAIL')


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('tree', nargs='?', default='.')
    ap.add_argument('--json'); ap.add_argument('--html')
    a = ap.parse_args()
    root = Path(a.tree).resolve()
    # a tree exported with --prefix P has its tops renamed to P<top> (EXPORT_INFO.json records P)
    prefix = ''
    info = root / 'EXPORT_INFO.json'
    if info.is_file():
        prefix = json.loads(info.read_text()).get('prefix') or ''
    tops = [((t if t.startswith(prefix) else prefix + t), s) for t, s in TOPS]
    exe = find_verilator()
    rows = []
    if not exe:
        rows.append(dict(top='-', mode='-', command='', exit=127, errors=['Verilator not found'], warnings={}, verdict='FAIL'))
        version = 'not found'
    else:
        version = subprocess.run([exe, '--version'], stdout=subprocess.PIPE, universal_newlines=True).stdout.strip()
        with tempfile.TemporaryDirectory() as tmp:
            for top, srcs in tops:
                missing = [s for s in srcs if not s.startswith('-') and not (root / s).is_file()]
                if missing:
                    rows.append(dict(top=top, mode='-', command='', exit=2, errors=['missing ' + ', '.join(missing)], warnings={}, verdict='FAIL'))
                    continue
                for mode in ('--lint-only', '--cc'):
                    rows.append(run(exe, root, top, srcs, mode, os.path.join(tmp, top)))
    fail = sum(r['verdict'] == 'FAIL' for r in rows)
    for r in rows:
        print('{verdict} {top} {mode}: exit {exit}, warnings {warnings}'.format(**r) + ('; ' + r['errors'][0] if r['errors'] else ''))
    print('Verilator ({}): {} checks, {} failures'.format(version, len(rows), fail))
    if a.json:
        Path(a.json).write_text(json.dumps(dict(version=version, results=rows), indent=2) + '\n')
    if a.html:
        trs = ''.join('<tr><td>%s</td><td>%s</td><td>%s</td><td>%s</td><td><code>%s</code></td></tr>' % (
            html.escape(r['top']), html.escape(r['mode']), html.escape(r['verdict']),
            html.escape(', '.join('%s %d' % kv for kv in sorted(r['warnings'].items())) or '0'),
            html.escape('; '.join(r['errors']) or r['command'])) for r in rows)
        Path(a.html).parent.mkdir(parents=True, exist_ok=True)
        Path(a.html).write_text('<!doctype html><html lang="en"><meta charset="utf-8"><title>Verilator check</title>'
            '<style>body{font:14px/1.6 system-ui,sans-serif;max-width:1100px;margin:auto;padding:24px}table{border-collapse:collapse;width:100%%}'
            'th,td{border-bottom:1px solid #d6dbe0;padding:6px;text-align:left;vertical-align:top}th{background:#f5f7f8}</style>'
            '<h1>Verilator open-source flow check</h1><p>%s · %d checks · %d failures</p><table><tr><th>Top</th><th>Mode</th>'
            '<th>Verdict</th><th>Warnings</th><th>Errors / command</th></tr>%s</table></html>\n' % (html.escape(version), len(rows), fail, trs))
    return 1 if fail else 0


if __name__ == '__main__':
    sys.exit(main())
