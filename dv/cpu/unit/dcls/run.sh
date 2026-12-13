#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
set -eo pipefail
cd "$(dirname "$0")/../../../.."
source flow/lib/env.sh
out=$(realpath -m "${DV10_WORK:-build/dv10}")
mkdir -p "$out"
export TMPDIR="$out"
vcs -full64 -sverilog -q -timescale=1ns/1ps -f rtl/filelist.f dv/cpu/unit/dcls/guard.sv dv/cpu/unit/dcls/tb.sv \
    -top tb -Mdir="$out/csrc" -o "$out/simv" >"$out/build.log" 2>&1
cd "$out"
./simv -no_save | tee sim.log
grep -qx 'DV10 PASS' sim.log
"${DV_PYTHON:-python3.12}" "$MAGPIE_ROOT/dv/cpu/unit/dcls/check.py" sim.log >latency.csv
