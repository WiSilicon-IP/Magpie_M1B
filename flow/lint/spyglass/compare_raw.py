# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
"""Cross-check unwaived lint findings against the reviewed inventory."""
import csv
from collections import Counter
from pathlib import Path
import sys

from review import inventory


def read(directory, filename):
    with (Path(directory) / filename).open() as src:
        return list(csv.DictReader(src))


def signature(row):
    return tuple(row[k] for k in ('rule', 'file', 'line', 'message'))


def lint_summary(directory):
    return {r['profile']: r for r in read(directory, 'summary.csv') if r['goal'] == 'lint_rtl'}


raw, audited = sys.argv[1:]
unfiltered = lint_summary(raw)
checked = lint_summary(audited)
if unfiltered.keys() != checked.keys() or not checked:
    sys.exit('Profile mismatch or empty lint summary')
findings = read(raw, 'findings.csv')
for profile, result in checked.items():
    original = unfiltered[profile]
    warnings = Counter(signature(r) for r in findings if r['profile'] == profile
                       and r['goal'] == 'lint_rtl' and r['severity'] == 'Warning')
    expected = Counter(map(signature, inventory(profile)))
    if (warnings != expected or int(original['waived']) or int(original['Fatal'])
            or original['Error'] != result['waived_latches']
            or int(original['Warning']) != warnings.total()
            or int(result['waived_warnings']) != warnings.total()
            or any(int(result[k]) for k in ('Warning', 'Error', 'Fatal'))):
        sys.exit(f'{profile} mismatch, extra {warnings-expected}, missing {expected-warnings}')
    print(f'{profile} PASS, {warnings.total()} warnings matched')
