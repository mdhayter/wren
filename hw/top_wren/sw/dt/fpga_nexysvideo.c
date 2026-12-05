// Copyright lowRISC contributors (OpenTitan project).
// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// Copied (and modified) from fpga_genesys2.c (itself from Pavona's
// hw/top_egret/sw/dt/fpga_cw310.c).

#include <stdint.h>

#include "hw/top/dt/api.h"  // Generated

// The clocks of Wren's Nexys Video build (`hw/top_wren/rtl/clkgen_xil7series.sv`
// and the chip template's board table: main at 1200 MHz / 48, as the Artix-7
// doesn't meet timing at the Genesys 2's 50 MHz): IO runs from the main clock.
// Keep these, `hw/top_wren/sw/arch/device_fpga_nexysvideo.c` and the board
// table in step.
static const uint32_t clock_freqs[kDtClockCount] = {
    [kDtClockMain] = 25 * 1000 * 1000,   [kDtClockIo] = 25 * 1000 * 1000,
    [kDtClockUsb] = 48 * 1000 * 1000,    [kDtClockAon] = 250 * 1000,
    [kDtClockIoDiv2] = 12500 * 1000,     [kDtClockIoDiv4] = 6250 * 1000,
};

uint32_t dt_clock_frequency(dt_clock_t clk) {
  if (clk < kDtClockCount) {
    return clock_freqs[clk];
  }
  return 0;
}
