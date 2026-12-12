// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
/* gpio_irq -- exercise rising, falling, both-edge and high-level IRQs. */
#include "bsp.h"
#include "hal_gpio.h"

#define OUT (1u << 8)
#define IN GPIO_IRQ_PIN(0)
static volatile uint32_t count;
static volatile bool level_mode;

static void gpio_isr(uint32_t source, void *arg)
{
    (void)source;
    apb_gpio_regs_t *g = arg;
    uint32_t pending = gpio_irq_status(g) & g->IE;
    if (pending & IN) {
        if (level_mode) gpio_irq_disable(g, IN);
        gpio_irq_clear(g, IN);
        count++;
    }
}

static void prepare(gpio_irq_type_t type)
{
    gpio_irq_disable(GPIO0, IN);
    BSP_CHECK(gpio_irq_config(GPIO0, IN, type) == HAL_OK, 1);
    gpio_irq_clear(GPIO0, IN);
    gpio_irq_enable(GPIO0, IN);
}

int main(void)
{
    gpio_config_t cfg = GPIO_CONFIG_DEFAULT();
    BSP_CHECK(gpio_init(GPIO0, &cfg) == HAL_OK, 2);
    gpio_set_dir(GPIO0, OUT, true);
    BSP_CHECK(bsp_irq_register(IRQ_GPIO0, gpio_isr, GPIO0, 1) == HAL_OK, 3);
    bsp_irq_enable_external();
    prepare(GPIO_EDGE_RISING);
    gpio_set(GPIO0, OUT);
    BSP_CHECK(BSP_WAIT(count == 1, 10000), 4);
    gpio_irq_disable(GPIO0, IN);
    prepare(GPIO_EDGE_FALLING);
    gpio_clear(GPIO0, OUT);
    BSP_CHECK(BSP_WAIT(count == 2, 10000), 5);
    gpio_irq_disable(GPIO0, IN);
    prepare(GPIO_EDGE_BOTH);
    gpio_set(GPIO0, OUT);
    BSP_CHECK(BSP_WAIT(count == 3, 10000), 6);
    gpio_clear(GPIO0, OUT);
    BSP_CHECK(BSP_WAIT(count == 4, 10000), 7);
    gpio_irq_disable(GPIO0, IN);
    level_mode = true;
    prepare(GPIO_LEVEL_HIGH);
    gpio_set(GPIO0, OUT);
    BSP_CHECK(BSP_WAIT(count == 5, 10000), 8);
    gpio_clear(GPIO0, OUT);
    BSP_CHECK(BSP_WAIT((gpio_read(GPIO0) & IN) == 0, 1000), 9);
    gpio_irq_clear(GPIO0, IN);
    BSP_CHECK((gpio_irq_status(GPIO0) & IN) == 0, 10);
    BSP_CHECK(count == 5, 11);
    return 0;
}
