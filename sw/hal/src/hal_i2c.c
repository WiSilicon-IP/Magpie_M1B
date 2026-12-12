// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
/* hal_i2c.c -- apb_i2c driver. */
#include "hal_i2c.h"

#define ERRORS (I2C_IRQ_NACK | I2C_IRQ_ARBLOST)
#define STOP_ONLY (APB_I2C_CMD_STOP_MASK | APB_I2C_CMD_NOBYTE_MASK)

int i2c_init(apb_i2c_regs_t *i, uint32_t pclk_hz, const i2c_config_t *cfg)
{
    if (!i || !cfg || !cfg->scl_hz || cfg->own_addr > 0x7f || !pclk_hz) return HAL_EINVAL;
    if (cfg->scl_hz > 1000000u) return HAL_EINVAL;
    /* One base tick also sets START/STOP and data setup/hold. Round up,
       including bus-free and STOP setup margins for the selected mode. */
    uint32_t min_tick_ns = cfg->scl_hz <= 100000u ? 2400u :
                           cfg->scl_hz <= 400000u ? 625u : 280u;
    uint32_t min_low_ns = cfg->scl_hz <= 100000u ? 4800u :
                          cfg->scl_hz <= 400000u ? 1350u : 550u;
    uint64_t denom = 4ull * cfg->scl_hz;
    uint64_t ticks = ((uint64_t)pclk_hz + denom - 1u) / denom;
    uint64_t required_tick = ((uint64_t)pclk_hz * min_tick_ns + 999999999u) / 1000000000u;
    if (ticks < required_tick) ticks = required_tick;
    if (ticks < 8 || ticks > 65536) return HAL_EINVAL;
    uint64_t low = ((uint64_t)pclk_hz * min_low_ns + 999999999u) / 1000000000u;
    uint64_t extra = low > 2u * ticks ? low - 2u * ticks : 0u;
    if (extra > 65535u) return HAL_EINVAL;
    i->CTRL = 0;
    i->INT_EN = 0;
    i->CLKDIV = (uint32_t)ticks - 1u;
    /* A nonzero setting enables the longer START/STOP setup phases. */
    i->SCLT = (uint32_t)extra |
              (cfg->scl_hz <= 100000u ? (1u << 16) : 0u);
    i->SADDR = cfg->own_addr;
    i->FIFO_CTRL = I2C_FIFO_CMD | I2C_FIFO_RX | I2C_FIFO_STX | I2C_FIFO_SRX;
    i->INT_STAT = 0x1ffu;
    i->CTRL = APB_I2C_CTRL_EN_MASK | (cfg->slave ? APB_I2C_CTRL_SLVEN_MASK : 0u);
    return HAL_OK;
}

void i2c_fifo_flush(apb_i2c_regs_t *i, uint32_t mask) { if (i) i->FIFO_CTRL = mask & 15u; }

static int command(apb_i2c_regs_t *i, uint32_t cmd)
{
    i->INT_STAT = I2C_IRQ_DONE;
    i->CMD = cmd;
    for (uint32_t t = 0; t < HAL_POLL_LIMIT; ++t) {
        uint32_t s = i->INT_STAT;
        if (s & I2C_IRQ_ARBLOST) return HAL_EARB;
        if (s & I2C_IRQ_NACK) return HAL_ENACK;
        if (s & I2C_IRQ_DONE) return HAL_OK;
    }
    return HAL_ETIMEOUT;
}

int i2c_recover(apb_i2c_regs_t *i)
{
    if (!i) return HAL_EINVAL;
    uint32_t s = i->INT_STAT;
    i->FIFO_CTRL = I2C_FIFO_CMD | I2C_FIFO_RX;
    i->INT_STAT = ERRORS | I2C_IRQ_DONE;
    if (s & I2C_IRQ_NACK) {
        int r = command(i, STOP_ONLY);
        if (r == HAL_OK) return HAL_OK;
    } else if (!(i->STATUS & (APB_I2C_STATUS_MBUSY_MASK | APB_I2C_STATUS_BUSBUSY_MASK)) || (s & I2C_IRQ_ARBLOST)) {
        return HAL_OK;
    }
    /* A stuck or timed-out engine must be reset; this releases our pins. */
    uint32_t ctrl = i->CTRL;
    i->CTRL = 0;
    i->FIFO_CTRL = I2C_FIFO_CMD | I2C_FIFO_RX;
    i->INT_STAT = ERRORS | I2C_IRQ_DONE;
    i->CTRL = ctrl;
    return HAL_ETIMEOUT;
}

