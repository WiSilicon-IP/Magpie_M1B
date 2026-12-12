// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
/* hal_plic_clint.c -- PLIC and CLINT drivers. */
#include "hal_plic.h"
#include "hal_clint.h"

void plic_init(void)
{
    PLIC_ENABLE = 0;
    for (uint32_t i = 1; i <= PLIC_NUM_SOURCES; i++) PLIC_PRIORITY(i) = 0;
    PLIC_THRESHOLD = 0;
}

uint64_t clint_mtime(void)
{
    uint32_t hi, lo;
    do {
        hi = CLINT_MTIME_HI;
        lo = CLINT_MTIME_LO;
    } while (hi != CLINT_MTIME_HI);
    return ((uint64_t)hi << 32) | lo;
}

void clint_set_mtimecmp(uint64_t cmp)
{
    /* RISC-V privileged spec recipe for RV32: no transient smaller value. */
    CLINT_MTIMECMP_LO = 0xFFFFFFFFu;
    CLINT_MTIMECMP_HI = (uint32_t)(cmp >> 32);
    CLINT_MTIMECMP_LO = (uint32_t)cmp;
}
