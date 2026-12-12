#!/usr/bin/env bash
# Build the m1b lockstep simulators for the M1A Spike lockstep flow (dv/cpu/regress/run_regression.py):
# <work>/simv_directed (= simv_random, random runs add +RANDOM_TB) and <work>/simv_arch (riscv-arch-test).
#   build_lockstep.sh <work>
set -euo pipefail
fetch_opts=()
if [[ ${ISSUE_WIDTH:-1} == 2 ]]; then
    export FETCH64=1
    fetch_opts+=(+define+M1B_DUAL)
fi
if [[ ${FETCH64:-0} == 1 ]]; then fetch_opts+=(+define+M1B_FETCH64); fi
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)   # repo root (works in any worktree)
W=$(realpath -m "${1:?work dir}"); mkdir -p "$W"
cd "$ROOT" && source flow/lib/env.sh >/dev/null 2>&1
vcs -full64 "${fetch_opts[@]}" -sverilog -q -timescale=1ns/1ns +lint=TFIPC-L -f rtl/core.f dv/cpu/tb_m1b_lockstep.sv \
    -top tb_m1b_lockstep -Mdir="$W/csrc" -o "$W/simv_directed" -l "$W/build.log"
ln -sf simv_directed "$W/simv_random"; ln -sfn simv_directed.daidir "$W/simv_random.daidir"
vcs -full64 "${fetch_opts[@]}" -sverilog -q -timescale=1ns/1ns -f rtl/core.f dv/cpu/tb_m1b_archtest.sv \
    -top tb_m1b_archtest -Mdir="$W/csrc_arch" -o "$W/simv_arch" -l "$W/build_arch.log"
echo "built $W/simv_directed $W/simv_arch"
