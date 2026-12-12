// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
/* Faulting-access helpers for the boot_sram test: each has a labelled
 * 32-bit instruction (expected mepc) and a resume label. */
    .text
.option push
.option norvc
    .globl misload_fn, misload_insn, misload_resume
misload_fn:
misload_insn:   lw zero, 1(a0)
misload_resume: ret

    .globl misstore_fn, misstore_insn, misstore_resume
misstore_fn:
misstore_insn:   sw zero, 1(a0)
misstore_resume: ret

    .globl stubload_fn, stubload_insn, stubload_resume
stubload_fn:
stubload_insn:   lw zero, 0(a0)
stubload_resume: ret
    /* jump to a0 without touching ra: an instruction access fault there has mepc = a0,
     * and resuming at badjump_resume returns to the caller. */
    .globl badjump_fn, badjump_resume
badjump_fn:     jr a0
badjump_resume: ret
.option pop
