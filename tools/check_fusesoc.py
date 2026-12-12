#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
"""Run the migration lint targets and check FuseSoC's EDAM against the M1A lists."""
from pathlib import Path
import subprocess
import yaml

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / 'build' / 'fusesoc-check'


def sources(filelist):
    """Expand the repo-relative -f and +incdir+ subset used by the three lists."""
    for raw in (ROOT / filelist).read_text().splitlines():
        line = raw.strip()
        if not line or line.startswith(('//', '+incdir+')):
            continue
        if line.startswith('-f '):
            yield from sources(line[3:].strip())
        else:
            yield (ROOT / line).resolve(strict=True)


def check(core, target, top, expected, **overrides):
    work = OUT / f'{core}-{target}'
    log = OUT / f'{core}-{target}.log'
    with log.open('w') as stream:
        result = subprocess.run(
            ['fusesoc', '--cores-root', '.', 'run', '--no-export', '--work-root', str(work),
             '--target', target, f'wisilicon:m1b:{core}:0.1.0'],
            cwd=ROOT, stdout=stream, stderr=subprocess.STDOUT)
    if result.returncode:
        raise SystemExit(f'{top} failed, see {log}')
    edam, = work.glob('*.eda.yml')
    data = yaml.safe_load(edam.read_text())
    defaults = {name: spec['default'] for name, spec in data.get('parameters', {}).items()
                if 'default' in spec}
    if defaults != overrides:
        raise SystemExit(f'{edam}: expected {overrides}, got {defaults}')
    headers = [f['name'] for f in data['files'] if f.get('is_include_file')]
    expected_headers = [ROOT / 'rtl/def.vh'] if ROOT / 'rtl/def.vh' in expected else []
    if [(work / h).resolve() for h in headers] != expected_headers:
        raise SystemExit(f'{edam}: incorrect include files {headers}')
    actual = [(work / f['name']).resolve(strict=True) for f in data['files']]
    if data['toplevel'] != top or len(actual) != len(set(actual)) or set(actual) != expected:
        raise SystemExit(f"{edam}: top={data['toplevel']}, duplicates={len(actual)-len(set(actual))}, "
                         f"missing={expected-set(actual)}, extra={set(actual)-expected}")
    warnings = log.read_text().count('%Warning-')
    print(f'{core}/{target}: {top}, {len(actual)} files, {warnings} lint warnings')


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    core = set(sources('rtl/core.f'))
    top = set(sources('rtl/filelist.f'))
    soc = set(sources('soc/rtl/magpie_soc.f'))
    wide = dict(RF_LATCH=0, IBUF_LATCH=0, Y_CARRY_SELECT=0, PIPELINED_BTB=0,
                MUL_FAST_WB=0, IBUF_SPARSE=0, DBG_PARALLEL=0, INSTRET_FAST=0,
                TRIGGER_EARLY=0, STALL_PARALLEL=0)
    check('fetch64', 'lint', 'm1b_fetch64',
          {ROOT / 'rtl/p2/align2.v', ROOT / 'rtl/p2/m1b_fetch64.v'},
          IBUF_LATCH=0, LATE_PRED=0, SPARSE_META=0)
    check('core', 'lint', 'core', core)
    check('core', 'lint64', 'core', core, FETCH64=1, **wide)
    check('top', 'lint', 'cpu_m1b_top', top)
    check('top', 'lint64', 'cpu_m1b_top', top, FETCH64=1, BUS_ERR_EN=1,
          BP_EXPORT_REG=0, **wide)
    check('top', 'lint_dcls', 'cpu_m1b_dcls_top', top, LOCKSTEP=1)
    check('top', 'lint_axil', 'cpu_m1b_axil_top',
          top | {ROOT / 'rtl/axil_bridge.v', ROOT / 'rtl/cpu_m1b_axil_top.v'})
    check('soc', 'lint', 'magpie_m1b_soc_top', soc)
    check('soc', 'lint64', 'magpie_m1b_soc_top', soc, FETCH64=1, BUS_ERR_EN=1,
          MEM_READ_LATENCY=1, MEM_FASTPATH=1, FASTPATH_FETCH_REG=0)
    check('core', 'lint_dual', 'core', core, ISSUE_WIDTH=2, FETCH64=1, **wide)
    check('top', 'lint_dual', 'cpu_m1b_top', top, ISSUE_WIDTH=2, FETCH64=1, BUS_ERR_EN=1,
          BP_EXPORT_REG=0, **wide)
    check('soc', 'lint_dual', 'magpie_m1b_soc_top', soc, ISSUE_WIDTH=2, FETCH64=1,
          BUS_ERR_EN=1, MEM_READ_LATENCY=1, MEM_FASTPATH=1, FASTPATH_FETCH_REG=0)
    check('soc', 'lint_fast', 'magpie_m1b_soc_top', soc, MEM_READ_LATENCY=1,
          MEM_FASTPATH=1, FASTPATH_FETCH_REG=0, LOCKSTEP=1)


if __name__ == '__main__':
    main()
