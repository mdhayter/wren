// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// openXC7 only: techmap rules build.sh applies to chosen global
// clock buffers with a single load after elaboration, before synth_xilinx, turning them into logic.
// This keeps the design within the device's 32 global buffers once bufr_to_bufg.v has made the two
// BUFRs BUFGs. The Vivado netlist does not see this file.

(* techmap_celltype = "BUFG" *)
module _openxc7_bufg_to_wire (
  input  I,
  output O
);
  assign O = I;
endmodule

(* techmap_celltype = "BUFGCE" *)
module _openxc7_bufgce_to_and #(
  parameter CE_TYPE = "SYNC",
  parameter [0:0] IS_CE_INVERTED = 1'b0,
  parameter [0:0] IS_I_INVERTED = 1'b0,
  parameter SIM_DEVICE = "ULTRASCALE",
  parameter STARTUP_SYNC = "FALSE"
) (
  input  I,
  input  CE,
  output O
);
  assign O = (I ^ IS_I_INVERTED) & (CE ^ IS_CE_INVERTED);
endmodule

(* techmap_celltype = "BUFGMUX" *)
module _openxc7_bufgmux_to_mux #(
  parameter CLK_SEL_TYPE = "SYNC"
) (
  input  I0,
  input  I1,
  input  S,
  output O
);
  assign O = S ? I1 : I0;
endmodule
