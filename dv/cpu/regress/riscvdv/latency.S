# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# Appended after pairs.S. Each group fits one 64-bit fetch block.
.option push
.option norvc
.option norelax
la t1,dv_scratch
li t2,1
sw t2,0(t1)
.balign 8
dv_dep:
lw t3,0(t1)
add t4,t3,t0
dv_bypass:
lw t3,0(t1)
sw t3,4(t1)
dv_lbranch:
lw t3,4(t1)
bne t3,zero,dv_taken
sw zero,0(t1)
sw zero,4(t1)
dv_taken:
lw a0,4(t1)
addi a1,t0,1
dv_blocked:
add a2,a0,a1
addi a3,t0,2
dv_squash:
beq a0,t2,dv_resume
addi a4,a0,13
sw zero,4(t1)
ebreak
dv_resume:
lw a5,4(t1)
add a6,a5,a2
.option pop
