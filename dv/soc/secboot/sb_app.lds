/* sb_app: entry first at 0x3000_0200 (after the 512-byte secure-boot header) */
ENTRY(_start)
SECTIONS {
    .text 0x30000200 : { KEEP(*(.text.entry)) *(.text*) *(.rodata*) *(.srodata*) }
    .bss 0x20010000 (NOLOAD) : { *(.bss*) *(.sbss*) *(COMMON) }
}
