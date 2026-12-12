# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# Copyright (c) 2026 WiSilicon. All rights reserved.
# Magpie_M1B — see LICENSE for terms.
/*
 * magpie_rom.ld -- Magpie M1B SoC v1, execute-in-place from ROM.
 *   ROM  0x0000_0000 16 KB : .text, and the load image of .data (which includes .rodata)
 *   SRAM 0x2000_0000 128 KB: .data (with .rodata) .bss heap stack, top 256 B = mailbox
 * .rodata lives in SRAM: crt0 copies it with .data at every boot. With the v1.4 memory fast
 * path the CPU fetches from ROM while loads read SRAM, so constant tables no longer compete
 * with instruction fetch for the ROM port (CoreMark -O3: see docs). Costs ROM size = SRAM size
 * for the constants and one copy loop at boot.
 * Stack grows down from just below the mailbox; __heap_start.._heap_end is
 * whatever lies between .bss and the reserved stack (BSP_STACK_SIZE).
 */
OUTPUT_ARCH(riscv)
ENTRY(_start)

BSP_STACK_SIZE = DEFINED(BSP_STACK_SIZE) ? BSP_STACK_SIZE : 4K;

MEMORY
{
    ROM  (rx)  : ORIGIN = 0x00000000, LENGTH = 16K
    RAM  (rwx) : ORIGIN = 0x20000000, LENGTH = 128K - 256
    MBOX (rw)  : ORIGIN = 0x2001FF00, LENGTH = 256
}

SECTIONS
{
    .text : {
        KEEP(*(.text.start))
        *(.text.trap)
        *(.text .text.*)
        . = ALIGN(4);
    } > ROM

    .data : {
        . = ALIGN(4);
        __data_start = .;
        *(.rodata .rodata.*)
        *(.data .data.*)
        __global_pointer$ = . + 0x800;
        *(.srodata .srodata.*)
        *(.sdata .sdata.*)
        . = ALIGN(4);
        __data_end = .;
    } > RAM AT > ROM
    __data_load = LOADADDR(.data);

    .bss (NOLOAD) : {
        . = ALIGN(4);
        __bss_start = .;
        *(.sbss .sbss.*)
        *(.bss .bss.*)
        *(COMMON)
        . = ALIGN(4);
        __bss_end = .;
    } > RAM

    .noinit (NOLOAD) : { *(.noinit .noinit.*) } > MBOX

    __heap_start = ALIGN(__bss_end, 8);
    __stack_top  = ORIGIN(RAM) + LENGTH(RAM);
    __sram_start = ORIGIN(RAM);                     /* MEM_ECC boot clear range */
    __mbox_start = ORIGIN(MBOX);
    ASSERT((LENGTH(RAM) % 32) == 0, "boot clear loop needs a 32-byte multiple")
    __heap_end   = __stack_top - BSP_STACK_SIZE;
    ASSERT(__heap_end >= __heap_start, "SRAM overflow: .data+.bss+stack > 128 KB")

    /DISCARD/ : { *(.comment) *(.riscv.attributes) *(.note*) *(.eh_frame*) }
}
