#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# VCS functional matrix. Optional technology model and optional CoreMark.
set -euo pipefail
cd "$(dirname "$0")/../../../.."
source flow/lib/env.sh
work=$(realpath -m "${WORK:-$PWD/build/latch}")
roms=$(realpath -m "${COREMARK_ROMS:-$PWD/build/roms}")
mkdir -p "$work"
fast_wb=${MUL_FAST_WB:-0}
sparse=${IBUF_SPARSE:-0}
parallel_dbg=${DBG_PARALLEL:-0}
fast_instret=${INSTRET_FAST:-0}
trigger_early=${TRIGGER_EARLY:-0}
stall_parallel=${STALL_PARALLEL:-0}
[[ $trigger_early$stall_parallel =~ ^[01][01]$ ]] || { echo "Invalid TRIGGER_EARLY or STALL_PARALLEL" >&2; exit 2; }
[[ $parallel_dbg$fast_instret =~ ^[01][01]$ ]] || { echo "Invalid DBG_PARALLEL or INSTRET_FAST" >&2; exit 2; }
[[ $fast_wb$sparse =~ ^[01][01]$ ]] || { echo "Invalid MUL_FAST_WB or IBUF_SPARSE" >&2; exit 2; }
csel=${Y_CARRY_SELECT:-0}
pipe_bp=${PIPELINED_BTB:-0}
[[ $csel$pipe_bp =~ ^[01][01]$ ]] || { echo "Invalid Y_CARRY_SELECT or PIPELINED_BTB" >&2; exit 2; }
tech=()
if [[ -n ${M1B_ICG_CELL:-} ]]; then
    tech+=("+define+M1B_ICG_CELL=$M1B_ICG_CELL" "${M1B_CELL_MODEL:?Set M1B_CELL_MODEL to the ICG Verilog model}")
fi
run_case() {
    local top=$1 src=$2 rf=$3 ib=$4
    local dest="$work/$rf$ib/$top"
    mkdir -p "$dest"
    local params=()
    if [[ $top != tb_rf && $top != tb_ibuf ]]; then
        params+=("-pvalue+$top.Y_CARRY_SELECT=$csel" "-pvalue+$top.PIPELINED_BTB=$pipe_bp" \
        "-pvalue+$top.MUL_FAST_WB=$fast_wb" "-pvalue+$top.IBUF_SPARSE=$sparse" "-pvalue+$top.DBG_PARALLEL=$parallel_dbg" "-pvalue+$top.INSTRET_FAST=$fast_instret" \
        "-pvalue+$top.TRIGGER_EARLY=$trigger_early" "-pvalue+$top.STALL_PARALLEL=$stall_parallel")
        params+=("-pvalue+$top.RF_LATCH=$rf" "-pvalue+$top.IBUF_LATCH=$ib")
    fi
    vcs -full64 -sverilog -q -timescale=1ns/1ps +delay_mode_zero +nospecify +notimingcheck \
        +define+M1B_DUAL +define+M1B_FETCH64 "${params[@]}" -f rtl/core.f \
        soc/rtl/soc_ifetch64.v "${tech[@]}" "$src" -top "$top" \
        -Mdir="$dest/csrc" -o "$dest/simv" >"$dest/build.log" 2>&1
    if [[ $top == tb_m1b_cm ]]; then
        for image in ibex o2; do
            mkdir -p "$dest/$image"
            cp "$roms/$image/rom.hex" "$dest/$image/"
            (cd "$dest/$image"; ../simv >sim.log 2>&1)
            local log=$dest/$image/sim.log
            grep -aqE 'M1B_CM +DONE' "$log"
            grep -aqE 'crcfinal +: 0x9f95' "$log"
            local expected=956836
            if [[ $image == o2 ]]; then expected=1042124; fi
            if [[ $pipe_bp == 1 ]]; then
                expected=957599
                if [[ $image == o2 ]]; then expected=1040668; fi
            fi
            [[ $(awk '/Total ticks/{print $NF}' "$log") == "$expected" ]]
            echo "PASS RF=$rf IBUF=$ib $image cycles=$expected"
        done
    else
        (cd "$dest"; ./simv >sim.log 2>&1)
        grep PASS "$dest/sim.log"
    fi
}
run_case tb_rf dv/cpu/unit/latch/tb_rf.sv 1 0
run_case tb_ibuf dv/cpu/unit/latch/tb_ibuf.sv 0 1
for mode in 00 10 11 01; do
    rf=${mode:0:1}; ib=${mode:1:1}
    echo "Testing RF=$rf IBUF=$ib"
    run_case tb_dual dv/cpu/unit/dual/tb_dual.sv "$rf" "$ib"
    run_case tb_ifetch dv/cpu/unit/ifetch/tb_ifetch.sv "$rf" "$ib"
    if [[ ${COREMARK:-0} == 1 ]]; then
        run_case tb_m1b_cm dv/perf/tb_m1b_cm.sv "$rf" "$ib"
    fi
done
