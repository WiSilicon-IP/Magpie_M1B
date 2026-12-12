// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
/* riscv_csr.h -- M-mode CSR access helpers for the Magpie M1B core. */
#ifndef RISCV_CSR_H
#define RISCV_CSR_H

#include <stdint.h>

#define csr_read(csr) ({ uint32_t __v; \
    __asm__ volatile("csrr %0, " #csr : "=r"(__v) :: "memory"); __v; })
#define csr_write(csr, val) \
    __asm__ volatile("csrw " #csr ", %0" :: "rK"((uint32_t)(val)) : "memory")
#define csr_set(csr, bits) \
    __asm__ volatile("csrs " #csr ", %0" :: "rK"((uint32_t)(bits)) : "memory")
#define csr_clear(csr, bits) \
    __asm__ volatile("csrc " #csr ", %0" :: "rK"((uint32_t)(bits)) : "memory")
#define csr_read_clear(csr, bits) ({ uint32_t __v; \
    __asm__ volatile("csrrc %0, " #csr ", %1" : "=r"(__v) : "rK"((uint32_t)(bits)) : "memory"); __v; })

#define MSTATUS_MIE   (1u << 3)
#define MSTATUS_MPIE  (1u << 7)

#define MIE_MSIE      (1u << 3)    /* machine software (CLINT msip)  */
#define MIE_MTIE      (1u << 7)    /* machine timer    (CLINT mtimecmp) */
#define MIE_MEIE      (1u << 11)   /* machine external (PLIC)         */

#define MCAUSE_INT    0x80000000u
#define MCAUSE_MSI    (MCAUSE_INT | 3u)
#define MCAUSE_MTI    (MCAUSE_INT | 7u)
#define MCAUSE_MEI    (MCAUSE_INT | 11u)

/* Synchronous exception codes */
#define EXC_INSN_MISALIGNED   0u
#define EXC_INSN_FAULT        1u
#define EXC_ILLEGAL_INSN      2u
#define EXC_BREAKPOINT        3u
#define EXC_LOAD_MISALIGNED   4u
#define EXC_LOAD_FAULT        5u
#define EXC_STORE_MISALIGNED  6u
#define EXC_STORE_FAULT       7u
#define EXC_ECALL_M           11u

static inline void irq_global_enable(void)  { csr_set(mstatus, MSTATUS_MIE); }
static inline void irq_global_disable(void) { csr_clear(mstatus, MSTATUS_MIE); }
/* Disable interrupts and return the previous mstatus.MIE for irq_restore(). */
static inline uint32_t irq_save(void) { return csr_read_clear(mstatus, MSTATUS_MIE) & MSTATUS_MIE; }
static inline void irq_restore(uint32_t key) { if (key) csr_set(mstatus, MSTATUS_MIE); }
/* Busy-wait hook for polling loops; a plain nop on every core version. */
static inline void cpu_relax(void) { __asm__ volatile("nop" ::: "memory"); }
/* Wait for interrupt. Legal from core v1.3b (ADR-0030); cores before v1.3b
 * decode WFI as an illegal instruction, so only call it on v1.3b+ SoCs. With
 * SYSCTL WFI_CG_EN=1 the CPU clock is gated until an enabled interrupt is
 * pending (it wakes even with mstatus.MIE=0). */
static inline void cpu_wfi(void) { __asm__ volatile("wfi" ::: "memory"); }

#endif /* RISCV_CSR_H */
