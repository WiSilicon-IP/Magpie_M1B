/* Boot ROM stub for the LINE_CRC test (safety configuration: reset vector in ROM).
 * Sets the XIP read format (EBh x4 + continuous read), then CLK, then CTRL = XIP_EN | CRC_EN,
 * and jumps to the CRC-protected image at 0x3000_0000. HSR: HSR-XIP-03 / HSR-XIP-05 (boot from ROM).
 * A production boot ROM also verifies the image (secure boot, R13) before the jump. */
    .section .init
    .global _start
_start:
    li   t0, 0x10008000          /* xip_qspi registers, APB slot 8 */
    li   t1, 0xA528E8EB          /* XCFG */
    sw   t1, 12(t0)
    li   t1, 0x00003201          /* CLK: CSH 3, RXDLY 2, DIV 1 */
    sw   t1, 8(t0)
    li   t1, 0x00000005          /* CTRL: XIP_EN | CRC_EN */
    sw   t1, 0(t0)
    lw   t1, 4(t0)               /* STATUS: wait until applied (PEND = bit 5 clear) */
1:  andi t2, t1, 0x20
    beqz t2, 2f
    lw   t1, 4(t0)
    j    1b
2:  li   t0, 0x30000000
    jr   t0
