// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
/* hal_wdt.c -- APB watchdog driver. */
#include "hal_wdt.h"

#define WDT_FEED_KEY   0xFEEDC0DEu
#define WDT_UNLOCK_KEY 0xC0DE5AFEu
#define WDT_STATUS_MASK (WDT_IRQ_TO | WDT_IRQ_BADFEED)

int wdt_init(apb_wdt_regs_t *w, const wdt_config_t *cfg)
{
    if (!w || !cfg) return HAL_EINVAL;
    if (wdt_is_locked(w)) return HAL_EBUSY;
    w->CTRL = 0;
    w->LOAD = cfg->load;
    w->IS = WDT_STATUS_MASK;
    w->CTRL = APB_WDT_FIELD_SET(CTRL, PRESC, cfg->presc) |
              (cfg->irq_enable ? APB_WDT_CTRL_IE_MASK : 0u) |
              (cfg->reset_enable ? APB_WDT_CTRL_RSTEN_MASK : 0u);
    return HAL_OK;
}

int wdt_start(apb_wdt_regs_t *w)
{
    if (!w) return HAL_EINVAL;
    if (wdt_is_locked(w)) return HAL_EBUSY;
    w->CTRL |= APB_WDT_CTRL_EN_MASK;
    return HAL_OK;
}

int wdt_stop(apb_wdt_regs_t *w)
{
    if (!w) return HAL_EINVAL;
    if (wdt_is_locked(w)) return HAL_EBUSY;
    w->CTRL &= ~APB_WDT_CTRL_EN_MASK;
    return HAL_OK;
}

void wdt_feed(apb_wdt_regs_t *w) { w->FEED = WDT_FEED_KEY; }
uint32_t wdt_value(apb_wdt_regs_t *w) { return w->VALUE; }
void wdt_lock(apb_wdt_regs_t *w) { w->LOCK = 0; }
void wdt_unlock(apb_wdt_regs_t *w) { w->LOCK = WDT_UNLOCK_KEY; }
bool wdt_is_locked(apb_wdt_regs_t *w) { return (w->LOCK & APB_WDT_LOCK_LOCKED_MASK) != 0; }

int wdt_irq_enable(apb_wdt_regs_t *w, uint32_t mask)
{
    if (!w || (mask & ~WDT_IRQ_TO)) return HAL_EINVAL;
    if (wdt_is_locked(w)) return HAL_EBUSY;
    if (mask) w->CTRL |= APB_WDT_CTRL_IE_MASK;
    return HAL_OK;
}

int wdt_irq_disable(apb_wdt_regs_t *w, uint32_t mask)
{
    if (!w || (mask & ~WDT_IRQ_TO)) return HAL_EINVAL;
    if (wdt_is_locked(w)) return HAL_EBUSY;
    if (mask) w->CTRL &= ~APB_WDT_CTRL_IE_MASK;
    return HAL_OK;
}

uint32_t wdt_irq_status(apb_wdt_regs_t *w) { return w->IS & WDT_STATUS_MASK; }
void wdt_irq_clear(apb_wdt_regs_t *w, uint32_t mask) { w->IS = mask & WDT_STATUS_MASK; }

int wdt_timeout_to_load(apb_wdt_regs_t *w, uint32_t pclk_hz, uint32_t timeout_us,
                        uint8_t presc, uint32_t *load)
{
    if (!w || !pclk_hz || !timeout_us || !load) return HAL_EINVAL;
    uint64_t numerator = (uint64_t)pclk_hz * timeout_us;
    uint64_t denominator = 1000000ull * ((uint32_t)presc + 1u);
    uint64_t ticks = numerator / denominator + (numerator % denominator != 0u);
    if (ticks > 0x100000000ull) return HAL_EINVAL;
    *load = (uint32_t)(ticks - 1u);
    return HAL_OK;
}
