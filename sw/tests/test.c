// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
/* test.c -- SoC v1 directed tests (build one per TEST=n, see Makefile).
 * Runs on the sw/ BSP: exceptions, PLIC sources and CLINT interrupts reach
 * the handlers below through bsp_trap_dispatch. */
#include "soc_test.h"
extern void misload_fn(volatile uint32_t *);
extern char misload_insn[], misload_resume[];
extern void stubload_fn(volatile uint32_t *);
extern char stubload_insn[], stubload_resume[];
extern void badjump_fn(volatile uint32_t *);
extern char badjump_resume[];
extern void misstore_fn(volatile uint32_t *);
extern char misstore_insn[], misstore_resume[];
volatile unsigned count, last_cause, last_pc, irq_id;
volatile unsigned initialized_data=0x13579bdf;
volatile unsigned expect_cause, expect_pc, resume_pc;
static uint32_t scratch[4];
static uint32_t on_exception(uint32_t cause, uint32_t pc, uint32_t tval) {
 (void)tval; last_cause=cause; last_pc=pc;
 if(cause != expect_cause || pc != expect_pc) FAIL(0x101);
 count++; return resume_pc;
}
static void on_external(uint32_t id, void *arg) {   /* BSP claims before, completes after */
 (void)arg; last_cause=MCAUSE_MEI; irq_id=id; count++;
#if TEST == 3
 if(id==1) { unsigned v=UART->RXDATA; if((v&255)!=0x55) FAIL(0x102); UART->IE=0; }
#elif TEST == 4
 if(id==4) GPIO->IS=1;
#elif TEST == 5 || TEST == 14
 if(id==5) TIMER->CH_IS0=1;
#elif TEST == 8
 if(id==8) { BERR_IE=0; }
#elif TEST == 12
 if(id==7) { CAN->INT_EN=0; }
#elif TEST == 16
 if(id==10) { REG(SOC_SYSCTL_BASE + 0x38) = 0u; }       /* level source: mask it in the handler */
#endif
}
static void on_soft(void)  { last_cause=MCAUSE_MSI; count++; }            /* BSP clears msip */
static void on_timer(void) { last_cause=MCAUSE_MTI; count++; REG(CLINT+0x4004)=0xffffffffu; }
void test_plic_enable(unsigned id) { CHECK(bsp_irq_register(id, on_external, 0, 1) == HAL_OK, 0x104); }
static void spin(unsigned n) { while(n--) __asm__ volatile("nop"); }
#if TEST == 16
volatile unsigned nmi_seen, nmi_cause;
__attribute__((interrupt("machine"), aligned(4))) static void nmi_handler(void) { nmi_cause = csr_read(mcause); nmi_seen++; }
#endif
int main(void) {
 bsp_set_exception_handler(on_exception); bsp_set_soft_handler(on_soft); bsp_set_timer_handler(on_timer);
#if TEST == 1
 CHECK(initialized_data==0x13579bdf && count==0,20); volatile uint32_t *p=scratch; *p=0x12345678; CHECK(*p==0x12345678,1); ((volatile uint8_t*)p)[1]=0xab; CHECK(*p==0x1234ab78,2); ((volatile uint16_t*)p)[1]=0xcdef; CHECK(*p==0xcdefab78,3);
 expect_cause=4; expect_pc=(uint32_t)misload_insn; resume_pc=(uint32_t)misload_resume;
 misload_fn(p); CHECK(count==1,4); expect_cause=6; expect_pc=(uint32_t)misstore_insn; resume_pc=(uint32_t)misstore_resume; misstore_fn(p); CHECK(count==2,19); done();
#elif TEST == 2
 UART->BAUD=3; UART->CTRL=13; const char *s="Magpie UART OK\n"; while(*s) { while(UART->STATUS&1) {} UART->TXDATA=*s++; } while(!(UART->STATUS&2) || (UART->STATUS&16)) {} done();
#elif TEST == 3
 plic_enable_src(1); UART->BAUD=3; UART->CTRL=0x8f; UART->IE=2; interrupts(1<<11); UART->TXDATA=0x55; for(unsigned i=0;i<20000 && !count;i++) spin(1); CHECK(count==1 && irq_id==1,5); done();
#elif TEST == 4
 GPIO->OE=0x55; GPIO->DOUT=0xa5; CHECK(GPIO->OE==0x55 && GPIO->DOUT==0xa5,6); CHECK((GPIO->DIN&1)==0,7); plic_enable_src(4); GPIO->ITYPE=1; GPIO->IPOL=1; GPIO->IS=1; GPIO->IE=1; interrupts(1<<11); GPIO->DOUT_SET=0x100; for(unsigned i=0;i<20000 && !count;i++) spin(1); CHECK(count==1 && irq_id==4 && (GPIO->DIN&1),8); done();
#elif TEST == 5
 plic_enable_src(5); interrupts(1<<11); TIMER->CH_LOAD0=2000; TIMER->CH_CTRL0=9; for(unsigned i=0;i<30000 && count<3;i++) spin(1); CHECK(count>=3 && irq_id==5,9); TIMER->CH_CTRL0=0; TIMER->CH_IS0=1; spin(100); count=0; TIMER->CH_LOAD0=1000; TIMER->CH_CTRL0=11; for(unsigned i=0;i<20000 && !count;i++) spin(1); CHECK(count==1,10); spin(3000); CHECK(count==1,11); done();
#elif TEST == 6
 if(MARK==0xdead1234) { CHECK((RST_CAUSE&2)!=0,21); RST_CAUSE=2; CHECK((RST_CAUSE&2)==0,22); done(); } if(MARK==0xfeed1234) FAIL(18); MARK=0xfeed1234; WDT->LOAD=12000; WDT->CTRL=5; for(unsigned i=0;i<5;i++){ spin(200); WDT->FEED=0xfeedc0de; } MARK=0xdead1234; for(;;) {}
#elif TEST == 7
 interrupts((1<<3)|(1<<7)); REG(CLINT)=1; for(unsigned i=0;i<20000 && count<1;i++) spin(1); CHECK(count==1 && last_cause==0x80000003u,12); REG(CLINT+0x4000)=REG(CLINT+0xbff8)+1000; REG(CLINT+0x4004)=0; for(unsigned i=0;i<20000 && count<2;i++) spin(1); CHECK(count==2 && last_cause==0x80000007u,13); done();
#elif TEST == 8
 if (REG(SOC_SYSCTL_BASE + 0x18) & 0x2000u) {   /* BUS_ERR_EN build: precise access faults (HSR-CPU-05) */
   expect_cause=5; expect_pc=(uint32_t)stubload_insn; resume_pc=(uint32_t)stubload_resume;
   stubload_fn((volatile uint32_t *)0x30000000u); CHECK(count==1,130);
   CHECK((BERR_STAT&0x37)==0x31,131); CHECK(BERR_ADDR==0x30000000u,132); BERR_STAT=9;
   expect_cause=7; expect_pc=(uint32_t)misstore_insn; resume_pc=(uint32_t)misstore_resume;
   misstore_fn((volatile uint32_t *)0x30000003u); CHECK(count==2,133); BERR_STAT=9;
   expect_cause=1; expect_pc=0x30000010u; resume_pc=(uint32_t)badjump_resume;
   badjump_fn((volatile uint32_t *)0x30000010u);          /* fetch from an unmapped address */
   CHECK(count==3,134); BERR_STAT=9; done();
 }
 volatile uint32_t v=REG(0x30000000u); (void)v; spin(100);
 CHECK((BERR_STAT&0x37)==0x31,30); CHECK(BERR_ADDR==0x30000000u,31);
 BERR_STAT=9; CHECK((BERR_STAT&9)==0,32);
 REG(0x30000004u)=0x1234; spin(100);
 CHECK((BERR_STAT&0x37)==0x33,33); CHECK(BERR_ADDR==0x30000004u,34);
 BERR_STAT=9; CHECK((BERR_STAT&9)==0,35);
 plic_enable_src(8); BERR_IE=1; interrupts(1<<11);
 v=REG(0x30000008u); (void)v;
 for(unsigned i=0;i<20000 && !count;i++) spin(1);
 CHECK(count && irq_id==8,36); CHECK((BERR_STAT&0x37)==0x31 && BERR_ADDR==0x30000008u,37);
 BERR_STAT=9; CHECK((BERR_STAT&9)==0,38); done();
#elif TEST == 9
 plic_enable_src(4); GPIO->ITYPE=0; GPIO->IPOL=1; GPIO->IE=1; GPIO->DOUT_SET=0x100; spin(1000); unsigned id=REG(PLIC+0x200004); CHECK(id==4,15); REG(PLIC+0x200004)=id; spin(500); CHECK((GPIO->IS&1)!=0,16); CHECK(REG(PLIC+0x200004)==4,17); done();
#elif TEST == 10
 SPI->CLKDIV=15; SPI->CS=1; SPI->CTRL=3; SPI->TXDATA=0xa6;
 for(unsigned i=0;i<20000 && !(SPI->STATUS&8);i++) spin(1);
 CHECK(SPI->STATUS&8,40); CHECK((SPI->RXDATA&255)==0x3c,41); done();
#elif TEST == 11
 I2C->CLKDIV=61; I2C->CTRL=1;
 I2C->CMD=0x1a0; I2C->CMD=0x10; I2C->CMD=0x25a;
 for(unsigned i=0;i<50000 && !(I2C->INT_STAT&0x10);i++) spin(1);
 CHECK((I2C->INT_STAT&0x14)==0x10,50); I2C->INT_STAT=0x10;
 I2C->CMD=0x1a0; I2C->CMD=0x10; I2C->CMD=0x1a1; I2C->CMD=0xe00;
 for(unsigned i=0;i<50000 && !(I2C->INT_STAT&0x10);i++) spin(1);
 CHECK((I2C->INT_STAT&0x14)==0x10,51); CHECK((I2C->RXDATA&255)==0x5a,52); I2C->INT_STAT=0x10;
 I2C->CMD=0x146;
 for(unsigned i=0;i<50000 && !(I2C->INT_STAT&4);i++) spin(1);
 CHECK(I2C->INT_STAT&4,53); done();
#elif TEST == 12
 plic_enable_src(7); CAN->BTR=0x001c0001; CAN->CTRL=4; CAN->TX_ID=0x123u<<18; CAN->TX_CTRL=4; CAN->TX_D0=0x78563412; CAN->INT_EN=1; interrupts(1<<11); CAN->CMD=1;
 for(unsigned i=0;i<50000 && !count;i++) spin(1);
 CHECK(count && irq_id==7,60); CHECK(CAN->STATUS&0x80,61); CHECK(CAN->RX_ID==(0x123u<<18),62); CHECK((CAN->RX_CTRL&15)==4 && CAN->RX_D0==0x78563412,63); done();
#elif TEST == 14
 plic_enable_src(5); interrupts(1<<11);
 REG(0x10007010u)=1; CHECK(REG(0x10007010u)==1,80);
 TIMER->CH_LOAD0=3000; TIMER->CH_CTRL0=11;
 __asm__ volatile("wfi" ::: "memory");
 CHECK(count==1 && irq_id==5,81); TIMER->CH_CTRL0=0; done();
#elif TEST == 13
 CHECK(SYSCTL_IPID==0x53590101u,70); CHECK(RST_CAUSE&1,71); RST_CAUSE=1; CHECK(!(RST_CAUSE&1),72); done();
#elif TEST == 16
 /* Safety configuration: scrubber (HSR-MEM-05), pins and flags (HSR-SYS-04/05), NMI reaction
  * (HSR-CPU-06), one-shot lock (HSR-SYS-03), reset reaction. Adapts to the build through
  * SAFETY_STAT [9] lockstep [10] ECC [11] NMI [12] scrubber; pins are probed. The testbench
  * loops GPIO[30] to ext_safety_req_i and GPIO[31] to test_mode_i. */
 #define SC(o) REG(SOC_SYSCTL_BASE + (o))
 static volatile uint32_t probe;
 uint32_t st = SC(0x18); unsigned pins, want_nmi = 0;
 if (MARK == 0x5afe0002u) {                           /* second boot, after the safety reset */
   CHECK(RST_CAUSE & 8u, 120); CHECK(!(SC(0x14) & 0x80000000u), 121); CHECK(SC(0x18) & 0xffu, 122);
   SC(0x18) = 0xff0700ffu; RST_CAUSE = 8u; CHECK(!(SC(0x18) & 0xff0700ffu), 123); done();
 }
 SC(0x14) = 0u; SC(0x30) = 0u; CHECK(SC(0x30) == 0u, 100);        /* no reset reaction while testing */
 if (st & 0x1000u) {                                  /* scrubber finds and repairs a stored error */
   SC(0x2c) = 1u; probe = 0x0badcafeu; SC(0x2c) = 0u;
   SC(0x28) = 0u; SC(0x50) = 1u;
   for (unsigned i = 0; i < 200000u && SC(0x28) == 0u; i++) spin(1);
   SC(0x50) = 0u;
   CHECK(SC(0x28) == 1u, 101); CHECK(SC(0x24) == ((uint32_t)&probe - 0x20000000u), 102);
   SC(0x28) = 0u; SC(0x20) = 3u; CHECK(probe == 0x0badcafeu, 103); CHECK(SC(0x28) == 0u, 104);
 }
 GPIO->OE = 0xC0000000u; GPIO->DOUT = 0x40000000u; spin(8);       /* external safety request pin */
 pins = (SC(0x18) >> 18) & 1u;
 if (pins) {
   CHECK(SC(0x18) & 0x80u, 105);
   GPIO->DOUT = 0x80000000u; spin(8); CHECK(SC(0x18) & 0x20000u, 106);    /* test mode pin */
   if (st & 0x200u) CHECK(!(SC(0x18) & 0x100u), 107);                     /* lockstep comparison masked */
   GPIO->DOUT = 0u; spin(8); SC(0x18) = 0x00060080u; CHECK(!(SC(0x18) & 0x00060080u), 108);
   if (st & 0x200u) { spin(16); CHECK(SC(0x18) & 0x100u, 109); }
 }
 GPIO->DOUT = 0u;
 if (st & 0x800u) {                                   /* NMI reaction, taken with mstatus.MIE = 0 */
   uint32_t old = csr_read(mtvec); csr_write(mtvec, (uint32_t)nmi_handler);
   if (pins) { SC(0x3c) = 0x80u; GPIO->DOUT = 0x40000000u; spin(8); GPIO->DOUT = 0u; spin(8); want_nmi++; }
   if ((st & 0x400u) && !(st & 0x2000u)) { SC(0x3c) = 2u; SC(0x2c) = 2u; probe = 1u; SC(0x2c) = 0u; (void)probe; spin(8); probe = 2u; want_nmi++; }
   else if (st & 0x200u) { SC(0x3c) = 1u; SC(0x1c) = 1u; spin(8); SC(0x1c) = 2u; want_nmi++; }
   csr_write(mtvec, old); SC(0x3c) = 0u;
   CHECK(nmi_seen == want_nmi, 110); CHECK(want_nmi == 0 || nmi_cause == 0x80000010u, 111);
   SC(0x18) = 0x000700ffu; SC(0x20) = 3u;
 }
 if (pins) {                                          /* SAFETY_IE: flag -> PLIC source 10 */
   count = 0; plic_enable_src(10); interrupts(1 << 11); SC(0x38) = 0x80u;
   GPIO->DOUT = 0x40000000u; for (unsigned i = 0; i < 2000u && !count; i++) spin(1); GPIO->DOUT = 0u;
   CHECK(count >= 1u && irq_id == 10u, 117); SC(0x38) = 0u; csr_clear(mstatus, 8u);
   SC(0x18) = 0x000700ffu;
 }
 SC(0x34) = 0x03a4u; CHECK(SC(0x34) == 0x03a4u, 118); SC(0x34) = 0u;
 SC(0x30) = 0xffffu; CHECK(SC(0x30) == 0xffffu, 124);   /* 16 event bits */
 SC(0x14) = 0x80000001u;                              /* one-shot lock */
 SC(0x14) = 0u; SC(0x30) = 0u; SC(0x3c) = 0xffffu; SC(0x2c) = 3u; SC(0x50) = 1u; SC(0x34) = 0xffffu; SC(0x38) = 0xffffu;
 CHECK(SC(0x34) == 0u && SC(0x38) == 0u, 119);
 CHECK(SC(0x14) == 0x80000001u, 112); CHECK(SC(0x30) == 0xffffu, 113); CHECK(SC(0x3c) == 0u, 114);
 CHECK((SC(0x2c) & 3u) == 0u, 115); CHECK((SC(0x50) & 1u) == 0u, 116);
 if (pins) { MARK = 0x5afe0002u; GPIO->DOUT = 0x40000000u; for (;;) {} }      /* locked config resets */
 if (st & 0x200u) { MARK = 0x5afe0002u; SC(0x1c) = 1u; for (;;) {} }
 done();
#elif TEST == 15
 /* Safety: memory ECC (inject / correct / detect) and lockstep self-test + safety reset.
  * Adapts to the build: SAFETY_STAT[9] = lockstep present, [10] = ECC present. */
 #define SC(o) REG(SOC_SYSCTL_BASE + (o))
 volatile uint32_t *w = (volatile uint32_t *)0x20001000u; volatile uint8_t *b = (volatile uint8_t *)0x20001000u;
 uint32_t st = SC(0x18);
 if (MARK == 0x5afe0001u) {                       /* second boot, after the safety reset */
   CHECK(RST_CAUSE & 8u, 90); CHECK(SC(0x18) & 1u, 91);
   SC(0x18) = 3u; RST_CAUSE = 8u; CHECK(!(SC(0x18) & 3u), 92); CHECK(!(RST_CAUSE & 8u), 93); done();
 }
 SC(0x14) = 0u;                                   /* major errors: flag only, no reset */
 CHECK(!(SC(0x14) & 1u), 79);
 if (st & 0x400u) {
   SC(0x2c) = 1u; *w = 0x12345678u; SC(0x2c) = 0u;            /* store with one flipped bit */
   CHECK(*w == 0x12345678u, 80); CHECK((SC(0x20) & 7u) == 5u, 81); CHECK(SC(0x24) == 0x1000u, 82); CHECK(SC(0x28) == 1u, 83);
   b[1] = 0xabu;                                              /* read-modify-write repairs the word */
   CHECK(SC(0x28) == 2u, 84); CHECK(*w == 0x1234ab78u, 85); CHECK(SC(0x28) == 2u, 86);
   SC(0x20) = 3u; SC(0x28) = 0u; CHECK(!(SC(0x20) & 3u), 87); CHECK(!(SC(0x18) & 2u), 88);
   SC(0x2c) = 2u; *w = 0xcafef00du; SC(0x2c) = 0u;            /* two flipped bits: uncorrectable */
   expect_cause=5; expect_pc=(uint32_t)stubload_insn; resume_pc=(uint32_t)stubload_resume;
   stubload_fn(w);                                            /* read it: traps only in a BUS_ERR_EN build */
   CHECK(count == ((st & 0x2000u) ? 1u : 0u), 73);
   CHECK(SC(0x20) & 2u, 89); CHECK(SC(0x18) & 2u, 74);
   *w = 0u; CHECK(*w == 0u, 75); SC(0x20) = 3u; SC(0x18) = 2u; CHECK(!(SC(0x18) & 2u), 76);
 }
 if (st & 0x200u) {
   CHECK(SC(0x18) & 0x100u, 94);                              /* comparison is running */
   SC(0x1c) = 1u; CHECK(SC(0x18) & 1u, 95);                   /* self-test raises the flag */
   SC(0x1c) = 2u; SC(0x18) = 1u; CHECK(!(SC(0x18) & 1u), 96); /* clear checker, then the flag */
   MARK = 0x5afe0001u; SC(0x14) = 1u; SC(0x1c) = 1u;          /* now with reset enabled */
   for (;;) {}
 }
 done();
#elif TEST == 17
 /* Safety watchdog in the SoC (apb_wdt SAFETY=1, SAFETY_WDT=1 [+ SAFETY_WDT_ASYNC=1]): a window
  * violation fails the watchdog, resets the system, and the cause stays readable in SYSCTL
  * WDT_CAUSE (0x058) until FAILCLR. Build without SAFETY_WDT: WDT_CAUSE reads 0 and the test ends. */
 #define SC(o) REG(SOC_SYSCTL_BASE + (o))
 #define W(o)  REG(0x10005000u + (o))
 if (!(W(0x24) & 1u)) { CHECK(SC(0x58) == 0u, 130); done(); }     /* SFT_STAT.SAFETY = 0 */
 if (MARK == 0x5afe0017u) {                                       /* second boot, after the failure reset */
   CHECK(RST_CAUSE & 2u, 131);                                    /* watchdog reset cause */
   CHECK(SC(0x58) == 0x02u, 132);                                 /* {cnterr,clkstop,seq,window,timeout} = window */
   CHECK(W(0x24) & 0x20u, 133);                                   /* SFT_STAT.FAIL */
   CHECK(SC(0x18) & 0x10u, 134);                                  /* safety flag [4] (watchdog) */
   SC(0x14) = 0u; SC(0x30) = 0u;
   W(0x28) = 1u;                                                  /* FAILCLR re-arms */
   for (unsigned i = 0; i < 200u; i++) spin(1);
   CHECK(SC(0x58) == 0u, 135); CHECK(!(W(0x24) & 0x20u), 136);
   SC(0x18) = 0x10u; RST_CAUSE = 2u; CHECK(!(SC(0x18) & 0x10u), 137);
   done();
 }
 MARK = 0x5afe0017u;
 W(0x00) = 50000u; W(0x18) = 20000u; W(0x08) = 5u;                /* LOAD, WINDOW, CTRL: EN | RSTEN */
 for (unsigned i = 0; i < 50u; i++) spin(1);
 W(0x0C) = 0xa5a5a5a5u; W(0x0C) = 0x5a5a5a5au;                                           /* fed too early: counter still above WINDOW */
 for (;;) {}
#endif
}
