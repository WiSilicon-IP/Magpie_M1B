/* SoC v2.0 XIP: program the flash while executing from it (R7).
 * main() runs from the flash; flash_update() is copied to SRAM by crt0 (.data) and runs from
 * there: it enters direct mode, erases one 4 KB sector, programs 64 bytes, polls WIP and leaves
 * direct mode (xip_dmode_o falls together with xip_inv_o: an I-cache must drop stale lines).
 * main() then reads the region back through the XIP window and compares, before and after.
 * flash_update() must not touch the flash window: no calls, no constants from .rodata. */
#include <stdint.h>
#define CONSOLE (*(volatile uint32_t *)0x10000000u)
#define XQ(o)   (*(volatile uint32_t *)(0x10008000u + (o)))
#define WIN     ((volatile uint32_t *)0x30000000u)
#define TGT     0x00010000u          /* flash/window offset of the sector to rewrite */
#define NW      16                   /* words programmed */

static void puts_(const char *s) { while (*s) CONSOLE = (uint8_t)*s++; }
static void hex_(uint32_t v) { for (int i = 28; i >= 0; i -= 4) CONSOLE = "0123456789abcdef"[(v >> i) & 15]; }
static uint32_t pat(uint32_t i, uint32_t seed) { return (i * 0x9E3779B9u) ^ seed; }

#define RAMFN __attribute__((noinline, section(".data.ramfunc")))
/* one direct transfer: type 0 TX / 1 RX, x1, nbytes, keep CS */
#define DX(typ, nb, keep, d) do { XQ(0x20) = (d); XQ(0x1C) = ((keep) << 6) | (((nb) - 1) << 4) | (typ); \
                                  while (XQ(0x04) & 0x10u) ; } while (0)
#define BE32(a) ((((a) >> 24) & 0xFFu) | (((a) >> 8) & 0xFF00u) | (((a) << 8) & 0xFF0000u) | ((a) << 24))

RAMFN int flash_update(uint32_t seed) {
    uint32_t sr;
    XQ(0x18) = 1;                                   /* DCTRL.REQ */
    while (!(XQ(0x04) & 0x1u)) ;                    /* STATUS.DMODE */
    DX(0, 1, 0, 0x06);                              /* WREN */
    DX(0, 1, 1, 0x20); DX(0, 4, 0, BE32(TGT));      /* SE, 4-byte address */
    do { DX(0, 1, 1, 0x05); DX(1, 1, 0, 0); sr = XQ(0x20); } while (sr & 1u);
    DX(0, 1, 0, 0x06);
    DX(0, 1, 1, 0x02); DX(0, 4, 1, BE32(TGT));      /* PP */
    for (uint32_t i = 0; i < NW; i++) DX(0, 4, i != NW - 1, (i * 0x9E3779B9u) ^ seed);
    do { DX(0, 1, 1, 0x05); DX(1, 1, 0, 0); sr = XQ(0x20); } while (sr & 1u);
    XQ(0x18) = 0;                                   /* leave: xip_dmode_o falls, xip_inv_o */
    while (XQ(0x04) & 0x1u) ;
    return 0;
}

static int check(uint32_t seed, int erased_tail) {
    int bad = 0;
    for (uint32_t i = 0; i < NW; i++) if (WIN[TGT / 4 + i] != pat(i, seed)) bad++;
    if (erased_tail) for (uint32_t i = NW; i < NW + 16; i++) if (WIN[TGT / 4 + i] != 0xFFFFFFFFu) bad++;
    return bad;
}

int main(void) {
    int bad = 0;
    puts_("XIP flashprog: running from flash\n");
    (void)WIN[TGT / 4];                              /* the old contents are read (and could be cached) */
    flash_update(0x1234abcdu);
    bad += check(0x1234abcdu, 1);
    flash_update(0x0badf00du);                       /* second update: stale data must not survive */
    bad += check(0x0badf00du, 1);
    puts_("mismatches="); hex_((uint32_t)bad); puts_("\n");
    puts_(bad ? "XIP_FLASHPROG FAIL\n" : "XIP_FLASHPROG PASS\n");
    return bad;
}
