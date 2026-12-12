#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
set -euo pipefail
cd "$(dirname "$0")/../../../.."
out=${WORK:-$PWD/build/trigger_stall}
src=dv/cpu/unit/trigger_stall
mkdir -p "$out"
"${PYTHON:-python3.12}" "$src/prove.py" "$out/formal"
iverilog -g2012 -s tb_match -Irtl -o "$out/match" rtl/trigger.v "$src/tb_match.sv"
vvp "$out/match"
for latch in 0 1; do
    for mode in 10 01 11; do
        bin="$out/stall-$latch-$mode"
        iverilog -g2012 -s tb_stall -Ptb_stall.LATCH="$latch" \
            -Ptb_stall.EARLY="${mode:0:1}" -Ptb_stall.PARALLEL="${mode:1:1}" \
            -o "$bin" -f rtl/core.f "$src/tb_stall.sv"
        vvp "$bin"
    done
    for scenario in 1 2; do
        bin="$out/priority-$latch-$scenario"
        iverilog -g2012 -s tb_stall -Ptb_stall.LATCH="$latch" -Ptb_stall.SCENARIO="$scenario" \
            -o "$bin" -f rtl/core.f "$src/tb_stall.sv"
        vvp "$bin"
    done
done
