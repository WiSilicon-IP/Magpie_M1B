# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# Copyright (c) 2026 WiSilicon. All rights reserved.
# Magpie_M1B — see LICENSE for terms.
ROOT := $(abspath $(dir $(lastword $(MAKEFILE_LIST)))/../../../..)
export MAGPIE_HOME := $(if $(MAGPIE_HOME),$(MAGPIE_HOME),$(ROOT))
export TEST_SOURCE
export SOC_MEM ?= beh
export SIM ?= vcs
.PHONY: all clean wave
all:
	@$(or $(PYTHON),python3) "$(MAGPIE_HOME)/sw/examples/baremetal/common/run.py" "$(CURDIR)"
wave:
	@WAVE=1 $(or $(PYTHON),python3) "$(MAGPIE_HOME)/sw/examples/baremetal/common/run.py" "$(CURDIR)"
clean:
	@rm -rf build
