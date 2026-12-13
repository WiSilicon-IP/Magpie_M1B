#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
set -eo pipefail
cd "$(dirname "$0")/../../../.."
source flow/lib/env.sh
export RISCVDV_WORK=$(realpath -m "${RISCVDV_WORK:-build/dv78}")
if [[ -e $RISCVDV_WORK ]]; then
    echo "Choose a new RISCVDV_WORK directory." >&2
    exit 2
fi
d=dv/cpu/regress/riscvdv
py=${DV_PYTHON:-python3.12}
bash "$d/build78.sh"
"$py" "$d/fault78.py" --jobs "${SIM_JOBS:-6}"
"$py" "$d/test78.py"
cd "$RISCVDV_WORK"
urg -dir fault2/design.vdb -format both -report coverage >urg.log 2>&1
grep -A2 'Total Coverage Summary' coverage/dashboard.txt
