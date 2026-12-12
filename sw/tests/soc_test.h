// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
/*
 * soc_test.h -- register-level SoC directed tests on top of the sw/ BSP.
 * Startup (crt0), linker script, trap entry and the PASS/FAIL mailbox come
 * from sw/bsp; the tests keep poking registers directly so they check the
 * hardware, not the HAL. Names below are the short aliases test.c uses.
 */
#ifndef SOC_TEST_H
#define SOC_TEST_H

#include "bsp.h"
#include "hal_plic.h"

#define REG(a)       (*(volatile uint32_t *)(a))
#define UART         UART0
#define GPIO         GPIO0
#define TIMER        TIMER0
#define WDT          WDT0
#define SPI          SPI0
#define I2C          I2C0
#define CAN          CAN0
#define PLIC         SOC_PLIC_BASE
#define CLINT        SOC_CLINT_BASE
#define RST_CAUSE    (SYSCTL->RST_CAUSE)
#define BERR_STAT    (SYSCTL->BERR_STAT)
#define BERR_ADDR    (SYSCTL->BERR_ADDR)
#define BERR_IE      (SYSCTL->BERR_IE)
#define SYSCTL_IPID  (SYSCTL->IPID)
#define SIG          BSP_SIM_SIGNATURE
#define MARK         BSP_SIM_MARKER
#define FAIL(n)      bsp_sim_fail(n)
#define CHECK(x, n)  BSP_CHECK(x, n)

/* PLIC source on (priority 1) with the test's common handler. */
void test_plic_enable(unsigned id);
#define plic_enable_src(id) test_plic_enable(id)
static inline void interrupts(unsigned mask) { csr_set(mie, mask); irq_global_enable(); }
static inline void done(void) { bsp_sim_pass(); }

#endif /* SOC_TEST_H */
