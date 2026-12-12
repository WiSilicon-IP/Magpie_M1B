// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
// Self-modifying code (Zifencei): a store to an instruction followed by FENCE.I must make the
// new instruction visible to the next fetch. Checked per commit against Spike.
//   case 1: the patched instruction directly follows FENCE.I (inside any prefetch window)
//   case 2: the patched instruction is 8 words after FENCE.I (beyond the fetch queue)
//   case 3: an instruction in a loop is patched after it already executed (prefetched / BTB known)
.section .init
.global _start
.option norvc
_start:
    lui  sp, %hi(16*1024)
    addi sp, sp, %lo(16*1024)
    la   t0, p1
    li   t1, 0x02a00513        # addi a0, zero, 42
    sw   t1, 0(t0)
    fence.i
p1: addi a0, zero, 1
    la   t0, p2
    li   t1, 0x06300593        # addi a1, zero, 99
    sw   t1, 0(t0)
    fence.i
    nop
    nop
    nop
    nop
    nop
    nop
    nop
p2: addi a1, zero, 2
    li   s0, 3
loop:
p3: addi a2, zero, 3           # 3 on the first pass, 77 afterwards
    la   t0, p3
    li   t1, 0x04d00613        # addi a2, zero, 77
    sw   t1, 0(t0)
    fence.i
    addi s0, s0, -1
    bnez s0, loop
done:
    ebreak
