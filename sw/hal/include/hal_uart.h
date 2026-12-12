// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
/*
 * hal_uart.h -- apb_uart driver (16x oversampling, 16-entry TX/RX FIFOs).
 * baud = PCLK / (16 * (BAUD.DIV + 1)).
 */
#ifndef HAL_UART_H
#define HAL_UART_H

#include "hal_common.h"
#include "apb_uart_regs.h"

typedef enum { UART_PARITY_NONE = 0, UART_PARITY_EVEN = 1, UART_PARITY_ODD = 2 } uart_parity_t;

typedef struct {
    uint32_t      baud;        /* bits per second */
    uint8_t       data_bits;   /* 5..8 */
    uart_parity_t parity;
    uint8_t       stop_bits;   /* 1 or 2 */
    bool          loopback;    /* internal TX->RX loop (CTRL.LOOP) */
} uart_config_t;

#define UART_CONFIG_DEFAULT(b) { .baud = (b), .data_bits = 8, .parity = UART_PARITY_NONE, .stop_bits = 1, .loopback = false }

/* Interrupt cause bits for uart_irq_enable()/uart_irq_status()/uart_irq_clear():
 * same bit positions as IE/IS. TXTHR/RXTHR are levels (cleared by filling /
 * draining the FIFO), the others are sticky (write 1 to clear). */
#define UART_IRQ_TXTHR  APB_UART_IE_TXTHR_MASK  /* TX level <= TXTHR */
#define UART_IRQ_RXTHR  APB_UART_IE_RXTHR_MASK  /* RX level >  RXTHR */
#define UART_IRQ_RXTO   APB_UART_IE_RXTO_MASK   /* RX idle with data */
#define UART_IRQ_RXOVR  APB_UART_IE_RXOVR_MASK
#define UART_IRQ_PERR   APB_UART_IE_PERR_MASK
#define UART_IRQ_FERR   APB_UART_IE_FERR_MASK
#define UART_IRQ_TXOVR  APB_UART_IE_TXOVR_MASK

/* Configure and enable TX+RX, flush FIFOs, disable interrupts.
 * Returns HAL_EINVAL for an unreachable baud (> 2 % error). */
int  uart_init(apb_uart_regs_t *u, uint32_t pclk_hz, const uart_config_t *cfg);
/* Divider for a baud rate (rounded to nearest). */
uint32_t uart_baud_div(uint32_t pclk_hz, uint32_t baud);

/* Blocking single byte. */
void uart_putc(apb_uart_regs_t *u, uint8_t c);
/* Non-blocking: HAL_OK or HAL_EBUSY if the TX FIFO is full. */
int  uart_try_putc(apb_uart_regs_t *u, uint8_t c);
/* Blocking with timeout (poll count, 0 = forever): byte, or HAL_ETIMEOUT,
 * or HAL_EIO if the byte had a parity/framing error. */
int  uart_getc(apb_uart_regs_t *u, uint32_t timeout);
/* Non-blocking: byte or HAL_EEMPTY. */
int  uart_try_getc(apb_uart_regs_t *u);
void uart_write(apb_uart_regs_t *u, const void *buf, size_t len);
/* Read up to len bytes, returns the number read before the timeout. */
size_t uart_read(apb_uart_regs_t *u, void *buf, size_t len, uint32_t timeout);
/* Wait until the TX FIFO is empty and the last stop bit has left. */
void uart_flush(apb_uart_regs_t *u);

/* FIFO thresholds 0..15 and interrupt control. */
void uart_set_fifo_threshold(apb_uart_regs_t *u, uint32_t tx_thr, uint32_t rx_thr);
static inline void uart_irq_enable(apb_uart_regs_t *u, uint32_t m)  { u->IE |= m; }
static inline void uart_irq_disable(apb_uart_regs_t *u, uint32_t m) { u->IE &= ~m; }
static inline uint32_t uart_irq_status(apb_uart_regs_t *u) { return u->IS & u->IE; }
static inline void uart_irq_clear(apb_uart_regs_t *u, uint32_t m) { u->IS = m; }
static inline bool uart_rx_ready(apb_uart_regs_t *u) { return !(u->STATUS & APB_UART_STATUS_RXEMPTY_MASK); }
static inline bool uart_tx_full(apb_uart_regs_t *u)  { return (u->STATUS & APB_UART_STATUS_TXFULL_MASK) != 0; }

#endif /* HAL_UART_H */
