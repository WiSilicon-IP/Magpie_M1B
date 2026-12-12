#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
set -euo pipefail
cd "$(dirname "$0")/../../../.."
work=${WORK:-$PWD/build/wb}
mkdir -p "$work"
for latch in 0 1; do
    for fast in 0 1; do
        iverilog -g2012 -s tb_wb -Ptb_wb.LATCH="$latch" -Ptb_wb.FAST="$fast" \
            -o "$work/wb$latch$fast" -f rtl/core.f dv/cpu/unit/wb/tb_wb.sv
        vvp "$work/wb$latch$fast"
        iverilog -g2012 -s tb_meta -Ptb_meta.LATCH="$latch" -Ptb_meta.SPARSE=1 -Ptb_meta.LATE="$fast" \
            -o "$work/meta$latch$fast" rtl/p2/align2.v rtl/p2/m1b_fetch64.v dv/cpu/unit/redirect/tb_meta.sv
        vvp "$work/meta$latch$fast"
    done
    iverilog -g2012 -s tb_redirect -Ptb_redirect.SPAN=1 -Ptb_redirect.SPARSE=1 -Ptb_redirect.PIPE_BP="$latch" \
        -o "$work/span$latch" -f rtl/core.f dv/cpu/unit/redirect/tb_redirect.sv
    vvp "$work/span$latch"
done
