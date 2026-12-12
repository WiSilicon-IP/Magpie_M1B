#!/bin/bash
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# Copyright (c) 2026 WiSilicon. All rights reserved.
# Magpie_M1A — see LICENSE for terms.
# run_safety.sh [vcs/sim args] -- SAFETY=1 unit TB (dv/tb_apb_timer_safety.sv), ASIL B extension.
#   Negative control: run_safety.sh -pvalue+tb_apb_timer_safety.dut.SAFETY=0 must FAIL.
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/../../../.." && pwd); cd "$ROOT"
[ -f flow/lib/env.sh ] && source flow/lib/env.sh >/dev/null
IP=apb_timer; TB=tb_apb_timer_safety; B=build/sim/$TB; mkdir -p "$B"
SIMARGS=(); VCSARGS=(); for a in "$@"; do case $a in +*) [[ $a == -* ]] || SIMARGS+=("$a");; esac; [[ $a == -* ]] && VCSARGS+=("$a"); done
${PYTHON:-python3} ip/common/regs/regtool.py ip/periph/$IP/regs/$IP.yaml >/dev/null
vcs -full64 -sverilog -timescale=1ns/1ps -j4 -q +lint=TFIPC-L -Mdir="$B/csrc" -o "$B/simv" -l "$B/compile.log"     +incdir+ip/periph/$IP/dv dv/ip/common/apb_if.sv ip/bus/axi2apb/sva/apb4_checker.sv     -f ip/periph/$IP/rtl/$IP.f ip/common/regs/rtl/magpie_sync2.v "${VCSARGS[@]}" ip/periph/$IP/dv/$TB.sv -top $TB >/dev/null || { tail -20 "$B/compile.log"; exit 1; }
"$B/simv" "${SIMARGS[@]}" -l "$B/sim.log" >/dev/null 2>&1
grep -h "TB_RESULT" "$B/sim.log" | tail -1
grep -q "TB_RESULT: PASS" "$B/sim.log"
