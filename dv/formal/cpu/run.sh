#!/usr/bin/env bash
set -euo pipefail

formal_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
root_dir=$(cd -- "$formal_dir/../../.." && pwd -P)   # repository root
workspace=${MAGPIE_WORKSPACE:-$HOME/project}   # tool install and write sandbox; override with MAGPIE_WORKSPACE
case "$formal_dir/" in
    "$workspace/"*) ;;
    *) echo "Formal directory must be inside $workspace" >&2; exit 2 ;;
esac
out_dir="$root_dir/build/formal/cpu"
if [[ $(realpath -m -- "$out_dir") != "$out_dir" ]]; then
    echo "Invalid output directory: $out_dir" >&2
    exit 2
fi
export PATH="${OSS_CAD_BIN:-$workspace/tools/oss/oss-cad-suite-20261126/bin}:$PATH"
mkdir -p -- "$out_dir"
run_dir=$(mktemp -d -- "$out_dir/run.XXXXXXXX")
mkdir -- "$run_dir/tmp"
export TMPDIR="$run_dir/tmp"
cd -- "$root_dir"

# Stage the core filelist once so each task checks the same RTL bytes.
mkdir -- "$run_dir/input"
cp -- rtl/core.f "$run_dir/input/"
declare -a sources=() includes=()
while read -r entry extra; do
    case "$entry" in
        ''|//*) continue ;;
        +incdir+*) includes+=("-I${entry#+incdir+}") ;;
        *.vh|*.v|*.sv)
            mkdir -p -- "$run_dir/input/$(dirname -- "$entry")"
            cp -- "$entry" "$run_dir/input/$entry"
            sources+=("$entry")
            ;;
        *) echo "Unsupported filelist entry: $entry" >&2; exit 2 ;;
    esac
done < "$run_dir/input/core.f"
cp -- "$formal_dir/fv_m1b.sv" "$formal_dir/fv_features.svh" "$run_dir/input/"
cd -- "$run_dir/input"
sha256sum core.f "${sources[@]}" fv_m1b.sv fv_features.svh > "$run_dir/input.sha256"

# Slang otherwise synthesizes shared static function argument/temporary nets
# across callers. These two modules use combinational functions with no
# persistent local state. Give each call its own locals in the tool copy.
mkdir -- "$run_dir/frontend"
for module in csr trigger; do
    sed -E '/^[[:space:]]*function[[:space:]]+(automatic|static)[[:space:]]/! s/^([[:space:]]*function[[:space:]]+)/\1automatic /' \
        "rtl/$module.v" > "$run_dir/frontend/$module.v"
done
sha256sum "$run_dir/frontend/"*.v > "$run_dir/frontend.sha256"

