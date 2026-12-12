// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
/*
 * hal_sysctl.h -- SoC control block: reset cause and bus-error capture.
 * The M1A core has no precise bus-fault input; an AXI SLVERR/DECERR is
 * recorded here (first error kept, later ones set OVF) and can raise PLIC
 * source IRQ_BUSERR. Reads of a faulting address return 0 to the core.
 */
#ifndef HAL_SYSCTL_H
#define HAL_SYSCTL_H

#include "hal_common.h"
#include "magpie_soc.h"

typedef enum {
    SYSCTL_RST_POR = SOC_SYSCTL_RST_CAUSE_POR_MASK,
    SYSCTL_RST_WDT = SOC_SYSCTL_RST_CAUSE_WDT_MASK,
    SYSCTL_RST_DBG = SOC_SYSCTL_RST_CAUSE_DBG_MASK,
} sysctl_rst_cause_t;

typedef struct {
    bool     valid;      /* an error was captured */
    bool     write;      /* 1 = write access, 0 = read */
    bool     fetch;      /* instruction fetch */
    bool     overflow;   /* more errors happened after the captured one */
    uint8_t  resp;       /* 2 = SLVERR, 3 = DECERR */
    uint32_t addr;
} sysctl_buserr_t;

/* Bitmask of sysctl_rst_cause_t flags set since they were last cleared. */
static inline uint32_t sysctl_reset_cause(void) { return SYSCTL->RST_CAUSE & 7u; }
static inline void sysctl_reset_cause_clear(uint32_t mask) { SYSCTL->RST_CAUSE = mask & 7u; }
static inline uint32_t sysctl_ipid(void) { return SYSCTL->IPID; }

/* Read the capture; returns true if valid. */
bool sysctl_buserr_get(sysctl_buserr_t *e);
/* Clear VALID and OVF so the next error is captured. */
static inline void sysctl_buserr_clear(void)
{
    SYSCTL->BERR_STAT = SOC_SYSCTL_BERR_STAT_VALID_MASK | SOC_SYSCTL_BERR_STAT_OVF_MASK;
}
static inline void sysctl_buserr_irq_enable(bool on) { SYSCTL->BERR_IE = on ? 1u : 0u; }

/* Gate the CPU clock while the core is stopped in WFI (SoC v1.3b and later;
 * on older SoCs the register does not exist and the write is ignored). */
static inline void sysctl_wfi_clock_gate(bool on) { SYSCTL->WFI_CG_EN = on ? 1u : 0u; }

#endif /* HAL_SYSCTL_H */
