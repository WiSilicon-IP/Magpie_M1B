# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# Copyright (c) 2026 WiSilicon. All rights reserved.
# Magpie_M1B — see LICENSE for terms.
# SoC v1 directed tests, built on the sw/ BSP (crt0, linker script, trap
# dispatch, sim mailbox) and HAL library. One image per TEST=n.
ROOT := $(abspath ../..)
OUT ?= $(ROOT)/build/sim/soc_fw
CROSS := riscv64-unknown-elf-
PYTHON ?= python3
NAMES := boot_sram uart_tx uart_loop gpio timer wdt clint bus_errors plic_level spi i2c can sysctl wfi_clock safety safety_cfg wdt_safety
SW := $(ROOT)/sw
SWOUT := $(OUT)/sw
# MEM_ECC=1: crt0 clears the SRAM at boot (ECC SoC); also writes <test>.ecc.hex
MEM_ECC ?= 0
ARCH := -march=rv32imc_zicsr_zba_zbb_zbs_zicond -mabi=ilp32
CFLAGS := $(ARCH) -Os -g -ffreestanding -fno-builtin -ffunction-sections -fdata-sections -msmall-data-limit=8 \
          -Wall -Wextra -DBSP_SIM=1 -DBSP_CONSOLE_BAUD=1562500u -I. -I$(SW)/bsp/include -I$(SW)/hal/include \
          $(addprefix -I$(ROOT)/ip/periph/apb_,$(addsuffix /sw,uart gpio timer wdt spi i2c can))
LDFLAGS := $(ARCH) -nostdlib -nostartfiles -Wl,-T,$(SW)/bsp/magpie_rom.ld -Wl,--gc-sections
.PHONY: all swlib
all: $(addprefix $(OUT)/,$(addsuffix .hex,$(NAMES)))
$(OUT):
	mkdir -p $@
# BSP + HAL library (sim console baud), built once into $(OUT)/sw
$(SWOUT)/libmagpie.a: swlib
swlib: | $(OUT)
	$(MAKE) -C $(SW) lib SIM=1 MEM_ECC=$(MEM_ECC) OUT=$(SWOUT)
define RULE
$(OUT)/$(1).elf: test.c soc_test.h test_helpers.S $(SWOUT)/libmagpie.a | $(OUT)
	$(CROSS)gcc $(CFLAGS) $(LDFLAGS) -DTEST=$(2) -o $$@ $(SWOUT)/obj/bsp/crt0.o test.c test_helpers.S $(SWOUT)/libmagpie.a -lgcc
$(OUT)/$(1).hex: $(OUT)/$(1).elf
	$(CROSS)objcopy -O binary $$< $(OUT)/$(1).bin
	$(PYTHON) $(SW)/tools/bin2hex.py $(OUT)/$(1).bin $$@
	$(if $(filter 1,$(MEM_ECC)),$(PYTHON) $(SW)/tools/rom_ecc.py --fill-words $(OUT)/$(1).bin $(OUT)/$(1).ecc.hex)
endef
$(eval $(call RULE,boot_sram,1))
$(eval $(call RULE,uart_tx,2))
$(eval $(call RULE,uart_loop,3))
$(eval $(call RULE,gpio,4))
$(eval $(call RULE,timer,5))
$(eval $(call RULE,wdt,6))
$(eval $(call RULE,clint,7))
$(eval $(call RULE,bus_errors,8))
$(eval $(call RULE,plic_level,9))

$(eval $(call RULE,spi,10))
$(eval $(call RULE,i2c,11))
$(eval $(call RULE,can,12))
$(eval $(call RULE,sysctl,13))
$(eval $(call RULE,wfi_clock,14))
$(eval $(call RULE,safety,15))
$(eval $(call RULE,safety_cfg,16))
$(eval $(call RULE,wdt_safety,17))
$(eval $(call RULE,wdt_safety,17))
$(eval $(call RULE,wdt_safety,17))
$(eval $(call RULE,wdt_safety,17))
$(eval $(call RULE,wdt_safety,17))
