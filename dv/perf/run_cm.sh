#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
set -euo pipefail
fetch_opts=()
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
vcs -full64 "${fetch_opts[@]}" -sverilog -q -timescale=1ns/1ps -f rtl/core.f dv/perf/tb_m1b_cm.sv \
    -top tb_m1b_cm -Mdir="$work/csrc" -o "$work/simv" -l "$work/build.log"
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
    (( ticks <= limit )) || { echo "Throughput regression" >&2; exit 1; }
done
