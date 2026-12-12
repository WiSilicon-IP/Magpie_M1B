// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
/*
 * wdt_reset -- feed the watchdog, then stop and let it reset the SoC.
 * The stage is decided by SYSCTL reset cause, not by retained memory: the
 * first stage clears every cause bit before arming the watchdog, so after the
 * watchdog reset the cause is exactly WDT. A power-on or reset-pin (board
 * button) reset sets POR and restarts from the first stage whatever the
 * retained SRAM mailbox holds. BSP_SIM_MARKER is only a cross-check.
 */
#include "bsp.h"
#include "hal_wdt.h"
#include "hal_sysctl.h"

#define STAGE_FEED 0xfeed1234u
#define STAGE_RESET 0xdead1234u

int main(void)
{
    uint32_t cause = sysctl_reset_cause();
    if (cause == SYSCTL_RST_WDT) {                  /* second stage: after the watchdog reset */
        BSP_CHECK(BSP_SIM_MARKER == STAGE_RESET, 1);
        sysctl_reset_cause_clear(SYSCTL_RST_WDT);
        BSP_CHECK(sysctl_reset_cause() == 0, 2);
        BSP_SIM_MARKER = 0;
        return 0;
    }
    /* first stage: POR / reset pin / debugger, or a stale cause from an earlier run */
    sysctl_reset_cause_clear(SYSCTL_RST_POR | SYSCTL_RST_WDT | SYSCTL_RST_DBG);
    BSP_CHECK(sysctl_reset_cause() == 0, 3);
    BSP_SIM_MARKER = STAGE_FEED;
    wdt_config_t cfg = WDT_CONFIG_DEFAULT(5000);
    cfg.reset_enable = true;
    BSP_CHECK(wdt_init(WDT0, &cfg) == HAL_OK, 4);
    BSP_CHECK(wdt_start(WDT0) == HAL_OK, 5);
    for (unsigned i = 0; i < 5; i++) {
        bsp_delay_cycles(300);
        wdt_feed(WDT0);
        BSP_CHECK((wdt_irq_status(WDT0) & WDT_IRQ_TO) == 0, 6);
    }
    BSP_SIM_MARKER = STAGE_RESET;
    BSP_CHECK(BSP_WAIT(false, 100000), 7);          /* the watchdog resets the SoC here */
    return 0;
}
