# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# Copyright (c) 2026 WiSilicon. All rights reserved.
# Magpie_M1B — see LICENSE for terms.
import html, json, re, sys
from pathlib import Path
work,out=map(Path,sys.argv[1:])
names='boot_sram uart_tx uart_loop gpio timer wdt clint bus_errors plic_level spi i2c can sysctl wfi_clock safety safety_cfg wdt_safety'.split()
import os
if os.environ.get('SOC_TESTS'): names=os.environ['SOC_TESTS'].split()   # subset runs (gate: SAFETY_WDT build)
results=[]
for name in names:
    path=work/name/'sim.log'
    log=path.read_text(errors='replace') if path.exists() else ''
    m=re.search(r'RESULT (PASS|FAIL|TIMEOUT) cycles=(\d+)([^\n]*)',log)
    data=bytes(int(x,16) for x in re.findall(r'UART_BYTE ([0-9a-fA-F]{2})',log)).decode('latin1')
    results.append(dict(test=name,result=m[1] if m else 'ERROR',cycles=int(m[2]) if m else None,detail=m[3].strip() if m else 'no result in simulation log',uart=data,log=str(path),command=f'cd {work/name} && {work}/simv +test={name}'))
issues_file=out/'issues.json'
issues=json.loads(issues_file.read_text()) if issues_file.exists() else []
summary={'command':'source flow/lib/env.sh; dv/soc/run_soc_tests.sh','build_command':'make -C sw/tests -j12','compile_command':f'vcs -full64 -sverilog -timescale=1ns/1ps -f soc/rtl/magpie_soc.f dv/soc/tb_magpie_soc.sv ip/periph/apb_spi/dv/spi_bfm.sv ip/periph/apb_i2c/dv/i2c_bfm.sv -top tb_magpie_soc -Mdir={work}/csrc -o {work}/simv -l {work}/vcs.log','tests':results,'issues':issues}
(out/'summary.json').write_text(json.dumps(summary,indent=2)+'\n')
rows=''.join('<tr>'+''.join('<td><pre>'+html.escape(str(r[k]))+'</pre></td>' for k in ('test','result','cycles','uart','detail','log','command'))+'</tr>' for r in results)
issue_html=''.join('<li>'+html.escape(json.dumps(i))+'</li>' for i in issues)
(out/'report.html').write_text('<!doctype html><meta charset="utf-8"><title>SoC firmware tests</title><h1>SoC firmware tests</h1><h2>Issues and evidence</h2><ul>'+issue_html+'</ul><pre>'+html.escape(summary['command']+'\n'+summary['build_command']+'\n'+summary['compile_command'])+'</pre><table border="1"><tr><th>Test</th><th>Result</th><th>Cycles</th><th>UART</th><th>Detail</th><th>Log</th><th>Command</th></tr>'+rows+'</table>')
for r in results: print(r['test'],r['result'],r['cycles'],r['detail'])
if any(r['result'] != 'PASS' for r in results): sys.exit(1)
