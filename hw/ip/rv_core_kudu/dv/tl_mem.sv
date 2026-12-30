// Copyright Mark Hayter.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// Test memory on TL-UL for the core blocks' unit tests: Lat cycles from request to response, random
// stalls (stall_i, in percent), an address range and one word where instruction fetches fail, and
// one word where loads fail.

module tl_mem #(
  parameter int unsigned Aw  = 16,  // words
  parameter int unsigned Lat = 1,
  parameter logic [31:0] FetchErrBase = 32'hFFFF_F000,
  parameter logic [31:0] FetchErrMask = 32'h0000_0FFF,
  parameter logic [31:0] FetchErrWord = 32'hFFFF_FFFC,
  parameter logic [31:0] LoadErrWord  = 32'hFFFF_FFFC
) (
  input  logic clk_i,
  input  logic rst_ni,
  input  int unsigned       stall_i,
  input  tlul_pkg::tl_h2d_t tl_i,
  output tlul_pkg::tl_d2h_t tl_o
);
  import prim_mubi_pkg::*;

  logic          req, we, gnt;
  mubi4_t        req_type;
  logic [Aw-1:0] addr;
  logic [31:0]   wdata, wmask;
  logic [31:0]   mem [2**Aw];

  typedef struct packed {
    logic        valid;
    logic        err;
    logic [31:0] data;
  } rsp_t;
  rsp_t [Lat-1:0] rsp_d, rsp_q;

  tlul_adapter_sram #(
    .SramAw           (Aw),
    .SramDw           (32),
    .Outstanding      (Lat + 4),
    .ByteAccess       (1),
    .CmdIntgCheck     (1),
    .EnableRspIntgGen (1),
    .EnableDataIntgGen(1)
  ) u_adapter (
    .clk_i,
    .rst_ni,
    .tl_i,
    .tl_o,
    .en_ifetch_i               (MuBi4True),
    .req_o                     (req),
    .req_type_o                (req_type),
    .gnt_i                     (gnt),
    .we_o                      (we),
    .addr_o                    (addr),
    .wdata_o                   (wdata),
    .wmask_o                   (wmask),
    .intg_error_o              (),
    .user_rsvd_o               (),
    .rdata_i                   (rsp_q[Lat-1].data),
    .rvalid_i                  (rsp_q[Lat-1].valid),
    .rerror_i                  ({rsp_q[Lat-1].err, 1'b0}),
    .compound_txn_in_progress_o(),
    .readback_en_i             (MuBi4False),
    .readback_error_o          (),
    .wr_collision_i            (1'b0),
    .write_pending_i           (1'b0)
  );

  logic fetch_err, load_err;
  assign fetch_err = mubi4_test_true_strict(req_type) &&
                     ((tl_i.a_address & ~FetchErrMask) == FetchErrBase ||
                      tl_i.a_address == FetchErrWord);
  assign load_err  = !mubi4_test_true_strict(req_type) && tl_i.a_address == LoadErrWord;

  always_comb begin
    for (int i = 1; i < int'(Lat); i++) rsp_d[i] = rsp_q[i-1];
    rsp_d[0].valid = req && gnt && !we;
    rsp_d[0].err   = fetch_err || load_err;
    rsp_d[0].data  = mem[addr];
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      gnt   <= 1'b0;
      rsp_q <= '0;
    end else begin
      gnt   <= ($urandom() % 100) >= stall_i;
      rsp_q <= rsp_d;
      if (req && gnt && we) mem[addr] <= (mem[addr] & ~wmask) | (wdata & wmask);
    end
  end
endmodule
