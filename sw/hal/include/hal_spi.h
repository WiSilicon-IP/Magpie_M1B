// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
/*
 * hal_spi.h -- APB SPI master/slave, 8-entry TX and RX frame FIFOs.
 * Master SCK = PCLK / (2 * (CLKDIV.DIV + 1)); slave SCK <= PCLK/8.
 */
#ifndef HAL_SPI_H
#define HAL_SPI_H

#include "hal_common.h"
#include "apb_spi_regs.h"

typedef struct {
    uint32_t clk_hz;       /* maximum master SCK frequency */
    uint8_t mode;          /* CPOL:CPHA, 0..3 */
    uint8_t frame_bits;    /* 8, 16 or 32 */
    bool lsb_first;
    bool master;
    bool loopback;         /* master MOSI to MISO */
} spi_config_t;

#define SPI_CONFIG_DEFAULT(hz) { .clk_hz = (hz), .mode = 0, .frame_bits = 8, .lsb_first = false, .master = true, .loopback = false }

#define SPI_IRQ_TXWM  APB_SPI_INT_EN_TXWM_MASK
#define SPI_IRQ_RXWM  APB_SPI_INT_EN_RXWM_MASK
#define SPI_IRQ_RXOVF APB_SPI_INT_EN_RXOVF_MASK
#define SPI_IRQ_TXUNF APB_SPI_INT_EN_TXUNF_MASK
#define SPI_IRQ_DONE  APB_SPI_INT_EN_DONE_MASK

/* Configure and enable s using pclk_hz and cfg; returns HAL_OK, HAL_EINVAL or HAL_EBUSY. */
int spi_init(apb_spi_regs_t *s, uint32_t pclk_hz, const spi_config_t *cfg);
/* Select a CS index 0..3; returns HAL_OK, HAL_EINVAL or HAL_EBUSY. */
int spi_cs_select(apb_spi_regs_t *s, unsigned cs);
/* Set manual CS and assert or deassert it; returns HAL_OK or HAL_EINVAL. */
int spi_cs_manual(apb_spi_regs_t *s, bool asserted);
/* Restore automatic CS control when idle; returns HAL_OK, HAL_EINVAL or HAL_EBUSY. */
int spi_cs_auto(apb_spi_regs_t *s);
/* Transfer n frames, using zero for null tx and discarding data for null rx.
 * Buffers contain aligned uint8_t, uint16_t or uint32_t elements according to
 * frame_bits; returns HAL_OK or a HAL error. FIFOs must initially be empty.
 * Automatic CS may toggle between frames; use manual CS to keep it asserted.
 * A timeout can leave a queued or active frame; recover when idle. */
int spi_transfer(apb_spi_regs_t *s, const void *tx, void *rx, size_t n);
/* Send n frames from tx, discarding received frames; returns HAL_OK or a HAL error. */
int spi_write(apb_spi_regs_t *s, const void *tx, size_t n);
/* Receive n frames into rx by transmitting zeros; returns HAL_OK or a HAL error. */
int spi_read(apb_spi_regs_t *s, void *rx, size_t n);
/* Set TX <= tx and RX > rx interrupt watermarks (0..7); returns HAL_OK or HAL_EINVAL. */
int spi_set_watermarks(apb_spi_regs_t *s, unsigned tx, unsigned rx);
/* Flush selected FIFOs while idle, preserving watermarks; returns HAL_OK or an error. */
int spi_fifo_flush(apb_spi_regs_t *s, bool tx, bool rx);
/* Enable interrupt mask bits on s; caller serializes access with the ISR. */
static inline void spi_irq_enable(apb_spi_regs_t *s, uint32_t mask) { s->INT_EN |= mask; }
/* Disable interrupt mask bits on s; caller serializes access with the ISR. */
static inline void spi_irq_disable(apb_spi_regs_t *s, uint32_t mask) { s->INT_EN &= ~mask; }
/* Return raw interrupt status bits, including disabled causes. */
static inline uint32_t spi_irq_status(apb_spi_regs_t *s) { return s->INT_STAT; }
/* Clear sticky DONE/RXOVF/TXUNF bits; watermark causes reflect FIFO levels. */
static inline void spi_irq_clear(apb_spi_regs_t *s, uint32_t mask) { s->INT_STAT = mask; }

#endif
