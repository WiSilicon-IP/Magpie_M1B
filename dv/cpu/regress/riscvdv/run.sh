#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
set -eo pipefail
cd "$(dirname "$0")/../../../.."
source flow/lib/env.sh
export RISCVDV_WORK=$(realpath -m "${RISCVDV_WORK:-build/riscvdv}")
export RISCVDV_SOURCE=${RISCVDV_SOURCE:-$HOME/project/tools/src/riscv-dv}
dr=dv/cpu/regress/riscvdv
py=${DV_PYTHON:-python3.12}
if [[ -e $RISCVDV_WORK ]]; then
    echo "Use a fresh RISCVDV_WORK directory for a new campaign." >&2
    exit 2
fi
"$py" "$dr/setup.py"
bash "$dr/build.sh"
campaign() {
    local first=$1 count=$2
    shift 2
    "$py" "$dr/generate.py" "$first" "$count" --jobs "${GEN_JOBS:-8}" "$@"
    "$py" "$dr/simulate.py" "$first" "$count" --jobs "${SIM_JOBS:-4}"
    "$py" "$dr/audit.py" "$first" "$count" "$@"
}
campaign 2026121001 100
campaign 2026122001 500 --probes
