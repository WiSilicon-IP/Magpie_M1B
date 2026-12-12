// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
/*
 * clint_irq -- CLINT machine software interrupt and a periodic machine timer
 * tick (mtimecmp re-armed in the handler, drift-free).
 */
#include "bsp.h"
#include "hal_clint.h"

#define TICK_CYCLES 2000u
static volatile uint32_t soft_hits, ticks;
static uint64_t next_deadline;

static void on_soft(void) { soft_hits++; }       /* BSP clears msip after return */

static void on_tick(void)
{
    ticks++;
    next_deadline += TICK_CYCLES;
    if (ticks < 5) clint_set_mtimecmp(next_deadline);
    else clint_timer_stop();
}

int main(void)
{
    bsp_set_soft_handler(on_soft);
    bsp_set_timer_handler(on_tick);
    clint_soft_irq_enable();
    clint_timer_irq_enable();
    irq_global_enable();

    clint_soft_raise();
    BSP_CHECK(BSP_WAIT(soft_hits == 1, 10000), 1);
    BSP_CHECK(CLINT_MSIP == 0, 2);

    uint64_t t0 = clint_mtime();
    next_deadline = t0 + TICK_CYCLES;
    clint_set_mtimecmp(next_deadline);
    BSP_CHECK(BSP_WAIT(ticks == 5, 200000), 3);
    uint64_t dt = clint_mtime() - t0;
    BSP_CHECK(dt >= 5u * TICK_CYCLES, 4);

    bsp_printf("clint: soft=%u ticks=%u elapsed=%u cycles\n", (unsigned)soft_hits, (unsigned)ticks, (unsigned)dt);
    return 0;                            /* bsp_exit flushes the console */
}
