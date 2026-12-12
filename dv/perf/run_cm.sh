#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd -P)
work=$(realpath -m "${1:-$root/build/perf}")
roms=$(realpath -m "${COREMARK_ROMS:-$root/build/roms}")
cd "$root"
source flow/lib/env.sh
mkdir -p "$work"
for tag in o2 ibex; do
    test -s "$roms/$tag/rom.hex" || { echo "Missing $roms/$tag/rom.hex" >&2; exit 2; }
done
vcs -full64 -sverilog -q -timescale=1ns/1ps -f rtl/core.f dv/perf/tb_m1b_cm.sv \
    -top tb_m1b_cm -Mdir="$work/csrc" -o "$work/simv" -l "$work/build.log"
for tag in o2 ibex; do
    mkdir -p "$work/$tag"
    cp "$roms/$tag/rom.hex" "$work/$tag/rom.hex"
    (cd "$work/$tag" && "$work/simv" +vcs+lic+wait >sim.log 2>&1)
    log="$work/$tag/sim.log"
    grep -aqE 'M1B_CM +DONE' "$log"
    grep -aqE 'crcfinal +: 0x9f95' "$log"
    ticks=$(awk '/Total ticks/{print $NF}' "$log")
    [[ "$ticks" =~ ^[1-9][0-9]*$ ]]
    limit=1299499; [[ $tag == ibex ]] && limit=1192339
    echo "$tag ticks=$ticks CRC=0x9f95 baseline=$limit"
    (( ticks <= limit )) || { echo "Throughput regression" >&2; exit 1; }
done
