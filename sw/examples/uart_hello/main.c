// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
/*
 * uart_hello -- polled UART: print through the BSP console, then run an
 * internal-loopback echo of a string using the raw HAL calls.
 */
#include <string.h>
#include "bsp.h"
#include "hal_uart.h"
#include "hal_sysctl.h"

int main(void)
{
    bsp_console_init();
    bsp_printf("Hello from Magpie M1B\n");
    bsp_printf("UART IPID=%08x SYSCTL IPID=%08x\n", (unsigned)UART0->IPID, (unsigned)sysctl_ipid());
    BSP_CHECK(UART0->IPID == APB_UART_IPID_RESET, 1);
    uart_flush(UART0);

    /* Loopback: everything sent comes straight back, nothing reaches the pin. */
    uart_config_t cfg = UART_CONFIG_DEFAULT(BSP_CONSOLE_BAUD);
    cfg.loopback = true;
    BSP_CHECK(uart_init(UART0, SOC_PCLK_HZ, &cfg) == HAL_OK, 2);
    static const char msg[] = "loop";
    char rx[sizeof msg] = {0};
    uart_write(UART0, msg, sizeof msg - 1);
    size_t n = uart_read(UART0, rx, sizeof msg - 1, 20000);
    BSP_CHECK(n == sizeof msg - 1 && memcmp(rx, msg, n) == 0, 3);

    bsp_console_init();                 /* back to the pin */
    bsp_printf("loopback ok (%u bytes)\n", (unsigned)n);
    uart_flush(UART0);
    return 0;
}
