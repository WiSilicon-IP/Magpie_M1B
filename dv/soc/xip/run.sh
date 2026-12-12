#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# Copyright (c) 2026 WiSilicon. All rights reserved.
# Magpie_M1B — see LICENSE for terms.
#
# SoC v2.0 XIP execution tests (FLASH_XIP=1, reset vector 0x3000_0000, no I-cache):
#   selftest : dv/soc/xip/xip_selftest.c  (constants/data from flash, counters)
#   coremark : CoreMark -O2 rv32imc, ITER iterations (default 1), linked at 0x3000_0000
#   CRC=1    : LINE_CRC build; boot from the ROM stub rom_crc.S (enables CRC_EN, jumps to flash),
#              image converted with ip/periph/xip_qspi/sw/xip_crc_image.py (HSR-XIP-03)
#   flashprog: xip_flashprog.c, direct-mode erase/program from SRAM while executing from flash (R7)
#   ICACHE=n : same tests with the XIP I-cache (ICACHE_BYTES = n, e.g. 16384); XIP_WORK = build dir
#   errinj   : CRC=1 ICACHE=n only; corrupts one stored line CRC, checks SAFETY_STAT[3]/[6], W1C, no allocation, zero-word trap (HSR-XIP-02/03)
# Usage: [CRC=1] [ICACHE=n] dv/soc/xip/run.sh [selftest|flashprog|coremark|all]
# Needs the Macronix vendor model (copied by ip/periph/xip_qspi/dv/run_unit.sh into
# ip/periph/xip_qspi/dv/vendor/, gitignored) and, for CoreMark, the benchmark harness
# ($COREMARK_HARNESS, default: the legacy phase_b0_benchmarks tree on D:).
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/../../.." && pwd); cd "$ROOT"
source flow/lib/env.sh >/dev/null 2>&1
export VCS_ARCH_OVERRIDE=linux
CRC=${CRC:-0}
# XIP_VCS_EXTRA: extra VCS options, e.g. "-pvalue+tb_soc_xip.dut.LOCKSTEP=1"
ICACHE=${ICACHE:-0}   # ICACHE=<bytes>: build with the XIP I-cache (magpie_m1b_soc_top ICACHE_BYTES)
J=$ROOT/dv/soc/xip; W=${XIP_WORK:-$ROOT/build/xip/soc$([ "$CRC" = 1 ] && echo _crc)$([ "$ICACHE" != 0 ] && echo _ic$ICACHE)}; mkdir -p $W
WHAT=${1:-all}
VEN=$ROOT/ip/periph/xip_qspi/dv/vendor/MX66U2G45GXRI54.v
[ -f "$VEN" ] || { echo "vendor model missing: run ip/periph/xip_qspi/dv/run_unit.sh once"; exit 2; }
CC="riscv64-unknown-elf-gcc -march=rv32imc_zicsr_zifencei -mabi=ilp32 -nostdlib -nostartfiles -ffreestanding"

tohex() {   # elf -> hex of 32-bit little-endian words from 0x3000_0000
  riscv64-unknown-elf-objcopy -O binary "$1" "$1.bin"
  /usr/bin/python3.12 - "$1.bin" "$2" <<'PY'
import sys, struct
b = open(sys.argv[1], "rb").read(); b += b"\0" * (-len(b) % 4)
open(sys.argv[2], "w").write("\n".join(f"{w:08x}" for (w,) in struct.iter_unpack("<I", b)) + "\n")
print("image bytes", len(b))
PY
  if [ "$CRC" = 1 ]; then
    /usr/bin/python3.12 $ROOT/ip/periph/xip_qspi/sw/xip_crc_image.py "$1.bin" "$2" --hex
  fi
}

# ---- build the SoC testbench once
if [ "$(cat $W/vcs_extra 2>/dev/null)" != "${XIP_VCS_EXTRA:-}" ]; then rm -f $W/simv; fi
if [ ! -x $W/simv ] || [ -n "$(find soc/rtl ip/periph/xip_qspi/rtl $J/tb_soc_xip.sv -newer $W/simv 2>/dev/null | head -1)" ]; then
  magpie_throttle 2>/dev/null || true
  vcs -full64 -sverilog -q -timescale=1ns/1ps -f soc/rtl/magpie_soc.f $VEN $J/tb_soc_xip.sv -top tb_soc_xip -pvalue+tb_soc_xip.CRC=$CRC -pvalue+tb_soc_xip.dut.ICACHE_BYTES=$ICACHE ${XIP_VCS_EXTRA:-} \
      -Mdir=$W/csrc -o $W/simv -l $W/vcs.log > /dev/null || { tail -30 $W/vcs.log; exit 1; }
  printf '%s' "${XIP_VCS_EXTRA:-}" > $W/vcs_extra
fi

if [ "$CRC" = 1 ]; then
  $CC -Wl,-Ttext=0 -o $W/rom_crc.elf $J/rom_crc.S || exit 1
  riscv64-unknown-elf-objcopy -O binary $W/rom_crc.elf $W/rom_crc.bin
  od -An -tx4 -v -w4 $W/rom_crc.bin | tr -d " " > $W/rom_crc.hex   # 32-bit words for soc_mem
