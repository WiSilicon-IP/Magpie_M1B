// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
/* bsp.c -- console, delays, sim mailbox, minimal libc for freestanding builds. */
#include <stdarg.h>
#include "bsp.h"
#include "hal_uart.h"
#include "hal_clint.h"

/* ------------------------------------------------------------ init / exit */
__attribute__((weak)) void bsp_init(void) { }

/* Called by crt0 before bsp_init(). The SRAM mailbox survives watchdog,
 * debugger and safety-error resets; after any other reset (power-on, reset
 * pin) its content is undefined (FPGA BRAM, SRAM macro power-up), so zero it. */
void bsp_mailbox_init(void)
{
    if (SYSCTL->RST_CAUSE & (SOC_SYSCTL_RST_CAUSE_WDT_MASK | SOC_SYSCTL_RST_CAUSE_DBG_MASK |
                             SOC_SYSCTL_RST_CAUSE_SAFETY_MASK)) return;
    for (volatile uint32_t *p = (volatile uint32_t *)SOC_MAILBOX_BASE;
         p < (volatile uint32_t *)(SOC_MAILBOX_BASE + 0x100u); p++)
        *p = 0;
}

__attribute__((weak, noreturn)) void bsp_exit(int code)
{
    bsp_console_flush();                 /* let the last line reach the pin */
    if (code == 0) bsp_sim_pass();
    bsp_sim_fail((uint32_t)code & 0xFFFFu);
}

void bsp_sim_pass(void)
{
    BSP_SIM_SIGNATURE = BSP_SIM_PASS;
    for (;;) cpu_relax();
}

void bsp_sim_fail(uint32_t code)
{
    BSP_SIM_SIGNATURE = 0xBAD00000u | (code & 0xFFFFu);
    for (;;) cpu_relax();
}

/* ----------------------------------------------------------------- console */
static int console_ready;

void bsp_console_init(void)
{
    uart_config_t cfg = UART_CONFIG_DEFAULT(BSP_CONSOLE_BAUD);
    uart_init(UART0, SOC_PCLK_HZ, &cfg);
    console_ready = 1;
}

void bsp_putc(char c)
{
    if (!console_ready) bsp_console_init();
    if (c == '\n') uart_putc(UART0, '\r');
    uart_putc(UART0, (uint8_t)c);
}

void bsp_puts(const char *s) { while (*s) bsp_putc(*s++); }

void bsp_console_flush(void) { if (console_ready) uart_flush(UART0); }

static void put_num(uint32_t v, unsigned base, int width, char pad, int neg)
{
    char buf[12];
    int n = 0;
    do { unsigned d = v % base; buf[n++] = (char)(d < 10 ? '0' + d : 'a' + d - 10); v /= base; } while (v);
    if (neg) { if (pad == '0') { bsp_putc('-'); width--; } else buf[n++] = '-'; }
    while (width-- > n) bsp_putc(pad);
    while (n) bsp_putc(buf[--n]);
}

int bsp_printf(const char *fmt, ...)
{
    va_list ap;
    va_start(ap, fmt);
    for (; *fmt; fmt++) {
        if (*fmt != '%') { bsp_putc(*fmt); continue; }
        char pad = ' ';
        int width = 0;
        fmt++;
        if (*fmt == '0') { pad = '0'; fmt++; }
        while (*fmt >= '0' && *fmt <= '9') width = width * 10 + (*fmt++ - '0');
        switch (*fmt) {
        case 'd': { int v = va_arg(ap, int); put_num(v < 0 ? (uint32_t)-v : (uint32_t)v, 10, width, pad, v < 0); break; }
        case 'u': put_num(va_arg(ap, unsigned), 10, width, pad, 0); break;
        case 'x': put_num(va_arg(ap, unsigned), 16, width, pad, 0); break;
        case 'p': bsp_puts("0x"); put_num((uint32_t)(uintptr_t)va_arg(ap, void *), 16, 8, '0', 0); break;
        case 'c': bsp_putc((char)va_arg(ap, int)); break;
        case 's': { const char *s = va_arg(ap, const char *); bsp_puts(s ? s : "(null)"); break; }
        case '%': bsp_putc('%'); break;
        case '\0': fmt--; break;
        default: bsp_putc('%'); bsp_putc(*fmt); break;
        }
    }
    va_end(ap);
    return 0;
}

/* ------------------------------------------------------------------ timing */
uint64_t bsp_mtime(void) { return clint_mtime(); }

void bsp_delay_cycles(uint32_t n)
{
    uint64_t end = clint_mtime() + n;
    while (clint_mtime() < end) cpu_relax();
}

void bsp_delay_us(uint32_t us) { bsp_delay_cycles(us * (SOC_MTIME_HZ / 1000000u)); }

/* -------------------------------------------- minimal libc (GCC may emit) */
void *memcpy(void *d, const void *s, size_t n)
{
    uint8_t *dp = d; const uint8_t *sp = s;
    while (n--) *dp++ = *sp++;
    return d;
}
void *memset(void *d, int c, size_t n)
{
    uint8_t *dp = d;
    while (n--) *dp++ = (uint8_t)c;
    return d;
}
void *memmove(void *d, const void *s, size_t n)
{
    uint8_t *dp = d; const uint8_t *sp = s;
    if (dp < sp) { while (n--) *dp++ = *sp++; }
    else { dp += n; sp += n; while (n--) *--dp = *--sp; }
    return d;
}
int memcmp(const void *a, const void *b, size_t n)
{
    const uint8_t *x = a, *y = b;
    for (; n; n--, x++, y++) if (*x != *y) return *x - *y;
    return 0;
}
size_t strlen(const char *s) { const char *p = s; while (*p) p++; return (size_t)(p - s); }
