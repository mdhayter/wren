// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// VexiiRiscv's instruction cache asks for lines and takes them in 64-bit beats. This reads them
// over a 32-bit bus, in address order, with several reads in flight.
//
// - The first read goes out in the cycle of the request.
// - The cache always takes a beat. An error in either half marks the beat.
// - The next line may be asked for while the last reads of this one are in flight: the beats come
//   in order. Each line has an ID, which its beats carry back; at most MaxLines lines are in
//   flight.

`include "prim_assert.sv"

module vexii_fetch_bridge #(
  parameter  int unsigned MaxLines  = 2,   // a power of two, the cache's refill count
  parameter  int unsigned LineBytes = 32,  // a power of two, 16 or more
  localparam int unsigned IdW       = $clog2(MaxLines)
) (
  input  logic clk_i,
  input  logic rst_ni,

  // Off: requests wait.
  input  logic        enable_i,
  // Nothing on the bus: no read waits or is in flight. While enable_i is off it stays so.
  output logic        idle_o,

  // From the cache: the address of a line
  input  logic           cmd_valid_i,
  output logic           cmd_ready_o,
  input  logic [31:0]    cmd_addr_i,
  input  logic [IdW-1:0] cmd_id_i,
  output logic           rsp_valid_o,
  output logic [63:0]    rsp_data_o,
  output logic           rsp_err_o,
  output logic [IdW-1:0] rsp_id_o,

  // To the bus
  output logic        bus_req_o,
  input  logic        bus_gnt_i,
  output logic [31:0] bus_addr_o,
  input  logic        bus_rvalid_i,
  input  logic [31:0] bus_rdata_i,
  input  logic        bus_err_i
);

  localparam int unsigned OffsetW = $clog2(LineBytes);

  // Reads of the current line that have been granted. 0: between lines.
  logic [OffsetW-3:0] word_d, word_q;
  logic [31:OffsetW]  line_d, line_q;
  logic               first, start;
  // A read that waits for its grant stays, also when enable_i goes low.
  logic               waiting_d, waiting_q;

  assign first       = word_q == '0;
  assign start       = enable_i || waiting_q;
  assign bus_req_o   = first ? (cmd_valid_i && start) : 1'b1;
  assign bus_addr_o  = {first ? cmd_addr_i[31:OffsetW] : line_q, word_q, 2'b00};
  assign cmd_ready_o = first && start && bus_gnt_i;

  assign waiting_d = bus_req_o && !bus_gnt_i;

  always_comb begin
    word_d = word_q;
    line_d = line_q;
    if (bus_req_o && bus_gnt_i) begin
      word_d = word_q + 1'b1;  // back to 0 after the last
      if (first) line_d = cmd_addr_i[31:OffsetW];
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      word_q    <= '0;
      line_q    <= '0;
      waiting_q <= 1'b0;
    end else begin
      word_q    <= word_d;
      line_q    <= line_d;
      waiting_q <= waiting_d;
    end
  end

  // The lower half of a beat waits for the upper one.
  logic        half_d, half_q, low_err_d, low_err_q;
  logic [31:0] low_d, low_q;

  always_comb begin
    half_d    = half_q;
    low_err_d = low_err_q;
    low_d     = low_q;
    if (bus_rvalid_i) begin
      half_d = !half_q;
      if (!half_q) begin
        low_d     = bus_rdata_i;
        low_err_d = bus_err_i;
      end
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      half_q    <= 1'b0;
      low_err_q <= 1'b0;
      low_q     <= '0;
    end else begin
      half_q    <= half_d;
      low_err_q <= low_err_d;
      low_q     <= low_d;
    end
  end

  assign rsp_valid_o = bus_rvalid_i && half_q;
  assign rsp_data_o  = {bus_rdata_i, low_q};
  assign rsp_err_o   = bus_err_i || low_err_q;

  // The IDs of the lines in flight, oldest first. The cache has no more lines in flight than IDs,
  // so this can't overflow.
  logic [MaxLines-1:0][IdW-1:0] id_d, id_q;
  logic [IdW-1:0]               id_wptr_d, id_wptr_q, id_rptr_d, id_rptr_q;
  logic [OffsetW-4:0]           beat_d, beat_q;

  always_comb begin
    id_d      = id_q;
    id_wptr_d = id_wptr_q;
    id_rptr_d = id_rptr_q;
    beat_d    = beat_q;
    if (cmd_valid_i && cmd_ready_o) begin
      id_d[id_wptr_q] = cmd_id_i;
      id_wptr_d       = id_wptr_q + 1'b1;
    end
    if (rsp_valid_o) begin
      beat_d = beat_q + 1'b1;  // back to 0 after the last
      if (&beat_q) id_rptr_d = id_rptr_q + 1'b1;
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      id_q      <= '0;
      id_wptr_q <= '0;
      id_rptr_q <= '0;
      beat_q    <= '0;
    end else begin
      id_q      <= id_d;
      id_wptr_q <= id_wptr_d;
      id_rptr_q <= id_rptr_d;
      beat_q    <= beat_d;
    end
  end

  assign rsp_id_o = id_q[id_rptr_q];

  // Generate idle condition by counting lines in flight, from the first grant to the last response.
  logic [IdW:0] lines_d, lines_q;
  logic         line_start, line_end;
  assign line_start = cmd_valid_i && cmd_ready_o;
  assign line_end   = rsp_valid_o && (&beat_q);
  assign lines_d    = lines_q + (IdW + 1)'(line_start) - (IdW + 1)'(line_end);

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      lines_q <= '0;
    end else begin
      lines_q <= lines_d;
    end
  end

  assign idle_o = lines_q == '0 && !waiting_q;

  logic unused_addr;
  assign unused_addr = ^cmd_addr_i[OffsetW-1:0];

  `ASSERT(LineAligned_A, cmd_valid_i |-> cmd_addr_i[OffsetW-1:0] == '0)
endmodule
