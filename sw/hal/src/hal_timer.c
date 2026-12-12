// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
/* hal_timer.c -- apb_timer driver. */
#include "hal_timer.h"

static volatile uint32_t *ctrl(apb_timer_regs_t *t, unsigned ch)
{
    return ch ? &t->CH_CTRL1 : &t->CH_CTRL0;
}

static volatile uint32_t *load(apb_timer_regs_t *t, unsigned ch)
{
    return ch ? &t->CH_LOAD1 : &t->CH_LOAD0;
}

static volatile uint32_t *status(apb_timer_regs_t *t, unsigned ch)
{
    return ch ? &t->CH_IS1 : &t->CH_IS0;
}

int timer_init(apb_timer_regs_t *t)
{
    if (!t) return HAL_EINVAL;
    t->CH_CTRL0 = 0;
    t->CH_CTRL1 = 0;
    t->CH_IS0 = TIMER_IRQ_EXP;
    t->CH_IS1 = TIMER_IRQ_EXP;
    return HAL_OK;
}

int timer_configure(apb_timer_regs_t *t, unsigned ch, const timer_config_t *cfg)
{
    if (!t || ch > 1 || !cfg || cfg->presc > 255 ||
        (cfg->mode != TIMER_MODE_PERIODIC && cfg->mode != TIMER_MODE_ONESHOT &&
         cfg->mode != TIMER_MODE_FREERUN)) return HAL_EINVAL;
    *ctrl(t, ch) = APB_TIMER_FIELD_SET(CH_CTRL0, PRESC, cfg->presc) |
                   APB_TIMER_FIELD_SET(CH_CTRL0, MODE, cfg->mode) |
                   (cfg->irq ? APB_TIMER_CH_CTRL0_IE_MASK : 0u);
    *load(t, ch) = cfg->load;
    return HAL_OK;
}

int timer_start(apb_timer_regs_t *t, unsigned ch)
{
    if (!t || ch > 1) return HAL_EINVAL;
    *ctrl(t, ch) |= APB_TIMER_CH_CTRL0_EN_MASK;
    return HAL_OK;
}

int timer_stop(apb_timer_regs_t *t, unsigned ch)
{
    if (!t || ch > 1) return HAL_EINVAL;
    *ctrl(t, ch) &= ~APB_TIMER_CH_CTRL0_EN_MASK;
    return HAL_OK;
}

int timer_restart(apb_timer_regs_t *t, unsigned ch)
{
    if (!t || ch > 1) return HAL_EINVAL;
    *ctrl(t, ch) &= ~APB_TIMER_CH_CTRL0_EN_MASK;
    uint32_t value = *load(t, ch);
    *load(t, ch) = value;
    *ctrl(t, ch) |= APB_TIMER_CH_CTRL0_EN_MASK;
    return HAL_OK;
}

int timer_read_value(apb_timer_regs_t *t, unsigned ch, uint32_t *value)
{
    if (!t || ch > 1 || !value) return HAL_EINVAL;
    *value = ch ? t->CH_VALUE1 : t->CH_VALUE0;
    return HAL_OK;
}

int timer_set_period_us(apb_timer_regs_t *t, unsigned ch, uint32_t pclk_hz, uint32_t us)
{
    if (!t || ch > 1 || !pclk_hz || !us) return HAL_EINVAL;
    uint32_t presc = APB_TIMER_FIELD_GET(CH_CTRL0, PRESC, *ctrl(t, ch));
    uint64_t divisor = 1000000ull * (presc + 1u);
    uint64_t clocks = (uint64_t)pclk_hz * us;
    uint64_t ticks = clocks / divisor + (clocks % divisor != 0u);
    if (!ticks || ticks > 0x100000000ull) return HAL_EINVAL;
    *load(t, ch) = (uint32_t)(ticks - 1u);
    return HAL_OK;
}

int timer_irq_enable(apb_timer_regs_t *t, unsigned ch)
{
    if (!t || ch > 1) return HAL_EINVAL;
    *ctrl(t, ch) |= APB_TIMER_CH_CTRL0_IE_MASK;
    return HAL_OK;
}

int timer_irq_disable(apb_timer_regs_t *t, unsigned ch)
{
    if (!t || ch > 1) return HAL_EINVAL;
    *ctrl(t, ch) &= ~APB_TIMER_CH_CTRL0_IE_MASK;
    return HAL_OK;
}

int timer_irq_status(apb_timer_regs_t *t, unsigned ch)
{
    if (!t || ch > 1) return HAL_EINVAL;
    return (int)(*status(t, ch) & TIMER_IRQ_EXP);
}

int timer_irq_clear(apb_timer_regs_t *t, unsigned ch)
{
    if (!t || ch > 1) return HAL_EINVAL;
    *status(t, ch) = TIMER_IRQ_EXP;
    return HAL_OK;
}
