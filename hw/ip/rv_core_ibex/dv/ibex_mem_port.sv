// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// One of Ibex's two memory interfaces, for rv_core_ibex_tb: grants requests, and returns the
// responses in order, each after the latency that comes with it, with random stalls (in percent).

module ibex_mem_port (
  input  logic        clk_i,
  input  logic        rst_ni,
  input  int unsigned stall_i,

  input  logic        req_i,
  output logic        gnt_o,
  output logic        rvalid_o,
  output logic [31:0] rdata_o,
  output logic        err_o,

  // The bench's answer to a granted request, in the same cycle
  input  logic [31:0] data_i,
  input  logic        err_i,
  input  int unsigned latency_i
);

  typedef struct packed {
    logic [31:0] data;
    logic        err;
    logic [31:0] ready;  // the cycle from which it can be returned
  } rsp_t;

  localparam int unsigned Depth = 8;

  rsp_t        rsps[$];
  logic [31:0] cycle = '0;
  logic        go = 1'b1, room = 1'b1;

  assign gnt_o = req_i && go && room;

  // verilog_lint: waive-start always-ff-non-blocking
  always_ff @(posedge clk_i) begin
    if (!rst_ni) begin
      rsps.delete();
      rvalid_o <= 1'b0;
      go       <= 1'b1;
      room     <= 1'b1;
    end else begin
      if (gnt_o) rsps.push_back('{data: data_i, err: err_i, ready: cycle + latency_i - 1});
      rvalid_o <= 1'b0;
      rdata_o  <= $urandom();  // nothing may depend on it without rvalid
      if (rsps.size() != 0 && rsps[0].ready <= cycle && ($urandom() % 100) >= stall_i) begin
        rvalid_o <= 1'b1;
        rdata_o  <= rsps[0].data;
        err_o    <= rsps[0].err;
        void'(rsps.pop_front());
      end
      go   <= ($urandom() % 100) >= stall_i;
      room <= rsps.size() < int'(Depth - 1);
    end
    cycle <= cycle + 1'b1;
  end
  // verilog_lint: waive-stop always-ff-non-blocking

endmodule
