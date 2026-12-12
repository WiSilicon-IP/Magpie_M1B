/* SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
 * Copyright (c) 2026 WiSilicon. All rights reserved.
 * Magpie_M1B — see LICENSE for terms.
 * sb_app.c -- test application started by the secure-boot ROM (XIP 0x3000_0200).
 * Reports BOOT_STAT and checks what the ROM left locked:
 *   ROM read -> load access fault (PMP entry 0), XIP register write -> store
 *   access fault (PMP entry 1), ROT_HASH reads 0 (KEY_LOCK), BOOT_REC ignored.
 * Result: 0x2001_fff4 = BOOT_STAT, 0x2001_fff8 = check bits, 0x2001_fff0 = 0xC0DED00E. */
#include <stdint.h>
#define REG(a) (*(volatile uint32_t *)(a))

static volatile uint32_t last_cause;

__attribute__((interrupt("machine"), aligned(4))) void trap(void) {
    uint32_t epc, cause;
    __asm__ volatile("csrr %0, mepc; csrr %1, mcause" : "=r"(epc), "=r"(cause));
    last_cause = cause;
    REG(0x2001ffe8) = epc; REG(0x2001ffec) = cause;
    uint16_t insn = *(volatile uint16_t *)epc;
    __asm__ volatile("csrw mepc, %0" :: "r"(epc + (((insn & 3) == 3) ? 4 : 2)));
}

static void puts_uart(const char *s) { while (*s) REG(0x10000000) = (uint8_t)*s++; }

__attribute__((section(".text.entry"), naked)) void _start(void) {
    __asm__ volatile("li sp, 0x2001ff00\n\tj main");
}

int main(void) {
    __asm__ volatile("csrw mtvec, %0" :: "r"(trap));
    uint32_t ok = 0;
    REG(0x2001fff4) = REG(0x1000A008);
    puts_uart("SB_APP running\n");
    last_cause = 0;
    { uint32_t t; __asm__ volatile("lw %0, 0x100(zero)" : "=r"(t)); (void)t; }   /* ROM: locked, no access */
    uint32_t c1 = last_cause;
    if (c1 == 5) ok |= 1;
    last_cause = 0;
    REG(0x10008000 + 0x10) = 0;                          /* XIP registers: read-only */
    uint32_t c2 = last_cause;
    if (c2 == 7) ok |= 2;
    if (REG(0x1000A020) == 0 && REG(0x1000A010) == 0) ok |= 4;   /* KEY_LOCK */
    uint32_t bs = REG(0x1000A008);
    REG(0x1000A00C) = 0x12345678;                        /* BOOT_LOCK: ignored */
    if (REG(0x1000A008) == bs) ok |= 8;
    REG(0x2001ffe0) = c1; REG(0x2001ffe4) = c2;
    REG(0x2001fff8) = ok;
    REG(0x2001fff0) = (ok == 15) ? 0xC0DED00Eu : 0xBAD00000u | ((c1 & 0xF) << 12) | ((c2 & 0xF) << 8) | ok;
    for (;;) ;
}
