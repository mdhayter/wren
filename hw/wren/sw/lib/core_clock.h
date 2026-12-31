// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

#ifndef OPENTITAN_HW_WREN_SW_LIB_CORE_CLOCK_H_
#define OPENTITAN_HW_WREN_SW_LIB_CORE_CLOCK_H_

/**
 * @file
 * @brief The core's clock as measured, and the time, both from `rv_timer`.
 */

#include <stdint.h>

/**
 * Starts `rv_timer` from 0.
 */
void core_clock_init(void);

/**
 * The time since `core_clock_init()`.
 *
 * @return Whole seconds.
 */
uint32_t core_clock_uptime_seconds(void);

/**
 * Measures the core's clock for 0.1 s against `rv_timer`, whose clock is a
 * different one, and checks that it is within 1% of what the software is built
 * for.
 *
 * @return The clock in kHz.
 */
uint32_t core_clock_measure_khz(void);

#endif  // OPENTITAN_HW_WREN_SW_LIB_CORE_CLOCK_H_
