#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# Copyright (c) 2026 WiSilicon. All rights reserved.
# Magpie_M1B — see LICENSE for terms.
#
# Build every sw/examples/* in simulation mode and run each on the SoC v1
# VCS testbench (dv/soc/tb_magpie_soc.sv). A run passes when the firmware
# writes BSP_SIM_PASS to the SRAM mailbox (bsp_sim_pass / return 0 from main).
#   sw/sim/run_examples.sh [-j N] [-o OUTDIR] [example ...]
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
cd "$ROOT"
source flow/lib/env.sh
JOBS=12
OUT="$ROOT/build/jobs/sw-sim"
while getopts "j:o:" opt; do
  case $opt in j) JOBS=$OPTARG ;; o) OUT=$OPTARG ;; *) exit 2 ;; esac
done
shift $((OPTIND - 1))
(( JOBS > 2 )) && JOBS=2
WORK="$OUT/work"
mkdir -p "$WORK"
EX=("$@")
[ ${#EX[@]} -eq 0 ] && read -r -a EX <<< "$(make -s -C sw list)"

# RVC=0 builds without the C extension (only for bisecting core issues).
ECC=${MEM_ECC:-0}
FW="$WORK/fw-rvc${RVC:-1}"; [ "$ECC" = 1 ] && FW="$FW-ecc"
make -C sw SIM=1 RVC="${RVC:-1}" MEM_ECC="$ECC" HAL="${HAL:-}" OUT="$FW" EXAMPLES="${EX[*]}" -j"$JOBS" >"$WORK/build.log" 2>&1 \
  || { tail -40 "$WORK/build.log"; echo "BUILD FAILED"; exit 1; }

# SOC_MEM=t28: SoC built with the banked sync-read (MEM_READ_LATENCY=1) memories.
SOC_MEM=${SOC_MEM:-beh}
VCS_EXTRA=""; [ "$SOC_MEM" = t28 ] && VCS_EXTRA="+define+MAGPIE_SOC_T28MEM"
# SOC_VCS_EXTRA: extra VCS options, e.g. -pvalue+tb_magpie_soc.dut.MEM_FASTPATH=1 (use a separate -o)
VCS_EXTRA="$VCS_EXTRA ${SOC_VCS_EXTRA:-}"
CHECKER_FILES=""; [ "${SRAM_CHECKER:-1}" = 1 ] && CHECKER_FILES="dv/common/checkers/sram_proto_checker.sv dv/soc/sram_checker_bind.sv"
RUNARGS=""
# MEM_ECC=1: SEC-DED memories (needs SOC_MEM=t28). The SRAM models start with
# no valid codewords (+ecc_no_preload), so the firmware boot clear is exercised.
if [ "$ECC" = 1 ]; then
  [ "$SOC_MEM" = t28 ] || { echo "MEM_ECC=1 needs SOC_MEM=t28"; exit 2; }
  VCS_EXTRA="$VCS_EXTRA -pvalue+tb_magpie_soc.dut.MEM_ECC=1"; RUNARGS="+ecc_no_preload"
fi
SIMV="$WORK/simv_${SOC_MEM}_ecc${ECC}_check${SRAM_CHECKER:-1}"
# sw/sim/trace.sv adds an optional retire trace: rerun a case with +trace.
if [ ! -x "$SIMV" ] || [ -n "$(find soc/rtl dv/soc ip rtl sw/sim dv/common/checkers -newer "$SIMV" -name '*.*v' 2>/dev/null | head -1)" ]; then
  vcs -full64 -sverilog -timescale=1ns/1ps $VCS_EXTRA -f soc/rtl/magpie_soc.f $CHECKER_FILES dv/soc/tb_magpie_soc.sv \
      ip/periph/apb_spi/dv/spi_bfm.sv ip/periph/apb_i2c/dv/i2c_bfm.sv sw/sim/trace.sv \
      -top tb_magpie_soc -top sw_trace \
      -Mdir="$WORK/csrc_${SOC_MEM}_ecc$ECC" -o "$SIMV" -l "$WORK/vcs_$SOC_MEM.log" >"$WORK/vcs.stdout" 2>&1 \
    || { tail -40 "$WORK/vcs.stdout"; echo "VCS COMPILE FAILED"; exit 1; }
fi

for ex in "${EX[@]}"; do
  d="$WORK/run/$ex"; mkdir -p "$d"
  cp "$FW/$ex/$ex.hex" "$d/rom.hex"
  magpie_throttle; (cd "$d" && "$SIMV" +vcs+lic+wait $RUNARGS "+test=$ex" >sim.log 2>&1) &
  while (( $(jobs -rp | wc -l) >= JOBS )); do wait -n || true; done
done
wait
if [ "${SRAM_CHECKER:-1}" = 1 ] && grep -l "SRAM_CHECK \(address X\|write enable X\|byte enable X\|write data X\|read data X\|read data mismatch\|access during reset\|sampled input instability\)" "$WORK"/run/*/sim.log; then
  echo "SRAM checker failed" >&2
  exit 1
fi
FWDIR="$FW" "$PYTHON" sw/sim/summarize.py "$WORK" "$OUT" "${EX[@]}"
