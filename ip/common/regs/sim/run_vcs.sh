#!/bin/bash
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# Copyright (c) 2026 WiSilicon. All rights reserved.
# Magpie_M1A — see LICENSE for terms.
# run_vcs.sh <ip> [--cov] -- regenerate registers, compile and run the unit TB
#   <ip> = apb_uart | apb_gpio | apb_timer | apb_wdt | ... (dir under ip/periph)
#   Build dir: build/sim/<ip>/  (gitignored). Prints TB_RESULT and exits 0 on PASS.
set -euo pipefail
IP=${1:?usage: run_vcs.sh <ip> [--cov]}
COV=${2:-}
ROOT=$(cd "$(dirname "$0")/../../../.." && pwd)   # package root, script-relative
cd "$ROOT"
[ -f flow/lib/env.sh ] && source flow/lib/env.sh >/dev/null
PY=${PYTHON:-python3}
IPD=ip/periph/$IP
B=build/sim/$IP
mkdir -p "$B"

for y in "$IPD"/regs/*.yaml "$IPD"/regs/*.json; do
    [ -f "$y" ] && "$PY" ip/common/regs/regtool.py "$y" >/dev/null
done

# shared APB BFM: from dv/ip/common when merged, else from lane/tbref
BFM=dv/ip/common/apb_if.sv
if [ ! -f "$BFM" ]; then
    git show lane/tbref:testbench/common/apb_if.sv > "$B/apb_if.sv"
    BFM=$B/apb_if.sv
fi

CHK=ip/bus/axi2apb/sva/apb4_checker.sv
if [ ! -f "$CHK" ]; then
    git show lane/bus:ip/bus/axi2apb/sva/apb4_checker.sv > "$B/apb4_checker.sv"
    CHK=$B/apb4_checker.sv
fi

COVOPT=""
[ "$COV" = "--cov" ] && COVOPT="-cm line+cond+fsm+tgl+branch -cm_dir $B/cov.vdb -cm_hier $ROOT/ip/common/regs/sim/cov_hier.cfg"

vcs -full64 -sverilog -timescale=1ns/1ps -j12 -q +lint=TFIPC-L \
    -Mdir="$B/csrc" -o "$B/simv" -l "$B/compile.log" $COVOPT \
    +incdir+"$IPD/dv" \
    "$BFM" "$CHK" -f "$IPD/rtl/$IP.f" "$IPD/dv/tb_$IP.sv" -top "tb_$IP" >/dev/null
SIMCOV=""
[ "$COV" = "--cov" ] && SIMCOV="-cm line+cond+fsm+tgl+branch -cm_dir $B/cov.vdb"
rm -f .fsm.sch.verilog.xml
"$B/simv" $SIMCOV -l "$B/sim.log" >/dev/null || true
grep -h "TB_RESULT" "$B/sim.log" | tail -1
grep -q "TB_RESULT: PASS" "$B/sim.log"
