// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
/*
 * power_irq -- interrupt-driven peripheral workload for activity (SAIF)
 * capture: Timer channel 0 periodic interrupt (toggles a GPIO), UART TX fed
 * from its TX-threshold interrupt, CPU otherwise idle-spinning, for
 * POWER_RUN_CYCLES of mtime.
 */
#include "bsp.h"
#include "hal_timer.h"
#include "hal_uart.h"
#include "hal_gpio.h"

#ifndef POWER_RUN_CYCLES
#define POWER_RUN_CYCLES 70000u
#endif
#define TICK_CYCLES 2000u

static const char msg[] = "Magpie M1B power workload 0123456789\n";
static volatile uint32_t ticks, tx_bytes, tx_pos;
static volatile bool     tx_stop;

static void timer_isr(uint32_t src, void *arg)
{
    (void)src; (void)arg;
    timer_irq_clear(TIMER0, 0);
    gpio_toggle(GPIO0, 1u << 8);
    ticks++;
}

static void uart_isr(uint32_t src, void *arg)
{
    (void)src; (void)arg;
    if (tx_stop) { uart_irq_disable(UART0, UART_IRQ_TXTHR); return; }
    while (uart_try_putc(UART0, (uint8_t)msg[tx_pos]) == HAL_OK) {   /* fill the FIFO */
        tx_pos = (tx_pos + 1u) % (sizeof msg - 1u);
        tx_bytes++;
    }
}

int main(void)
{
    uart_config_t ucfg = UART_CONFIG_DEFAULT(BSP_CONSOLE_BAUD);
    BSP_CHECK(uart_init(UART0, SOC_PCLK_HZ, &ucfg) == HAL_OK, 1);
    uart_set_fifo_threshold(UART0, 4, 0);                 /* refill at <= 4 queued */

    gpio_config_t gcfg = GPIO_CONFIG_DEFAULT();
    BSP_CHECK(gpio_init(GPIO0, &gcfg) == HAL_OK, 2);
    gpio_set_dir(GPIO0, 1u << 8, true);

    timer_config_t tcfg = TIMER_CONFIG_DEFAULT(TICK_CYCLES - 1u);
    BSP_CHECK(timer_init(TIMER0) == HAL_OK, 3);
    BSP_CHECK(timer_configure(TIMER0, 0, &tcfg) == HAL_OK, 4);

    BSP_CHECK(bsp_irq_register(IRQ_TIMER0, timer_isr, NULL, 2) == HAL_OK, 5);
    BSP_CHECK(bsp_irq_register(IRQ_UART0, uart_isr, NULL, 1) == HAL_OK, 6);
    BSP_CHECK(timer_irq_enable(TIMER0, 0) == HAL_OK, 7);
    uart_irq_enable(UART0, UART_IRQ_TXTHR);
    bsp_irq_enable_external();
    BSP_CHECK(timer_start(TIMER0, 0) == HAL_OK, 8);

#ifdef POWER_MTIME_LOOP
    /* Reproducer for the lost-load-on-interrupt core issue (2026-11-26):
     * polling CLINT mtime while interrupts arrive can return a corrupt value. */
    uint64_t t0 = bsp_mtime();
    while (bsp_mtime() - t0 < POWER_RUN_CYCLES) cpu_relax();
#else
    while (ticks < POWER_RUN_CYCLES / TICK_CYCLES) cpu_relax();
#endif

    tx_stop = true;
    timer_stop(TIMER0, 0);
    timer_irq_disable(TIMER0, 0);
    uart_irq_disable(UART0, UART_IRQ_TXTHR);
    uart_flush(UART0);
    BSP_CHECK(ticks >= POWER_RUN_CYCLES / TICK_CYCLES - 2u, 9);
    /* about half of what the line can carry in the window (8N1 = 10 bits/byte) */
    BSP_CHECK(tx_bytes >= (uint32_t)((uint64_t)POWER_RUN_CYCLES * (BSP_CONSOLE_BAUD / 10u) / SOC_CLK_HZ / 2u), 10);
    bsp_console_init();
    bsp_printf("\nirq: ticks=%u tx=%u\n", (unsigned)ticks, (unsigned)tx_bytes);
    return 0;
}
