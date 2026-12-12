// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
/*
 * hal_timer.h -- dual 32-bit down-counter, no FIFO. Each tick is
 * (PRESC + 1) PCLKs; expiration takes (LOAD + 1) ticks. LOAD writes
 * immediately reload VALUE and reset the prescaler. Debug halt freezes both.
 */
#ifndef HAL_TIMER_H
#define HAL_TIMER_H

#include "hal_common.h"
#include "apb_timer_regs.h"

typedef enum {
    TIMER_MODE_PERIODIC = APB_TIMER_CH_CTRL0_MODE_PERIODIC,
    TIMER_MODE_ONESHOT = APB_TIMER_CH_CTRL0_MODE_ONESHOT,
    TIMER_MODE_FREERUN = APB_TIMER_CH_CTRL0_MODE_FREERUN
} timer_mode_t;

typedef struct {
    timer_mode_t mode;
    uint32_t presc;             /* 0..255; tick divisor is presc + 1 */
    uint32_t load;
    bool irq;
} timer_config_t;

#define TIMER_CONFIG_DEFAULT(value) { .mode = TIMER_MODE_PERIODIC, .presc = 0, .load = (value), .irq = false }

/* Per-channel IS bit; the corresponding enable is CH_CTRL.IE (bit 3). */
#define TIMER_IRQ_EXP APB_TIMER_CH_IS0_EXP_MASK

/* Stop both channels, disable their interrupts and clear pending expiry; HAL_OK or HAL_EINVAL. */
int timer_init(apb_timer_regs_t *t);
/* Configure stopped channel 0 or 1 and immediately load VALUE; HAL_OK or HAL_EINVAL. */
int timer_configure(apb_timer_regs_t *t, unsigned ch, const timer_config_t *cfg);
/* Enable a channel without reloading VALUE; HAL_OK or HAL_EINVAL. */
int timer_start(apb_timer_regs_t *t, unsigned ch);
/* Stop a channel, preserving VALUE; HAL_OK or HAL_EINVAL. */
int timer_stop(apb_timer_regs_t *t, unsigned ch);
/* Reload the channel's LOAD, reset its prescaler and start it; HAL_OK or HAL_EINVAL. */
int timer_restart(apb_timer_regs_t *t, unsigned ch);
/* Read a channel's full 32-bit VALUE into value; HAL_OK or HAL_EINVAL. */
int timer_read_value(apb_timer_regs_t *t, unsigned ch, uint32_t *value);
/* Set LOAD for at least us microseconds at pclk_hz with the current PRESC;
 * immediately reloads VALUE. Returns HAL_EINVAL for zero or unrepresentable periods. */
int timer_set_period_us(apb_timer_regs_t *t, unsigned ch, uint32_t pclk_hz, uint32_t us);
/* Enable expiry interrupt for channel 0 or 1; HAL_OK or HAL_EINVAL. */
int timer_irq_enable(apb_timer_regs_t *t, unsigned ch);
/* Disable expiry interrupt for channel 0 or 1 without clearing IS; HAL_OK or HAL_EINVAL. */
int timer_irq_disable(apb_timer_regs_t *t, unsigned ch);
/* Return raw TIMER_IRQ_EXP status (even if disabled), or HAL_EINVAL. */
int timer_irq_status(apb_timer_regs_t *t, unsigned ch);
/* Clear the channel's expiry status with W1C; HAL_OK or HAL_EINVAL. */
int timer_irq_clear(apb_timer_regs_t *t, unsigned ch);

#endif /* HAL_TIMER_H */
