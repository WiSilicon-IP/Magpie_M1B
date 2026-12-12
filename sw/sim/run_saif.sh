#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# Copyright (c) 2026 WiSilicon. All rights reserved.
# Magpie_M1B — see LICENSE for terms.
#
# RTL activity (SAIF) for power analysis: run sw/examples power workloads on
# sw/sim/tb_saif.sv (500 MHz, T28 sync-read memories) and write
#   build/saif/<example>.saif   (instance tb_saif.dut = magpie_m1b_soc_top)
#   sw/sim/run_saif.sh [-m beh|t28] [-c half_ns] [-s start] [-n cycles] [example ...]
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
cd "$ROOT"
source flow/lib/env.sh
MEM=t28; HALF=1.0; START=5000; NCYC=50000
while getopts "m:c:s:n:" o; do
  case $o in m) MEM=$OPTARG ;; c) HALF=$OPTARG ;; s) START=$OPTARG ;; n) NCYC=$OPTARG ;; *) exit 2 ;; esac
done
shift $((OPTIND - 1))
EX=("$@"); [ ${#EX[@]} -eq 0 ] && EX=(power_cpu power_irq)
OUT="$ROOT/build/saif"; WORK="$OUT/work_$MEM"
mkdir -p "$WORK"
make -C sw SIM=1 OUT="$WORK/fw" EXAMPLES="${EX[*]}" -j4 >"$WORK/build.log" 2>&1 || { tail -30 "$WORK/build.log"; exit 1; }
DEF=""; [ "$MEM" = t28 ] && DEF="+define+MAGPIE_SOC_T28MEM"
magpie_throttle
vcs -full64 -sverilog -timescale=1ns/1ps $DEF -f soc/rtl/magpie_soc.f sw/sim/tb_saif.sv -top tb_saif \
    -Mdir="$WORK/csrc" -o "$WORK/simv" -l "$WORK/vcs.log" >"$WORK/vcs.stdout" 2>&1 \
  || { tail -30 "$WORK/vcs.stdout"; exit 1; }
for ex in "${EX[@]}"; do
  d="$WORK/run/$ex"; mkdir -p "$d"; cp "$WORK/fw/$ex/$ex.hex" "$d/rom.hex"
  magpie_throttle
  (cd "$d" && "$WORK/simv" +vcs+lic+wait +half_ns="$HALF" +saif_start="$START" +saif_cycles="$NCYC" \
      +saif="$OUT/$ex.saif" >sim.log 2>&1) &
done
wait
for ex in "${EX[@]}"; do
  echo "$ex: $(grep -h 'SAIF_START\|SAIF_WRITTEN\|RESULT' "$WORK/run/$ex/sim.log" | tr '\n' ' ')"
done
ls -l "$OUT"/*.saif
