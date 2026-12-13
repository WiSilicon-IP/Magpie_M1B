#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
"""Add a separate DV4 timing sample if all four data requests won grants."""
import argparse
import json
import re
import shutil
from generate import WORK
from simulate import execute


def supplement(w):
    log = (w / 'wait/sim.log').read_text()
    if not re.search(r'^STRESS 0 ', log, re.M):
        return
    meta = json.loads((w / 'elf.json').read_text())
    s = meta['symbols']
    case = w / 'extra'
    case.mkdir()
    shutil.copy(w / 'wait/firmware.hex', case)
    flags = [f'+{k}={s[k]:x}' for k in ('irq_timer', 'irq_soft', 'irq_external',
                                        'irq_priority', 'debug_pair')]
    execute(case, [WORK / 'events2/simv_directed', f'+SEED={meta["seed"] ^ 0x55555555}',
                   f'+TOHOST={s["tohost"]:x}', f'+STOP_PC={s["write_tohost"]+4:x}',
                   '+DGNT_DENY=95', '+ILAT_MAX=24', '+DLAT_MAX=64',
                   '+WATCHDOG=200000', *flags], 'sim.log')
    print('Supplemented', w.name)


if __name__ == '__main__':
    p = argparse.ArgumentParser()
    p.add_argument('first', type=int)
    p.add_argument('count', type=int)
    p.add_argument('--output', default='traces')
    args = p.parse_args()
    for seed in range(args.first, args.first+args.count):
        supplement(WORK / args.output / str(seed))
