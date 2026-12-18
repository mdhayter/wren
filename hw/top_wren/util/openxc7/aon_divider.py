#!/usr/bin/env python3
# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Make the aon clock without CLKOUT4_CASCADE, in a build copy of clkgen_xil7series.sv (openXC7).

clkgen makes the 250 kHz aon clock as CLKOUT4 (1200 MHz / 40) cascaded through CLKOUT6's divider
(/ 120). prjxray-db has no CLKOUT4_CASCADE feature, so nextpnr's bitstream runs CLKOUT4 at 30 MHz:
everything on the aon clock (PWM, aon timer, clkmgr's frequency measurements) 120 times too fast.
This turns the cascade off and makes aon from the 48 MHz clock (already on a BUFG) divided by 192
in fabric (a counter toggling every 96 cycles), into the same aon BUFG; CLKOUT4 is left unused.
An earlier version clocked a counter from CLKOUT4 through a new BUFG (nextpnr's placer could not
fit it: "Failed to expand region ... of 11 BUFGCTRLs") and then a BUFHCE (the chip did not boot).
The Vivado build does not see this change.

Usage: aon_divider.py <clkgen_xil7series.sv>, edited in place
"""
import sys

CASCADE = '.CLKOUT4_CASCADE      ("TRUE"),'
BUFG = """  BUFG clk_aon_bufg (
    .I (clk_aon_unbuf),
    .O (clk_aon_buf)
  );
"""
DIVIDER = """  // openXC7 build copy: no CLKOUT4_CASCADE in prjxray-db, so the aon clock is the 48 MHz clock
  // divided by 192 in fabric (CLKOUT4 is then unused). No new clock buffer.
  // No reset: the flops start at 0 after configuration, and any start state divides correctly.
  logic [6:0] aon_div_q;
  logic clk_aon_div_q;
  always_ff @(posedge clk_48_buf) begin
    if (aon_div_q >= 7'd95) begin
      aon_div_q     <= '0;
      clk_aon_div_q <= ~clk_aon_div_q;
    end else begin
      aon_div_q <= aon_div_q + 7'd1;
    end
  end
  BUFG clk_aon_bufg (
    .I (clk_aon_div_q),
    .O (clk_aon_buf)
  );
"""


def main(path):
    text = open(path).read()
    for old, what in ((CASCADE, "CLKOUT4_CASCADE"), (BUFG, "the aon BUFG")):
        if text.count(old) != 1:
            sys.exit(f"{path}: {what} not found once; clkgen changed, update aon_divider.py")
    text = text.replace(CASCADE, '.CLKOUT4_CASCADE      ("FALSE"),').replace(BUFG, DIVIDER)
    open(path, "w").write(text)


if __name__ == "__main__":
    main(*sys.argv[1:])
