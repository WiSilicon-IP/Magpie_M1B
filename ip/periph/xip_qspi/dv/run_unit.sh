#!/bin/bash
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# Copyright (c) 2026 WiSilicon. All rights reserved.
# Magpie_M1A — see LICENSE for terms.
#
# Usage: ip/periph/xip_qspi/dv/run_unit.sh [--cov] [extra vcs args]
# Unit test of xip_qspi against the Macronix MX66U2G45G vendor model, built twice:
# LINE_CRC=0 (T0-T13) and LINE_CRC=1 (T0-T13 with the check disabled + T14).
# The vendor model is copied into dv/vendor/ (gitignored, never committed or
# exported) from $XIP_VENDOR_SRC (the directory holding the vendor model).
set -e
IP=xip_qspi
ROOT=$(cd "$(dirname "$0")/../../../.." && pwd)
IPD=$ROOT/ip/periph/$IP
[ -f "$ROOT/flow/lib/env.sh" ] && source "$ROOT/flow/lib/env.sh" >/dev/null 2>&1 || true
export VCS_ARCH_OVERRIDE=linux
COV=""; if [ "$1" = "--cov" ]; then COV="-cm line+cond+fsm+tgl+branch"; shift; fi

SRC=${XIP_VENDOR_SRC:-}
VEN=$IPD/dv/vendor
if [ ! -f "$VEN/MX66U2G45GXRI54.v" ]; then
  [ -f "$SRC/MX66U2G45GXRI54.v" ] || { echo "vendor model not found in $SRC (set XIP_VENDOR_SRC)"; exit 2; }
  mkdir -p "$VEN"; cp -f "$SRC/MX66U2G45GXRI54.v" "$VEN/"
  ( cd "$VEN" && sha256sum MX66U2G45GXRI54.v > MANIFEST.sha256 )
fi

python3 $ROOT/ip/common/regs/regtool.py $IPD/regs/$IP.json > /dev/null
rc=0
for LC in 0 1; do
  W=$IPD/work/lc$LC; mkdir -p $W; cd $W
  sed "s#^#$ROOT/#" $IPD/rtl/$IP.f > files.f
  vcs -full64 -sverilog -timescale=1ns/1ps +lint=TFIPC-L -q -j4 \
      -f files.f $VEN/MX66U2G45GXRI54.v $ROOT/dv/ip/common/apb_if.sv $ROOT/ip/bus/axi_xbar/sva/axi4_checker.sv \
      $IPD/dv/tb_$IP.sv +incdir+$ROOT/dv/ip/common +incdir+$IPD/dv -top tb_$IP -pvalue+tb_$IP.LINE_CRC=$LC $COV \
      -l compile.log -o simv "$@" > /dev/null || { tail -30 compile.log; exit 1; }
  ./simv +vcs+lic+wait $COV -l sim.log > /dev/null || true
  echo "== LINE_CRC=$LC"
  grep -E "^T[0-9]+ |ERROR|TB_RESULT" sim.log | grep -v "^T4 SR\|^T4 after\|^T6 after" | head -60
  # vendor model complaints count as failures
  if grep -q -E "\*ERROR\*|Timing violation" sim.log; then
    echo "VENDOR_MODEL_COMPLAINTS:"; grep -E -B1 -A3 "\*ERROR\*|Timing violation" sim.log | head -30
    echo "TB_RESULT: FAIL (vendor model)"; rc=1
  fi
  grep -q "TB_RESULT: PASS" sim.log || rc=1
done
exit $rc
