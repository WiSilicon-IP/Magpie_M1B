// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
/* hal_spi.c -- APB SPI driver. */
#include "hal_spi.h"

int spi_init(apb_spi_regs_t *s, uint32_t pclk_hz, const spi_config_t *cfg)
{
    if (!s || !cfg || !pclk_hz || cfg->mode > 3 ||
        (cfg->frame_bits != 8 && cfg->frame_bits != 16 && cfg->frame_bits != 32) ||
        (cfg->master && !cfg->clk_hz)) return HAL_EINVAL;
    if (s->STATUS & APB_SPI_STATUS_BUSY_MASK) return HAL_EBUSY;
    uint32_t div = 0;
    if (cfg->master) {
        uint32_t ratio = pclk_hz / cfg->clk_hz + (pclk_hz % cfg->clk_hz != 0);
        uint32_t half = ratio / 2u + (ratio % 2u != 0);
        if (half > 65536u) return HAL_EINVAL;
        div = half ? half - 1u : 0u;
    }
    uint32_t ctrl = APB_SPI_CTRL_EN_MASK;
    if (cfg->master) ctrl |= APB_SPI_CTRL_MSTR_MASK;
    if (cfg->loopback) ctrl |= APB_SPI_CTRL_LOOP_MASK;
    if (cfg->lsb_first) ctrl |= APB_SPI_CTRL_LSBF_MASK;
    if (cfg->mode & 2u) ctrl |= APB_SPI_CTRL_CPOL_MASK;
    if (cfg->mode & 1u) ctrl |= APB_SPI_CTRL_CPHA_MASK;
    ctrl |= APB_SPI_FIELD_SET(CTRL, FSIZE, cfg->frame_bits == 8 ? 0 : cfg->frame_bits == 16 ? 1 : 2);
    s->CTRL = 0;
    s->INT_EN = 0;
    s->CLKDIV = div;
    s->CS = 1;
    s->FIFO_CTRL = APB_SPI_FIFO_CTRL_TXFLUSH_MASK | APB_SPI_FIFO_CTRL_RXFLUSH_MASK;
    s->INT_STAT = SPI_IRQ_DONE | SPI_IRQ_RXOVF | SPI_IRQ_TXUNF;
    s->CTRL = ctrl;
    return HAL_OK;
}

int spi_cs_select(apb_spi_regs_t *s, unsigned cs)
{
    if (!s || cs > 3) return HAL_EINVAL;
    if ((s->STATUS & APB_SPI_STATUS_BUSY_MASK) || (s->CS & APB_SPI_CS_ASSERT_MASK)) return HAL_EBUSY;
    s->CS = (s->CS & ~APB_SPI_CS_SEL_MASK) | (1u << cs);
    return HAL_OK;
}

int spi_cs_manual(apb_spi_regs_t *s, bool asserted)
{
    if (!s) return HAL_EINVAL;
    s->CS = (s->CS & APB_SPI_CS_SEL_MASK) | APB_SPI_CS_MANUAL_MASK |
            (asserted ? APB_SPI_CS_ASSERT_MASK : 0u);
    return HAL_OK;
}

int spi_cs_auto(apb_spi_regs_t *s)
{
    if (!s) return HAL_EINVAL;
    if (s->STATUS & APB_SPI_STATUS_BUSY_MASK) return HAL_EBUSY;
    s->CS &= APB_SPI_CS_SEL_MASK;
    return HAL_OK;
}

int spi_set_watermarks(apb_spi_regs_t *s, unsigned tx, unsigned rx)
{
    if (!s || tx > 7 || rx > 7) return HAL_EINVAL;
    s->FIFO_CTRL = APB_SPI_FIELD_SET(FIFO_CTRL, TXWM, tx) | APB_SPI_FIELD_SET(FIFO_CTRL, RXWM, rx);
    return HAL_OK;
}

int spi_fifo_flush(apb_spi_regs_t *s, bool tx, bool rx)
{
    if (!s) return HAL_EINVAL;
    if (s->STATUS & APB_SPI_STATUS_BUSY_MASK) return HAL_EBUSY;
    s->FIFO_CTRL = (s->FIFO_CTRL & (APB_SPI_FIFO_CTRL_TXWM_MASK | APB_SPI_FIFO_CTRL_RXWM_MASK)) |
        (tx ? APB_SPI_FIFO_CTRL_TXFLUSH_MASK : 0u) | (rx ? APB_SPI_FIFO_CTRL_RXFLUSH_MASK : 0u);
    return HAL_OK;
}

int spi_transfer(apb_spi_regs_t *s, const void *tx, void *rx, size_t n)
{
    if (!s) return HAL_EINVAL;
    if (!n) return HAL_OK;
    uint32_t ctrl = s->CTRL;
    unsigned bits = APB_SPI_FIELD_GET(CTRL, FSIZE, ctrl);
    if (!(ctrl & APB_SPI_CTRL_EN_MASK) || (ctrl & APB_SPI_CTRL_RXDIS_MASK) || bits > 2) return HAL_EINVAL;
    if (!(s->STATUS & APB_SPI_STATUS_TXE_MASK) ||
        (s->STATUS & (APB_SPI_STATUS_BUSY_MASK | APB_SPI_STATUS_RXNE_MASK))) return HAL_EBUSY;
    for (size_t i = 0; i < n; ++i) {
        uint32_t v = 0;
        if (tx) v = bits == 0 ? ((const uint8_t *)tx)[i] : bits == 1 ? ((const uint16_t *)tx)[i] : ((const uint32_t *)tx)[i];
        s->TXDATA = v;
        uint32_t limit = HAL_POLL_LIMIT;
        while (!(s->STATUS & APB_SPI_STATUS_RXNE_MASK)) {
            if (HAL_POLL_LIMIT && --limit == 0) return HAL_ETIMEOUT;
        }
        v = s->RXDATA;
        if (rx) {
            if (bits == 0) ((uint8_t *)rx)[i] = (uint8_t)v;
            else if (bits == 1) ((uint16_t *)rx)[i] = (uint16_t)v;
            else ((uint32_t *)rx)[i] = v;
        }
    }
    uint32_t limit = HAL_POLL_LIMIT;
    while (s->STATUS & APB_SPI_STATUS_BUSY_MASK) {
        if (HAL_POLL_LIMIT && --limit == 0) return HAL_ETIMEOUT;
    }
    return HAL_OK;
}

int spi_write(apb_spi_regs_t *s, const void *tx, size_t n)
{
    if (n && !tx) return HAL_EINVAL;
    return spi_transfer(s, tx, NULL, n);
}

int spi_read(apb_spi_regs_t *s, void *rx, size_t n)
{
    if (n && !rx) return HAL_EINVAL;
    return spi_transfer(s, NULL, rx, n);
}
