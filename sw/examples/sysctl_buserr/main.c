// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
/*
 * sysctl_buserr -- reset cause and imprecise bus-error reporting. An access
 * to an unmapped address completes (reads return 0) and SYSCTL records it;
 * with BERR_IE set the capture raises PLIC source IRQ_BUSERR.
 */
#include "bsp.h"
#include "hal_sysctl.h"
#include "hal_uart.h"

static volatile sysctl_buserr_t last;
static volatile uint32_t berr_irqs;

static void buserr_isr(uint32_t src, void *arg)
{
    (void)src; (void)arg;
    sysctl_buserr_t e;
    sysctl_buserr_get(&e);
    last = e;
    berr_irqs++;
    sysctl_buserr_clear();               /* drops the level request */
}

int main(void)
{
    uint32_t cause = sysctl_reset_cause();
    bsp_printf("reset cause=%x\n", (unsigned)cause);
    BSP_CHECK(cause & SYSCTL_RST_POR, 1);
    sysctl_reset_cause_clear(cause);
    BSP_CHECK(sysctl_reset_cause() == 0, 2);

    /* Polled: an unmapped APB slot (slot 9) gives DECERR. */
    sysctl_buserr_t e;
    sysctl_buserr_clear();
    (void)*(volatile uint32_t *)(SOC_APB_BASE + 0x9000u);
    bsp_delay_cycles(20);
    BSP_CHECK(sysctl_buserr_get(&e), 3);
    BSP_CHECK(e.addr == SOC_APB_BASE + 0x9000u && !e.write && e.resp == 3, 4);
    sysctl_buserr_clear();

    /* Interrupt: a write to an address outside every slave. */
    BSP_CHECK(bsp_irq_register(IRQ_BUSERR, buserr_isr, NULL, 3) == HAL_OK, 5);
    sysctl_buserr_irq_enable(true);
    bsp_irq_enable_external();
    *(volatile uint32_t *)0x30000010u = 0x1234u;
    BSP_CHECK(BSP_WAIT(berr_irqs == 1, 20000), 6);
    BSP_CHECK(last.addr == 0x30000010u && last.write && !last.overflow, 7);

    bsp_printf("buserr: polled DECERR @%08x, irq write @%08x\n", (unsigned)e.addr, (unsigned)last.addr);
    uart_flush(UART0);
    return 0;
}
