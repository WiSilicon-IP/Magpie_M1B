// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
/* hal_can.c -- apb_can driver. */
#include "hal_can.h"

int can_calc_btr(apb_can_regs_t *c, uint32_t pclk_hz, const can_config_t *cfg, uint32_t *btr)
{
    if (!c || !cfg || !btr || !pclk_hz || !cfg->bitrate || !cfg->sample_point ||
        cfg->sample_point >= 1000 || cfg->sjw < 1 || cfg->sjw > 4 ||
        cfg->mode < CAN_MODE_NORMAL || cfg->mode > CAN_MODE_ONESHOT) return HAL_EINVAL;
    uint32_t best_err = 0xffffffffu, best_sp = 0xffffffffu, best = 0;
    for (uint32_t tq = 3; tq <= 25; tq++) {
        uint64_t denom = (uint64_t)cfg->bitrate * tq;
        uint64_t brp = ((uint64_t)pclk_hz + denom / 2u) / denom;
        if (brp < 1 || brp > 1024) continue;
        uint32_t actual = (uint32_t)((uint64_t)pclk_hz / (brp * tq));
        uint32_t err = actual > cfg->bitrate ? actual - cfg->bitrate : cfg->bitrate - actual;
        if ((uint64_t)err * 50u > cfg->bitrate) continue;
        for (uint32_t s2 = cfg->sjw; s2 <= 8; s2++) {
            if (tq <= 1 + s2 || tq - 1 - s2 > 16) continue;
            uint32_t sp = (1000u * (tq - s2) + tq / 2u) / tq;
            uint32_t e = sp > cfg->sample_point ? sp - cfg->sample_point : cfg->sample_point - sp;
            if (err < best_err || (err == best_err && e <= best_sp)) {
                best_err = err; best_sp = e;
                best = ((uint32_t)cfg->sjw - 1u) << 24 | (s2 - 1u) << 20 |
                       (tq - s2 - 2u) << 16 | ((uint32_t)brp - 1u);
            }
        }
    }
    if (best_err == 0xffffffffu) return HAL_EINVAL;
    *btr = best;
    return HAL_OK;
}
int can_enter_init(apb_can_regs_t *c) { if (!c) return HAL_EINVAL; c->CTRL |= APB_CAN_CTRL_INIT_MASK; return HAL_OK; }
int can_leave_init(apb_can_regs_t *c) { if (!c) return HAL_EINVAL; c->CTRL &= ~APB_CAN_CTRL_INIT_MASK; return HAL_OK; }
int can_init(apb_can_regs_t *c, uint32_t pclk_hz, const can_config_t *cfg)
{
    uint32_t btr;
    int r = can_calc_btr(c, pclk_hz, cfg, &btr);
    if (r != HAL_OK) return r;
    c->CTRL = APB_CAN_CTRL_INIT_MASK;
    c->INT_EN = 0; c->BTR = btr; c->AFC = 0;
    c->CMD = APB_CAN_CMD_RXFLUSH_MASK; c->INT_STAT = 0xfeu;
    uint32_t mode = 0;
    if (cfg->mode == CAN_MODE_LOOPBACK) mode = APB_CAN_CTRL_LBK_MASK;
    if (cfg->mode == CAN_MODE_SILENT) mode = APB_CAN_CTRL_SILENT_MASK;
    if (cfg->mode == CAN_MODE_ONESHOT) mode = APB_CAN_CTRL_ONESHOT_MASK;
    c->CTRL = mode;
    return HAL_OK;
}
int can_send(apb_can_regs_t *c, const can_frame_t *f)
{
    if (!c || !f || f->dlc > 8 || f->id > (f->ide ? 0x1fffffffu : 0x7ffu)) return HAL_EINVAL;
    if (c->STATUS & APB_CAN_STATUS_TXREQ_MASK) return HAL_EBUSY;
    if ((c->CTRL & (APB_CAN_CTRL_INIT_MASK | APB_CAN_CTRL_SILENT_MASK)) ||
        (c->STATUS & APB_CAN_STATUS_BOFF_MASK)) return HAL_EINVAL;
    uint32_t d0 = 0, d1 = 0;
    if (!f->rtr) for (unsigned i = 0; i < f->dlc; i++) {
        if (i < 4) d0 |= (uint32_t)f->data[i] << (8u*i);
        else d1 |= (uint32_t)f->data[i] << (8u*(i-4u));
    }
    c->TX_ID = f->ide ? f->id : f->id << 18;
    c->TX_CTRL = (f->ide ? APB_CAN_TX_CTRL_IDE_MASK : 0) | (f->rtr ? APB_CAN_TX_CTRL_RTR_MASK : 0) | f->dlc;
    c->TX_D0 = d0; c->TX_D1 = d1;
    c->INT_STAT = CAN_IRQ_TXOK | CAN_IRQ_TXFAIL;
    c->CMD = APB_CAN_CMD_TXREQ_MASK;
    return HAL_OK;
}
int can_send_blocking(apb_can_regs_t *c, const can_frame_t *f, uint32_t timeout)
{
    int r = can_send(c, f); if (r != HAL_OK) return r;
    if (!timeout) timeout = HAL_POLL_LIMIT;
    while (timeout--) {
        uint32_t s = c->INT_STAT;
        if (s & CAN_IRQ_TXFAIL) return HAL_EIO;
        if (s & CAN_IRQ_TXOK) return HAL_OK;
    }
    return HAL_ETIMEOUT;
}
int can_recv(apb_can_regs_t *c, can_frame_t *f)
{
    if (!c || !f) return HAL_EINVAL;
    if (!(c->STATUS & APB_CAN_STATUS_RXNE_MASK)) return HAL_EEMPTY;
    uint32_t id = c->RX_ID, ctrl = c->RX_CTRL, d0 = c->RX_D0, d1 = c->RX_D1;
    f->ide = (ctrl & APB_CAN_RX_CTRL_IDE_MASK) != 0;
    f->rtr = (ctrl & APB_CAN_RX_CTRL_RTR_MASK) != 0;
    f->dlc = (uint8_t)(ctrl & APB_CAN_RX_CTRL_DLC_MASK);
    f->id = f->ide ? id : id >> 18;
    for (unsigned i = 0; i < 4; i++) { f->data[i] = (uint8_t)(d0 >> (8u*i)); f->data[i+4] = (uint8_t)(d1 >> (8u*i)); }
    c->CMD = APB_CAN_CMD_RXREL_MASK;
    return HAL_OK;
}
int can_filter_set(apb_can_regs_t *c, unsigned index, bool enable, uint32_t id, bool ide, uint32_t mask, bool match_ide)
{
    if (!c || index > 1 || id > (ide ? 0x1fffffffu : 0x7ffu) || mask > (ide ? 0x1fffffffu : 0x7ffu)) return HAL_EINVAL;
    uint32_t bit = 1u << index;
    c->AFC &= ~bit;
    uint32_t fid = (ide ? id : id << 18) | (ide ? APB_CAN_AF_ID0_IDE_MASK : 0);
    uint32_t msk = (ide ? mask : mask << 18) | (match_ide ? APB_CAN_AF_MSK0_IDE_MASK : 0);
    if (index == 0) { c->AF_ID0 = fid; c->AF_MSK0 = msk; }
    else { c->AF_ID1 = fid; c->AF_MSK1 = msk; }
    if (enable) c->AFC |= bit;
    return HAL_OK;
}
int can_error_status(apb_can_regs_t *c, can_error_t *e)
{
    if (!c || !e) return HAL_EINVAL;
    uint32_t s = c->STATUS, n = c->ERRCNT;
    e->tec = (uint16_t)APB_CAN_FIELD_GET(ERRCNT, TEC, n); e->rec = (uint8_t)APB_CAN_FIELD_GET(ERRCNT, REC, n);
    e->lec = (uint8_t)APB_CAN_FIELD_GET(STATUS, LEC, s);
    e->epass = (s & APB_CAN_STATUS_EPASS_MASK) != 0; e->boff = (s & APB_CAN_STATUS_BOFF_MASK) != 0; e->ewarn = (s & APB_CAN_STATUS_EWARN_MASK) != 0;
    return HAL_OK;
}
int can_abort(apb_can_regs_t *c) { if (!c) return HAL_EINVAL; c->CMD = APB_CAN_CMD_ABORT_MASK; return HAL_OK; }
void can_irq_enable(apb_can_regs_t *c, uint32_t m) { c->INT_EN |= m; }
void can_irq_disable(apb_can_regs_t *c, uint32_t m) { c->INT_EN &= ~m; }
uint32_t can_irq_status(apb_can_regs_t *c) { return c->INT_STAT; }
void can_irq_clear(apb_can_regs_t *c, uint32_t m) { c->INT_STAT = m & 0xfeu; }
