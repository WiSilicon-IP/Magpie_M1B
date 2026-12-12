// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
/* gpio_poll -- exercise output aliases and the bit 8 -> bit 0 testbench wire. */
#include "bsp.h"
#include "hal_gpio.h"

#define OUT (1u << 8)
#define IN  (1u << 0)

int main(void)
{
    gpio_config_t cfg = GPIO_CONFIG_DEFAULT();
    BSP_CHECK(gpio_init(GPIO0, &cfg) == HAL_OK, 1);
    BSP_CHECK(GPIO0->OE == 0 && GPIO0->IE == 0, 2);
    gpio_set_dir(GPIO0, OUT | IN, true);
    BSP_CHECK(gpio_pin_set_dir(GPIO0, 0, false) == HAL_OK, 3);
    BSP_CHECK(GPIO0->OE == OUT, 4);
    gpio_write(GPIO0, OUT | (1u << 9));
    BSP_CHECK(BSP_WAIT(gpio_read(GPIO0) == IN, 1000), 5);
    gpio_clear(GPIO0, OUT);
    BSP_CHECK(BSP_WAIT(gpio_read(GPIO0) == 0, 1000), 6);
    BSP_CHECK(GPIO0->DOUT == (1u << 9), 7);
    gpio_set(GPIO0, OUT);
    BSP_CHECK(BSP_WAIT(gpio_pin_read(GPIO0, 0) == 1, 1000), 8);
    gpio_toggle(GPIO0, OUT);
    BSP_CHECK(BSP_WAIT(gpio_pin_read(GPIO0, 0) == 0, 1000), 9);
    BSP_CHECK(gpio_pin_write(GPIO0, 8, true) == HAL_OK, 10);
    BSP_CHECK(BSP_WAIT(gpio_read(GPIO0) == IN, 1000), 11);
    BSP_CHECK(gpio_pin_toggle(GPIO0, 8) == HAL_OK, 12);
    BSP_CHECK(BSP_WAIT(gpio_read(GPIO0) == 0, 1000), 13);
    BSP_CHECK(gpio_pin_read(GPIO0, 32) == HAL_EINVAL, 14);
    return 0;
}
