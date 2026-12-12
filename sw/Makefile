# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# Copyright (c) 2026 WiSilicon. All rights reserved.
# Magpie_M1B — see LICENSE for terms.
#
# Magpie M1B firmware build: BSP + HAL library + examples.
#   make                  build every example under sw/examples/
#   make SIM=1            simulation build (console baud matches the SoC TB)
#   make EXAMPLES="uart_hello gpio_irq"
#   make OUT=/path        output directory (default build/ or build-sim/)
# Products per example: <name>.elf .bin .hex (32-bit words for $readmemh) .lst

SW    := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))
ROOT  := $(abspath $(SW)/..)
CROSS ?= riscv64-unknown-elf-
CC    := $(CROSS)gcc
AR    := $(CROSS)ar
OBJCOPY := $(CROSS)objcopy
OBJDUMP := $(CROSS)objdump
SIZE  := $(CROSS)size
PYTHON ?= python3

SIM ?= 0
OUT ?= $(SW)/$(if $(filter 1,$(SIM)),build-sim,build)

# RVC=0 drops the C extension. Only for bisecting core issues: core v1.0 had a
# fetch bug with compressed code from AXI ROM (ERRATA-0003, fixed in v1.1).
RVC     ?= 1
ARCH    ?= -march=rv32im$(if $(filter 1,$(RVC)),c)_zicsr_zba_zbb_zbs_zicond -mabi=ilp32
IPS     := uart gpio timer wdt spi i2c can
INC     := -I$(SW)/bsp/include -I$(SW)/hal/include $(foreach i,$(IPS),-I$(ROOT)/ip/periph/apb_$(i)/sw)
# MEM_ECC=1: SoC built with SEC-DED memories. crt0 clears the SRAM with full
# words at boot (-DBSP_MEM_ECC) and each example also gets <name>.ecc.hex, the
# 39-bit ROM image with check bits (sw/tools/rom_ecc.py). MEM_ECC=0 builds are
# unchanged.
MEM_ECC ?= 0
DEFS    := $(if $(filter 1,$(SIM)),-DBSP_SIM=1 -DBSP_CONSOLE_BAUD=1562500u) $(if $(filter 1,$(MEM_ECC)),-DBSP_MEM_ECC=1)
CFLAGS  := $(ARCH) -Os -g -std=gnu11 -ffreestanding -fno-builtin -fno-tree-loop-distribute-patterns \
           -ffunction-sections -fdata-sections -msmall-data-limit=8 -Wall -Wextra -Werror $(INC) $(DEFS) $(EXTRA_CFLAGS)
LDFLAGS := $(ARCH) -nostdlib -nostartfiles -Wl,-T,$(SW)/bsp/magpie_rom.ld -Wl,--gc-sections

# HAL="uart gpio" limits the library to hal/src/hal_<name>.c (+ plic_clint,
# sysctl, which the BSP needs); default = every driver.
HAL     ?=
LIB_SRC := $(wildcard $(SW)/bsp/*.c) \
           $(if $(strip $(HAL)),$(wildcard $(foreach h,plic_clint sysctl uart $(HAL),$(SW)/hal/src/hal_$(h).c)),$(wildcard $(SW)/hal/src/*.c))
LIB_OBJ := $(patsubst $(SW)/%.c,$(OUT)/obj/%.o,$(LIB_SRC)) $(OUT)/obj/bsp/crt0.o
LIB     := $(OUT)/libmagpie.a

EXAMPLES ?= $(notdir $(patsubst %/,%,$(dir $(wildcard $(SW)/examples/*/main.c))))

.PHONY: all lib clean list
all: $(foreach e,$(EXAMPLES),$(OUT)/$(e)/$(e).hex)
lib: $(LIB) $(OUT)/obj/bsp/crt0.o
list:
	@echo $(EXAMPLES)

$(OUT)/obj/%.o: $(SW)/%.c $(wildcard $(SW)/bsp/include/*.h $(SW)/hal/include/*.h)
	@mkdir -p $(dir $@)
	$(CC) $(CFLAGS) -c $< -o $@
$(OUT)/obj/bsp/crt0.o: $(SW)/bsp/crt0.S
	@mkdir -p $(dir $@)
	$(CC) $(CFLAGS) -c $< -o $@
$(LIB): $(filter-out %/crt0.o,$(LIB_OBJ))
	@rm -f $@
	$(AR) rcs $@ $^

define EXAMPLE_RULE
$(OUT)/$(1)/$(1).elf: $(wildcard $(SW)/examples/$(1)/*.c) $(OUT)/obj/bsp/crt0.o $(LIB) $(SW)/bsp/magpie_rom.ld
	@mkdir -p $$(dir $$@)
	$(CC) $(CFLAGS) $(LDFLAGS) -Wl,-Map,$$(@:.elf=.map) -o $$@ $(OUT)/obj/bsp/crt0.o $(wildcard $(SW)/examples/$(1)/*.c) $(LIB) -lgcc
	$(OBJDUMP) -d -S $$@ > $$(@:.elf=.lst)
	$(SIZE) $$@
endef
$(foreach e,$(EXAMPLES),$(eval $(call EXAMPLE_RULE,$(e))))

$(OUT)/%.hex: $(OUT)/%.elf
	$(OBJCOPY) -O binary $< $(@:.hex=.bin)
	$(PYTHON) $(SW)/tools/bin2hex.py $(@:.hex=.bin) $@
	$(if $(filter 1,$(MEM_ECC)),$(PYTHON) $(SW)/tools/rom_ecc.py --fill-words $(@:.hex=.bin) $(@:.hex=.ecc.hex))

clean:
	rm -rf $(SW)/build $(SW)/build-sim
