// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// Kudu (RV32) and its instruction cache for an out-of-context build: kudu_sys without the 64-bit
// port.
module kudu_fetch_ooc (
  input  logic        clk_i, rst_ni,
  output logic        i32_req_o,
  input  logic        i32_gnt_i,
  output logic [31:0] i32_addr_o,
  input  logic        i32_rvalid_i,
  input  logic [31:0] i32_rdata_i,
  input  logic        i32_err_i,
  output logic        d_req_o,
  input  logic        d_gnt_i,
  output logic        d_we_o,
  output logic [3:0]  d_be_o,
  output logic [31:0] d_addr_o, d_wdata_o,
  input  logic        d_rvalid_i,
  input  logic [31:0] d_rdata_i,
  input  logic        d_err_i
);
  kudu_sys #(.DCacheEn(1'b0)) u_sys (
    .clk_i, .rst_ni,
    .ideal_i(1'b0), .cache_en_i(1'b1), .inval_en_i(1'b1),
    .i32_req_o, .i32_gnt_i, .i32_addr_o, .i32_rvalid_i, .i32_rdata_i, .i32_err_i,
    .d_req_o, .d_gnt_i, .d_we_o, .d_be_o, .d_addr_o, .d_wdata_o,
    .d_rvalid_i, .d_rdata_i, .d_err_i,
    .i64_req_o(), .i64_addr_o(), .i64_rvalid_i(1'b0), .i64_rdata_i('0), .i64_err_i(1'b0),
    .ev_hit_o(), .ev_miss_o(), .fencei_o()
  );
endmodule
