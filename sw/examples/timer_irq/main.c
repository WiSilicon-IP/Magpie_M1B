// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
/* timer_irq -- periodic channel 0 and one-shot channel 1 share one PLIC IRQ. */
#include "bsp.h"
#include "hal_timer.h"

static volatile uint32_t periodic_count, oneshot_count;

static void timer_isr(uint32_t source, void *arg)
{
    (void)source;
    apb_timer_regs_t *t = arg;
    if (timer_irq_status(t, 0) == TIMER_IRQ_EXP) {
        timer_irq_clear(t, 0);
        periodic_count++;
    }
    if (timer_irq_status(t, 1) == TIMER_IRQ_EXP) {
        timer_irq_clear(t, 1);
        oneshot_count++;
    }
}

int main(void)
{
    timer_config_t periodic = TIMER_CONFIG_DEFAULT(9999u);
    timer_config_t once = TIMER_CONFIG_DEFAULT(24999u);
    once.mode = TIMER_MODE_ONESHOT;
    BSP_CHECK(timer_init(TIMER0) == HAL_OK, 1);
    BSP_CHECK(timer_configure(TIMER0, 0, &periodic) == HAL_OK, 2);
    BSP_CHECK(timer_configure(TIMER0, 1, &once) == HAL_OK, 3);
    BSP_CHECK(bsp_irq_register(IRQ_TIMER0, timer_isr, TIMER0, 1) == HAL_OK, 4);
    BSP_CHECK(timer_irq_enable(TIMER0, 0) == HAL_OK, 5);
    BSP_CHECK(timer_irq_enable(TIMER0, 1) == HAL_OK, 6);
    bsp_irq_enable_external();
    BSP_CHECK(timer_start(TIMER0, 1) == HAL_OK, 7);
    BSP_CHECK(timer_start(TIMER0, 0) == HAL_OK, 8);
    BSP_CHECK(BSP_WAIT(periodic_count >= 5 && oneshot_count >= 1, 20000), 9);
    BSP_CHECK(timer_stop(TIMER0, 0) == HAL_OK, 10);
    BSP_CHECK(timer_irq_disable(TIMER0, 0) == HAL_OK, 11);
    BSP_CHECK(timer_irq_disable(TIMER0, 1) == HAL_OK, 12);
    BSP_CHECK(oneshot_count == 1 && !(TIMER0->CH_CTRL1 & APB_TIMER_CH_CTRL1_EN_MASK), 13);
    BSP_CHECK(timer_irq_status(TIMER0, 0) == 0 && timer_irq_status(TIMER0, 1) == 0, 14);
    return 0;
}
