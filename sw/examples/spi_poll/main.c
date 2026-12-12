// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
/* spi_poll -- external BFM exchange and internal loopback frames. */
#include "bsp.h"
#include "hal_spi.h"

int main(void)
{
    spi_config_t cfg = SPI_CONFIG_DEFAULT(5000000u);
    uint8_t out = 0xa6, in = 0;
    BSP_CHECK(spi_init(SPI0, SOC_PCLK_HZ, &cfg) == HAL_OK, 1);
    BSP_CHECK(spi_cs_select(SPI0, 0) == HAL_OK, 2);
    BSP_CHECK(spi_transfer(SPI0, &out, &in, 1) == HAL_OK && in == 0x3c, 3);
    cfg.loopback = true;
    const uint8_t t8[] = {0x00, 0xa5, 0xff, 0x39, 0x81};
    uint8_t r8[5];
    BSP_CHECK(spi_init(SPI0, SOC_PCLK_HZ, &cfg) == HAL_OK, 4);
    BSP_CHECK(spi_cs_select(SPI0, 1) == HAL_OK, 5);
    BSP_CHECK(spi_cs_manual(SPI0, true) == HAL_OK, 6);
    BSP_CHECK(spi_transfer(SPI0, t8, r8, 5) == HAL_OK, 7);
    BSP_CHECK(spi_cs_manual(SPI0, false) == HAL_OK, 8);
    BSP_CHECK(spi_cs_auto(SPI0) == HAL_OK, 9);
    for (unsigned i = 0; i < 5; ++i) BSP_CHECK(t8[i] == r8[i], 10 + i);
    const uint16_t t16[] = {0x1234, 0xabcd, 0x0081};
    uint16_t r16[3];
    cfg.frame_bits = 16;
    cfg.lsb_first = true;
    cfg.mode = 3;
    BSP_CHECK(spi_init(SPI0, SOC_PCLK_HZ, &cfg) == HAL_OK, 16);
    BSP_CHECK(spi_transfer(SPI0, t16, r16, 3) == HAL_OK, 17);
    for (unsigned i = 0; i < 3; ++i) BSP_CHECK(t16[i] == r16[i], 18 + i);
    const uint32_t t32[] = {0x12345678u, 0xdeadbeefu, 0x80000001u};
    uint32_t r32[3];
    cfg.frame_bits = 32;
    cfg.mode = 1;
    BSP_CHECK(spi_init(SPI0, SOC_PCLK_HZ, &cfg) == HAL_OK, 21);
    BSP_CHECK(spi_transfer(SPI0, t32, r32, 3) == HAL_OK, 22);
    for (unsigned i = 0; i < 3; ++i) BSP_CHECK(t32[i] == r32[i], 23 + i);
    cfg.frame_bits = 8;
    cfg.mode = 2;
    BSP_CHECK(spi_init(SPI0, SOC_PCLK_HZ, &cfg) == HAL_OK, 26);
    BSP_CHECK(spi_cs_select(SPI0, 1) == HAL_OK, 27);
    BSP_CHECK(spi_write(SPI0, t8, 5) == HAL_OK, 28);
    BSP_CHECK(spi_read(SPI0, r8, 5) == HAL_OK, 29);
    for (unsigned i = 0; i < 5; ++i) BSP_CHECK(r8[i] == 0, 30 + i);
    BSP_CHECK(spi_fifo_flush(SPI0, true, true) == HAL_OK, 35);
    return 0;
}
