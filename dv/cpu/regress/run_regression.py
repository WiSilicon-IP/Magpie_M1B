#!/usr/bin/env python3.12
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# Copyright (c) 2026 WiSilicon. All rights reserved.
# Magpie_M1B — see LICENSE for terms.
"""Run VCS/Spike lockstep and signature regressions with isolated artifacts."""
import html
import json
import os
from pathlib import Path
import re
import random
import shutil
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / 'flow/lib'))
from throttle import wait_for_load

from spike_commit import compare_commits, parse_dut_commits, parse_spike_commits, run_spike, write_commit_csv

ROOT = Path(__file__).resolve().parents[3]
HERE = Path(__file__).resolve().parent
WORK = Path(os.environ.get('REGRESS_WORK', str(ROOT / 'build/sim/m1-lockstep-01')))
JOB = Path(os.environ.get('REGRESS_REPORT', str(ROOT / 'build/jobs/m1-lockstep-01')))
REV = 'a3b7f0c2cf89652b8a0cba3146890c512ff8ba44'

def cmd(args, cwd, log):
    with log.open('w') as f:
        p = subprocess.run([str(a) for a in args], cwd=cwd, stdout=f, stderr=subprocess.STDOUT)
    if p.returncode:
        raise RuntimeError(f'exit {p.returncode}: {args[0]}; see {log}')

def lockstep(name, source=None, seed=None):
    work = WORK / 'lockstep' / name
    if work.exists(): shutil.rmtree(work)
    work.mkdir(parents=True)
    # D-port wait states per random seed (ERRATA-0025 class). REGRESS_DLAT=N forces N (0 = combinational, old behaviour).
    forced = os.environ.get('REGRESS_DLAT')
    dlat = int(forced) if forced not in (None, '') else (random.Random(seed).choice([0, 1, 1, 2, 2, 3, 3, 4]) if seed is not None else 0)
    forced_mode = os.environ.get('REGRESS_DLAT_MODE')
    dlat_mode = int(forced_mode) if forced_mode not in (None, '') else (random.Random(f'dlat_mode:{seed}').choice([0, 1]) if seed is not None else 0)
    row = dict(test=name, seed=seed, dlat=dlat, dlat_mode=dlat_mode, retired=None, divergences=None, status='ERROR', detail='')
    try:
        if seed is not None:
            cmd([sys.executable, HERE/'random/gen_random_program.py', '--seed', str(seed), '--count', '48', '--out', 'firmware.S'], work, work/'generate.log')
            source = work/'firmware.S'
        spike_source = source
        if name == 'wfi_directed':
            # Some Spike builds suspend at WFI. Substitute a same-length NOP
            # only in Spike's image, then normalize that instruction below.
            spike_source = work/'spike_wfi_nop.S'
            spike_source.write_text(source.read_text().replace('    wfi\n', '    .word 0x00000013\n'))
        for kind in ('firmware', 'firmware_spike'):
            selected_source = spike_source if kind == 'firmware_spike' else source
            cmd(['riscv64-unknown-elf-gcc', '-Os', '-march=rv32imc_zicsr_zifencei', '-mabi=ilp32', '-nostartfiles', '-nostdlib', '-ffreestanding', '-Wl,-Bstatic,-T,'+str(HERE/'random'/f'{kind}.lds')+',--strip-debug', '-o', f'{kind}.elf', selected_source], work, work/f'{kind}.build.log')
        cmd(['riscv64-unknown-elf-objcopy', '-O', 'verilog', '--verilog-data-width=4', 'firmware.elf', 'firmware.hex'], work, work/'objcopy.log')
        wait_for_load()
        cmd([WORK/('simv_random' if seed is not None else 'simv_directed'), '+vcs+lic+wait', f'+SEED={seed or 1}', f'+DLAT_MIN={dlat}', f'+DLAT_MAX={dlat}', f'+DLAT_MODE={dlat_mode}'] + (['+WFI_WAKE'] if name == 'wfi_directed' else []), work, work/'sim.log')
        simlog=(work/'sim.log').read_text()
        if not re.search(r'^PASS: .*trace wrote', simlog, re.M): raise RuntimeError('DUT did not report trace PASS')
        stop=re.search(r'stop on illegal/ebreak pc=([0-9a-fA-F]+)',simlog)
        if not stop: raise RuntimeError('DUT stop PC missing')
        nm=subprocess.check_output(['riscv64-unknown-elf-nm','firmware.elf'],cwd=work,text=True)
        end=re.search(r'^([0-9a-fA-F]+)\s+\w\s+done$',nm,re.M)
        if not end or int(stop.group(1),16)!=int(end.group(1),16): raise RuntimeError('DUT stopped before expected ebreak')
        run_spike(work_dir=work,elf=work/'firmware_spike.elf',log=work/'spike.log',instructions=240)
        dut=parse_dut_commits(work/'dut_commit.trace'); spike=parse_spike_commits(work/'spike.log',limit=len(dut),pc_base=0x80000000,stop_instrs={0x9002,0x00100073})
        if name == 'wfi_directed':
            for d, ref in zip(dut, spike):
                if d['instr'] == 0x10500073 and ref['pc'] == d['pc'] and ref['instr'] == 0x00000013:
                    ref['instr'] = 0x10500073
        write_commit_csv(work/'spike_commit.trace',spike)
        ok, detail=compare_commits(dut,spike,label=name)
        divergences=sum(not compare_commits([a],[b])[0] for a,b in zip(dut,spike))+abs(len(dut)-len(spike))
        row.update(retired=len(dut),divergences=divergences,status='PASS' if ok else 'FAIL',detail=detail)
    except Exception as e: row['detail']=str(e)
    (work/'result.json').write_text(json.dumps(row,indent=2)+'\n')
    print(f"{name}: {row['status']} {row['detail']}",flush=True)
    return row

