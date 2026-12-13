#!/usr/bin/env bash
# Build the m1b lockstep simulators for the M1A Spike lockstep flow (dv/cpu/regress/run_regression.py):
# <work>/simv_directed (= simv_random, random runs add +RANDOM_TB) and <work>/simv_arch (riscv-arch-test).
#   build_lockstep.sh <work>
set -euo pipefail
fetch_opts=()
main_files=rtl/core.f
if [[ ${M1B_PAIR_DCLS:-0} == 1 ]]; then
    [[ ${M1B_FAULT78:-0} == 1 && ${M1B_EVENTS:-0} == 1 && ${M1B_STRESS:-0} == 1 ]] || exit 2
    fetch_opts+=(+define+M1B_PAIR_DCLS)
    main_files=rtl/filelist.f
fi
if [[ ${M1B_RISCV_DV:-0} == 1 ]]; then fetch_opts+=(+define+M1B_RISCV_DV); fi
if [[ ${M1B_STRESS:-0} == 1 ]]; then fetch_opts+=(+define+M1B_STRESS +incdir+dv/cpu/regress/riscvdv); fi
if [[ ${M1B_EVENTS:-0} == 1 ]]; then fetch_opts+=(+define+M1B_EVENTS); fi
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
if [[ ${ISSUE_WIDTH:-1} == 2 ]]; then
    export FETCH64=1
    fetch_opts+=(+define+M1B_DUAL)
fi
if [[ ${FETCH64:-0} == 1 ]]; then fetch_opts+=(+define+M1B_FETCH64); fi
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)   # repo root (works in any worktree)
W=$(realpath -m "${1:?work dir}"); mkdir -p "$W"
if [[ ${M1B_FAULT78:-0} == 1 ]]; then
    fetch_opts+=(+define+M1B_FAULT78)
fi
if [[ ${M1B_BATCH:-0} == 1 || ${M1B_FAULT78:-0} == 1 ]]; then
    if [[ ${M1B_BATCH:-0} == 1 ]]; then
        fetch_opts+=(+define+M1B_BATCH)
    fi
    if [[ ${DV_PREFIX:-} == pmp ]]; then fetch_opts+=(+define+M1B_BATCH_PMP); fi
    if [[ -n ${DV_CM:-} ]]; then
        fetch_opts+=(-cm "$DV_CM" -cm_dir "$W/design.vdb" -cm_hier dv/cpu/regress/riscvdv/core.hier)
    fi
fi
cd "$ROOT" && source flow/lib/env.sh >/dev/null 2>&1
vcs -full64 "${fetch_opts[@]}" -sverilog -q -timescale=1ns/1ns +lint=TFIPC-L -f "$main_files" dv/cpu/tb_m1b_lockstep.sv \
    -top tb_m1b_lockstep "-pvalue+tb_m1b_lockstep.RF_LATCH=$rf_latch" "-pvalue+tb_m1b_lockstep.IBUF_LATCH=$ibuf_latch" \
    "-pvalue+tb_m1b_lockstep.Y_CARRY_SELECT=$csel" "-pvalue+tb_m1b_lockstep.PIPELINED_BTB=$pipe_bp" \
        "-pvalue+tb_m1b_lockstep.MUL_FAST_WB=$fast_wb" "-pvalue+tb_m1b_lockstep.IBUF_SPARSE=$sparse" "-pvalue+tb_m1b_lockstep.DBG_PARALLEL=$parallel_dbg" "-pvalue+tb_m1b_lockstep.INSTRET_FAST=$fast_instret" \
        "-pvalue+tb_m1b_lockstep.TRIGGER_EARLY=$trigger_early" "-pvalue+tb_m1b_lockstep.STALL_PARALLEL=$stall_parallel" -Mdir="$W/csrc" -o "$W/simv_directed" -l "$W/build.log"
ln -sf simv_directed "$W/simv_random"; ln -sfn simv_directed.daidir "$W/simv_random.daidir"
if [[ ${M1B_RISCV_DV:-0} == 1 ]]; then exit 0; fi
vcs -full64 "${fetch_opts[@]}" -sverilog -q -timescale=1ns/1ns -f rtl/core.f dv/cpu/tb_m1b_archtest.sv \
    -top tb_m1b_archtest "-pvalue+tb_m1b_archtest.RF_LATCH=$rf_latch" "-pvalue+tb_m1b_archtest.IBUF_LATCH=$ibuf_latch" \
    "-pvalue+tb_m1b_archtest.Y_CARRY_SELECT=$csel" "-pvalue+tb_m1b_archtest.PIPELINED_BTB=$pipe_bp" \
        "-pvalue+tb_m1b_archtest.MUL_FAST_WB=$fast_wb" "-pvalue+tb_m1b_archtest.IBUF_SPARSE=$sparse" "-pvalue+tb_m1b_archtest.DBG_PARALLEL=$parallel_dbg" "-pvalue+tb_m1b_archtest.INSTRET_FAST=$fast_instret" \
        "-pvalue+tb_m1b_archtest.TRIGGER_EARLY=$trigger_early" "-pvalue+tb_m1b_archtest.STALL_PARALLEL=$stall_parallel" -Mdir="$W/csrc_arch" -o "$W/simv_arch" -l "$W/build_arch.log"
echo "built $W/simv_directed $W/simv_arch"
