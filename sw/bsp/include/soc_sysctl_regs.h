// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
/* soc_sysctl register map v1.0 -- hand-written from soc/rtl/soc_sysctl.v
 * (the SoC control block is not a regtool IP). Base 0x1000_7000. */
#ifndef SOC_SYSCTL_REGS_H
#define SOC_SYSCTL_REGS_H

#include <stdint.h>

/* RST_CAUSE -- reset cause, write 1 to clear. Kept across watchdog reset. */
#define SOC_SYSCTL_RST_CAUSE_OFFSET   0x000u
#define SOC_SYSCTL_RST_CAUSE_POR_MASK 0x00000001u  /* power-on / reset pin */
#define SOC_SYSCTL_RST_CAUSE_WDT_MASK 0x00000002u  /* watchdog */
#define SOC_SYSCTL_RST_CAUSE_DBG_MASK 0x00000004u  /* debugger ndmreset */
#define SOC_SYSCTL_RST_CAUSE_SAFETY_MASK 0x00000008u  /* safety error (lockstep / uncorrectable ECC) */

/* BERR_STAT -- first bus error capture. */
#define SOC_SYSCTL_BERR_STAT_OFFSET     0x004u
#define SOC_SYSCTL_BERR_STAT_VALID_MASK 0x00000001u  /* W1C */
#define SOC_SYSCTL_BERR_STAT_WRITE_MASK 0x00000002u
#define SOC_SYSCTL_BERR_STAT_FETCH_MASK 0x00000004u
#define SOC_SYSCTL_BERR_STAT_OVF_MASK   0x00000008u  /* W1C, a 2nd error was dropped */
#define SOC_SYSCTL_BERR_STAT_RESP_SHIFT 4u
#define SOC_SYSCTL_BERR_STAT_RESP_MASK  0x00000030u  /* 2 = SLVERR, 3 = DECERR */

/* BERR_ADDR -- address of the first failing access (held while VALID). */
#define SOC_SYSCTL_BERR_ADDR_OFFSET   0x008u
/* BERR_IE -- bit 0 enables PLIC source 8 (irq = VALID & IE). */
#define SOC_SYSCTL_BERR_IE_OFFSET     0x00Cu
#define SOC_SYSCTL_BERR_IE_EN_MASK    0x00000001u
/* WFI_CG_EN -- bit 0: gate the CPU clock while the core sits in WFI (SoC
 * v1.3b, reset 0). Interrupt controller, debug and SYSCTL stay clocked. */
#define SOC_SYSCTL_WFI_CG_EN_OFFSET   0x010u
#define SOC_SYSCTL_WFI_CG_EN_EN_MASK  0x00000001u
/* Safety registers (lockstep / memory ECC builds; read 0 when the feature is absent).
 * SAFETY_CTRL  -- [0] a major error resets the system (reset 1), [31] lock until reset */
#define SOC_SYSCTL_SAFETY_CTRL_OFFSET        0x014u
#define SOC_SYSCTL_SAFETY_CTRL_RST_EN_MASK   0x00000001u
#define SOC_SYSCTL_SAFETY_CTRL_LOCK_MASK     0x80000000u
/* SAFETY_STAT  -- sticky major-error flags (W1C, kept across the reset they cause) */
#define SOC_SYSCTL_SAFETY_STAT_OFFSET        0x018u
#define SOC_SYSCTL_SAFETY_STAT_LOCKSTEP_MASK 0x00000001u
#define SOC_SYSCTL_SAFETY_STAT_ECC_UE_MASK   0x00000002u
#define SOC_SYSCTL_SAFETY_STAT_CMP_EN_MASK   0x00000100u  /* RO: lockstep comparison active */
#define SOC_SYSCTL_SAFETY_STAT_HAS_LS_MASK   0x00000200u  /* RO: lockstep built in */
#define SOC_SYSCTL_SAFETY_STAT_HAS_ECC_MASK  0x00000400u  /* RO: memory ECC built in */
/* LOCKSTEP_TEST -- write [0]: self-test pulse, write [1]: clear the checker's error */
#define SOC_SYSCTL_LOCKSTEP_TEST_OFFSET      0x01Cu
#define SOC_SYSCTL_LOCKSTEP_TEST_PULSE_MASK  0x00000001u
#define SOC_SYSCTL_LOCKSTEP_TEST_CLR_MASK    0x00000002u
/* ECC_STAT -- [0] corrected (W1C), [1] uncorrectable (W1C), [2] last error was in SRAM */
#define SOC_SYSCTL_ECC_STAT_OFFSET           0x020u
#define SOC_SYSCTL_ECC_STAT_CE_MASK          0x00000001u
#define SOC_SYSCTL_ECC_STAT_UE_MASK          0x00000002u
#define SOC_SYSCTL_ECC_STAT_SRAM_MASK        0x00000004u
#define SOC_SYSCTL_ECC_ADDR_OFFSET           0x024u       /* byte offset inside the memory */
#define SOC_SYSCTL_ECC_CNT_OFFSET            0x028u       /* corrected errors, any write clears */
/* ECC_CTRL -- [1:0] SRAM error injection (1: one bit, 2: two bits), [8] corrected-error irq */
#define SOC_SYSCTL_ECC_CTRL_OFFSET           0x02Cu
#define SOC_SYSCTL_ECC_CTRL_INJECT_MASK      0x00000003u
#define SOC_SYSCTL_ECC_CTRL_IE_MASK          0x00000100u
/* SAFETY_STAT holds the 16 safety_evt flags (bit assignment: soc_resource_map), W1C:
 * [7:0] = events 7..0: [0] lockstep [1] ECC UE [2] bus parity [3] XIP [4] watchdog [5] secure
 * [6] I-cache [7] system integrity; [31:24] = events 15..8: [24] GPIO [25] Timer;
 * [18:16] detail of [7]: debug seen / test mode seen / external request.
 * SOC_SYSCTL_SAFETY_EVT(stat) gives the 16 event flags in safety_evt order. */
