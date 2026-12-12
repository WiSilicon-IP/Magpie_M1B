/* SoC v2.0 XIP start-up: reset vector in the flash window (RESET_PC = 0x3000_0000).
 * Runs from the flash with the controller's reset format (READ 03h, 1-1-1, SCK = clk/10),
 * switches to 4READ EBh 1-4-4 + continuous read (A5h), SCK = clk/4, RXDLY = 2, then copies
 * .data to SRAM, clears .bss and calls main. The vendor model has QE = 1 already; a real
 * part needs QE set through direct mode by code running from ROM/SRAM first.
 * XCFG is written before CLK so READ 03h never runs at the fast clock. */
    .section .init
    .global _start
_start:
    li   sp, 0x2001ff00
    la   t0, trap_catch
    csrw mtvec, t0
    li   t0, 0x10008000          /* xip_qspi registers, APB slot 8 */
    li   t1, 0xA528E8EB          /* XCFG: EBh, x1/x4/x4, 4-byte addr, mode A5h, 8 dummy, CONT */
    sw   t1, 12(t0)
    li   t1, 0x00003201          /* CLK: CSH 3, RXDLY 2, DIV 1 */
    sw   t1, 8(t0)
    la   t0, __data_lma
    la   t1, __data_start
    la   t2, __data_end
1:  bgeu t1, t2, 2f
    lw   t3, 0(t0)
    sw   t3, 0(t1)
    addi t0, t0, 4
    addi t1, t1, 4
    j    1b
2:  la   t0, __bss_start
    la   t1, __bss_end
3:  bgeu t0, t1, 4f
    sw   zero, 0(t0)
    addi t0, t0, 4
    j    3b
4:  call main
    li   t0, 0x2001fff0
    li   t1, 0xc0ded00e
    sw   t1, 0(t0)
5:  j    5b
    .balign 4
trap_catch:
    li   t0, 0x2001fff0
    li   t1, 0xbad00000
    sw   t1, 0(t0)
6:  j    6b
