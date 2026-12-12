#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# Copyright (c) 2026 WiSilicon. All rights reserved.
# Magpie_M1B — see LICENSE for terms.
"""summarize.py WORK OUT example... -> OUT/summary.json + OUT/report.html"""
import html
import json
import os
import re
import subprocess
import sys
from pathlib import Path

work, out = Path(sys.argv[1]), Path(sys.argv[2])
names = sys.argv[3:]
rows = []
for name in names:
    log_path = work / "run" / name / "sim.log"
    log = log_path.read_text(errors="replace") if log_path.exists() else ""
    m = re.search(r"RESULT (PASS|FAIL|TIMEOUT) cycles=(\d+)([^\n]*)", log)
    uart = bytes(int(x, 16) for x in re.findall(r"UART_BYTE ([0-9a-fA-F]{2})", log)).decode("latin1")
    elf = Path(os.environ.get('FWDIR', str(work / f"fw-rvc{os.environ.get('RVC', '1')}"))) / name / f"{name}.elf"
    size = ""
    if elf.exists():
        try:
            size = subprocess.run(["riscv64-unknown-elf-size", str(elf)], capture_output=True,
                                  text=True).stdout.splitlines()[-1].split()[:3]
            size = "text={} data={} bss={}".format(*size)
        except Exception:  # noqa: BLE001
            size = ""
    traps = re.findall(r"SYNC_TRAP[^\n]*", log)
    rows.append(dict(example=name, result=m[1] if m else "ERROR",
                     cycles=int(m[2]) if m else None,
                     detail=(m[3].strip() if m else "no RESULT line"),
                     uart=uart.replace("\r", ""), size=size, sync_traps=len(traps),
                     log=str(log_path)))

out.mkdir(parents=True, exist_ok=True)
(out / "summary.json").write_text(json.dumps(rows, indent=2, ensure_ascii=False) + "\n")
npass = sum(r["result"] == "PASS" for r in rows)
cells = "".join(
    "<tr class='{}'>".format("ok" if r["result"] == "PASS" else "ng") +
    "".join(f"<td>{html.escape(str(r[k]))}</td>" for k in ("example", "result", "cycles", "size", "sync_traps")) +
    f"<td><pre>{html.escape(r['uart'])}</pre></td><td>{html.escape(r['detail'])}</td></tr>"
    for r in rows)
(out / "report.html").write_text(
    "<!doctype html><html lang='zh-Hant'><meta charset='utf-8'><title>Magpie M1B 範例程式模擬結果</title>"
    "<style>body{font-family:system-ui,sans-serif;margin:2em}table{border-collapse:collapse}"
    "td,th{border:1px solid #bbb;padding:4px 8px;vertical-align:top}pre{margin:0}"
    ".ok td:nth-child(2){color:#070}.ng td:nth-child(2){color:#b00;font-weight:bold}</style>"
    f"<h1>範例程式 SoC VCS 模擬結果：{npass}/{len(rows)} PASS</h1>"
    "<p>指令：<code>sw/sim/run_examples.sh</code>（SoC v1 testbench dv/soc/tb_magpie_soc.sv，100 MHz）</p>"
    "<table><tr><th>範例</th><th>結果</th><th>cycles</th><th>大小</th><th>同步例外數</th><th>UART 輸出</th><th>細節</th></tr>"
    + cells + "</table></html>\n")
for r in rows:
    print(f"{r['example']:<18} {r['result']:<8} {r['cycles']}  {r['detail']}")
print(f"{npass}/{len(rows)} PASS")
sys.exit(0 if npass == len(rows) else 1)