static int transfer(apb_i2c_regs_t *i, uint8_t addr, const uint8_t *w, size_t wn, uint8_t *r, size_t rn, bool probe)
{
    if (!i || addr > 0x7f || (wn && !w) || (rn && !r) || (!wn && !rn && !probe)) return HAL_EINVAL;
    if (!(i->CTRL & APB_I2C_CTRL_EN_MASK)) return HAL_EINVAL;
    if ((i->STATUS & (APB_I2C_STATUS_MBUSY_MASK | APB_I2C_STATUS_BUSBUSY_MASK)) || !(i->STATUS & APB_I2C_STATUS_CMDE_MASK)) return HAL_EBUSY;
    if (i->INT_STAT & ERRORS) return (i->INT_STAT & I2C_IRQ_ARBLOST) ? HAL_EARB : HAL_ENACK;
    int rc;
    if (wn || probe) {
        rc = command(i, APB_I2C_CMD_START_MASK | ((uint32_t)addr << 1) | (probe ? APB_I2C_CMD_STOP_MASK : 0u));
        if (rc != HAL_OK) goto fail;
        for (size_t n = 0; n < wn; ++n) {
            rc = command(i, w[n] | ((n + 1 == wn && !rn) ? APB_I2C_CMD_STOP_MASK : 0u));
            if (rc != HAL_OK) goto fail;
        }
    }
    if (rn) {
        rc = command(i, APB_I2C_CMD_START_MASK | ((uint32_t)addr << 1) | 1u);
        if (rc != HAL_OK) goto fail;
        for (size_t n = 0; n < rn; ++n) {
            uint32_t cmd = APB_I2C_CMD_READ_MASK;
            if (n + 1 == rn) cmd |= APB_I2C_CMD_NACK_MASK | APB_I2C_CMD_STOP_MASK;
            rc = command(i, cmd);
            if (rc != HAL_OK) goto fail;
            if (!(i->STATUS & APB_I2C_STATUS_RXNE_MASK)) { rc = HAL_EIO; goto fail; }
            r[n] = (uint8_t)i->RXDATA;
        }
    }
    return HAL_OK;
fail:
    (void)i2c_recover(i);
    return rc;
}
int i2c_write(apb_i2c_regs_t *i, uint8_t a, const uint8_t *b, size_t n) { return transfer(i, a, b, n, 0, 0, false); }
int i2c_read(apb_i2c_regs_t *i, uint8_t a, uint8_t *b, size_t n) { return transfer(i, a, 0, 0, b, n, false); }
int i2c_write_read(apb_i2c_regs_t *i, uint8_t a, const uint8_t *w, size_t wn, uint8_t *r, size_t rn)
{ if (!wn || !rn) return HAL_EINVAL; return transfer(i, a, w, wn, r, rn, false); }
int i2c_probe(apb_i2c_regs_t *i, uint8_t a) { return transfer(i, a, 0, 0, 0, 0, true); }
int i2c_slave_putc(apb_i2c_regs_t *i, uint8_t b)
{
    if (!i) return HAL_EINVAL;
    if (APB_I2C_FIELD_GET(STATUS, STXLVL, i->STATUS) >= 8) return HAL_EBUSY;
    i->STXDATA = b; return HAL_OK;
}
int i2c_slave_getc(apb_i2c_regs_t *i)
{
    if (!i) return HAL_EINVAL;
    if (!(i->STATUS & APB_I2C_STATUS_SRXNE_MASK)) return HAL_EEMPTY;
    return (int)(i->SRXDATA & 255u);
}
