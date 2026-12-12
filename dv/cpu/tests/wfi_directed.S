// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Spike treats WFI as a NOP. The DUT bench supplies MTIP after it sleeps;
// MIE remains clear, so both traces continue without taking an interrupt.
.section .init
.global _start
_start:
    li t0, 128
    csrw mie, t0
    li s0, 7
    wfi
    addi s1, s0, 5
    add s2, s1, s0
    addi s3, s2, 1
    addi s4, s3, 2
done:
    ebreak