def arch():
    suite=Path(os.environ.get('ARCH_TEST',str(ROOT/'build/deps/riscv-arch-test'))).resolve()
    rev=subprocess.check_output(['git','-C',str(suite),'rev-parse','HEAD'],text=True).strip()
    if rev!=REV: raise RuntimeError(f'architecture suite revision {rev}, expected {REV}')
    target=WORK/'arch-suite'
    if target.exists(): shutil.rmtree(target)
    for path in ['riscv-test-suite/env']+[f'riscv-test-suite/rv32i_m/{x}/src' for x in 'IMC']:
        shutil.copytree(suite/path,target/path)
    cmd(['patch','-p1','-i',HERE/'arch/ibex-rv32imc.patch'],target,WORK/'arch_patch.log')
    cmd(['patch','-p1','-i',HERE/'arch/binutils-x0.patch'],target,WORK/'arch_binutils_patch.log')
    arch_work = WORK/'arch'
    if arch_work.exists(): shutil.rmtree(arch_work)
    env=os.environ.copy(); env['ARCH_TEST']=str(target)
    with (WORK/'arch_run.log').open('w') as f:
        p=subprocess.run([sys.executable,str(HERE/'arch/run_archtest.py')],cwd=ROOT,stdout=f,stderr=subprocess.STDOUT,env=env)
    result=WORK/'arch/summary.json'
    if not result.exists(): raise RuntimeError(f'arch runner exited {p.returncode}; see {WORK}/arch_run.log')
    rows=json.loads(result.read_text())['rows']
    if len(rows)!=74: raise RuntimeError(f'expected 74 arch tests, got {len(rows)}')
    return rows

