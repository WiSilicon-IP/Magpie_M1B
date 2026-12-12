# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# Copyright (c) 2026 WiSilicon. All rights reserved.
# Magpie_M1B — see LICENSE for terms.
# Shared tool environment for Magpie_M1B (csh login shell). Usage: source flow/lib/env.csh
# csh cannot locate a sourced file reliably: source it from the package root (or set MAGPIE_ROOT first).
if (! $?MAGPIE_ROOT) setenv MAGPIE_ROOT `pwd`
setenv VCS_ARCH_OVERRIDE linux
setenv CDS_SKIP_OS_CHECK_ON_STARTUP 1
setenv RISCV /opt/riscv
setenv PATH ${RISCV}/bin:${PATH}
setenv PYTHON /usr/bin/python3.12
setenv SNPSLMD_QUEUE true
setenv SNPS_MAX_WAITTIME 7200
setenv SNPS_MAX_QUEUETIME 7200
