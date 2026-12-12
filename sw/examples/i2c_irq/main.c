// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
/* i2c_irq -- interrupt-driven repeated-start EEPROM read. */
#include "bsp.h"
#include "hal_i2c.h"

static volatile uint8_t bytes[3];
static volatile unsigned count, done, error;
static void i2c_isr(uint32_t source, void *arg)
{
    (void)source;
    apb_i2c_regs_t *i = arg;
    uint32_t s = i2c_irq_status(i);
    if (s & (I2C_IRQ_NACK | I2C_IRQ_ARBLOST)) {
        error = s & (I2C_IRQ_NACK | I2C_IRQ_ARBLOST);
        i2c_irq_disable(i, I2C_IRQ_NACK | I2C_IRQ_ARBLOST);
    }
    while (i->STATUS & APB_I2C_STATUS_RXNE_MASK) {
        uint8_t b = (uint8_t)i->RXDATA;
        if (count < sizeof bytes) bytes[count++] = b;
    }
    if (s & I2C_IRQ_DONE) {
        i2c_irq_clear(i, I2C_IRQ_DONE);
        if (count == sizeof bytes) done = 1;
    }
}
int main(void)
{
    i2c_config_t cfg = I2C_CONFIG_DEFAULT(400000);
    BSP_CHECK(i2c_init(I2C0, SOC_PCLK_HZ, &cfg) == HAL_OK, 1);
    BSP_CHECK(bsp_irq_register(IRQ_I2C0, i2c_isr, I2C0, 1) == HAL_OK, 2);
    i2c_irq_enable(I2C0, I2C_IRQ_DONE | I2C_IRQ_RXNE | I2C_IRQ_NACK | I2C_IRQ_ARBLOST);
    bsp_irq_enable_external();
    I2C0->CMD = APB_I2C_CMD_START_MASK | 0xa0u;
    I2C0->CMD = 0x20;
    I2C0->CMD = APB_I2C_CMD_START_MASK | 0xa1u;
    I2C0->CMD = APB_I2C_CMD_READ_MASK;
    I2C0->CMD = APB_I2C_CMD_READ_MASK;
    I2C0->CMD = APB_I2C_CMD_READ_MASK | APB_I2C_CMD_NACK_MASK | APB_I2C_CMD_STOP_MASK;
    BSP_CHECK(BSP_WAIT(done || error, 200000), 3);
    BSP_CHECK(!error && count == sizeof bytes, 4);
    for (unsigned n = 0; n < sizeof bytes; ++n) BSP_CHECK(bytes[n] == ((0x20u + n) ^ 0xa5u), 5 + n);
    BSP_CHECK(bsp_irq_count[IRQ_I2C0] > 0, 8);
    i2c_irq_disable(I2C0, 0x1ffu);
    return 0;
}
