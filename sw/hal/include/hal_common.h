// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
/* hal_common.h -- shared HAL conventions (status codes, helpers). */
#ifndef HAL_COMMON_H
#define HAL_COMMON_H

#include <stdint.h>
#include <stddef.h>
#include <stdbool.h>

/* Every HAL call that can fail returns int: >= 0 success (or a count),
 * negative = one of these codes. */
#define HAL_OK        0
#define HAL_EINVAL   (-1)   /* bad argument */
#define HAL_ETIMEOUT (-2)   /* polling loop expired */
#define HAL_EBUSY    (-3)   /* device busy / FIFO full */
#define HAL_ENACK    (-4)   /* I2C NACK */
#define HAL_EARB     (-5)   /* I2C/CAN arbitration lost */
#define HAL_EIO      (-6)   /* bus / line error (parity, framing, CAN error) */
#define HAL_EEMPTY   (-7)   /* nothing to read */

/* Polling loops in the HAL give up after this many register reads unless an
 * explicit timeout argument is given. 0 = wait forever. */
#ifndef HAL_POLL_LIMIT
#define HAL_POLL_LIMIT 1000000u
#endif

#define HAL_FIELD(val, mask, shift)  (((uint32_t)(val) << (shift)) & (mask))
#define HAL_GET(reg, mask, shift)    (((reg) & (mask)) >> (shift))

#endif /* HAL_COMMON_H */
