#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# Copyright (c) 2026 WiSilicon. All rights reserved.
# Magpie_M1A — see LICENSE for terms.
# soc_sec unit tests (VCS). Usage: ip/sys/soc_sec/dv/run.sh [test...]
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/../../../.." && pwd)
cd "$ROOT"
source flow/lib/env.sh
export VCS_ARCH_OVERRIDE=linux
D=ip/sys/soc_sec
WORK="${SEC_WORK:-$ROOT/flow/sim/work/soc_sec}"
TESTS=${*:-sha256_core soc_sec dm_auth dm_auth0}
rc=0
for t in $TESTS; do
  W="$WORK/$t"; mkdir -p "$W"
  case $t in
    sha256_core)
      /usr/bin/python3.12 $D/dv/gen_sha_vectors.py "$W/sha_vectors.hex"
      SRC="$D/rtl/sha256_core.v $D/dv/tb_sha256_core.sv"; TOP=tb_sha256_core ;;
    soc_sec)
      /usr/bin/python3.12 $D/dv/gen_sha_vectors.py "$W/sha_vectors.hex"
      BFM=dv/ip/common/apb_if.sv
      [ -f "$BFM" ] || { git show lane/tbref:testbench/common/apb_if.sv > "$W/apb_if.sv"; BFM="$W/apb_if.sv"; }
      SRC="$BFM -f $D/rtl/soc_sec.f +incdir+$D/dv $D/dv/tb_soc_sec.sv"; TOP=tb_soc_sec ;;
    dm_auth|dm_auth0)
      DEF=""; [ $t = dm_auth0 ] && DEF="+define+AUTH0"
      SRC="$DEF soc/rtl/dm.v soc/rtl/dtm.v -f $D/rtl/soc_sec.f $D/dv/tb_dm_auth.sv"; TOP=tb_dm_auth ;;
    *) echo "unknown test $t"; rc=1; continue ;;
  esac
  vcs -full64 -sverilog -timescale=1ns/1ps $SRC -top $TOP -Mdir="$W/csrc" -o "$W/simv" -l "$W/vcs.log" >"$W/vcs.stdout" 2>&1 \
    || { tail -30 "$W/vcs.log"; rc=1; continue; }
  (cd "$W" && ./simv +vcs+lic+wait >sim.log 2>&1)
  if grep -q "PASS" "$W/sim.log" && ! grep -q "FAIL" "$W/sim.log"; then
    grep "PASS" "$W/sim.log"
  else
    echo "FAIL $t (see $W/sim.log)"; grep FAIL "$W/sim.log" | head; rc=1
  fi
done
exit $rc
