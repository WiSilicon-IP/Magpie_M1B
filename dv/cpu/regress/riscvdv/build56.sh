#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
set -eo pipefail
cd "$(dirname "$0")/../../../.."
export M1B_BATCH=1 M1B_STRESS=1 M1B_EVENTS=0 DV_PREFIX=${1:-isa}
export DV_CM=${DV_CM-line+cond+branch+fsm+tgl}
DV_WIDTHS=2 bash dv/cpu/regress/riscvdv/build.sh
DV_CM='' DV_WIDTHS=1 bash dv/cpu/regress/riscvdv/build.sh
