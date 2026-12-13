#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
set -euo pipefail
cd "$(dirname "$0")/../.."
base=${DCLS_SOC_WORK:-$PWD/build/sim/dcls}
mkdir -p "$base"
base=$(mktemp -d "$base/run.XXXXXXXX")
echo "$base"
for spec in wide narrow split bypass; do
    flags='+define+M1B_DCLS'
    case "$spec" in
        wide) flags="$flags +define+M1B_DUAL+M1B_FETCH64+M1B_DCLS_OPT" ;;
        split) flags="$flags +define+M1B_DUAL+M1B_FETCH64+M1B_SPLIT" ;;
        bypass) flags='+define+M1B_DUAL+M1B_FETCH64' ;;
    esac
    SOC_WORK="$base/$spec" SOC_VCS_EXTRA="$flags" bash dv/soc/run_soc_tests.sh 2>&1 | tee "$base/$spec.log"
done
