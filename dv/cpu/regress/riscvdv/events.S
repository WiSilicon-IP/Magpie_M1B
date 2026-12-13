# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# M-mode only. All deliberate synchronous faults are 4 bytes wide.
.section .text
.global _start
.option norvc
.option norelax
_start:
    li t0,SEED_VALUE
    li s4,11
    li s5,5
    li s6,3
    li s7,7
    la t1,scratch
    sw t0,0(t1)
    li t2,0x888
    csrw mie,t2
    la t2,irq_vector
    csrw mtvec,t2
    csrsi mstatus,8
    RANDOM_A
    .balign 8
irq_timer:
    add a0,t0,t0
    xor a1,t0,t1
    lw a2,0(t1)
    add a3,a0,a1
irq_soft:
    xor a4,a3,a2
    add a5,t0,t0
    RANDOM_B
    .balign 8
irq_external:
    sw a4,0(t1)
    add a6,a5,t0
    add a7,a4,a6
    xor s0,t0,t1
irq_priority:
    add s1,t0,a7
    xor s2,t0,a6
    csrci mstatus,8
    csrw mie,zero
    RANDOM_C
    .balign 8
debug_pair:
    add s3,t0,t0
    xor s4,t0,t1
    add s5,s3,s4
    xor s6,s3,s4
    add s7,s5,s6
    xor s8,s4,s3
    la t2,sync_vector
    csrw mtvec,t2
    li a0,0x30000
    srli a1,a0,2
    csrw pmpaddr0,a1
    la a1,pmp_exec
    srli a1,a1,2
    csrw pmpaddr1,a1
    # NA4, lock, no access to either word.
    li a1,0x9090
    csrw pmpcfg0,a1
    .balign 8
pmp_load:
    lw s3,0(a0)
    add s4,s4,t0
pmp_store:
    sw s4,0(a0)
    xor s5,s5,t1
pmp_before:
    add s6,s6,t0
pmp_exec:
    xor s7,s7,s6
bad_load:
    lw s8,1(t1)
    add s9,t0,t1
bad_store:
    sw t0,2(t1)
    xor s10,t0,t1
bad_op:
    .word 0x0000000b
    ecall
    ebreak
    RANDOM_D
    li gp,1
write_tohost:
    sw gp,tohost,t5
    fence
    j write_tohost
irq_vector:
    mret
sync_vector:
    csrr t3,mcause
    csrr t4,mtval
    csrr t5,mepc
    addi t5,t5,4
    csrw mepc,t5
    mret
.section .data
.balign 64
.global tohost,fromhost
tohost: .dword 0
fromhost: .dword 0
scratch: .word 0
