// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
/*
 * hal_wdt.h -- 32-bit APB watchdog with lock protection and two-stage timeout.
 * Each timeout takes (LOAD + 1) * (PRESC + 1) PCLK cycles. The first sets
 * TO; a second with TO still set and RSTEN enabled requests a SoC reset.
 * Feeding reloads the counter but does not clear TO. There is no FIFO.
 */
#ifndef HAL_WDT_H
#define HAL_WDT_H

#include "hal_common.h"
#include "apb_wdt_regs.h"

typedef struct {
    uint32_t load;
    uint8_t presc;
    bool irq_enable;
    bool reset_enable;
} wdt_config_t;

#define WDT_CONFIG_DEFAULT(l) { .load = (l), .presc = 0, .irq_enable = false, .reset_enable = false }
#define WDT_IRQ_TO      APB_WDT_IS_TO_MASK
#define WDT_IRQ_BADFEED APB_WDT_IS_BADFEED_MASK

/* Configure a stopped watchdog and clear its status; HAL_EBUSY if locked. */
int wdt_init(apb_wdt_regs_t *w, const wdt_config_t *cfg);
/* Start the configured watchdog; HAL_EBUSY if locked. */
int wdt_start(apb_wdt_regs_t *w);
/* Stop the watchdog; HAL_EBUSY if locked. */
int wdt_stop(apb_wdt_regs_t *w);
/* Reload the counter using the feed key; sticky status is unchanged. */
void wdt_feed(apb_wdt_regs_t *w);
/* Return the current 32-bit down-counter value. */
uint32_t wdt_value(apb_wdt_regs_t *w);
/* Protect LOAD and CTRL from writes until unlocked. */
void wdt_lock(apb_wdt_regs_t *w);
/* Unlock LOAD and CTRL with the hardware key. */
void wdt_unlock(apb_wdt_regs_t *w);
/* Return true if LOAD and CTRL are protected. */
bool wdt_is_locked(apb_wdt_regs_t *w);
/* Enable TO interrupt; HAL_EINVAL for other bits, HAL_EBUSY if locked. */
int wdt_irq_enable(apb_wdt_regs_t *w, uint32_t mask);
/* Disable TO interrupt; HAL_EINVAL for other bits, HAL_EBUSY if locked. */
int wdt_irq_disable(apb_wdt_regs_t *w, uint32_t mask);
/* Return raw sticky TO and BADFEED status, including when IRQ is disabled. */
uint32_t wdt_irq_status(apb_wdt_regs_t *w);
/* Clear selected WDT_IRQ_* sticky status bits by writing one. */
void wdt_irq_clear(apb_wdt_regs_t *w, uint32_t mask);
/* Convert timeout in microseconds to LOAD, rounding up to avoid early expiry.
 * pclk_hz is PCLK and presc is the hardware divider field. Returns HAL_EINVAL
 * for zero inputs, null pointers, or a timeout outside the 32-bit LOAD range. */
int wdt_timeout_to_load(apb_wdt_regs_t *w, uint32_t pclk_hz, uint32_t timeout_us,
                        uint8_t presc, uint32_t *load);

#endif /* HAL_WDT_H */
