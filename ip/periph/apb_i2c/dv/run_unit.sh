#!/bin/bash
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# Copyright (c) 2026 WiSilicon. All rights reserved.
# Magpie_M1A — see LICENSE for terms.
# Usage: ip/periph/apb_i2c/dv/run_unit.sh [extra vcs args]
# Builds and runs the unit testbench ip/periph/<ip>/dv/tb_<ip>.sv with VCS.
set -e
IP=apb_i2c
ROOT=$(cd "$(dirname "$0")/../../../.." && pwd)
export IP_DIR=$ROOT/ip/periph/$IP
[ -f "$ROOT/flow/lib/env.sh" ] && source "$ROOT/flow/lib/env.sh" >/dev/null 2>&1 || true
W=$IP_DIR/work; mkdir -p $W; cd $W
# APB BFM: dv/ip/common/apb_if.sv (from lane/tbref until merged)
APBIF=$ROOT/dv/ip/common
if [ ! -f $APBIF/apb_if.sv ]; then
  git -C $ROOT show lane/tbref:dv/ip/common/apb_if.sv > $W/apb_if.sv; APBIF=$W
fi
sed "s#^#$ROOT/#" $IP_DIR/rtl/$IP.f > $W/files.f
vcs -full64 -sverilog -timescale=1ns/1ps +lint=TFIPC-L -q \
    -f $W/files.f $ROOT/ip/bus/axi2apb/sva/apb4_checker.sv $IP_DIR/dv/*_bfm.sv $IP_DIR/dv/tb_$IP.sv \
    +incdir+$APBIF +incdir+$IP_DIR/dv -top tb_$IP -cm line+cond+fsm+tgl+branch -cm_hier $IP_DIR/dv/cov_hier.cfg \
    -l compile.log -o simv "$@" > /dev/null
magpie_throttle
./simv +vcs+lic+wait -cm line+cond+fsm+tgl+branch -l sim.log > /dev/null
grep -E "TB_RESULT|FAIL" sim.log | head -40
grep -q "^TB_RESULT: PASS apb_i2c" sim.log
! grep -q "FAIL" sim.log
