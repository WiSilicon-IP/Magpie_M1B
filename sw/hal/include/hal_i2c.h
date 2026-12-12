// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
/*
 * hal_i2c.h -- 7-bit master/slave I2C; four 8-entry command/data FIFOs.
 * Master timing uses CLKDIV and SCLT; i2c_init selects conservative mode
 * timings at or below the requested rate. Nonzero SCLT enables longer
 * START/STOP setup; slave mode uses CLKDIV for data setup.
 */
#ifndef HAL_I2C_H
#define HAL_I2C_H
#include "hal_common.h"
#include "apb_i2c_regs.h"

typedef struct {
    uint32_t scl_hz;
    bool slave;
    uint8_t own_addr;
} i2c_config_t;
#define I2C_CONFIG_DEFAULT(hz) { .scl_hz = (hz), .slave = false, .own_addr = 0 }

#define I2C_IRQ_CMDE    APB_I2C_INT_EN_CMDE_MASK
#define I2C_IRQ_RXNE    APB_I2C_INT_EN_RXNE_MASK
#define I2C_IRQ_NACK    APB_I2C_INT_EN_NACK_MASK
#define I2C_IRQ_ARBLOST APB_I2C_INT_EN_ARBLOST_MASK
#define I2C_IRQ_DONE    APB_I2C_INT_EN_DONE_MASK
#define I2C_IRQ_SADDR   APB_I2C_INT_EN_SADDR_MASK
#define I2C_IRQ_SSTOP   APB_I2C_INT_EN_SSTOP_MASK
#define I2C_IRQ_STXREQ  APB_I2C_INT_EN_STXREQ_MASK
#define I2C_IRQ_SRXNE   APB_I2C_INT_EN_SRXNE_MASK
#define I2C_FIFO_CMD APB_I2C_FIFO_CTRL_CMDFLUSH_MASK
#define I2C_FIFO_RX  APB_I2C_FIFO_CTRL_RXFLUSH_MASK
#define I2C_FIFO_STX APB_I2C_FIFO_CTRL_STXFLUSH_MASK
#define I2C_FIFO_SRX APB_I2C_FIFO_CTRL_SRXFLUSH_MASK

/* Configure instance i using pclk_hz and cfg, enable it; returns HAL_OK or HAL_EINVAL. */
int i2c_init(apb_i2c_regs_t *i, uint32_t pclk_hz, const i2c_config_t *cfg);
/* Write n bytes to 7-bit addr7, ending with STOP; returns HAL status. */
int i2c_write(apb_i2c_regs_t *i, uint8_t addr7, const uint8_t *buf, size_t n);
/* Read n bytes from addr7, NACK the last byte and STOP; returns HAL status. */
int i2c_read(apb_i2c_regs_t *i, uint8_t addr7, uint8_t *buf, size_t n);
/* Write then repeated-START read; both lengths must be nonzero; returns HAL status. */
int i2c_write_read(apb_i2c_regs_t *i, uint8_t addr7, const uint8_t *wbuf, size_t wn, uint8_t *rbuf, size_t rn);
/* Address addr7 for writing and issue STOP; returns HAL_OK or an error. */
int i2c_probe(apb_i2c_regs_t *i, uint8_t addr7);
/* Queue one slave transmit byte; returns HAL_OK, HAL_EBUSY, or HAL_EINVAL. */
int i2c_slave_putc(apb_i2c_regs_t *i, uint8_t byte);
/* Pop a slave receive byte; returns 0..255, HAL_EEMPTY, or HAL_EINVAL. */
int i2c_slave_getc(apb_i2c_regs_t *i);
/* Flush selected I2C_FIFO_* queues; do not flush an active transaction. */
void i2c_fifo_flush(apb_i2c_regs_t *i, uint32_t mask);
/* Discard pending master commands/data, clear errors and release the bus; returns HAL status. */
int i2c_recover(apb_i2c_regs_t *i);
/* Enable selected I2C_IRQ_* causes on instance i. */
static inline void i2c_irq_enable(apb_i2c_regs_t *i, uint32_t m) { i->INT_EN |= m; }
/* Disable selected I2C_IRQ_* causes on instance i. */
static inline void i2c_irq_disable(apb_i2c_regs_t *i, uint32_t m) { i->INT_EN &= ~m; }
/* Return raw pending I2C_IRQ_* causes, including disabled causes. */
static inline uint32_t i2c_irq_status(apb_i2c_regs_t *i) { return i->INT_STAT; }
/* Clear selected sticky causes; level causes clear when their condition clears. */
static inline void i2c_irq_clear(apb_i2c_regs_t *i, uint32_t m) { i->INT_STAT = m; }
#endif
