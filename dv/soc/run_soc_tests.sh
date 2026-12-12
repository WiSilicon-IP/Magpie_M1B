#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# Copyright (c) 2026 WiSilicon. All rights reserved.
# Magpie_M1B — see LICENSE for terms.
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
cd "$ROOT"
source flow/lib/env.sh
# SOC_MEM=t28 -> MEM_READ_LATENCY=1 with ip/sys/soc_mem banked sync-read memories
SOC_MEM=${SOC_MEM:-beh}
WORK="${SOC_WORK:-$ROOT/build/sim/soc_tests_$SOC_MEM}"
VCS_EXTRA=""; [ "$SOC_MEM" = t28 ] && VCS_EXTRA="+define+MAGPIE_SOC_T28MEM"
CHECKER_FILES=""; [ "${SRAM_CHECKER:-1}" = 1 ] && CHECKER_FILES="dv/common/checkers/sram_proto_checker.sv dv/soc/sram_checker_bind.sv"
VCS_EXTRA="$VCS_EXTRA ${SOC_VCS_EXTRA:-}"
MAGPIE_JOBS=${MAGPIE_JOBS_OVERRIDE:-2}
mkdir -p "$WORK"
make -C sw/tests -j12 OUT="$WORK/fw" >"$WORK/build.log" 2>&1 || { cat "$WORK/build.log"; exit 1; }
vcs -full64 -sverilog -timescale=1ns/1ps -f soc/rtl/magpie_soc.f $CHECKER_FILES dv/soc/tb_magpie_soc.sv ip/periph/apb_spi/dv/spi_bfm.sv ip/periph/apb_i2c/dv/i2c_bfm.sv $VCS_EXTRA -top tb_magpie_soc -Mdir="$WORK/csrc" -o "$WORK/simv" -l "$WORK/vcs.log" >"$WORK/vcs.stdout" 2>&1 || { cat "$WORK/vcs.stdout"; exit 1; }
for test in ${SOC_TESTS:-boot_sram uart_tx uart_loop gpio timer wdt clint bus_errors plic_level spi i2c can sysctl wfi_clock safety safety_cfg wdt_safety}; do
  mkdir -p "$WORK/$test"
  cp "$WORK/fw/$test.hex" "$WORK/$test/rom.hex"
  magpie_throttle; (cd "$WORK/$test" && "$WORK/simv" +vcs+lic+wait "+test=$test" >sim.log 2>&1) &
  while (( $(jobs -rp | wc -l) >= MAGPIE_JOBS )); do wait -n || true; done
done
wait
if [ "${SRAM_CHECKER:-1}" = 1 ] && grep -l "SRAM_CHECK \(address X\|write enable X\|byte enable X\|write data X\|read data X\|read data mismatch\|access during reset\|sampled input instability\)" "$WORK"/*/sim.log; then
  echo "SRAM checker failed" >&2
  exit 1
fi
/usr/bin/python3.12 dv/soc/summarize.py "$WORK" "$WORK"
