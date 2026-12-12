// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
/*
 * hal_clint.h -- CLINT driver (rtl/soc/clint.v, single hart).
 *   +0x0000 msip   +0x4000/4 mtimecmp lo/hi   +0xBFF8/C mtime lo/hi
 * mtime counts SOC_MTIME_HZ (= SoC clock). mtip = (mtime >= mtimecmp).
 */
#ifndef HAL_CLINT_H
#define HAL_CLINT_H

#include "hal_common.h"
#include "magpie_soc.h"
#include "riscv_csr.h"

#define CLINT_MSIP         (*(volatile uint32_t *)(SOC_CLINT_BASE + 0x0000u))
#define CLINT_MTIMECMP_LO  (*(volatile uint32_t *)(SOC_CLINT_BASE + 0x4000u))
#define CLINT_MTIMECMP_HI  (*(volatile uint32_t *)(SOC_CLINT_BASE + 0x4004u))
#define CLINT_MTIME_LO     (*(volatile uint32_t *)(SOC_CLINT_BASE + 0xBFF8u))
#define CLINT_MTIME_HI     (*(volatile uint32_t *)(SOC_CLINT_BASE + 0xBFFCu))

/* Coherent 64-bit read of mtime (hi/lo/hi retry). */
uint64_t clint_mtime(void);
/* Program mtimecmp without a spurious match while the two halves change. */
void clint_set_mtimecmp(uint64_t cmp);
/* Arm a timer interrupt `ticks` from now (does not touch mie). */
static inline void clint_timer_after(uint32_t ticks) { clint_set_mtimecmp(clint_mtime() + ticks); }
/* Push mtimecmp to the far future, deasserting mtip. */
static inline void clint_timer_stop(void) { CLINT_MTIMECMP_HI = 0xFFFFFFFFu; CLINT_MTIMECMP_LO = 0xFFFFFFFFu; }
static inline void clint_timer_irq_enable(void)  { csr_set(mie, MIE_MTIE); }
static inline void clint_timer_irq_disable(void) { csr_clear(mie, MIE_MTIE); }

/* Machine software interrupt (msip). */
static inline void clint_soft_raise(void) { CLINT_MSIP = 1u; }
static inline void clint_soft_clear(void) { CLINT_MSIP = 0u; }
static inline void clint_soft_irq_enable(void)  { csr_set(mie, MIE_MSIE); }
static inline void clint_soft_irq_disable(void) { csr_clear(mie, MIE_MSIE); }

#endif /* HAL_CLINT_H */
