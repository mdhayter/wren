// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// Keeps driving slow output pins while the chip is in reset: each pin stays at
// the last level that the chip drove for at least StableCycles clock cycles.
// Until the chip first drives a pin after the bitstream is loaded, the pin
// isn't driven. There is no reset, so clk_i must run during the chip's resets.
//
// For FPGAs only: it has no reset and relies on the flops' initial values, which
// an ASIC doesn't have. There the pins could be driven at random after power-up.

module pin_keeper #(
  parameter int unsigned Width        = 1,
  parameter int unsigned StableCycles = 4
) (
  input  logic             clk_i,
  // What the chip drives, from any clock
  input  logic [Width-1:0] out_i,
  input  logic [Width-1:0] oe_i,
  // To the pads
  output logic [Width-1:0] out_o,
  output logic [Width-1:0] oe_o
);

  localparam int unsigned CntW = $clog2(StableCycles + 1);

  for (genvar i = 0; i < Width; i++) begin : gen_pin
    // {output enable, level}. The initial values are part of the bitstream.
    // The synchronizer isn't a prim_flop_2sync, because that gets its initial
    // value from a reset, and there is none here.
    (* ASYNC_REG = "TRUE" *) logic [1:0] sync_q = '0;
    (* ASYNC_REG = "TRUE" *) logic [1:0] sync_q2 = '0;
    logic [1:0]      sync_q3 = '0;
    logic [CntW-1:0] cnt_q = '0;
    logic            out_q = 1'b0;
    logic            oe_q = 1'b0;

    logic [CntW-1:0] cnt_d;
    logic            take;
    assign cnt_d = (sync_q2 != sync_q3)           ? '0 :
                   (cnt_q == CntW'(StableCycles)) ? cnt_q : cnt_q + 1'b1;
    assign take  = (cnt_d == CntW'(StableCycles)) && sync_q3[1];

    always_ff @(posedge clk_i) begin
      sync_q  <= {oe_i[i], out_i[i]};
      sync_q2 <= sync_q;
      sync_q3 <= sync_q2;
      cnt_q   <= cnt_d;
      if (take) begin
        out_q <= sync_q3[0];
        oe_q  <= 1'b1;
      end
    end

    assign out_o[i] = out_q;
    assign oe_o[i]  = oe_q;
  end

endmodule
