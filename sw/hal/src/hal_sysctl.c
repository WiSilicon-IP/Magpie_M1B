// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
#include "hal_sysctl.h"

bool sysctl_buserr_get(sysctl_buserr_t *e)
{
    uint32_t s = SYSCTL->BERR_STAT;
    e->valid    = (s & SOC_SYSCTL_BERR_STAT_VALID_MASK) != 0;
    e->write    = (s & SOC_SYSCTL_BERR_STAT_WRITE_MASK) != 0;
    e->fetch    = (s & SOC_SYSCTL_BERR_STAT_FETCH_MASK) != 0;
    e->overflow = (s & SOC_SYSCTL_BERR_STAT_OVF_MASK) != 0;
    e->resp     = (uint8_t)((s & SOC_SYSCTL_BERR_STAT_RESP_MASK) >> SOC_SYSCTL_BERR_STAT_RESP_SHIFT);
    e->addr     = SYSCTL->BERR_ADDR;
    return e->valid;
}
