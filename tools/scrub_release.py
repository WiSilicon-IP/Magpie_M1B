#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# Copyright (c) 2026 WiSilicon. All rights reserved.
# Magpie_M1A — see LICENSE for terms.
"""Audit a release tree or the files selected from a Git revision."""
import argparse
import collections
import fnmatch
import html
import json
import os
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

def git(*args):
    return subprocess.check_output(['git', '-C', str(ROOT)] + list(args))

def glob_regex(pattern):
    out, i = '', 0
    while i < len(pattern):
        c = pattern[i]
        if c == '*':
            if i + 1 < len(pattern) and pattern[i + 1] == '*':
                i += 2
                if i < len(pattern) and pattern[i] == '/':
                    out += '(?:.*/)?'; i += 1
                else: out += '.*'
                continue
            out += '[^/]*'
        elif c == '?': out += '[^/]'
        else: out += re.escape(c)
        i += 1
    return re.compile('^' + out + '$')

def selection(paths, manifest):
    inc = [glob_regex(x) for x in manifest['include']]
    exc = [(x, glob_regex(x)) for x in manifest['exclude']]
    counts = collections.Counter({x: 0 for x in manifest['exclude']})
    selected = []
    for p in sorted(paths):
        if not any(r.match(p) for r in inc): continue
        matched = [x for x, r in exc if r.match(p)]
        for x in matched: counts[x] += 1
        if not matched: selected.append(p)
    return selected, dict(counts)

def load_manifest():
    return json.loads((ROOT / 'release/manifest.json').read_text(encoding='utf-8'))

def files_at_rev(rev):
    return git('ls-tree', '-r', '-z', '--name-only', '--full-tree', rev).decode('utf-8').split('\0')[:-1]

def rev_data(rev, path):
    return git('show', rev + ':' + path)

# Split search literals so the checker itself does not introduce legacy-check hits.
PROPRIETARY = re.compile('|'.join([r'a9'+'soc', r'Design'+'Ware', r'DW_'+'apb', r'Synopsys\s*[,]?\s*Inc\b', r'Contains\s+Synopsys\s+proprietary\s+information', r'ARM\s+Limited', r'Prime'+'Cell', r'AMBA\s+Designer', r'NIC[-_]?400', r'Only'+'One', r'mcan2', r'GIS'+'Chip', r'\bgis_', r'Cadence\s+Design\s+Systems', r'Proprietary\s+and\s+Confidential', r'\bCONFIDENTIAL\b', r'\b(?:Calibre|StarRC)\b[^\n]{0,100}\b(?:rule[-_ ]?deck|rules?\s+file|\.rule|\.svrf)\b']), re.I)
# site / PDK paths, plus the internal worktree layout ($HOME/project/SOC/..., Magpie_M1A_wt)
PDK = re.compile(r'/mnt/[^/\s]+/|/home/(?:edauser|EDA)(?:/|\b)|~/PDK(?:/|\b)|\b[ID]:\\|(?:\$HOME|\$\{HOME\}|~)/project/SOC\b|\bMagpie_M1A_wt\b', re.I)
# Foundry / library / macro names are FAIL (Hans 2026-11-26: names become variables; real names only in
# flow/asic/tech/*.cfg, which is never exported). Superset of tools/check_datasheet.py FOUNDRY.
FOUNDRY = re.compile(r'TSMC|\b(?:tcbn|tsn|tphn|temn)\d\w*|\bTS[13]N\w*', re.I)
WISILICON_SPDX = 'LicenseRef-WiSilicon-Proprietary'
# Standard-cell names (library naming: <function><drive>[BWP...]) are FAIL in shipped files; scripts use the
# flow/asic/tech/process.cfg variables (STDCELL_DRIVE_CELL, STDCELL_NAND2_CELL, ...) and docs use generic wording.
CELLNAME = re.compile(r'\b[A-Z][A-Z0-9]*BWP\w*|\bBWP\d+P\d+\w*|\b(?!N?AND\d\b)[A-Z][A-Z0-9]{2,}D(?:1|2|3|4|6|8|12|16|20|24|32|64)\b')   # <cell><drive>[BWP..], NAND2/AND2 words excluded
GITROOT = re.compile(r'rev-parse\s+--show-toplevel')   # shipped scripts must find the package root script-relatively (non-git export)
REF_TB = re.compile('MAGPIE_' + 'REF_TB')   # internal reference-IP checkout variable (split so this file does not match itself)
CONTACT = re.compile(r'\b[\w.+-]+@[\w.-]+\.[A-Za-z]{2,}\b|\b\d{2,5}@[\w.-]+\b|\beda\.ic\b|\b(?:user(?:name)?|login)\s*[:=]\s*[\w.-]+', re.I)
SPDX = re.compile(r'SPDX-License-Identifier\s*:\s*([^\s*\\]+)', re.I)   # stop at "\n" inside generator string literals
SOURCE = {'.v', '.sv', '.svh', '.c', '.h', '.s', '.py', '.sh', '.tcl'}
IMAGE = {'.png', '.jpg', '.jpeg', '.gif', '.webp', '.bmp', '.ico', '.tif', '.tiff'}
CSS = ':root{--bg:#fff;--fg:#1b2026;--muted:#5b6672;--line:#d6dbe0;--panel:#f5f7f8;--accent:#0f6e6a;--warn:#a45a00;--bad:#b0322b}body{background:var(--bg);color:var(--fg);font:14px/1.6 system-ui,sans-serif}main{max-width:1200px;margin:auto;padding:28px 16px}h1,h2{border-bottom:1px solid var(--line)}h1{border-color:var(--accent)}table{border-collapse:collapse;width:100%}th,td{border-bottom:1px solid var(--line);padding:6px;text-align:left;vertical-align:top}th{background:var(--panel)}.FAIL{color:var(--bad)}.WARN{color:var(--warn)}code{overflow-wrap:anywhere}'

