// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
#include "bsp.h"
static volatile unsigned seen;
extern char fault[], resume[];
static uint32_t exception(uint32_t cause, uint32_t pc, uint32_t value) {
 (void)value;
 if (cause != 2 || pc != (uint32_t)fault) bsp_sim_fail(1);
 seen++; return (uint32_t)resume;
}
int main(void) {
 unsigned old, now;
 __asm__ volatile ("csrr %0, mscratch" : "=r"(old));
 __asm__ volatile ("csrw mscratch, %0" :: "r"(0x12345678));
 __asm__ volatile ("csrr %0, mscratch" : "=r"(now));
 if (now != 0x12345678) bsp_sim_fail(2);
 __asm__ volatile ("csrw mscratch, %0" :: "r"(old));
 bsp_set_exception_handler(exception);
 __asm__ volatile (".option push; .option norvc; .global fault; fault: .word 0xffffffff; .global resume; resume:; .option pop");
 if (seen != 1) bsp_sim_fail(3);
 return 0;
}
