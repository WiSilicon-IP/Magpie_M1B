// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
/* trap.c -- trap dispatcher behind bsp_trap_entry (crt0.S). */
#include "bsp.h"
#include "hal_plic.h"
#include "hal_clint.h"

typedef struct { bsp_irq_handler_t fn; void *arg; } irq_slot_t;

static irq_slot_t          irq_table[PLIC_NUM_SOURCES + 1];
static bsp_core_handler_t  timer_handler;
static bsp_core_handler_t  soft_handler;
static bsp_exc_handler_t   exc_handler;

volatile uint32_t bsp_irq_count[PLIC_NUM_SOURCES + 1];
volatile uint32_t bsp_spurious_count;

int bsp_irq_register(uint32_t source, bsp_irq_handler_t h, void *arg, uint32_t prio)
{
    if (source == 0 || source > PLIC_NUM_SOURCES || h == NULL || prio == 0 || prio > 7)
        return HAL_EINVAL;
    uint32_t key = irq_save();
    irq_table[source].fn  = h;
    irq_table[source].arg = arg;
    plic_set_priority(source, prio);
    plic_enable(source);
    irq_restore(key);
    return HAL_OK;
}

void bsp_irq_unregister(uint32_t source)
{
    if (source == 0 || source > PLIC_NUM_SOURCES) return;
    uint32_t key = irq_save();
    plic_disable(source);
    plic_set_priority(source, 0);
    irq_table[source].fn = NULL;
    irq_restore(key);
}

void bsp_set_timer_handler(bsp_core_handler_t h)     { timer_handler = h; }
void bsp_set_soft_handler(bsp_core_handler_t h)      { soft_handler = h; }
void bsp_set_exception_handler(bsp_exc_handler_t h)  { exc_handler = h; }

static void handle_external(void)
{
    uint32_t id;
    while ((id = plic_claim()) != 0) {
        if (id <= PLIC_NUM_SOURCES && irq_table[id].fn) {
            bsp_irq_count[id]++;
            irq_table[id].fn(id, irq_table[id].arg);
        } else {
            /* No handler: mask it, otherwise a level source re-pends forever. */
            bsp_spurious_count++;
            plic_disable(id);
        }
        plic_complete(id);
    }
}

uint32_t bsp_trap_dispatch(uint32_t mcause, uint32_t mepc, uint32_t mtval)
{
    if (mcause & MCAUSE_INT) {
        switch (mcause) {
        case MCAUSE_MEI: handle_external(); break;
        case MCAUSE_MTI:
            if (timer_handler) timer_handler();
            else clint_timer_stop();          /* avoid an interrupt storm */
            break;
        case MCAUSE_MSI:
            if (soft_handler) soft_handler();
            clint_soft_clear();
            break;
        default:
            bsp_spurious_count++;
            break;
        }
        return mepc;
    }
    if (exc_handler) return exc_handler(mcause, mepc, mtval);
    bsp_printf("\nTRAP mcause=%x mepc=%x mtval=%x\n", (unsigned)mcause, (unsigned)mepc, (unsigned)mtval);
    bsp_sim_fail(0xE000u | (mcause & 0xFFu));
}
