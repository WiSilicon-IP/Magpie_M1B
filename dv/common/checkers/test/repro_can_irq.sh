#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# Copyright (c) 2026 WiSilicon. All rights reserved.
# Magpie_M1B — see LICENSE for terms.
# Expected: checker reports X write data; firmware itself reports PASS.
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/../../../.." && pwd)
cd "$ROOT"
SOC_MEM=t28 bash sw/sim/run_examples.sh -o "${SRAM_REPRO_OUT:-$ROOT/build/jobs/v1-sramchk/repro}" can_irq
