#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# Copyright (c) 2026 WiSilicon. All rights reserved.
# Magpie_M1B — see LICENSE for terms.
#
# Unit test of soc/rtl/soc_mem_fastpath.v: random fetch / data / AXI-entry traffic on
# sync-read, combinational-read and SEC-DED memories, with and without FETCH_REG.
#   dv/soc/unit/run_fastpath.sh [workdir]
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/../../.." && pwd); cd "$ROOT"
source flow/lib/env.sh
OUT=${1:-$ROOT/build/sim/soc_fastpath_unit}; mkdir -p "$OUT"
/usr/bin/python3.12 - "$OUT" <<'PY'
import random, sys
random.seed(20261127)
for name, n in (("rom.hex", 256), ("ram.hex", 1024)):
    open(f"{sys.argv[1]}/{name}", "w").write("\n".join(f"{random.getrandbits(32):08x}" for _ in range(n)) + "\n")
PY
sed "s#^\([a-z]\)#$ROOT/\1#; s#-f #-f $ROOT/#" ip/sys/soc_mem/rtl/soc_mem_t28.f > "$OUT/mem.f"
status=0
for cfg in "t28 " "lat0 +define+FP_LAT0" "ecc +define+FP_ECC"; do set -- $cfg; tag=$1; def=${2:-}
  for fr in 0 1; do
    n=${tag}_fr$fr; magpie_throttle
    ( cd "$OUT" && vcs -full64 -sverilog -q -timescale=1ns/1ps $def -pvalue+fastpath_tb.FETCH_REG=$fr \
        "$ROOT/soc/rtl/soc_mem.v" -f "$OUT/mem.f" "$ROOT/soc/rtl/soc_mem_fastpath.v" "$ROOT/dv/soc/unit/fastpath_tb.sv" \
        -top fastpath_tb -Mdir="$OUT/csrc_$n" -o "$OUT/simv_$n" > "$OUT/vcs_$n.log" 2>&1 \
      && "$OUT/simv_$n" +vcs+lic+wait +ntb_random_seed=7 > "$OUT/$n.log" 2>&1 )
    if grep -q "^PASS" "$OUT/$n.log" 2>/dev/null && ! grep -q "FAIL\|FASTPATH_CHECK" "$OUT/$n.log"; then
      echo "PASS $n  $(grep -h STATS "$OUT/$n.log" | head -1 | cut -c7-)"
    else echo "FAIL $n"; grep -h "Error\|FAIL\|FASTPATH_CHECK" "$OUT/vcs_$n.log" "$OUT/$n.log" 2>/dev/null | head -5; status=1; fi
  done
done
exit $status
