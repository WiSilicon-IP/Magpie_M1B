// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
/* wdt_irq -- timeout interrupt, lock protection and bad-feed status. */
#include "bsp.h"
#include "hal_wdt.h"

static volatile uint32_t seen;

static void wdt_isr(uint32_t source, void *arg)
{
    (void)source;
    apb_wdt_regs_t *w = arg;
    seen |= wdt_irq_status(w);
    wdt_irq_clear(w, WDT_IRQ_TO);
}

int main(void)
{
    uint32_t load;
    BSP_CHECK(wdt_timeout_to_load(WDT0, SOC_PCLK_HZ, 100, 9, &load) == HAL_OK, 1);
    /* 100 us at prescaler 9: ceil(PCLK * 100 us / 10) - 1 (999 at 100 MHz) */
    BSP_CHECK(load == (uint32_t)(((uint64_t)SOC_PCLK_HZ * 100u + 10000000u - 1u) / 10000000u - 1u), 2);
    wdt_config_t cfg = WDT_CONFIG_DEFAULT(load);
    cfg.presc = 9;
    BSP_CHECK(wdt_init(WDT0, &cfg) == HAL_OK, 3);
    BSP_CHECK(bsp_irq_register(IRQ_WDT0, wdt_isr, WDT0, 1) == HAL_OK, 4);
    BSP_CHECK(wdt_irq_enable(WDT0, WDT_IRQ_TO) == HAL_OK, 5);
    bsp_irq_enable_external();
    BSP_CHECK(wdt_start(WDT0) == HAL_OK, 6);
    wdt_lock(WDT0);
    BSP_CHECK(wdt_is_locked(WDT0), 7);
    uint32_t ctrl = WDT0->CTRL;
    WDT0->LOAD = 123;
    WDT0->CTRL = 0;
    BSP_CHECK(WDT0->LOAD == load && WDT0->CTRL == ctrl, 8);
    BSP_CHECK(wdt_stop(WDT0) == HAL_EBUSY, 9);
    WDT0->FEED = 0;
    BSP_CHECK((wdt_irq_status(WDT0) & WDT_IRQ_BADFEED) != 0, 10);
    wdt_irq_clear(WDT0, WDT_IRQ_BADFEED);
    BSP_CHECK((wdt_irq_status(WDT0) & WDT_IRQ_BADFEED) == 0, 11);
    wdt_feed(WDT0);
    BSP_CHECK(BSP_WAIT((seen & WDT_IRQ_TO) != 0, 30000), 12);
    wdt_unlock(WDT0);
    BSP_CHECK(!wdt_is_locked(WDT0), 13);
    BSP_CHECK(wdt_stop(WDT0) == HAL_OK, 14);
    BSP_CHECK(wdt_irq_disable(WDT0, WDT_IRQ_TO) == HAL_OK, 15);
    wdt_irq_clear(WDT0, WDT_IRQ_TO);
    return 0;
}
