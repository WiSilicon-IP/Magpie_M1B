// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
/* i2c_eeprom -- write, repeated-start read and absent-address recovery. */
#include "bsp.h"
#include "hal_i2c.h"

int main(void)
{
    i2c_config_t cfg = I2C_CONFIG_DEFAULT(400000);
    const uint8_t data[] = { 0x10, 0x5a, 0x39, 0xc7, 0x81 };
    uint8_t rx[4];
    BSP_CHECK(i2c_init(I2C0, SOC_PCLK_HZ, &cfg) == HAL_OK, 1);
    BSP_CHECK(i2c_write(I2C0, 0x50, data, sizeof data) == HAL_OK, 2);
    BSP_CHECK(i2c_write_read(I2C0, 0x50, data, 1, rx, sizeof rx) == HAL_OK, 3);
    for (unsigned n = 0; n < sizeof rx; ++n) BSP_CHECK(rx[n] == data[n + 1], 4 + n);
    BSP_CHECK(i2c_probe(I2C0, 0x51) == HAL_ENACK, 8);
    BSP_CHECK(i2c_probe(I2C0, 0x50) == HAL_OK, 9);
    return 0;
}
