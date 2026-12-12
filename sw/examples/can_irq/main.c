// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
/* CAN TX completion and RX FIFO interrupts in internal loopback. */
#include "bsp.h"
#include "hal_can.h"

static volatile can_frame_t received[3];
static volatile uint32_t rx_count, tx_count, unexpected;
static void can_isr(uint32_t source, void *arg)
{
    (void)source;
    apb_can_regs_t *c = arg;
    uint32_t status = can_irq_status(c);
    if (status & CAN_IRQ_TXOK) { tx_count++; can_irq_clear(c, CAN_IRQ_TXOK); }
    if (status & CAN_IRQ_RXNE) {
        can_frame_t f;
        while (can_recv(c, &f) == HAL_OK) {
            if (rx_count < 3) {
                volatile can_frame_t *dst = &received[rx_count++];
                dst->id = f.id;
                dst->ide = f.ide;
                dst->rtr = f.rtr;
                dst->dlc = f.dlc;
                for (unsigned i = 0; i < sizeof f.data; ++i)
                    dst->data[i] = f.data[i];
            }
            else unexpected++;
        }
    }
}
int main(void)
{
    can_config_t cfg = CAN_CONFIG_DEFAULT(500000u);
    cfg.mode = CAN_MODE_LOOPBACK;
    BSP_CHECK(can_init(CAN0, SOC_PCLK_HZ, &cfg) == HAL_OK, 1);
    BSP_CHECK(bsp_irq_register(IRQ_CAN0, can_isr, CAN0, 1) == HAL_OK, 2);
    can_irq_enable(CAN0, CAN_IRQ_TXOK | CAN_IRQ_RXNE);
    bsp_irq_enable_external();
    for (uint32_t i = 0; i < 3; i++) {
        can_frame_t f = { .id = 0x100u + i, .dlc = 2, .data = { (uint8_t)i, (uint8_t)(i + 10u) } };
        BSP_CHECK(can_send(CAN0, &f) == HAL_OK, 10 + i);
        BSP_CHECK(BSP_WAIT(tx_count >= i + 1 && rx_count >= i + 1, 100000), 20 + i);
    }
    can_irq_disable(CAN0, CAN_IRQ_TXOK | CAN_IRQ_RXNE);
    BSP_CHECK(unexpected == 0 && tx_count == 3 && rx_count == 3, 30);
    for (unsigned i = 0; i < 3; i++) {
        BSP_CHECK(received[i].id == 0x100u + i && !received[i].ide && !received[i].rtr && received[i].dlc == 2, 40 + i);
        BSP_CHECK(received[i].data[0] == i && received[i].data[1] == i + 10u, 50 + i);
    }
    BSP_CHECK(bsp_irq_count[IRQ_CAN0] >= 3, 60);
    return 0;
}