fi
rc=0
run_img() {   # tag hex
  ( cd $W && ./simv +vcs+lic+wait +IMG=$2 ${SIMARGS:-} -l $W/$1.log > /dev/null 2>&1 )
  grep -a -E "TB:|XIP|mismatches|M1_BENCH|CoreMark|Iterations|crcfinal|Correct|Errors|SOC_XIP" $W/$1.log | cut -c1-200
  if grep -q -E "\*ERROR\*|Timing violation" $W/$1.log; then echo "$1: VENDOR MODEL COMPLAINT"; rc=1; fi
  grep -q "SOC_XIP DONE" $W/$1.log || rc=1
}

if [ "$WHAT" = selftest ] || [ "$WHAT" = all ]; then
  $CC -O2 -Wl,-T,$J/link_xip.lds -o $W/selftest.elf $J/crt0_xip.S $J/xip_selftest.c -lgcc || exit 1
  tohex $W/selftest.elf $W/selftest.hex
  run_img selftest $W/selftest.hex
  grep -q "XIP_SELFTEST PASS" $W/selftest.log || rc=1
fi

if { [ "$WHAT" = flashprog ] || [ "$WHAT" = all ]; } && [ "$CRC" != 1 ]; then
  $CC -O2 -Wl,-T,$J/link_xip.lds -o $W/flashprog.elf $J/crt0_xip.S $J/xip_flashprog.c -lgcc || exit 1
  tohex $W/flashprog.elf $W/flashprog.hex
  run_img flashprog $W/flashprog.hex
  grep -q "XIP_FLASHPROG PASS" $W/flashprog.log || rc=1
fi

# errinj: refill-error injection, needs CRC=1 ICACHE=<bytes> (HSR-XIP-02/03). The tb corrupts the stored
# CRC of the flash line holding `victim`; the I-cache refill gets an error response (zero words).
if [ "$WHAT" = errinj ] || { [ "$WHAT" = all ] && [ "$CRC" = 1 ] && [ "$ICACHE" != 0 ]; }; then
  [ "$CRC" = 1 ] && [ "$ICACHE" != 0 ] || { echo "errinj needs CRC=1 ICACHE=<bytes>"; exit 2; }
  $CC -O2 -Wl,-T,$J/link_xip.lds -o $W/errinj.elf $J/crt0_xip.S $J/xip_errinj.c -lgcc || exit 1
  VADDR=$(riscv64-unknown-elf-nm $W/errinj.elf | awk '$3=="victim"{print $1}')
  VLINE=$(( (0x$VADDR - 0x30000000) / 32 ))
  tohex $W/errinj.elf $W/errinj.hex
  SIMARGS="+BADLINE=$VLINE +VICTIM=$VADDR" run_img errinj $W/errinj.hex
  grep -q "XIP_ERRINJ PASS" $W/errinj.log || rc=1
  # never allocated: every fetch of the victim line (the core fetches ahead of the trap, so several per
  # call) is a miss -> one refill burst and one pulse of each event per fetch: counts equal and >= 2
  /usr/bin/python3.12 - $W/errinj.log <<'PY' || rc=1
import re, sys
m = re.search(r"SOC_XIP_ERRCNT victim_refills=(\d+) ic_safety=(\d+) xip_ierr=(\d+)", open(sys.argv[1], errors="replace").read())
ok = bool(m) and int(m[1]) == int(m[2]) == int(m[3]) >= 2
print("errinj counts:", m[0] if m else "missing", "OK" if ok else "BAD")
sys.exit(0 if ok else 1)
PY
fi

if [ "$WHAT" = coremark ] || [ "$WHAT" = all ]; then
  LEG=${COREMARK_HARNESS:?set COREMARK_HARNESS to the directory holding coremark/ and port_m1/}
  CM=$LEG/coremark; PORT=$LEG/port_m1; ITER=${ITER:-1}
  $CC -O2 -I$CM -I$PORT -DITERATIONS=$ITER -DCOMPILER_FLAGS='"-O2 rv32imc XIP"' -DPERFORMANCE_RUN=1 -DTOTAL_DATA_SIZE=2000 \
    -Wl,-Bstatic,-T,$J/link_xip.lds,--strip-debug -o $W/coremark.elf $J/crt0_xip.S \
    $CM/core_main.c $CM/core_list_join.c $CM/core_matrix.c $CM/core_state.c $CM/core_util.c $PORT/core_portme.c $PORT/ee_printf.c -lgcc || exit 1
  riscv64-unknown-elf-size $W/coremark.elf
  tohex $W/coremark.elf $W/coremark.hex
  run_img coremark $W/coremark.hex
  grep -a -q "Correct operation validated" $W/coremark.log || rc=1
fi
[ $rc = 0 ] && echo "SOC_XIP_RESULT: PASS" || echo "SOC_XIP_RESULT: FAIL"
exit $rc
