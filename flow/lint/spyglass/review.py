# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
"""Generate profile-specific SpyGlass waivers from the reviewed inventory."""
import csv
from pathlib import Path
import re
import sys


def inventory(profile):
    with Path(__file__).with_name('reviewed.csv').open() as src:
        for row in csv.DictReader(src):
            if profile in row['profiles'].split():
                yield row


if __name__ == '__main__':
    for row in inventory(sys.argv[1]):
        unit = Path(row['file']).stem
        msg = re.escape(row['message']).replace(r'\ ', ' ')
        print(f"waive -du {{{unit}}} -rules {{{row['rule']}}} "
              f"-msg {{^{msg}$}} -regexp -comment {{{row['reason']}}}")
