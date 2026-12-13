#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
"""Run a range of generated ELFs, preserving all traces for offline checks."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import time

from generate import NM, OBJCOPY, SPIKE, SPIKE_ISA, WORK


def execute(w, cmd, log):
    with (w / log).open('w') as f:
        subprocess.run(cmd, cwd=w, stdout=f, stderr=subprocess.STDOUT,
                       timeout=120, check=True)


def simulate(seed):
    src = WORK / 'runs' / f'seed_{seed}'
    elf = src / 'firmware.elf'
    w = WORK / args.output / str(seed)
    w.mkdir(parents=True, exist_ok=False)
    try:
        deadline = time.monotonic() + args.wait
        while not elf.exists() and time.monotonic() < deadline:
            time.sleep(2)
        # A generator running concurrently may still be linking.
        if args.wait:
            time.sleep(0.2)
        nm = subprocess.check_output([NM, elf], text=True)
        symbols = {v: int(a, 16) for a, v in re.findall(r'^(\w+) . (\w+)$', nm, re.M)}
        info = dict(symbols=symbols, seed=seed, sha256=hashlib.sha256(elf.read_bytes()).hexdigest())
        (w / 'elf.json').write_text(json.dumps(info, indent=2))
        subprocess.check_call([OBJCOPY, '-O', 'binary', elf, w / 'fw.bin'])
        raw = (w / 'fw.bin').read_bytes()
        if not 0 < len(raw) <= 262144 or symbols['_start'] != 4096:
            raise ValueError('unexpected program layout')
        image = ''.join(f'{int.from_bytes(raw[i:i+4], "little"):08x}\n'
                        for i in range(0, len(raw), 4))
        execute(w, [SPIKE, '--isa=' + SPIKE_ISA, '--priv=m', '--disable-dtb',
                    '-m0x1000:0x40000', '--pc=0x1000', '--log-commits', '-l',
                    '--instructions=100000', '--log=spike.log', elf], 'spike.stdout')
        prefix = {"normal":"rtl", "stress":"stress", "events":"events"}[args.profile]
        for name, width in [('single', 1), ('dual', 2), ('wait', 2)]:
            d = w / name
            d.mkdir()
            (d / 'firmware.hex').write_text(image)
            flags = ['+DGNT_DENY=30', '+ILAT_MAX=3', '+DLAT_MAX=4'] if name == 'wait' else []
            if args.profile != "normal" and name == "wait":
                flags = ["+DGNT_DENY=70", "+ILAT_MAX=24", "+DLAT_MAX=64"]
            if args.profile == "events":
                flags.extend(f"+{k}={symbols[k]:x}" for k in (
                    "irq_timer", "irq_soft", "irq_external", "irq_priority", "debug_pair"))
            execute(d, [WORK / f'{prefix}{width}' / 'simv_directed', f'+SEED={seed}',
                        f'+TOHOST={symbols["tohost"]:x}', f'+STOP_PC={symbols["write_tohost"]+4:x}',
                        '+WATCHDOG=200000', *flags], 'sim.log')
            log = (d / "sim.log").read_text()
            if "TOHOST PASS" not in log or "Fatal:" in log:
                raise RuntimeError(f"{name}: missing tohost or fatal simulation error")
        print(seed, 'simulated', flush=True)
        return True
    except Exception as exc:
        (w / 'failure.txt').write_text(str(exc))
        print(seed, exc, flush=True)
        return False


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('first', type=int)
    parser.add_argument('count', type=int)
    parser.add_argument('--jobs', type=int, default=4)
    parser.add_argument('--output', default='traces')
    parser.add_argument('--wait', type=int, default=0)
    parser.add_argument('--profile', choices=['normal','stress','events'], default='normal')
    args = parser.parse_args()
    if args.count < 1:
        parser.error("count must be positive")
    with ThreadPoolExecutor(args.jobs) as pool:
        results = list(pool.map(simulate, range(args.first, args.first + args.count)))
    raise SystemExit(0 if all(results) else 1)
