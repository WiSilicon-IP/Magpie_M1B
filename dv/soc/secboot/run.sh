#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# Copyright (c) 2026 WiSilicon. All rights reserved.
# Magpie_M1B — see LICENSE for terms.
# Secure boot on the SoC (needs SECURE wiring in magpie_m1b_soc_top + FLASH_XIP).
# Cases: good image (PROD), tampered app, wrong key, rollback, DEV blank key.
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/../../.." && pwd); cd "$ROOT"
source flow/lib/env.sh >/dev/null 2>&1
export VCS_ARCH_OVERRIDE=linux
PY=/usr/bin/python3.12
J=dv/soc/secboot; W=$ROOT/build/secboot; mkdir -p $W
VEN=ip/periph/xip_qspi/dv/vendor/MX66U2G45GXRI54.v
[ -f "$VEN" ] || { echo "vendor model missing: run ip/periph/xip_qspi/dv/run_unit.sh once"; exit 2; }
make -s -C sw/secboot rom OUT=$W >/dev/null || exit 1
cp $W/secboot.hex $W/secboot.hex.tmp && mv $W/secboot.hex.tmp $W/secboot.hex
CC="riscv64-unknown-elf-gcc -march=rv32imc_zicsr_zifencei -mabi=ilp32 -nostdlib -nostartfiles -ffreestanding -Os -msmall-data-limit=0"
$CC ${SB_APP_CFLAGS:-} -Wl,-T,$J/sb_app.lds -o $W/sb_app.elf $J/sb_app.c || exit 1
riscv64-unknown-elf-objcopy -O binary -j .text $W/sb_app.elf $W/sb_app.bin
if [ ! -x $W/simv ] || [ -n "$(find soc/rtl ip/sys/soc_sec/rtl rtl/soc $J/tb_soc_secboot.sv -newer $W/simv 2>/dev/null | head -1)" ]; then
  vcs -full64 -sverilog -q -timescale=1ns/1ps ${SB_VCS_EXTRA:-} -f soc/rtl/magpie_soc.f $VEN $J/tb_soc_secboot.sv -top tb_soc_secboot \
      -Mdir=$W/csrc -o $W/simv -l $W/vcs.log > /dev/null || { grep -A3 Error $W/vcs.log | head -20; exit 1; }
fi
$PY $J/run_cases.py $W
