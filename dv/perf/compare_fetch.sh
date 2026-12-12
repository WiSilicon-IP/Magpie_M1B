#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
set -euo pipefail
cd "$(dirname "$0")/../.."
work="$PWD/build/p2/compare"
if [[ ${BUS_ERR_EN:-0} == 1 ]]; then work+="-precise"; fi
modes=(0 1)
if [[ ${ISSUE_WIDTH:-1} == 2 ]]; then modes+=(dual); fi
for mode in "${modes[@]}"; do
    if [[ $mode == dual ]]; then
        TRACE_WINDOW=1 ISSUE_WIDTH=2 bash dv/perf/run_cm.sh "$work/$mode"
    else
        TRACE_WINDOW=1 ISSUE_WIDTH=1 FETCH64=$mode bash dv/perf/run_cm.sh "$work/$mode"
    fi
done
for profile in o2 ibex; do
    for mode in "${modes[@]}"; do
        grep -qx '20000024 f START_CYCLE' "$work/$mode/$profile/stores.txt"
    done
    for trace in commits stores; do
        file="$profile/$trace.txt"
        test -s "$work/0/$file"
        for mode in "${modes[@]:1}"; do
            cmp "$work/0/$file" "$work/$mode/$file"
        done
        echo "$profile $trace matched $(wc -l < "$work/0/$file") events"
    done
done
