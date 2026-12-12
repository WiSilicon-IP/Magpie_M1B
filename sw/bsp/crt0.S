// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
/*
 * crt0.S -- Magpie M1B reset entry and trap vector.
 * Reset PC = 0x0000_0000 (ROM). Code executes in place from ROM;
 * .rodata and .data (one load image, magpie_rom.ld) are copied to SRAM, .bss is zeroed, the SRAM mailbox is kept across
 * watchdog/debugger resets and zeroed after power-on/pin reset.
 */
    .section .text.start, "ax"
    .globl _start
_start:
    csrw    mie, zero               /* no interrupt sources until the app asks */
    csrci   mstatus, 8              /* mstatus.MIE = 0 */

    /* Define every GPR before enabling traps or entering ABI code. */
    mv      ra , zero
    mv      sp , zero
    mv      gp , zero
    mv      tp , zero
    mv      t0 , zero
    mv      t1 , zero
    mv      t2 , zero
    mv      s0 , zero
    mv      s1 , zero
    mv      a0 , zero
    mv      a1 , zero
    mv      a2 , zero
    mv      a3 , zero
    mv      a4 , zero
    mv      a5 , zero
    mv      a6 , zero
    mv      a7 , zero
    mv      s2 , zero
    mv      s3 , zero
    mv      s4 , zero
    mv      s5 , zero
    mv      s6 , zero
    mv      s7 , zero
    mv      s8 , zero
    mv      s9 , zero
    mv      s10, zero
    mv      s11, zero
    mv      t3 , zero
    mv      t4 , zero
    mv      t5 , zero
    mv      t6 , zero
.option push
.option norelax
    la      gp, __global_pointer$
.option pop
    la      sp, __stack_top
    la      t0, bsp_trap_entry
    csrw    mtvec, t0               /* direct mode (the core masks MODE bits) */

#ifdef BSP_MEM_ECC
    /* MEM_ECC SoCs: SRAM holds no valid codewords after power-up, and every
     * read or partial (byte/half) write checks them. Write the whole SRAM
     * below the mailbox with full words before anything reads it. The mailbox
     * is written with full words by bsp_mailbox_init() after a power-on reset
     * and keeps its (valid) content across watchdog/debugger/safety resets. */
    la      t1, __sram_start
    la      t2, __mbox_start
0:  sw      zero,  0(t1)
    sw      zero,  4(t1)
    sw      zero,  8(t1)
    sw      zero, 12(t1)
    sw      zero, 16(t1)
    sw      zero, 20(t1)
    sw      zero, 24(t1)
    sw      zero, 28(t1)
    addi    t1, t1, 32
    bltu    t1, t2, 0b
#endif

    /* copy .data from its ROM load address */
    la      t0, __data_load
    la      t1, __data_start
    la      t2, __data_end
1:  bgeu    t1, t2, 2f
    lw      t3, 0(t0)
    sw      t3, 0(t1)
    addi    t0, t0, 4
    addi    t1, t1, 4
    j       1b
    /* zero .bss */
2:  la      t1, __bss_start
    la      t2, __bss_end
3:  bgeu    t1, t2, 4f
    sw      zero, 0(t1)
    addi    t1, t1, 4
    j       3b

4:  call    bsp_mailbox_init        /* zero the retained mailbox unless WDT/debug reset */
    call    bsp_init                /* weak, BSP-level early init */
    li      a0, 0
    li      a1, 0
    call    main
    call    bsp_exit                /* main returned: a0 = return code */
5:  j       5b

/*
 * Trap vector. Saves the 16 caller-saved registers (ra, t0-t6, a0-a7); the
 * C dispatcher preserves the rest per the ABI. The dispatcher returns the
 * mepc to resume at (unchanged for interrupts).
 */
    .section .text.trap, "ax"
    .balign 4
    .globl bsp_trap_entry
bsp_trap_entry:
    addi    sp, sp, -64
    sw      ra,  0(sp)
    sw      t0,  4(sp)
    sw      t1,  8(sp)
    sw      t2, 12(sp)
    sw      t3, 16(sp)
    sw      t4, 20(sp)
    sw      t5, 24(sp)
    sw      t6, 28(sp)
    sw      a0, 32(sp)
    sw      a1, 36(sp)
    sw      a2, 40(sp)
    sw      a3, 44(sp)
    sw      a4, 48(sp)
    sw      a5, 52(sp)
    sw      a6, 56(sp)
    sw      a7, 60(sp)
    csrr    a0, mcause
    csrr    a1, mepc
    csrr    a2, mtval
    call    bsp_trap_dispatch
    csrw    mepc, a0
    lw      ra,  0(sp)
    lw      t0,  4(sp)
    lw      t1,  8(sp)
    lw      t2, 12(sp)
    lw      t3, 16(sp)
    lw      t4, 20(sp)
    lw      t5, 24(sp)
    lw      t6, 28(sp)
    lw      a0, 32(sp)
    lw      a1, 36(sp)
    lw      a2, 40(sp)
    lw      a3, 44(sp)
    lw      a4, 48(sp)
    lw      a5, 52(sp)
    lw      a6, 56(sp)
    lw      a7, 60(sp)
    addi    sp, sp, 64
    mret
