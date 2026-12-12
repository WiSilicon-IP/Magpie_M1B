#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../../../.."
source flow/lib/env.sh
work=$PWD/build/p2b/dual-vcs
mkdir -p "$work"
vcs -full64 -sverilog -q -timescale=1ns/1ps -top tb_dual -f rtl/core.f \
    dv/cpu/unit/dual/tb_dual.sv \
    -Mdir="$work/csrc" -o "$work/simv" -l "$work/build.log"
(cd "$work" && ./simv +vcs+lic+wait | tee sim.log)
grep -q 'PASS 9 dual retirement cases' "$work/sim.log"
