#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
set -eo pipefail
cd "$(dirname "$0")/../../../.."
export M1B_BATCH=0 M1B_FAULT78=1 M1B_STRESS=1 M1B_EVENTS=1 DV_PREFIX=fault
DV_CM=line+cond+branch+fsm+tgl DV_WIDTHS=2 bash dv/cpu/regress/riscvdv/build.sh
DV_CM='' DV_WIDTHS=1 bash dv/cpu/regress/riscvdv/build.sh