def load_third_party():
    p = ROOT / 'release/third_party.json'
    return {f['path']: f for f in json.loads(p.read_text(encoding='utf-8'))['files']} if p.exists() else {}

def audit(entries, manifest, allow, third_party=None):
    third_party = load_third_party() if third_party is None else third_party
    findings = []
    def add(sev, rule, path, line, detail):
        if any(a['path'] == path and a['rule'] == rule for a in allow): return
        findings.append(dict(severity=sev, rule=rule, path=path, line=line, detail=detail))
    if 'LICENSE' not in entries: add('FAIL', 'missing-license', 'LICENSE', 0, 'Top-level license missing')
    elif b'WiSilicon' not in entries['LICENSE'] or b'Apache License' in entries['LICENSE']:
        add('FAIL', 'license-text', 'LICENSE', 0, 'LICENSE must be the WiSilicon proprietary licence')
    for tp, info in sorted(third_party.items()):
        if tp in entries:
            if info['license_text'] not in entries: add('FAIL', 'third-party', info['license_text'], 0, 'licence text for ' + tp + ' missing')
            if 'THIRD_PARTY_NOTICES.html' not in entries or tp.encode() not in entries['THIRD_PARTY_NOTICES.html']:
                add('FAIL', 'third-party', 'THIRD_PARTY_NOTICES.html', 0, tp + ' not listed')
    for path, data in sorted(entries.items()):
        parts = path.lower().split('/')
        ext = Path(path).suffix.lower()
        for match in PROPRIETARY.finditer(path): add('FAIL', 'proprietary', path, 0, 'Forbidden name in path: ' + match.group(0))
        if any(x in ('testbench', 'ref_ip', 'xref') for x in parts) or 'flow/jobs' in path.lower(): add('FAIL', 'forbidden-path', path, 0, 'Internal path')
        # internal reference-IP cross-check variants: any *_ref directory, and the env var that points at the reference IP
        if any(x.endswith('_ref') for x in parts[:-1]): add('FAIL', 'forbidden-path', path, 0, 'Internal *_ref variant (reference-IP cross-check)')
        if path.startswith(('dv/common/pydv/vendor/', 'dv/common/pydv/out/')) or '/vendor/' in '/' + path.lower(): add('FAIL', 'forbidden-path', path, 0, 'Vendor model copy or simulation output (dv/common/pydv/vendor, dv/common/pydv/out, any vendor/ dir)')
        if ext in {x.lower() for x in manifest['forbidden_file_types']}: add('FAIL', 'forbidden-type', path, 0, 'Forbidden file extension ' + ext)
        if len(data) > 2 * 1024 * 1024: add('FAIL', 'size', path, 0, 'File exceeds 2 MiB')
        binary = b'\0' in data or bool(data and sum(b < 9 or 13 < b < 32 for b in data[:8192]) / min(len(data), 8192) > .05)
        if binary:
            signatures = (b'\x89PNG\r\n\x1a\n', b'\xff\xd8\xff', b'GIF87a', b'GIF89a', b'BM', b'II*\x00', b'MM\x00*', b'\x00\x00\x01\x00')
            image = ext in IMAGE and (data.startswith(signatures) or (ext == '.webp' and data[:4] == b'RIFF' and data[8:12] == b'WEBP'))
            if not image: add('FAIL', 'binary', path, 0, 'Non-image binary file')
            continue
        text = data.decode('utf-8', errors='replace')
        spdx = SPDX.findall('\n'.join(text.splitlines()[:30]))
        if ext in SOURCE and not spdx: add('WARN', 'missing-spdx', path, 1, 'Source lacks SPDX header')
        # Only files registered in release/third_party.json may carry an open-source SPDX id (and it
        # must match the registry); every other file must be WiSilicon proprietary.
        want = third_party[path]['spdx'] if path in third_party else WISILICON_SPDX
        for ident in spdx:
            ident = ident.strip('"\')(,;')
            if ident != want:
                add('FAIL', 'spdx-id', path, next((n for n, l in enumerate(text.splitlines(), 1) if SPDX.search(l)), 1),
                    'SPDX identifier %s, expected %s%s' % (ident, want, '' if path in third_party else ' (not in release/third_party.json)'))
        for n, line in enumerate(text.splitlines(), 1):
            for rule, regex, severity in [('proprietary', PROPRIETARY, 'FAIL'), ('ref-tb', REF_TB, 'FAIL'), ('git-root', GITROOT, 'FAIL'), ('cell-name', CELLNAME, 'FAIL'), ('pdk-path', PDK, 'FAIL'), ('foundry-name', FOUNDRY, 'FAIL'), ('contact', CONTACT, 'WARN')]:
                for match in regex.finditer(line): add(severity, rule, path, n, match.group(0))
            if ext in ('.v', '.sv', '.lib') and re.search(r'\b(?:module|cell)\s*\(?\s*(?:TS[13]N|tcbn)\w*', line, re.I): add('FAIL', 'foundry-model', path, n, 'Foundry cell model declaration')
    return findings

