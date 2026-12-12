// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
/*
 * hal_plic.h -- PLIC driver (soc/rtl/soc_plic.v: riscv-plic-spec 1.0 subset,
 * one hart, M-mode context 0, 15 sources, priorities 0..7, level gateways).
 * Pending/enable bit i = source i. Most applications use bsp_irq_register()
 * instead of calling this directly.
 */
#ifndef HAL_PLIC_H
#define HAL_PLIC_H

#include "hal_common.h"
#include "magpie_soc.h"

#define PLIC_PRIORITY(i)  (*(volatile uint32_t *)(SOC_PLIC_BASE + 4u * (i)))
#define PLIC_PENDING      (*(volatile uint32_t *)(SOC_PLIC_BASE + 0x001000u))
#define PLIC_ENABLE       (*(volatile uint32_t *)(SOC_PLIC_BASE + 0x002000u))
#define PLIC_THRESHOLD    (*(volatile uint32_t *)(SOC_PLIC_BASE + 0x200000u))
#define PLIC_CLAIM        (*(volatile uint32_t *)(SOC_PLIC_BASE + 0x200004u))

/* Priority 0 disables the source; 1..7, higher wins, ties -> lower ID. */
static inline void plic_set_priority(uint32_t src, uint32_t prio) { PLIC_PRIORITY(src) = prio & 7u; }
static inline uint32_t plic_get_priority(uint32_t src) { return PLIC_PRIORITY(src); }
static inline void plic_enable(uint32_t src)  { PLIC_ENABLE |= (1u << src); }
static inline void plic_disable(uint32_t src) { PLIC_ENABLE &= ~(1u << src); }
static inline bool plic_is_pending(uint32_t src) { return (PLIC_PENDING >> src) & 1u; }
/* Only sources with priority > threshold interrupt the hart. */
static inline void plic_set_threshold(uint32_t thr) { PLIC_THRESHOLD = thr & 7u; }
/* Claim returns the highest-priority pending source (0 = none) and marks it
 * in service; complete releases it. A level source that is still asserted
 * pends again right after complete, so clear the device cause first. */
static inline uint32_t plic_claim(void) { return PLIC_CLAIM; }
static inline void plic_complete(uint32_t src) { PLIC_CLAIM = src; }

/* Disable all sources, priorities 0, threshold 0. */
void plic_init(void);

#endif /* HAL_PLIC_H */
