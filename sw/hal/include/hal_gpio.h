// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
/*
 * hal_gpio.h -- 32-pin APB GPIO with atomic output aliases and per-pin IRQs.
 * Inputs use a two-PCLK synchronizer; there is no FIFO or clock divider.
 */
#ifndef HAL_GPIO_H
#define HAL_GPIO_H

#include "hal_common.h"
#include "apb_gpio_regs.h"

typedef struct {
    uint32_t initial_output;  /* DOUT value before any output is enabled */
} gpio_config_t;
#define GPIO_CONFIG_DEFAULT() { .initial_output = 0u }

typedef enum {
    GPIO_LEVEL_HIGH, GPIO_LEVEL_LOW, GPIO_EDGE_RISING,
    GPIO_EDGE_FALLING, GPIO_EDGE_BOTH
} gpio_irq_type_t;
/* Each bit corresponds directly to the same pin's IE and IS bit. */
#define GPIO_IRQ_PIN(pin) (1u << (pin)) /* pin must be 0..31 */
#define GPIO_IRQ_ALL APB_GPIO_IE_VAL_MASK

/* Initialize g with cfg, disable interrupts and outputs, and clear pending IS;
 * returns HAL_OK or HAL_EINVAL. Active levels can immediately set IS again. */
int gpio_init(apb_gpio_regs_t *g, const gpio_config_t *cfg);
/* Set direction for mask: output=true enables output, false selects input. */
void gpio_set_dir(apb_gpio_regs_t *g, uint32_t mask, bool output);
/* Replace the entire DOUT value with value. */
void gpio_write(apb_gpio_regs_t *g, uint32_t value);
/* Atomically set the DOUT bits in mask. */
void gpio_set(apb_gpio_regs_t *g, uint32_t mask);
/* Atomically clear the DOUT bits in mask. */
void gpio_clear(apb_gpio_regs_t *g, uint32_t mask);
/* Atomically toggle the DOUT bits in mask. */
void gpio_toggle(apb_gpio_regs_t *g, uint32_t mask);
/* Return all synchronized DIN bits from g. */
uint32_t gpio_read(apb_gpio_regs_t *g);
/* Set pin direction; returns HAL_EINVAL for pin >= 32 or null g. */
int gpio_pin_set_dir(apb_gpio_regs_t *g, uint32_t pin, bool output);
/* Write a pin atomically; returns HAL_EINVAL for pin >= 32 or null g. */
int gpio_pin_write(apb_gpio_regs_t *g, uint32_t pin, bool value);
/* Toggle a pin atomically; returns HAL_EINVAL for pin >= 32 or null g. */
int gpio_pin_toggle(apb_gpio_regs_t *g, uint32_t pin);
/* Read a synchronized pin as 0 or 1; returns HAL_EINVAL for invalid arguments. */
int gpio_pin_read(apb_gpio_regs_t *g, uint32_t pin);
/* Configure mask's trigger type; returns HAL_OK or HAL_EINVAL. Disable the
 * affected IRQs before changing type and clear stale IS before enabling. */
int gpio_irq_config(apb_gpio_regs_t *g, uint32_t mask, gpio_irq_type_t type);
/* Enable the IE bits in mask. */
void gpio_irq_enable(apb_gpio_regs_t *g, uint32_t mask);
/* Disable the IE bits in mask; event recording in IS continues. */
void gpio_irq_disable(apb_gpio_regs_t *g, uint32_t mask);
/* Return raw IS bits, including events for disabled interrupts. */
uint32_t gpio_irq_status(apb_gpio_regs_t *g);
/* Write one to clear IS bits in mask; active levels immediately reassert. */
void gpio_irq_clear(apb_gpio_regs_t *g, uint32_t mask);

#endif /* HAL_GPIO_H */
