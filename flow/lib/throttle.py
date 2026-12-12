# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# Copyright (c) 2026 WiSilicon. All rights reserved.
# Magpie_M1B — see LICENSE for terms.
"""Shared CPU-load throttle (Python). Call wait_for_load() before launching each simulation."""
import os, random, time

FRAC = float(os.environ.get("MAGPIE_LOAD_FRAC", "0.70"))
NPROC = int(os.environ.get("MAGPIE_NPROC", os.cpu_count() or 1))
DEFAULT_JOBS = int(os.environ.get("MAGPIE_JOBS", "6"))


def wait_for_load():
    limit = FRAC * NPROC
    while os.getloadavg()[0] >= limit:
        time.sleep(5 + random.random() * 10)
