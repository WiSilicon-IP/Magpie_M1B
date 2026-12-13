#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
"""Generate seeded, directed IRQ, PMP and debug programs."""
from concurrent.futures import ThreadPoolExecutor
from random import Random
import argparse
from generate import ROOT, WORK, build_firmware


def prepare(seed):
    rng = Random(seed)
    d = WORK / 'runs' / f'seed_{seed}'
    d.mkdir(parents=True)
    src = (ROOT / 'events.S').read_text().replace('SEED_VALUE', str(seed))
    for label in 'ABCD':
        body = []
        for _ in range(rng.randint(4, 24)):
            op = rng.choice('xor or and add sub slt sltu sra sll srl mul'.split())
            dest = rng.randint(20, 27)
            lhs, rhs = rng.choice([5, 6, 20, 21]), rng.choice([5, 6, 22, 23])
            body.append(f'{op} x{dest},x{lhs},x{rhs}')
        src = src.replace('RANDOM_' + label, '\n    '.join(body))
    (d / 'firmware.S').write_text(src)
    build_firmware(d)


if __name__ == '__main__':
    p = argparse.ArgumentParser()
    p.add_argument('first', type=int)
    p.add_argument('count', type=int)
    args = p.parse_args()
    with ThreadPoolExecutor(8) as pool:
        list(pool.map(prepare, range(args.first, args.first + args.count)))
