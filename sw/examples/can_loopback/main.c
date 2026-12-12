// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
/* CAN internal loopback and acceptance filtering. */
#include "bsp.h"
#include "hal_can.h"

static void exchange(const can_frame_t *tx, uint32_t code)
{
    can_frame_t rx;
    BSP_CHECK(can_send_blocking(CAN0, tx, 100000) == HAL_OK, code);
    BSP_CHECK(BSP_WAIT((CAN0->STATUS & APB_CAN_STATUS_RXNE_MASK) != 0, 10000), code + 1);
    BSP_CHECK(can_recv(CAN0, &rx) == HAL_OK, code + 2);
    BSP_CHECK(rx.id == tx->id && rx.ide == tx->ide && rx.rtr == tx->rtr && rx.dlc == tx->dlc, code + 3);
    if (!tx->rtr) for (unsigned i = 0; i < tx->dlc; i++) BSP_CHECK(rx.data[i] == tx->data[i], code + 4);
}
int main(void)
{
    can_config_t cfg = CAN_CONFIG_DEFAULT(500000u);
    cfg.mode = CAN_MODE_LOOPBACK;
    BSP_CHECK(can_init(CAN0, SOC_PCLK_HZ, &cfg) == HAL_OK, 1);
    can_frame_t a = { .id = 0x123, .dlc = 0 };
    can_frame_t b = { .id = 0x1abcde3, .ide = true, .dlc = 8, .data = {1,2,3,4,5,6,7,8} };
    can_frame_t r = { .id = 0x321, .rtr = true, .dlc = 8 };
    exchange(&a, 10); exchange(&b, 20); exchange(&r, 30);
    BSP_CHECK(can_filter_set(CAN0, 0, true, a.id, false, 0x7ff, true) == HAL_OK, 40);
    BSP_CHECK(can_send_blocking(CAN0, &b, 100000) == HAL_OK, 41);
    BSP_CHECK(can_recv(CAN0, &b) == HAL_EEMPTY, 42);
    exchange(&a, 50);
    return 0;
}
