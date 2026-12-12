// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
/*
 * hal_can.h -- CAN 2.0A/B: one TX buffer, four-frame RX FIFO, two filters.
 * tq=(BRP+1)/PCLK; bit=(1+(TSEG1+1)+(TSEG2+1))*tq.
 */
#ifndef HAL_CAN_H
#define HAL_CAN_H
#include "hal_common.h"
#include "apb_can_regs.h"

typedef struct { uint32_t id; bool ide, rtr; uint8_t dlc; uint8_t data[8]; } can_frame_t;
typedef enum { CAN_MODE_NORMAL, CAN_MODE_LOOPBACK, CAN_MODE_SILENT, CAN_MODE_ONESHOT } can_mode_t;
typedef struct {
    uint32_t bitrate;
    uint16_t sample_point; /* per mille, 1..999 */
    uint8_t sjw;           /* time quanta, 1..4 */
    can_mode_t mode;
} can_config_t;
#define CAN_CONFIG_DEFAULT(b) { .bitrate = (b), .sample_point = 800, .sjw = 1, .mode = CAN_MODE_NORMAL }

typedef struct { uint16_t tec; uint8_t rec, lec; bool epass, boff, ewarn; } can_error_t;
#define CAN_IRQ_RXNE    APB_CAN_INT_EN_RXNE_MASK
#define CAN_IRQ_TXOK    APB_CAN_INT_EN_TXOK_MASK
#define CAN_IRQ_TXFAIL  APB_CAN_INT_EN_TXFAIL_MASK
#define CAN_IRQ_ARBLOST APB_CAN_INT_EN_ARBLOST_MASK
#define CAN_IRQ_ERR     APB_CAN_INT_EN_ERR_MASK
#define CAN_IRQ_EPASS   APB_CAN_INT_EN_EPASS_MASK
#define CAN_IRQ_BOFF    APB_CAN_INT_EN_BOFF_MASK
#define CAN_IRQ_RXOVF   APB_CAN_INT_EN_RXOVF_MASK

/* Calculate BTR from PCLK and configuration; HAL_EINVAL if timing cannot be met within 2%. */
int can_calc_btr(apb_can_regs_t *c, uint32_t pclk_hz, const can_config_t *cfg, uint32_t *btr);
/* Configure timing and mode, flush RX, disable IRQs and leave init; returns HAL status. */
int can_init(apb_can_regs_t *c, uint32_t pclk_hz, const can_config_t *cfg);
/* Enter init immediately, cancelling pending TX; returns HAL status. */
int can_enter_init(apb_can_regs_t *c);
/* Leave init; returns HAL status. */
int can_leave_init(apb_can_regs_t *c);
/* Queue a frame; HAL_EBUSY if TX pending, HAL_EINVAL for invalid arguments/state. */
int can_send(apb_can_regs_t *c, const can_frame_t *frame);
/* Queue and wait for TXOK/TXFAIL; timeout is poll count (0 uses HAL_POLL_LIMIT).
 * Do not clear TX completion interrupts concurrently; timeout leaves TX pending. */
int can_send_blocking(apb_can_regs_t *c, const can_frame_t *frame, uint32_t timeout);
/* Read and release the RX FIFO head; returns HAL_EEMPTY if no frame. */
int can_recv(apb_can_regs_t *c, can_frame_t *frame);
/* Set filter 0 or 1; ID and mask use natural 11/29-bit IDs, mask 1 means match.
 * match_ide selects IDE comparison; disabling both filters accepts all frames. */
int can_filter_set(apb_can_regs_t *c, unsigned index, bool enable, uint32_t id,
                   bool ide, uint32_t mask, bool match_ide);
/* Read TEC, REC, LEC and error states into result; returns HAL status. */
int can_error_status(apb_can_regs_t *c, can_error_t *result);
/* Request cancellation; an in-flight frame may still succeed with TXOK. */
int can_abort(apb_can_regs_t *c);
/* Enable the specified CAN_IRQ_* causes. */
void can_irq_enable(apb_can_regs_t *c, uint32_t mask);
/* Disable the specified CAN_IRQ_* causes. */
void can_irq_disable(apb_can_regs_t *c, uint32_t mask);
/* Return raw interrupt status, including disabled causes. */
uint32_t can_irq_status(apb_can_regs_t *c);
/* Clear sticky causes by writing 1; RXNE remains set until FIFO is drained. */
void can_irq_clear(apb_can_regs_t *c, uint32_t mask);
#endif
