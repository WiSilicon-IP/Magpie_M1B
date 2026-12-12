#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../../../.."
source flow/lib/env.sh
work=$PWD/build/p2/ifetch-vcs
mkdir -p "$work"
vcs -full64 -sverilog -q -timescale=1ns/1ps -top tb_ifetch -f rtl/core.f \
    soc/rtl/soc_ifetch64.v dv/cpu/unit/ifetch/tb_ifetch.sv \
    -Mdir="$work/csrc" -o "$work/simv" -l "$work/build.log"
(cd "$work" && ./simv +vcs+lic+wait | tee sim.log)
grep -q 'PASS 7 integrated fetch cases' "$work/sim.log"
