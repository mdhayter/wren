// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// Test of pin_keeper: the pins as the OLED's supplies and reset, over many
// chip resets at any time relative to the clock. Prints PASS or FAILED.

module pin_keeper_tb;
  timeunit 1ns;
  timeprecision 1ns;

  // One bit for each pin
  typedef logic [2:0] pins_t;

  // Off and on as the OLED has them: two supplies, active low, and its reset
  localparam pins_t Off = 3'b110;
  localparam pins_t On  = 3'b001;
  localparam pins_t All = 3'b111;

  // clk_aon, 250 kHz
  logic clk = 1'b0;
  always #2us clk = ~clk;

  pins_t chip_out = '0;
  pins_t chip_oe = '0;
  pins_t pad_out, pad_oe;

  pin_keeper #(
    .Width(3)
  ) dut (
    .clk_i(clk),
    .out_i(chip_out),
    .oe_i (chip_oe),
    .out_o(pad_out),
    .oe_o (pad_oe)
  );

  int unsigned errors = 0;
  int unsigned changes = 0;
  int unsigned changes_before;
  always @(pad_out or pad_oe) changes++;

  task automatic check(string what, pins_t want_out, pins_t want_oe);
    if (pad_oe !== want_oe || ((pad_out ^ want_out) & want_oe) !== '0) begin
      errors++;
      $display("FAIL %s: out %b oe %b, want %b %b", what, pad_out, pad_oe, want_out, want_oe);
    end
  endtask

  initial begin
    // Nothing is driven until the chip drives it.
    #1ns check("start", '0, '0);
    #100us chip_out = All;
    #100us check("high but not enabled", '0, '0);
    chip_out = '0;
    #100us check("low but not enabled", '0, '0);

    chip_out = All;
    chip_oe = All;
    #50us check("driven high", All, All);
    chip_out = Off;
    #50us check("off", Off, All);
    chip_out = On;
    #50us check("on", On, All);

    // Resets, short and long. The level goes first, in some with a glitch.
    for (int k = 0; k < 2000; k++) begin
      #((100 + k * 7) * 1ns) chip_out = '0;
      if (k % 3 == 1) begin
        #30ns chip_out = All;
        #20ns chip_out = '0;
      end
      #((k % 50) * 1ns) chip_oe = '0;
      #(k % 2 == 1 ? 30us : 100ns) check("in reset", On, All);
      if (k % 5 == 0) begin
        chip_out = All;
        #1us chip_out = '0;
      end
      chip_out = On;
      chip_oe = All;
      #(k % 2 == 1 ? 40us : 200ns) check("after reset", On, All);
    end

    // A pulse that is too short, looked at all the way through.
    #50us changes_before = changes;
    chip_out = Off;
    #13us chip_out = On;
    #60us check("after a short pulse", On, All);
    if (changes != changes_before) begin
      errors++;
      $display("FAIL a short pulse got through");
    end

    // Each pin is kept by itself, and off is kept too.
    chip_oe = 3'b110;
    chip_out = Off;
    #60us check("off, with pin 0 released", All, All);
    chip_oe = '0;
    #60us check("stays off", All, All);

    if (errors == 0) $display("PASS");
    else $display("FAILED, %0d errors", errors);
    $finish;
  end
endmodule
