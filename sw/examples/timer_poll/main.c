// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
/* timer_poll -- one-shot delay and free-running measurement without IRQs. */
#include "bsp.h"
#include "hal_timer.h"

static uint32_t oneshot(uint32_t presc)
{
    timer_config_t cfg = TIMER_CONFIG_DEFAULT(4999u);
    cfg.mode = TIMER_MODE_ONESHOT;
    cfg.presc = presc;
    BSP_CHECK(timer_configure(TIMER0, 0, &cfg) == HAL_OK, 1);
    BSP_CHECK(timer_irq_clear(TIMER0, 0) == HAL_OK, 2);
    uint64_t start = bsp_mtime();
    BSP_CHECK(timer_start(TIMER0, 0) == HAL_OK, 3);
    BSP_CHECK(BSP_WAIT(timer_irq_status(TIMER0, 0) == TIMER_IRQ_EXP, 10000), 4);
    uint64_t elapsed = bsp_mtime() - start;
    uint32_t value;
    BSP_CHECK(timer_read_value(TIMER0, 0, &value) == HAL_OK && value == 0, 5);
    BSP_CHECK(!(TIMER0->CH_CTRL0 & APB_TIMER_CH_CTRL0_EN_MASK), 6);
    return (uint32_t)elapsed;
}

int main(void)
{
    BSP_CHECK(timer_init(TIMER0) == HAL_OK, 7);
    uint32_t fast = oneshot(0);
    uint32_t slow = oneshot(3);
    BSP_CHECK(fast >= 5000u && fast < 7000u, 8);
    BSP_CHECK(slow >= 20000u && slow < 22000u && slow > fast * 3u, 9);

    timer_config_t cfg = TIMER_CONFIG_DEFAULT(0xffffffffu);
    cfg.mode = TIMER_MODE_FREERUN;
    cfg.presc = 9;
    BSP_CHECK(timer_configure(TIMER0, 0, &cfg) == HAL_OK, 10);
    BSP_CHECK(timer_irq_clear(TIMER0, 0) == HAL_OK, 11);
    BSP_CHECK(timer_start(TIMER0, 0) == HAL_OK, 12);
    uint32_t before, after;
    BSP_CHECK(timer_read_value(TIMER0, 0, &before) == HAL_OK, 13);
    bsp_delay_cycles(2000);
    BSP_CHECK(timer_read_value(TIMER0, 0, &after) == HAL_OK, 14);
    BSP_CHECK(before > after && before - after >= 200u && before - after < 300u, 15);
    BSP_CHECK(timer_irq_status(TIMER0, 0) == 0, 16);
    BSP_CHECK(timer_stop(TIMER0, 0) == HAL_OK, 17);
    BSP_CHECK(timer_set_period_us(TIMER0, 0, SOC_PCLK_HZ, 10) == HAL_OK, 18);
    /* 10 us at prescaler 9: ceil(PCLK * 10 us / 10) - 1 (99 at 100 MHz) */
    BSP_CHECK(TIMER0->CH_LOAD0 == (uint32_t)(((uint64_t)SOC_PCLK_HZ * 10u + 10000000u - 1u) / 10000000u - 1u), 19);
    BSP_CHECK(timer_set_period_us(TIMER0, 0, 10000001u, 1) == HAL_OK, 20);
    BSP_CHECK(TIMER0->CH_LOAD0 == 1u, 21); /* round up to a whole tick */
    BSP_CHECK(timer_set_period_us(TIMER0, 0, 0xffffffffu, 0xffffffffu) == HAL_EINVAL, 22);
    BSP_CHECK(timer_set_period_us(TIMER0, 0, SOC_PCLK_HZ, 1000) == HAL_OK, 23);
    BSP_CHECK(timer_restart(TIMER0, 0) == HAL_OK, 24);
    bsp_delay_cycles(2000);
    BSP_CHECK(timer_stop(TIMER0, 0) == HAL_OK, 25);
    BSP_CHECK(timer_read_value(TIMER0, 0, &before) == HAL_OK, 26);
    BSP_CHECK(timer_restart(TIMER0, 0) == HAL_OK, 27);
    BSP_CHECK(timer_stop(TIMER0, 0) == HAL_OK, 28);
    BSP_CHECK(timer_read_value(TIMER0, 0, &after) == HAL_OK && after > before, 29);
    return 0;
}
