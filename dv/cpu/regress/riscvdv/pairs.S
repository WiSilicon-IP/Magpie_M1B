# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# Entered at test_done. The exit sequence reloads gp and t5.
.option push
.option norvc
.option norelax
li t0, SEED_VALUE
la t1, dv_scratch
li t2, 7
.balign 8
dv_waw:
add a0,t0,t2
xor a0,t0,t2
dv_raw:
add a1,a0,t2
sub a2,a1,t0
dv_store:
sw a2,0(t1)
addi a3,t0,1
dv_load:
lw a4,0(t1)
slli a5,t0,1
dv_mul:
mul a6,a4,t2
or a7,a4,t2
dv_alu:
xor s0,a6,a7
add s1,a4,a5
dv_y_taken:
add s2,s1,s0
beq t0,t0,dv_y_fall
addi s3,t0,-1
addi s4,t0,-2
dv_y_fall:
and s3,t0,t2
bne t0,t0,dv_exit
dv_x_fall:
beq t0,zero,dv_exit
xor s4,s1,t2
dv_x_taken:
bne t0,zero,dv_boundary
addi s5,t2,123
dv_boundary:
.option rvc
c.nop
c.nop
c.nop
.option norvc
add s6,s4,s3
xor s7,s6,s2
dv_exit:
.option pop
.pushsection .data
.balign 8
dv_scratch: .word 0,0
.popsection
