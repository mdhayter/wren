// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// openXC7 only: every BUFR becomes a BUFG. nextpnr-xilinx's chipdb
// has no route from fabric into a BUFR input, and spi_device's SCK buffers are fed by its polarity
// LUT. A separate pass from clock_fixes.v, whose BUFG rule would undo this. The Vivado netlist does
// not see this file.

(* techmap_celltype = "BUFR" *)
module _openxc7_bufr_to_bufg #(
  parameter BUFR_DIVIDE = "BYPASS",
  parameter SIM_DEVICE  = "7SERIES"
) (
  input  I,
  input  CE,
  input  CLR,
  output O
);
  BUFG _TECHMAP_REPLACE_ (.I(I), .O(O));
endmodule
