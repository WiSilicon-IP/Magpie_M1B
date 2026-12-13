#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# Start from an empty output directory. Keep previous campaigns for replay.
set -eo pipefail
cd "$(dirname "$0")/../../../.."
source flow/lib/env.sh
export RISCVDV_WORK=$(realpath -m "${RISCVDV_WORK:-build/dv34}")
export RISCVDV_SOURCE=${RISCVDV_SOURCE:-$HOME/project/tools/src/riscv-dv}
dr=dv/cpu/regress/riscvdv
py=${DV_PYTHON:-python3.12}
if [[ -e $RISCVDV_WORK ]]; then
    echo "Use a fresh RISCVDV_WORK directory for a new campaign." >&2
    exit 2
fi
"$py" "$dr/setup.py"
campaign() {
    local first=$1 profile=$2
    M1B_STRESS=1 M1B_EVENTS=$3 DV_PREFIX=$profile DV_WIDTHS="1 2" bash "$dr/build.sh"
    "$py" "$dr/simulate.py" "$first" 1000 --profile "$profile" --jobs "${SIM_JOBS:-4}"
    if [[ $profile == events ]]; then
        "$py" "$dr/supplement.py" "$first" 1000
    fi
    "$py" "$dr/audit.py" "$first" 1000 --profile "$profile"
}

"$py" "$dr/generate.py" 2026123001 1000 --jobs "${GEN_JOBS:-8}" --latency
campaign 2026123001 stress 0
"$py" "$dr/events.py" 2026124001 1000
campaign 2026124001 events 1
"$py" "$dr/test_events.py"
"$py" "$dr/report34.py"
