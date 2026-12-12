// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
/*
 * bsp.h -- Magpie M1B board support: trap/interrupt dispatch, console,
 * delays, and the simulation result mailbox.
 */
#ifndef BSP_H
#define BSP_H

#include <stdint.h>
#include <stddef.h>
#include "magpie_soc.h"
#include "riscv_csr.h"

#ifdef __cplusplus
extern "C" {
#endif

/* ------------------------------------------------------------- traps/IRQs
 * crt0 installs a single direct-mode trap vector that saves the caller-saved
 * registers and calls bsp_trap_dispatch():
 *   mcause = MEI  -> claim PLIC sources in a loop, call the registered
 *                    handler of each, complete it (level gateway: if the
 *                    device still requests, it pends again immediately)
 *   mcause = MTI  -> timer handler (bsp_set_timer_handler)
 *   mcause = MSI  -> software handler (bsp_set_soft_handler)
 *   exception     -> exception handler; it returns the mepc to resume at.
 *                    Default handler reports a failure and stops.
 * Handlers run with interrupts disabled (no nesting).
 */
typedef void (*bsp_irq_handler_t)(uint32_t source, void *arg);
typedef void (*bsp_core_handler_t)(void);
typedef uint32_t (*bsp_exc_handler_t)(uint32_t mcause, uint32_t mepc, uint32_t mtval);

/* Register a PLIC source handler, set its priority (1..7) and enable it in
 * the PLIC. Does not touch mie/mstatus; call bsp_irq_enable_external(). */
int  bsp_irq_register(uint32_t source, bsp_irq_handler_t h, void *arg, uint32_t prio);
void bsp_irq_unregister(uint32_t source);
/* Handlers for the CLINT timer / software interrupt and for synchronous
 * exceptions (NULL restores the default). */
void bsp_set_timer_handler(bsp_core_handler_t h);
void bsp_set_soft_handler(bsp_core_handler_t h);
void bsp_set_exception_handler(bsp_exc_handler_t h);

/* Set mie.MEIE and mstatus.MIE so PLIC interrupts reach the core. */
static inline void bsp_irq_enable_external(void) { csr_set(mie, MIE_MEIE); irq_global_enable(); }

/* Counters for diagnostics (incremented by the dispatcher). */
extern volatile uint32_t bsp_irq_count[PLIC_NUM_SOURCES + 1];
extern volatile uint32_t bsp_spurious_count;

/* --------------------------------------------------------------- console
 * UART0, 8N1, polled. BSP_CONSOLE_BAUD defaults to 115200; the simulation
 * build sets it to SOC_CLK_HZ/64 (divisor 3) to match the testbench decoder. */
#ifndef BSP_CONSOLE_BAUD
#define BSP_CONSOLE_BAUD 115200u
#endif
/* (Re)initialise UART0 as the console; bsp_putc() calls it on first use. */
void bsp_console_init(void);
/* Blocking character / string output ('\n' is sent as "\r\n"). */
void bsp_putc(char c);
void bsp_puts(const char *s);
/* Wait until every queued console character has left the pin. Call before
 * reconfiguring UART0 or ending a simulation. */
void bsp_console_flush(void);
/* Minimal printf: %d %u %x %08x %c %s %p %%, width/zero-pad for d/u/x. */
int  bsp_printf(const char *fmt, ...) __attribute__((format(printf, 1, 2)));

/* ---------------------------------------------------------------- timing */
uint64_t bsp_mtime(void);                 /* CLINT mtime, SOC_MTIME_HZ ticks */
void     bsp_delay_cycles(uint32_t n);    /* busy-wait on mtime */
void     bsp_delay_us(uint32_t us);

/* ---------------------------------------------------- simulation mailbox
 * The SoC testbench watches SRAM word SOC_MAILBOX_BASE+0xF0: PASS value ends
 * the run successfully, 0xBAD0xxxx ends it with error code xxxx. Harmless on
 * silicon (it is just SRAM). BSP_SIM_MARKER is a word that survives a WDT or
 * debugger reset; crt0 zeroes the whole mailbox after power-on / pin reset. */
#define BSP_SIM_SIGNATURE (*(volatile uint32_t *)(SOC_MAILBOX_BASE + 0xF0u))
#define BSP_SIM_MARKER    (*(volatile uint32_t *)(SOC_MAILBOX_BASE + 0xF4u))
#define BSP_SIM_PASS      0x600D600Du
/* Write the PASS / FAIL(code) signature and stop. main() returning calls
 * bsp_exit(), which flushes the console and then calls one of these. */
void bsp_sim_pass(void) __attribute__((noreturn));
void bsp_sim_fail(uint32_t code) __attribute__((noreturn));
#define BSP_CHECK(cond, code) do { if (!(cond)) bsp_sim_fail(code); } while (0)

/* Spin until cond is true or n retries elapse; evaluates to the last value of
 * cond (1 = met). cond is evaluated at most n+1 times and its result is
 * latched, so a side-effecting condition (e.g. one that pops a FIFO) is safe. */
#define BSP_WAIT(cond, n) ({ uint32_t __n = (n); int __ok; \
    while (!(__ok = !!(cond)) && __n) { __n--; cpu_relax(); } __ok; })

#ifdef __cplusplus
}
#endif
#endif /* BSP_H */
