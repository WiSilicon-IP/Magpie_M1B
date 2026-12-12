/* SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
 * Copyright (c) 2026 WiSilicon. All rights reserved.
 * Magpie_M1B — see LICENSE for terms. */
OUTPUT_ARCH("riscv")
ENTRY(_start)
MEMORY
{
  rom (rx) : ORIGIN = 0x80000000, LENGTH = 16K
}
SECTIONS
{
  . = ORIGIN(rom);
  .text : { *(.init) *(.text*) } > rom
  .rodata : { *(.rodata*) } > rom
  .data : { *(.data*) } > rom
  .bss : { *(.bss*) *(COMMON) } > rom
}
