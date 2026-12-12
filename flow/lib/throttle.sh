# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# Copyright (c) 2026 WiSilicon. All rights reserved.
# Magpie_M1B — see LICENSE for terms.
# Shared CPU-load throttle (bash). Hans 2026-11-26: keep server load < 70 %.
#   source flow/lib/throttle.sh; magpie_throttle      # call before starting each simulation/job
# Waits while the 1-minute load average is >= MAGPIE_LOAD_FRAC (default 0.70) x nproc.
MAGPIE_LOAD_FRAC=${MAGPIE_LOAD_FRAC:-0.70}
MAGPIE_NPROC=${MAGPIE_NPROC:-$(nproc)}
magpie_throttle() {
  local limit load
  limit=$(awk -v n="$MAGPIE_NPROC" -v f="$MAGPIE_LOAD_FRAC" 'BEGIN{printf "%.2f", n*f}')
  while :; do
    load=$(cut -d' ' -f1 /proc/loadavg)
    awk -v l="$load" -v m="$limit" 'BEGIN{exit !(l < m)}' && return 0
    sleep $(( 5 + RANDOM % 10 ))
  done
}
# Suggested default parallelism for one regression on a shared machine.
MAGPIE_JOBS=${MAGPIE_JOBS:-6}
