# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# Copyright (c) 2026 WiSilicon. All rights reserved.
# Magpie_M1B — see LICENSE for terms.
SHELL := /bin/bash
ROOT := $(abspath ../../..)
WORK ?= $(ROOT)/build/sim/m1-lockstep-01
export REGRESS_WORK := $(WORK)
.PHONY: all build clean
all: build
	cd $(ROOT) && python3.12 dv/scripts/run_lockstep.py "$(WORK)" --arch
build:
	cd $(ROOT) && bash dv/scripts/build_lockstep.sh "$(WORK)"
clean:
	rm -rf "$(WORK)"
