// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
/* spi_irq -- RX watermark ISR moves loopback frames through the FIFOs. */
#include "bsp.h"
#include "hal_spi.h"

#define COUNT 12u
static const uint8_t tx[COUNT] = {0x12, 0x34, 0x56, 0x78, 0x9a, 0xbc, 0xde, 0xf0, 0x00, 0xff, 0x81, 0x42};
static volatile uint8_t rx[COUNT];
static volatile unsigned received;
static unsigned sent;

static void spi_isr(uint32_t source, void *arg)
{
    apb_spi_regs_t *s = arg;
    (void)source;
    while ((s->STATUS & APB_SPI_STATUS_RXNE_MASK) && received < COUNT) {
        rx[received++] = (uint8_t)s->RXDATA;
        if (sent < COUNT) s->TXDATA = tx[sent++];
    }
    if (received == COUNT) spi_irq_disable(s, SPI_IRQ_RXWM);
}

int main(void)
{
    spi_config_t cfg = SPI_CONFIG_DEFAULT(5000000u);
    cfg.loopback = true;
    BSP_CHECK(spi_init(SPI0, SOC_PCLK_HZ, &cfg) == HAL_OK, 1);
    BSP_CHECK(spi_cs_select(SPI0, 1) == HAL_OK, 2);
    BSP_CHECK(spi_set_watermarks(SPI0, 0, 0) == HAL_OK, 3);
    BSP_CHECK(bsp_irq_register(IRQ_SPI0, spi_isr, SPI0, 1) == HAL_OK, 4);
    spi_irq_enable(SPI0, SPI_IRQ_RXWM);
    bsp_irq_enable_external();
    SPI0->TXDATA = tx[sent++];
    BSP_CHECK(BSP_WAIT(received == COUNT, 150000), 5);
    BSP_CHECK(bsp_irq_count[IRQ_SPI0] > 0, 6);
    for (unsigned i = 0; i < COUNT; ++i) BSP_CHECK(rx[i] == tx[i], 0x10 + i);
    return 0;
}
