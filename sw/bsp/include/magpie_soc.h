// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
/*
 * magpie_soc.h -- Magpie M1B SoC v1 device header (memory map, IRQ numbers,
 * peripheral instance pointers). Include this (or hal.h) from applications.
 *
 * Source of truth: soc/rtl/magpie_m1b_soc_top.v (SoC v1).
 */
#ifndef MAGPIE_SOC_H
#define MAGPIE_SOC_H

#include <stdint.h>

#include "apb_uart_regs.h"
#include "apb_gpio_regs.h"
#include "apb_timer_regs.h"
#include "apb_wdt_regs.h"
#include "apb_spi_regs.h"
#include "apb_i2c_regs.h"
#include "apb_can_regs.h"
#include "soc_sysctl_regs.h"

/* ---------------------------------------------------------------- clocks */
/* Core, AXI, APB, CLINT mtime all run on the single SoC clock. Override with
 * -DSOC_CLK_HZ=... when the board clock differs. */
#ifndef SOC_CLK_HZ
#define SOC_CLK_HZ        100000000u
#endif
#define SOC_PCLK_HZ       SOC_CLK_HZ   /* APB bridge pclken tied 1 */
#define SOC_MTIME_HZ      SOC_CLK_HZ   /* CLINT mtime increments every clk */

/* ------------------------------------------------------------ memory map */
#define SOC_ROM_BASE      0x00000000u
#define SOC_ROM_SIZE      0x00004000u  /* 16 KB, boot ROM / XIP code */
#define SOC_SRAM_BASE     0x20000000u
#define SOC_SRAM_SIZE     0x00020000u  /* 128 KB */
#define SOC_CLINT_BASE    0x02000000u
#define SOC_PLIC_BASE     0x0C000000u
#define SOC_APB_BASE      0x10000000u

#define SOC_UART0_BASE    (SOC_APB_BASE + 0x0000u)
#define SOC_I2C0_BASE     (SOC_APB_BASE + 0x1000u)
#define SOC_SPI0_BASE     (SOC_APB_BASE + 0x2000u)
#define SOC_GPIO0_BASE    (SOC_APB_BASE + 0x3000u)
#define SOC_TIMER0_BASE   (SOC_APB_BASE + 0x4000u)
#define SOC_WDT0_BASE     (SOC_APB_BASE + 0x5000u)
#define SOC_CAN0_BASE     (SOC_APB_BASE + 0x6000u)
#define SOC_SYSCTL_BASE   (SOC_APB_BASE + 0x7000u)
/* APB slots 8..15 and any unmapped address return DECERR (recorded by SYSCTL). */

/* Top 256 bytes of SRAM are a no-init mailbox that survives a watchdog reset
 * (crt0 never clears it). 0x...FFF0 / 0x...FFF4 are used by the simulation
 * testbench as the result signature and a persistent marker. */
#define SOC_MAILBOX_BASE  (SOC_SRAM_BASE + SOC_SRAM_SIZE - 0x100u)

/* ----------------------------------------------------- peripheral handles */
#define UART0   ((apb_uart_regs_t  *)SOC_UART0_BASE)
#define I2C0    ((apb_i2c_regs_t   *)SOC_I2C0_BASE)
#define SPI0    ((apb_spi_regs_t   *)SOC_SPI0_BASE)
#define GPIO0   ((apb_gpio_regs_t  *)SOC_GPIO0_BASE)
#define TIMER0  ((apb_timer_regs_t *)SOC_TIMER0_BASE)
#define WDT0    ((apb_wdt_regs_t   *)SOC_WDT0_BASE)
#define CAN0    ((apb_can_regs_t   *)SOC_CAN0_BASE)
#define SYSCTL  ((soc_sysctl_regs_t *)SOC_SYSCTL_BASE)

/* ------------------------------------------------- PLIC interrupt sources */
#define IRQ_UART0         1u
#define IRQ_I2C0          2u
#define IRQ_SPI0          3u
#define IRQ_GPIO0         4u
#define IRQ_TIMER0        5u
#define IRQ_WDT0          6u
#define IRQ_CAN0          7u
#define IRQ_BUSERR        8u   /* SYSCTL bus-error capture */
#define PLIC_NUM_SOURCES  15u  /* sources 1..15 exist, 9..15 tied 0 */

#endif /* MAGPIE_SOC_H */