feature_groups=(ownership faults atomics pmp_refetch debug step)
# FV_MODE=bmc (default): bounded, depth 20, covers included.
# FV_MODE=prove: unbounded proof (ABC PDR) of every assertion task; cover tasks are skipped.
fv_mode=${FV_MODE:-bmc}
case "$fv_mode" in bmc|prove) ;; *) echo "FV_MODE must be bmc or prove" >&2; exit 2 ;; esac
{
cat <<SBY
[tasks]
data
obi_req
obi_addr
obi_we
obi_be
obi_wdata
fence
fetch
control
idle_rd
fetch_feat
dual dual_mode
dual_reach cover_job dual_mode
reach cover_job
SBY
for group in "${feature_groups[@]}"; do
    printf '%s %s_group\n%s_reach cover_job %s_group\n' "$group" "$group" "$group" "$group"
done
if [[ $fv_mode == prove ]]; then
cat <<SBY

[options]
mode prove
depth 20
timeout ${FV_TIMEOUT:-3600}

[engines]
abc pdr
SBY
else
cat <<SBY

[options]
~cover_job: mode bmc
cover_job: mode cover
depth 20
timeout 900
vcd_sim on

[engines]
dual: abc bmc3
data: abc bmc3
fetch: abc bmc3
fetch_feat: abc bmc3
control: abc bmc3
obi_req: smtbmc bitwuzla
obi_addr: smtbmc bitwuzla
obi_we: abc bmc3
obi_be: abc bmc3
obi_wdata: smtbmc bitwuzla
fence: abc bmc3
idle_rd: smtbmc bitwuzla
cover_job: smtbmc bitwuzla
pmp_refetch: abc bmc3
ownership: smtbmc bitwuzla
faults: smtbmc bitwuzla
atomics: smtbmc bitwuzla
debug: smtbmc bitwuzla
step: smtbmc bitwuzla
SBY
fi
cat <<SBY

[script]
plugin -i slang
dual_mode: read_slang -D SYNTHESIS -D CHECK_DUAL ${includes[*]} --top fv_m1b ${sources[*]} fv_m1b.sv
data: read_slang -D SYNTHESIS -D CHECK_DATA ${includes[*]} --top fv_m1b ${sources[*]} fv_m1b.sv
obi_req: read_slang -D SYNTHESIS -D CHECK_OBI -D CHECK_OBI_REQ ${includes[*]} --top fv_m1b ${sources[*]} fv_m1b.sv
obi_addr: read_slang -D SYNTHESIS -D CHECK_OBI -D CHECK_OBI_ADDR ${includes[*]} --top fv_m1b ${sources[*]} fv_m1b.sv
obi_we: read_slang -D SYNTHESIS -D CHECK_OBI -D CHECK_OBI_WE ${includes[*]} --top fv_m1b ${sources[*]} fv_m1b.sv
obi_be: read_slang -D SYNTHESIS -D CHECK_OBI -D CHECK_OBI_BE ${includes[*]} --top fv_m1b ${sources[*]} fv_m1b.sv
obi_wdata: read_slang -D SYNTHESIS -D CHECK_OBI -D CHECK_OBI_WDATA ${includes[*]} --top fv_m1b ${sources[*]} fv_m1b.sv
fence: read_slang -D SYNTHESIS -D CHECK_FENCE ${includes[*]} --top fv_m1b ${sources[*]} fv_m1b.sv
fetch: read_slang -D SYNTHESIS -D CHECK_FETCH ${includes[*]} --top fv_m1b ${sources[*]} fv_m1b.sv
fetch_feat: read_slang -D SYNTHESIS -D FEATURES_ON -D CHECK_FETCH ${includes[*]} --top fv_m1b ${sources[*]} fv_m1b.sv
control: read_slang -D SYNTHESIS -D CHECK_CONTROL ${includes[*]} --top fv_m1b ${sources[*]} fv_m1b.sv
idle_rd: read_slang -D SYNTHESIS -D CHECK_IDLE_RD ${includes[*]} --top fv_m1b ${sources[*]} fv_m1b.sv
reach: read_slang -D SYNTHESIS -D CHECK_COVER ${includes[*]} --top fv_m1b ${sources[*]} fv_m1b.sv
SBY
for group in "${feature_groups[@]}"; do
    printf '%s_group: read_slang -D SYNTHESIS -D FEATURES_ON -D CHECK_%s %s --top fv_m1b %s fv_m1b.sv\n' \
        "$group" "${group^^}" "${includes[*]}" "${sources[*]}"
done
cat <<SBY
prep -top fv_m1b
check -assert

[files]
SBY
for source in "${sources[@]}" fv_m1b.sv fv_features.svh; do
    case "$source" in
        rtl/csr.v|rtl/trigger.v) staged="$run_dir/frontend/${source##*/}" ;;
        *) staged="$run_dir/input/$source" ;;
    esac
    printf '%s %s\n' "$source" "$staged"
done
} > "$run_dir/m1b.sby"

cd -- "$run_dir"
printf 'Formal output: %s\n' "$run_dir"
if (( $# )); then
    tasks=("$@")
    for task in "${tasks[@]}"; do
        if [[ ! $task =~ ^[a-z_]+$ ]]; then
            printf 'Invalid task name: %s\n' "$task" >&2
            exit 2
        fi
    done
else
    task_list=$(sby --dumptasks m1b.sby)
    mapfile -t tasks <<< "$task_list"
    if [[ $fv_mode == prove ]]; then
        mapfile -t tasks < <(printf '%s\n' "${tasks[@]}" | grep -vE '(^|_)reach$')
    fi
fi

# Queue at most two tasks per invocation (FV_JOBS overrides), so a task's SBY timeout does
# not include preprocessing or solver time for unrelated task batches.
rc=0
start=$SECONDS
jobs=${FV_JOBS:-2}
for ((index = 0; index < ${#tasks[@]}; index += jobs)); do
    batch_rc=0
    sby -j "$jobs" --prefix "$run_dir/job" m1b.sby "${tasks[@]:index:jobs}" \
        > "$run_dir/batch.$index.log" 2>&1 || batch_rc=$?
    (( rc |= batch_rc )) || true
    awk '/DONE \(|failed assertion|reached cover statement|ERROR/ {print}' "$run_dir/batch.$index.log"
    cat -- "$run_dir/batch.$index.log" >> "$run_dir/sby.log"
done
printf 'Total wall time: %d s\n' "$((SECONDS - start))" | tee "$run_dir/runtime.txt"
exit "$rc"
