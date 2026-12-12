// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
/*
 * power_wfi -- idle workload for activity (SAIF) capture on SoC v1.3b+:
 * the CPU sleeps in WFI with SYSCTL WFI_CG_EN=1 (CPU clock gated) and wakes
 * on a Timer channel 0 interrupt every TICK_CYCLES, does a few instructions
 * of work in the ISR, and goes back to sleep. Requires core v1.3b (WFI).
 */
#include "bsp.h"
#include "hal_timer.h"
#include "hal_sysctl.h"

#ifndef POWER_RUN_CYCLES
#define POWER_RUN_CYCLES 70000u
#endif
#define TICK_CYCLES 5000u

static volatile uint32_t ticks, wakes;

static void timer_isr(uint32_t src, void *arg)
{
    (void)src; (void)arg;
    timer_irq_clear(TIMER0, 0);
    ticks++;
}

int main(void)
{
    timer_config_t tcfg = TIMER_CONFIG_DEFAULT(TICK_CYCLES - 1u);
    BSP_CHECK(timer_init(TIMER0) == HAL_OK, 1);
    BSP_CHECK(timer_configure(TIMER0, 0, &tcfg) == HAL_OK, 2);
    BSP_CHECK(bsp_irq_register(IRQ_TIMER0, timer_isr, NULL, 1) == HAL_OK, 3);
    BSP_CHECK(timer_irq_enable(TIMER0, 0) == HAL_OK, 4);
    sysctl_wfi_clock_gate(true);
    BSP_CHECK(SYSCTL->WFI_CG_EN == 1u, 5);
    bsp_irq_enable_external();
    BSP_CHECK(timer_start(TIMER0, 0) == HAL_OK, 6);

    while (ticks < POWER_RUN_CYCLES / TICK_CYCLES) {
        cpu_wfi();                                  /* clock gated until the timer IRQ */
        wakes++;
    }

    timer_stop(TIMER0, 0);
    timer_irq_disable(TIMER0, 0);
    sysctl_wfi_clock_gate(false);
    BSP_CHECK(wakes >= ticks && wakes <= ticks + 1u, 7);   /* one wake per tick: really slept */
    bsp_printf("wfi: ticks=%u wakes=%u\n", (unsigned)ticks, (unsigned)wakes);
    return 0;
}
