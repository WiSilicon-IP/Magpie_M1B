#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
set -euo pipefail
fetch_opts=()
files=rtl/core.f
case ${DCLS_OFFSET:-0} in
    0) ;;
    1|2|3) files=rtl/filelist.f; fetch_opts+=("+define+M1B_CM_DCLS=$DCLS_OFFSET") ;;
    *) echo "Invalid DCLS_OFFSET" >&2; exit 2 ;;
esac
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
if [[ $csel == 1 && ${ISSUE_WIDTH:-1} != 2 ]]; then
    echo "Y_CARRY_SELECT requires ISSUE_WIDTH=2" >&2
    exit 2
fi
if [[ ( $pipe_bp == 1 || $sparse == 1 ) && ${FETCH64:-0} != 1 && ${ISSUE_WIDTH:-1} != 2 ]]; then
    echo "PIPELINED_BTB and IBUF_SPARSE require FETCH64=1" >&2
    exit 2
fi
rf_latch=${RF_LATCH:-0}
ibuf_latch=${IBUF_LATCH:-0}
[[ $rf_latch$ibuf_latch =~ ^[01][01]$ ]] || { echo "RF_LATCH and IBUF_LATCH must be 0 or 1" >&2; exit 2; }
if [[ $ibuf_latch == 1 && ${FETCH64:-0} != 1 && ${ISSUE_WIDTH:-1} != 2 ]]; then
    echo "IBUF_LATCH requires FETCH64=1" >&2
    exit 2
fi
case ${BUS_ERR_EN:-0} in
    0) ;;
    1) fetch_opts+=(+define+M1B_BUS_ERR) ;;
    *) echo "BUS_ERR_EN must be 0 or 1" >&2; exit 2 ;;
esac
if [[ ${ISSUE_WIDTH:-1} == 2 ]]; then
    export FETCH64=1
    fetch_opts+=(+define+M1B_DUAL)
fi
sim_opts=()
if [[ ${TRACE_WINDOW:-0} == 1 ]]; then sim_opts+=(+TRACE_WINDOW); fi
if [[ ${FETCH64:-0} == 1 ]]; then fetch_opts+=(+define+M1B_FETCH64); fi
root=$(cd "$(dirname "$0")/../.." && pwd -P)
work=$(realpath -m "${1:-$root/build/perf}")
roms=$(realpath -m "${COREMARK_ROMS:-$root/build/roms}")
cd "$root"
source flow/lib/env.sh
mkdir -p "$work"
for tag in o2 ibex; do
    test -s "$roms/$tag/rom.hex" || { echo "Missing $roms/$tag/rom.hex" >&2; exit 2; }
done
vcs -full64 "${fetch_opts[@]}" -sverilog -q -timescale=1ns/1ps -f "$files" dv/perf/tb_m1b_cm.sv \
    -top tb_m1b_cm "-pvalue+tb_m1b_cm.RF_LATCH=$rf_latch" "-pvalue+tb_m1b_cm.IBUF_LATCH=$ibuf_latch" \
    "-pvalue+tb_m1b_cm.Y_CARRY_SELECT=$csel" "-pvalue+tb_m1b_cm.PIPELINED_BTB=$pipe_bp" \
        "-pvalue+tb_m1b_cm.MUL_FAST_WB=$fast_wb" "-pvalue+tb_m1b_cm.IBUF_SPARSE=$sparse" "-pvalue+tb_m1b_cm.DBG_PARALLEL=$parallel_dbg" "-pvalue+tb_m1b_cm.INSTRET_FAST=$fast_instret" \
        "-pvalue+tb_m1b_cm.TRIGGER_EARLY=$trigger_early" "-pvalue+tb_m1b_cm.STALL_PARALLEL=$stall_parallel" -Mdir="$work/csrc" -o "$work/simv" -l "$work/build.log"
for tag in o2 ibex; do
    mkdir -p "$work/$tag"
    cp "$roms/$tag/rom.hex" "$work/$tag/rom.hex"
    (cd "$work/$tag" && "$work/simv" +vcs+lic+wait "${sim_opts[@]}" >sim.log 2>&1)
    log="$work/$tag/sim.log"
    grep -aqE 'M1B_CM +DONE' "$log"
    grep -aqE 'crcfinal +: 0x9f95' "$log"
    ticks=$(awk '/Total ticks/{print $NF}' "$log")
    [[ "$ticks" =~ ^[1-9][0-9]*$ ]]
    limit=1299499; [[ $tag == ibex ]] && limit=1192339
    echo "$tag bus_error=${BUS_ERR_EN:-0} ticks=$ticks CRC=0x9f95 baseline=$limit"
    if [[ ${FETCH64:-0} == 1 ]]; then
        grep -a SUPPLY "$log"
        grep -a ISSUE "$log"
        if [[ ${ISSUE_WIDTH:-1} == 2 ]]; then
            grep -aqE 'ISSUE width=2 first=[0-9]+ second=[1-9]' "$log"
        fi
    fi
    if [[ ${DCLS_OFFSET:-0} != 0 ]]; then continue; fi
    (( ticks <= limit )) || { echo "Throughput regression" >&2; exit 1; }
done
