// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
/*
 * bsp_selftest -- regression checks for BSP helpers: BSP_WAIT evaluates a
 * side-effecting condition exactly until it is met (no extra evaluation
 * after the loop), honours its retry limit, the retained mailbox was
 * zeroed after the power-on reset, and the mtime-based delays are accurate
 * independent of instruction/memory speed.
 */
#include "bsp.h"

static volatile uint32_t calls;
static int pop_third(void) { return ++calls == 3; }   /* true only on the 3rd call */

int main(void)
{
    /* met on the 3rd evaluation: result 1, exactly 3 calls */
    calls = 0;
    BSP_CHECK(BSP_WAIT(pop_third(), 10) == 1, 1);
    BSP_CHECK(calls == 3, 2);

    /* never met: n = 5 retries -> 6 evaluations, result 0 */
    calls = 100;
    BSP_CHECK(BSP_WAIT(pop_third(), 5) == 0, 3);
    BSP_CHECK(calls == 106, 4);

    /* met immediately: one evaluation, no retries */
    calls = 2;
    BSP_CHECK(BSP_WAIT(pop_third(), 0) == 1, 5);
    BSP_CHECK(calls == 3, 6);

    /* mailbox zeroed by crt0 after POR (signature word excluded: TB watches it) */
    BSP_CHECK(BSP_SIM_MARKER == 0, 7);

    /* delays are timed on CLINT mtime, not instruction counts, so they hold
     * for any memory speed (e.g. the v1.4 memory fast path): the wait is at
     * least the request and overshoots by a few mtime-poll passes (each pass reads CLINT
     * over the bus: ~100+ cycles without the fast path) */
    for (uint32_t req = 200; req <= 3200; req *= 4) {
        uint64_t t0 = bsp_mtime();
        bsp_delay_cycles(req);
        uint64_t dt = bsp_mtime() - t0;
        BSP_CHECK(dt >= req && dt <= req + 800u, 8);
    }
    uint64_t t1 = bsp_mtime();
    bsp_delay_us(10);
    uint64_t dus = bsp_mtime() - t1;
    BSP_CHECK(dus >= 10u * (SOC_MTIME_HZ / 1000000u) && dus <= 10u * (SOC_MTIME_HZ / 1000000u) + 800u, 9);

    bsp_printf("bsp_selftest ok\n");
    return 0;
}
