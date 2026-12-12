// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
/*
 * power_cpu -- CPU-bound workload for activity (SAIF) capture: CRC-32 over an
 * SRAM buffer, 8x8 integer matrix multiply and a bit-manipulation mix, looped
 * for POWER_RUN_CYCLES of mtime, no interrupts, peripherals idle.
 */
#include "bsp.h"

#ifndef POWER_RUN_CYCLES
#define POWER_RUN_CYCLES 70000u
#endif

static uint8_t  buf[1024];
static int32_t  ma[8][8], mb[8][8], mc[8][8];

static uint32_t crc32(const uint8_t *p, size_t n, uint32_t crc)
{
    crc = ~crc;
    while (n--) {
        crc ^= *p++;
        for (int k = 0; k < 8; k++) crc = (crc >> 1) ^ (0xEDB88320u & -(crc & 1u));
    }
    return ~crc;
}

static void matmul(void)
{
    for (int i = 0; i < 8; i++)
        for (int j = 0; j < 8; j++) {
            int32_t s = 0;
            for (int k = 0; k < 8; k++) s += ma[i][k] * mb[k][j];
            mc[i][j] = s;
        }
}

static uint32_t bitmix(uint32_t x)
{
    for (int i = 0; i < 16; i++) {
        x = __builtin_popcount(x) + (x << 3) + __builtin_clz(x | 1u) + ((x >> 5) | (x << 27));
        x ^= (x & 0x00FF00FFu) | (x >> 16);
    }
    return x;
}

int main(void)
{
    for (unsigned i = 0; i < sizeof buf; i++) buf[i] = (uint8_t)(i * 37u + 11u);
    for (int i = 0; i < 8; i++)
        for (int j = 0; j < 8; j++) { ma[i][j] = i * 8 + j - 31; mb[i][j] = (j - i) * 3 + 1; }

    uint32_t crc = 0, mix = 0x12345678u, iters = 0;
    uint64_t t0 = bsp_mtime();
    while (bsp_mtime() - t0 < POWER_RUN_CYCLES) {
        crc = crc32(buf + (iters & 0x1FFu), 256, crc);
        matmul();
        mix = bitmix(mix ^ (uint32_t)mc[iters & 7][(iters >> 3) & 7]);
        buf[iters & 0x3FFu] ^= (uint8_t)mix;
        iters++;
    }
    BSP_CHECK(iters > 0, 1);
    bsp_printf("cpu: %u iters crc=%08x mix=%08x\n", (unsigned)iters, (unsigned)crc, (unsigned)mix);
    return 0;
}
