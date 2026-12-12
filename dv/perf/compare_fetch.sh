#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
set -euo pipefail
cd "$(dirname "$0")/../.."
work="$PWD/build/p2/compare"
for mode in 0 1; do
    TRACE_WINDOW=1 FETCH64=$mode bash dv/perf/run_cm.sh "$work/$mode"
done
for profile in o2 ibex; do
    for mode in 0 1; do
        grep -qx '20000024 f START_CYCLE' "$work/$mode/$profile/stores.txt"
    done
    for trace in commits stores; do
        file="$profile/$trace.txt"
        test -s "$work/0/$file"
        cmp "$work/0/$file" "$work/1/$file"
        echo "$profile $trace matched $(wc -l < "$work/0/$file") events"
    done
done
