#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# Copyright (c) 2026 WiSilicon. All rights reserved.
# Magpie_M1B — see LICENSE for terms.
#
# Unit test of soc/rtl/soc_icache.v (XIP instruction cache): random fetch traffic against a
# flash model, with direct-command mode, invalidation, parity error injection and a stuck bit.
#   dv/soc/unit/run_icache.sh [workdir]
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/../../.." && pwd); cd "$ROOT"
source flow/lib/env.sh
OUT=${1:-$ROOT/build/sim/soc_icache_unit}; mkdir -p "$OUT"
status=0
#        tag        DIRECT PARITY MEMO NEXT_LINE BYTES
for cfg in "direct      1 1 8 1 1024" "wait        0 1 8 1 1024" "direct_nopar 1 0 8 1 1024" "wait_nopar  0 0 8 1 1024" \
           "memo1       1 1 1 0 1024" "memo2_nonl  1 1 2 0 1024" "memo16      1 1 16 1 4096" "tiny        1 1 4 1 128" \
           "tiny_wait   0 1 2 1 128"; do
  set -- $cfg; n=$1; magpie_throttle; rm -f "$OUT/$n.log" "$OUT/simv_$n"
  ( cd "$OUT" && vcs -full64 -sverilog -q -timescale=1ns/1ps +define+ICACHE_RAM_RANDOM \
      -pvalue+icache_tb.DIRECT=$2 -pvalue+icache_tb.PARITY=$3 -pvalue+icache_tb.MEMO=$4 -pvalue+icache_tb.NEXT_LINE=$5 -pvalue+icache_tb.BYTES=$6 \
      "$ROOT/rtl/axil_bridge.v" "$ROOT/soc/rtl/soc_icache.v" "$ROOT/dv/soc/unit/icache_tb.sv" \
      -top icache_tb -Mdir="$OUT/csrc_$n" -o "$OUT/simv_$n" > "$OUT/vcs_$n.log" 2>&1 \
    && "$OUT/simv_$n" +vcs+lic+wait +ntb_random_seed=11 > "$OUT/$n.log" 2>&1 )
  if grep -q "^PASS" "$OUT/$n.log" 2>/dev/null && ! grep -q "FAIL\|ICACHE_CHECK" "$OUT/$n.log"; then
    echo "PASS $n  $(grep -h STATS "$OUT/$n.log" | head -1 | cut -c7-)"
  else echo "FAIL $n"; grep -h "Error\|FAIL\|ICACHE_CHECK" "$OUT/vcs_$n.log" "$OUT/$n.log" 2>/dev/null | head -6; status=1; fi
done
exit $status
