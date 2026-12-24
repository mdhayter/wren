// Copyright lowRISC contributors (OpenTitan project).
// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// Copied (and modified) from hw/top_egret/sw/dt/fpga_cw310.c.

#include <stdint.h>

#include "hw/top/dt/api.h"  // Generated

// WREN_MAIN_HZ and WREN_IO_HZ: see `hw/wren/sw/arch/device_fpga.c`.
static const uint32_t clock_freqs[kDtClockCount] = {
    [kDtClockMain] = WREN_MAIN_HZ,     [kDtClockIo] = WREN_IO_HZ,
    [kDtClockUsb] = 48 * 1000 * 1000,  [kDtClockAon] = 250 * 1000,
    [kDtClockIoDiv2] = WREN_IO_HZ / 2, [kDtClockIoDiv4] = WREN_IO_HZ / 4,
};

uint32_t dt_clock_frequency(dt_clock_t clk) {
  if (clk < kDtClockCount) {
    return clock_freqs[clk];
  }
  return 0;
}
