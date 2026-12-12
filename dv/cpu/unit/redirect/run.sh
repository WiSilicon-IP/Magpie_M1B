#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
set -euo pipefail
cd "$(dirname "$0")/../../../.."
work=${WORK:-$PWD/build/redirect}
mkdir -p "$work"
yosys -p 'read_verilog -sv -Irtl rtl/alu.v dv/cpu/unit/redirect/alu_equiv.sv; prep -top alu_equiv -flatten; memory_map; opt; sat -verify -prove match 1' >"$work/alu.log"
grep 'SAT proof finished' "$work/alu.log"
for c in 0 1; do
    for b in 0 1; do
        iverilog -g2012 -gstrict-expr-width -s tb_redirect -Ptb_redirect.CSEL="$c" -Ptb_redirect.PIPE_BP="$b" \
            -o "$work/tb$c$b" -f rtl/core.f dv/cpu/unit/redirect/tb_redirect.sv
        vvp "$work/tb$c$b"
    done
done
for latch in 0 1; do
    iverilog -g2012 -s tb_meta -Ptb_meta.LATCH="$latch" -o "$work/meta$latch" \
        rtl/p2/align2.v rtl/p2/m1b_fetch64.v dv/cpu/unit/redirect/tb_meta.sv
    vvp "$work/meta$latch"
done
for b in 0 1; do
    iverilog -g2012 -s tb_redirect -Ptb_redirect.SPAN=1 -Ptb_redirect.PIPE_BP="$b" \
        -o "$work/span$b" -f rtl/core.f dv/cpu/unit/redirect/tb_redirect.sv
    vvp "$work/span$b"
done
