#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# Copyright (c) 2026 WiSilicon. All rights reserved.
# Magpie_M1B — see LICENSE for terms.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/../../../.." && pwd)
cd "$ROOT"
source flow/lib/env.sh
OUT=${SRAM_SELFTEST_OUT:-"$ROOT/build/jobs/v1-sramchk/selftest"}
mkdir -p "$OUT"
vcs -full64 -sverilog -timescale=1ns/1ps dv/common/checkers/sram_proto_checker.sv dv/common/checkers/test/tb_sram_checker.sv -top tb_sram_checker -Mdir="$OUT/csrc" -o "$OUT/simv" -l "$OUT/vcs.log" >"$OUT/vcs.stdout" 2>&1
for test in clean address readx mismatch reset; do
  magpie_throttle
  "$OUT/simv" +vcs+lic+wait "+case=$test" >"$OUT/$test.log" 2>&1 || true
  case "$test" in
    clean) ! grep -q 'Error:' "$OUT/$test.log" ;;
    address) grep -q 'SRAM_CHECK address X' "$OUT/$test.log" ;;
    readx) grep -q 'SRAM_CHECK read data X' "$OUT/$test.log" ;;
    mismatch) grep -q 'SRAM_CHECK read data mismatch' "$OUT/$test.log" ;;
    reset) grep -q 'SRAM_CHECK access during reset' "$OUT/$test.log" ;;
  esac
  grep -q 'SRAM_CHECK_STATS' "$OUT/$test.log"
  echo "$test PASS"
done