def report_html(findings, title):
    rows = ''.join('<tr><td class="{0}">{0}</td><td>{1}</td><td><code>{2}:{3}</code></td><td>{4}</td></tr>'.format(html.escape(f['severity']), html.escape(f['rule']), html.escape(f['path']), f['line'], html.escape(f['detail'])) for f in findings)
    return '<!doctype html><html lang="en"><meta charset="utf-8"><title>'+html.escape(title)+'</title><style>'+CSS+'</style><main><h1>'+html.escape(title)+'</h1><p>FAIL: '+str(sum(x['severity']=='FAIL' for x in findings))+'; WARN: '+str(sum(x['severity']=='WARN' for x in findings))+'</p><table><tr><th>Severity</th><th>Rule</th><th>File:line</th><th>Finding</th></tr>'+rows+'</table></main></html>\n'

def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('tree', nargs='?'); ap.add_argument('--git-rev'); ap.add_argument('--manifest', action='store_true'); ap.add_argument('--html'); ap.add_argument('--json')
    a = ap.parse_args()
    if bool(a.tree) == bool(a.git_rev) or (a.git_rev and not a.manifest): ap.error('provide a tree or --git-rev REV --manifest')
    manifest = load_manifest()
    allow_path = ROOT / 'release/scrub_allow.json'
    allow = json.loads(allow_path.read_text()) if allow_path.exists() else []
    if a.git_rev:
        paths, _ = selection(files_at_rev(a.git_rev), manifest)
        entries = {p: rev_data(a.git_rev, p) for p in paths}
    else:
        root = Path(a.tree)
        if not root.is_dir(): ap.error('tree must be an existing directory')
        entries = {}
        for p in sorted(root.rglob('*')):
            if p.is_symlink(): entries[p.relative_to(root).as_posix()] = b'\x00symlink'
            elif p.is_file() and '.git' not in p.relative_to(root).parts: entries[p.relative_to(root).as_posix()] = p.read_bytes()
    findings = audit(entries, manifest, allow)
    summary = {'files': len(entries), 'fail': sum(f['severity'] == 'FAIL' for f in findings), 'warn': sum(f['severity'] == 'WARN' for f in findings), 'findings': findings}
    if a.html: Path(a.html).write_text(report_html(findings, 'Release scrub report'), encoding='utf-8')
    if a.json: Path(a.json).write_text(json.dumps(summary, indent=2, ensure_ascii=False)+'\n', encoding='utf-8')
    print('Scrub: {files} files, {fail} FAIL, {warn} WARN'.format(**summary))
    for f in findings: print('{severity} {rule} {path}:{line}: {detail}'.format(**f))
    return int(summary['fail'] > 0)
if __name__ == '__main__': sys.exit(main())
