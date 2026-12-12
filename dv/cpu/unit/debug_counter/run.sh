#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
set -euo pipefail
cd "$(dirname "$0")/../../../.."
out=${WORK:-$PWD/build/debug_counter}
mkdir -p "$out"
for top in tb_counter tb_debug; do
    args=()
    for latch in 0 1; do
        if [[ $top == tb_debug ]]; then args=(-Ptb_debug.LATCH="$latch"); fi
        iverilog -g2012 -s "$top" "${args[@]}" -o "$out/$top$latch" -f rtl/core.f "dv/cpu/unit/debug_counter/$top.sv"
        vvp "$out/$top$latch"
        if [[ $top == tb_counter ]]; then break; fi
    done
done
