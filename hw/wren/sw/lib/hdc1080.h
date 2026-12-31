// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

#ifndef OPENTITAN_HW_WREN_SW_LIB_HDC1080_H_
#define OPENTITAN_HW_WREN_SW_LIB_HDC1080_H_

/**
 * @file
 * @brief The temperature from a PmodHYGRO (HDC1080), if there is one.
 *
 * For programs that also have to run without the Pmod: whatever the bus does,
 * a read ends.
 */

#include <stdbool.h>
#include <stdint.h>

/**
 * Sets up the I2C block and the pads of the Pmod.
 */
void hdc1080_init(void);

/**
 * Measures the temperature, which takes about 25 ms.
 *
 * @param[out] tenths_c The temperature in tenths of a degree Celsius. Not
 * changed without a sensor.
 * @return Whether an HDC1080 answered.
 */
bool hdc1080_read_temperature(int32_t *tenths_c);

#endif  // OPENTITAN_HW_WREN_SW_LIB_HDC1080_H_
