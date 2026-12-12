/* SoC v2.0 XIP: code and constants in the flash window, data in SRAM. */
MEMORY { FLASH (rx) : ORIGIN = 0x30000000, LENGTH = 16M   RAM (rw) : ORIGIN = 0x20000000, LENGTH = 128K }
SECTIONS {
    .text : { *(.init) *(.text*) } > FLASH
    .rodata : ALIGN(4) { *(.rodata*) *(.srodata*) . = ALIGN(4); } > FLASH
    __data_lma = LOADADDR(.data);
    .data : ALIGN(4) { __data_start = .; *(.data*) *(.sdata*) . = ALIGN(4); __data_end = .; } > RAM AT> FLASH
    .bss : ALIGN(4) { __bss_start = .; *(.bss*) *(.sbss*) *(COMMON) . = ALIGN(4); __bss_end = .; } > RAM
    end = .;
}
