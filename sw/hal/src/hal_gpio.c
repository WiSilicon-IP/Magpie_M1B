// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
/* hal_gpio.c -- APB GPIO driver. */
#include "hal_gpio.h"

int gpio_init(apb_gpio_regs_t *g, const gpio_config_t *cfg)
{
    if (!g || !cfg) return HAL_EINVAL;
    g->IE = 0;
    g->OE = 0;
    g->DOUT = cfg->initial_output;
    g->IS = GPIO_IRQ_ALL;
    return HAL_OK;
}

void gpio_set_dir(apb_gpio_regs_t *g, uint32_t mask, bool output)
{
    if (output) g->OE |= mask;
    else g->OE &= ~mask;
}
void gpio_write(apb_gpio_regs_t *g, uint32_t value) { g->DOUT = value; }
void gpio_set(apb_gpio_regs_t *g, uint32_t mask) { g->DOUT_SET = mask; }
void gpio_clear(apb_gpio_regs_t *g, uint32_t mask) { g->DOUT_CLR = mask; }
void gpio_toggle(apb_gpio_regs_t *g, uint32_t mask) { g->DOUT_TGL = mask; }
uint32_t gpio_read(apb_gpio_regs_t *g) { return g->DIN; }

int gpio_pin_set_dir(apb_gpio_regs_t *g, uint32_t pin, bool output)
{
    if (!g || pin >= 32u) return HAL_EINVAL;
    gpio_set_dir(g, 1u << pin, output);
    return HAL_OK;
}
int gpio_pin_write(apb_gpio_regs_t *g, uint32_t pin, bool value)
{
    if (!g || pin >= 32u) return HAL_EINVAL;
    if (value) gpio_set(g, 1u << pin);
    else gpio_clear(g, 1u << pin);
    return HAL_OK;
}
int gpio_pin_toggle(apb_gpio_regs_t *g, uint32_t pin)
{
    if (!g || pin >= 32u) return HAL_EINVAL;
    gpio_toggle(g, 1u << pin);
    return HAL_OK;
}
int gpio_pin_read(apb_gpio_regs_t *g, uint32_t pin)
{
    if (!g || pin >= 32u) return HAL_EINVAL;
    return (int)((gpio_read(g) >> pin) & 1u);
}

int gpio_irq_config(apb_gpio_regs_t *g, uint32_t mask, gpio_irq_type_t type)
{
    if (!g || type < GPIO_LEVEL_HIGH || type > GPIO_EDGE_BOTH) return HAL_EINVAL;
    uint32_t itype = g->ITYPE & ~mask;
    uint32_t ipol = g->IPOL & ~mask;
    uint32_t iboth = g->IBOTH & ~mask;
    if (type == GPIO_EDGE_RISING || type == GPIO_EDGE_FALLING || type == GPIO_EDGE_BOTH)
        itype |= mask;
    if (type == GPIO_LEVEL_HIGH || type == GPIO_EDGE_RISING) ipol |= mask;
    if (type == GPIO_EDGE_BOTH) iboth |= mask;
    g->ITYPE = itype;
    g->IPOL = ipol;
    g->IBOTH = iboth;
    return HAL_OK;
}
void gpio_irq_enable(apb_gpio_regs_t *g, uint32_t mask) { g->IE |= mask; }
void gpio_irq_disable(apb_gpio_regs_t *g, uint32_t mask) { g->IE &= ~mask; }
uint32_t gpio_irq_status(apb_gpio_regs_t *g) { return g->IS; }
void gpio_irq_clear(apb_gpio_regs_t *g, uint32_t mask) { g->IS = mask; }
