// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
#include "bsp.h"
int main(void) {
 volatile unsigned a = 123, b = 17;
 if (a + b != 140 || a * b != 2091) bsp_sim_fail(1);
 return 0;
}
