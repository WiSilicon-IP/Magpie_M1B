// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Exercise the W-to-X bypass with both source positions and narrow loads.
// Use PC-relative addresses for the DUT and Spike's relocated program.
.section .init
.global _start
_start:
    la   a0, data_word
    li   a1, -128
    sw   a1, 0(a0)
    lb   a2, 0(a0)
    bne  a2, a1, fail
    lbu  a2, 0(a0)
    beq  a1, a2, fail
    lh   a2, 0(a0)
    beq  a2, a2, equal
fail:
    ebreak
equal:
    lw   a2, 0(a0)
    bne  a2, zero, nonzero
    j    fail
nonzero:
    lhu  a3, 0(a0)
    sw   a3, 4(a0)
    lw   a4, 4(a0)
    bne  a3, a4, fail
    lb   a3, 0(a0)
    sb   a3, 5(a0)
    lbu  a3, 0(a0)
    sh   a3, 6(a0)
    lw   a4, 4(a0)
    lw   a7, 0(a0)
    bge  a7, zero, fail
done:
    ebreak
    .balign 4
data_word:
    .word 0, 0