#define SOC_SYSCTL_SAFETY_STAT_EVT_MASK      0xFF0000FFu
#define SOC_SYSCTL_SAFETY_EVT(stat)          ((((stat) >> 16) & 0xFF00u) | ((stat) & 0xFFu))
#define SOC_SYSCTL_SAFETY_STAT_SYSINT_MASK   0x00000080u
#define SOC_SYSCTL_SAFETY_STAT_HAS_NMI_MASK  0x00000800u
#define SOC_SYSCTL_SAFETY_STAT_HAS_SCRUB_MASK 0x00001000u
#define SOC_SYSCTL_SAFETY_STAT_DBG_SEEN_MASK 0x00010000u
#define SOC_SYSCTL_SAFETY_STAT_TEST_SEEN_MASK 0x00020000u
#define SOC_SYSCTL_SAFETY_STAT_EXT_SEEN_MASK 0x00040000u
#define SOC_SYSCTL_SAFETY_CTRL_DBG_IS_ERR_MASK 0x00000010u
/* Per safety_evt bit [15:0]: EVT_EN = system reset reaction, INJ = self-test injection request,
 * IE = interrupt on PLIC source 10, NMI_EN = NMI reaction. All frozen by SAFETY_CTRL.LOCK. */
#define SOC_SYSCTL_SAFETY_EVT_EN_OFFSET      0x030u
#define SOC_SYSCTL_SAFETY_INJ_OFFSET         0x034u
#define SOC_SYSCTL_SAFETY_IE_OFFSET          0x038u
#define SOC_SYSCTL_SAFETY_NMI_EN_OFFSET      0x03Cu
/* SCRUB_CTRL -- [0] enable, [11:8] interval exponent n: one word every 2^(n+4) clocks */
#define SOC_SYSCTL_SCRUB_CTRL_OFFSET         0x050u
#define SOC_SYSCTL_SCRUB_CTRL_EN_MASK        0x00000001u
#define SOC_SYSCTL_SCRUB_CTRL_EXP_SHIFT      8u
#define SOC_SYSCTL_SCRUB_CTRL_EXP_MASK       0x00000F00u
#define SOC_SYSCTL_SCRUB_STAT_OFFSET         0x054u       /* [15:0] completed SRAM passes */
/* IPID -- 0x5359_0101 ("SY", v1.1: safety registers 0x030..0x054) */
#define SOC_SYSCTL_IPID_OFFSET        0xFFCu
#define SOC_SYSCTL_IPID_RESET         0x53590101u

typedef struct {
    volatile uint32_t RST_CAUSE;  /* 0x000 */
    volatile uint32_t BERR_STAT;  /* 0x004 */
    volatile uint32_t BERR_ADDR;  /* 0x008 RO */
    volatile uint32_t BERR_IE;    /* 0x00C */
    volatile uint32_t WFI_CG_EN;  /* 0x010 (SoC v1.3b) */
    volatile uint32_t SAFETY_CTRL;   /* 0x014 */
    volatile uint32_t SAFETY_STAT;   /* 0x018 */
    volatile uint32_t LOCKSTEP_TEST; /* 0x01C WO */
    volatile uint32_t ECC_STAT;      /* 0x020 */
    volatile uint32_t ECC_ADDR;      /* 0x024 RO */
    volatile uint32_t ECC_CNT;       /* 0x028 */
    volatile uint32_t ECC_CTRL;      /* 0x02C */
    volatile uint32_t SAFETY_EVT_EN; /* 0x030 */
    volatile uint32_t SAFETY_INJ;    /* 0x034 */
    volatile uint32_t SAFETY_IE;     /* 0x038 */
    volatile uint32_t SAFETY_NMI_EN; /* 0x03C */
    uint32_t _rsv1[4];               /* 0x040..0x04C secure */
    volatile uint32_t SCRUB_CTRL;    /* 0x050 */
    volatile uint32_t SCRUB_STAT;    /* 0x054 RO */
    uint32_t _rsv0[1001];
    volatile uint32_t IPID;       /* 0xFFC RO */
} soc_sysctl_regs_t;

#endif /* SOC_SYSCTL_REGS_H */
