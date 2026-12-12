// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
/*
 * uart_irq -- interrupt-driven UART receive: the RX threshold and RX timeout
 * interrupts drain the FIFO into a ring buffer. Uses internal loopback so it
 * runs without external wiring; on a board, drop cfg.loopback.
 */
#include "bsp.h"
#include "hal_uart.h"

#define RB_SIZE 32u
static volatile uint8_t  rb[RB_SIZE];
static volatile uint32_t rb_head, rb_tail;

static void uart_isr(uint32_t src, void *arg)
{
    (void)src;
    apb_uart_regs_t *u = arg;
    int c;
    while ((c = uart_try_getc(u)) != HAL_EEMPTY) {
        if (c >= 0) { rb[rb_head % RB_SIZE] = (uint8_t)c; rb_head++; }
    }
    uart_irq_clear(u, UART_IRQ_RXTO);   /* sticky; RXTHR is a level and is now low */
}

int main(void)
{
    static const char msg[] = "Magpie IRQ";
    uart_config_t cfg = UART_CONFIG_DEFAULT(BSP_CONSOLE_BAUD);
    cfg.loopback = true;
    BSP_CHECK(uart_init(UART0, SOC_PCLK_HZ, &cfg) == HAL_OK, 1);
    uart_set_fifo_threshold(UART0, 0, 3);            /* RX irq at >= 4 bytes */
    BSP_CHECK(bsp_irq_register(IRQ_UART0, uart_isr, UART0, 1) == HAL_OK, 2);
    uart_irq_enable(UART0, UART_IRQ_RXTHR | UART_IRQ_RXTO);
    bsp_irq_enable_external();

    uart_write(UART0, msg, sizeof msg - 1);          /* 10 bytes: 2x threshold + tail via RXTO */
    BSP_CHECK(BSP_WAIT(rb_head == sizeof msg - 1, 200000), 3);
    for (uint32_t i = 0; i < sizeof msg - 1; i++) BSP_CHECK(rb[i] == (uint8_t)msg[i], 0x10 + i);
    BSP_CHECK(bsp_irq_count[IRQ_UART0] >= 2, 4);     /* threshold + timeout */

    uart_irq_disable(UART0, UART_IRQ_RXTHR | UART_IRQ_RXTO);
    bsp_console_init();
    bsp_printf("uart_irq: %u bytes in %u interrupts\n", (unsigned)rb_head, (unsigned)bsp_irq_count[IRQ_UART0]);
    uart_flush(UART0);
    return 0;
}
