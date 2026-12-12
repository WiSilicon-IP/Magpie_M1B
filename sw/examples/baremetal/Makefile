# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# Copyright (c) 2026 WiSilicon. All rights reserved.
# Magpie_M1B — see LICENSE for terms.
.NOTPARALLEL:
.PHONY: all clean
all:
	@$(or $(PYTHON),python3) common/all.py
clean:
	@for f in */*/Makefile; do $(MAKE) --no-print-directory -s -C "$${f%/Makefile}" clean; done
