// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
/* hal_uart.c -- apb_uart driver. */
#include "hal_uart.h"

uint32_t uart_baud_div(uint32_t pclk_hz, uint32_t baud)
{
    uint32_t d = 16u * baud;
    uint32_t n = (pclk_hz + d / 2u) / d;   /* = DIV + 1 */
    return n ? n - 1u : 0u;
}

int uart_init(apb_uart_regs_t *u, uint32_t pclk_hz, const uart_config_t *cfg)
{
    if (!cfg || cfg->baud == 0 || cfg->data_bits < 5 || cfg->data_bits > 8 ||
        (cfg->stop_bits != 1 && cfg->stop_bits != 2))
        return HAL_EINVAL;
    uint32_t div = uart_baud_div(pclk_hz, cfg->baud);
    if (div > 0xFFFFu) return HAL_EINVAL;
    uint32_t actual = pclk_hz / (16u * (div + 1u));
    uint32_t err = actual > cfg->baud ? actual - cfg->baud : cfg->baud - actual;
    if (err * 50u > cfg->baud) return HAL_EINVAL;            /* > 2 % */

    /* Let any character in flight finish before changing the format. */
    if (u->CTRL & APB_UART_CTRL_TXEN_MASK) uart_flush(u);
    u->CTRL = 0;
    u->IE = 0;
    u->BAUD = div;
    u->FIFOCTRL = APB_UART_FIFOCTRL_RXFLUSH_MASK | APB_UART_FIFOCTRL_TXFLUSH_MASK;
    u->IS = 0xFFFFFFFFu;
    uint32_t ctrl = APB_UART_CTRL_TXEN_MASK | APB_UART_CTRL_RXEN_MASK |
                    APB_UART_FIELD_SET(CTRL, DBITS, cfg->data_bits - 5u);
    if (cfg->parity != UART_PARITY_NONE) ctrl |= APB_UART_CTRL_PAREN_MASK;
    if (cfg->parity == UART_PARITY_ODD)  ctrl |= APB_UART_CTRL_PARODD_MASK;
    if (cfg->stop_bits == 2)             ctrl |= APB_UART_CTRL_STOP2_MASK;
    if (cfg->loopback)                   ctrl |= APB_UART_CTRL_LOOP_MASK;
    u->CTRL = ctrl;
    return HAL_OK;
}

int uart_try_putc(apb_uart_regs_t *u, uint8_t c)
{
    if (u->STATUS & APB_UART_STATUS_TXFULL_MASK) return HAL_EBUSY;
    u->TXDATA = c;
    return HAL_OK;
}

void uart_putc(apb_uart_regs_t *u, uint8_t c)
{
    while (u->STATUS & APB_UART_STATUS_TXFULL_MASK) { }
    u->TXDATA = c;
}

int uart_try_getc(apb_uart_regs_t *u)
{
    uint32_t d = u->RXDATA;                       /* reading pops */
    if (d & APB_UART_RXDATA_EMPTY_MASK) return HAL_EEMPTY;
    if (d & (APB_UART_RXDATA_PERR_MASK | APB_UART_RXDATA_FERR_MASK)) return HAL_EIO;
    return (int)(d & 0xFFu);
}

int uart_getc(apb_uart_regs_t *u, uint32_t timeout)
{
    for (;;) {
        int r = uart_try_getc(u);
        if (r != HAL_EEMPTY) return r;
        if (timeout && --timeout == 0) return HAL_ETIMEOUT;
    }
}

void uart_write(apb_uart_regs_t *u, const void *buf, size_t len)
{
    const uint8_t *p = buf;
    while (len--) uart_putc(u, *p++);
}

size_t uart_read(apb_uart_regs_t *u, void *buf, size_t len, uint32_t timeout)
{
    uint8_t *p = buf;
    size_t n = 0;
    while (n < len) {
        int r = uart_getc(u, timeout);
        if (r == HAL_ETIMEOUT) break;
        if (r >= 0) p[n++] = (uint8_t)r;
    }
    return n;
}

void uart_flush(apb_uart_regs_t *u)
{
    while ((u->STATUS & (APB_UART_STATUS_TXEMPTY_MASK | APB_UART_STATUS_TXBUSY_MASK))
           != APB_UART_STATUS_TXEMPTY_MASK) { }
}

void uart_set_fifo_threshold(apb_uart_regs_t *u, uint32_t tx_thr, uint32_t rx_thr)
{
    u->FIFOCTRL = APB_UART_FIELD_SET(FIFOCTRL, TXTHR, tx_thr) | APB_UART_FIELD_SET(FIFOCTRL, RXTHR, rx_thr);
}
