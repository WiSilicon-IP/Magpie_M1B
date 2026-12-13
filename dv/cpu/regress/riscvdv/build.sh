#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
set -eo pipefail
cd "$(dirname "$0")/../../../.."
export M1B_RISCV_DV=1 FETCH64=1 RF_LATCH=1 IBUF_LATCH=1 PIPELINED_BTB=1 MUL_FAST_WB=1 IBUF_SPARSE=1
export DBG_PARALLEL=1 INSTRET_FAST=1 TRIGGER_EARLY=1 STALL_PARALLEL=1
work=${RISCVDV_WORK:-$PWD/build/riscvdv}
work=$(realpath -m "$work")
for width in ${DV_WIDTHS:-1 2}; do
    mkdir -p "$work/${DV_PREFIX:-rtl}$width"
    TMPDIR="$work/${DV_PREFIX:-rtl}$width" ISSUE_WIDTH=$width Y_CARRY_SELECT=$((width-1)) \
        bash dv/scripts/build_lockstep.sh "$work/${DV_PREFIX:-rtl}$width" >"$work/${DV_PREFIX:-rtl}$width/vcs.log" 2>&1
done