def report(lock, arches, error):
    summary={'random':{'passed':sum(x['status']=='PASS' for x in lock if x['seed'] is not None),'total':sum(x['seed'] is not None for x in lock)},'directed':{'passed':sum(x['status']=='PASS' for x in lock if x['seed'] is None),'total':sum(x['seed'] is None for x in lock)},'arch':{'passed':sum(x['status']=='PASS' for x in arches),'total':len(arches),'expected':74,'error':error},'lockstep_results':lock,'arch_results':arches,'arch_revision':REV}
    for key, rows in [('random', [x for x in lock if x['seed'] is not None]), ('directed', [x for x in lock if x['seed'] is None]), ('arch', arches)]:
        summary[key]['failed'] = sum(x['status'] == 'FAIL' for x in rows)
        summary[key]['errors'] = sum(x['status'] == 'ERROR' for x in rows)
    summary['random']['retired'] = sum(x['retired'] or 0 for x in lock if x['seed'] is not None)
    summary['directed']['retired'] = sum(x['retired'] or 0 for x in lock if x['seed'] is None)
    JOB.mkdir(parents=True,exist_ok=True); (JOB/'summary.json').write_text(json.dumps(summary,indent=2)+'\n')
    esc=lambda v:html.escape(str(v))
    def table(headers,rows):
        return '<table><thead><tr>'+''.join(f'<th>{esc(x)}</th>' for x in headers)+'</tr></thead><tbody>'+''.join('<tr>'+''.join(f'<td>{esc(v)}</td>' for v in row)+'</tr>' for row in rows)+'</tbody></table>'
    files=sorted(str(p.relative_to(ROOT)) for p in HERE.rglob('*') if p.is_file() and '__pycache__' not in str(p))
    failures=[f"{x['test']}: {x['detail']}" for x in lock+arches if x['status']!='PASS']
    if error: failures.append(error)
    content='''<!doctype html><html><head><meta charset="utf-8"><title>M1 lockstep regression</title><style>body{font:15px sans-serif;max-width:1100px;margin:2em auto;line-height:1.5}table{border-collapse:collapse}td,th{border:1px solid #aaa;padding:.3em .6em;text-align:left}code{overflow-wrap:anywhere}</style></head><body><h1>M1A VCS lockstep and architecture regression</h1>'''
    content+='<p>Run from repository root:</p><pre>source flow/lib/env.sh\nmake -C dv/cpu/regress all</pre><p>Architecture suite setup (once):</p><pre>export ARCH_TEST="$MAGPIE_ROOT/build/deps/riscv-arch-test"\ngit clone https://github.com/riscv-non-isa/riscv-arch-test.git "$ARCH_TEST"\ngit -C "$ARCH_TEST" checkout '+REV+'</pre>'
    content+='<p>The port applies the legacy vendor changes to a disposable copy of the suite. A compatibility patch replaces an assembler-rejected address load to x0 in the JALR setup with two fixed-length no-effect instructions; the JALR operation remains intact. Per-commit comparison covers PC, instruction, destination register and writeback; the finite generated programs are not exhaustive. Architecture tests compare the DUT signature against one reconstructed from Spike stores. Logs, binaries and traces are under <code>build/sim/m1-lockstep-01/</code>.</p>'
    content+='<h2>Ported files</h2><ul>'+''.join('<li><code>'+esc(f)+'</code></li>' for f in files)+'</ul><h2>Lockstep</h2>'+table(['Test','Seed','Retired','Divergent commits','Status','Detail'],[(x['test'],x['seed'] if x['seed'] is not None else 'directed',x['retired'],x['divergences'],x['status'],x['detail']) for x in lock])
    content+='<h2>Architecture tests</h2>'+table(['Extension','Test','Status','Signature words','Detail'],[(x['extension'],x['test'],x['status'],x.get('sig_words',''),x.get('detail','')) for x in arches])
    content+='<h2>Failures and limitations</h2><p>Initial VCS elaboration failed because the legacy source list lacked the M1A bmu.v; adding it resolved the build. The first complete run is recorded in <code>build/jobs/m1-lockstep-01/run.log</code>; the final run is in <code>build/jobs/m1-lockstep-01/final-run.log</code>. The original jalr-01 assembler error was also reproduced in <code>build/sim/m1-lockstep-01/old-jalr/build.log</code>.</p><p>'+esc('; '.join(failures) if failures else 'No failures observed in the final run. An earlier run hit the legacy 400-cycle watchdog on seeds 20260619 and 20260621; the random bench limit was increased to 2000 cycles. An initial architecture run passed 73/74; jalr-01 did not build because binutils 2.47 rejects la x0. The compatibility patch preserves the x0 destination test, and the complete regression was rerun. The scope is the legacy bounded generator and 74 RV32IMC signature tests; it does not establish exhaustive ISA coverage.')+'</p></body></html>'
    (JOB/'report.html').write_text(content)
    return summary

def main():
    lock=[lockstep(f'random_{seed}',seed=seed) for seed in range(20260607,20260627)]
    lock += [lockstep(name,source=ROOT/'dv/cpu/tests'/f'{name}.S') for name in ['smoke_directed','fence_directed','wfi_directed','smc_directed']]
    try: arches=arch(); error=''
    except Exception as e: arches=[]; error=str(e); print('Architecture ERROR:',e,flush=True)
    result=report(lock,arches,error)
    print(json.dumps({k:result[k] for k in ('random','directed','arch')},indent=2))
    return int(any(x['status']!='PASS' for x in lock+arches) or bool(error))
if __name__=='__main__': raise SystemExit(main())
