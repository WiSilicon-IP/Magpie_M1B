#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# Copyright (c) 2026 WiSilicon. All rights reserved.
# Magpie_M1B — see LICENSE for terms.
import os, pathlib, subprocess, sys, time, shutil

root = pathlib.Path(os.environ['MAGPIE_HOME']).resolve()
test = pathlib.Path(sys.argv[1]).resolve()
name = '/'.join(test.parts[-2:])
source = os.environ['TEST_SOURCE']
mem = os.environ.get('SOC_MEM', 'beh')
build = test / 'build' / mem
start = time.monotonic()

def fail(reason):
    print('TEST %s FAILED (%s)' % (name, reason), flush=True)
    sys.exit(1)

def run(cmd, logfile, cwd):
    with open(logfile, 'w') as log:
        return subprocess.run([str(x) for x in cmd], cwd=cwd, stdout=log, stderr=subprocess.STDOUT, env=env).returncode

def expand(path):
    for line in (root / path).read_text().splitlines():
        line = line.strip()
        if not line or line.startswith('//'): continue
        if line.startswith('-f '): yield from expand(line[3:].strip())
        elif line.startswith('+incdir+'): yield '+incdir+' + str(root / line[8:])
        else: yield str(root / line)

if source == 'skip':
    print('TEST %s SKIPPED (not configured)' % name)
    sys.exit(0)
if mem not in ('beh', 't28'): fail('unsupported SOC_MEM')
if os.environ.get('SIM', 'vcs') != 'vcs': fail('unsupported simulator')
build.mkdir(parents=True, exist_ok=True)
env = os.environ.copy()
env.setdefault('VCS_ARCH_OVERRIDE', 'linux')
env['PATH'] = str(pathlib.Path(sys.executable).parent) + os.pathsep + env['PATH']
try:
    fw = build / 'fw'
    if source == 'custom':
        cmd = ['make','-s','-C',root/'sw','lib','SIM=1','OUT='+str(fw),'PYTHON='+sys.executable]
        if run(cmd, build/'firmware.log', build): fail('firmware library build; see build/%s/firmware.log' % mem)
        arch = ['-march=rv32imc_zicsr_zba_zbb_zbs_zicond','-mabi=ilp32']
        cmd = ['riscv64-unknown-elf-gcc', *arch, '-Os','-g','-ffreestanding','-fno-builtin','-ffunction-sections','-fdata-sections','-DBSP_SIM=1','-I'+str(root/'sw/bsp/include'),'-I'+str(root/'sw/hal/include')]
        cmd += ['-I'+str(root/'ip/periph'/('apb_'+x)/'sw') for x in ('uart','gpio','timer','wdt','spi','i2c','can')]
        cmd += ['-nostdlib','-nostartfiles','-Wl,-T,'+str(root/'sw/bsp/magpie_rom.ld'),'-Wl,--gc-sections','-o',build/'test.elf',fw/'obj/bsp/crt0.o',test/'main.c',fw/'libmagpie.a','-lgcc']
        if run(cmd, build/'link.log', build): fail('firmware link; see build/%s/link.log' % mem)
        if run(['riscv64-unknown-elf-objcopy','-O','binary',build/'test.elf',build/'test.bin'],build/'objcopy.log',build): fail('objcopy')
        if run([sys.executable,root/'sw/tools/bin2hex.py',build/'test.bin',build/'rom.hex'],build/'hex.log',build): fail('hex conversion')
    else:
        cmd = ['make','-s','-C',root/'sw/tests','OUT='+str(fw),str(fw/(source+'.hex')),'PYTHON='+sys.executable]
        if run(cmd, build/'firmware.log', build): fail('firmware build; see build/%s/firmware.log' % mem)
        shutil.copyfile(fw/(source+'.hex'), build/'rom.hex')
    sim = build/'simv'
    inputs = list(expand('soc/rtl/magpie_soc.f')) + [str(root/p) for p in ('dv/soc/tb_magpie_soc.sv','ip/periph/apb_spi/dv/spi_bfm.sv','ip/periph/apb_i2c/dv/i2c_bfm.sv','sw/examples/baremetal/common/wave.sv')]
    files = [pathlib.Path(x) for x in inputs if not x.startswith('+')]
    if not sim.exists() or any(p.stat().st_mtime > sim.stat().st_mtime for p in files):
        cmd = ['vcs','-full64','-debug_access+all','-sverilog','-timescale=1ns/1ps',*inputs,'-top','tb_magpie_soc','-top','magpie_example_wave','-Mdir='+str(build/'csrc'),'-o',str(sim),'-l',str(build/'vcs.log')]
        if mem == 't28': cmd.insert(1,'+define+MAGPIE_SOC_T28MEM')
        if run(cmd,build/'vcs.stdout',build): fail('simulator build; see build/%s/vcs.stdout' % mem)
    # Use the shared throttle in the development workspace; delivered copies
    # fall back to the same load-average rule without site-specific files.
    throttle = root/'flow/lib'
    if (throttle/'throttle.py').exists():
        sys.dont_write_bytecode = True
        sys.path.insert(0,str(throttle))
        from throttle import wait_for_load
        wait_for_load()
    else:
        while os.getloadavg()[0] >= float(os.environ.get('MAGPIE_LOAD_FRAC','0.70')) * int(os.environ.get('MAGPIE_NPROC',os.cpu_count() or 1)):
            time.sleep(10)
    cmd = [sim,'+vcs+lic+wait','+test='+source]
    if os.environ.get('WAVE') == '1': cmd.append('+wave')
    rc = run(cmd,build/'sim.log',build)
    output = (build/'sim.log').read_text(errors='replace')
    expected_file = pathlib.Path(os.environ.get('EXPECTED_FILE', test/'expected.txt'))
    expected = [s for s in expected_file.read_text().splitlines() if s and not s.startswith('#')]
    results = [s for s in output.splitlines() if s.startswith('RESULT ')]
    if rc or len(results) != 1 or len(expected) != 1 or not results[0].startswith(expected[0]+' ') or not results[0].startswith('RESULT PASS '):
        fail('simulation result; see build/%s/sim.log' % mem)
    print('TEST %s PASSED' % name, flush=True)
except (OSError, ValueError) as e:
    fail(str(e).replace('\n',' '))
