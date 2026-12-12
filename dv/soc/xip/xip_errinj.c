/* SoC v2.0 XIP + I-cache refill-error injection (HSR-XIP-02 / HSR-XIP-03).
 * Build: CRC=1 ICACHE=16384 (LINE_CRC flash image, I-cache on). The testbench corrupts the stored
 * CRC of the flash line that holds `victim` (+BADLINE), so the controller rejects the line (two
 * reads) and answers the I-cache refill with an error response.
 * Checks:
 *  (a) SAFETY_STAT sticky bits [3] XIP and [6] I-cache are set after the refill error and clear by W1C
 *  (c) the core got zero words: illegal-instruction trap (mcause 2) at mepc == victim, no hang,
 *      the call returns without executing victim (a0 unchanged)
 *  (b) the second call re-raises both flags (the line was not allocated); the testbench counts the
 *      refill bursts to the victim line (must be one per call) and the safety pulses. */
#include <stdint.h>
#define CONSOLE (*(volatile uint32_t *)0x10000000u)
#define SYS(o)  (*(volatile uint32_t *)(0x10007000u + (o)))
#define SAFETY_CTRL 0x14
#define SAFETY_STAT 0x18
#define SAFETY_EVT_EN 0x30
#define EVT_XIP (1u << 3)
#define EVT_IC  (1u << 6)
static void puts_(const char *s) { while (*s) CONSOLE = (uint8_t)*s++; }
static void hex_(uint32_t v) { for (int i = 28; i >= 0; i -= 4) CONSOLE = "0123456789abcdef"[(v >> i) & 15]; }

/* trap save area: [0] t5 [1] last mcause [2] count [3] last mepc */
volatile uint32_t trapsave[4];
extern void errinj_trap(void);
uint32_t victim(uint32_t x);

__asm__(
    "    .section .text.victim,\"ax\"\n"
    "    .skip 64\n"
    "    .balign 256\n"
    "    .global victim\n"
    "victim:\n"
    "    addi a0, a0, 1\n"
    "    ret\n"
    "    .balign 256\n"
    "    .skip 64\n"
    "    .text\n"
    "    .balign 4\n"
    "    .global errinj_trap\n"
    "errinj_trap:\n"
    "    csrrw t6, mscratch, t6\n"      /* t6 = &trapsave */
    "    sw   t5, 0(t6)\n"
    "    csrr t5, mcause\n"
    "    sw   t5, 4(t6)\n"
    "    lw   t5, 8(t6)\n"
    "    addi t5, t5, 1\n"
    "    sw   t5, 8(t6)\n"
    "    csrr t5, mepc\n"
    "    sw   t5, 12(t6)\n"
    "    csrw mepc, ra\n"              /* skip the call: return to the caller of victim */
    "    lw   t5, 0(t6)\n"
    "    csrrw t6, mscratch, t6\n"
    "    mret\n"
);

static int bad;
static void chk(const char *what, int ok) { if (!ok) { puts_("FAIL: "); puts_(what); puts_("\n"); bad++; } }

int main(void) {
    puts_("XIP errinj: start\n");
    __asm__ volatile("csrw mscratch, %0" :: "r"(trapsave));
    __asm__ volatile("csrw mtvec, %0" :: "r"((uint32_t)errinj_trap));
    SYS(SAFETY_CTRL) = SYS(SAFETY_CTRL) & ~1u;     /* MAJOR_RST_EN off: observe, do not reset */
    SYS(SAFETY_EVT_EN) = 0;
    SYS(SAFETY_STAT) = 0xFF;                      /* W1C */
    chk("stat clean before", (SYS(SAFETY_STAT) & 0xFF) == 0);

    /* first call: refill of the victim line fails */
    uint32_t r = victim(10);
    uint32_t st1 = SYS(SAFETY_STAT);
    puts_("call1 r="); hex_(r); puts_(" stat="); hex_(st1); puts_(" cause="); hex_(trapsave[1]);
    puts_(" cnt="); hex_(trapsave[2]); puts_(" mepc="); hex_(trapsave[3]); puts_("\n");
    chk("call1 returned a0 unchanged (victim not executed)", r == 10);
    chk("call1 illegal-instruction trap", trapsave[2] == 1 && trapsave[1] == 2);
    chk("call1 mepc == victim", trapsave[3] == (uint32_t)victim);
    chk("call1 XIP flag", (st1 & EVT_XIP) != 0);
    chk("call1 I-cache flag", (st1 & EVT_IC) != 0);

    /* W1C clears */
    SYS(SAFETY_STAT) = EVT_XIP | EVT_IC;
    uint32_t stc = SYS(SAFETY_STAT);
    puts_("cleared stat="); hex_(stc); puts_("\n");
    chk("W1C clears XIP/I-cache flags", (stc & (EVT_XIP | EVT_IC)) == 0);

    /* second call: line was not allocated -> refill again -> error again */
    r = victim(20);
    uint32_t st2 = SYS(SAFETY_STAT);
    puts_("call2 r="); hex_(r); puts_(" stat="); hex_(st2); puts_(" cnt="); hex_(trapsave[2]); puts_("\n");
    chk("call2 returned a0 unchanged", r == 20);
    chk("call2 trap", trapsave[2] == 2 && trapsave[1] == 2);
    chk("call2 XIP flag again (line refilled again)", (st2 & EVT_XIP) != 0);
    chk("call2 I-cache flag again (line refilled again)", (st2 & EVT_IC) != 0);
    SYS(SAFETY_STAT) = 0xFF;
    chk("final clear", (SYS(SAFETY_STAT) & 0xFF) == 0);

    puts_(bad ? "XIP_ERRINJ FAIL\n" : "XIP_ERRINJ PASS\n");
    return bad;
}
