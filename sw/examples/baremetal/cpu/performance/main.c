// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
#include "bsp.h"
int main(void) {
 unsigned c1,c2,i1,i2;
 __asm__ volatile ("csrr %0, cycle; csrr %1, instret" : "=r"(c1), "=r"(i1));
 for (volatile int i=0;i<100;i++) __asm__ volatile ("nop");
 __asm__ volatile ("csrr %0, cycle; csrr %1, instret" : "=r"(c2), "=r"(i2));
 if (c2 <= c1 || i2 <= i1) bsp_sim_fail(1);
 return 0;
}
