# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# Spike has no memory at 0x50000. The TB injects response errors there.
    li a0,0x50000
    li a1,7
    .balign 8
bus_work:
    lw a2,0(a0)
    div a3,t0,a1
    .balign 8
bus_fixup:
    lw a2,4(a0)
    divu a4,t0,a1
    .balign 8
bus_store:
    sw a1,8(a0)
    xor s4,t0,t1
bus_amo:
    amoadd.w a5,a1,(a0)
    la t2,bus_vector
    csrw mtvec,t2
    jalr zero,64(a0)
bus_resume:
    la t2,span_vector
    csrw mtvec,t2
    la a1,span_high
    srli a1,a1,2
    csrw pmpaddr2,a1
    li a1,0x909090
    csrw pmpcfg0,a1
    .balign 8
    .half 1
span_pc:
    .half 0x0013
span_high:
    .half 0
    .half 1
span_resume:
    div a6,t0,s7
    add a7,a6,t0
    j done78
bus_vector:
    csrr t3,mcause
    csrr t4,mtval
    la t5,bus_resume
    csrw mepc,t5
    mret
span_vector:
    csrr t3,mcause
    csrr t4,mtval
    la t5,span_resume
    csrw mepc,t5
    mret
done78:
    la t1,scratch
    amoadd.w.aqrl a4,t0,(t1)
    lw a5,0(t1)
    xor a6,a4,a5
