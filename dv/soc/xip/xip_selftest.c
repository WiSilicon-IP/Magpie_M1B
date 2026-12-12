/* SoC v2.0 XIP self-test: runs from the flash; checks constants read through the data
 * side from the flash, initialised data copied from the flash, a far call across the
 * window and the controller counters. Characters go to 0x1000_0000 (TB console). */
#include <stdint.h>
#define CONSOLE (*(volatile uint32_t *)0x10000000u)
#define XIP(o)  (*(volatile uint32_t *)(0x10008000u + (o)))
#define N 512
static void puts_(const char *s) { while (*s) CONSOLE = (uint8_t)*s++; }
static void hex_(uint32_t v) { for (int i = 28; i >= 0; i -= 4) CONSOLE = "0123456789abcdef"[(v >> i) & 15]; }

#define T(i) ((uint32_t)(i) * 2654435761u ^ 0x5a5a1234u)
#define R8(i) T(i), T(i+1), T(i+2), T(i+3), T(i+4), T(i+5), T(i+6), T(i+7)
#define R64(i) R8(i), R8(i+8), R8(i+16), R8(i+24), R8(i+32), R8(i+40), R8(i+48), R8(i+56)
static const uint32_t table[N] = {
    R64(0), R64(64), R64(128), R64(192), R64(256), R64(320), R64(384), R64(448)
};
static uint32_t data_word = 0x600dda7au;

/* own section: a non-sequential call target */
__attribute__((noinline, section(".text.far"))) uint32_t far_fn(uint32_t x) { return x * 3u + 1u; }

int main(void) {
    int bad = 0;
    volatile const uint32_t *t = table;
    puts_("XIP selftest: running from flash\n");
    for (uint32_t i = 0; i < N; i++)
        if (t[i] != T(i)) bad++;
    if (data_word != 0x600dda7au) bad++;
    if (far_fn(41) != 124) bad++;
    puts_("XCFG="); hex_(XIP(0x0C)); puts_(" CNT_CMD="); hex_(XIP(0x30));
    puts_(" CNT_PE="); hex_(XIP(0x34)); puts_(" CNT_SEQ="); hex_(XIP(0x38)); puts_("\n");
    if ((XIP(0x04) & 0x4u) == 0) { puts_("not in continuous mode\n"); bad++; }
    puts_(bad ? "XIP_SELFTEST FAIL\n" : "XIP_SELFTEST PASS\n");
    return bad;
}
