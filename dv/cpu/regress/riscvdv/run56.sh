#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
set -eo pipefail
cd "$(dirname "$0")/../../../.."
source flow/lib/env.sh
export RISCVDV_WORK=$(realpath -m "${RISCVDV_WORK:-build/dv56}")
export DV_CM=line+cond+branch+fsm+tgl
d=dv/cpu/regress/riscvdv
py=${DV_PYTHON:-python3.12}
if [[ -e "$RISCVDV_WORK" || "$RISCVDV_WORK" =~ [[:space:]] ]]; then
    echo "Set RISCVDV_WORK to a new path without whitespace." >&2
    exit 2
fi
campaign() {
    "$py" "$d/isa56.py" "$@" --jobs "${GEN_JOBS:-8}"
    "$py" "$d/sim56.py" "$@" --jobs "${SIM_JOBS:-6}"
    "$py" "$d/check56.py" "$1"
}
report() {
    (cd "$RISCVDV_WORK" && urg -dir "$1"2/design.vdb -format both -report "$2" >"$2.log" 2>&1)
}
bash "$d/build56.sh" isa
campaign 5 2026050001 2000
campaign 6 2026060001 10000
report isa coverage
campaign 6c 2026070001 200
report isa closure
bash "$d/build56.sh" pmp
campaign 6p 2026080001 200
report pmp pmpcov
"$py" "$d/test56.py"
